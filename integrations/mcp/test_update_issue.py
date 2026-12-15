import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "testkit"))
import orbit_testkit as testkit  # installs the write guard: keep it before product code

import asyncio
import json

from mcp.server.mcpserver.exceptions import ToolError

from orbit_api import inbox
from orbit_api.models import IssueStatus, IssueUpdate

import server

REAL_INBOX = inbox.INBOX
env = testkit.Env()


def orders(folder):
    return [
        json.loads(f.read_text(encoding="utf-8")) for f in Path(folder).glob("*.json")
    ]


assert server.INBOX_DIR == REAL_INBOX, (
    "in the server, INBOX_DIR has to be the real inbox"
)

tool = next(
    (t for t in asyncio.run(server.mcp.list_tools()) if t.name == "update_issue"), None
)
assert tool is not None, "the @mcp.tool() is missing on update_issue"
assert set(tool.input_schema["properties"]) == {"code", "changes"}, (
    "Claude should only see 'code' and 'changes'"
)
doc = (server.update_issue.__doc__ or "").lower()
assert "list_issues" in doc, "the docstring has to say where to get the code"

target = "TST-2"
with env:
    env.point_mcp(inbox, server)  # real-inbox constant -> trap, INBOX_DIR -> temp
    tmp = env.inbox

    # 1) Direct call: only the status changes.
    result = server.update_issue(target.lower(), IssueUpdate(status="done"))
    assert not orders(env.trap), "the tool wrote to inbox.INBOX: use INBOX_DIR"
    [order] = orders(tmp)
    assert order["action"] == "update" and order["code"] == target, (
        "update order with Orbit's exact code (uppercase)"
    )
    assert order["status"] == "done"
    assert set(order) == {"id", "action", "code", "status"}, (
        f"only the fields that were sent have to travel, these traveled {sorted(order)} (exclude_unset?)"
    )
    assert order["id"] in str(result), (
        "what the tool returns has to include the order id"
    )
    assert sorted(p.name for p in tmp.iterdir()) == [f"{order['id']}.json"], (
        "no leftovers"
    )
    for f in tmp.glob("*.json"):
        f.unlink()

    # 2) As Claude really calls it (JSON through the SDK): clearing the date with null has to travel.
    asyncio.run(
        server.mcp.call_tool(
            "update_issue",
            {"code": target, "changes": {"due_date": None, "priority": 2}},
        )
    )
    [order] = orders(tmp)
    assert order.get("due_date", "missing") is None and order["priority"] == 2, (
        "an explicit due_date: null means 'clear the date' and has to travel"
    )
    assert set(order) == {"id", "action", "code", "due_date", "priority"}
    for f in tmp.glob("*.json"):
        f.unlink()

    # 2b) workspace is optional in the changes and, when sent, travels as is.
    server.update_issue(target, IssueUpdate(workspace="Kleva"))
    [order] = orders(tmp)
    assert order["workspace"] == "Kleva"
    assert set(order) == {"id", "action", "code", "workspace"}
    for f in tmp.glob("*.json"):
        f.unlink()

    # 3) Every status value, spelled exactly like Orbit (inProgress, cancelled).
    for status in IssueStatus:
        server.update_issue(target, IssueUpdate(status=status))
    assert sorted(o["status"] for o in orders(tmp)) == sorted(
        s.value for s in IssueStatus
    )
    for f in tmp.glob("*.json"):
        f.unlink()

    # 4) The prefix code TST-1 (TST-10 / TST-11 come first in the export).
    for code in ("TST-1", "tst-10", "TST-11"):
        server.update_issue(code, IssueUpdate(status="done"))
        [order] = orders(tmp)
        assert order["code"] == code.upper(), (
            f"asked for {code}, order says {order['code']}"
        )
        for f in tmp.glob("*.json"):
            f.unlink()

    # 5) No changes or a nonexistent / partial code: error and nothing written.
    cases = [(target, IssueUpdate())]
    cases += [(bad, IssueUpdate(status="done")) for bad in testkit.UNKNOWN_CODES]
    for code, changes in cases:
        try:
            server.update_issue(code, changes)
            assert False, (
                f"update_issue({code!r}, {changes!r}) should have raised ToolError"
            )
        except ToolError:
            pass
        assert not orders(tmp) and not list(tmp.iterdir()), (
            "on error it must not write anything"
        )

    # 6) Invalid input through the SDK (wrong enum spelling, bad priority, empty title).
    for changes in ({"status": "canceled"}, {"priority": 9}, {"title": ""}):
        try:
            asyncio.run(
                server.mcp.call_tool(
                    "update_issue", {"code": target, "changes": changes}
                )
            )
        except ToolError:
            pass
        else:
            raise AssertionError(
                f"update_issue with {changes} should have raised ToolError"
            )
        assert not list(tmp.iterdir()), "on invalid input it must not write anything"
    assert env.trap_entries() == []
print("Tool update_issue OK")
