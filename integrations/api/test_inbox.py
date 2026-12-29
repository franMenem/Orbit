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
import os
import unicodedata

import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "testkit"))
import orbit_testkit as testkit  # installs the write guard: keep it before product code

from orbit_api import inbox
from orbit_api.inbox import save_new_issue
from orbit_api.models import IssuePriority, IssueStatus, IssueUpdate, NewIssue

env = testkit.Env()


def new_inbox_dir():
    return env.new_dir()


def test_returns_the_issue_with_an_id():
    data = save_new_issue(
        NewIssue(title="A", project="P", workspace="W"), new_inbox_dir()
    )
    assert data["title"] == "A"
    assert data["status"] == "backlog"
    assert len(data["id"]) == 36


def test_workspace_is_required_and_travels():
    for bad in ({}, {"workspace": None}):
        try:
            NewIssue(title="A", project="P", **bad)
        except ValueError:
            pass
        else:
            raise AssertionError(f"NewIssue without a workspace ({bad}) must fail")
    inbox_dir = new_inbox_dir()
    data = save_new_issue(
        NewIssue(title="A", project="P", workspace="Side Projects"), inbox_dir
    )
    assert data["workspace"] == "Side Projects"
    on_disk = json.loads((inbox_dir / f"{data['id']}.json").read_text("utf-8"))
    assert on_disk["workspace"] == "Side Projects"
    assert "workspace" in IssueUpdate().model_fields, "IssueUpdate accepts workspace"
    assert IssueUpdate().workspace is None, "and it is optional there"


def test_writes_json_with_date_and_non_ascii_characters():
    inbox_dir = new_inbox_dir()
    issue = NewIssue(
        title="Café setup", project="P", workspace="W", due_date="2026-11-10"
    )
    data = save_new_issue(issue, inbox_dir)
    text = (inbox_dir / f"{data['id']}.json").read_text(encoding="utf-8")
    assert json.loads(text) == data
    assert "Café setup" in text


def test_creates_the_folder_if_missing():
    inbox_dir = new_inbox_dir() / "Orbit" / "Inbox"
    data = save_new_issue(NewIssue(title="A", project="P", workspace="W"), inbox_dir)
    assert (inbox_dir / f"{data['id']}.json").exists()


def test_leaves_no_temporary_files():
    inbox_dir = new_inbox_dir()
    data = save_new_issue(NewIssue(title="A", project="P", workspace="W"), inbox_dir)
    names = [path.name for path in inbox_dir.iterdir()]
    assert names == [f"{data['id']}.json"], f"Something extra was left: {names}"


def test_write_is_atomic_tmp_then_rename():
    """The data goes to <id>.tmp and is renamed to <id>.json in one step.

    The guard records every write-ish operation, so this also catches a
    direct write to the .json (what Orbit could read half-written), and it
    does not matter whether the code renames with Path.replace, os.replace or
    os.rename.
    """
    inbox_dir = new_inbox_dir()
    with testkit.record_writes() as events:
        data = save_new_issue(
            NewIssue(title="Atomic", project="P", workspace="W"), inbox_dir
        )
    final = os.path.realpath(inbox_dir / f"{data['id']}.json").casefold()
    temp = os.path.realpath(inbox_dir / f"{data['id']}.tmp").casefold()

    writes = [
        paths[0]
        for op, paths in events
        if op in ("write_text", "write_bytes", "open-write", "os.open-write", "touch")
    ]
    assert temp in writes, "the data has to be written to <id>.tmp first"
    assert final not in writes, (
        "the .json must never be written directly (Orbit could read it half-written)"
    )
    renames = [
        paths
        for op, paths in events
        if op in ("replace", "rename", "os.replace", "os.rename")
    ]
    assert (temp, final) in renames, (
        f"the .tmp has to be renamed to the .json in one step, saw: {renames}"
    )
    first_write = next(
        i for i, (op, paths) in enumerate(events) if paths and paths[0] == temp
    )
    rename_at = next(
        i for i, (op, paths) in enumerate(events) if paths == (temp, final)
    )
    assert first_write < rename_at, "the .tmp has to be written BEFORE the rename"
    assert not (inbox_dir / f"{data['id']}.tmp").exists()


def test_enum_values_match_orbit_swift():
    assert [s.value for s in IssueStatus] == [
        "backlog",
        "todo",
        "inProgress",
        "done",
        "cancelled",
    ]
    assert [p.value for p in IssuePriority] == [0, 1, 2, 3, 4]
    assert IssueStatus.cancelled.value == "cancelled", "double l, like the Swift enum"


def test_issue_with_every_status_and_priority_is_written_exactly():
    inbox_dir = new_inbox_dir()
    for status in IssueStatus:
        for priority in IssuePriority:
            data = save_new_issue(
                NewIssue(
                    title="T",
                    project="P",
                    workspace="W",
                    status=status,
                    priority=priority,
                ),
                inbox_dir,
            )
            on_disk = json.loads(
                (inbox_dir / f"{data['id']}.json").read_text(encoding="utf-8")
            )
            assert (
                on_disk["status"] == status.value
                and on_disk["priority"] == priority.value
            )


def test_get_pending_orders_reads_only_top_level_json():
    inbox_dir = new_inbox_dir()
    data = save_new_issue(
        NewIssue(title="Pending", project="P", workspace="W"), inbox_dir
    )
    # What Orbit leaves around: a Failed/ folder with a .json it could not
    # apply, and a half-written .tmp. Neither is a pending order.
    (inbox_dir / "Failed").mkdir()
    (inbox_dir / "Failed" / "broken.json").write_text(
        json.dumps({"id": "failed-one", "title": "Failed"}), encoding="utf-8"
    )
    (inbox_dir / "half-written.tmp").write_text('{"id": "tm', encoding="utf-8")
    (inbox_dir / ".DS_Store").write_text("junk", encoding="utf-8")
    pending = inbox.get_pending_orders(inbox_dir)
    assert [p["id"] for p in pending] == [data["id"]], (
        f"only the top-level .json counts, got {[p.get('id') for p in pending]}"
    )
    assert inbox.get_pending_orders(inbox_dir / "missing") == []


def test_find_issue_matches_the_exact_code_only():
    for code in testkit.FIXTURE_CODES:
        assert inbox.find_issue(env.export, code)["code"] == code
        assert inbox.find_issue(env.export, code.lower())["code"] == code
    for bad in testkit.UNKNOWN_CODES:
        assert inbox.find_issue(env.export, bad) is None, f"{bad!r} must not match"


def export_of(*rows):
    """A temp export with these (code, workspace, project) issues."""
    path = env.new_dir() / "issues.json"
    issues = [
        {"code": code, "workspace": workspace, "project": project}
        for code, workspace, project in rows
    ]
    path.write_text(json.dumps(issues, ensure_ascii=False), encoding="utf-8")
    return path


def test_find_issue_compares_in_nfc():
    nfd = lambda text: unicodedata.normalize("NFD", text)
    nfc = lambda text: unicodedata.normalize("NFC", text)
    assert nfd("Estudio Ñandú") != nfc("Estudio Ñandú")
    export = export_of((nfd("ÑAN-1"), nfd("Estudio Ñandú"), nfd("Catálogo")))
    found = inbox.find_issue(export, nfc("ñan-1"), nfc("estudio ñandú"), nfc("catálogo"))
    assert found is not None and found["workspace"] == nfd("Estudio Ñandú")


def test_find_issue_with_a_blank_code_matches_nothing():
    export = export_of(("", "Acme Labs", "Portal"))
    for code in ("", "   ", None):
        assert inbox.find_issue(export, code) is None, repr(code)
        assert inbox.find_issue(export, code, "Acme Labs", "Portal") is None


def ambiguity(export, code, **filters):
    try:
        inbox.find_issue(export, code, **filters)
    except inbox.AmbiguousCode as error:
        return error
    raise AssertionError(f"{code} should be ambiguous")


def test_ambiguous_code_only_offers_what_the_filters_can_pick():
    # One of the two has no workspace: it cannot be picked.
    error = ambiguity(export_of(("ACM-1", "Acme Labs", "Portal"), ("ACM-1", "", "")), "ACM-1")
    assert error.options == [{"workspace": "Acme Labs", "project": "Portal", "title": ""}]
    assert "from Orbit" in str(error) and 'workspace ""' not in str(error)
    # A pair shared by two issues does not tell them apart.
    export = export_of(
        ("ACM-1", "Acme Labs", "Portal"),
        ("ACM-1", "Acme Labs", "Portal"),
        ("ACM-1", "Globex", "Intranet"),
    )
    error = ambiguity(export, "ACM-1")
    assert error.options == [{"workspace": "Globex", "project": "Intranet", "title": ""}]
    assert "from Orbit" in str(error)
    # Without project the filter is the workspace alone, which matches both.
    error = ambiguity(export_of(("ACM-1", "Globex", ""), ("ACM-1", "Globex", "Intranet")), "ACM-1")
    assert error.options == [{"workspace": "Globex", "project": "Intranet", "title": ""}]
    # None can be picked.
    error = ambiguity(export_of(("ACM-1", "", ""), ("ACM-1", "", "")), "ACM-1")
    assert error.options == []
    assert "from Orbit" in str(error) and "Call again" not in str(error)


def repeated_export():
    path = env.new_dir() / "issues.json"
    path.write_text(
        json.dumps(testkit.fixture_issues_with_repeated_codes()), encoding="utf-8"
    )
    return path


def test_ambiguous_code_shows_each_choice_with_its_title():
    error = ambiguity(repeated_export(), "tst-1")
    assert error.options == [
        {"workspace": "Kleva", "project": "Alpha", "title": "Fixture TST-1"},
        {"workspace": "personal", "project": "Roadmap", "title": "Twin"},
    ]
    assert 'workspace "personal", project "Roadmap" (title "Twin")' in str(error)
    assert "omment on it" not in str(error), "the message is not only for comments"


def test_update_and_delete_orders_name_the_issue_of_a_repeated_code():
    inbox_dir = new_inbox_dir()
    order = inbox.update_issue(
        "tst-1", {"status": "done"}, repeated_export(), inbox_dir, workspace="PERSONAL"
    )
    assert order == {
        "id": order["id"],
        "action": "update",
        "code": "TST-1",
        "status": "done",
        "issue_workspace": "personal",
        "issue_project": "Roadmap",
    }
    order = inbox.delete_issue("TST-1", repeated_export(), inbox_dir, project="alpha")
    assert order == {
        "id": order["id"],
        "action": "delete",
        "code": "TST-1",
        "workspace": "Kleva",
        "project": "Alpha",
    }


def test_update_and_delete_orders_of_a_unique_code_carry_only_the_code():
    inbox_dir = new_inbox_dir()
    export = repeated_export()  # TST-3 (Kleva / Alpha) is not repeated in it
    for filters in ({}, {"workspace": " kleva ", "project": "ALPHA"}):
        order = inbox.update_issue(
            "tst-3", {"status": "done"}, export, inbox_dir, **filters
        )
        assert order == {
            "id": order["id"],
            "action": "update",
            "code": "TST-3",
            "status": "done",
        }, filters
        order = inbox.delete_issue("TST-3", export, inbox_dir, **filters)
        assert order == {"id": order["id"], "action": "delete", "code": "TST-3"}
    written = len(list(inbox_dir.iterdir()))
    # The filters are still checked.
    assert inbox.delete_issue("TST-3", export, inbox_dir, workspace="personal") is None
    assert len(list(inbox_dir.iterdir())) == written


def test_a_code_repeats_as_find_issue_compares_it():
    export = export_of(
        ("ACM-1", "Acme Labs", "Portal"), (" acm-1 ", "Globex", "Intranet")
    )
    order = inbox.delete_issue("acm-1", export, new_inbox_dir(), workspace="Globex")
    assert (order["workspace"], order["project"]) == ("Globex", "Intranet")


def test_a_move_keeps_the_issue_and_the_destination_apart():
    order = inbox.update_issue(
        "TST-1",
        {"workspace": "Side Projects", "project": "Orbit"},
        repeated_export(),
        new_inbox_dir(),
        workspace="personal",
    )
    assert (order["issue_workspace"], order["issue_project"]) == ("personal", "Roadmap")
    assert (order["workspace"], order["project"]) == ("Side Projects", "Orbit")


def test_update_and_delete_never_pick_one_of_several():
    inbox_dir = new_inbox_dir()
    export = repeated_export()
    for call in (
        lambda: inbox.update_issue("TST-1", {"status": "done"}, export, inbox_dir),
        lambda: inbox.delete_issue("TST-1", export, inbox_dir),
        lambda: inbox.delete_issue("TST-2", export, inbox_dir, "personal", "alpha"),
    ):
        try:
            call()
        except inbox.AmbiguousCode:
            pass
        else:
            raise AssertionError("an ambiguous code must raise")
    assert inbox.delete_issue("TST-1", export, inbox_dir, workspace="Solo") is None
    assert list(inbox_dir.iterdir()) == [], "nothing may be written"


if __name__ == "__main__":
    with env:
        test_returns_the_issue_with_an_id()
        test_workspace_is_required_and_travels()
        test_writes_json_with_date_and_non_ascii_characters()
        test_creates_the_folder_if_missing()
        test_leaves_no_temporary_files()
        test_write_is_atomic_tmp_then_rename()
        test_enum_values_match_orbit_swift()
        test_issue_with_every_status_and_priority_is_written_exactly()
        test_get_pending_orders_reads_only_top_level_json()
        test_find_issue_matches_the_exact_code_only()
        test_find_issue_compares_in_nfc()
        test_find_issue_with_a_blank_code_matches_nothing()
        test_ambiguous_code_only_offers_what_the_filters_can_pick()
        test_ambiguous_code_shows_each_choice_with_its_title()
        test_update_and_delete_orders_name_the_issue_of_a_repeated_code()
        test_update_and_delete_orders_of_a_unique_code_carry_only_the_code()
        test_a_code_repeats_as_find_issue_compares_it()
        test_a_move_keeps_the_issue_and_the_destination_apart()
        test_update_and_delete_never_pick_one_of_several()
    print("inbox.py OK. Now run the other API tests too.")
