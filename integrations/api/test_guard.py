"""
Self-test of the write guard (testkit/orbit_testkit.py).

Run it with:
    uv run python test_guard.py

It never goes near the real Orbit folder: it protects a temporary folder and
checks that every kind of write into it raises BEFORE anything is created.
"""

import io
import os
import shutil
import sys
import tempfile
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "testkit"))
import orbit_testkit as testkit  # installs the write guard: keep it before product code

testkit.QUIET = (
    True  # the guard prints each violation; here we trigger dozens on purpose
)

with tempfile.TemporaryDirectory() as tmp:
    fake_orbit = Path(tmp) / "Application Support" / "Orbit"
    fake_inbox = fake_orbit / "Inbox"
    outside = Path(tmp) / "outside"
    outside.mkdir()
    (Path(tmp) / "Application Support").mkdir()
    fake_orbit.mkdir()
    fake_inbox.mkdir()
    existing = fake_inbox / "existing.json"
    existing.write_text("{}")  # created BEFORE protecting: it is "Orbit's own" file
    (outside / "src.tmp").write_text("x")  # something to move INTO the folder
    (outside / "srcdir").mkdir()
    (outside / "srcdir" / "f").write_text("y")
    (fake_inbox / "subdir").mkdir()  # "Orbit's own" subfolder with a file
    (fake_inbox / "subdir" / "inner.json").write_text("{}")
    testkit.protect(fake_orbit)
    dir_fd = os.open(fake_inbox, os.O_RDONLY)  # a READ-only fd on the protected folder

    def before():
        return sorted(
            (str(p), p.stat().st_mode, p.stat().st_size, p.stat().st_mtime_ns)
            for p in fake_orbit.rglob("*")
        ) + [("outside", sorted(os.listdir(outside)))]

    snapshot = before()
    attempts = {
        "Path.write_text": lambda: (fake_inbox / "a.json").write_text("x"),
        "Path.write_bytes": lambda: (fake_inbox / "a.json").write_bytes(b"x"),
        "Path.open('w')": lambda: (fake_inbox / "a.json").open("w"),
        "Path.mkdir": lambda: (fake_inbox / "sub").mkdir(),
        "Path.mkdir(parents)": lambda: (fake_orbit / "x" / "y").mkdir(parents=True),
        "Path.touch": lambda: (fake_inbox / "a.json").touch(),
        "Path.replace (dst)": lambda: (outside / "src.tmp").replace(
            fake_inbox / "a.json"
        ),
        "Path.rename (src)": lambda: existing.rename(outside / "moved.json"),
        "Path.unlink": lambda: existing.unlink(),
        "builtins.open('w')": lambda: open(fake_inbox / "a.json", "w"),
        "builtins.open('a')": lambda: open(str(fake_inbox / "a.json"), "a"),
        "builtins.open('x')": lambda: open(fake_inbox / "b.json", "x"),
        "builtins.open('r+')": lambda: open(existing, "r+"),
        "os.open(O_CREAT)": lambda: os.open(
            fake_inbox / "a.json", os.O_CREAT | os.O_WRONLY
        ),
        "os.replace (dst)": lambda: os.replace(
            outside / "src.tmp", fake_inbox / "a.json"
        ),
        "os.rename (src)": lambda: os.rename(existing, outside / "moved.json"),
        "os.remove": lambda: os.remove(existing),
        "os.mkdir": lambda: os.mkdir(fake_inbox / "d"),
        "os.makedirs": lambda: os.makedirs(fake_orbit / "m" / "n"),
        "relative path through ..": lambda: (
            fake_inbox / ".." / "Inbox" / "a.json"
        ).write_text("x"),
        # links, permissions, truncation, special files
        "os.link (dst)": lambda: os.link(outside / "src.tmp", fake_inbox / "l.json"),
        "os.link (src, dst outside)": lambda: os.link(existing, outside / "l2.json"),
        "os.symlink": lambda: os.symlink(outside / "src.tmp", fake_inbox / "s.json"),
        "os.truncate": lambda: os.truncate(existing, 0),
        "os.chmod": lambda: os.chmod(existing, 0o600),
        "os.utime": lambda: os.utime(existing, (0, 0)),
        "os.mkfifo": lambda: os.mkfifo(fake_inbox / "fifo"),
        "Path.chmod": lambda: existing.chmod(0o600),
        "Path.symlink_to": lambda: (fake_inbox / "s2.json").symlink_to(
            outside / "src.tmp"
        ),
        "Path.hardlink_to": lambda: (fake_inbox / "h.json").hardlink_to(
            outside / "src.tmp"
        ),
        "Path.touch (new file)": lambda: (fake_inbox / "t.json").touch(),
        "Path.touch (existing)": lambda: existing.touch(),
        # io.FileIO in every writing mode
        "io.FileIO('w')": lambda: io.FileIO(fake_inbox / "f.json", "w"),
        "io.FileIO('a')": lambda: io.FileIO(str(fake_inbox / "f.json"), "a"),
        "io.FileIO('x')": lambda: io.FileIO(fake_inbox / "f.json", "x"),
        "io.FileIO('r+')": lambda: io.FileIO(existing, "r+"),
        # dir_fd calls: the name is relative to a directory fd
        "os.rename (src_dir_fd)": lambda: os.rename(
            "existing.json", str(outside / "moved.json"), src_dir_fd=dir_fd
        ),
        "os.rename (dst_dir_fd)": lambda: os.rename(
            outside / "src.tmp", "in.json", dst_dir_fd=dir_fd
        ),
        "os.replace (dst_dir_fd)": lambda: os.replace(
            outside / "src.tmp", "in.json", dst_dir_fd=dir_fd
        ),
        "os.unlink (dir_fd)": lambda: os.unlink("existing.json", dir_fd=dir_fd),
        "os.remove (dir_fd)": lambda: os.remove("existing.json", dir_fd=dir_fd),
        "os.mkdir (dir_fd)": lambda: os.mkdir("made", dir_fd=dir_fd),
        "os.rmdir (dir_fd)": lambda: os.rmdir("subdir", dir_fd=dir_fd),
        "os.open write (dir_fd)": lambda: os.open(
            "new.json", os.O_WRONLY | os.O_CREAT, dir_fd=dir_fd
        ),
        "os.chmod (dir_fd)": lambda: os.chmod("existing.json", 0o600, dir_fd=dir_fd),
        "os.symlink (dir_fd)": lambda: os.symlink(
            str(outside / "src.tmp"), "sl.json", dir_fd=dir_fd
        ),
        # shutil
        "shutil.rmtree (the folder)": lambda: shutil.rmtree(fake_inbox),
        "shutil.rmtree (a subfolder)": lambda: shutil.rmtree(fake_inbox / "subdir"),
        "shutil.rmtree (the whole Orbit)": lambda: shutil.rmtree(fake_orbit),
        "shutil.move into": lambda: shutil.move(
            str(outside / "src.tmp"), str(fake_inbox / "mv.json")
        ),
        "shutil.copytree into": lambda: shutil.copytree(
            outside / "srcdir", fake_inbox / "tree"
        ),
    }
    for name, attempt in attempts.items():
        try:
            attempt()
        except testkit.RealOrbitWriteError as error:
            assert "test tried to write to the real Orbit folder" in str(error), name
        else:
            raise AssertionError(f"the guard let this write through: {name}")
        assert before() == snapshot, (
            f"{name}: something was written before the guard fired"
        )
        assert existing.read_text() == "{}"
        assert (outside / "src.tmp").exists() and not (outside / "moved.json").exists()

    # Reading through a read-only fd, or a read-only open, still works.
    assert os.stat("existing.json", dir_fd=dir_fd).st_size == 2
    with open(existing) as handle:
        assert handle.read() == "{}"
    assert io.FileIO(existing, "r").read() == b"{}"

    # A symlink pointing into the protected folder is resolved, not trusted.
    link = outside / "link"
    link.symlink_to(fake_inbox)
    try:
        (link / "a.json").write_text("x")
    except testkit.RealOrbitWriteError:
        pass
    else:
        raise AssertionError("a symlink into the protected folder bypassed the guard")

    # Reads and writes elsewhere still work.
    assert existing.read_text() == "{}"
    assert list(fake_inbox.glob("*.json")) == [existing]
    (outside / "ok.txt").write_text("fine")
    assert (outside / "ok.txt").read_text() == "fine"
    os.replace(outside / "ok.txt", outside / "ok2.txt")
    assert len(testkit.VIOLATIONS) >= len(attempts)

    # Removing the (outside) symlink itself is fine: it does not touch the folder.
    link.unlink()
    assert not link.exists() and existing.exists()

    # shutil.rmtree refuses to empty the folder, and nothing is left half-done.
    try:
        shutil.rmtree(fake_inbox)
    except testkit.RealOrbitWriteError:
        pass
    else:
        raise AssertionError("shutil.rmtree emptied the protected folder")
    assert existing.read_text() == "{}" and (fake_inbox / "subdir" / "inner.json").exists()

    # Clean up our own temp folder: unprotect it first, or the guard (rightly)
    # refuses to delete it.
    os.close(dir_fd)
    testkit.unprotect(fake_orbit)

# The real folders are protected by default, for $HOME and for the passwd home.
for root in testkit.REAL_ORBIT_ROOTS:
    assert testkit._is_protected(root / "Inbox" / "x.json")
    assert testkit._is_protected(root)
    assert not testkit._is_protected(Path(str(root) + "2") / "x.json"), (
        "Orbit2 is not Orbit"
    )
assert not testkit._is_protected(Path(tempfile.gettempdir()) / "x.json")

# The Env's check of the REAL inbox only fails on NEW .json/.tmp entries.
new = testkit._new_real_inbox_orders
before = {"I": {"old.json", "Failed"}}
assert new(before, {"I": {"old.json", "Failed"}}) == []
assert new(before, {"I": {"Failed"}}) == [], "Orbit consuming an old file is fine"
assert new(before, {"I": {"old.json", "Failed", ".DS_Store"}}) == []
assert new(before, {"I": {"old.json", "Failed", "Failed/x.json"}}) == ["I/Failed/x.json"]
assert new(before, {"I": {"old.json", "n.json"}}) == ["I/n.json"]
assert new(before, {"I": {"old.json", "n.tmp"}}) == ["I/n.tmp"]
assert new({"I": None}, {"I": {"n.json"}}) == ["I/n.json"], "folder created during the run"
assert new({"I": None}, {"I": set()}) == []
assert new({"I": {"a.json"}}, {"I": None}) == []
print("write guard OK")
