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
  - update: {"action": "update", "code": ...} plus the fields to change.
    "workspace" and "project" are where to move it. Only if the code repeats,
    "issue_workspace" and "issue_project" say which issue it is.
  - delete: {"action": "delete", "code": ...}, plus "workspace" and "project"
    only if the code repeats.
  - add_comment: {"action": "add_comment", "code": ..., "text": ...}, plus
    "workspace" and "project" when the issue has them.

This module only knows about files: it knows nothing about HTTP. When
something does not exist it returns None and it is main.py that decides which
status code to answer with.

Every function takes the folder/file as a parameter (instead of reading
INBOX / EXPORT inside) so tests can pass temporary folders and never touch
the real inbox.
"""

import json
import pathlib as pl
import unicodedata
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


def _normalize(value):
    """NFC, trimmed and lowercased, as Orbit compares codes and names (Swift
    treats composed and decomposed accents as the same text)."""
    return unicodedata.normalize("NFC", value or "").strip().lower()


def _matching(issues, **filters):
    """The issues that match every filter; a blank filter does not filter."""
    wanted = {key: _normalize(value) for key, value in filters.items()}
    return [
        issue
        for issue in issues
        if all(
            not value or _normalize(issue.get(key)) == value
            for key, value in wanted.items()
        )
    ]


class AmbiguousCode(Exception):
    """More than one issue matches a code (codes can repeat across projects).

    `options` lists a {"workspace", "project", "title"} for each match that its
    workspace / project pair picks exactly. An issue without a workspace, or
    whose pair also matches another one, is not offered: only Orbit can reach it.
    """

    def __init__(self, code, matches):
        self.options = []
        for issue in matches:
            workspace, project = issue.get("workspace", ""), issue.get("project", "")
            picked = _matching(matches, workspace=workspace, project=project)
            if _normalize(workspace) and len(picked) == 1:
                self.options.append(
                    {
                        "workspace": workspace,
                        "project": project,
                        "title": issue.get("title", ""),
                    }
                )

        pairs = {
            (_normalize(i.get("workspace")), _normalize(i.get("project")))
            for i in matches
        }
        if self.options:
            choices = "; ".join(
                f'workspace "{o["workspace"]}", project "{o["project"]}" '
                f'(title "{o["title"]}")'
                for o in self.options
            )
            message = (
                f"More than one issue has code {code}: {choices}. Call again with "
                '"workspace" (and "project" if needed) to say which one'
            )
            if len(self.options) < len(matches):
                message += (
                    ". Any other issue with this code cannot be picked that way: "
                    "handle it from Orbit"
                )
        elif len(pairs) == 1 and all(next(iter(pairs))):
            message = (
                f"Code {code} is repeated inside the same project "
                f'(workspace "{matches[0]["workspace"]}", '
                f'project "{matches[0]["project"]}"). Do it from Orbit, '
                "or recreate one of the two issues"
            )
        else:
            message = (
                f"Code {code} is repeated and workspace / project cannot tell "
                "those issues apart. Do it from Orbit"
            )
        super().__init__(message)


class PendingDelete(Exception):
    """A deletion of this code is still waiting in the inbox.

    Orbit reuses codes, so by the time it applied a comment the code could
    belong to another issue.
    """

    def __init__(self, code):
        super().__init__(
            f"There is a pending deletion for code {code}. Try again once Orbit "
            "has applied it"
        )


def _has_pending_delete(code, inbox_dir):
    """Whether the inbox holds a delete order for this code.

    Not get_pending_orders: a file that cannot be read, is not JSON or
    disappears meanwhile (Orbit consumes them) is skipped here.
    """
    for path in inbox_dir.glob("*.json"):
        try:
            order = json.loads(path.read_text(encoding="utf-8"))
        except (OSError, ValueError):
            continue
        if (
            isinstance(order, dict)
            and order.get("action") == "delete"
            and isinstance(order.get("code"), str)
            and _normalize(order["code"]) == _normalize(code)
        ):
            return True
    return False


def _pick(issues, code, workspace, project):
    """find_issue over a list of issues already read."""
    # A blank code would otherwise not filter at all.
    if not _normalize(code):
        return None
    matches = _matching(issues, code=code, workspace=workspace, project=project)
    if len(matches) > 1:
        raise AmbiguousCode(matches[0]["code"], matches)
    return matches[0] if matches else None


def find_issue(export_file, code, workspace=None, project=None):
    """Look up an issue by code in Orbit's export. Codes can repeat, and it never
    picks one of several.

    - export_file: Path of `Export/issues.json`.
    - code: code to look for (e.g. "ORB-1").
    - workspace, project: optional filters; empty is the same as not sent.
      Like the code, they are compared in NFC, trimmed and case-insensitive.
    Returns the issue dict, or None if nothing matches or the code is blank.
    Raises AmbiguousCode if more than one issue matches.
    """
    return _pick(get_all_issues(export_file), code, workspace, project)


def _identity(issues, ticket, workspace_key, project_key):
    """The keys of an update / delete order that say which issue it is for.

    Empty when no other issue in the export has the code: the code is enough,
    and it still holds after a move or a rename that Orbit has not exported
    yet. (If a twin appears first, Orbit rejects the order as ambiguous.) When
    the code repeats, the names go as Orbit has them; a name the issue does
    not have is left out.
    """
    if len(_matching(issues, code=ticket["code"])) < 2:
        return {}
    names = ((workspace_key, "workspace"), (project_key, "project"))
    return {key: ticket[field] for key, field in names if ticket.get(field)}


def update_issue(code, changes, export_file, inbox_dir, workspace=None, project=None):
    """Leave in the inbox the order to update an issue that already exists in Orbit.

    - code: issue code (e.g. "orb-1").
    - changes: dict with only the fields to change.
    - export_file: Path of `Export/issues.json`, to check that the issue exists.
    - inbox_dir: Path of the inbox folder.
    - workspace, project: optional, to tell apart issues with the same code.
      They say which issue; `changes` may carry its own "workspace" and
      "project", which are where to move it.
    Returns the order written (with "id") or None if no issue matches. Raises
    AmbiguousCode if several do. In both cases nothing is written.
    """
    issues = get_all_issues(export_file)
    ticket = _pick(issues, code, workspace, project)
    if ticket is None:
        return None
    # We use ticket["code"] and not the `code` received: Orbit looks issues up
    # by the exact code it has ("ORB-1"), even if the URL says "orb-1".
    order = {
        "action": "update",
        "code": ticket["code"],
        **changes,
        # Not "workspace" / "project": in an update those mean the destination.
        **_identity(issues, ticket, "issue_workspace", "issue_project"),
    }
    return write_to_inbox(order, inbox_dir)


def delete_issue(code, export_file, inbox_dir, workspace=None, project=None):
    """Leave in the inbox the order to delete an issue that exists in Orbit.

    - code: issue code (case-insensitive).
    - export_file: Path of `Export/issues.json`, to check that the issue exists.
    - inbox_dir: Path of the inbox folder.
    - workspace, project: optional, to tell apart issues with the same code.
    Returns the order written (with "id") or None if no issue matches. Raises
    AmbiguousCode if several do. In both cases nothing is written.
    """
    issues = get_all_issues(export_file)
    ticket = _pick(issues, code, workspace, project)
    if ticket is None:
        return None
    # Same reason as in update_issue: we send the code as Orbit has it.
    order = {
        "action": "delete",
        "code": ticket["code"],
        **_identity(issues, ticket, "workspace", "project"),
    }
    return write_to_inbox(order, inbox_dir)


def add_comment(code, text, export_file, inbox_dir, workspace=None, project=None):
    """Leave in the inbox the order to add a comment to an existing issue.

    - code: issue code (case-insensitive).
    - text: already validated comment text (not blank).
    - export_file: Path of `Export/issues.json`, to check that the issue exists.
    - inbox_dir: Path of the inbox folder.
    - workspace, project: optional, to tell apart issues with the same code.
    Returns the order written (with "id", which becomes the comment's id) or
    None if no issue matches. Raises AmbiguousCode if several do, and
    PendingDelete if a deletion of that code is waiting in the inbox. In all
    three cases nothing is written.
    """
    ticket = find_issue(export_file, code, workspace, project)
    if ticket is None:
        return None
    if _has_pending_delete(ticket["code"], inbox_dir):
        raise PendingDelete(ticket["code"])
    # The code and names go as Orbit has them, so it does not have to guess
    # which issue was meant. A name the issue does not have is left out.
    order = {"action": "add_comment", "code": ticket["code"]}
    for key in ("workspace", "project"):
        if ticket.get(key):
            order[key] = ticket[key]
    order["text"] = text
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
