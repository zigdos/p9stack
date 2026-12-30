"""A 9P2000.L client for the tests"""
import hashlib, hmac, os, socket, struct

STD, ZDOS = "9P2000.L", "9P2000.L.zdos"
NOFID = 0xFFFFFFFF


class Failed(Exception):
    def __init__(self, number):
        super().__init__(number)
        self.number = number


def text(s):
    b = s if isinstance(s, bytes) else s.encode()
    return struct.pack("<H", len(b)) + b


class Client:
    def __init__(self, port, version=ZDOS, share="", key=None, msize=1 << 20, host="127.0.0.1", attach=True):
        self.s = socket.create_connection((host, port), timeout=20)
        self.s.setsockopt(socket.IPPROTO_TCP, socket.TCP_NODELAY, 1)
        r = self.call(100, struct.pack("<I", msize) + text(version), tag=0xFFFF)
        self.msize, n = struct.unpack_from("<IH", r)
        self.version = r[6:6 + n].decode()
        self.next = 10
        if attach:
            self.attach(share, key)

    def attach(self, share="", key=None, fid=0):
        afid = self.prove(share, key)
        return self.call(104, struct.pack("<II", fid, afid) + text("t") + text(share) + struct.pack("<I", 0))

    def prove(self, share, key):
        afid = NOFID
        if key is not None:
            afid = 1
            self.call(102, struct.pack("<I", afid) + text("t") + text(share) + struct.pack("<I", 0))
            nonce, own = self.read(afid, 0, 64), os.urandom(32)
            mac = lambda side: hmac.new(key.encode(), side + nonce + own + share.encode(), hashlib.sha256).digest()
            self.write(afid, 0, own + mac(b"client"))
            assert self.read(afid, 0, 64) == mac(b"server"), "the server's proof"
        return afid

    def shares(self, key=None):
        r = self.call(206, struct.pack("<I", self.prove("", key)))
        found, at = {}, 2
        for _ in range(struct.unpack_from("<H", r)[0]):
            n = struct.unpack_from("<H", r, at)[0]
            found[r[at + 2:at + 2 + n].decode()] = bool(r[at + 2 + n])
            at += n + 3
        assert at == len(r)
        return found

    def send(self, op, body, tag=1):
        self.s.sendall(struct.pack("<IBH", len(body) + 7, op, tag) + body)

    def exactly(self, n):
        out = bytearray()
        while len(out) < n:
            b = self.s.recv(n - len(out))
            if not b:
                raise ConnectionError("closed")
            out += b
        return bytes(out)

    def answer(self, op, tag=1):
        size, kind, got = struct.unpack("<IBH", self.exactly(7))
        body = self.exactly(size - 7)
        assert got == tag, "tag"
        if kind == 7:
            raise Failed(struct.unpack("<I", body)[0])
        assert kind == op + 1, (kind, op)
        return body

    def call(self, op, body, tag=1):
        self.send(op, body, tag)
        return self.answer(op, tag)

    def fid(self):
        self.next += 1
        return self.next

    def walk(self, *names, start=0):
        f = self.fid()
        r = self.call(110, struct.pack("<IIH", start, f, len(names)) + b"".join(map(text, names)))
        if struct.unpack_from("<H", r)[0] != len(names):
            raise Failed(2)
        return f

    def open(self, fid, flags=0):
        return self.call(12, struct.pack("<II", fid, flags))

    def create(self, dirfid, name, flags=2, mode=0o644):
        return self.call(14, struct.pack("<I", dirfid) + text(name) + struct.pack("<III", flags, mode, 0))

    def read(self, fid, at, count):
        r = self.call(116, struct.pack("<IQI", fid, at, count))
        n = struct.unpack_from("<I", r)[0]
        assert n == len(r) - 4
        return r[4:]

    def write(self, fid, at, data):
        return struct.unpack("<I", self.call(118, struct.pack("<IQI", fid, at, len(data)) + data))[0]

    def clunk(self, fid):
        self.call(120, struct.pack("<I", fid))

    def attr(self, r):
        v = struct.unpack("<QBIQIIIQQQQQ8QQQ", r)
        return dict(type=v[1], id=v[3], mode=v[4], links=v[7], size=v[9], atime=v[12], mtime=v[14], mnsec=v[15])

    def getattr(self, fid):
        return self.attr(self.call(24, struct.pack("<IQ", fid, 0x7FF)))

    def setattr(self, fid, valid, mode=0, size=0, atime=0, mtime=0):
        self.call(26, struct.pack("<IIIIIQQQQQ", fid, valid, mode, 0, 0, size, atime, 0, mtime, 0))

    def names(self, fid, count=8000, op=40):
        out, at = {}, 0
        while True:
            r = self.call(op, struct.pack("<IQI", fid, at, count))[4:]
            if not r:
                return out
            i = 0
            while i < len(r):
                kind, _, ident, at, dt, n = struct.unpack_from("<BIQQBH", r, i)
                name = r[i + 24:i + 24 + n].decode()
                assert name not in out, name
                i += 24 + n
                out[name] = (kind, dt)
                if op == 202:
                    out[name] = self.attr(r[i:i + 153])
                    i += 153

    def mkdir(self, dirfid, name, mode=0o755):
        self.call(72, struct.pack("<I", dirfid) + text(name) + struct.pack("<II", mode, 0))

    def rename(self, a, old, b, new):
        self.call(74, struct.pack("<I", a) + text(old) + struct.pack("<I", b) + text(new))

    def unlink(self, dirfid, name, flags=0):
        self.call(76, struct.pack("<I", dirfid) + text(name) + struct.pack("<I", flags))

    # 9P2000.L.zdos
    def look(self, path, fid=0):
        return self.attr(self.call(200, struct.pack("<I", fid) + text(path)))

    def open_path(self, path, flags=0, mode=0o644, fid=0):
        f = self.fid()
        self.call(204, struct.pack("<IIII", fid, f, flags, mode) + text(path))
        return f
