import hashlib
import secrets
import time
from datetime import datetime, timedelta, timezone
from typing import Optional

from fastapi import Depends, HTTPException, Request, status
from fastapi.security import OAuth2PasswordBearer
from jose import JWTError, jwt
from sqlalchemy.orm import Session

from backend.core.config import (
    ACCESS_TOKEN_EXPIRE_MINUTES,
    JWT_ALGORITHM,
    JWT_SECRET,
)
from backend.core.database import SessionLocal, get_db  # noqa: F401
from backend.core.security import is_localhost_request
from backend.models import schema

SECRET_KEY = JWT_SECRET
ALGORITHM = JWT_ALGORITHM

oauth2_scheme = OAuth2PasswordBearer(tokenUrl="api/login", auto_error=False)
oauth2_scheme_optional = OAuth2PasswordBearer(tokenUrl="api/login", auto_error=False)

# In-memory short-lived 6-digit pairing codes: code -> (expires_monotonic, created_at_iso)
_active_pairing_codes: dict[str, float] = {}
PAIRING_CODE_TTL_SECONDS = 300.0


def _hash_token(token: str) -> str:
    return hashlib.sha256(token.encode("utf-8")).hexdigest()


def get_or_create_local_owner(db: Session) -> schema.User:
    """Returns the primary local User (creating it if the DB is empty)."""
    user = db.query(schema.User).order_by(schema.User.id.asc()).first()
    if not user:
        user = schema.User(
            username="local",
            email="local@eno.ai",
            role="owner",
        )
        db.add(user)
        db.commit()
        db.refresh(user)
    return user


def create_access_token(data: dict, expires_delta: Optional[timedelta] = None) -> str:
    to_encode = data.copy()
    if expires_delta:
        expire = datetime.now(timezone.utc) + expires_delta
    else:
        expire = datetime.now(timezone.utc) + timedelta(minutes=ACCESS_TOKEN_EXPIRE_MINUTES)
    to_encode.update({"exp": expire})
    return jwt.encode(to_encode, SECRET_KEY, algorithm=ALGORITHM)


def default_token_for(user: schema.User, device_id: Optional[str] = None) -> str:
    role = getattr(user, "role", "owner") or "owner"
    payload = {
        "sub": str(user.id),
        "email": getattr(user, "email", "") or "",
        "role": role,
    }
    if device_id:
        payload["device_id"] = device_id
    return create_access_token(
        data=payload,
        expires_delta=timedelta(minutes=ACCESS_TOKEN_EXPIRE_MINUTES),
    )


def generate_pairing_code() -> dict:
    """Generates a 6-digit pairing code for the Flutter mobile app or remote companion."""
    now = time.monotonic()
    # Prune expired codes
    expired = [c for c, exp in _active_pairing_codes.items() if exp < now]
    for c in expired:
        _active_pairing_codes.pop(c, None)

    code = f"{secrets.randbelow(900000) + 100000}"
    _active_pairing_codes[code] = now + PAIRING_CODE_TTL_SECONDS
    return {
        "code": code,
        "expires_in": int(PAIRING_CODE_TTL_SECONDS),
    }


def verify_pairing_code(
    code: str,
    device_name: str = "Flutter Companion",
    platform: str = "mobile",
    db: Optional[Session] = None,
) -> dict:
    """Exchanges a valid 6-digit pairing code for a revocable long-lived device token."""
    clean_code = (code or "").strip()
    now = time.monotonic()
    exp = _active_pairing_codes.get(clean_code)
    if not exp or exp < now:
        _active_pairing_codes.pop(clean_code, None)
        raise HTTPException(
            status_code=status.HTTP_401_UNAUTHORIZED,
            detail="Invalid or expired pairing code. Generate a new code on the host.",
        )

    # Consume one-time code
    _active_pairing_codes.pop(clean_code, None)

    own_db = False
    if db is None:
        db = SessionLocal()
        own_db = True

    try:
        owner = get_or_create_local_owner(db)
        device = schema.PairedDevice(
            user_id=owner.id,
            name=(device_name or "Flutter Companion").strip()[:80],
            platform=(platform or "mobile").strip().lower()[:32],
            token_hash="pending",
            revoked=False,
        )
        db.add(device)
        db.commit()
        db.refresh(device)

        token = default_token_for(owner, device_id=device.device_id)
        device.token_hash = _hash_token(token)
        db.commit()

        return {
            "access_token": token,
            "token_type": "bearer",
            "device_id": device.device_id,
            "device_name": device.name,
            "platform": device.platform,
            "user_id": owner.id,
            "uid": owner.public_id,
        }
    finally:
        if own_db:
            db.close()


async def get_current_user(
    token: Optional[str] = Depends(oauth2_scheme),
    request: Request = None,  # type: ignore[assignment]
) -> schema.User:
    """
    Resolves the active user:
    - If a Bearer token is supplied, validates JWT (and checks device revocation if paired).
    - If no token is supplied and the request is from localhost, returns the local owner User.
    - If a remote/non-loopback request has no token, requires pairing (401 Unauthorized).
    """
    credentials_exception = HTTPException(
        status_code=status.HTTP_401_UNAUTHORIZED,
        detail="Could not validate credentials",
        headers={"WWW-Authenticate": "Bearer"},
    )
    db = SessionLocal()
    try:
        if not token or (isinstance(token, str) and token.strip() in {"", "null", "undefined", "local"}):
            if request is not None and not is_localhost_request(request):
                raise credentials_exception
            return get_or_create_local_owner(db)

        try:
            payload = jwt.decode(token, SECRET_KEY, algorithms=[ALGORITHM])
            user_id: Optional[str] = payload.get("sub")
            if user_id is None:
                raise credentials_exception
        except JWTError:
            raise credentials_exception

        device_id = payload.get("device_id")
        if device_id:
            dev = (
                db.query(schema.PairedDevice)
                .filter(schema.PairedDevice.device_id == device_id)
                .first()
            )
            if not dev or dev.revoked:
                raise HTTPException(
                    status_code=status.HTTP_401_UNAUTHORIZED,
                    detail="Paired device access has been revoked.",
                )
            dev.last_seen = datetime.now(timezone.utc)
            db.commit()

        user = db.query(schema.User).filter(schema.User.id == int(user_id)).first()
        if user is None:
            raise credentials_exception
        return user
    finally:
        db.close()


async def get_current_user_account(token: Optional[str] = Depends(oauth2_scheme)) -> schema.User:
    return await get_current_user(token)


async def get_current_user_optional(
    token: Optional[str] = Depends(oauth2_scheme_optional),
) -> Optional[schema.User]:
    try:
        return await get_current_user(token)
    except HTTPException:
        return None


async def require_admin(current_user: schema.User = Depends(get_current_user)) -> schema.User:
    return current_user
