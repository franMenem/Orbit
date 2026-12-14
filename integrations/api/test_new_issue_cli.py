"""
Orbit API: new_issue.py (create an issue without a server)
==========================================================

Run it with:
    uv run python test_new_issue_cli.py

Real usage:
    uv run python -m orbit_api.new_issue "Pay the taxes" --project Personal

new_issue.py
  - main(args) -> int
        args     the list of strings from the terminal WITHOUT the script name
                 (that is, sys.argv[1:]). The tests pass the list directly, so
                 there is no need to open a terminal.
        returns  0 if it went well, 1 if the data is invalid.
  - Arguments:
        title      positional, required
        --project  required
        --details  optional
        --solution optional
        --status   optional (if missing, NewIssue's default)
        --priority optional, a number
        --due      optional, date YYYY-MM-DD
        --label    optional, can be REPEATED (--label bug --label api)
        --inbox    optional, the folder to write to; if missing, the INBOX from
                   inbox.py. The tests use it so they never touch the real inbox.
  - If it goes well: writes with save_new_issue and prints the id.
  - If NewIssue rejects the data: prints a readable error message, writes
    NOTHING and returns 1 (no traceback).
  - If a required argument is missing, argparse exits by itself (nothing to
    do: argparse already handles that).
"""

import json
import tempfile
from pathlib import Path

from orbit_api.new_issue import main


def new_inbox_dir():
    return Path(tempfile.mkdtemp())


def read_only_issue(inbox_dir):
    files = list(inbox_dir.glob("*.json"))
    assert len(files) == 1, f"There should be 1 .json and there are {len(files)}"
    return json.loads(files[0].read_text(encoding="utf-8"))


def test_minimal_issue():
    inbox_dir = new_inbox_dir()
    code = main(["Pay the taxes", "--project", "Personal", "--inbox", str(inbox_dir)])
    assert code == 0
    data = read_only_issue(inbox_dir)
    assert data["title"] == "Pay the taxes"
    assert data["project"] == "Personal"
    assert data["status"] == "backlog"
    assert data["labels"] == []


def test_full_issue():
    inbox_dir = new_inbox_dir()
    code = main(
        [
            "Fix the login",
            "--project",
            "Orbit",
            "--details",
            "Fails with an expired session",
            "--solution",
            "Renew the token",
            "--status",
            "inProgress",
            "--priority",
            "3",
            "--due",
            "2026-11-10",
            "--label",
            "bug",
            "--label",
            "api",
            "--inbox",
            str(inbox_dir),
        ]
    )
    assert code == 0
    data = read_only_issue(inbox_dir)
    assert data["details"] == "Fails with an expired session"
    assert data["solution"] == "Renew the token"
    assert data["status"] == "inProgress"
    assert data["priority"] == 3
    assert data["due_date"] == "2026-11-10"
    assert data["labels"] == ["bug", "api"]


def test_invalid_priority_returns_1_and_writes_nothing():
    inbox_dir = new_inbox_dir()
    code = main(["X", "--project", "P", "--priority", "9", "--inbox", str(inbox_dir)])
    assert code == 1
    assert list(inbox_dir.glob("*.json")) == []


def test_invalid_status_returns_1():
    inbox_dir = new_inbox_dir()
    code = main(
        ["X", "--project", "P", "--status", "super-urgent", "--inbox", str(inbox_dir)]
    )
    assert code == 1


def test_empty_title_returns_1():
    inbox_dir = new_inbox_dir()
    assert main(["", "--project", "P", "--inbox", str(inbox_dir)]) == 1


def test_missing_project_makes_argparse_exit():
    try:
        main(["X"])
    except SystemExit as error:
        assert error.code == 2, "argparse exits with code 2 when arguments are missing"
    else:
        raise AssertionError("Without --project it should exit")


if __name__ == "__main__":
    test_minimal_issue()
    test_full_issue()
    test_invalid_priority_returns_1_and_writes_nothing()
    test_invalid_status_returns_1()
    test_empty_title_returns_1()
    test_missing_project_makes_argparse_exit()
    print("new_issue.py OK")
