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

import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "testkit"))
import orbit_testkit as testkit  # installs the write guard: keep it before product code

from fastapi.testclient import TestClient

from orbit_api import inbox, main

env = testkit.Env()
client = TestClient(main.app)

# The fixture export (see testkit/orbit_testkit.py): TST-n codes, TST-10 listed
# before TST-1, all statuses/priorities, >10 projects.
ISSUES = testkit.fixture_issues()
BY_CODE = {issue["code"]: issue for issue in ISSUES}


def use_export(issues):
    """Simulate what Orbit does: write the list to a temporary issues.json."""
    path = env.new_dir() / "issues.json"
    path.write_text(json.dumps(issues, ensure_ascii=False), encoding="utf-8")
    main.EXPORT = path


def point_at_temp_dirs():
    env.patch(main, "INBOX", env.inbox)
    env.patch(main, "EXPORT", env.export)
    env.patch(inbox, "INBOX", env.trap)
    env.patch(inbox, "EXPORT", env.trap / "issues.json")


def test_get_without_export_returns_empty_list():
    main.EXPORT = env.new_dir() / "not-yet" / "issues.json"
    response = client.get("/issues")
    assert response.status_code == 200
    assert response.json() == []


def test_get_returns_what_orbit_exported():
    use_export(ISSUES)
    assert client.get("/issues").json() == ISSUES


def test_fixture_export_is_the_default_one():
    main.EXPORT = env.export
    assert client.get("/issues").json() == ISSUES


def test_issues_expose_their_workspace():
    use_export(ISSUES)
    listed = client.get("/issues").json()
    assert all(issue["workspace"] for issue in listed), "every row has a workspace"
    assert {i["code"]: i["workspace"] for i in listed} == {
        code: issue["workspace"] for code, issue in BY_CODE.items()
    }
    assert len({i["workspace"] for i in listed}) > 1, "the fixture mixes workspaces"
    for code, issue in BY_CODE.items():
        assert client.get(f"/issues/{code}").json()["workspace"] == issue["workspace"]


def test_get_by_code():
    use_export(ISSUES)
    for code, issue in BY_CODE.items():
        response = client.get(f"/issues/{code}")
        assert response.status_code == 200
        assert response.json() == issue, f"{code} came back as another issue"


def test_prefix_code_returns_the_exact_issue():
    """TST-1 is a prefix of TST-10 and TST-11, which come first in the export."""
    use_export(ISSUES)
    assert client.get("/issues/TST-1").json()["code"] == "TST-1"
    assert client.get("/issues/TST-10").json()["code"] == "TST-10"
    assert client.get("/issues/TST-11").json()["code"] == "TST-11"
    assert client.get("/issues/tst-1").json()["code"] == "TST-1"


def test_get_by_code_is_case_insensitive():
    use_export(ISSUES)
    assert client.get("/issues/tst-2").json()["code"] == "TST-2"
    assert client.get("/issues/Tst-2").json()["code"] == "TST-2"


def test_get_unknown_code_gives_404():
    use_export(ISSUES)
    assert client.get("/issues/TST-99").status_code == 404


def test_partial_codes_give_404():
    """A prefix or a substring of a real code is not that code."""
    use_export(ISSUES)
    for bad in ("TST-", "ST-1", "TST-100", "TST-0", "TS", "ZZZ-12345"):
        response = client.get(f"/issues/{bad}")
        assert response.status_code == 404, f"{bad!r} must not match any issue"


def test_get_code_without_export_gives_404():
    main.EXPORT = env.new_dir() / "issues.json"
    assert client.get("/issues/TST-1").status_code == 404


def test_comments_in_the_export_are_not_exposed():
    """Orbit's export carries `comments` (for an external script reading the file);
    the HTTP API leaves them out of both GET endpoints."""
    commented = dict(ISSUES[0])
    commented["comments"] = [
        {"id": "11111111-1111-1111-1111-111111111111", "text": "[client] hello", "created_at": "2026-11-06T09:00:00Z"}
    ]
    use_export([commented] + ISSUES[1:])
    listed = client.get("/issues").json()
    assert all("comments" not in issue for issue in listed)
    assert len(listed) == len(ISSUES)
    response = client.get(f"/issues/{commented['code']}")
    assert response.status_code == 200
    assert "comments" not in response.json()
    assert response.json()["title"] == commented["title"]


def test_pending_still_works():
    main.INBOX = env.new_dir()
    client.post("/issues", json={"title": "A", "project": "P", "workspace": "W"})
    response = client.get("/issues/pendientes")
    assert response.status_code == 200, "Is /issues/{code} swallowing it?"
    assert len(response.json()) == 1


if __name__ == "__main__":
    with env:
        point_at_temp_dirs()
        test_get_without_export_returns_empty_list()
        test_get_returns_what_orbit_exported()
        test_fixture_export_is_the_default_one()
        test_issues_expose_their_workspace()
        test_get_by_code()
        test_prefix_code_returns_the_exact_issue()
        test_get_by_code_is_case_insensitive()
        test_get_unknown_code_gives_404()
        test_partial_codes_give_404()
        test_get_code_without_export_gives_404()
        test_comments_in_the_export_are_not_exposed()
        test_pending_still_works()
        print("Orbit API read tests complete")
    print("test_api_read OK")
