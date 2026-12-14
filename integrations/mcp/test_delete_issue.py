import asyncio
import json
import tempfile
from pathlib import Path

from mcp.server.mcpserver.exceptions import ToolError

from orbit_api import inbox

import server

REAL_INBOX = inbox.INBOX


def real_files():
    return sorted(REAL_INBOX.glob("*.json")) if REAL_INBOX.exists() else []


raw_issues = inbox.get_all_issues(inbox.EXPORT)
assert raw_issues, "the export is empty: open Orbit so it generates it"
assert server.INBOX_DIR == REAL_INBOX, (
    "in the server, INBOX_DIR has to be the real inbox"
)

tool = next(
    (t for t in asyncio.run(server.mcp.list_tools()) if t.name == "delete_issue"), None
)
assert tool is not None, "the @mcp.tool() is missing on delete_issue"
assert set(tool.input_schema["properties"]) == {"code"}, (
    "Claude should only see the 'code' parameter"
)
doc = (server.delete_issue.__doc__ or "").lower()
assert "list_issues" in doc, "the docstring has to say where to get the code"
assert "confirm" in doc, (
    "deleting cannot be undone: the docstring has to ask to confirm with the user"
)

real_before = real_files()
with tempfile.TemporaryDirectory() as tmp, tempfile.TemporaryDirectory() as trap:
    server.INBOX_DIR = Path(tmp)
    inbox.INBOX = Path(trap)  # if the tool uses inbox.INBOX directly, it writes here
    try:
        target = raw_issues[-1]["code"]
        result = server.delete_issue(target.lower())  # lowercase on purpose

        assert not list(Path(trap).glob("*.json")), (
            "the tool wrote to inbox.INBOX: use INBOX_DIR"
        )
        written = list(Path(tmp).glob("*.json"))
        assert len(written) == 1, f"it should have left ONE order, it left {len(written)}"
        order = json.loads(written[0].read_text(encoding="utf-8"))
        assert order["action"] == "delete", "the order has to be a delete"
        assert order["code"] == target, (
            "the order has to carry Orbit's exact code (uppercase)"
        )
        assert order["id"] in str(result), (
            "what the tool returns has to include the order id"
        )
        written[0].unlink()

        for bad in ("ZZZ-12345", target[:-1], ""):
            try:
                server.delete_issue(bad)
                assert False, (
                    f"{bad!r} does not exist: it has to raise ToolError, not return"
                )
            except ToolError as e:
                assert bad in str(e), "the message has to say which code it did not find"
                assert "list_issues" in str(e), "the message has to point to list_issues"
            assert not list(Path(tmp).glob("*.json")), (
                "with a nonexistent code it must not write anything"
            )
    finally:
        server.INBOX_DIR = REAL_INBOX
        inbox.INBOX = REAL_INBOX

assert real_files() == real_before, "the test wrote to Orbit's REAL inbox!"
print("Tool delete_issue OK")
