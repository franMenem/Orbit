"""
Orbit API: updating and deleting issues that already exist in Orbit
===================================================================

Run it with:
    uv run python test_api_update_delete.py

Python cannot touch Orbit's database: it leaves a COMMAND in the inbox and
Orbit applies it (in ~1 second). That is why these endpoints answer 202
(Accepted = "received, it will be applied"), not 200.

models.py
  - IssueUpdate: the same fields as NewIssue (except id), ALL optional with
    default None (workspace included). title, if present, cannot be "".

inbox.py
  - A function that writes ANY dict to the inbox: it adds a new "id", writes
    atomically (.tmp + replace) and returns the dict with the id.
    save_new_issue uses it (so the write is not repeated).

main.py
  - PATCH /issues/{code}  (body: IssueUpdate)
      * If the code is not in the export: 404 and nothing is written.
      * Sends ONLY the fields that came in the body (if "title" is not sent,
        the command has no "title"). Careful: "due_date": null DOES count (it
        means "clear the date") and has to be in the command.
      * Empty body ({}): 422 and nothing is written.
      * Writes to the inbox: {"action": "update", "code": <Orbit's code>,
        ...the fields} and answers 202 with that (including the "id").
      * <Orbit's code> = the one the issue has in the export ("ORB-1"), even
        if the URL says "orb-1".
  - DELETE /issues/{code}
      * If the code is not in the export: 404 and nothing is written.
      * Writes {"action": "delete", "code": <Orbit's code>} and answers 202
        with that (including the "id").
"""

import json

import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "testkit"))
import orbit_testkit as testkit  # installs the write guard: keep it before product code

from fastapi.testclient import TestClient

from orbit_api import inbox, main
from orbit_api.models import IssuePriority, IssueStatus

env = testkit.Env()
client = TestClient(main.app)


def prepare():
    """The fixture export and an empty temp inbox."""
    main.EXPORT = env.export
    main.INBOX = env.new_dir()


def point_at_temp_dirs():
    env.patch(main, "INBOX", env.inbox)
    env.patch(main, "EXPORT", env.export)
    env.patch(inbox, "INBOX", env.trap)  # if an endpoint uses this, the trap fills up
    env.patch(inbox, "EXPORT", env.trap / "issues.json")


def files_in_inbox():
    return sorted(p.name for p in main.INBOX.iterdir())


def read_command(data):
    path = main.INBOX / f"{data['id']}.json"
    return json.loads(path.read_text(encoding="utf-8"))


# ------------------------------------------------------------------ PATCH


def test_patch_writes_an_update_command():
    prepare()
    response = client.patch("/issues/TST-2", json={"status": "done"})
    assert response.status_code == 202
    data = response.json()
    assert data["action"] == "update"
    assert data["code"] == "TST-2"
    assert data["status"] == "done"
    assert len(data["id"]) == 36
    assert set(data) == {"action", "id", "code", "status"}, (
        f"It must only send what came in the body, and it sent: {sorted(data)}"
    )
    assert read_command(data) == data, "The file must equal the response"


def test_patch_workspace_is_optional_and_travels_when_sent():
    prepare()
    data = client.patch("/issues/TST-2", json={"workspace": "Kleva"}).json()
    assert data["workspace"] == "Kleva"
    assert set(data) == {"action", "id", "code", "workspace"}
    assert read_command(data) == data
    data = client.patch("/issues/TST-2", json={"status": "done"}).json()
    assert "workspace" not in data, "not sent, so it must not travel"


def test_patch_uses_orbits_code():
    prepare()
    data = client.patch("/issues/tst-2", json={"priority": 4}).json()
    assert data["code"] == "TST-2"


def test_patch_several_fields():
    prepare()
    changes = {
        "title": "Review the config again",
        "priority": 4,
        "labels": ["api", "urgent"],
        "due_date": "2026-12-01",
    }
    data = client.patch("/issues/TST-2", json=changes).json()
    for field, value in changes.items():
        assert data[field] == value, f"{field} did not arrive correctly"


def test_patch_every_status_and_priority_travels_exactly():
    prepare()
    for status in IssueStatus:
        data = client.patch("/issues/TST-2", json={"status": status.value}).json()
        assert data["status"] == status.value
        assert read_command(data)["status"] == status.value
    for priority in IssuePriority:
        data = client.patch("/issues/TST-2", json={"priority": priority.value}).json()
        assert data["priority"] == priority.value


def test_patch_wrong_enum_spelling_gives_422_and_writes_nothing():
    prepare()
    for body in ({"status": "canceled"}, {"status": "in_progress"}, {"priority": 5}):
        assert client.patch("/issues/TST-2", json=body).status_code == 422
    assert files_in_inbox() == []


def test_patch_due_date_null_is_sent():
    prepare()
    data = client.patch("/issues/TST-2", json={"due_date": None}).json()
    assert "due_date" in data, "due_date: null means 'clear the date'"
    assert data["due_date"] is None


def test_patch_unknown_code_gives_404_and_writes_nothing():
    prepare()
    response = client.patch("/issues/TST-99", json={"status": "done"})
    assert response.status_code == 404
    assert files_in_inbox() == []


def test_patch_prefix_code_updates_the_exact_issue():
    prepare()
    assert (
        client.patch("/issues/TST-1", json={"status": "done"}).json()["code"] == "TST-1"
    )
    assert (
        client.patch("/issues/TST-10", json={"status": "done"}).json()["code"]
        == "TST-10"
    )
    assert (
        client.patch("/issues/tst-11", json={"status": "done"}).json()["code"]
        == "TST-11"
    )


def test_patch_partial_code_gives_404_and_writes_nothing():
    prepare()
    for bad in ("TST-", "ST-1", "TST-100", "TS"):
        response = client.patch(f"/issues/{bad}", json={"status": "done"})
        assert response.status_code == 404, f"{bad!r} must not match any issue"
    assert files_in_inbox() == []


def test_patch_invalid_gives_422_and_writes_nothing():
    prepare()
    assert (
        client.patch("/issues/TST-2", json={"status": "super-urgent"}).status_code
        == 422
    )
    assert client.patch("/issues/TST-2", json={"title": ""}).status_code == 422
    assert client.patch("/issues/TST-2", json={"priority": 9}).status_code == 422
    assert files_in_inbox() == []


def test_patch_empty_gives_422_and_writes_nothing():
    prepare()
    assert client.patch("/issues/TST-2", json={}).status_code == 422
    assert files_in_inbox() == []


def test_patch_whitespace_title_gives_422_and_writes_nothing():
    prepare()
    for title in ("   ", "\t", "\n "):
        assert client.patch("/issues/TST-2", json={"title": title}).status_code == 422
    assert files_in_inbox() == []


def test_patch_title_is_stored_stripped():
    prepare()
    data = client.patch("/issues/TST-2", json={"title": "  New title \n"}).json()
    assert data["title"] == "New title"
    assert read_command(data)["title"] == "New title"


# ----------------------------------------------------------------- DELETE


def test_delete_writes_a_delete_command():
    prepare()
    response = client.delete("/issues/tst-2")
    assert response.status_code == 202
    data = response.json()
    assert data["action"] == "delete"
    assert data["code"] == "TST-2"
    assert set(data) == {"action", "id", "code"}
    assert read_command(data) == data


def test_delete_prefix_code_deletes_the_exact_issue():
    prepare()
    assert client.delete("/issues/TST-1").json()["code"] == "TST-1"
    assert client.delete("/issues/TST-10").json()["code"] == "TST-10"
    assert client.delete("/issues/TST-11").json()["code"] == "TST-11"


def test_delete_unknown_code_gives_404_and_writes_nothing():
    prepare()
    assert client.delete("/issues/TST-99").status_code == 404
    assert files_in_inbox() == []


def test_delete_partial_code_gives_404_and_writes_nothing():
    prepare()
    for bad in ("TST-", "ST-1", "TST-100", "TS"):
        assert client.delete(f"/issues/{bad}").status_code == 404, f"{bad!r}"
    assert files_in_inbox() == []


# ---------------------------------------------------- previous behaviour, intact


def test_post_is_unchanged():
    prepare()
    data = client.post(
        "/issues", json={"title": "A", "project": "P", "workspace": "W"}
    ).json()
    assert "action" not in data
    assert read_command(data) == data


if __name__ == "__main__":
    with env:
        point_at_temp_dirs()
        test_patch_writes_an_update_command()
        test_patch_workspace_is_optional_and_travels_when_sent()
        test_patch_uses_orbits_code()
        test_patch_several_fields()
        test_patch_every_status_and_priority_travels_exactly()
        test_patch_wrong_enum_spelling_gives_422_and_writes_nothing()
        test_patch_due_date_null_is_sent()
        test_patch_unknown_code_gives_404_and_writes_nothing()
        test_patch_prefix_code_updates_the_exact_issue()
        test_patch_partial_code_gives_404_and_writes_nothing()
        test_patch_invalid_gives_422_and_writes_nothing()
        test_patch_empty_gives_422_and_writes_nothing()
        test_patch_whitespace_title_gives_422_and_writes_nothing()
        test_patch_title_is_stored_stripped()
        test_delete_writes_a_delete_command()
        test_delete_prefix_code_deletes_the_exact_issue()
        test_delete_unknown_code_gives_404_and_writes_nothing()
        test_delete_partial_code_gives_404_and_writes_nothing()
        test_post_is_unchanged()
        print("Orbit API update/delete tests complete")
    print("test_api_update_delete OK")
