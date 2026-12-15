"""
Self-test of the write guard (testkit/orbit_testkit.py).

Run it with:
    uv run python test_guard.py

It never goes near the real Orbit folder: it protects a temporary folder and
checks that every kind of write into it raises BEFORE anything is created.
"""

import os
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
    testkit.protect(fake_orbit)

    def before():
        return sorted(str(p) for p in fake_orbit.rglob("*"))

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

# The real folders are protected by default, for $HOME and for the passwd home.
for root in testkit.REAL_ORBIT_ROOTS:
    assert testkit._is_protected(root / "Inbox" / "x.json")
    assert testkit._is_protected(root)
    assert not testkit._is_protected(Path(str(root) + "2") / "x.json"), (
        "Orbit2 is not Orbit"
    )
assert not testkit._is_protected(Path(tempfile.gettempdir()) / "x.json")
print("write guard OK")
