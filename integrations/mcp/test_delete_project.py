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
        server.delete_project(*args, **kwargs)
    except ToolError as error:
        return error
    raise AssertionError(f"delete_project{args} should have raised ToolError")


assert server.INBOX_DIR == REAL_INBOX, (
    "in the server, INBOX_DIR has to be the real inbox"
)

tool = next(
    (t for t in asyncio.run(server.mcp.list_tools()) if t.name == "delete_project"),
    None,
)
assert tool is not None, "the @mcp.tool() is missing on delete_project"
assert set(tool.input_schema["properties"]) == {"project", "workspace"}, (
    "Claude should only see project and workspace: no folders or paths"
)
assert set(tool.input_schema["required"]) == {"project", "workspace"}, (
    "project and workspace are both required"
)
description = (tool.description or "").lower()
assert "all of its issues" in description, (
    "the description has to say that the issues are deleted too"
)
assert "confirm" in description, (
    "the description has to ask the model to confirm with the user first"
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
    # The fixture has to be able to tell the plausible wrong implementations apart.
    assert len(workspaces) >= 3 and any(not p for p in workspaces.values()), (
        "the fixture needs 3+ workspaces and one with no projects"
    )
    assert all(
        "Roadmap" in workspaces[w] for w in ("Kleva", "personal", "Side Projects")
    )
    assert "Voice Agents" in workspaces["Kleva"]
    assert "Voice Agents" not in workspaces["personal"], (
        "the fixture needs a name that exists in Kleva only"
    )
    assert "QA" in workspaces["Kleva"] and "qa" in workspaces["personal"], (
        "the fixture needs the same project in two workspaces with different case"
    )

    # ------------------------------------------------------------ happy path
    with testkit.record_writes() as events:
        result = server.delete_project("  voice AGENTS ", "  kLEVA ")
    assert not files(env.trap), (
        "the tool wrote to inbox.INBOX: it has to use INBOX_DIR (otherwise the tests write to the real inbox)"
    )
    written = list(tmp.glob("*.json"))
    assert len(written) == 1, (
        f"it should have left ONE order in the inbox, it left {len(written)}"
    )
    assert files(tmp) == [written[0].name], "no .tmp or other file may be left behind"
    order = json.loads(written[0].read_text(encoding="utf-8"))
    assert set(order) == {"action", "workspace", "project", "id"}, (
        f"unexpected keys in the order: {sorted(order)}"
    )
    assert order["action"] == "delete_project"
    assert order["workspace"] == "Kleva", (
        "the workspace has to travel with Orbit's exact name, not the user's casing/spaces"
    )
    assert order["project"] == "Voice Agents", (
        "the project has to travel with Orbit's exact name, not the user's casing/spaces"
    )
    assert order["id"] == written[0].stem, "the file has to be named <id>.json"
    assert result == order, "the tool has to return the order it wrote, with its id"
    final = str(written[0].resolve()).casefold()
    assert any(final in paths for op, paths in events), (
        "the order was not written via the guard"
    )
    clear(tmp)

    # The same project name resolves per workspace, each to its own exact name.
    result = server.delete_project("roadmap", "personal")
    assert result["workspace"] == "personal" and result["project"] == "Roadmap"
    result = server.delete_project("ROADMAP", "KLEVA")
    assert result["workspace"] == "Kleva" and result["project"] == "Roadmap"
    result = server.delete_project("Roadmap", " side projects")
    assert result["workspace"] == "Side Projects" and result["project"] == "Roadmap"
    assert len(orders(tmp)) == 3
    clear(tmp)

    # Same name in two workspaces with different case: Orbit's name of THAT workspace.
    assert server.delete_project("QA", "personal")["project"] == "qa"
    assert server.delete_project("qa", "Kleva")["project"] == "QA"
    assert server.delete_project("BETA", "personal")["project"] == "Beta"
    assert server.delete_project("BETA", "Kleva")["project"] == "beta"
    clear(tmp)

    # Inner spaces are kept: the name has to match as a whole.
    assert (
        server.delete_project("ALPHA TEAM", "side projects")["project"] == "alpha team"
    )
    clear(tmp)

    # --------------------------------------------------------- rejections
    bad_calls = {
        "unknown workspace": ("Roadmap", "Nope"),
        "empty workspace": ("Roadmap", ""),
        "blank workspace": ("Roadmap", "   "),
        "workspace is a prefix of a real one": ("Roadmap", "Kle"),
        "project only in another workspace": ("Voice Agents", "personal"),
        "project only in another workspace (2)": ("Home", "Kleva"),
        "project in another workspace, case differs": ("zeta", "Kleva"),
        "unknown project": ("Nope", "Kleva"),
        "empty project": ("", "Kleva"),
        "blank project": ("   ", "Kleva"),
        "project is a prefix of a real one": ("Voice", "Kleva"),
        "project is a workspace name": ("Kleva", "Kleva"),
        "arguments swapped": ("Kleva", "Voice Agents"),
        "workspace with no projects": ("Roadmap", "Empty Space"),
        "empty workspace, unknown project": ("Nope", "Empty Space"),
        "unknown both": ("Nope", "Nowhere"),
    }
    for label, (project, workspace) in bad_calls.items():
        error = rejected(project, workspace)
        assert str(error).strip(), f"{label}: the error has to say something"
        assert files(tmp) == [], f"{label}: a rejected call must not write anything"
        assert files(env.trap) == []

    # The message helps the model fix the call: it names what was requested.
    assert "Nope" in str(rejected("Roadmap", "Nope")), (
        "the error should name the workspace"
    )
    assert "Ghost" in str(rejected("Ghost", "Kleva")), (
        "the error should name the project"
    )
    message = str(rejected("Voice Agents", "personal"))
    assert "Voice Agents" in message and "personal" in message, (
        "for a project that exists in another workspace, the error names both"
    )
    message = str(rejected("Roadmap", "Empty Space"))
    assert "Roadmap" in message and "Empty Space" in message

    # A rejection never alters structure.json (read-only).
    assert json.loads(env.structure.read_text(encoding="utf-8")) == structure

    # --------------------------------------------- through the MCP SDK (JSON)
    asyncio.run(
        server.mcp.call_tool(
            "delete_project", {"project": " voice agents ", "workspace": "kleva"}
        )
    )
    (order,) = orders(tmp)
    assert order["project"] == "Voice Agents" and order["workspace"] == "Kleva"
    assert order["action"] == "delete_project"
    clear(tmp)

    try:
        asyncio.run(
            server.mcp.call_tool(
                "delete_project", {"project": "Voice Agents", "workspace": "personal"}
            )
        )
    except ToolError:
        pass
    else:
        raise AssertionError(
            "an unknown project through call_tool should have raised ToolError"
        )
    assert files(tmp) == [], "the rejection through call_tool must not write anything"

    # ------------------------------- no structure.json: Orbit has not written it
    env.structure.unlink()
    for project, workspace in (("Roadmap", "Kleva"), ("Roadmap", "personal"), ("", "")):
        rejected(project, workspace)
        assert files(tmp) == [], "with no structure.json nothing can be written"
    assert files(env.trap) == []
print("Tool delete_project OK")
