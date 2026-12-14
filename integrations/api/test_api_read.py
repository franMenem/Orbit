"""
Orbit API: reading what is already in Orbit
===========================================

Run it with:
    uv run python test_api_read.py

Orbit exports ALL its issues to a file (Orbit writes it, we only read it):
    ~/Library/Application Support/Orbit/Export/issues.json
It is a LIST of issues. Each one has, among others, a "code" (e.g. "ORB-12").

inbox.py
  - EXPORT: constant with the path of that file (next to INBOX).

main.py
  - EXPORT imported from inbox.py (the tests replace it through main.EXPORT,
    just like main.INBOX).
  - GET /issues: returns the list in EXPORT. If the file does not exist yet, [].
  - GET /issues/pendientes: what is in the inbox. The tests in
    test_api_create.py already point here.
  - GET /issues/{code}: returns the issue with that code. Case-insensitive:
    "orb-2" finds "ORB-2". If it does not exist: 404.
  - WATCH OUT for the order: /issues/pendientes and /issues/{code} look alike.
    Run the tests and, if "pendientes" gives you a 404, read the "Order
    matters" section of the FastAPI docs.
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
    "due_date": None,
    "labels": ["api"],
    "created_at": "2026-11-06T09:00:00Z",
    "updated_at": "2026-11-06T09:00:00Z",
}
ISSUE_2 = {
    "code": "ORB-2",
    "title": "Fix the login",
    "project": "Orbit",
    "details": "",
    "solution": "",
    "status": "inProgress",
    "priority": 3,
    "due_date": "2026-11-10",
    "labels": ["bug"],
    "created_at": "2026-11-06T10:00:00Z",
    "updated_at": "2026-11-06T10:30:00Z",
}


def new_temp_dir():
    return Path(tempfile.mkdtemp())


def export(issues):
    """Simulate what Orbit does: write the list to a temporary issues.json."""
    main.EXPORT = new_temp_dir() / "issues.json"
    main.EXPORT.write_text(json.dumps(issues, ensure_ascii=False), encoding="utf-8")


main.INBOX = new_temp_dir()  # never the real inbox
main.EXPORT = new_temp_dir() / "does-not-exist.json"  # never the real export
client = TestClient(main.app)


def test_get_without_export_returns_empty_list():
    main.EXPORT = new_temp_dir() / "not-yet" / "issues.json"
    response = client.get("/issues")
    assert response.status_code == 200
    assert response.json() == []


def test_get_returns_what_orbit_exported():
    export([ISSUE_1, ISSUE_2])
    assert client.get("/issues").json() == [ISSUE_1, ISSUE_2]


def test_get_by_code():
    export([ISSUE_1, ISSUE_2])
    response = client.get("/issues/ORB-2")
    assert response.status_code == 200
    assert response.json() == ISSUE_2


def test_get_by_code_is_case_insensitive():
    export([ISSUE_1, ISSUE_2])
    assert client.get("/issues/orb-2").json()["code"] == "ORB-2"


def test_get_unknown_code_gives_404():
    export([ISSUE_1, ISSUE_2])
    assert client.get("/issues/ORB-99").status_code == 404


def test_get_code_without_export_gives_404():
    main.EXPORT = new_temp_dir() / "issues.json"
    assert client.get("/issues/ORB-1").status_code == 404


def test_pending_still_works():
    main.INBOX = new_temp_dir()
    client.post("/issues", json={"title": "A", "project": "P"})
    response = client.get("/issues/pendientes")
    assert response.status_code == 200, "Is /issues/{code} swallowing it?"
    assert len(response.json()) == 1


if __name__ == "__main__":
    test_get_without_export_returns_empty_list()
    test_get_returns_what_orbit_exported()
    test_get_by_code()
    test_get_by_code_is_case_insensitive()
    test_get_unknown_code_gives_404()
    test_get_code_without_export_gives_404()
    test_pending_still_works()
    print("Orbit API read tests complete")
