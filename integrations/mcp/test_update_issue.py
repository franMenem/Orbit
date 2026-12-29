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
assert set(tool.input_schema["properties"]) == {
    "code",
    "changes",
    "workspace",
    "project",
}
assert set(tool.input_schema["required"]) == {"code", "changes"}
doc = (server.update_issue.__doc__ or "").lower()
assert "list_issues" in doc, "the docstring has to say where to get the code"

target = "TST-2"
# Codes can repeat: the description has to say what to do then.
_description = next(
    " ".join(t.description.split())
    for t in asyncio.run(server.mcp.list_tools())
    if t.name == "update_issue"
)
for _phrase in (
    "workspace (and project)",
    "nothing was updated",
    "ask the user which issue they mean",
    "where to move it",
    "When the code repeats, right after moving the issue",
    "wait until get_issue shows the change",
    "from Orbit",
):
    assert _phrase in _description, f"update_issue does not say {_phrase!r}"
assert "do not call this tool" not in _description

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

    # 2b) project and workspace travel together, with Orbit's exact names.
    server.update_issue(target, IssueUpdate(project="roadmap", workspace="kleva"))
    [order] = orders(tmp)
    assert (order["workspace"], order["project"]) == ("Kleva", "Roadmap")
    assert set(order) == {"id", "action", "code", "workspace", "project"}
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

    # 7) Moving an issue: project and workspace validated together.
    def clear():
        for f in tmp.glob("*.json"):
            f.unlink()

    def via_sdk(changes):
        return asyncio.run(
            server.mcp.call_tool("update_issue", {"code": target, "changes": changes})
        )

    def rejected(changes, via=None):
        try:
            if via:
                via(changes)
            else:
                server.update_issue(target, IssueUpdate(**changes))
        except ToolError:
            pass
        else:
            raise AssertionError(f"{changes} should have raised ToolError")
        assert not list(tmp.iterdir()), f"{changes}: nothing may be written"

    # 7a) Updates that do not move the issue need neither project nor workspace.
    for changes, key in (
        ({"status": "done"}, "status"),
        ({"title": "New title"}, "title"),
        ({"due_date": None}, "due_date"),
    ):
        server.update_issue(target, IssueUpdate(**changes))
        [order] = orders(tmp)
        assert set(order) == {"id", "action", "code", key}, sorted(order)
        assert "project" not in order and "workspace" not in order
        clear()

    # 7b) Only one of the two: error, nothing written.
    rejected({"project": "Roadmap"})
    rejected({"workspace": "Kleva"})
    rejected({"project": "Roadmap", "status": "done"})
    rejected({"workspace": "Kleva", "status": "done"})

    # 7c) Both given: Orbit's exact names, whatever case/spaces were sent.
    for ws_in, pj_in, ws_out, pj_out in [
        (" kleva ", "roadmap", "Kleva", "Roadmap"),
        ("KLEVA", "  VOICE AGENTS", "Kleva", "Voice Agents"),
        ("PERSONAL", "Qa", "personal", "qa"),
        ("\tside projects\n", " ORBIT ", "Side Projects", "Orbit"),
        ("kleva", "BETA", "Kleva", "beta"),
        ("Personal", "beta", "personal", "Beta"),
    ]:
        server.update_issue(target, IssueUpdate(project=pj_in, workspace=ws_in))
        [order] = orders(tmp)
        assert (order["workspace"], order["project"]) == (ws_out, pj_out), (
            f"({ws_in!r}, {pj_in!r}) should travel as ({ws_out!r}, {pj_out!r}), "
            f"got ({order['workspace']!r}, {order['project']!r})"
        )
        assert order["code"] == target and order["action"] == "update"
        clear()

    # 7d) The same project name resolves inside the workspace that was asked for.
    for ws_in, ws_out in (
        ("personal", "personal"),
        ("kleva", "Kleva"),
        ("SIDE PROJECTS", "Side Projects"),
    ):
        server.update_issue(target, IssueUpdate(project="roadmap", workspace=ws_in))
        [order] = orders(tmp)
        assert (order["workspace"], order["project"]) == (ws_out, "Roadmap")
        clear()

    # 7e) Project of another workspace, unknown workspace/project, empty workspace.
    rejected({"project": "Orbit", "workspace": "Kleva"})  # only in Side Projects
    rejected({"project": "Home", "workspace": "Kleva"})  # only in personal
    rejected({"project": "Roadmap", "workspace": "Nowhere"})
    rejected({"project": "Nope", "workspace": "Kleva"})
    rejected({"project": "Roadmap", "workspace": "Empty Space"})
    rejected({"project": "Roadmap", "workspace": "  "})
    rejected({"project": "", "workspace": "Kleva"})

    # 7f) Other fields sent with a move travel unchanged.
    server.update_issue(
        target,
        IssueUpdate(
            project="roadmap",
            workspace="personal",
            status="inProgress",
            priority=3,
            title="Moved",
            details="why",
            due_date=None,
        ),
    )
    [order] = orders(tmp)
    assert order["status"] == "inProgress" and order["priority"] == 3
    assert order["title"] == "Moved" and order["details"] == "why"
    assert order["due_date"] is None
    assert (order["workspace"], order["project"]) == ("personal", "Roadmap")
    assert set(order) == {
        "id",
        "action",
        "code",
        "project",
        "workspace",
        "status",
        "priority",
        "title",
        "details",
        "due_date",
    }, sorted(order)
    clear()

    # 7g) Through the SDK, as Claude calls it.
    via_sdk({"project": " roadmap", "workspace": "PERSONAL"})
    [order] = orders(tmp)
    assert (order["workspace"], order["project"]) == ("personal", "Roadmap")
    assert set(order) == {"id", "action", "code", "project", "workspace"}
    clear()
    rejected({"project": "Roadmap"}, via=via_sdk)
    rejected({"project": "Orbit", "workspace": "Kleva"}, via=via_sdk)
    via_sdk({"status": "done"})
    [order] = orders(tmp)
    assert set(order) == {"id", "action", "code", "status"}, sorted(order)
    clear()
    assert env.trap_entries() == []

with env:
    env.point_mcp(inbox, server)
    tmp = env.inbox
    # ------------------------- the same code in two workspaces
    env.export.write_text(
        json.dumps(testkit.fixture_issues_with_repeated_codes()), encoding="utf-8"
    )

    def error_of(code, **kwargs):
        try:
            server.update_issue(code, IssueUpdate(status="done"), **kwargs)
        except ToolError as e:
            assert not list(tmp.iterdir()), "an error must not write anything"
            return str(e)
        raise AssertionError(f"update_issue({code!r}, {kwargs}) should have raised")

    message = error_of("tst-1")
    assert 'workspace "Kleva", project "Alpha" (title "Fixture TST-1")' in message
    assert 'workspace "personal", project "Roadmap" (title "Twin")' in message
    assert "inside the same project" in error_of("TST-2")
    assert 'does not exist in workspace "Solo"' in error_of("TST-1", workspace="Solo")

    # Top-level workspace / project say which issue; inside changes, where to move it.
    asyncio.run(
        server.mcp.call_tool(
            "update_issue",
            {
                "code": "tst-1",
                "workspace": "PERSONAL ",
                "changes": {"workspace": "side projects", "project": "orbit"},
            },
        )
    )
    [order] = orders(tmp)
    assert order == {
        "id": order["id"],
        "action": "update",
        "code": "TST-1",
        "workspace": "Side Projects",
        "project": "Orbit",
        "issue_workspace": "personal",
        "issue_project": "Roadmap",
    }
    for f in tmp.iterdir():
        f.unlink()

    # A unique code: only the code travels, even if the caller says where it is.
    server.update_issue(
        "tst-3", IssueUpdate(status="done"), workspace="kleva", project="alpha"
    )
    [order] = orders(tmp)
    assert order == {
        "id": order["id"],
        "action": "update",
        "code": "TST-3",
        "status": "done",
    }
    for f in tmp.iterdir():
        f.unlink()
    assert "does not exist" in error_of("TST-3", workspace="personal")
    assert env.trap_entries() == []

with env:
    env.point_mcp(inbox, server)
    tmp = env.inbox
    # ------------------------- explicit nulls and whitespace titles
    def clear2():
        for f in tmp.glob("*.json"):
            f.unlink()

    def sdk(changes):
        return asyncio.run(
            server.mcp.call_tool("update_issue", {"code": target, "changes": changes})
        )

    def must_fail(changes, *words):
        for call in (
            lambda: sdk(changes),
            lambda: server.update_issue(target, IssueUpdate(**changes)),
        ):
            try:
                call()
            except ToolError as error:
                for w in words:
                    assert w in str(error), f"{changes}: {w!r} not in {error}"
            else:
                raise AssertionError(f"{changes} should have raised ToolError")
            assert list(tmp.iterdir()) == [], f"{changes}: nothing may be written"

    # null in any field except due_date: error naming the field, nothing written
    for field in ("title", "status", "priority", "details", "solution", "labels"):
        must_fail({field: None}, field)
        must_fail({field: None, "due_date": None}, field)  # a valid null does not rescue it
        must_fail({field: None, "status": "done"} if field != "status" else {"status": None, "title": "x"}, field)
    # null project / workspace = "not sent"
    must_fail({"project": None, "workspace": None}, "No changes")
    for changes, expected in (
        ({"title": "x", "project": None, "workspace": None}, {"title": "x"}),
        ({"project": None, "workspace": None, "due_date": None}, {"due_date": None}),
        ({"project": "roadmap", "workspace": "kleva", "status": "done"} , None),
    ):
        sdk(changes)
        [order] = orders(tmp)
        if expected is not None:
            assert set(order) == {"id", "action", "code", *expected}, sorted(order)
            for k, v in expected.items():
                assert order[k] == v
        else:
            assert (order["workspace"], order["project"]) == ("Kleva", "Roadmap")
        clear2()
    # null for one of the pair + a real value for the other: still the pair rule
    must_fail({"project": None, "workspace": "Kleva"}, "missing")
    must_fail({"project": "Roadmap", "workspace": None}, "missing")
    # a null project/workspace does not skip validation of the other fields
    must_fail({"project": None, "workspace": None, "title": None}, "title")
    # due_date null is the only null that travels
    sdk({"due_date": None})
    [order] = orders(tmp)
    assert "due_date" in order and order["due_date"] is None
    assert set(order) == {"id", "action", "code", "due_date"}
    clear2()

    # whitespace-only title: rejected; a padded one travels stripped
    for title in ("   ", "\t", " \n "):
        for call in (
            lambda: sdk({"title": title}),
            lambda: server.update_issue(target, IssueUpdate(title=title)),
        ):
            try:
                call()
            except ToolError:
                pass
            except ValueError:
                pass  # pydantic ValidationError when building IssueUpdate directly
            else:
                raise AssertionError(f"title {title!r} should be rejected")
        assert list(tmp.iterdir()) == []
    sdk({"title": "  Padded \n"})
    [order] = orders(tmp)
    assert order["title"] == "Padded"
    clear2()

print("Tool update_issue OK")
