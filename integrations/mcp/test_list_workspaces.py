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

EXPECTED = ["Kleva", "personal", "Side Projects", "Solo", "Empty Space"]


def files(folder):
    return sorted(p.name for p in Path(folder).iterdir())


def rejected():
    """Call the tool and return the ToolError it must raise."""
    try:
        server.list_workspaces()
    except ToolError as error:
        return error
    raise AssertionError("list_workspaces should have raised ToolError")


assert server.INBOX_DIR == REAL_INBOX, (
    "in the server, INBOX_DIR has to be the real inbox"
)

tool = next(
    (t for t in asyncio.run(server.mcp.list_tools()) if t.name == "list_workspaces"),
    None,
)
assert tool is not None, "the @mcp.tool() is missing on list_workspaces"
assert not tool.input_schema.get("properties"), (
    "list_workspaces takes no parameters: Claude should not have to pass anything"
)
assert not tool.input_schema.get("required"), "list_workspaces has no required params"

with env:
    env.point_mcp(inbox, server)
    assert inbox.STRUCTURE == env.structure, (
        "the test must read the fixture structure, not Orbit's structure.json"
    )
    structure = testkit.fixture_structure()
    names = [w["name"] for w in structure["workspaces"]]
    assert names == EXPECTED, "the fixture changed: update EXPECTED"
    # The fixture has to be able to tell the plausible wrong implementations apart.
    assert names != sorted(names), "the fixture order must differ from a plain sort"
    assert names != sorted(names, key=str.casefold), (
        "the fixture order must differ from a case-insensitive sort"
    )
    assert names != sorted(names, reverse=True)
    assert any(n != n.lower() for n in names) and any(n != n.title() for n in names), (
        "the fixture needs names whose casing a lower()/title() would change"
    )
    assert any(not w["projects"] for w in structure["workspaces"])

    # ------------------------------------------------------------ happy path
    with testkit.record_writes() as events:
        result = server.list_workspaces()
    assert result == EXPECTED, (
        f"expected the workspaces in Orbit's order {EXPECTED}, got {result}"
    )
    assert isinstance(result, list) and all(isinstance(n, str) for n in result), (
        "the result has to be a list of names (strings)"
    )
    assert result != sorted(result), "it must not sort (case-sensitive)"
    assert result != sorted(result, key=str.casefold), (
        "it must not sort (case-insensitive)"
    )
    assert "Empty Space" in result, "a workspace with no projects is still a workspace"
    assert result[-1] == "Empty Space"
    assert "personal" in result and "Personal" not in result, (
        "names have to come with Orbit's exact casing"
    )
    assert "Side Projects" in result and "side projects" not in result
    project_names = {p["name"] for w in structure["workspaces"] for p in w["projects"]}
    assert not project_names & set(result), "it must return workspaces, not projects"
    assert len(result) == len(set(result)) == len(EXPECTED)

    # Read-only: nothing written anywhere.
    assert files(env.inbox) == [], "list_workspaces must not write orders"
    assert files(env.trap) == [], "the tool used inbox.INBOX instead of INBOX_DIR"
    assert not any(
        op
        in (
            "write_text",
            "write_bytes",
            "mkdir",
            "touch",
            "replace",
            "rename",
            "unlink",
            "rmdir",
            "open-write",
            "os.open-write",
        )
        for op, _ in events
    ), f"the tool performed write operations: {events}"
    assert json.loads(env.structure.read_text(encoding="utf-8")) == structure, (
        "structure.json is read-only"
    )

    # The result is a fresh list: changing it does not affect the next call.
    result.append("Junk")
    assert server.list_workspaces() == EXPECTED

    # --------------------------------------------- through the MCP SDK (JSON)
    with testkit.record_writes() as events:
        asyncio.run(server.mcp.call_tool("list_workspaces", {}))
    assert files(env.inbox) == [] and files(env.trap) == []

    # --------------------------------------------- order follows the file
    reordered = testkit.fixture_structure()
    reordered["workspaces"].reverse()
    env.structure.write_text(json.dumps(reordered), encoding="utf-8")
    assert server.list_workspaces() == list(reversed(EXPECTED)), (
        "the order has to be the file's order"
    )

    # ------------------------------------------------- no workspaces at all
    env.structure.write_text(json.dumps({"workspaces": []}), encoding="utf-8")
    error = rejected()
    assert "no workspaces" in str(error).lower(), "the error has to say there are none"
    try:
        asyncio.run(server.mcp.call_tool("list_workspaces", {}))
    except ToolError:
        pass
    else:
        raise AssertionError(
            "an empty structure through call_tool should raise ToolError"
        )

    # ------------------------------- no structure.json: Orbit has not written it
    env.structure.unlink()
    error = rejected()
    assert str(error).strip(), "the error has to say something"
    assert files(env.inbox) == [] and files(env.trap) == []
print("Tool list_workspaces OK")
