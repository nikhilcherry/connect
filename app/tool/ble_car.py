#!/usr/bin/env python3
"""The laptop as a second car, over real Bluetooth, to test the app with one phone.

  1. On the phone: Connected cars > Show my QR, and read off the code under it.
  2. sudo /usr/bin/python3 app/tool/ble_car.py DABCDEFGH   (without sudo it only listens)
     The phone should say "Connected cars: 1" within a few seconds, and this prints
     what it hears from the phone.

  --metres 120       how far north of the phone this car pretends to be
  --brake-every 15   pretends to brake hard for 4 s, this often
  --hazard breakdown (or accident, blocked, slippery)

It speaks the same frames as lib/services/v2v_direct.dart. Needs BlueZ, and the system
Python for its dbus and gi modules.
"""
import argparse, ctypes, hashlib, hmac, math, random, socket, struct, time

MAGIC, SIZE, COMPANY = 0xC8, 27, 0xFFFF
HAZARDS = ["breakdown", "accident", "blocked", "slippery"]


class Key:
    def __init__(self, code):
        self.sign = hashlib.sha256(f"connect-v2v-sign-1:{code}".encode()).digest()
        self.hide = hashlib.sha256(f"connect-v2v-hide-1:{code}".encode()).digest()

    def _xor(self, head, body):
        return bytes(a ^ b for a, b in zip(body, hmac.digest(self.hide, head, "sha256")))

    def seal(self, sender, seq, body):
        head = bytes([MAGIC]) + sender.to_bytes(3, "big") + seq.to_bytes(3, "big")
        f = head + self._xor(head, body)
        return f + hmac.digest(self.sign, f, "sha256")[:4]

    def open(self, f):
        if len(f) != SIZE or f[0] != MAGIC or hmac.digest(self.sign, f[:23], "sha256")[:4] != f[23:]:
            return None
        return int.from_bytes(f[1:4], "big"), int.from_bytes(f[4:7], "big"), self._xor(f[:7], f[7:23])


def state(lat, lng, speed, heading, braking=False, hazard=None, age_ms=0, owner=False):
    on = lat is not None
    flags = on | braking << 1 | 1 << 2 | owner << 6 | (HAZARDS.index(hazard) + 1 if hazard else 0) << 3
    return struct.pack(">B3xiiBBBB", flags, round(lat * 1e7) if on else 0, round(lng * 1e7) if on else 0, 5,
                       min(255, round(speed * 3)), 255 if heading is None else round(heading / 360 * 255) % 255, min(255, round(age_ms / 200)))


def name_parts(name):
    b = name.encode()[:48]
    n = max(1, math.ceil(len(b) / 12))
    return [bytes([0x80 | i << 2 | n - 1, 0, 0, 0]) + b[i * 12:i * 12 + 12].ljust(12, b"\0") for i in range(n)]


def read_state(b):
    flags, lat, lng, acc, speed, heading, age = struct.unpack(">B3xiiBBBB", b)
    hz = flags >> 3 & 7
    return dict(located=bool(flags & 1), lat=lat / 1e7, lng=lng / 1e7, acc=acc, kmh=round(speed * 1.2), heading=None if heading == 255 else round(heading * 360 / 255),
                braking=bool(flags & 2), hazard=HAZARDS[hz - 1] if 0 < hz <= 4 else None, age_ms=age * 200)


class Advertiser:
    """Sends through the kernel's Bluetooth management socket, which needs root. (BlueZ 5.72's
    own advertising call is refused by newer kernels: "Invalid Parameters".)"""
    INSTANCE = 7

    def __init__(self):
        self.sock = socket.socket(socket.AF_BLUETOOTH, socket.SOCK_RAW, socket.BTPROTO_HCI)
        addr = struct.pack("<HHH", socket.AF_BLUETOOTH, 0xFFFF, 3)  # no device, control channel
        libc = ctypes.CDLL(None, use_errno=True)
        if libc.bind(self.sock.fileno(), addr, len(addr)):
            raise OSError(ctypes.get_errno(), "bind")
        self.sock.settimeout(2)
        # Every 100 ms (units of 0.625 ms), not connectable.
        self._call(0x0054, struct.pack("<BIHHIIb", self.INSTANCE, 1 << 14, 0, 0, 160, 176, 127))

    def _call(self, op, params):
        self.sock.send(struct.pack("<HHH", op, 0, len(params)) + params)
        while True:
            r = self.sock.recv(512)
            ev = struct.unpack_from("<H", r)[0]
            if ev in (1, 2) and struct.unpack_from("<H", r, 6)[0] == op:
                if r[8]:
                    raise OSError(f"Bluetooth management call {op:#x} failed with status {r[8]:#x}")
                return

    def say(self, frame):
        ad = bytes([len(frame) + 3, 0xFF]) + COMPANY.to_bytes(2, "little") + frame
        self._call(0x0055, bytes([self.INSTANCE, len(ad), 0]) + ad)

    def stop(self):
        self._call(0x003F, bytes([self.INSTANCE]))


def main():
    import dbus, dbus.mainloop.glib
    from gi.repository import GLib

    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("code")
    ap.add_argument("--name", default="White Laptop Car")
    ap.add_argument("--metres", type=float, default=120)
    ap.add_argument("--speed", type=float, default=0, help="m/s")
    ap.add_argument("--brake-every", type=float, default=0)
    ap.add_argument("--hazard", choices=HAZARDS)
    ap.add_argument("--seconds", type=float, default=0, help="stop after this long")
    a = ap.parse_args()
    key = Key(a.code.upper().replace(" ", "").replace("-", ""))

    dbus.mainloop.glib.DBusGMainLoop(set_as_default=True)
    bus, loop = dbus.SystemBus(), GLib.MainLoop()
    ada = bus.get_object("org.bluez", "/org/bluez/hci0")
    adapter = dbus.Interface(ada, "org.bluez.Adapter1")
    try:
        air = Advertiser()
    except OSError as e:
        air = None
        print(f"only listening, can't send: {e} (run it with sudo)", flush=True)
    me, seq, t0 = random.randrange(1, 0xFFFFFF), 0, time.time()
    names, last = name_parts(a.name), {}
    phone = dict(lat=None, lng=None, heading=None)
    count = dict(new=0, sent=0, missed=0)
    n = 0

    def heard(data, rssi):
        got = key.open(bytes(data))
        if not got or got[0] == me or got[1] <= last.get(got[0], -1):
            return
        sender, s, body = got
        if sender in last:
            count["missed"] += s - last[sender] - 1
        last[sender] = s
        count["new"] += 1
        origin = int.from_bytes(body[1:4], "big")
        who = f"{sender:06x}" + (f" about {origin:06x}" if origin else "")
        if body[0] & 0x80:
            print(f"{time.time() - t0:6.1f}s  {who}  name piece {body[4:].rstrip(bytes(1))!r}  {rssi} dBm", flush=True)
            return
        st = read_state(body)
        if not origin and st["located"]:
            phone.update(lat=st["lat"], lng=st["lng"], heading=st["heading"])
        show = {k: v for k, v in st.items() if k not in ("lat", "lng")}  # no positions in the log
        print(f"{time.time() - t0:6.1f}s  {who}  {show}  {rssi} dBm", flush=True)

    def props(iface, changed, _inv, path=None):
        for d in changed.get("ManufacturerData", {}).items() if iface == "org.bluez.Device1" else ():
            if int(d[0]) == COMPANY:
                heard(d[1], int(changed.get("RSSI", 0)))

    def added(_path, ifaces):
        props("org.bluez.Device1", ifaces.get("org.bluez.Device1", {}), None)

    bus.add_signal_receiver(props, "PropertiesChanged", "org.freedesktop.DBus.Properties", "org.bluez", path_keyword="path")
    bus.add_signal_receiver(added, "InterfacesAdded", "org.freedesktop.DBus.ObjectManager", "org.bluez")

    def say():
        nonlocal seq, n
        n += 1
        seq += 1
        t = time.time() - t0
        braking = bool(a.brake_every) and t % a.brake_every < 4
        lat = phone["lat"] + a.metres / 111194.9 if phone["lat"] is not None else None
        body = names[n // 3 % len(names)] if n % 3 == 0 else state(lat, phone["lng"], a.speed, phone["heading"], braking, a.hazard)
        if air:
            air.say(key.seal(me, seq, body))
            count["sent"] += 1
        if a.seconds and t > a.seconds:
            loop.quit()
        return True

    adapter.SetDiscoveryFilter({"Transport": "le", "DuplicateData": True})
    adapter.StartDiscovery()
    GLib.timeout_add(500, say)
    print(f"car {me:06x}, {a.name!r}; Ctrl-C to stop", flush=True)
    try:
        loop.run()
    except KeyboardInterrupt:
        pass
    adapter.StopDiscovery()
    if air:
        air.stop()
    print(f"\nsent {count['sent']} frames; heard {count['new']}, missed {count['missed']}")


if __name__ == "__main__":
    main()
