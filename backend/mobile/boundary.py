"""Pairing admission before FastAPI reads JSON; bounded time and memory budgets."""
import time
from collections import OrderedDict

from starlette.responses import JSONResponse
from starlette.types import ASGIApp, Receive, Scope, Send


class PairingBoundary:
    def __init__(self, app: ASGIApp, attempts: int = 30, body_limit: int = 4096,
                 capacity: int = 256, window: float = 60, clock=time.monotonic):
        self.app, self.attempts, self.body_limit = app, attempts, body_limit
        self.capacity, self.window, self.clock = capacity, window, clock
        self.clients: OrderedDict[str, tuple[float, int]] = OrderedDict()

    def admit(self, address: str) -> bool:
        now = self.clock()
        # Ordered by first attempt, never by most recent access. At most capacity work.
        while self.clients and next(iter(self.clients.values()))[0] + self.window <= now:
            self.clients.popitem(last=False)
        start, count = self.clients.get(address, (now, 0))
        if address not in self.clients and len(self.clients) >= self.capacity:
            return False  # Do not evict an attacker's active budget on table exhaustion.
        self.clients[address] = (start, min(count + 1, self.attempts + 1))
        return count < self.attempts

    async def __call__(self, scope: Scope, receive: Receive, send: Send) -> None:
        if scope['type'] != 'http' or scope['path'] != '/api/device/pair':
            return await self.app(scope, receive, send)
        client = scope.get('client')
        if not self.admit(client[0] if client else 'unknown'):
            return await JSONResponse({'detail': 'Pairing temporarily unavailable'}, 429,
                                      headers={'Retry-After': str(int(self.window))})(scope, receive, send)
        lengths = [v for k, v in scope['headers'] if k == b'content-length']
        try:
            excessive = any(int(v) > self.body_limit or int(v) < 0 for v in lengths)
        except ValueError:
            excessive = True
        if excessive:
            return await JSONResponse({'detail': 'Request too large'}, 413)(scope, receive, send)
        body = bytearray()
        while True:
            message = await receive()
            if message['type'] == 'http.disconnect':
                return
            chunk = message.get('body', b'')
            if len(body) + len(chunk) > self.body_limit:
                return await JSONResponse({'detail': 'Request too large'}, 413)(scope, receive, send)
            body.extend(chunk)
            if not message.get('more_body', False):
                break
        delivered = False
        async def bounded_receive():
            nonlocal delivered
            if not delivered:
                delivered = True
                return {'type': 'http.request', 'body': bytes(body), 'more_body': False}
            return await receive()
        await self.app(scope, bounded_receive, send)
