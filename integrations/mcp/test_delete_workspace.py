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
        server.delete_workspace(*args, **kwargs)
    except ToolError as error:
        return error
    raise AssertionError(f"delete_workspace{args}{kwargs} should have raised ToolError")


def only_order(folder):
    (order,) = orders(folder)
    return order


assert server.INBOX_DIR == REAL_INBOX, (
    "in the server, INBOX_DIR has to be the real inbox"
)

# ------------------------------------------------------------ registration
tool = next(
    (t for t in asyncio.run(server.mcp.list_tools()) if t.name == "delete_workspace"),
    None,
)
assert tool is not None, "the @mcp.tool() is missing on delete_workspace"
assert set(tool.input_schema["properties"]) == {"workspace", "force"}, (
    "Claude should only see workspace and force"
)
assert set(tool.input_schema["required"]) == {"workspace"}, (
    "only workspace is required; force is optional"
)
assert tool.input_schema["properties"]["force"].get("default") is False, (
    "force defaults to False"
)
description = (tool.description or "").lower()
assert "confirm" in description, (
    "the description has to ask the model to confirm with the user first"
)
assert "projects" in description and "issues" in description, (
    "the description has to say that projects and issues are deleted too"
)

with env:
    env.point_mcp(inbox, server)
    tmp = env.inbox
    assert inbox.STRUCTURE == env.structure, (
        "the test must read the fixture structure, not Orbit's structure.json"
    )
    structure = testkit.fixture_structure()
    projects = {
        w["name"]: [p["name"] for p in w["projects"]] for w in structure["workspaces"]
    }
    assert projects["Empty Space"] == [] and projects["Side Projects"]
    assert len(projects) == 5
    assert projects["Solo"] == ["Only One"], "Solo has EXACTLY ONE project"

    # ------------------------------------------- empty workspace: no force needed
    with testkit.record_writes() as events:
        result = server.delete_workspace("  empty SPACE ")
    assert not files(env.trap), "the tool wrote to inbox.INBOX: it has to use INBOX_DIR"
    written = list(tmp.glob("*.json"))
    assert len(written) == 1 and files(tmp) == [written[0].name], (
        "ONE order and no leftovers in the inbox"
    )
    order = json.loads(written[0].read_text(encoding="utf-8"))
    assert set(order) == {"action", "workspace", "force", "id"}, (
        f"unexpected keys in the order: {sorted(order)}"
    )
    assert order["action"] == "delete_workspace"
    assert order["workspace"] == "Empty Space", "Orbit's exact name, not the user's"
    assert order["force"] is False, "no force was asked, so the order says false"
    assert order["id"] == written[0].stem
    assert result == order, "the tool returns the order it wrote, with its id"
    final = str(written[0].resolve()).casefold()
    assert any(final in paths for op, paths in events), (
        "the order was not written via the guard"
    )
    clear(tmp)

    # force=True on an empty workspace is fine and travels as true
    order = server.delete_workspace("Empty Space", force=True)
    assert order["force"] is True and order["workspace"] == "Empty Space"
    assert only_order(tmp) == order
    clear(tmp)
    order = server.delete_workspace("Empty Space", force=False)
    assert order["force"] is False
    clear(tmp)

    # ------------------- workspace with exactly ONE project: force is still needed
    error = rejected("Solo")
    assert "Only One" in str(error) and files(tmp) == []
    error = rejected(" solo ", force=False)
    assert files(tmp) == []
    order = server.delete_workspace("solo", force=True)
    assert order["workspace"] == "Solo" and order["force"] is True
    assert only_order(tmp) == order
    clear(tmp)

    # ----------------------------------- workspace with projects, without force
    for name in ("Kleva", "personal", "Side Projects"):
        error = rejected(name)
        message = str(error)
        for project in projects[name]:
            assert project in message, f"the error names the project {project!r}"
        assert str(len(projects[name])) in message, "the error counts the projects"
        assert "force" in message, "the error tells how to proceed"
        assert files(tmp) == [], f"{name}: nothing may be written without force"
        assert files(env.trap) == []
        rejected(name, force=False)
        assert files(tmp) == []
    rejected("  KLEVA ")
    assert files(tmp) == []

    # ------------------------------------------------- with force: order written
    order = server.delete_workspace("  SIDE projects ", force=True)
    assert set(order) == {"action", "workspace", "force", "id"}
    assert order["workspace"] == "Side Projects", "Orbit's exact name"
    assert order["force"] is True
    assert only_order(tmp) == order
    clear(tmp)
    assert server.delete_workspace("Kleva", True)["force"] is True
    clear(tmp)
    assert server.delete_workspace("personal", force=True)["workspace"] == "personal"
    clear(tmp)

    # ------------------------------------------------------------ unknown ones
    bad_calls = {
        "unknown": dict(workspace="Nope"),
        "unknown, force": dict(workspace="Nope", force=True),
        "empty": dict(workspace=""),
        "blank, force": dict(workspace="   ", force=True),
        "prefix": dict(workspace="Kle", force=True),
        "a project name": dict(workspace="Voice Agents", force=True),
    }
    for label, kwargs in bad_calls.items():
        error = rejected(**kwargs)
        assert str(error).strip(), f"{label}: the error has to say something"
        assert files(tmp) == [], f"{label}: a rejected call must not write anything"
        assert files(env.trap) == []
    assert "Nope" in str(rejected("Nope")), "the error names the workspace"

    # A rejection never alters structure.json (read-only).
    assert json.loads(env.structure.read_text(encoding="utf-8")) == structure

    # --------------------------------------------- through the MCP SDK (JSON)
    asyncio.run(server.mcp.call_tool("delete_workspace", {"workspace": " empty space "}))
    order = only_order(tmp)
    assert order["action"] == "delete_workspace"
    assert order["workspace"] == "Empty Space" and order["force"] is False
    clear(tmp)

    asyncio.run(
        server.mcp.call_tool("delete_workspace", {"workspace": "kleva", "force": True})
    )
    order = only_order(tmp)
    assert order["workspace"] == "Kleva" and order["force"] is True
    clear(tmp)

    for bad in (
        {"workspace": "Kleva"},
        {"workspace": "Kleva", "force": False},
        {"workspace": "Nope", "force": True},
    ):
        try:
            asyncio.run(server.mcp.call_tool("delete_workspace", bad))
        except ToolError:
            pass
        else:
            raise AssertionError(f"{bad} through call_tool should raise ToolError")
        assert files(tmp) == [], "the rejection through call_tool must not write"

    # a call with no workspace at all is invalid for the SDK itself
    try:
        asyncio.run(server.mcp.call_tool("delete_workspace", {"force": True}))
    except Exception:
        pass
    else:
        raise AssertionError("a call without workspace should fail")
    assert files(tmp) == []

    # ------------------------------------------------ the last remaining workspace
    only_kleva = testkit.fixture_structure()
    only_kleva["workspaces"] = only_kleva["workspaces"][:1]
    env.structure.write_text(json.dumps(only_kleva), encoding="utf-8")
    for kwargs in (dict(force=False), dict(force=True), {}):
        error = rejected("Kleva", **kwargs)
        assert "last" in str(error).lower()
        assert files(tmp) == [], "the last workspace is never deleted, even with force"
    rejected("  kleva ", force=True)
    # an empty last workspace is protected too
    only_empty = testkit.fixture_structure()
    only_empty["workspaces"] = only_empty["workspaces"][4:]
    env.structure.write_text(json.dumps(only_empty), encoding="utf-8")
    rejected("Empty Space")
    rejected("Empty Space", force=True)
    assert files(tmp) == []
    try:
        asyncio.run(
            server.mcp.call_tool(
                "delete_workspace", {"workspace": "Empty Space", "force": True}
            )
        )
    except ToolError:
        pass
    else:
        raise AssertionError("the last workspace through call_tool should raise")
    assert files(tmp) == []
    # with two workspaces left, deleting one is allowed again
    two = testkit.fixture_structure()
    two["workspaces"] = [two["workspaces"][0], two["workspaces"][4]]
    env.structure.write_text(json.dumps(two), encoding="utf-8")
    order = server.delete_workspace("Empty Space")
    assert order["workspace"] == "Empty Space"
    clear(tmp)

    # a structure with no workspaces at all
    env.structure.write_text('{"workspaces": []}', encoding="utf-8")
    rejected("Kleva", force=True)
    assert files(tmp) == []

    # ------------------------------- no structure.json: Orbit has not written it
    env.structure.unlink()
    rejected("Kleva", force=True)
    rejected("Empty Space")
    assert files(tmp) == [], "with no structure.json nothing can be written"
    assert files(env.trap) == []
print("Tool delete_workspace OK")
