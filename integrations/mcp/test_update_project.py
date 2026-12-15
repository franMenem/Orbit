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


def files(folder):
    return sorted(p.name for p in Path(folder).iterdir())


def orders(folder):
    return [
        json.loads(f.read_text(encoding="utf-8")) for f in Path(folder).glob("*.json")
    ]


def clear(folder):
    for f in Path(folder).iterdir():
        f.unlink()


def rejected(*args, **kwargs):
    """Call the tool and return the ToolError it must raise."""
    try:
        server.update_project(*args, **kwargs)
    except ToolError as error:
        return error
    raise AssertionError(f"update_project{args}{kwargs} should have raised ToolError")


def only_order(folder):
    (order,) = orders(folder)
    return order


assert server.INBOX_DIR == REAL_INBOX, (
    "in the server, INBOX_DIR has to be the real inbox"
)

# ------------------------------------------------------------ registration
tool = next(
    (t for t in asyncio.run(server.mcp.list_tools()) if t.name == "update_project"),
    None,
)
assert tool is not None, "the @mcp.tool() is missing on update_project"
assert set(tool.input_schema["properties"]) == {
    "project",
    "workspace",
    "name",
    "details",
    "move_to_workspace",
}, "Claude should only see project, workspace, name, details, move_to_workspace"
assert set(tool.input_schema["required"]) == {"project", "workspace"}, (
    "only project and workspace are required; name, details and move are optional"
)
assert "find_workspace" not in {t.name for t in asyncio.run(server.mcp.list_tools())}, (
    "find_workspace is a helper, not a tool"
)

with env:
    env.point_mcp(inbox, server)
    tmp = env.inbox
    assert inbox.STRUCTURE == env.structure, (
        "the test must read the fixture structure, not Orbit's structure.json"
    )
    structure = testkit.fixture_structure()
    workspaces = {
        w["name"]: [p["name"] for p in w["projects"]] for w in structure["workspaces"]
    }
    assert (
        "Voice Agents" in workspaces["Kleva"]
        and "Voice Agents" not in workspaces["personal"]
    )
    assert all(
        "Roadmap" in workspaces[w] for w in ("Kleva", "personal", "Side Projects")
    )
    assert "Orbit" in workspaces["Side Projects"] and "Orbit" not in workspaces["Kleva"]
    assert "Alpha" in workspaces["Kleva"] and "beta" in workspaces["Kleva"]
    assert workspaces["Empty Space"] == []

    # ------------------------------------------------ details only (no rename)
    with testkit.record_writes() as events:
        result = server.update_project(" voice AGENTS ", "  kLEVA ", details="new text")
    assert not files(env.trap), "the tool wrote to inbox.INBOX: it has to use INBOX_DIR"
    written = list(tmp.glob("*.json"))
    assert len(written) == 1 and files(tmp) == [written[0].name], (
        "ONE order and no leftovers in the inbox"
    )
    order = json.loads(written[0].read_text(encoding="utf-8"))
    assert set(order) == {"action", "project", "workspace", "details", "id"}, (
        f"unexpected keys in a details-only order: {sorted(order)}"
    )
    assert order["action"] == "update_project"
    assert order["project"] == "Voice Agents", "Orbit's exact current project name"
    assert order["workspace"] == "Kleva", "Orbit's exact current workspace name"
    assert order["details"] == "new text"
    assert order["id"] == written[0].stem
    assert result == order, "the tool returns the order it wrote, with its id"
    final = str(written[0].resolve()).casefold()
    assert any(final in paths for op, paths in events), (
        "the order was not written via the guard"
    )
    clear(tmp)

    # details "" clears the description: it is a change, and it travels
    order = server.update_project("Voice Agents", "Kleva", details="")
    assert order["details"] == "" and "name" not in order
    assert "move_to_workspace" not in order
    assert only_order(tmp) == order
    clear(tmp)

    # details only on a project whose name exists elsewhere: not a duplicate
    order = server.update_project("Roadmap", "Kleva", details="x")
    assert order["project"] == "Roadmap" and "name" not in order
    clear(tmp)

    # ------------------------------------------------------------- rename
    order = server.update_project("  voice agents", "kleva", name="  Bots  ")
    assert set(order) == {"action", "project", "workspace", "name", "id"}, (
        f"rename only: no details and no move keys; got {sorted(order)}"
    )
    assert order["name"] == "Bots", "the new name travels stripped"
    assert order["project"] == "Voice Agents" and order["workspace"] == "Kleva"
    clear(tmp)

    # name + details together
    order = server.update_project("Home", "personal", name="House", details="d")
    assert order["name"] == "House" and order["details"] == "d"
    assert "move_to_workspace" not in order
    clear(tmp)

    # the new name keeps the user's case (it is not lowercased)
    assert (
        server.update_project("Home", "personal", name="MiXed Case")["name"]
        == "MiXed Case"
    )
    clear(tmp)

    # case-only rename: the project is not its own duplicate
    order = server.update_project("roadmap", "Kleva", name="ROADMAP")
    assert order["project"] == "Roadmap", "current exact name, not what the user typed"
    assert order["name"] == "ROADMAP"
    assert "move_to_workspace" not in order
    clear(tmp)

    # renaming to its own exact name is accepted too (the project is skipped)
    order = server.update_project("Roadmap", "Kleva", name="Roadmap")
    assert order["name"] == "Roadmap"
    clear(tmp)

    # rename to a name used by ANOTHER project of the same workspace
    for new in ("Alpha", "alpha", " ALPHA ", "Beta", "qa", "Voice agents"):
        error = rejected("Roadmap", "Kleva", name=new)
        assert "Kleva" in str(error), "the error names the workspace"
        assert files(tmp) == [], f"rename to {new!r}: nothing may be written"
    assert "Alpha" in str(rejected("Roadmap", "Kleva", name="alpha")), (
        "the error names the project that has the name"
    )
    # also when it comes with details
    rejected("Roadmap", "Kleva", name="alpha", details="x")
    assert files(tmp) == []

    # a name that exists only in ANOTHER workspace is free here
    order = server.update_project("Roadmap", "Kleva", name="Home")
    assert order["name"] == "Home" and order["workspace"] == "Kleva"
    clear(tmp)
    order = server.update_project("Roadmap", "Kleva", name="Orbit")
    assert order["name"] == "Orbit"
    clear(tmp)

    # --------------------------------------------------------------- move
    # same name exists in the destination: rejected, nothing written
    for dest in ("personal", "Side Projects"):
        error = rejected("Roadmap", "Kleva", move_to_workspace=dest)
        assert dest in str(error), "the error names the destination workspace"
        assert files(tmp) == []
    rejected("Roadmap", "Kleva", move_to_workspace="personal", details="x")
    assert files(tmp) == [], "details do not rescue a colliding move"
    # case-insensitive collision at the destination (QA in Kleva vs qa in personal)
    rejected("QA", "Kleva", move_to_workspace="personal")
    rejected("alpha", "personal", move_to_workspace="Kleva")
    assert files(tmp) == []

    # a free name moves, with the exact destination name
    order = server.update_project("Voice Agents", "Kleva", move_to_workspace="personal")
    assert set(order) == {
        "action",
        "project",
        "workspace",
        "move_to_workspace",
        "id",
    }, f"move only: no name and no details keys; got {sorted(order)}"
    assert order["project"] == "Voice Agents" and order["workspace"] == "Kleva"
    assert order["move_to_workspace"] == "personal"
    clear(tmp)

    # destination typed with another case/spaces -> Orbit's exact name
    order = server.update_project(
        "Voice Agents", "Kleva", move_to_workspace="  SIDE projects "
    )
    assert order["move_to_workspace"] == "Side Projects"
    clear(tmp)

    # a workspace with no projects is a valid destination
    order = server.update_project(
        "Voice Agents", "Kleva", move_to_workspace="empty space"
    )
    assert order["move_to_workspace"] == "Empty Space"
    clear(tmp)

    # move + rename to a free name solves the collision
    order = server.update_project(
        "Roadmap", "Kleva", name="  Roadmap 2 ", move_to_workspace=" PERSONAL"
    )
    assert order["project"] == "Roadmap" and order["workspace"] == "Kleva"
    assert order["name"] == "Roadmap 2" and order["move_to_workspace"] == "personal"
    assert "details" not in order
    clear(tmp)

    # move + rename + details
    order = server.update_project(
        "Roadmap", "Kleva", name="R", details="d", move_to_workspace="Side Projects"
    )
    assert (order["name"], order["details"], order["move_to_workspace"]) == (
        "R",
        "d",
        "Side Projects",
    )
    clear(tmp)

    # move + rename to a name that the destination already has: rejected
    rejected("Voice Agents", "Kleva", name="home", move_to_workspace="personal")
    rejected("Voice Agents", "Kleva", name="ROADMAP", move_to_workspace="personal")
    assert files(tmp) == []
    # renaming to a name that is taken in the SOURCE but free in the destination
    # is fine: the duplicate check looks at the final workspace
    order = server.update_project(
        "Voice Agents", "Kleva", name="Alpha", move_to_workspace="Side Projects"
    )
    assert order["name"] == "Alpha" and order["move_to_workspace"] == "Side Projects"
    clear(tmp)
    # ... and a name taken in the destination but free in the source is not
    rejected("Voice Agents", "Kleva", name="Orbit", move_to_workspace="Side Projects")
    assert files(tmp) == []

    # moving a project whose name is only in the source (even with the
    # destination case-different) works; the source is not checked
    order = server.update_project("Orbit", "Side Projects", move_to_workspace="Kleva")
    assert order["move_to_workspace"] == "Kleva" and order["project"] == "Orbit"
    clear(tmp)

    # moving to the SAME workspace is not a move: no move_to_workspace key
    order = server.update_project(
        "Roadmap", "Kleva", name="Plan", move_to_workspace="kleva"
    )
    assert "move_to_workspace" not in order and order["name"] == "Plan"
    clear(tmp)
    order = server.update_project(
        "Roadmap", "Kleva", details="d", move_to_workspace=" KLEVA "
    )
    assert set(order) == {"action", "project", "workspace", "details", "id"}
    clear(tmp)
    # ... so the project is its own non-duplicate (it would collide if it were a move)
    order = server.update_project(
        "Roadmap", "Kleva", move_to_workspace="Kleva", name="roadmap"
    )
    assert order["name"] == "roadmap" and "move_to_workspace" not in order
    clear(tmp)
    # move_to_workspace=<same ws> ALONE is "nothing to change": no no-op order.
    for same in ("Kleva", " kleva ", "KLEVA"):
        error = rejected("Roadmap", "Kleva", move_to_workspace=same)
        assert "nothing to change" in str(error).lower()
        assert files(tmp) == [], "a same-workspace move alone writes nothing"

    # --------------------------------------------------------- rejections
    # nothing to change
    for args in (("Roadmap", "Kleva"), ("  voice agents ", "kleva")):
        error = rejected(*args)
        assert "nothing" in str(error).lower()
        assert files(tmp) == []

    # blank names
    for blank in ("", "   ", "\t\n"):
        rejected("Roadmap", "Kleva", name=blank)
        rejected("Roadmap", "Kleva", name=blank, details="x")
        rejected("Roadmap", "Kleva", name=blank, move_to_workspace="Empty Space")
        assert files(tmp) == [], f"blank name {blank!r}: nothing may be written"

    bad_calls = {
        "unknown project": dict(project="Nope", workspace="Kleva", name="X"),
        "unknown project, details": dict(
            project="Nope", workspace="Kleva", details="x"
        ),
        "empty project": dict(project="", workspace="Kleva", name="X"),
        "project only in another workspace": dict(
            project="Voice Agents", workspace="personal", name="X"
        ),
        "project is a prefix": dict(project="Voice", workspace="Kleva", name="X"),
        "unknown workspace": dict(project="Roadmap", workspace="Nope", name="X"),
        "empty workspace": dict(project="Roadmap", workspace="", name="X"),
        "workspace is a prefix": dict(project="Roadmap", workspace="Kle", name="X"),
        "Empty Space as source": dict(
            project="Roadmap", workspace="Empty Space", name="X"
        ),
        "Empty Space as source, move": dict(
            project="Roadmap", workspace="Empty Space", move_to_workspace="Kleva"
        ),
        "swapped arguments": dict(project="Kleva", workspace="Voice Agents", name="X"),
        "unknown destination": dict(
            project="Voice Agents", workspace="Kleva", move_to_workspace="Nowhere"
        ),
        "empty destination": dict(
            project="Voice Agents", workspace="Kleva", move_to_workspace=""
        ),
        "blank destination": dict(
            project="Voice Agents", workspace="Kleva", move_to_workspace="   "
        ),
        "destination is a prefix": dict(
            project="Voice Agents", workspace="Kleva", move_to_workspace="Side"
        ),
        "destination is a project": dict(
            project="Voice Agents", workspace="Kleva", move_to_workspace="Home"
        ),
        "unknown destination + rename": dict(
            project="Voice Agents",
            workspace="Kleva",
            name="Z",
            move_to_workspace="Nowhere",
        ),
        "unknown both": dict(project="Nope", workspace="Nowhere", name="X"),
    }
    for label, kwargs in bad_calls.items():
        error = rejected(**kwargs)
        assert str(error).strip(), f"{label}: the error has to say something"
        assert files(tmp) == [], f"{label}: a rejected call must not write anything"
        assert files(env.trap) == []

    message = str(rejected("Voice Agents", "personal", name="X"))
    assert "Voice Agents" in message and "personal" in message
    assert "Nowhere" in str(
        rejected("Voice Agents", "Kleva", move_to_workspace="Nowhere")
    ), "the error names the unknown destination"

    # find_workspace: exact dict, trimmed and case-insensitive; not a tool
    assert server.find_workspace("  SIDE projects ")["name"] == "Side Projects"
    assert server.find_workspace("empty space")["projects"] == []
    try:
        server.find_workspace("Nope")
    except ToolError:
        pass
    else:
        raise AssertionError("find_workspace('Nope') should raise ToolError")

    # A rejection never alters structure.json (read-only).
    assert json.loads(env.structure.read_text(encoding="utf-8")) == structure

    # --------------------------------------------- through the MCP SDK (JSON)
    asyncio.run(
        server.mcp.call_tool(
            "update_project",
            {
                "project": " roadmap ",
                "workspace": "kleva",
                "name": "Plan",
                "move_to_workspace": "personal",
            },
        )
    )
    order = only_order(tmp)
    assert order["action"] == "update_project"
    assert order["project"] == "Roadmap" and order["workspace"] == "Kleva"
    assert order["name"] == "Plan" and order["move_to_workspace"] == "personal"
    clear(tmp)

    try:
        asyncio.run(
            server.mcp.call_tool(
                "update_project",
                {"project": "Roadmap", "workspace": "Kleva", "name": "alpha"},
            )
        )
    except ToolError:
        pass
    else:
        raise AssertionError(
            "a duplicate name through call_tool should raise ToolError"
        )
    assert files(tmp) == [], "the rejection through call_tool must not write anything"

    # a structure with no workspaces at all
    env.structure.write_text('{"workspaces": []}', encoding="utf-8")
    rejected("Roadmap", "Kleva", name="X")
    rejected("Roadmap", "Kleva", move_to_workspace="personal")
    assert files(tmp) == []

    # ------------------------------- no structure.json: Orbit has not written it
    env.structure.unlink()
    for kwargs in (
        dict(project="Roadmap", workspace="Kleva", name="X"),
        dict(project="Roadmap", workspace="Kleva", details="x"),
        dict(project="Roadmap", workspace="Kleva", move_to_workspace="personal"),
        dict(project="", workspace=""),
    ):
        rejected(**kwargs)
        assert files(tmp) == [], "with no structure.json nothing can be written"
    assert files(env.trap) == []

with env:
    env.point_mcp(inbox, server)
    tmp = env.inbox
    # ------------------------- loopholes found by the review
    env.structure.write_text(
        json.dumps(testkit.fixture_structure()), encoding="utf-8"
    )
    clear(tmp)
    for details in ("  padded  ", "\n\nline1\nline2\n", "\t", " "):
        order = server.update_project("Roadmap", "Kleva", details=details)
        assert order["details"] == details, f"details {details!r} changed"
        assert orders(tmp) == [order]
        clear(tmp)
        order = server.update_project(
            "Roadmap", "Kleva", details=details, move_to_workspace="Solo"
        )
        assert order["details"] == details and order["move_to_workspace"] == "Solo"
        clear(tmp)
    # moving to the workspace it is already in, with nothing else: nothing to change
    for ws, project in (("Kleva", "Roadmap"), ("personal", "Home"), ("Solo", "Only One")):
        for same in (ws, ws.upper(), f"  {ws.lower()} "):
            error = rejected(project, ws, move_to_workspace=same)
            assert "nothing to change" in str(error).lower()
            assert files(tmp) == []
    # error text for an unknown destination workspace
    assert str(rejected("Roadmap", "Kleva", move_to_workspace=" Nowhere ")) == (
        'No workspace named "Nowhere". Use list_workspaces to see them.'
    )
    assert files(tmp) == []

print("Tool update_project OK")
