import asyncio
import json
import tempfile
from pathlib import Path

from mcp.server.mcpserver.exceptions import ToolError

from orbit_api import inbox
from orbit_api.models import IssueUpdate

import server

REAL_INBOX = inbox.INBOX


def real_files():
    return sorted(REAL_INBOX.glob("*.json")) if REAL_INBOX.exists() else []


def orders(folder):
    return [
        json.loads(f.read_text(encoding="utf-8")) for f in Path(folder).glob("*.json")
    ]


raw_issues = inbox.get_all_issues(inbox.EXPORT)
assert raw_issues, "the export is empty: open Orbit so it generates it"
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

real_before = real_files()
target = raw_issues[-1]["code"]
with tempfile.TemporaryDirectory() as tmp, tempfile.TemporaryDirectory() as trap:
    server.INBOX_DIR = Path(tmp)
    inbox.INBOX = Path(trap)  # if the tool uses inbox.INBOX directly, it writes here
    try:
        # 1) Direct call: only the status changes.
        result = server.update_issue(target.lower(), IssueUpdate(status="done"))
        assert not orders(trap), "the tool wrote to inbox.INBOX: use INBOX_DIR"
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
        for f in Path(tmp).glob("*.json"):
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
        for f in Path(tmp).glob("*.json"):
            f.unlink()

        # 3) No changes or a nonexistent code: error and nothing written.
        for code, changes in (
            (target, IssueUpdate()),
            ("ZZZ-12345", IssueUpdate(status="done")),
            (target[:-1], IssueUpdate(status="done")),
        ):
            try:
                server.update_issue(code, changes)
                assert False, (
                    f"update_issue({code!r}, {changes!r}) should have raised ToolError"
                )
            except ToolError:
                pass
            assert not orders(tmp), "on error it must not write anything"
    finally:
        server.INBOX_DIR = REAL_INBOX
        inbox.INBOX = REAL_INBOX

assert real_files() == real_before, "the test wrote to Orbit's REAL inbox!"
print("Tool update_issue OK")
