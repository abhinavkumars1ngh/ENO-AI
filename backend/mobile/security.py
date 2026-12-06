"""Pairing invitations and strict PairedDevice credentials. No local-owner fallback."""
import asyncio
import hashlib
import secrets
import time
from datetime import datetime, timezone

from fastapi import HTTPException
from jose import JWTError, jwt

from backend.core.auth import default_token_for, get_or_create_local_owner
from backend.core.config import JWT_ALGORITHM, JWT_SECRET
from backend.core.database import SessionLocal
from backend.models.schema import PairedDevice, User


def token_hash(token):
    return hashlib.sha256(token.encode()).hexdigest()


def unauthorized():
    return HTTPException(401, "Invalid device credential")


def validate_device(token: str, device_id: str):
    """Only a signed, unexpired, owner-matching, hash-matching paired token."""
    if not isinstance(token, str) or not token or token in {"local", "null", "undefined"}:
        raise unauthorized()
    try:
        payload = jwt.decode(token, JWT_SECRET, algorithms=[JWT_ALGORITHM], options={"require_exp": True, "require_sub": True})
        if payload.get("device_id") != device_id or not device_id:
            raise unauthorized()
        with SessionLocal() as db:
            dev = db.query(PairedDevice).filter_by(device_id=device_id).first()
            if dev is None or dev.revoked or str(dev.user_id) != payload["sub"] or not secrets.compare_digest(dev.token_hash, token_hash(token)):
                raise unauthorized()
            if db.get(User, dev.user_id) is None:
                raise unauthorized()
            dev.last_seen = datetime.now(timezone.utc)
            db.commit()
            return dev.device_id
    except (JWTError, ValueError, TypeError, KeyError):
        raise unauthorized() from None


class DeviceSecurity:
    def __init__(self, clock=time.monotonic):
        self.clock = clock
        self.invitations = {}  # Hash only; plaintext exists only in QR response.
        self.lock = asyncio.Lock()
        self.sockets = {}
        self.admission_lock = asyncio.Lock()

    def invitation(self, host, port, fingerprint):
        now = self.clock()
        self.invitations = {k: expiry for k, expiry in self.invitations.items() if expiry > now}
        # Keep a bounded number of simultaneous invites; newest QR is authoritative.
        self.invitations.clear()
        token = secrets.token_urlsafe(32)
        self.invitations[token_hash(token)] = now + 300
        from datetime import timedelta
        return {"v": 1, "scheme": "eno-pair", "host": host, "port": port,
                "token": token, "cert_sha256": fingerprint,
                "expires_at": (datetime.now(timezone.utc) + timedelta(seconds=300)).isoformat().replace("+00:00", "Z")}

    async def pair(self, token, name, platform):
        async with self.lock:
            expiry = self.invitations.pop(token_hash(token), None)
            if expiry is None or expiry <= self.clock():
                raise HTTPException(401, "Invalid or expired invitation")
            with SessionLocal() as db:
                owner = get_or_create_local_owner(db)
                dev = PairedDevice(user_id=owner.id, name=name, platform=platform, token_hash="pending", revoked=False)
                db.add(dev)
                db.flush()
                access = default_token_for(owner, device_id=dev.device_id)
                dev.token_hash = token_hash(access)
                db.commit()
                return {"device_id": dev.device_id, "access_token": access,
                        "token_type": "bearer", "protocol_version": 1}

    async def admit(self, socket, token, device_id):
        # Serialize validation/registration/revoke to avoid admission-after-revoke.
        async with self.admission_lock:
            validate_device(token, device_id)
            old = self.sockets.get(device_id)
            if old:
                await old.close(code=4009)
            self.sockets[device_id] = socket

    async def close_revoked(self):
        async with self.admission_lock:
            with SessionLocal() as db:
                revoked = [key for key in self.sockets if not (dev := db.query(PairedDevice).filter_by(device_id=key).first()) or dev.revoked]
            for key in revoked:
                socket = self.sockets.pop(key, None)
                if socket:
                    await socket.close(code=4003)

    async def revoke(self, device_id):
        async with self.admission_lock:
            with SessionLocal() as db:
                dev = db.query(PairedDevice).filter_by(device_id=device_id).first()
                if not dev:
                    raise HTTPException(404, "Device not found")
                dev.revoked = True
                db.commit()
            socket = self.sockets.pop(device_id, None)
            if socket:
                await socket.close(code=4003)

    def remove(self, device_id, socket):
        if self.sockets.get(device_id) is socket:
            self.sockets.pop(device_id, None)
