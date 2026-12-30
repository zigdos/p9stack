#!/usr/bin/env python3
"""tests.py [P9SRV]: starts the server and tests it (Linux); as root
(unshare --map-auto --map-root-user), also the owners of files.
tests.py --remote PORT [--windows | --zdos]: tests a running one, writable, without a key"""
import os, random, socket, struct, subprocess, sys, tempfile, threading, time, traceback
from client import Client, Failed, STD, ZDOS, text

HERE = os.path.dirname(os.path.abspath(__file__))
WINDOWS = ZDOS_FILES = False
failed = 0


def check(name, f):
    global failed
    try:
        f()
        print("PASS", name, flush=True)
    except Exception:
        failed += 1
        print("FAIL", name, flush=True)
        traceback.print_exc()


def fails(number, f, *a, **k):
    numbers = number if isinstance(number, tuple) else (number,)
    try:
        f(*a, **k)
    except Failed as e:
        assert e.number in numbers, f"error {e.number}, not {number}"
        return
    raise AssertionError(f"no error, wanted {number}")


def drop(f, *a):
    try:
        f(*a)
    except (ConnectionError, socket.timeout, OSError):
        return
    raise AssertionError("still connected")


def shared(port):
    """Tests that need only a connection"""
    c = Client(port)
    std = Client(port, STD)

    def versions():
        assert c.version == ZDOS and std.version == STD
        assert Client(port, "9P2000.u", attach=False).version == "unknown"
        assert Client(port, msize=8192).msize == 8192

    def data():
        blob = random.Random(1).randbytes(3_000_000)
        f = c.open_path("big.bin", 2 | 0o100 | 0o1000)
        at = 0
        while at < len(blob):
            at += c.write(f, at, blob[at:at + c.msize - 24])
        out = b""
        while len(out) < len(blob):
            out += c.read(f, len(out), c.msize - 24)
        assert out == blob and c.read(f, len(blob), 100) == b""
        assert c.getattr(f)["size"] == len(blob) == c.look("big.bin")["size"]
        assert c.read(f, 2_999_990, 100) == blob[-10:]
        c.write(f, 5_000_000, b"end")
        assert c.read(f, 4_999_999, 9) == b"\0end"
        c.call(50, struct.pack("<II", f, 0))
        c.clunk(f)
        fails(22, c.read, f, 0, 10)

    def standard():
        f = std.walk()
        std.create(f, "std.txt")
        assert std.write(f, 0, b"hello") == 5
        std.clunk(f)
        g = std.walk("std.txt")
        assert std.getattr(g)["mode"] & 0o170000 == 0o100000
        std.open(g)
        assert std.read(g, 0, 10) == b"hello"
        fails((22, 9), std.write, g, 0, b"x")
        fails(95, std.call, 200, struct.pack("<I", 0) + text("std.txt"))
        # Cut while open for reading, through the name:
        std.setattr(g, 8, size=2)
        assert std.read(g, 0, 10) == b"he"
        std.clunk(g)
        up = std.walk("..", "..")
        assert std.getattr(up)["mode"] & 0o170000 == 0o040000

    def folders():
        c.mkdir(0, "d1")
        c.mkdir(0, "d1/d2")
        fails(17, c.mkdir, 0, "d1")
        fails(1002, c.look, "none/x")
        fails(2, c.look, "none")
        for i in range(700):
            c.clunk(c.open_path(f"d1/d2/file number {i:04}", 1 | 0o100))
        for op in (40, 202):
            d = c.open_path("d1/d2")
            names = c.names(d, op=op)
            c.clunk(d)
            assert sorted(names) == [f"file number {i:04}" for i in range(700)]
        fails(39, c.unlink, 0, "d1/d2", 0x200)
        fails(21, c.unlink, 0, "d1/d2")
        fails(20, c.unlink, 0, "d1/d2/file number 0001", 0x200)
        # Deleted while listed:
        d = c.open_path("d1/d2")
        for i in range(700):
            c.unlink(0, f"d1/d2/file number {i:04}", 0x400)
        assert WINDOWS or ZDOS_FILES or c.names(d) == {}
        c.clunk(d)
        c.unlink(0, "d1/d2", 0x400)
        fails(2, c.look, "d1/d2")

    def renames():
        c.mkdir(0, "r1")
        f = c.open_path("r1/a", 2 | 0o100)
        c.write(f, 0, b"one")
        kept = std.walk("r1", "a")
        own = c.walk("r1/a")
        c.clunk(f)
        c.rename(0, "r1", 0, "r2")
        assert c.getattr(own)["size"] == 3
        fails(2, std.getattr, kept)
        c.clunk(c.open_path("r2/b", 1 | 0o100))
        c.rename(0, "r2/a", 0, "r2/b")
        assert c.look("r2/b")["size"] == 3
        f = c.open_path("r2/b")
        g = c.open_path("r2/n", 2 | 0o100)
        c.write(g, 0, b"newer")
        c.clunk(g)
        # Over an open file, as Unix does:
        c.rename(0, "r2/n", 0, "r2/b")
        assert c.look("r2/b")["size"] == 5 and c.read(f, 0, 9) == b"one"
        c.unlink(0, "r2/b")
        c.clunk(c.open_path("r2/b", 1 | 0o100 | 0o200))
        c.clunk(f)
        c.rename(0, "r2/b", 0, "r2/B")
        d = c.open_path("r2")
        assert list(c.names(d)) == ["B"]
        c.clunk(d)

    def attributes():
        f = c.open_path("t.txt", 2 | 0o100)
        c.setattr(f, 16 | 32 | 128 | 256, atime=1_000_000_000, mtime=1_100_000_000)
        a = c.getattr(f)
        assert a["mtime"] == 1_100_000_000 and (ZDOS_FILES or a["atime"] == 1_000_000_000), a
        c.setattr(f, 32)
        assert abs(c.getattr(f)["mtime"] - time.time()) < (15 * 3600 if ZDOS_FILES else 300)
        w = c.walk("t.txt")
        c.setattr(w, 1, mode=0o444)
        # FAT keeps only "read only":
        assert c.look("t.txt")["mode"] & (0o222 if ZDOS_FILES else 0o777) == (0 if ZDOS_FILES else 0o444)
        c.setattr(w, 1, mode=0o644)
        c.setattr(f, 8, size=1000)
        assert c.look("t.txt")["size"] == 1000
        fails(22, c.open_path, "t.txt", 0o1000)
        fails(17, c.open_path, "t.txt", 1 | 0o100 | 0o200)
        g = c.open_path("t.txt", 1 | 0o1000)
        assert c.getattr(g)["size"] == 0
        g = c.open_path("t.txt", 1 | 0o2000)
        c.write(g, 0, b"ab")
        c.write(g, 0, b"cd")
        assert c.look("t.txt")["size"] == 4
        r = struct.unpack("<IIQQQQQQI", c.call(8, struct.pack("<I", 0)))
        assert r[1] >= 512 and r[2] > r[4] > 0

    def names():
        for bad in ("..", ".", "a\0b", "x" * 256) + (("a:b", "a\\b", "nul", "CON.txt", "com1", "a.", "a ", "a*") if WINDOWS else ("a:b", "a\\b") if ZDOS_FILES else ()):
            fails((22, 36), c.open_path, bad, 1 | 0o100)
            fails((2, 36), c.look, bad)
        fails(2, c.look, "../" + "etc")
        fails(2, std.walk, "a/b")
        fails(22, std.create, std.walk(), "a/b")
        n = "\u00fcn\u00ef \u65e5\u672c " + "y" * (30 if ZDOS_FILES else 200)
        c.clunk(c.open_path(n, 1 | 0o100))
        d = c.open_path("")
        assert n in c.names(d)
        c.unlink(0, n)
        deep = "/".join(["folder name"] * 40)
        for i in range(40):
            c.mkdir(0, "/".join(["folder name"] * (i + 1)))
        c.clunk(c.open_path(deep + "/x", 1 | 0o100))
        assert c.look(deep + "/x")["size"] == 0
        c.unlink(0, deep + "/x")
        for i in range(40, 0, -1):
            c.unlink(0, "/".join(["folder name"] * i), 0x200)

    def pipelined():
        f = c.open_path("big.bin")
        n = 200
        for i in range(n):
            c.send(116, struct.pack("<IQI", f, i * 1000, 1000), tag=i)
        for i in range(n):
            assert len(c.answer(116, tag=i)) == 1004
        c.clunk(f)

    def broken():
        def raw(b):
            x = Client(port)
            x.s.sendall(b)
            x.s.settimeout(15)
            if x.s.recv(100) == b"":
                raise ConnectionError

        drop(raw, struct.pack("<IBH", 0xFFFFFFFF, 116, 1))
        drop(raw, struct.pack("<IBH", 3, 116, 1))
        drop(raw, struct.pack("<IBHI", 11, 116, 1, 0))
        drop(raw, struct.pack("<IBHIIH", 17, 110, 1, 0, 5, 200))
        x = Client(port, attach=False)
        drop(x.call, 24, struct.pack("<IQ", 0, 0))
        rnd = random.Random(7)
        for i in range(300):
            y = socket.create_connection(("127.0.0.1", port), timeout=5)
            body = struct.pack("<I", 65536) + text(ZDOS)
            y.sendall(struct.pack("<IBH", len(body) + 7, 100, 1) + body)
            body = struct.pack("<II", 0, 0xFFFFFFFF) + text("t") + text("") + struct.pack("<I", 0)
            y.sendall(struct.pack("<IBH", len(body) + 7, 104, 1) + body)
            for _ in range(10):
                # Nothing that writes:
                op = rnd.choice([8, 12, 22, 24, 40, 50, 108, 110, 116, 120, 200, 202, 204, rnd.choice([1, 99, 255, 6])])
                b = bytearray(rnd.randbytes(rnd.randrange(40)))
                if len(b) >= 4 and rnd.random() < .8:
                    b[:4] = struct.pack("<I", rnd.choice([0, 0, 1]))
                if op == 204 and len(b) >= 12:
                    b[8:12] = bytes(4)
                try:
                    y.sendall(struct.pack("<IBH", len(b) + 7, op, 1) + b)
                except OSError:
                    break
            y.close()
        assert Client(port).look("")["type"] == 0x80

    def together():
        def work(i, errors):
            try:
                x = Client(port)
                for k in range(60):
                    f = x.open_path(f"t{i}", 2 | 0o100 | 0o1000)
                    x.write(f, 0, bytes([i]) * 50000)
                    assert x.read(f, 0, 50000) == bytes([i]) * 50000
                    x.clunk(f)
                x.unlink(0, f"t{i}")
            except Exception as e:
                errors.append(e)

        errors = []
        ts = [threading.Thread(target=work, args=(i, errors)) for i in range(12)]
        [t.start() for t in ts]
        [t.join() for t in ts]
        assert not errors, errors

    def crowd():
        for _ in range(4):
            xs = [Client(port) for _ in range(30 if ZDOS_FILES else 100)]
            assert all(x.look("")["type"] == 0x80 for x in xs)
            for x in xs:
                x.s.close()

    for f in (versions, data, standard, folders, renames, attributes, names, pipelined, broken, together, crowd):
        check(f.__name__, f)
    speed(c)


def speed(c):
    f = c.open_path("speed", 2 | 0o100 | 0o1000)
    part = bytes(1 << 20)[:c.msize - 24]
    t = time.time()
    for i in range(200):
        c.write(f, i * len(part), part)
    w = 200 * len(part) / (time.time() - t) / 1e6
    t = time.time()
    for i in range(200):
        c.read(f, i * len(part), len(part))
    r = 200 * len(part) / (time.time() - t) / 1e6
    t = time.time()
    for i in range(3000):
        c.look("speed")
    print(f"write {w:.0f} MB/s, read {r:.0f} MB/s, {3000 / (time.time() - t):.0f} looks/s")
    c.clunk(f)
    c.unlink(0, "speed")


def local(exe):
    procs = []

    def start(*args):
        p = subprocess.Popen([exe, "-l", "127.0.0.1:0", *args], stderr=subprocess.PIPE, text=True)
        procs.append(p)
        for line in p.stderr:
            if " on 127.0.0.1:" in line:
                threading.Thread(target=p.stderr.read, daemon=True).start()
                return int(line.rsplit(":", 1)[1])
        raise SystemExit("the server didn't start")

    with tempfile.TemporaryDirectory() as top:
        a, b = os.path.join(top, "a"), os.path.join(top, "b")
        os.mkdir(a)
        os.mkdir(b)
        open(os.path.join(top, "secret"), "w").write("secret")
        try:
            port = start("-w", a, "Second=" + b)
            shared(port)

            def links():
                os.symlink("../secret", a + "/file")
                os.symlink("..", a + "/up")
                os.symlink("/", a + "/root")
                os.mkfifo(a + "/pipe")
                for v in (ZDOS, STD):
                    c = Client(port, v)
                    f = c.walk("file")
                    assert c.getattr(f)["type"] == 2
                    fails(40, c.open, f)
                    fails(2, c.walk, "up", "secret")
                    fails(2, c.walk, "root", "etc")
                    fails(95, c.open, c.walk("pipe"))
                c = Client(port)
                fails(1002, c.look, "up/secret")
                fails(1002, c.open_path, "up/new", 1 | 0o100)
                fails(40, c.open_path, "file", 1 | 0o100)
                fails(1002, c.mkdir, 0, "up/new")
                fails(1002, c.rename, 0, "big.bin", 0, "up/new")
                fails(1002, c.unlink, 0, "up/secret", 0x400)
                c.unlink(0, "up", 0x400)
                assert os.path.exists(top + "/secret")

            def shares():
                open(b + "/only-b", "w").close()
                for name in ("Second", "second", "/Second"):
                    assert Client(port, share=name).look("only-b")["size"] == 0
                fails(2, Client(port).look, "only-b")
                fails(2, Client, port, share="third")

            def read_only():
                c = Client(start("R=" + a))
                f = c.walk("big.bin")
                c.open(f)
                assert len(c.read(f, 0, 100)) == 100
                fails(30, c.open_path, "big.bin", 1)
                fails(30, c.open_path, "new", 0o100)
                fails(30, c.mkdir, 0, "new")
                fails(30, c.unlink, 0, "big.bin")
                fails(30, c.rename, 0, "big.bin", 0, "x")
                fails(30, c.setattr, f, 8)
                fails(30, c.call, 122, struct.pack("<I", f))

            def key():
                k = "correct horse battery"
                open(top + "/key", "w").write(k + "\n")
                p = start("-k", top + "/key", "K=" + a)
                for name in ("K", "k", ""):
                    assert Client(p, share=name, key=k).look("big.bin")["size"] > 0
                assert Client(p, attach=False).shares(k) == {"K": False}
                fails(13, Client(p, attach=False).shares)
                fails(2, Client, p, share="nothing", key=k)
                fails(13, Client, p, share="K")
                drop(lambda: Client(p, share="K", key="wrong"))
                fails(13, Client, p, share="nothing")
                r = subprocess.run([exe, "-l", "0.0.0.0:0", a], capture_output=True, text=True)
                assert r.returncode == 1 and "--no-key" in r.stderr
                open(top + "/key", "w").write("7 chars\n")
                r = subprocess.run([exe, "-k", top + "/key", a], capture_output=True, text=True)
                assert r.returncode == 1 and "8 characters" in r.stderr
                open(top + "/key", "w").write("8 chars!\n")
                assert Client(start("-k", top + "/key", "K=" + a), share="K", key="8 chars!")

            def handles():
                pid = procs[0].pid
                time.sleep(.5)
                before = len(os.listdir(f"/proc/{pid}/fd"))
                assert before < 12, before
                xs = [Client(port) for _ in range(30)]
                for x in xs:
                    for i in range(50):
                        x.open_path("big.bin")
                del x
                xs.clear()
                time.sleep(.5)
                assert len(os.listdir(f"/proc/{pid}/fd")) == before
                rss = int(open(f"/proc/{pid}/statm").read().split()[1]) * 4096 >> 20
                assert rss < 64, rss

            def owners():
                dirs = []
                for name, uid, gid in (("one", 1001, 1002), ("two", 1003, 1004)):
                    d = os.path.join(top, name)
                    os.mkdir(d)
                    open(d + "/roots", "w").close()
                    os.chmod(d + "/roots", 0o600)
                    os.chown(d, uid, gid)
                    dirs.append(d)
                c = Client(start("-w", *dirs), share="one")
                c.attach("two", fid=900)
                for _ in range(2):
                    for i, fid in enumerate((0, 900)):
                        c.clunk(c.open_path("f", 0o102, fid=fid))
                        c.mkdir(fid, "d")
                        for n in ("f", "d"):
                            x = os.stat(f"{dirs[i]}/{n}")
                            assert (x.st_uid, x.st_gid) == (1001 + 2 * i, 1002 + 2 * i), x
                        fails(13, c.open_path, "roots", fid=fid)
                        c.unlink(fid, "f")
                        c.unlink(fid, "d", 0x200)

            for f in (links, shares, read_only, key, handles) + ((owners,) if os.geteuid() == 0 else ()):
                check(f.__name__, f)
            check("running", lambda: [p.poll() is None or 1 / 0 for p in procs])
        finally:
            for p in procs:
                p.kill()


if __name__ == "__main__":
    if sys.argv[1:2] == ["--remote"]:
        WINDOWS = "--windows" in sys.argv
        ZDOS_FILES = "--zdos" in sys.argv
        shared(int(sys.argv[2]))
    else:
        local(sys.argv[1] if len(sys.argv) > 1 else os.path.join(HERE, "../build/p9srv"))
    print("failed:", failed)
    sys.exit(failed > 0)
