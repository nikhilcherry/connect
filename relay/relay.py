#!/usr/bin/env python3
"""Passes car-to-car messages between phones that are too far apart for Bluetooth.

It cannot read them: a room is a hash of the code in the QR, and the messages are
encrypted with a key made from that code, which never comes here. Nothing is stored.

    python3 relay/relay.py [port]        GET /health answers {"ok":true,...}

The phone sends {"rooms": ["<16 hex digits>", ...]} whenever its links change, then
binary messages: 8 bytes of room, 27 bytes of frame (app/lib/services/v2v_direct.dart).
Each goes to everyone else in that room.
"""
import asyncio, collections, http, json, logging, re, sys, time

from websockets.asyncio.server import serve
from websockets.exceptions import ConnectionClosed

ROOM, FRAME = 8, 27
MAX_PHONES, MAX_ROOMS, MAX_IN_ROOM, PER_SECOND = 200, 11, 12, 30
rooms: dict[bytes, set] = collections.defaultdict(set)
phones: set = set()
stats = dict(started=time.time(), passed=0)


def leave(ws, room):
    rooms[room].discard(ws)
    if not rooms[room]:
        del rooms[room]


async def phone(ws):
    if len(phones) >= MAX_PHONES:
        return await ws.close(1013, "full")
    phones.add(ws)
    mine: set[bytes] = set()
    allowance, last = float(PER_SECOND), time.monotonic()
    print(f"{time.strftime('%H:%M:%S')} phone joined, {len(phones)} connected", flush=True)
    try:
        async for m in ws:
            now = time.monotonic()
            allowance, last = min(PER_SECOND, allowance + (now - last) * PER_SECOND), now
            if allowance < 1:
                continue
            allowance -= 1
            if isinstance(m, str):
                try:
                    want = json.loads(m)["rooms"]
                    want = {bytes.fromhex(r) for r in want[:MAX_ROOMS] if re.fullmatch(r"[0-9a-f]{16}", r)}
                except (ValueError, KeyError, TypeError):
                    continue
                for r in mine - want:
                    leave(ws, r)
                for r in want - mine:
                    if len(rooms.get(r, ())) >= MAX_IN_ROOM:
                        want = want - {r}
                    else:
                        rooms[r].add(ws)
                mine = want
            elif len(m) == ROOM + FRAME and m[:ROOM] in mine:
                for other in list(rooms.get(m[:ROOM], ())):
                    # Behind on reading: skip it. A late position is worse than a missing one.
                    if other is not ws and other.transport.get_write_buffer_size() < 4096:
                        stats["passed"] += 1
                        asyncio.ensure_future(send(other, m))
    except ConnectionClosed:
        pass
    finally:
        for r in mine:
            leave(ws, r)
        phones.discard(ws)
        print(f"{time.strftime('%H:%M:%S')} phone left, {len(phones)} connected", flush=True)


async def send(ws, m):
    try:
        await ws.send(m)
    except ConnectionClosed:
        pass


def plain(conn, req):
    if req.path == "/health":
        body = json.dumps(dict(ok=True, phones=len(phones), rooms=len(rooms), passed=stats["passed"], up_s=int(time.time() - stats["started"])))
        r = conn.respond(http.HTTPStatus.OK, body + "\n")
        r.headers["Cache-Control"] = "no-store"
        return r
    if req.path != "/v2v":
        return conn.respond(http.HTTPStatus.NOT_FOUND, "not here\n")


async def main():
    port = int(sys.argv[1]) if len(sys.argv) > 1 else 54321
    async with serve(phone, "127.0.0.1", port, process_request=plain, max_size=1024, max_queue=64, ping_interval=10, ping_timeout=15, compression=None) as s:
        print(f"relay on 127.0.0.1:{port}", flush=True)
        await s.serve_forever()


if __name__ == "__main__":
    logging.getLogger("websockets").setLevel(logging.ERROR)
    try:
        asyncio.run(main())
    except KeyboardInterrupt:
        pass
