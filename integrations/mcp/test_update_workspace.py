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
        server.update_workspace(*args, **kwargs)
    except ToolError as error:
        return error
    raise AssertionError(f"update_workspace{args}{kwargs} should have raised ToolError")


def only_order(folder):
    (order,) = orders(folder)
    return order


assert server.INBOX_DIR == REAL_INBOX, (
    "in the server, INBOX_DIR has to be the real inbox"
)

# ------------------------------------------------------------ registration
tool = next(
    (t for t in asyncio.run(server.mcp.list_tools()) if t.name == "update_workspace"),
    None,
)
assert tool is not None, "the @mcp.tool() is missing on update_workspace"
assert set(tool.input_schema["properties"]) == {"workspace", "name", "details"}, (
    "Claude should only see workspace, name and details"
)
assert set(tool.input_schema["required"]) == {"workspace"}, (
    "only workspace is required; name and details are optional"
)

with env:
    env.point_mcp(inbox, server)
    tmp = env.inbox
    assert inbox.STRUCTURE == env.structure, (
        "the test must read the fixture structure, not Orbit's structure.json"
    )
    structure = testkit.fixture_structure()
    assert [w["name"] for w in structure["workspaces"]] == [
        "Kleva",
        "personal",
        "Side Projects",
        "Solo",
        "Empty Space",
    ]

    # ------------------------------------------------------------------ rename
    with testkit.record_writes() as events:
        result = server.update_workspace("  side PROJECTS ", name="  Experiments  ")
    assert not files(env.trap), "the tool wrote to inbox.INBOX: it has to use INBOX_DIR"
    written = list(tmp.glob("*.json"))
    assert len(written) == 1 and files(tmp) == [written[0].name], (
        "ONE order and no leftovers in the inbox"
    )
    order = json.loads(written[0].read_text(encoding="utf-8"))
    assert set(order) == {"action", "workspace", "name", "id"}, (
        f"rename only: no details key; got {sorted(order)}"
    )
    assert order["action"] == "update_workspace"
    assert order["workspace"] == "Side Projects", "Orbit's exact current name"
    assert order["name"] == "Experiments", "the new name travels stripped"
    assert order["id"] == written[0].stem
    assert result == order, "the tool returns the order it wrote, with its id"
    final = str(written[0].resolve()).casefold()
    assert any(final in paths for op, paths in events), (
        "the order was not written via the guard"
    )
    clear(tmp)

    # the new name keeps the user's case
    order = server.update_workspace("personal", name="MiXed Case")
    assert order["name"] == "MiXed Case" and order["workspace"] == "personal"
    clear(tmp)

    # name + details together
    order = server.update_workspace("Kleva", name="Work", details="d")
    assert (order["name"], order["details"]) == ("Work", "d")
    assert set(order) == {"action", "workspace", "name", "details", "id"}
    clear(tmp)

    # a new name that equals one of its own PROJECTS or a prefix is free
    for free in ("Orbit", "Kle", "Kleva 2", "Home"):
        assert server.update_workspace("Kleva", name=free)["name"] == free
        clear(tmp)

    # --------------------------------------------------------------- details
    order = server.update_workspace(" kleva ", details="new text")
    assert set(order) == {"action", "workspace", "details", "id"}, (
        f"details only: no name key; got {sorted(order)}"
    )
    assert order["workspace"] == "Kleva" and order["details"] == "new text"
    assert only_order(tmp) == order
    clear(tmp)

    # details "" clears the description: it is a change, and it travels
    order = server.update_workspace("Empty Space", details="")
    assert order["details"] == "" and "name" not in order
    assert only_order(tmp) == order
    clear(tmp)

    # ---------------------------------------------------- case-only / self name
    order = server.update_workspace("kleva", name="KLEVA")
    assert order["workspace"] == "Kleva", "current exact name, not what was typed"
    assert order["name"] == "KLEVA"
    clear(tmp)
    order = server.update_workspace("Side Projects", name="  side projects ")
    assert order["workspace"] == "Side Projects" and order["name"] == "side projects"
    clear(tmp)
    # renaming to its own exact name is accepted too (the workspace is skipped)
    order = server.update_workspace("Kleva", name="Kleva")
    assert order["name"] == "Kleva"
    clear(tmp)

    # ------------------------------------------------- duplicates of ANOTHER one
    for new in ("personal", "Personal", " PERSONAL ", "side projects", "Empty Space"):
        error = rejected("Kleva", name=new)
        assert new.strip().lower() in str(error).lower(), (
            "the error names the workspace that has the name"
        )
        assert files(tmp) == [], f"rename to {new!r}: nothing may be written"
    rejected("Kleva", name="personal", details="x")
    assert files(tmp) == [], "details do not rescue a duplicate name"
    rejected("Empty Space", name="KLEVA")
    rejected("personal", name="side projects")
    assert files(tmp) == []

    # ------------------------------------------------------- nothing to change
    for args in (("Kleva",), ("  kleva ",), ("Empty Space",)):
        error = rejected(*args)
        assert "nothing" in str(error).lower()
        assert files(tmp) == []

    # ------------------------------------------------------------ blank names
    for blank in ("", "   ", "\t\n"):
        rejected("Kleva", name=blank)
        rejected("Kleva", name=blank, details="x")
        assert files(tmp) == [], f"blank name {blank!r}: nothing may be written"

    # -------------------------------------------------------------- unknown ws
    bad_calls = {
        "unknown workspace": dict(workspace="Nope", name="X"),
        "unknown workspace, details": dict(workspace="Nope", details="x"),
        "empty workspace": dict(workspace="", name="X"),
        "blank workspace": dict(workspace="   ", details="x"),
        "workspace is a prefix": dict(workspace="Kle", name="X"),
        "workspace is a project": dict(workspace="Voice Agents", name="X"),
        "unknown + blank name": dict(workspace="Nope", name=""),
    }
    for label, kwargs in bad_calls.items():
        error = rejected(**kwargs)
        assert str(error).strip(), f"{label}: the error has to say something"
        assert files(tmp) == [], f"{label}: a rejected call must not write anything"
        assert files(env.trap) == []
    assert "Nope" in str(rejected("Nope", name="X")), "the error names the workspace"

    # A rejection never alters structure.json (read-only).
    assert json.loads(env.structure.read_text(encoding="utf-8")) == structure

    # --------------------------------------------- through the MCP SDK (JSON)
    asyncio.run(
        server.mcp.call_tool(
            "update_workspace",
            {"workspace": " kleva ", "name": " Work ", "details": "d"},
        )
    )
    order = only_order(tmp)
    assert order["action"] == "update_workspace"
    assert order["workspace"] == "Kleva" and order["name"] == "Work"
    assert order["details"] == "d"
    clear(tmp)

    asyncio.run(
        server.mcp.call_tool("update_workspace", {"workspace": "Kleva", "details": ""})
    )
    order = only_order(tmp)
    assert order["details"] == "" and "name" not in order
    clear(tmp)

    for bad in (
        {"workspace": "Kleva", "name": "personal"},
        {"workspace": "Kleva"},
        {"workspace": "Nope", "name": "X"},
        {"workspace": "Kleva", "name": "  "},
    ):
        try:
            asyncio.run(server.mcp.call_tool("update_workspace", bad))
        except ToolError:
            pass
        else:
            raise AssertionError(f"{bad} through call_tool should raise ToolError")
        assert files(tmp) == [], "the rejection through call_tool must not write"

    # a call with no workspace at all is invalid for the SDK itself
    try:
        asyncio.run(server.mcp.call_tool("update_workspace", {"name": "X"}))
    except Exception:
        pass
    else:
        raise AssertionError("a call without workspace should fail")
    assert files(tmp) == []

    # a structure with no workspaces at all
    env.structure.write_text('{"workspaces": []}', encoding="utf-8")
    rejected("Kleva", name="X")
    assert files(tmp) == []

    # ------------------------------- no structure.json: Orbit has not written it
    env.structure.unlink()
    rejected("Kleva", name="X")
    rejected("Kleva", details="x")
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
    # renaming to a prefix / substring of ANOTHER workspace's name is allowed
    for new in ("Kle", "Side", "Side Pro", "Space", "pers", "onal", "Empty"):
        order = server.update_workspace("Solo", name=new)
        assert (order["workspace"], order["name"]) == ("Solo", new), new
        assert orders(tmp) == [order]
        clear(tmp)
    # details travel exactly as sent
    for details in ("  padded  ", "\n\nline1\nline2\n", "\t", " "):
        order = server.update_workspace("Kleva", details=details)
        assert order["details"] == details, f"details {details!r} changed"
        assert orders(tmp) == [order]
        clear(tmp)
        order = server.update_workspace("Kleva", name="Work", details=details)
        assert order["details"] == details and order["name"] == "Work"
        clear(tmp)

print("Tool update_workspace OK")
