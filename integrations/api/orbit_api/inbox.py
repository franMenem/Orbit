"""
inbox.py: the only module that talks to Orbit, and it does so through files.

Python cannot touch Orbit's database, so the two sides communicate through
files inside ~/Library/Application Support/Orbit/:

    Python (this API / the CLI)                        Orbit (macOS app)
    ───────────────────────────                        ─────────────────
    WRITES one .json per order  ──►  Inbox/  ──────►   watches it live,
                                                       applies the order and
                                                       deletes the file
                                     Inbox/Failed/ ◄── files it cannot apply
    READS (never writes)        ◄──  Export/issues.json ◄── Orbit writes a
                                                       snapshot of all its
                                                       issues ~1 s after any
                                                       change

Kinds of orders left in the inbox:
  - create: the dict of a new issue.
  - update / delete: {"action": "update" | "delete", "code": ...}.

This module only knows about files: it knows nothing about HTTP. When
something does not exist it returns None and it is main.py that decides which
status code to answer with.

Every function takes the folder/file as a parameter (instead of reading
INBOX / EXPORT inside) so tests can pass temporary folders and never touch
the real inbox.
"""

import json
import pathlib as pl
import uuid
from typing import Any

# Folder where Orbit looks for new orders.
INBOX = pl.Path.home() / "Library" / "Application Support" / "Orbit" / "Inbox"
# Snapshot of Orbit's issues. Read-only from here.
EXPORT = (
    pl.Path.home()
    / "Library"
    / "Application Support"
    / "Orbit"
    / "Export"
    / "issues.json"
)

STRUCTURE = EXPORT.parent / "structure.json"


def write_to_inbox(data, inbox_dir):
    """Write a dict as `<id>.json` in the inbox and return it with its `id`.

    Works for any order (create, update, delete).
    - data: dict to write (an "id" key is added; it is modified in place).
    - inbox_dir: Path of the inbox folder where the file is left.
    Returns the same dict, now with the "id" (a new UUID).
    """
    data["id"] = str(uuid.uuid4())
    # parents=True also creates the parent folders; exist_ok=True avoids the
    # error if it already exists (from the second write on it always will).
    inbox_dir.mkdir(exist_ok=True, parents=True)
    path = inbox_dir / f"{data['id']}.json"

    # Atomic write: Orbit watches the folder live and must not read a
    # half-written file. We first write a ".tmp" (which does not match
    # "*.json", so Orbit ignores it) and only once it is complete do we
    # rename it to ".json" in a single step.
    temp_path = path.with_suffix(".tmp")

    # ensure_ascii=False + utf-8: keeps accents and special characters as they
    # are, instead of escaping them as \uXXXX sequences.
    temp_path.write_text(json.dumps(data, ensure_ascii=False), encoding="utf-8")
    temp_path.replace(path)

    return data


def save_new_issue(issue, inbox_dir):
    """Leave in the inbox the order to create a new issue.

    - issue: an already validated NewIssue (Pydantic).
    - inbox_dir: Path of the inbox folder.
    Returns the dict written, with its "id".
    """
    # mode="json" converts dates and enums to types json.dumps understands
    # (the date becomes "2026-11-06", the enum becomes its value). Without
    # this, json.dumps fails.
    issue_dict = issue.model_dump(mode="json")

    return write_to_inbox(issue_dict, inbox_dir)


def get_all_issues(export_file) -> list:
    """Read all the issues from Orbit's export.

    - export_file: Path of `Export/issues.json`.
    Returns the list of issues (dicts), or [] if the export does not exist yet
    (for example, if Orbit never generated the snapshot).
    """
    all_issues = []
    if export_file.exists():
        all_issues = json.loads(export_file.read_text(encoding="utf-8"))
    return all_issues


def get_pending_orders(inbox_dir) -> list:
    """List the orders sitting in the inbox waiting for Orbit to apply them.

    - inbox_dir: Path of the inbox folder.
    Returns a list of dicts (one per `.json`), or [] if the folder does not exist.
    """
    pending_orders = []
    if inbox_dir.exists():
        # "*.json" ignores the ".tmp" files (half-done writes) and the Failed folder.
        for path in inbox_dir.glob("*.json"):
            # read_text returns a string; json.loads turns it into a dict.
            pending_orders.append(json.loads(path.read_text(encoding="utf-8")))
    return pending_orders


def get_issue(export_file, code):
    """Look up an issue by its code in Orbit's export.

    - export_file: Path of `Export/issues.json`.
    - code: code to look for (e.g. "ORB-1"); case-insensitive.
    Returns the issue dict or None if it does not exist.
    """
    for ticket in get_all_issues(export_file):
        # .lower() on both sides: in the URL someone may type "orb-1" even
        # though Orbit stores it as "ORB-1".
        if ticket["code"].lower() == code.lower():
            return ticket
    return None


def update_issue(code, changes, export_file, inbox_dir):
    """Leave in the inbox the order to update an issue that already exists in Orbit.

    - code: issue code (e.g. "orb-1").
    - changes: dict with only the fields to change.
    - export_file: Path of `Export/issues.json`, to check that the issue exists.
    - inbox_dir: Path of the inbox folder.
    Returns the order written (with "id") or None if the code does not exist
    (nothing is written).
    """
    ticket = get_issue(export_file, code)
    if ticket is None:
        return None
    # We use ticket["code"] and not the `code` received: Orbit looks issues up
    # by the exact code it has ("ORB-1"), even if the URL says "orb-1".
    order = {"action": "update", "code": ticket["code"], **changes}
    return write_to_inbox(order, inbox_dir)


def delete_issue(code, export_file, inbox_dir):
    """Leave in the inbox the order to delete an issue that exists in Orbit.

    - code: issue code (case-insensitive).
    - export_file: Path of `Export/issues.json`, to check that the issue exists.
    - inbox_dir: Path of the inbox folder.
    Returns the order written (with "id") or None if the code does not exist
    (nothing is written).
    """
    ticket = get_issue(export_file, code)
    if ticket is None:
        return None
    # Same reason as in update_issue: we send the code as Orbit has it.
    order = {"action": "delete", "code": ticket["code"]}
    return write_to_inbox(order, inbox_dir)


def get_structure(structure_file: pl.Path) -> dict[str, Any]:
    """Read Orbit's workspaces and projects from `structure.json`.

    - structure_file: Path of the snapshot (STRUCTURE in production).
    Returns {"workspaces": [...]}, where each workspace has its "projects".
    If Orbit has not written the file yet, returns {"workspaces": []}, so
    callers can always read ["workspaces"] without checking first.
    Read-only: Orbit is the only one that writes this file.
    """
    all_workspaces = {"workspaces": []}
    if structure_file.exists():
        all_workspaces = json.loads(structure_file.read_text(encoding="utf-8"))
    return all_workspaces
