#!/usr/bin/env python3
"""The laptop as a second car, over the internet. For testing with one phone, and as a
stand-in if the other phone lets you down.

  On the phone: Connected cars > Show my QR, and read off the code under it.
  python3 relay/laptop_car.py "D ABCD EFGH" --metres 150 --brake-every 20

  Or give it a number plate, and point the phone's camera at that plate:
  python3 relay/laptop_car.py KA05MX9999

It stays --metres ahead of the phone (north when it isn't moving), at the phone's speed.
Type b + Enter to brake hard, 1-4 for breakdown, accident, blocked, slippery, 0 to clear.
"""
import argparse, asyncio, hashlib, json, math, os, random, re, sys, time

sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "app", "tool"))
sys.dont_write_bytecode = True
from ble_car import HAZARDS, Key, name_parts, read_state, state
from websockets.asyncio.client import connect


async def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("code")
    ap.add_argument("--name", default="Red Thar")
    ap.add_argument("--metres", type=float, default=150)
    ap.add_argument("--brake-every", type=float, default=0, help="seconds")
    ap.add_argument("--hazard", choices=HAZARDS)
    ap.add_argument("--seconds", type=float, default=0, help="stop after this long")
    ap.add_argument("--url", default="wss://connect-api.premortem.tech/v2v")
    a = ap.parse_args()
    code = a.code.upper().replace(" ", "").replace("-", "")
    plate = bool(re.fullmatch(r"[A-Z]{2}\d{1,2}[A-Z]{1,3}\d{4}|\d{2}BH\d{4}[A-Z]{2}", code))
    code = "P" + code if plate else code
    key, room = Key(code), hashlib.sha256(f"connect-v2v-room-1:{code}".encode()).digest()[:8]
    me, seq, t0 = random.randrange(1, 0xFFFFFF), 0, time.time()
    phone, seen, shown = None, {}, ""
    brake_until, hazard = 0.0, a.hazard

    def typed():
        nonlocal brake_until, hazard
        k = sys.stdin.readline()
        if not k:
            return asyncio.get_running_loop().remove_reader(sys.stdin)
        k = k.strip().lower()
        if k == "b":
            brake_until = time.time() + 4
        elif k in "01234" and k:
            hazard = HAZARDS[int(k) - 1] if k != "0" else None

    if sys.stdin.isatty():
        asyncio.get_running_loop().add_reader(sys.stdin, typed)

    async def hear(ws):
        nonlocal phone, shown
        async for m in ws:
            got = key.open(m[8:])
            if not got or got[0] == me or got[1] <= seen.get(got[0], -1):
                continue
            seen[got[0]] = got[1]
            body = got[2]
            if body[0] & 0x80 or any(body[1:4]):
                continue
            phone = dict(read_state(body), at=time.time())
            line = f"{phone['kmh']} km/h, braking {phone['braking']}, hazard {phone['hazard']}, position {'yes' if phone['located'] else 'NO'}"
            if line != shown:
                shown = line
                print(f"{time.time() - t0:6.1f}s  phone {got[0]:06x}: {line}", flush=True)

    async def say(ws):
        nonlocal seq
        names, n = name_parts(a.name), 0
        while not a.seconds or time.time() - t0 < a.seconds:
            n, seq = n + 1, seq + 1
            t = time.time()
            braking = t < brake_until or bool(a.brake_every) and (t - t0) % a.brake_every < 4 and t - t0 > 4
            lat = lng = heading = None
            speed = 0
            if phone and phone["located"]:
                heading, speed = phone["heading"], phone["kmh"] / 3.6
                h = math.radians(heading or 0)
                lat = phone["lat"] + a.metres * math.cos(h) / 111194.9
                lng = phone["lng"] + a.metres * math.sin(h) / (111194.9 * math.cos(math.radians(phone["lat"])))
            body = names[n // 3 % len(names)] if n % 3 == 0 else state(lat, lng, speed, heading, braking, hazard, owner=plate)
            await ws.send(room + key.seal(me, seq, body))
            await asyncio.sleep(0.5)

    while True:
        try:
            async with connect(a.url, compression=None) as ws:
                await ws.send(json.dumps({"rooms": [room.hex()]}))
                print(f"{time.time() - t0:6.1f}s  {a.name} is on the road, {a.metres:.0f} m ahead", flush=True)
                h = asyncio.create_task(hear(ws))
                try:
                    return await say(ws)
                finally:
                    h.cancel()
        except Exception as e:
            print(f"{time.time() - t0:6.1f}s  lost the relay ({type(e).__name__}), trying again", flush=True)
            await asyncio.sleep(2)


if __name__ == "__main__":
    try:
        asyncio.run(main())
    except KeyboardInterrupt:
        pass
