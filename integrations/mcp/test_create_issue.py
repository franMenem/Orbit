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
assert "workspace" in tool.input_schema["$defs"]["NewIssue"]["required"], (
    "workspace has to be required in the schema Claude sees"
)
assert set(tool.input_schema["properties"]) == {"issue"}, (
    "Claude should only see the 'issue' parameter: no folders or paths"
)
doc = (server.create_issue.__doc__ or "").lower()
assert "list_issues" in doc, "the docstring has to say how to get the code afterwards"

with env:
    # The tool writes to env.inbox; the "real" constant is a trap that must stay empty.
    env.point_mcp(inbox, server)
    tmp = env.inbox

    test_issue = NewIssue(title="Test create", project="QA", workspace="Kleva")
    server.create_issue(test_issue)
    assert not files(env.trap), (
        "the tool wrote to inbox.INBOX: it has to use INBOX_DIR (otherwise the tests write to the real inbox)"
    )
    for f in tmp.glob("*.json"):
        f.unlink()  # clean up so the rest of the test starts from zero

    new = NewIssue(
        title="Test create",
        project="QA",
        workspace="Kleva",
        priority=3,
        labels=["test"],
    )
    with testkit.record_writes() as events:
        result = server.create_issue(new)

    written = list(tmp.glob("*.json"))
    assert len(written) == 1, (
        f"it should have left ONE order in the inbox, it left {len(written)}"
    )
    assert files(tmp) == [written[0].name], "no .tmp or other file may be left behind"
    order = json.loads(written[0].read_text(encoding="utf-8"))

    assert order["id"] == written[0].stem, "the file has to be named <id>.json"
    assert order["title"] == "Test create" and order["project"] == "QA"
    assert order["priority"] == 3 and order["labels"] == ["test"]
    assert order["workspace"] == "Kleva", "the workspace has to travel in the order"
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
        1
        for op, paths in events
        if paths and paths[0] == final and "replace" not in op and "rename" not in op
    ], "the .json was written directly, not through a .tmp"

    other = server.create_issue(
        NewIssue(title="Another", project="Orbit", workspace="Side Projects")
    )
    assert other["workspace"] == "Side Projects", "the given workspace, not a default"
    assert len(list(tmp.glob("*.json"))) == 2, "every call is a new order"

    # Every status and priority travels with its exact value.
    for f in tmp.glob("*.json"):
        f.unlink()
    for status in IssueStatus:
        for priority in IssuePriority:
            server.create_issue(
                NewIssue(
                    title="T",
                    project="QA",
                    workspace="Kleva",
                    status=status,
                    priority=priority,
                )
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
        "empty title": {"title": "", "project": "QA", "workspace": "Kleva"},
        "missing title": {"project": "QA", "workspace": "Kleva"},
        "missing workspace": {"title": "T", "project": "QA"},
        "null workspace": {"title": "T", "project": "QA", "workspace": None},
        "priority 9": {
            "title": "T",
            "project": "QA",
            "workspace": "Kleva",
            "priority": 9,
        },
        "bad status": {
            "title": "T",
            "project": "QA",
            "workspace": "Kleva",
            "status": "super-urgent",
        },
        "canceled spelling": {
            "title": "T",
            "project": "QA",
            "workspace": "Kleva",
            "status": "canceled",
        },
        "bad date": {
            "title": "T",
            "project": "QA",
            "workspace": "Kleva",
            "due_date": "tomorrow",
        },
        "labels as text": {
            "title": "T",
            "project": "QA",
            "workspace": "Kleva",
            "labels": "bug",
        },
    }
    for name, issue in invalid.items():
        try:
            asyncio.run(server.mcp.call_tool("create_issue", {"issue": issue}))
        except ToolError:
            pass
        else:
            raise AssertionError(
                f"create_issue with {name} should have raised ToolError"
            )
        assert files(tmp) == [], f"{name}: on invalid input it must not write anything"
    assert files(env.trap) == []

    # The valid call through call_tool does work (so the failures above are
    # about the input, not about the plumbing).
    asyncio.run(
        server.mcp.call_tool(
            "create_issue",
            {"issue": {"title": "Via SDK", "project": "QA", "workspace": "Kleva"}},
        )
    )
    assert len(files(tmp)) == 1

    # ------------------- workspace and project are validated against structure.json
    def read_orders():
        return [
            json.loads(f.read_text(encoding="utf-8"))
            for f in sorted(tmp.glob("*.json"))
        ]

    def clear():
        for f in tmp.glob("*.json"):
            f.unlink()

    def via_sdk(workspace, project):
        return asyncio.run(
            server.mcp.call_tool(
                "create_issue",
                {"issue": {"title": "V", "project": project, "workspace": workspace}},
            )
        )

    def rejected(workspace, project, *words):
        try:
            via_sdk(workspace, project)
        except ToolError as err:
            message = str(err)
        else:
            raise AssertionError(
                f"({workspace!r}, {project!r}) should have raised ToolError"
            )
        assert files(tmp) == [], f"({workspace!r}, {project!r}): nothing may be written"
        for word in words:
            assert word in message, f"the error should mention {word!r}: {message!r}"

    clear()
    structure = testkit.fixture_structure()
    assert inbox.STRUCTURE == env.structure, "the test must read the fixture structure"

    # Exact Orbit names are written, whatever case/spaces the caller used.
    for ws_in, pj_in, ws_out, pj_out in [
        (" kleva ", "roadmap", "Kleva", "Roadmap"),
        ("KLEVA", "  VOICE AGENTS", "Kleva", "Voice Agents"),
        ("PERSONAL", "Qa", "personal", "qa"),
        ("\tside projects\n", " ORBIT ", "Side Projects", "Orbit"),
        ("kleva", "BETA", "Kleva", "beta"),
        ("Personal", "beta", "personal", "Beta"),
    ]:
        server.create_issue(NewIssue(title="Case", project=pj_in, workspace=ws_in))
        (order,) = read_orders()
        assert (order["workspace"], order["project"]) == (ws_out, pj_out), (
            f"({ws_in!r}, {pj_in!r}) should be written as ({ws_out!r}, {pj_out!r}), "
            f"got ({order['workspace']!r}, {order['project']!r})"
        )
        clear()

    # Every (workspace, project) of the structure resolves to itself.
    for w in structure["workspaces"]:
        for p in w["projects"]:
            server.create_issue(
                NewIssue(
                    title="All", project=p["name"].upper(), workspace=w["name"].lower()
                )
            )
            (order,) = read_orders()
            assert (order["workspace"], order["project"]) == (w["name"], p["name"])
            clear()

    # The same project name resolves inside the workspace that was asked for.
    server.create_issue(NewIssue(title="R1", project="roadmap", workspace="personal"))
    server.create_issue(NewIssue(title="R2", project="roadmap", workspace="kleva"))
    server.create_issue(
        NewIssue(title="R3", project="ROADMAP", workspace="side projects")
    )
    by_title = {o["title"]: (o["workspace"], o["project"]) for o in read_orders()}
    assert by_title == {
        "R1": ("personal", "Roadmap"),
        "R2": ("Kleva", "Roadmap"),
        "R3": ("Side Projects", "Roadmap"),
    }, by_title
    clear()

    # The result the tool returns carries the exact names too.
    result = server.create_issue(
        NewIssue(title="Ret", project="roadmap", workspace=" kleva ")
    )
    assert (result["workspace"], result["project"]) == ("Kleva", "Roadmap")
    clear()

    # Rejections: nothing written, and the message names what was asked.
    rejected("Nowhere", "QA", "Nowhere")
    rejected("", "QA")
    rejected("   ", "QA")
    rejected("Kleva", "Orbit", "Orbit", "Kleva")  # Orbit only exists in Side Projects
    rejected("personal", "Voice Agents", "Voice Agents", "personal")
    rejected("Side Projects", "Home", "Home", "Side Projects")
    rejected("Kleva", "No such project", "No such project", "Kleva")
    rejected("Kleva", "", "Kleva")
    rejected("Kleva", "Roadma")  # no partial matches
    rejected("Kleva", "alpha team")  # exists only in another workspace
    rejected("Empty Space", "Roadmap", "Roadmap", "Empty Space")  # no projects at all
    rejected("empty space", "QA")
    assert files(env.trap) == []

    # Direct call: the same errors, as ToolError (not NameError and the like).
    for ws_in, pj_in in [("Empty Space", "X"), ("Nowhere", "X"), ("Kleva", "Orbit")]:
        try:
            server.create_issue(NewIssue(title="D", project=pj_in, workspace=ws_in))
        except ToolError:
            pass
        else:
            raise AssertionError(
                f"direct call ({ws_in!r}, {pj_in!r}) should raise ToolError"
            )
        assert files(tmp) == []

    # A valid and an invalid call through the SDK, exactly as Claude does it.
    via_sdk(" kleva ", "roadmap")
    (order,) = read_orders()
    assert (order["workspace"], order["project"]) == ("Kleva", "Roadmap")
    clear()

    # find_project is a helper, not a tool.
    names = {t.name for t in asyncio.run(server.mcp.list_tools())}
    assert "find_project" not in names, "find_project must not be registered as a tool"
    assert "create_issue" in names

    # No structure.json: Orbit has not written it, so nothing can be validated.
    env.structure.unlink()
    rejected("Kleva", "Roadmap")
    rejected("personal", "QA")
    assert files(env.trap) == []

with env:
    env.point_mcp(inbox, server)
    tmp = env.inbox
    # ------------------------- loopholes found by the review
    env.structure.write_text(
        json.dumps(testkit.fixture_structure()), encoding="utf-8"
    )

    def err(coro_or_call):
        try:
            coro_or_call()
        except ToolError as error:
            return str(error)
        raise AssertionError("should have raised ToolError")

    # consistent error messages, names in quotes
    assert err(lambda: server.create_issue(NewIssue(title="T", project=" Nope ", workspace="kleva"))) == (
        'Workspace "Kleva" has no project named "Nope". '
        "Use list_projects to see them, or create_project to create it."
    )
    assert err(lambda: server.create_issue(NewIssue(title="T", project="QA", workspace=" Nowhere "))) == (
        'No workspace named "Nowhere". Use list_workspaces to see them.'
    )
    assert files(tmp) == []

    # whitespace-only title: rejected before any write, directly and through the SDK
    for title in ("   ", "\t", " \n "):
        try:
            NewIssue(title=title, project="QA", workspace="Kleva")
        except ValueError:  # pydantic.ValidationError is a ValueError
            pass
        else:
            raise AssertionError(f"NewIssue(title={title!r}) should raise")
        err(
            lambda: asyncio.run(
                server.mcp.call_tool(
                    "create_issue",
                    {"issue": {"title": title, "project": "QA", "workspace": "Kleva"}},
                )
            )
        )
        assert files(tmp) == [], f"title {title!r}: nothing may be written"
    # a padded title is stored stripped
    asyncio.run(
        server.mcp.call_tool(
            "create_issue",
            {"issue": {"title": "  Padded \n", "project": "QA", "workspace": "Kleva"}},
        )
    )
    (written,) = list(tmp.glob("*.json"))
    assert json.loads(written.read_text(encoding="utf-8"))["title"] == "Padded"
    written.unlink()

print("Tool create_issue OK")
