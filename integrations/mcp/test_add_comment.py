import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "testkit"))
import orbit_testkit as testkit  # installs the write guard: keep it before product code

import asyncio
import json

from mcp.server.mcpserver.exceptions import ToolError

from orbit_api import inbox

import server

env = testkit.Env()


def orders(folder):
    return [
        json.loads(f.read_text(encoding="utf-8")) for f in Path(folder).glob("*.json")
    ]


tool = next(
    (t for t in asyncio.run(server.mcp.list_tools()) if t.name == "add_comment"), None
)
assert tool is not None, "the @mcp.tool() is missing on add_comment"
assert set(tool.input_schema["properties"]) == {"code", "text", "workspace", "project"}
assert set(tool.input_schema["required"]) == {"code", "text"}
assert "[client]" in tool.description, "the client convention has to be described"
readme = (Path(__file__).parent / "README.md").read_text(encoding="utf-8")
for text in (tool.description, readme):
    text = " ".join(text.split())
    for word in testkit.CLIENT_NOTE_FORBIDDEN:
        assert word in text, f"the warning about {word!r} is missing"

with env:
    env.point_mcp(inbox, server)
    tmp = env.inbox

    # 1) Direct call: Orbit's exact code and the stripped text.
    result = server.add_comment("tst-1", "  [client] Fixed.\nIt is live — ya está.  ")
    [order] = orders(tmp)
    assert order == {
        "id": order["id"],
        "action": "add_comment",
        "code": "TST-1",
        "workspace": "Kleva",
        "project": "Alpha",
        "text": "[client] Fixed.\nIt is live — ya está.",
    }
    assert result == order
    assert sorted(p.name for p in tmp.iterdir()) == [f"{order['id']}.json"]
    for f in tmp.iterdir():
        f.unlink()

    # 2) Through the SDK, as a client calls it.
    asyncio.run(server.mcp.call_tool("add_comment", {"code": "TST-10", "text": "note"}))
    [order] = orders(tmp)
    assert (order["code"], order["text"]) == ("TST-10", "note")
    for f in tmp.iterdir():
        f.unlink()

    # 3) Errors write nothing.
    for code, text, expected in [
        ("TST-1", "", "empty"),
        ("TST-1", " \n\t ", "empty"),
        *[(bad, "hello", "does not exist") for bad in testkit.UNKNOWN_CODES],
    ]:
        try:
            server.add_comment(code, text)
            assert False, f"add_comment({code!r}, {text!r}) should have raised"
        except ToolError as e:
            assert expected in str(e)
        assert not list(tmp.iterdir())

    # 4) Reads: an export without comments gives [], one with them gives them whole.
    assert server.get_issue("TST-1").comments == []
    assert all(issue.comments == [] for issue in server.list_issues())

    rows = testkit.fixture_issues()
    rows[2]["comments"] = [
        {"id": "11111111-1111-1111-1111-111111111111", "text": "[client] " + "long " * 500, "created_at": "2026-11-06T09:00:00Z"},
        {"id": "22222222-2222-2222-2222-222222222222", "text": "internal", "created_at": "2026-11-07T09:00:00Z"},
    ]
    env.export.write_text(json.dumps(rows), encoding="utf-8")
    code = rows[2]["code"]
    expected = [c["text"] for c in rows[2]["comments"]]
    assert [c.text for c in server.get_issue(code).comments] == expected
    listed = {issue.code: issue for issue in server.list_issues()}
    assert [c.text for c in listed[code].comments] == expected

    def error_of(function, *args, **kwargs):
        try:
            function(*args, **kwargs)
        except ToolError as e:
            assert not list(tmp.iterdir()), "an error must not write anything"
            return str(e)
        raise AssertionError(f"{function.__name__}{args} should have raised")

    # 6) The same code in two workspaces: never pick one, list the choices.
    env.export.write_text(
        json.dumps(testkit.fixture_issues_with_repeated_codes()), encoding="utf-8"
    )
    for message in (
        error_of(server.add_comment, "tst-1", "hello"),
        error_of(server.get_issue, "tst-1"),
        error_of(server.add_comment, "TST-1", "hello", workspace="  ", project=""),
    ):
        assert 'workspace "Kleva", project "Alpha"' in message
        assert 'workspace "personal", project "Roadmap"' in message
        assert "Call again" in message

    assert server.get_issue("TST-1", workspace=" PERSONAL ").title == "Twin"
    assert server.get_issue("TST-1", project="alpha").workspace == "Kleva"
    order = server.add_comment("tst-1", "hi", workspace="personal")
    assert order == {
        "id": order["id"],
        "action": "add_comment",
        "code": "TST-1",
        "workspace": "personal",
        "project": "Roadmap",
        "text": "hi",
    }
    assert orders(tmp) == [order]
    for f in tmp.iterdir():
        f.unlink()
    asyncio.run(
        server.mcp.call_tool(
            "add_comment",
            {"code": "TST-1", "text": "n", "workspace": "Kleva", "project": "Alpha"},
        )
    )
    [order] = orders(tmp)
    assert (order["workspace"], order["project"]) == ("Kleva", "Alpha")
    for f in tmp.iterdir():
        f.unlink()

    # 7) Repeated inside one project: no choices to offer.
    for kwargs in ({}, {"workspace": "personal", "project": "alpha"}):
        for message in (
            error_of(server.add_comment, "TST-2", "hello", **kwargs),
            error_of(server.get_issue, "TST-2", **kwargs),
        ):
            assert "inside the same project" in message and "from Orbit" in message
            assert "Call again" not in message

    # 8) A filter that matches nothing is "does not exist", naming the filter.
    message = error_of(server.add_comment, "TST-1", "hello", workspace="Solo")
    assert 'does not exist in workspace "Solo"' in message
    message = error_of(server.get_issue, "TST-1", project="Zulu")
    assert 'does not exist in project "Zulu"' in message

    # 9) An issue without workspace or project: those keys are not sent.
    rows = testkit.fixture_issues()
    rows[0]["workspace"] = rows[0]["project"] = ""
    env.export.write_text(json.dumps(rows), encoding="utf-8")
    order = server.add_comment(rows[0]["code"], "loose")
    assert set(order) == {"id", "action", "code", "text"}
    for f in tmp.iterdir():
        f.unlink()
    # 10) A pending delete of that code: nothing is written. Invented names.
    row = {**testkit.fixture_issues()[0], "code": "ACM-1", "workspace": "Acme Labs", "project": "Portal"}
    env.export.write_text(json.dumps([row]), encoding="utf-8")
    pending = tmp / "pending.json"
    pending.write_text(json.dumps({"action": "delete", "code": "acm-1"}), encoding="utf-8")
    try:
        server.add_comment("ACM-1", "hello")
        raise AssertionError("a pending delete must block the comment")
    except ToolError as e:
        assert "pending deletion" in str(e) and "Try again" in str(e)
    assert [p.name for p in tmp.iterdir()] == ["pending.json"]
    pending.write_text(json.dumps({"action": "delete", "code": "ACM-2"}), encoding="utf-8")
    server.add_comment("ACM-1", "hello")
    for f in tmp.iterdir():
        f.unlink()

    # 11) Invisible or null text.
    for text, expected in (("\u200b \u200b", "empty"), ("a\x00b", "null character")):
        message = error_of(server.add_comment, "ACM-1", text)
        assert expected in message, message
    assert env.trap_entries() == []
print("Tool add_comment OK")
