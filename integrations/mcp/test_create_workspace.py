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
        server.create_workspace(*args, **kwargs)
    except ToolError as error:
        return error
    raise AssertionError(f"create_workspace{args}{kwargs} should have raised ToolError")


def only_order(folder):
    (order,) = orders(folder)
    return order


assert server.INBOX_DIR == REAL_INBOX, (
    "in the server, INBOX_DIR has to be the real inbox"
)

# ------------------------------------------------------------ registration
tool = next(
    (t for t in asyncio.run(server.mcp.list_tools()) if t.name == "create_workspace"),
    None,
)
assert tool is not None, "the @mcp.tool() is missing on create_workspace"
assert set(tool.input_schema["properties"]) == {"name", "details"}, (
    "Claude should only see name and details"
)
assert set(tool.input_schema["required"]) == {"name"}, (
    "only name is required; details is optional"
)

with env:
    env.point_mcp(inbox, server)
    tmp = env.inbox
    assert inbox.STRUCTURE == env.structure, (
        "the test must read the fixture structure, not Orbit's structure.json"
    )
    structure = testkit.fixture_structure()
    names = [w["name"] for w in structure["workspaces"]]
    assert names == ["Kleva", "personal", "Side Projects", "Solo", "Empty Space"]

    # -------------------------------------------------------------- happy path
    with testkit.record_writes() as events:
        result = server.create_workspace("  Research  ")
    assert not files(env.trap), "the tool wrote to inbox.INBOX: it has to use INBOX_DIR"
    written = list(tmp.glob("*.json"))
    assert len(written) == 1 and files(tmp) == [written[0].name], (
        "ONE order and no leftovers in the inbox"
    )
    order = json.loads(written[0].read_text(encoding="utf-8"))
    assert set(order) == {"action", "name", "details", "id"}, (
        f"unexpected keys in the order: {sorted(order)}"
    )
    assert order["action"] == "create_workspace"
    assert order["name"] == "Research", "the name travels stripped"
    assert order["details"] == "", "details defaults to an empty string"
    assert order["id"] == written[0].stem
    assert result == order, "the tool returns the order it wrote, with its id"
    final = str(written[0].resolve()).casefold()
    assert any(final in paths for op, paths in events), (
        "the order was not written via the guard"
    )
    clear(tmp)

    # with details; the user's casing is kept
    order = server.create_workspace("MiXed Case", details="my notes")
    assert order["name"] == "MiXed Case" and order["details"] == "my notes"
    assert only_order(tmp) == order
    clear(tmp)

    # a name that is only a prefix or a superset of another one is free
    for free in ("Kle", "Kleva 2", "Side", "Empty"):
        assert server.create_workspace(free)["name"] == free
        clear(tmp)

    # a name equal to a PROJECT (not a workspace) is free
    assert server.create_workspace("Orbit")["name"] == "Orbit"
    clear(tmp)

    # ------------------------------------------------------------- duplicates
    for dup in (
        "Kleva",
        "kleva",
        "KLEVA",
        "  Kleva  ",
        " kLEVA\t",
        "side projects",
        "SIDE PROJECTS",
        "  Side Projects ",
        "Personal",
        "empty space",
    ):
        error = rejected(dup)
        assert dup in str(error), f"the error names the duplicated name {dup!r}"
        assert files(tmp) == [], f"duplicate {dup!r}: nothing may be written"
        assert files(env.trap) == []
    rejected("Kleva", details="x")
    assert files(tmp) == [], "details do not rescue a duplicate name"

    # inner whitespace is part of the name: "Side  Projects" is not a duplicate
    assert server.create_workspace("Side  Projects")["name"] == "Side  Projects"
    clear(tmp)

    # ------------------------------------------------------------ blank names
    for blank in ("", " ", "   ", "\t\n"):
        rejected(blank)
        rejected(blank, details="x")
        assert files(tmp) == [], f"blank name {blank!r}: nothing may be written"
        assert files(env.trap) == []

    # A rejection never alters structure.json (read-only).
    assert json.loads(env.structure.read_text(encoding="utf-8")) == structure

    # --------------------------------------------- through the MCP SDK (JSON)
    asyncio.run(
        server.mcp.call_tool("create_workspace", {"name": " Ideas ", "details": "d"})
    )
    order = only_order(tmp)
    assert order["action"] == "create_workspace"
    assert order["name"] == "Ideas" and order["details"] == "d"
    clear(tmp)

    asyncio.run(server.mcp.call_tool("create_workspace", {"name": "Plain"}))
    assert only_order(tmp)["details"] == ""
    clear(tmp)

    for bad in ({"name": "kleva"}, {"name": "   "}):
        try:
            asyncio.run(server.mcp.call_tool("create_workspace", bad))
        except ToolError:
            pass
        else:
            raise AssertionError(f"{bad} through call_tool should raise ToolError")
        assert files(tmp) == [], "the rejection through call_tool must not write"

    # a call with no name at all is invalid for the SDK itself
    try:
        asyncio.run(server.mcp.call_tool("create_workspace", {}))
    except Exception:
        pass
    else:
        raise AssertionError("a call without name should fail")
    assert files(tmp) == []

    # ------------------------------- a structure with no workspaces at all
    env.structure.write_text('{"workspaces": []}', encoding="utf-8")
    order = server.create_workspace("First")
    assert order["name"] == "First"
    clear(tmp)

    # ------------------------------- no structure.json: Orbit has not written it
    # Actual behaviour: creating is ALLOWED (there are no known workspaces to
    # collide with); the duplicate check cannot run, Orbit has the last word.
    env.structure.unlink()
    order = server.create_workspace("  Kleva ")
    assert order["name"] == "Kleva" and order["action"] == "create_workspace"
    assert only_order(tmp) == order
    clear(tmp)
    rejected("  ")
    assert files(tmp) == [], "a blank name is rejected even with no structure.json"
    assert files(env.trap) == []

with env:
    env.point_mcp(inbox, server)
    tmp = env.inbox
    # ------------------------- loopholes found by the review: details
    env.structure.write_text(
        json.dumps(testkit.fixture_structure()), encoding="utf-8"
    )
    clear(tmp)
    for details in ("  padded  ", "\n\nline1\nline2\n", "\t", " "):
        order = server.create_workspace("Detailed", details=details)
        assert order["details"] == details, f"details {details!r} changed"
        assert orders(tmp) == [order]
        clear(tmp)

print("Tool create_workspace OK")
