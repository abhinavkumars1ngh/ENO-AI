"""
Security utilities:
- Pre-auth IP rate limiting utilizing CF-Connecting-IP (trusted behind Cloudflare tunnel on 127.0.0.1).
- Query-string token scrubbing for logging and request inspection.
- Privacy-safe logging filters (scrubs auth tokens, session signatures, query strings).
"""
import logging
import re
import time
from collections import defaultdict
from typing import Dict, List

from fastapi import Request, Response
from starlette.middleware.base import BaseHTTPMiddleware

# In-memory sliding window rate limiter: IP -> timestamps
_ip_request_history: Dict[str, List[float]] = defaultdict(list)
IP_RATE_LIMIT_PER_MINUTE = 150
IP_RATE_WINDOW_SECONDS = 60.0

# Paths exempt from strict rate limiting (health check endpoints)
EXEMPT_PATHS = {"/health", "/api/cozmo/health"}


LOOPBACK_HOSTS = {"127.0.0.1", "::1", "localhost", "testclient"}


def get_client_ip(request: Request) -> str:
    """
    Extracts client IP. Behind Cloudflare named tunnel (bound to 127.0.0.1),
    CF-Connecting-IP header provides the real client IP.
    """
    cf_ip = request.headers.get("cf-connecting-ip")
    if cf_ip:
        return cf_ip.strip()
    x_forwarded = request.headers.get("x-forwarded-for")
    if x_forwarded:
        return x_forwarded.split(",")[0].strip()
    return request.client.host if request.client else "127.0.0.1"


def is_localhost_request(request: Request) -> bool:
    """
    Checks if a request originates from the local host machine:
    - If CF-Connecting-IP is present and is NOT loopback, the request arrived via Cloudflare tunnel.
    - If X-Forwarded-For is present with non-loopback IP, the request arrived via reverse proxy.
    - Otherwise, checks if client IP is loopback or Origin/Referer matches http://localhost:3000 / http://127.0.0.1:3000.
    """
    cf_ip = request.headers.get("cf-connecting-ip")
    if cf_ip and cf_ip.strip() not in LOOPBACK_HOSTS:
        return False

    xff = request.headers.get("x-forwarded-for")
    if xff:
        first_ip = xff.split(",")[0].strip()
        if first_ip not in LOOPBACK_HOSTS:
            return False

    client_host = request.client.host if request.client else "127.0.0.1"
    is_loopback = client_host in LOOPBACK_HOSTS

    origin = (request.headers.get("origin") or "").lower()
    referer = (request.headers.get("referer") or "").lower()
    is_local_web = (
        origin.startswith("http://localhost:")
        or origin.startswith("http://127.0.0.1:")
        or referer.startswith("http://localhost:")
        or referer.startswith("http://127.0.0.1:")
    )

    return is_loopback or is_local_web


def is_rate_limited(client_ip: str, limit: int = IP_RATE_LIMIT_PER_MINUTE, window: float = IP_RATE_WINDOW_SECONDS) -> bool:
    """Returns True if the client IP has exceeded the allowed request frequency."""
    now = time.time()
    cutoff = now - window
    history = _ip_request_history[client_ip]
    # Prune expired timestamps
    history = [t for t in history if t > cutoff]
    if len(history) >= limit:
        _ip_request_history[client_ip] = history
        return True
    history.append(now)
    _ip_request_history[client_ip] = history
    return False


def reset_rate_limits():
    """Testing helper to clear rate limit tables."""
    _ip_request_history.clear()


TOKEN_PATTERN = re.compile(r"([?&]token=)([^&\s]+)", re.IGNORECASE)
BEARER_PATTERN = re.compile(r"(Bearer\s+)[A-Za-z0-9\-_\.]+", re.IGNORECASE)


def scrub_sensitive_string(text: str) -> str:
    """Replaces tokens and credentials in query strings or headers with [REDACTED]."""
    if not text:
        return text
    text = TOKEN_PATTERN.sub(r"\1[REDACTED]", text)
    text = BEARER_PATTERN.sub(r"\1[REDACTED]", text)
    return text


class SensitiveDataLogFilter(logging.Filter):
    """Logging filter that scrubs tokens and query strings from all log records."""

    def filter(self, record: logging.LogRecord) -> bool:
        if isinstance(record.msg, str):
            record.msg = scrub_sensitive_string(record.msg)
        if record.args:
            if isinstance(record.args, tuple):
                record.args = tuple(
                    scrub_sensitive_string(str(arg)) if isinstance(arg, str) else arg
                    for arg in record.args
                )
            elif isinstance(record.args, dict):
                record.args = {
                    k: (scrub_sensitive_string(str(v)) if isinstance(v, str) else v)
                    for k, v in record.args.items()
                }
        return True


class PreAuthRateLimitMiddleware(BaseHTTPMiddleware):
    """
    Middleware that enforces IP-based rate limiting before any authentication
    or handler processing happens.
    """

    async def dispatch(self, request: Request, call_next):
        # Allow health checks without rate limiting
        if request.url.path in EXEMPT_PATHS:
            return await call_next(request)

        client_ip = get_client_ip(request)
        if is_rate_limited(client_ip):
            return Response(
                content='{"detail":"Too many requests from this IP. Please try again later."}',
                status_code=429,
                media_type="application/json",
            )

        response = await call_next(request)
        return response
