import asyncio
import json
import tempfile
from pathlib import Path

from orbit_api import inbox
from orbit_api.models import NewIssue

import server

REAL_INBOX = inbox.INBOX


def real_files():
    return sorted(REAL_INBOX.glob("*.json")) if REAL_INBOX.exists() else []


assert server.INBOX_DIR == REAL_INBOX, (
    "in the server, INBOX_DIR has to be the real inbox"
)

tool = next(
    (t for t in asyncio.run(server.mcp.list_tools()) if t.name == "create_issue"), None
)
assert tool is not None, "the @mcp.tool() is missing on create_issue"
assert set(tool.input_schema["properties"]) == {"issue"}, (
    "Claude should only see the 'issue' parameter: no folders or paths"
)
doc = (server.create_issue.__doc__ or "").lower()
assert "list_issues" in doc, "the docstring has to say how to get the code afterwards"

real_before = real_files()
with tempfile.TemporaryDirectory() as tmp, tempfile.TemporaryDirectory() as trap:
    # From here on, the tool writes to the temporary folder.
    server.INBOX_DIR = Path(tmp)
    # Safety net: if the tool uses inbox.INBOX directly instead of INBOX_DIR,
    # it writes to this temporary trap folder and NOT to Orbit's real inbox.
    inbox.INBOX = Path(trap)
    try:
        test_issue = NewIssue(title="Test create", project="Tests")
        server.create_issue(test_issue)
        assert not list(Path(trap).glob("*.json")), (
            "the tool wrote to inbox.INBOX: it has to use INBOX_DIR (otherwise the tests write to the real inbox)"
        )
        for f in Path(tmp).glob("*.json"):
            f.unlink()  # clean up so the rest of the test starts from zero
        new = NewIssue(title="Test create", project="Tests", priority=3, labels=["test"])
        result = server.create_issue(new)

        written = list(Path(tmp).glob("*.json"))
        assert len(written) == 1, (
            f"it should have left ONE order in the inbox, it left {len(written)}"
        )
        order = json.loads(written[0].read_text(encoding="utf-8"))

        assert order["id"] == written[0].stem, "the file has to be named <id>.json"
        assert order["title"] == "Test create" and order["project"] == "Tests"
        assert order["priority"] == 3 and order["labels"] == ["test"]
        assert order["status"] == "backlog", (
            "NewIssue's defaults have to travel in the order"
        )
        assert order["id"] in str(result), (
            "what the tool returns has to include the order id"
        )

        server.create_issue(NewIssue(title="Another", project="Tests"))
        assert len(list(Path(tmp).glob("*.json"))) == 2, "every call is a new order"
    finally:
        server.INBOX_DIR = REAL_INBOX
        inbox.INBOX = REAL_INBOX

assert real_files() == real_before, "the test wrote to Orbit's REAL inbox!"
print("Tool create_issue OK")
