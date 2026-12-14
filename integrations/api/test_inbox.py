"""
Orbit API: inbox.py (writing orders to the inbox)
=================================================

Run it with:
    uv run python test_inbox.py

inbox.py
  - INBOX: the constant with the inbox folder (main.py imports it from here).
  - save_new_issue(issue, inbox_dir) -> dict
        issue      an already validated NewIssue
        inbox_dir  a Path (the folder to write to)
    Builds the dict with the id, creates the folder if missing, writes
    "<id>.json" and returns the dict.
  - The write has to be ATOMIC: first write a file with another name (one that
    does NOT end in .json) and rename it to "<id>.json" at the end. That way
    Orbit never sees a half-written .json.

main.py
  - POST /issues is a single line: it calls save_new_issue(issue, INBOX).
    The tests in test_api_create.py must keep passing.
"""

import json
import tempfile
from pathlib import Path

from orbit_api.inbox import save_new_issue
from orbit_api.models import NewIssue


def new_inbox_dir():
    return Path(tempfile.mkdtemp())


def test_returns_the_issue_with_an_id():
    data = save_new_issue(NewIssue(title="A", project="P"), new_inbox_dir())
    assert data["title"] == "A"
    assert data["status"] == "backlog"
    assert len(data["id"]) == 36


def test_writes_json_with_date_and_non_ascii_characters():
    inbox_dir = new_inbox_dir()
    issue = NewIssue(title="Café setup", project="P", due_date="2026-11-10")
    data = save_new_issue(issue, inbox_dir)
    text = (inbox_dir / f"{data['id']}.json").read_text(encoding="utf-8")
    assert json.loads(text) == data
    assert "Café setup" in text


def test_creates_the_folder_if_missing():
    inbox_dir = new_inbox_dir() / "Orbit" / "Inbox"
    data = save_new_issue(NewIssue(title="A", project="P"), inbox_dir)
    assert (inbox_dir / f"{data['id']}.json").exists()


def test_leaves_no_temporary_files():
    inbox_dir = new_inbox_dir()
    data = save_new_issue(NewIssue(title="A", project="P"), inbox_dir)
    names = [path.name for path in inbox_dir.iterdir()]
    assert names == [f"{data['id']}.json"], f"Something extra was left: {names}"


if __name__ == "__main__":
    test_returns_the_issue_with_an_id()
    test_writes_json_with_date_and_non_ascii_characters()
    test_creates_the_folder_if_missing()
    test_leaves_no_temporary_files()
    print("inbox.py OK. Now run the other API tests too.")
