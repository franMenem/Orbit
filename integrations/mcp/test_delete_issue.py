import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "testkit"))
import orbit_testkit as testkit  # installs the write guard: keep it before product code

import asyncio
import json

from mcp.server.mcpserver.exceptions import ToolError

from orbit_api import inbox

import server

REAL_INBOX = inbox.INBOX
env = testkit.Env()

assert server.INBOX_DIR == REAL_INBOX, (
    "in the server, INBOX_DIR has to be the real inbox"
)

tool = next(
    (t for t in asyncio.run(server.mcp.list_tools()) if t.name == "delete_issue"), None
)
assert tool is not None, "the @mcp.tool() is missing on delete_issue"
assert set(tool.input_schema["properties"]) == {"code", "workspace", "project"}
assert set(tool.input_schema["required"]) == {"code"}
doc = (server.delete_issue.__doc__ or "").lower()
assert "list_issues" in doc, "the docstring has to say where to get the code"
assert "confirm" in doc, (
    "deleting cannot be undone: the docstring has to ask to confirm with the user"
)


def orders(folder):
    return [
        json.loads(f.read_text(encoding="utf-8")) for f in Path(folder).glob("*.json")
    ]


# Codes can repeat: the description has to say what to do then.
_description = next(
    " ".join(t.description.split())
    for t in asyncio.run(server.mcp.list_tools())
    if t.name == "delete_issue"
)
for _phrase in (
    "workspace (and project)",
    "nothing was deleted",
    "ask the user which issue they mean",
    "When the code repeats, right after moving the issue",
    "wait until get_issue shows the change",
    "from Orbit",
):
    assert _phrase in _description, f"delete_issue does not say {_phrase!r}"
assert "do not call this tool" not in _description

with env:
    env.point_mcp(inbox, server)  # real-inbox constant -> trap, INBOX_DIR -> temp
    tmp = env.inbox

    target = "TST-2"
    result = server.delete_issue(target.lower())  # lowercase on purpose

    assert not orders(env.trap) and env.trap_entries() == [], (
        "the tool wrote to inbox.INBOX: use INBOX_DIR"
    )
    written = list(tmp.glob("*.json"))
    assert len(written) == 1, f"it should have left ONE order, it left {len(written)}"
    order = json.loads(written[0].read_text(encoding="utf-8"))
    assert order["action"] == "delete", "the order has to be a delete"
    assert order["code"] == target, (
        "the order has to carry Orbit's exact code (uppercase)"
    )
    assert set(order) == {"id", "action", "code"}
    assert order["id"] in str(result), (
        "what the tool returns has to include the order id"
    )
    assert [p.name for p in tmp.iterdir()] == [written[0].name], "no leftovers (.tmp)"
    written[0].unlink()

    # TST-1 is a prefix of TST-10 / TST-11 (listed first in the export): the
    # order has to carry the exact code that was asked for.
    for code in ("TST-1", "tst-10", "TST-11"):
        server.delete_issue(code)
        [order] = orders(tmp)
        assert order["code"] == code.upper(), (
            f"asked for {code}, order says {order['code']}"
        )
        for f in tmp.glob("*.json"):
            f.unlink()

    # Codes that do not exist (prefixes and substrings included): error, nothing written.
    for bad in testkit.UNKNOWN_CODES:
        try:
            server.delete_issue(bad)
            assert False, (
                f"{bad!r} does not exist: it has to raise ToolError, not return"
            )
        except ToolError as e:
            message = str(e)
            assert "does not exist" in message, (
                "the message has to say it was not found"
            )
            assert "list_issues" in message, "the message has to point to list_issues"
            if bad:
                assert bad in message, (
                    "the message has to say which code it did not find"
                )
        assert not list(tmp.iterdir()), (
            "with a nonexistent code it must not write anything"
        )

    # Same through the SDK, exactly as Claude calls it: unknown code, a prefix,
    # and wrong argument types.
    for args in (
        {"code": "TST-"},
        {"code": "ST-1"},
        {"code": "ZZZ-1"},
        {"code": 5},
        {},
    ):
        try:
            asyncio.run(server.mcp.call_tool("delete_issue", args))
        except ToolError:
            pass
        else:
            raise AssertionError(f"delete_issue({args}) should have raised ToolError")
        assert not list(tmp.iterdir()), f"{args}: it must not write anything"
    assert env.trap_entries() == []

    # The same code in two workspaces.
    env.export.write_text(
        json.dumps(testkit.fixture_issues_with_repeated_codes()), encoding="utf-8"
    )

    def error_of(code, **kwargs):
        try:
            server.delete_issue(code, **kwargs)
        except ToolError as e:
            assert not list(tmp.iterdir()), "an error must not write anything"
            return str(e)
        raise AssertionError(f"delete_issue({code!r}, {kwargs}) should have raised")

    message = error_of("tst-1")
    assert 'workspace "Kleva", project "Alpha" (title "Fixture TST-1")' in message
    assert 'workspace "personal", project "Roadmap" (title "Twin")' in message
    assert "inside the same project" in error_of("TST-2")
    assert 'does not exist in workspace "Solo"' in error_of("TST-1", workspace="Solo")

    asyncio.run(
        server.mcp.call_tool("delete_issue", {"code": "tst-1", "workspace": "PERSONAL "})
    )
    [order] = orders(tmp)
    assert order == {
        "id": order["id"],
        "action": "delete",
        "code": "TST-1",
        "workspace": "personal",
        "project": "Roadmap",
    }
    for f in tmp.iterdir():
        f.unlink()

    # A unique code: only the code travels, even if the caller says where it is.
    server.delete_issue("tst-3", workspace="kleva", project="alpha")
    [order] = orders(tmp)
    assert order == {"id": order["id"], "action": "delete", "code": "TST-3"}
    for f in tmp.iterdir():
        f.unlink()
    assert "does not exist" in error_of("TST-3", workspace="personal")
    assert env.trap_entries() == []
print("Tool delete_issue OK")
