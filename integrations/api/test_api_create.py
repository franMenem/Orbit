"""
Orbit API: POST /issues and the inbox
=====================================

These tests are the SPECIFICATION for creating issues: models.py and main.py
have to make all of them pass. Run them with:
    uv run python test_api_create.py

What has to exist:

models.py
  - IssueStatus: a string Enum with the SAME values as Orbit (Swift):
        backlog, todo, inProgress, done, cancelled
  - IssuePriority: an integer Enum, same as Orbit:
        none=0, low=1, medium=2, high=3, urgent=4
  - NewIssue (Pydantic), what the client sends:
        title      text, required, cannot be empty
        project    text, required (the NAME of the project in Orbit)
        workspace  text, required (the NAME of the project's workspace)
        details    text, optional, defaults to ""
        status     IssueStatus, optional, defaults to backlog
        priority   IssuePriority, optional, defaults to none
        due_date   date (datetime.date), optional, defaults to None
        solution   text, optional, defaults to ""
        labels     LIST of texts, defaults to [] (empty list)
  - A create WITHOUT workspace is a 422 and writes nothing.
  - Sending labels as a single text ("bug") instead of a list is a 422.

main.py
  - POST /issues: receives a NewIssue and answers with status 201 (Created),
    returning the received issue + a new "id" field (a UUID as text).

The inbox
---------
main.py
  - INBOX: a module-level variable with the folder (a pathlib.Path):
        ~/Library/Application Support/Orbit/Inbox
    The tests replace it with a temporary folder, so they never fill the real
    inbox.
  - Every created issue is saved to INBOX / "<id>.json", with the SAME content
    the response returns.
  - If the folder does not exist, the API creates it (with its parents).
  - Non-ASCII characters are saved as they are (not as "\\u00e9" escapes).
  - An invalid request (422) writes nothing.

GET /issues/pendientes
----------------------
main.py
  - GET /issues/pendientes (it used to be GET /issues; moved when the export
    endpoints were added): answers 200 with a LIST of the issues sitting in the
    inbox (the ones Orbit has not imported yet; Orbit deletes them once applied).
  - Each element is the content of a "<id>.json", as is.
  - If the folder does not exist yet, answers [] (not an error).
  - Only .json files count: any other file in the folder is ignored.
  - Order does not matter (the tests do not check it).
"""

import json
import os
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "testkit"))
import orbit_testkit as testkit  # installs the write guard: keep it before product code

from fastapi.testclient import TestClient

import orbit_api.main
from orbit_api import inbox
from pydantic import ValidationError

from orbit_api.models import IssuePriority, IssueStatus, NewIssue

env = testkit.Env()
client = TestClient(orbit_api.main.app, base_url="http://localhost")


def new_inbox_dir():
    """A temporary empty folder, different every time (deleted when the Env exits)."""
    return env.new_dir()


def point_at_temp_dirs():
    """Point the code at the temp inbox / fixture export; trap the 'real' constants."""
    env.patch(orbit_api.main, "INBOX", env.inbox)
    env.patch(orbit_api.main, "EXPORT", env.export)
    env.patch(inbox, "INBOX", env.trap)  # if an endpoint uses this, the trap fills up
    env.patch(inbox, "EXPORT", env.trap / "issues.json")


def test_creates_minimal_issue_with_defaults():
    response = client.post(
        "/issues",
        json={"title": "Pay the taxes", "project": "Personal", "workspace": "W"},
    )
    assert response.status_code == 201
    data = response.json()
    assert data["title"] == "Pay the taxes"
    assert data["project"] == "Personal"
    assert data["workspace"] == "W"
    assert data["details"] == ""
    assert data["status"] == "backlog"
    assert data["priority"] == 0
    assert data["due_date"] is None
    assert len(data["id"]) == 36, "A UUID as text has 36 characters"


def test_creates_full_issue():
    issue = {
        "title": "Finish the system prompt",
        "project": "Email agent",
        "workspace": "W",
        "details": "Move everything to English",
        "status": "inProgress",
        "priority": 3,
        "due_date": "2026-11-10",
    }
    response = client.post("/issues", json=issue)
    assert response.status_code == 201
    data = response.json()
    for field, value in issue.items():
        assert data[field] == value, f"The field {field} did not come back the same"


def test_each_issue_has_its_own_id():
    a = client.post(
        "/issues", json={"title": "A", "project": "P", "workspace": "W"}
    ).json()
    b = client.post(
        "/issues", json={"title": "B", "project": "P", "workspace": "W"}
    ).json()
    assert a["id"] != b["id"]


def test_missing_workspace_gives_422():
    response = client.post("/issues", json={"title": "A", "project": "P"})
    assert response.status_code == 422
    assert "workspace" in response.text, "the error has to say what is missing"


def test_missing_title_gives_422():
    assert (
        client.post("/issues", json={"project": "P", "workspace": "W"}).status_code
        == 422
    )


def test_empty_title_gives_422():
    assert (
        client.post(
            "/issues", json={"title": "", "project": "P", "workspace": "W"}
        ).status_code
        == 422
    )


def test_invalid_status_gives_422():
    response = client.post(
        "/issues",
        json={"title": "X", "project": "P", "workspace": "W", "status": "super-urgent"},
    )
    assert response.status_code == 422


def test_out_of_range_priority_gives_422():
    response = client.post(
        "/issues", json={"title": "X", "project": "P", "workspace": "W", "priority": 9}
    )
    assert response.status_code == 422


def test_invalid_date_gives_422():
    response = client.post(
        "/issues",
        json={"title": "X", "project": "P", "workspace": "W", "due_date": "tomorrow"},
    )
    assert response.status_code == 422


# ------------------------------------------------------------------ inbox


def test_creates_one_json_per_issue():
    orbit_api.main.INBOX = new_inbox_dir()
    data = client.post(
        "/issues", json={"title": "A", "project": "P", "workspace": "W"}
    ).json()
    path = orbit_api.main.INBOX / f"{data['id']}.json"
    assert path.exists(), f"Could not find {path.name} in the inbox"
    assert json.loads(path.read_text(encoding="utf-8")) == data, (
        "The file must have the same content the response returns"
    )


def test_json_with_date_and_non_ascii_characters():
    orbit_api.main.INBOX = new_inbox_dir()
    issue = {
        "title": "Review the café configuration",
        "project": "Orbit",
        "workspace": "W",
        "due_date": "2026-11-10",
    }
    data = client.post("/issues", json=issue).json()
    text = (orbit_api.main.INBOX / f"{data['id']}.json").read_text(encoding="utf-8")
    assert "2026-11-10" in text
    assert "café" in text, "Non-ASCII characters must be kept as they are"


def test_creates_the_folder_if_it_does_not_exist():
    orbit_api.main.INBOX = new_inbox_dir() / "Orbit" / "Inbox"
    data = client.post(
        "/issues", json={"title": "A", "project": "P", "workspace": "W"}
    ).json()
    assert (orbit_api.main.INBOX / f"{data['id']}.json").exists()


def test_invalid_request_writes_nothing():
    orbit_api.main.INBOX = new_inbox_dir()
    client.post("/issues", json={"title": "", "project": "P", "workspace": "W"})
    assert list(orbit_api.main.INBOX.iterdir()) == []


def test_missing_workspace_writes_nothing():
    orbit_api.main.INBOX = new_inbox_dir()
    client.post("/issues", json={"title": "A", "project": "P"})
    assert list(orbit_api.main.INBOX.iterdir()) == []


def test_missing_project_gives_422_and_writes_nothing():
    orbit_api.main.INBOX = new_inbox_dir()
    response = client.post("/issues", json={"title": "A", "workspace": "W"})
    assert response.status_code == 422
    assert "project" in response.text, "the error has to say what is missing"
    assert list(orbit_api.main.INBOX.iterdir()) == []
    # NewIssue itself rejects it too (a default like project="" would not)
    try:
        NewIssue(title="A", workspace="W")
    except ValidationError as error:
        assert "project" in str(error)
    else:
        raise AssertionError("NewIssue without project should raise ValidationError")


def test_whitespace_only_title_gives_422_and_writes_nothing():
    orbit_api.main.INBOX = new_inbox_dir()
    for title in ("   ", "\t", "\n", " \n\t "):
        response = client.post(
            "/issues", json={"title": title, "project": "P", "workspace": "W"}
        )
        assert response.status_code == 422, f"title {title!r} must be rejected"
        assert "title" in response.text
        try:
            NewIssue(title=title, project="P", workspace="W")
        except ValidationError:
            pass
        else:
            raise AssertionError(f"NewIssue(title={title!r}) should raise")
    assert list(orbit_api.main.INBOX.iterdir()) == []


def test_title_is_stored_stripped():
    orbit_api.main.INBOX = new_inbox_dir()
    data = client.post(
        "/issues", json={"title": "  Pay  taxes \n", "project": "P", "workspace": "W"}
    ).json()
    assert data["title"] == "Pay  taxes", "stripped at the ends, inner spaces kept"
    on_disk = json.loads(
        (orbit_api.main.INBOX / f"{data['id']}.json").read_text(encoding="utf-8")
    )
    assert on_disk["title"] == "Pay  taxes"


def test_order_carries_the_workspace():
    orbit_api.main.INBOX = new_inbox_dir()
    data = client.post(
        "/issues", json={"title": "A", "project": "P", "workspace": "Side Projects"}
    ).json()
    assert data["workspace"] == "Side Projects"
    on_disk = json.loads(
        (orbit_api.main.INBOX / f"{data['id']}.json").read_text(encoding="utf-8")
    )
    assert on_disk["workspace"] == "Side Projects", "the workspace must reach the file"


def test_each_issue_is_a_different_file():
    orbit_api.main.INBOX = new_inbox_dir()
    client.post("/issues", json={"title": "A", "project": "P", "workspace": "W"})
    client.post("/issues", json={"title": "B", "project": "P", "workspace": "W"})
    assert len(list(orbit_api.main.INBOX.glob("*.json"))) == 2


# ---------------------------------------------------------------- pending


def test_get_without_folder_returns_empty_list():
    orbit_api.main.INBOX = new_inbox_dir() / "not" / "yet" / "there"
    response = client.get("/issues/pendientes")
    assert response.status_code == 200
    assert response.json() == []


def test_get_returns_the_created_issues():
    orbit_api.main.INBOX = new_inbox_dir()
    a = client.post(
        "/issues", json={"title": "A", "project": "P", "workspace": "W"}
    ).json()
    b = client.post(
        "/issues", json={"title": "B", "project": "P", "workspace": "W"}
    ).json()
    items = client.get("/issues/pendientes").json()
    assert len(items) == 2
    assert {issue["id"] for issue in items} == {a["id"], b["id"]}


def test_get_returns_the_full_content():
    orbit_api.main.INBOX = new_inbox_dir()
    created = client.post(
        "/issues",
        json={
            "title": "Review the configuration",
            "project": "Orbit",
            "workspace": "W",
            "status": "todo",
            "priority": 2,
            "due_date": "2026-11-20",
        },
    ).json()
    assert client.get("/issues/pendientes").json() == [created]


def test_get_ignores_what_is_not_json():
    orbit_api.main.INBOX = new_inbox_dir()
    client.post("/issues", json={"title": "A", "project": "P", "workspace": "W"})
    (orbit_api.main.INBOX / ".DS_Store").write_text("macOS junk")
    (orbit_api.main.INBOX / "notes.txt").write_text("this is not an issue")
    assert len(client.get("/issues/pendientes").json()) == 1


def test_get_ignores_failed_folder_and_leftover_tmp():
    """Orbit moves orders it cannot apply to Failed/; a crash can leave a .tmp."""
    orbit_api.main.INBOX = new_inbox_dir()
    created = client.post(
        "/issues", json={"title": "A", "project": "P", "workspace": "W"}
    ).json()
    failed = orbit_api.main.INBOX / "Failed"
    failed.mkdir()
    (failed / "old.json").write_text(
        json.dumps(
            {"id": "failed-order", "title": "Failed", "project": "P", "workspace": "W"}
        ),
        encoding="utf-8",
    )
    (orbit_api.main.INBOX / "half.tmp").write_text('{"id": "x', encoding="utf-8")
    items = client.get("/issues/pendientes").json()
    assert [item["id"] for item in items] == [created["id"]], (
        f"only the top-level .json is pending, got {[i.get('id') for i in items]}"
    )


# ------------------------------------------------------- labels and solution


def test_labels_and_solution_defaults():
    orbit_api.main.INBOX = new_inbox_dir()
    data = client.post(
        "/issues", json={"title": "A", "project": "P", "workspace": "W"}
    ).json()
    assert data["solution"] == ""
    assert data["labels"] == []


def test_labels_and_solution_are_saved():
    orbit_api.main.INBOX = new_inbox_dir()
    issue = {
        "title": "Fix the login",
        "project": "Orbit",
        "workspace": "W",
        "solution": "The token had to be renewed",
        "labels": ["bug", "api"],
    }
    data = client.post("/issues", json=issue).json()
    assert data["solution"] == "The token had to be renewed"
    assert data["labels"] == ["bug", "api"]
    in_file = json.loads(
        (orbit_api.main.INBOX / f"{data['id']}.json").read_text(encoding="utf-8")
    )
    assert in_file["labels"] == ["bug", "api"], "The labels must reach the file"


def test_every_status_and_priority_is_accepted_and_saved_exactly():
    orbit_api.main.INBOX = new_inbox_dir()
    for status in IssueStatus:
        for priority in IssuePriority:
            response = client.post(
                "/issues",
                json={
                    "title": "T",
                    "project": "P",
                    "workspace": "W",
                    "status": status.value,
                    "priority": priority.value,
                },
            )
            assert response.status_code == 201, response.text
            data = response.json()
            assert data["status"] == status.value and data["priority"] == priority.value
            on_disk = json.loads(
                (orbit_api.main.INBOX / f"{data['id']}.json").read_text(
                    encoding="utf-8"
                )
            )
            assert on_disk == data


def test_wrong_enum_spellings_give_422():
    for bad in ("canceled", "in_progress", "inprogress", "Done", ""):
        response = client.post(
            "/issues",
            json={"title": "X", "project": "P", "workspace": "W", "status": bad},
        )
        assert response.status_code == 422, f"status {bad!r} must be rejected"
    for bad in (-1, 5, "high"):
        response = client.post(
            "/issues",
            json={"title": "X", "project": "P", "workspace": "W", "priority": bad},
        )
        assert response.status_code == 422, f"priority {bad!r} must be rejected"


def test_writes_go_to_tmp_then_rename_to_json():
    orbit_api.main.INBOX = new_inbox_dir()
    with testkit.record_writes() as events:
        data = client.post(
            "/issues", json={"title": "A", "project": "P", "workspace": "W"}
        ).json()
    final = os.path.realpath(orbit_api.main.INBOX / f"{data['id']}.json").casefold()
    temp = os.path.realpath(orbit_api.main.INBOX / f"{data['id']}.tmp").casefold()
    direct = [
        paths
        for op, paths in events
        if paths and paths[0] == final and "replace" not in op and "rename" not in op
    ]
    assert not direct, "the endpoint wrote the .json directly instead of .tmp + rename"
    assert any(paths == (temp, final) for op, paths in events), (
        "the .tmp has to be renamed to the .json"
    )


def test_labels_must_be_a_list():
    response = client.post(
        "/issues",
        json={"title": "A", "project": "P", "workspace": "W", "labels": "bug"},
    )
    assert response.status_code == 422


if __name__ == "__main__":
    with env:
        point_at_temp_dirs()
        test_creates_minimal_issue_with_defaults()
        test_creates_full_issue()
        test_each_issue_has_its_own_id()
        test_missing_title_gives_422()
        test_missing_workspace_gives_422()
        test_empty_title_gives_422()
        test_invalid_status_gives_422()
        test_out_of_range_priority_gives_422()
        test_invalid_date_gives_422()
        print("Create OK")

        test_creates_one_json_per_issue()
        test_json_with_date_and_non_ascii_characters()
        test_creates_the_folder_if_it_does_not_exist()
        test_invalid_request_writes_nothing()
        test_missing_workspace_writes_nothing()
        test_missing_project_gives_422_and_writes_nothing()
        test_whitespace_only_title_gives_422_and_writes_nothing()
        test_title_is_stored_stripped()
        test_order_carries_the_workspace()
        test_each_issue_is_a_different_file()
        test_every_status_and_priority_is_accepted_and_saved_exactly()
        test_wrong_enum_spellings_give_422()
        test_writes_go_to_tmp_then_rename_to_json()
        print("Inbox OK")

        test_get_without_folder_returns_empty_list()
        test_get_returns_the_created_issues()
        test_get_returns_the_full_content()
        test_get_ignores_what_is_not_json()
        test_get_ignores_failed_folder_and_leftover_tmp()
        print("Pending OK")

        test_labels_and_solution_defaults()
        test_labels_and_solution_are_saved()
        test_labels_must_be_a_list()
        print("Orbit API create tests complete")
    print("test_api_create OK")
