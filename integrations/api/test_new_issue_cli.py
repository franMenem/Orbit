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
        --workspace required (the NAME of the project's workspace)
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

import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "testkit"))
import orbit_testkit as testkit  # installs the write guard: keep it before product code

from orbit_api import inbox, new_issue
from orbit_api.new_issue import main

env = testkit.Env()


def read_only_issue(inbox_dir):
    files = list(inbox_dir.glob("*.json"))
    assert len(files) == 1, f"There should be 1 .json and there are {len(files)}"
    return json.loads(files[0].read_text(encoding="utf-8"))


def test_minimal_issue():
    inbox_dir = env.new_dir()
    code = main(
        [
            "Pay the taxes",
            "--project",
            "Personal",
            "--workspace",
            "personal",
            "--inbox",
            str(inbox_dir),
        ]
    )
    assert code == 0
    data = read_only_issue(inbox_dir)
    assert data["title"] == "Pay the taxes"
    assert data["project"] == "Personal"
    assert data["workspace"] == "personal", "the workspace has to travel in the order"
    assert data["status"] == "backlog"
    assert data["labels"] == []


def test_full_issue():
    inbox_dir = env.new_dir()
    code = main(
        [
            "Fix the login",
            "--project",
            "Orbit",
            "--workspace",
            "Side Projects",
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
    assert data["workspace"] == "Side Projects"
    assert data["details"] == "Fails with an expired session"
    assert data["solution"] == "Renew the token"
    assert data["status"] == "inProgress"
    assert data["priority"] == 3
    assert data["due_date"] == "2026-11-10"
    assert data["labels"] == ["bug", "api"]


def test_invalid_priority_returns_1_and_writes_nothing():
    inbox_dir = env.new_dir()
    code = main(
        [
            "X",
            "--project",
            "P",
            "--workspace",
            "W",
            "--priority",
            "9",
            "--inbox",
            str(inbox_dir),
        ]
    )
    assert code == 1
    assert list(inbox_dir.glob("*.json")) == []


def test_invalid_status_returns_1():
    inbox_dir = env.new_dir()
    code = main(
        [
            "X",
            "--project",
            "P",
            "--workspace",
            "W",
            "--status",
            "super-urgent",
            "--inbox",
            str(inbox_dir),
        ]
    )
    assert code == 1


def test_empty_title_returns_1():
    inbox_dir = env.new_dir()
    assert (
        main(["", "--project", "P", "--workspace", "W", "--inbox", str(inbox_dir)]) == 1
    )


def test_missing_project_makes_argparse_exit():
    try:
        main(["X"])
    except SystemExit as error:
        assert error.code == 2, "argparse exits with code 2 when arguments are missing"
    else:
        raise AssertionError("Without --project it should exit")


def test_missing_workspace_makes_argparse_exit_and_writes_nothing():
    inbox_dir = env.new_dir()
    try:
        main(["X", "--project", "P", "--inbox", str(inbox_dir)])
    except SystemExit as error:
        assert error.code == 2, "argparse exits with code 2 when arguments are missing"
    else:
        raise AssertionError("Without --workspace it should exit")
    assert list(inbox_dir.iterdir()) == []


def test_missing_project_with_workspace_present_exits_2_and_writes_nothing():
    inbox_dir = env.new_dir()
    try:
        main(["X", "--workspace", "W", "--inbox", str(inbox_dir)])
    except SystemExit as error:
        assert error.code == 2, "argparse exits with code 2 when arguments are missing"
    else:
        raise AssertionError("Without --project it should exit")
    assert list(inbox_dir.iterdir()) == []


def test_missing_workspace_with_project_present_exits_2():
    inbox_dir = env.new_dir()
    try:
        main(["X", "--project", "P", "--inbox", str(inbox_dir)])
    except SystemExit as error:
        assert error.code == 2
    else:
        raise AssertionError("Without --workspace it should exit")
    assert list(inbox_dir.iterdir()) == []


def test_invalid_due_returns_1_and_writes_nothing():
    inbox_dir = env.new_dir()
    for bad in ("tomorrow", "2026-13-40", "10/11/2026", ""):
        code = main(
            ["X", "--project", "P", "--workspace", "W", "--due", bad]
            + ["--inbox", str(inbox_dir)]
        )
        assert code == 1, f"--due {bad!r} must be rejected"
    assert list(inbox_dir.iterdir()) == []


def test_non_numeric_priority_exits_2_and_writes_nothing():
    inbox_dir = env.new_dir()
    for bad in ("high", "1.5", ""):
        try:
            main(
                ["X", "--project", "P", "--workspace", "W", "--priority", bad]
                + ["--inbox", str(inbox_dir)]
            )
        except SystemExit as error:
            assert error.code == 2, f"--priority {bad!r}: argparse exits with 2"
        else:
            raise AssertionError(f"--priority {bad!r} should exit")
    assert list(inbox_dir.iterdir()) == []


def test_whitespace_only_title_returns_1_and_writes_nothing():
    inbox_dir = env.new_dir()
    for title in ("   ", "\t", " \n "):
        code = main([title, "--project", "P", "--workspace", "W"] + ["--inbox", str(inbox_dir)])
        assert code == 1, f"title {title!r} must be rejected"
    assert list(inbox_dir.iterdir()) == []


def test_title_is_stored_stripped():
    inbox_dir = env.new_dir()
    assert main(["  Hi  ", "--project", "P", "--workspace", "W", "--inbox", str(inbox_dir)]) == 0
    assert read_only_issue(inbox_dir)["title"] == "Hi"


def test_inbox_option_is_honoured_not_the_default():
    """With --inbox the order lands THERE and nowhere else (the trap stays empty)."""
    inbox_dir = env.new_dir()
    assert (
        main(["X", "--project", "P", "--workspace", "W", "--inbox", str(inbox_dir)])
        == 0
    )
    assert len(list(inbox_dir.glob("*.json"))) == 1
    assert env.trap_entries() == [], "the CLI ignored --inbox and used the default"


def test_inbox_default_is_the_inbox_constant():
    """Without --inbox the folder is new_issue.INBOX. Checked with a stub, so
    nothing is written anywhere."""
    seen = []
    original = new_issue.save_new_issue
    new_issue.save_new_issue = lambda issue, inbox_dir: (
        seen.append(inbox_dir) or {"id": "stub"}
    )
    try:
        assert main(["X", "--project", "P", "--workspace", "W"]) == 0
    finally:
        new_issue.save_new_issue = original
    assert seen == [new_issue.INBOX], (
        f"the default --inbox has to be the INBOX constant, it was {seen}"
    )
    assert env.trap_entries() == [], "nothing may be written in this check"


if __name__ == "__main__":
    with env:
        # The 'real' constants point at the trap: if the CLI ignores --inbox
        # the order lands there and the test fails.
        env.patch(new_issue, "INBOX", env.trap)
        env.patch(inbox, "INBOX", env.trap)
        test_minimal_issue()
        test_full_issue()
        test_invalid_priority_returns_1_and_writes_nothing()
        test_invalid_status_returns_1()
        test_empty_title_returns_1()
        test_missing_project_makes_argparse_exit()
        test_missing_workspace_makes_argparse_exit_and_writes_nothing()
        test_missing_project_with_workspace_present_exits_2_and_writes_nothing()
        test_missing_workspace_with_project_present_exits_2()
        test_invalid_due_returns_1_and_writes_nothing()
        test_non_numeric_priority_exits_2_and_writes_nothing()
        test_whitespace_only_title_returns_1_and_writes_nothing()
        test_title_is_stored_stripped()
        test_inbox_option_is_honoured_not_the_default()
        test_inbox_default_is_the_inbox_constant()
    print("new_issue.py OK")
