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
    default None. title, if present, cannot be "".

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
import tempfile
from pathlib import Path

from fastapi.testclient import TestClient

from orbit_api import main

ISSUE_1 = {
    "code": "ORB-1",
    "title": "Review the configuration",
    "project": "Orbit",
    "details": "",
    "solution": "",
    "status": "todo",
    "priority": 2,
    "due_date": "2026-11-20",
    "labels": ["api"],
    "created_at": "2026-11-06T09:00:00Z",
    "updated_at": "2026-11-06T09:00:00Z",
}


def new_temp_dir():
    return Path(tempfile.mkdtemp())


def prepare():
    """A fake export with ISSUE_1 and an empty inbox, both temporary."""
    main.EXPORT = new_temp_dir() / "issues.json"
    main.EXPORT.write_text(json.dumps([ISSUE_1], ensure_ascii=False), encoding="utf-8")
    main.INBOX = new_temp_dir()


def files_in_inbox():
    return list(main.INBOX.glob("*.json"))


def read_command(data):
    path = main.INBOX / f"{data['id']}.json"
    return json.loads(path.read_text(encoding="utf-8"))


main.INBOX = new_temp_dir()  # never the real inbox
main.EXPORT = new_temp_dir() / "does-not-exist.json"  # never the real export
client = TestClient(main.app)


# ------------------------------------------------------------------ PATCH


def test_patch_writes_an_update_command():
    prepare()
    response = client.patch("/issues/ORB-1", json={"status": "done"})
    assert response.status_code == 202
    data = response.json()
    assert data["action"] == "update"
    assert data["code"] == "ORB-1"
    assert data["status"] == "done"
    assert len(data["id"]) == 36
    assert set(data) == {"action", "id", "code", "status"}, (
        f"It must only send what came in the body, and it sent: {sorted(data)}"
    )
    assert read_command(data) == data, "The file must equal the response"


def test_patch_uses_orbits_code():
    prepare()
    data = client.patch("/issues/orb-1", json={"priority": 4}).json()
    assert data["code"] == "ORB-1"


def test_patch_several_fields():
    prepare()
    changes = {
        "title": "Review the config again",
        "priority": 4,
        "labels": ["api", "urgent"],
        "due_date": "2026-12-01",
    }
    data = client.patch("/issues/ORB-1", json=changes).json()
    for field, value in changes.items():
        assert data[field] == value, f"{field} did not arrive correctly"


def test_patch_due_date_null_is_sent():
    prepare()
    data = client.patch("/issues/ORB-1", json={"due_date": None}).json()
    assert "due_date" in data, "due_date: null means 'clear the date'"
    assert data["due_date"] is None


def test_patch_unknown_code_gives_404_and_writes_nothing():
    prepare()
    response = client.patch("/issues/ORB-99", json={"status": "done"})
    assert response.status_code == 404
    assert files_in_inbox() == []


def test_patch_invalid_gives_422_and_writes_nothing():
    prepare()
    assert (
        client.patch("/issues/ORB-1", json={"status": "super-urgent"}).status_code
        == 422
    )
    assert client.patch("/issues/ORB-1", json={"title": ""}).status_code == 422
    assert client.patch("/issues/ORB-1", json={"priority": 9}).status_code == 422
    assert files_in_inbox() == []


def test_patch_empty_gives_422_and_writes_nothing():
    prepare()
    assert client.patch("/issues/ORB-1", json={}).status_code == 422
    assert files_in_inbox() == []


# ----------------------------------------------------------------- DELETE


def test_delete_writes_a_delete_command():
    prepare()
    response = client.delete("/issues/orb-1")
    assert response.status_code == 202
    data = response.json()
    assert data["action"] == "delete"
    assert data["code"] == "ORB-1"
    assert set(data) == {"action", "id", "code"}
    assert read_command(data) == data


def test_delete_unknown_code_gives_404_and_writes_nothing():
    prepare()
    assert client.delete("/issues/ORB-99").status_code == 404
    assert files_in_inbox() == []


# ---------------------------------------------------- previous behaviour, intact


def test_post_is_unchanged():
    prepare()
    data = client.post("/issues", json={"title": "A", "project": "P"}).json()
    assert "action" not in data
    assert read_command(data) == data


if __name__ == "__main__":
    test_patch_writes_an_update_command()
    test_patch_uses_orbits_code()
    test_patch_several_fields()
    test_patch_due_date_null_is_sent()
    test_patch_unknown_code_gives_404_and_writes_nothing()
    test_patch_invalid_gives_422_and_writes_nothing()
    test_patch_empty_gives_422_and_writes_nothing()
    test_delete_writes_a_delete_command()
    test_delete_unknown_code_gives_404_and_writes_nothing()
    test_post_is_unchanged()
    print("Orbit API update/delete tests complete")
