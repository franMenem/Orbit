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
      * ?workspace= and ?project= say which issue when the code repeats (the
        same names in the body are where to move it). Only then the command
        also has "issue_workspace" and "issue_project". Ambiguous: 409.
      * <Orbit's code> = the one the issue has in the export ("ORB-1"), even
        if the URL says "orb-1".
  - DELETE /issues/{code}
      * If the code is not in the export: 404 and nothing is written.
      * Writes {"action": "delete", "code": <Orbit's code>} and answers 202
        with that (including the "id").
      * ?workspace= and ?project= as in PATCH; only for a repeated code the
        command has "workspace" and "project". Ambiguous: 409.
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
client = TestClient(main.app, base_url="http://localhost")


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


# ------------------------------------------------------------------ comments


def test_post_comment_writes_an_add_comment_command():
    prepare()
    response = client.post("/issues/tst-1/comments", json={"text": "  [client] Done.\nLive now.  "})
    assert response.status_code == 202
    order = response.json()
    assert order == {
        "id": order["id"],
        "action": "add_comment",
        "code": "TST-1",
        "workspace": "Kleva",
        "project": "Alpha",
        "text": "[client] Done.\nLive now.",
    }
    assert files_in_inbox() == [f"{order['id']}.json"]
    assert read_command(order) == order


def test_post_comment_unknown_code_gives_404():
    prepare()
    for bad in ("TST-99", "TST-", "ST-1"):
        response = client.post(f"/issues/{bad}/comments", json={"text": "hello"})
        assert response.status_code == 404
        assert response.json()["detail"] == "That ticket does not exist"
    assert files_in_inbox() == []


def test_post_blank_comment_gives_422():
    prepare()
    for body in ({}, {"text": ""}, {"text": " \n\t "}, {"text": None}, {"text": 3}):
        response = client.post("/issues/TST-1/comments", json=body)
        assert response.status_code == 422, body
    assert files_in_inbox() == []


def use_repeated_codes():
    prepare()
    main.EXPORT = env.new_dir() / "issues.json"
    main.EXPORT.write_text(
        json.dumps(testkit.fixture_issues_with_repeated_codes()), encoding="utf-8"
    )


def test_post_comment_ambiguous_code_gives_409_and_writes_nothing():
    use_repeated_codes()
    for body in ({}, {"workspace": " ", "project": ""}, {"workspace": None}):
        response = client.post("/issues/tst-1/comments", json={"text": "x", **body})
        assert response.status_code == 409, body
        assert response.json()["detail"]["options"] == [
            {"workspace": "Kleva", "project": "Alpha", "title": "Fixture TST-1"},
            {"workspace": "personal", "project": "Roadmap", "title": "Twin"},
        ]
    for body in ({}, {"workspace": "personal", "project": "alpha"}):
        response = client.post("/issues/TST-2/comments", json={"text": "x", **body})
        assert response.status_code == 409, body
        detail = response.json()["detail"]
        assert detail["options"] == []
        assert "inside the same project" in detail["message"]
    assert files_in_inbox() == []


def test_post_qualified_comment():
    use_repeated_codes()
    response = client.post(
        "/issues/tst-1/comments", json={"text": "x", "workspace": " Personal "}
    )
    assert response.status_code == 202
    order = response.json()
    assert (order["code"], order["workspace"], order["project"]) == (
        "TST-1",
        "personal",
        "Roadmap",
    )
    assert read_command(order) == order
    response = client.post(
        "/issues/TST-1/comments", json={"text": "x", "workspace": "Solo"}
    )
    assert response.status_code == 404
    assert len(files_in_inbox()) == 1


def use_one_issue():
    """An export with one issue with invented names, and an empty inbox."""
    prepare()
    main.EXPORT = env.new_dir() / "issues.json"
    row = {**testkit.fixture_issues()[0], "code": "ACM-1", "workspace": "Acme Labs", "project": "Portal"}
    main.EXPORT.write_text(json.dumps([row]), encoding="utf-8")


def post_comment(text="x"):
    return client.post("/issues/acm-1/comments", json={"text": text})


def test_post_comment_with_a_pending_delete_gives_409():
    use_one_issue()
    pending = main.INBOX / "pending.json"
    pending.write_text(json.dumps({"action": "delete", "code": " acm-1 "}), encoding="utf-8")
    response = post_comment()
    assert response.status_code == 409
    message = response.json()["detail"]["message"]
    assert "pending deletion" in message and "ACM-1" in message and "Try again" in message
    assert response.json()["detail"]["options"] == []
    assert files_in_inbox() == ["pending.json"]


def test_post_comment_ignores_other_orders_and_unreadable_files():
    use_one_issue()
    others = {
        "other.json": json.dumps({"action": "delete", "code": "ACM-10"}),
        "update.json": json.dumps({"action": "update", "code": "ACM-1"}),
        "new.json": json.dumps({"title": "A new issue"}),
        "list.json": "[1]",
        "number.json": json.dumps({"action": "delete", "code": 3}),
        "half.json": '{"action": "del',
    }
    for name, content in others.items():
        (main.INBOX / name).write_text(content, encoding="utf-8")
    (main.INBOX / "binary.json").write_bytes(b"\xff\xfe\x00")
    (main.INBOX / "folder.json").mkdir()  # cannot be read: IsADirectoryError
    assert post_comment().status_code == 202


def test_post_comment_survives_a_file_that_disappears():
    use_one_issue()
    (main.INBOX / "gone.json").write_text("{}", encoding="utf-8")
    read_text = Path.read_text

    def vanishing(path, *args, **kwargs):
        if path.name == "gone.json":
            raise FileNotFoundError(path)
        return read_text(path, *args, **kwargs)

    Path.read_text = vanishing
    try:
        assert post_comment().status_code == 202
    finally:
        Path.read_text = read_text


def test_patch_and_delete_on_an_ambiguous_code_give_409_and_write_nothing():
    use_repeated_codes()
    for params in ({}, {"workspace": " ", "project": ""}):
        for response in (
            client.patch("/issues/tst-1", params=params, json={"status": "done"}),
            client.delete("/issues/tst-1", params=params),
        ):
            assert response.status_code == 409, params
            assert response.json()["detail"]["options"] == [
                {"workspace": "Kleva", "project": "Alpha", "title": "Fixture TST-1"},
                {"workspace": "personal", "project": "Roadmap", "title": "Twin"},
            ]
    # A move destination in the body does not say which issue is meant.
    response = client.patch(
        "/issues/TST-1", json={"workspace": "personal", "project": "Roadmap"}
    )
    assert response.status_code == 409
    # Repeated inside one project: no filter can help.
    response = client.delete("/issues/TST-2?workspace=personal&project=alpha")
    assert response.status_code == 409
    assert response.json()["detail"]["options"] == []
    assert files_in_inbox() == []


def test_patch_and_delete_with_query_filters():
    use_repeated_codes()
    order = client.patch(
        "/issues/tst-1?workspace=%20Personal%20",
        json={"workspace": "Side Projects", "project": "Orbit"},
    ).json()
    assert (order["issue_workspace"], order["issue_project"]) == ("personal", "Roadmap")
    assert (order["workspace"], order["project"]) == ("Side Projects", "Orbit")
    assert read_command(order) == order
    response = client.delete("/issues/TST-1?project=alpha")
    assert response.status_code == 202
    order = response.json()
    assert (order["workspace"], order["project"]) == ("Kleva", "Alpha")
    assert read_command(order) == order
    assert client.delete("/issues/TST-1?workspace=Solo").status_code == 404
    assert len(files_in_inbox()) == 2


def test_patch_and_delete_on_a_unique_code_send_only_the_code():
    use_repeated_codes()  # TST-3 (Kleva / Alpha) is not repeated in it
    for query in ("", "?workspace=kleva&project=alpha"):
        order = client.patch(f"/issues/tst-3{query}", json={"status": "done"}).json()
        assert order == {
            "id": order["id"],
            "action": "update",
            "code": "TST-3",
            "status": "done",
        }, query
        order = client.delete(f"/issues/tst-3{query}").json()
        assert order == {"id": order["id"], "action": "delete", "code": "TST-3"}, query
    written = files_in_inbox()
    assert client.delete("/issues/TST-3?workspace=personal").status_code == 404
    assert files_in_inbox() == written


def test_post_invisible_or_null_comment_gives_422():
    use_one_issue()
    for text in ("\u200b", " \u200b\n\u200b ", "a\x00b", "\x00"):
        assert post_comment(text).status_code == 422, repr(text)
    assert files_in_inbox() == []
    # The rest of the text is not touched.
    assert post_comment(" a\u200bb\u200b ").json()["text"] == "a\u200bb\u200b"


def test_client_note_words_are_documented():
    readme = (Path(__file__).parent / "README.md").read_text(encoding="utf-8")
    for text in (main.create_comment.__doc__, readme):
        text = " ".join(text.split())
        for word in testkit.CLIENT_NOTE_FORBIDDEN:
            assert word in text, f"{word!r} is missing"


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
        test_post_comment_writes_an_add_comment_command()
        test_post_comment_unknown_code_gives_404()
        test_post_blank_comment_gives_422()
        test_post_comment_ambiguous_code_gives_409_and_writes_nothing()
        test_post_qualified_comment()
        test_post_comment_with_a_pending_delete_gives_409()
        test_post_comment_ignores_other_orders_and_unreadable_files()
        test_post_comment_survives_a_file_that_disappears()
        test_post_invisible_or_null_comment_gives_422()
        test_client_note_words_are_documented()
        test_patch_and_delete_on_an_ambiguous_code_give_409_and_write_nothing()
        test_patch_and_delete_with_query_filters()
        test_patch_and_delete_on_a_unique_code_send_only_the_code()
        print("Orbit API update/delete tests complete")
    print("test_api_update_delete OK")
