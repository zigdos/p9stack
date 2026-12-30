#!/usr/bin/env python3
"""mount.py: tests p9mount with a p9srv (Linux, without root)"""
import concurrent.futures, errno, hashlib, os, random, shutil, subprocess, sys, tempfile, time, traceback

HERE = os.path.dirname(os.path.abspath(__file__))
BUILD = os.path.join(HERE, "../build")
KEY = "a key for the tests"
failed = 0


def check(f):
    global failed
    try:
        f()
        print("PASS", f.__name__, flush=True)
    except Exception:
        failed += 1
        print("FAIL", f.__name__, flush=True)
        traceback.print_exc()


def fails(number, f, *a, **k):
    try:
        f(*a, **k)
    except OSError as e:
        assert e.errno == number, f"{e}, not {errno.errorcode[number]}"
        return
    raise AssertionError(f"no error, wanted {errno.errorcode[number]}")


def write(path, data):
    with open(path, "wb") as f:
        f.write(data)


def read(path):
    with open(path, "rb") as f:
        return f.read()


top = tempfile.mkdtemp(prefix="p9mount-")
data, ro, mnt, every, keyfile = (os.path.join(top, x) for x in ("data", "ro", "mnt", "every", "key"))
for d in (data, ro, mnt, every):
    os.mkdir(d)
write(keyfile, KEY.encode())
port = random.randrange(20000, 40000)


def server(*options):
    p = subprocess.Popen([f"{BUILD}/p9srv", "-q", "-l", f"127.0.0.1:{port}", "-k", keyfile, *options, f"Data={data}", f"Other={ro}"])
    time.sleep(0.3)
    return p


def mount(address, folder, *options):
    return subprocess.run([f"{BUILD}/p9mount", *options, f"9p://127.0.0.1:{port}{address}", folder], capture_output=True, text=True, timeout=20)


def unmount(folder):
    return subprocess.run([f"{BUILD}/p9mount", "-u", folder], capture_output=True, timeout=20).returncode


def files():
    blob = os.urandom(5_000_001)
    write(f"{mnt}/a.bin", blob)
    assert read(f"{data}/a.bin") == blob == read(f"{mnt}/a.bin")
    write(f"{data}/empty", b"")
    assert read(f"{mnt}/empty") == b""
    with open(f"{mnt}/a.bin", "r+b") as f:
        f.seek(70_000)
        f.write(b"here")
        f.seek(69_999)
        assert f.read(6)[1:5] == b"here"
        f.truncate(100_000)
        assert os.fstat(f.fileno()).st_size == 100_000
    assert os.stat(f"{data}/a.bin").st_size == 100_000
    with open(f"{mnt}/log", "a") as f:
        f.write("one\n")
    with open(f"{mnt}/log", "a") as f:
        f.write("two\n")
        f.flush()
        os.fsync(f.fileno())
    assert read(f"{data}/log") == b"one\ntwo\n"
    fails(errno.EEXIST, os.open, f"{mnt}/log", os.O_CREAT | os.O_EXCL | os.O_WRONLY)
    fails(errno.ENOENT, open, f"{mnt}/none")


def names():
    os.makedirs(f"{mnt}/d/e/f")
    write(f"{mnt}/d/e/f/x", b"x")
    fails(errno.ENOTEMPTY, os.rmdir, f"{mnt}/d")
    fails(errno.EISDIR, open, f"{mnt}/d", "w")
    with open(f"{mnt}/d/e/f/x", "rb") as f:
        os.rename(f"{mnt}/d", f"{mnt}/g")
        assert f.read() == b"x"
        assert os.fstat(f.fileno()).st_size == 1
    assert read(f"{mnt}/g/e/f/x") == b"x" and not os.path.exists(f"{mnt}/d")
    write(f"{mnt}/g/y", b"other")
    os.replace(f"{mnt}/g/y", f"{mnt}/g/e/f/x")
    assert read(f"{mnt}/g/e/f/x") == b"other"
    name = "Grüße, Ω 'x' " + "n" * 200
    write(f"{mnt}/{name}", b"1")
    assert name in os.listdir(mnt) and name in os.listdir(data)
    fails(errno.ENAMETOOLONG, open, f"{mnt}/{'n' * 256}", "w")
    fails(errno.EPERM, os.symlink, "a", f"{mnt}/link")
    os.symlink("a.bin", f"{data}/link2")
    assert os.readlink(f"{mnt}/link2") == "a.bin" and os.stat(f"{mnt}/link2").st_size == 100_000
    shutil.rmtree(f"{mnt}/g")
    assert not os.path.exists(f"{data}/g")


def deleted():
    with open(f"{mnt}/gone", "w+b") as f:
        f.write(b"still here")
        f.flush()
        os.unlink(f"{mnt}/gone")
        assert not os.path.exists(f"{mnt}/gone")
        f.seek(0)
        assert f.read() == b"still here" and os.fstat(f.fileno()).st_size == 10
        write(f"{mnt}/gone", b"new")
        f.seek(0)
        assert f.read() == b"still here"
    assert read(f"{mnt}/gone") == b"new"


def attributes():
    p = f"{mnt}/log"
    os.chmod(p, 0o640)
    os.utime(p, ns=(10**18 + 5, 10**18 + 7))
    x, y = os.stat(p), os.stat(f"{data}/log")
    assert x.st_mode == y.st_mode == 0o100640, oct(x.st_mode)
    assert x.st_mtime_ns == y.st_mtime_ns == 10**18 + 7 and x.st_atime_ns == 10**18 + 5
    assert x.st_uid == os.getuid() and x.st_ino != os.stat(f"{mnt}/a.bin").st_ino
    os.truncate(p, 3)
    assert os.stat(p).st_size == 3
    os.chown(p, os.getuid(), os.getgid())
    fails(errno.EPERM, os.chown, p, 1, 1)
    a, b = os.statvfs(mnt), os.statvfs(data)
    assert a.f_blocks * a.f_frsize == b.f_blocks * b.f_frsize and a.f_blocks > 0


def many():
    os.mkdir(f"{data}/many")
    for i in range(5000):
        open(f"{data}/many/file {i}", "w").close()
    assert sorted(os.listdir(f"{mnt}/many")) == sorted(os.listdir(f"{data}/many"))
    assert sum(e.is_file() and e.stat().st_size == 0 for e in os.scandir(f"{mnt}/many")) == 5000
    shutil.rmtree(f"{mnt}/many")
    assert not os.path.exists(f"{data}/many")


def together():
    def one(i):
        blob = random.Random(i).randbytes(1_500_000 + i)
        for _ in range(3):
            write(f"{mnt}/t{i}", blob)
            assert read(f"{mnt}/t{i}") == blob
        os.unlink(f"{mnt}/t{i}")

    with concurrent.futures.ThreadPoolExecutor(8) as pool:
        list(pool.map(one, range(16)))


def outside():
    write(f"{data}/seen", b"1")
    assert read(f"{mnt}/seen") == b"1"
    time.sleep(1.1)
    write(f"{data}/seen", b"another")
    time.sleep(1.1)
    assert read(f"{mnt}/seen") == b"another"


def programs():
    run = lambda *a, **k: subprocess.run(a, check=True, capture_output=True, timeout=50, **k)
    run("cp", "-a", os.path.join(HERE, "../src"), f"{mnt}/src")
    run("diff", "-r", os.path.join(HERE, "../src"), f"{mnt}/src")
    run("tar", "cf", f"{mnt}/src.tar", "-C", mnt, "src")
    run("tar", "xf", f"{mnt}/src.tar", "-C", f"{mnt}/src")
    run("diff", "-r", f"{data}/src/src/p9srv", os.path.join(HERE, "../src/p9srv"))
    env = dict(os.environ, GIT_CONFIG_GLOBAL="/dev/null", GIT_CONFIG_SYSTEM="/dev/null")
    git = lambda *a: run("git", "-c", "user.name=t", "-c", "user.email=t@t", *a, cwd=f"{mnt}/src", env=env)
    git("init", "-q")
    git("add", ".")
    git("commit", "-qm", "x")
    git("fsck")
    run("sqlite3", f"{mnt}/x.db", "create table t(a); insert into t values(1),(2); delete from t where a=1; pragma integrity_check;")


def speed():
    big = os.urandom(1 << 20) * 256
    write(f"{data}/big", big)
    t = time.time()
    with open(f"{mnt}/big", "rb") as f:
        h = hashlib.md5()
        while x := f.read(1 << 20):
            h.update(x)
    r = time.time() - t
    assert h.digest() == hashlib.md5(big).digest()
    t = time.time()
    write(f"{mnt}/big2", big)
    w = time.time() - t
    assert read(f"{data}/big2") == big
    print(f"  read {256 / r:.0f} MB/s, written {256 / w:.0f} MB/s")
    os.unlink(f"{data}/big")
    os.unlink(f"{data}/big2")


def again():
    global srv
    write(f"{mnt}/kept", b"k" * 300_000)
    with open(f"{mnt}/kept", "rb") as f:
        assert f.read(10) == b"k" * 10
        srv.kill()
        srv.wait()
        time.sleep(1.1)
        fails(errno.EIO, os.stat, f"{mnt}/kept")
        srv = server("-w")
        time.sleep(2.1)
        f.seek(200_000)
        assert f.read(5) == b"kkkkk"
        assert os.stat(f"{mnt}/kept").st_size == 300_000


def all_shares():
    assert mount("", every, "-k", keyfile).returncode == 0
    try:
        assert sorted(os.listdir(every)) == ["Data", "Other"]
        assert sorted(os.listdir(f"{every}/Data")) == sorted(os.listdir(data))
        write(f"{every}/Other/x", b"y")
        assert read(f"{ro}/x") == b"y"
        fails(errno.EROFS, os.mkdir, f"{every}/new")
        fails(errno.EXDEV, os.rename, f"{every}/Other/x", f"{every}/Data/x")
    finally:
        assert unmount(every) == 0


def refused():
    for address, options, words in (("/Data", (), "key"), ("/None", ("-k", keyfile), "No such"), ("/Data/log", ("-k", keyfile), "not a folder")):
        x = mount(address, every, *options)
        assert x.returncode == 1 and words in x.stderr, x.stderr


def read_only():
    assert mount("/Data", every, "-r", "-k", keyfile).returncode == 0
    try:
        assert read(f"{every}/kept")[:1] == b"k"
        fails(errno.EROFS, open, f"{every}/new", "w")
    finally:
        assert unmount(every) == 0


srv = server("-w")
try:
    x = mount("/Data", mnt, "-k", keyfile)
    assert x.returncode == 0, x.stderr
    for f in (files, names, deleted, attributes, many, together, outside, programs, speed, again, all_shares, refused, read_only):
        check(f)
finally:
    left = unmount(mnt)
    print("PASS unmounted" if left == 0 else "FAIL unmounted")
    failed += left != 0
    srv.kill()
    if left == 0:
        shutil.rmtree(top)
print("failed:", failed)
sys.exit(failed > 0)
