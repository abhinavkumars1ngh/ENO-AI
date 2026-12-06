"""Local TLS identity, stored outside the checkout; no downloaded credentials."""
import hashlib
import ipaddress
import os
from datetime import datetime, timedelta, timezone
from pathlib import Path

from cryptography import x509
from cryptography.hazmat.primitives import hashes, serialization
from cryptography.hazmat.primitives.asymmetric import ec
from cryptography.x509.oid import NameOID


def ensure_identity(directory: Path, host: str, extra_hosts: list[str] | None = None):
    directory.mkdir(parents=True, exist_ok=True, mode=0o700)
    os.chmod(directory, 0o700)
    key_path, cert_path = directory / "server-key.pem", directory / "server-cert.pem"
    if key_path.exists() != cert_path.exists():
        raise RuntimeError("Incomplete TLS identity; restore it or explicitly re-pair")
    if not cert_path.exists():
        key = ec.generate_private_key(ec.SECP256R1())
        subject = x509.Name([x509.NameAttribute(NameOID.COMMON_NAME, "Eno local device server")])
        names = [x509.DNSName("localhost"), x509.IPAddress(ipaddress.ip_address("127.0.0.1")), x509.IPAddress(ipaddress.ip_address("::1"))]
        for candidate in [host, *(extra_hosts or [])]:
            if not candidate:
                continue
            try:
                name = x509.IPAddress(ipaddress.ip_address(candidate))
            except ValueError:
                name = x509.DNSName(candidate)
            if name not in names:
                names.append(name)
        now = datetime.now(timezone.utc)
        cert = (x509.CertificateBuilder().subject_name(subject).issuer_name(subject)
                .public_key(key.public_key()).serial_number(x509.random_serial_number())
                .not_valid_before(now - timedelta(minutes=5)).not_valid_after(now + timedelta(days=365))
                .add_extension(x509.SubjectAlternativeName(names), critical=False)
                .add_extension(x509.BasicConstraints(ca=False, path_length=None), critical=True)
                .sign(key, hashes.SHA256()))
        for path, value in ((key_path, key.private_bytes(serialization.Encoding.PEM, serialization.PrivateFormat.PKCS8, serialization.NoEncryption())),
                            (cert_path, cert.public_bytes(serialization.Encoding.PEM))):
            fd = os.open(path, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600)
            with os.fdopen(fd, "wb") as file:
                file.write(value)
    os.chmod(key_path, 0o600)
    certificate = x509.load_pem_x509_certificate(cert_path.read_bytes())
    # Ensure a damaged/mismatched identity fails before listener startup.
    key = serialization.load_pem_private_key(key_path.read_bytes(), password=None)
    def public(k):
        return k.public_bytes(serialization.Encoding.DER, serialization.PublicFormat.SubjectPublicKeyInfo)
    if public(key.public_key()) != public(certificate.public_key()) or certificate.not_valid_after_utc <= datetime.now(timezone.utc):
        raise RuntimeError("Invalid or expired TLS identity; explicit re-pair required")
    return cert_path, key_path, hashlib.sha256(certificate.public_bytes(serialization.Encoding.DER)).hexdigest()
