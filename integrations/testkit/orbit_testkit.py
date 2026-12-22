"""
orbit_testkit.py: shared helper for the api/ and mcp/ test scripts.

Importing this module INSTALLS THE WRITE GUARD, so every test script imports it
first, before any product code:

    sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "testkit"))
    import orbit_testkit as testkit   # installs the guard; keep it first

It gives the tests three things:

1. The write guard. Any write whose resolved target is under
   ~/Library/Application Support/Orbit raises RealOrbitWriteError BEFORE
   anything is written. The guard patches pathlib.Path (write_text,
   write_bytes, open, mkdir, touch, replace, rename, unlink, rmdir, chmod,
   lchmod, symlink_to, hardlink_to), os (open with write flags, mkdir,
   makedirs, replace, rename, remove, unlink, rmdir, link, symlink, truncate,
   chmod, chown, utime, mkfifo, mknod, ftruncate, fchmod, fchown), builtins.open /
   io.open in write, append, create or update mode, and io.FileIO in those
   modes. Every os function that takes dir_fd (or an fd instead of a path) is
   resolved to the real path first (fcntl F_GETPATH on macOS, /proc or
   /dev/fd on Linux), so shutil.rmtree, which works through directory file
   descriptors, cannot empty a protected folder either. An fd whose path
   cannot be resolved is not under the protected folder (it has no path), so
   it is let through.
   Both $HOME and the home from the password database are protected, so a
   test run with a fake HOME is still protected from the real folder.
   RealOrbitWriteError derives from BaseException on purpose: a product
   `except Exception` cannot swallow it. Every violation is also recorded and
   re-checked when the Env exits.
2. The fixture data. FIXTURE_ISSUES (the export): codes that do not exist in
   Orbit's real naming (TST-n), all statuses and priorities, with and without
   due date, a code that is a prefix of another (TST-1 / TST-10), and more than
   10 distinct mixed-case project names with duplicates; every row carries its
   "workspace" and it agrees with FIXTURE_STRUCTURE (checked at import).
   FIXTURE_STRUCTURE (structure.json): mixed-case workspaces and projects, the
   same project name in several workspaces, and an empty workspace.
3. Env: a context manager that writes the fixture export to a temp dir, gives
   a temp inbox and a "trap" dir, lets the tests patch module-level constants,
   cleans everything up, and finally checks that no NEW .json/.tmp entry
   appeared in the real Inbox folder during the run (Orbit itself may consume
   old files or create .DS_Store while a test runs: that is not the test's
   doing) and that nothing landed in the trap.
"""

import builtins
import copy
import fcntl
import _io
import io
import json
import os
import pathlib
import pwd
import sys
import tempfile
from contextlib import contextmanager

# ---------------------------------------------------------------- the guard


class RealOrbitWriteError(BaseException):
    """A test tried to write to the real Orbit folder."""


def _home_dirs():
    homes = {os.path.expanduser("~"), pwd.getpwuid(os.getuid()).pw_dir}
    return homes


def _norm(path):
    path = os.fsdecode(os.fspath(path))
    return os.path.realpath(os.path.abspath(path)).casefold()


PROTECTED = []  # normalized roots under which writes are forbidden
VIOLATIONS = []  # every violation seen (also re-checked at Env exit)
QUIET = False  # the guard self-test sets it, to keep its output readable
EVENTS = []  # (op, paths) of every guarded operation, see record_writes()


def protect(path):
    """Add one more protected root (the self-test uses it with a temp dir)."""
    PROTECTED.append(_norm(path))


def unprotect(path):
    """Remove a root added with protect() (the self-test does it before it
    deletes its temp folder, which the guard would otherwise refuse to empty)."""
    PROTECTED.remove(_norm(path))


for _home in _home_dirs():
    protect(os.path.join(_home, "Library", "Application Support", "Orbit"))

REAL_ORBIT_ROOTS = [
    pathlib.Path(h) / "Library" / "Application Support" / "Orbit" for h in _home_dirs()
]


def _norm_entry(path):
    """Like _norm, but the LAST component is not resolved: removing or
    replacing a symlink touches the link, not what it points to."""
    path = os.path.abspath(os.fsdecode(os.fspath(path)))
    head, tail = os.path.split(path)
    return os.path.join(os.path.realpath(head), tail).casefold()


def _is_protected(path, entry=False):
    target = _norm_entry(path) if entry else _norm(path)
    return any(target == r or target.startswith(r + os.sep) for r in PROTECTED)


def _check(op, *paths, entries=()):
    """Log the operation and raise if any of the paths is protected.

    - paths: files the operation reads through or writes to (symlinks followed).
    - entries: directory entries the operation creates, removes or replaces
      (a symlink in that position is the entry itself, not its target).
    """
    kinds = {"path": [p for p in paths], "entry": [p for p in entries]}
    flat = [
        (p, kind == "entry")
        for kind, group in kinds.items()
        for p in group
        if isinstance(p, (str, bytes, os.PathLike))
    ]
    EVENTS.append(
        (op, tuple((_norm_entry(p) if e else _norm(p)) for p, e in flat))
    )
    for p, is_entry in flat:
        if _is_protected(p, entry=is_entry):
            message = f"test tried to write to the real Orbit folder: {os.fsdecode(os.fspath(p))}"
            VIOLATIONS.append(message)
            if not QUIET:
                print(message, file=sys.stderr, flush=True)
            raise RealOrbitWriteError(message)


def _writes(mode):
    return any(c in mode for c in "wax+")


ENTRY_FUNCTIONS = {"mkdir", "makedirs", "remove", "unlink", "rmdir", "mkfifo", "mknod"}


def _fd_path(fd):
    """Path of an open file descriptor, or None if it cannot be resolved."""
    try:
        if hasattr(fcntl, "F_GETPATH"):  # macOS
            raw = fcntl.fcntl(fd, fcntl.F_GETPATH, b"\0" * 1024)
            return os.fsdecode(raw.split(b"\0", 1)[0]) or None
        return os.readlink(f"/proc/self/fd/{fd}")  # Linux
    except (OSError, ValueError, TypeError):
        return None


def _target(path, dir_fd=None):
    """The real path an os call will touch.

    - an int is a file descriptor: its own path;
    - a relative path with a dir_fd: resolved against that directory.
    Returns None when it cannot be resolved (the fd has no path).
    """
    if isinstance(path, int):
        return _fd_path(path)
    if dir_fd is not None and isinstance(path, (str, bytes, os.PathLike)):
        text = os.fsdecode(os.fspath(path))
        if not os.path.isabs(text):
            base = _fd_path(dir_fd)
            return None if base is None else os.path.join(base, text)
    return path


_O_WRITE = os.O_WRONLY | os.O_RDWR | os.O_CREAT | os.O_APPEND | os.O_TRUNC


# Path methods that create / remove / replace the entry itself (a symlink is not followed).
ENTRY_METHODS = {
    "mkdir", "unlink", "rmdir", "replace", "rename", "symlink_to", "hardlink_to",
}


def _wrap_path_method(name, op=None):
    original = getattr(pathlib.Path, name)

    def wrapper(self, *args, **kwargs):
        # replace / rename: the target is a destination too.
        extra = args[:1] if name in ("replace", "rename", "hardlink_to") else ()
        if name in ENTRY_METHODS:
            _check(op or name, entries=(self, *extra))
        else:
            _check(op or name, self, *extra)
        return original(self, *args, **kwargs)

    wrapper.__name__ = name
    setattr(pathlib.Path, name, wrapper)


def _wrap_open(owner, name):
    original = getattr(owner, name)

    def wrapper(file, mode="r", *args, **kwargs):
        if _writes(mode):
            _check("open-write", file)
        return original(file, mode, *args, **kwargs)

    setattr(owner, name, wrapper)


def _install():
    for name in (
        "write_text",
        "write_bytes",
        "mkdir",
        "touch",
        "replace",
        "rename",
        "unlink",
        "rmdir",
        "chmod",
        "lchmod",
        "symlink_to",
        "hardlink_to",
    ):
        if hasattr(pathlib.Path, name):
            _wrap_path_method(name)

    original_path_open = pathlib.Path.open

    def path_open(self, mode="r", *args, **kwargs):
        if _writes(mode):
            _check("open-write", self)
        return original_path_open(self, mode, *args, **kwargs)

    pathlib.Path.open = path_open

    _wrap_open(builtins, "open")
    _wrap_open(io, "open")

    def replace_os(name, wrapper):
        """Install the wrapper and keep it in os.supports_* like the original
        (shutil and others pick their implementation from those sets)."""
        original = getattr(os, name)
        wrapper.__name__ = name
        for supported in (
            os.supports_dir_fd,
            os.supports_fd,
            os.supports_follow_symlinks,
            os.supports_effective_ids,
        ):
            if original in supported:
                supported.add(wrapper)
        setattr(os, name, wrapper)

    original_os_open = os.open

    def os_open(path, flags, *args, **kwargs):
        if flags & _O_WRITE:
            _check("os.open-write", _target(path, kwargs.get("dir_fd")))
        return original_os_open(path, flags, *args, **kwargs)

    replace_os("open", os_open)

    # Two paths, each with its own dir_fd.
    for name in ("replace", "rename"):

        def two_paths(src, dst, *args, _original=getattr(os, name), _name=name, **kwargs):
            _check(
                f"os.{_name}",
                entries=(
                    _target(src, kwargs.get("src_dir_fd")),
                    _target(dst, kwargs.get("dst_dir_fd")),
                ),
            )
            return _original(src, dst, *args, **kwargs)

        replace_os(name, two_paths)

    original_link = os.link

    def os_link(src, dst, *args, **kwargs):
        _check(
            "os.link",
            _target(src, kwargs.get("src_dir_fd")),
            entries=(_target(dst, kwargs.get("dst_dir_fd")),),
        )
        return original_link(src, dst, *args, **kwargs)

    replace_os("link", os_link)

    original_symlink = os.symlink

    def os_symlink(src, dst, *args, **kwargs):
        # src is only the text of the link; dst is the entry that gets created.
        _check("os.symlink", entries=(_target(dst, kwargs.get("dir_fd")),))
        return original_symlink(src, dst, *args, **kwargs)

    replace_os("symlink", os_symlink)

    # Everything else that takes a path (or an fd) as its first argument and
    # changes the file system.
    for name in (
        "mkdir",
        "makedirs",
        "remove",
        "unlink",
        "rmdir",
        "truncate",
        "chmod",
        "chown",
        "lchmod",
        "lchown",
        "chflags",
        "lchflags",
        "utime",
        "mkfifo",
        "mknod",
        "setxattr",
        "removexattr",
    ):
        if not hasattr(os, name):
            continue

        def one_path(path, *args, _original=getattr(os, name), _name=name, **kwargs):
            target = _target(path, kwargs.get("dir_fd"))
            if _name in ENTRY_FUNCTIONS:
                _check(f"os.{_name}", entries=(target,))
            else:
                _check(f"os.{_name}", target)
            return _original(path, *args, **kwargs)

        replace_os(name, one_path)

    for name in ("ftruncate", "fchmod", "fchown"):
        if not hasattr(os, name):
            continue

        def one_fd(fd, *args, _original=getattr(os, name), _name=name, **kwargs):
            _check(f"os.{_name}", _fd_path(fd))
            return _original(fd, *args, **kwargs)

        replace_os(name, one_fd)

    # io.FileIO opens a file by itself (not through os.open or builtins.open).
    original_fileio = io.FileIO

    class GuardedFileIO(original_fileio):
        def __init__(self, file, mode="r", *args, **kwargs):
            if _writes(mode):
                _check("FileIO-write", _target(file))
            super().__init__(file, mode, *args, **kwargs)

    GuardedFileIO.__name__ = "FileIO"
    GuardedFileIO.__qualname__ = "FileIO"
    io.FileIO = GuardedFileIO
    _io.FileIO = GuardedFileIO


if not getattr(os, "_orbit_guard_installed", False):
    _install()
    os._orbit_guard_installed = True


@contextmanager
def record_writes():
    """Capture the guarded operations done inside the block, as (op, paths)."""
    start = len(EVENTS)
    captured = []
    try:
        yield captured
    finally:
        captured.extend(EVENTS[start:])


# ---------------------------------------------------------- the fixture data


def _issue(
    code, workspace, project, status, priority, due_date=None, labels=(), title=None
):
    return {
        "code": code,
        "title": title or f"Fixture {code}",
        "project": project,
        "workspace": workspace,
        "details": f"details of {code}",
        "solution": "",
        "status": status,
        "priority": priority,
        "due_date": due_date,
        "labels": list(labels),
        "created_at": "2026-11-06T09:00:00Z",
        "updated_at": "2026-11-06T10:30:00Z",
    }


# TST-10 and TST-11 come BEFORE TST-1 on purpose: a "startswith" or "contains"
# lookup of "TST-1" would then return TST-10 instead of TST-1.
FIXTURE_ISSUES = [
    _issue("TST-10", "Kleva", "beta", "inProgress", 2, "2026-11-10", ["bug", "api"]),
    _issue("TST-11", "personal", "Beta", "done", 3, None, ["done"]),
    _issue("TST-1", "Kleva", "Alpha", "backlog", 0),
    _issue("TST-2", "personal", "alpha", "todo", 1, "2026-11-20", ["api"]),
    _issue("TST-3", "Kleva", "Alpha", "cancelled", 4, "2026-12-01", ["x"]),
    _issue("TST-4", "Side Projects", "alpha team", "backlog", 2),
    _issue("TST-5", "Kleva", "Zulu", "todo", 3),
    _issue("TST-6", "personal", "zeta", "inProgress", 1),
    _issue("TST-7", "Side Projects", "Echo", "done", 0),
    _issue("TST-8", "Kleva", "delta", "backlog", 4),
    _issue("TST-9", "personal", "Delta", "todo", 2),
    _issue("TST-12", "personal", "gamma", "backlog", 1),
    _issue("TST-13", "Kleva", "foxtrot", "cancelled", 3),
]
FIXTURE_CODES = [i["code"] for i in FIXTURE_ISSUES]
# Codes that must NOT be found: prefixes, substrings, near misses, empty.
UNKNOWN_CODES = ["", "TST-", "ST-1", "TST-100", "TST-0", "ZZZ-12345"]


def fixture_issues():
    """A fresh deep copy, so a test can never alter the shared fixture."""
    return copy.deepcopy(FIXTURE_ISSUES)


def _project(pid, name, prefix, issue_count=0):
    return {
        "id": pid,
        "name": name,
        "details": f"details of {name}",
        "created_at": "2026-11-06T09:00:00Z",
        "issue_count": issue_count,
        "code_prefix": prefix,
    }


def _workspace(wid, name, projects):
    return {
        "id": wid,
        "name": name,
        "details": f"details of {name}",
        "accent_hex": "#3366FF",
        "created_at": "2026-11-06T09:00:00Z",
        "projects": projects,
    }


# Shape of Orbit's structure.json. On purpose:
#   - workspace names with mixed case and an inner space ("Side Projects"),
#   - project names with mixed case ("Voice Agents", "qa"),
#   - the SAME project name in two workspaces ("Roadmap" in Kleva, personal and
#     Side Projects; "QA" / "qa" differ only in case between two workspaces),
#   - a workspace with no projects ("Empty Space"),
#   - a workspace with exactly one project and no issues ("Solo" / "Only One").
FIXTURE_STRUCTURE = {
    "workspaces": [
        _workspace(
            "ws-kleva",
            "Kleva",
            [
                _project("pr-k1", "Voice Agents", "VOI", 3),
                _project("pr-k2", "QA", "QA", 5),
                _project("pr-k3", "Roadmap", "ROA", 1),
                _project("pr-k4", "Alpha", "ALP", 2),
                _project("pr-k5", "beta", "BET", 1),
                _project("pr-k6", "Zulu", "ZUL", 1),
                _project("pr-k7", "delta", "DEL", 1),
                _project("pr-k8", "foxtrot", "FOX", 1),
            ],
        ),
        _workspace(
            "ws-personal",
            "personal",
            [
                _project("pr-p1", "Home", "HOM", 2),
                _project("pr-p2", "qa", "QAP", 0),
                _project("pr-p3", "Roadmap", "ROP", 4),
                _project("pr-p4", "alpha", "ALA", 1),
                _project("pr-p5", "Beta", "BEA", 1),
                _project("pr-p6", "zeta", "ZET", 1),
                _project("pr-p7", "Delta", "DLT", 1),
                _project("pr-p8", "gamma", "GAM", 1),
            ],
        ),
        _workspace(
            "ws-side",
            "Side Projects",
            [
                _project("pr-s1", "Orbit", "ORB", 30),
                _project("pr-s2", "Roadmap", "ROS", 0),
                _project("pr-s3", "alpha team", "ALT", 1),
                _project("pr-s4", "Echo", "ECH", 1),
            ],
        ),
        # EXACTLY ONE project: deleting it without force must still be refused
        # ("more than one project" is not the rule, "any project" is).
        _workspace("ws-solo", "Solo", [_project("pr-o1", "Only One", "ONL", 0)]),
        _workspace("ws-empty", "Empty Space", []),
    ]
}


def fixture_structure():
    """A fresh deep copy, so a test can never alter the shared fixture."""
    return copy.deepcopy(FIXTURE_STRUCTURE)


# What a `[client]` note must not contain: every place that documents the
# convention has to list all of it.
CLIENT_NOTE_FORBIDDEN = (
    "password / passwd / pwd",
    "passcode",
    "passphrase",
    "token",
    "secret",
    "bearer",
    "credential",
    "API key",
    "private key",
    "singular or plural",
    "email addresses",
)


def fixture_issues_with_repeated_codes():
    """fixture_issues() plus issues that reuse codes, as real Orbit data can:
    TST-1 also in personal / Roadmap, and TST-2 twice in the same project."""
    rows = fixture_issues()
    rows.append(_issue("TST-1", "personal", "Roadmap", "todo", 1, title="Twin"))
    rows.append(_issue("TST-2", "personal", "alpha", "todo", 1, title="Clone"))
    return rows


# The two fixtures have to agree: every issue's project exists in the issue's
# workspace (Orbit exports the project's workspace name on every issue).
_PROJECTS_BY_WORKSPACE = {
    w["name"]: {p["name"] for p in w["projects"]}
    for w in FIXTURE_STRUCTURE["workspaces"]
}
for _row in FIXTURE_ISSUES:
    assert _row["project"] in _PROJECTS_BY_WORKSPACE.get(_row["workspace"], ()), (
        f"fixture mismatch: {_row['code']} says project {_row['project']!r} in "
        f"workspace {_row['workspace']!r}, which structure.json does not have"
    )


# ------------------------------------------------------------------- the Env


def _snapshot_real_inbox():
    """Names of everything under the real Inbox/ (None if the folder is missing)."""
    snapshot = {}
    for root in REAL_ORBIT_ROOTS:
        inbox = root / "Inbox"
        if inbox.exists():
            snapshot[str(inbox)] = {str(p.relative_to(inbox)) for p in inbox.rglob("*")}
        else:
            snapshot[str(inbox)] = None
    return snapshot


def _new_real_inbox_orders(before, after):
    """Entries that appeared in the real Inbox between two snapshots and look like
    orders (.json / .tmp). Orbit consuming old files, or Finder creating a
    .DS_Store, is not the test's doing, so neither counts."""
    added = []
    for inbox, names in after.items():
        old = before.get(inbox) or set()
        for name in sorted((names or set()) - old):
            if name.endswith((".json", ".tmp")):
                added.append(f"{inbox}/{name}")
    return added


class Env:
    """Hermetic environment for one test script. Use it as a context manager.

    Attributes (all temporary, deleted on exit):
      export   Path of a temp issues.json holding FIXTURE_ISSUES
      structure Path of a temp structure.json holding FIXTURE_STRUCTURE
               (a test can .unlink() it to simulate "Orbit has not written it")
      inbox    Path of an empty temp inbox folder
      trap     Path of an empty folder that must stay empty: the "real"
               constants (inbox.INBOX ...) are pointed at it, so code that
               ignores the injected paths lands here and the test fails.
    """

    def __enter__(self):
        self._real_before = _snapshot_real_inbox()
        self._violations_before = len(VIOLATIONS)
        self._tmp = tempfile.TemporaryDirectory(prefix="orbit-test-")
        self.root = pathlib.Path(self._tmp.name)
        self.export = self.root / "Export" / "issues.json"
        self.export.parent.mkdir()
        self.export.write_text(json.dumps(FIXTURE_ISSUES), encoding="utf-8")
        self.structure = self.export.parent / "structure.json"
        self.structure.write_text(json.dumps(FIXTURE_STRUCTURE), encoding="utf-8")
        self.inbox = self.root / "Inbox"
        self.inbox.mkdir()
        self.trap = self.root / "trap"
        self.trap.mkdir()
        self._counter = 0
        self._patched = {}  # (id(obj), name) -> (obj, name, original)
        return self

    def new_dir(self):
        """A new empty temp folder inside the Env (cleaned on exit)."""
        self._counter += 1
        path = self.root / f"dir{self._counter}"
        path.mkdir()
        return path

    def patch(self, obj, name, value):
        """Set obj.name = value; the first original is restored on exit."""
        self._patched.setdefault((id(obj), name), (obj, name, getattr(obj, name)))
        setattr(obj, name, value)

    def point_mcp(self, inbox_module, server_module):
        """Point the MCP server at the fixture export and the temp inbox.

        inbox.EXPORT -> fixture export      (what the tools read)
        inbox.STRUCTURE -> fixture structure.json (workspaces and projects)
        server.INBOX_DIR -> temp inbox      (where the tools write)
        inbox.INBOX -> trap                 (the "real" constant: must stay empty)
        """
        self.patch(inbox_module, "EXPORT", self.export)
        # STRUCTURE is computed from the real EXPORT at import time, so
        # patching EXPORT alone would leave it pointing at the real file.
        self.patch(inbox_module, "STRUCTURE", self.structure)
        self.patch(inbox_module, "INBOX", self.trap)
        self.patch(server_module, "INBOX_DIR", self.inbox)

    def trap_entries(self):
        return sorted(p.name for p in self.trap.rglob("*"))

    def __exit__(self, exc_type, exc, tb):
        for obj, name, original in self._patched.values():
            setattr(obj, name, original)
        trap_entries = self.trap_entries()
        self._tmp.cleanup()
        # These checks run even when a test assert failed earlier.
        real_after = _snapshot_real_inbox()
        new_violations = VIOLATIONS[self._violations_before :]
        # A violation can surface as an unrelated error (e.g. a cancelled
        # request inside the test client): always report the real reason.
        assert not new_violations, f"write guard fired: {new_violations}"
        if exc_type is None:
            assert not trap_entries, (
                f"code wrote to the 'real' constants instead of the injected paths: "
                f"{trap_entries}"
            )
        new_orders = _new_real_inbox_orders(self._real_before, real_after)
        assert not new_orders, f"new entries in the REAL Orbit inbox: {new_orders}"
        return False
