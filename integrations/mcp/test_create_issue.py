import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "testkit"))
import orbit_testkit as testkit  # installs the write guard: keep it before product code

import asyncio
import json
import os

from mcp.server.mcpserver.exceptions import ToolError

from orbit_api import inbox
from orbit_api.models import IssuePriority, IssueStatus, NewIssue

import server

REAL_INBOX = inbox.INBOX
env = testkit.Env()


def files(folder):
    return sorted(p.name for p in Path(folder).iterdir())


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

with env:
    # The tool writes to env.inbox; the "real" constant is a trap that must stay empty.
    env.point_mcp(inbox, server)
    tmp = env.inbox

    test_issue = NewIssue(title="Test create", project="Tests")
    server.create_issue(test_issue)
    assert not files(env.trap), (
        "the tool wrote to inbox.INBOX: it has to use INBOX_DIR (otherwise the tests write to the real inbox)"
    )
    for f in tmp.glob("*.json"):
        f.unlink()  # clean up so the rest of the test starts from zero

    new = NewIssue(title="Test create", project="Tests", priority=3, labels=["test"])
    with testkit.record_writes() as events:
        result = server.create_issue(new)

    written = list(tmp.glob("*.json"))
    assert len(written) == 1, (
        f"it should have left ONE order in the inbox, it left {len(written)}"
    )
    assert files(tmp) == [written[0].name], "no .tmp or other file may be left behind"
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

    # Atomic write: .tmp first, then renamed to .json; the .json is never written directly.
    final = os.path.realpath(written[0]).casefold()
    temp = os.path.realpath(written[0].with_suffix(".tmp")).casefold()
    assert any(paths == (temp, final) for op, paths in events), (
        "the order has to be written as .tmp and renamed to .json"
    )
    assert not [
        1 for op, paths in events
        if paths and paths[0] == final and "replace" not in op and "rename" not in op
    ], "the .json was written directly, not through a .tmp"

    server.create_issue(NewIssue(title="Another", project="Tests"))
    assert len(list(tmp.glob("*.json"))) == 2, "every call is a new order"

    # Every status and priority travels with its exact value.
    for f in tmp.glob("*.json"):
        f.unlink()
    for status in IssueStatus:
        for priority in IssuePriority:
            server.create_issue(
                NewIssue(title="T", project="P", status=status, priority=priority)
            )
    seen = {
        (o["status"], o["priority"])
        for o in (json.loads(f.read_text(encoding="utf-8")) for f in tmp.glob("*.json"))
    }
    assert seen == {(s.value, p.value) for s in IssueStatus for p in IssuePriority}
    for f in tmp.glob("*.json"):
        f.unlink()

    # Invalid input, exactly as Claude sends it (JSON through the SDK): it has
    # to fail and write nothing.
    invalid = {
        "empty title": {"title": "", "project": "P"},
        "missing title": {"project": "P"},
        "priority 9": {"title": "T", "project": "P", "priority": 9},
        "bad status": {"title": "T", "project": "P", "status": "super-urgent"},
        "canceled spelling": {"title": "T", "project": "P", "status": "canceled"},
        "bad date": {"title": "T", "project": "P", "due_date": "tomorrow"},
        "labels as text": {"title": "T", "project": "P", "labels": "bug"},
    }
    for name, issue in invalid.items():
        try:
            asyncio.run(server.mcp.call_tool("create_issue", {"issue": issue}))
        except ToolError:
            pass
        else:
            raise AssertionError(f"create_issue with {name} should have raised ToolError")
        assert files(tmp) == [], f"{name}: on invalid input it must not write anything"
    assert files(env.trap) == []

    # The valid call through call_tool does work (so the failures above are
    # about the input, not about the plumbing).
    asyncio.run(
        server.mcp.call_tool("create_issue", {"issue": {"title": "Via SDK", "project": "P"}})
    )
    assert len(files(tmp)) == 1
print("Tool create_issue OK")
