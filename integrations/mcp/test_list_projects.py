import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "testkit"))
import orbit_testkit as testkit  # installs the write guard: keep it before product code

import asyncio

from mcp.server.mcpserver.exceptions import ToolError

from orbit_api import inbox
import server
from server import list_projects, mcp

env = testkit.Env()


def names_of(structure, workspace_name):
    ws = next(w for w in structure["workspaces"] if w["name"] == workspace_name)
    return sorted(p["name"] for p in ws["projects"])


with env:
    env.point_mcp(inbox, server)
    raw_issues = inbox.get_all_issues(inbox.EXPORT)
    structure = testkit.fixture_structure()
    assert inbox.EXPORT == env.export, (
        "the test must read the fixture, not Orbit's export"
    )
    assert inbox.STRUCTURE == env.structure, (
        "the test must read the fixture structure.json, not Orbit's"
    )

    # ---- registration: one optional parameter, `workspace`
    tools = asyncio.run(mcp.list_tools())
    assert "list_projects" in [t.name for t in tools], (
        "the @mcp.tool() is missing: the function exists but Claude cannot see it"
    )
    tool = next(t for t in tools if t.name == "list_projects")
    props = tool.input_schema.get("properties", {})
    assert list(props) == ["workspace"], f"expected only `workspace`, got {list(props)}"
    assert "workspace" not in tool.input_schema.get("required", []), (
        "`workspace` has to be optional"
    )

    # ---- no workspace: every distinct project name of structure.json, sorted
    result = list_projects()
    assert type(result) is list, "it has to return a list, not a set or a tuple"
    assert all(isinstance(p, str) for p in result), "every item has to be a str"

    all_in_structure = [p["name"] for ws in structure["workspaces"] for p in ws["projects"]]
    expected = sorted({p["name"] for ws in structure["workspaces"] for p in ws["projects"]})
    assert len(expected) > 10, "the fixture needs more than 10 distinct projects"
    assert len(all_in_structure) > len(expected), "the fixture needs duplicates across workspaces"
    assert len({n.lower() for n in expected}) < len(expected), (
        "the fixture needs names that differ only in case"
    )
    assert result == expected, (
        f"expected the distinct projects of structure.json sorted: {expected}, got {result}"
    )
    assert result != sorted(expected, key=str.lower), (
        "the fixture has to tell a plain sort from a case-insensitive one"
    )
    assert result == sorted(result), "a plain string sort puts uppercase before lowercase"

    # Projects with no issues in the export show up (they live only in structure.json).
    issue_names = {d["project"] for d in raw_issues}
    only_structure = set(expected) - issue_names
    assert only_structure, "the fixture needs a project that has no issues"
    assert "Voice Agents" in only_structure
    for name in only_structure:
        assert name in result, f"{name!r} has no issues but it must be listed"

    # A name that lives in several workspaces appears once.
    assert result.count("Roadmap") == 1, "Roadmap exists in 3 workspaces: list it once"

    # ---- workspace filter: case and spaces do not matter; only that workspace
    for arg in ("Side Projects", "  side projects ", "SIDE PROJECTS"):
        got = list_projects(arg)
        assert got == names_of(structure, "Side Projects"), f"{arg!r}: got {got}"
    assert list_projects("kleva") == names_of(structure, "Kleva")
    assert "Orbit" in list_projects("Side Projects") and "Voice Agents" not in list_projects(
        "Side Projects"
    ), "the filter must not leak projects from other workspaces"
    assert list_projects("personal") == names_of(structure, "personal")
    assert list_projects("Empty Space") == [], "a workspace without projects returns []"

    try:
        list_projects("No Such Workspace")
    except ToolError:
        pass
    else:
        raise AssertionError("an unknown workspace has to raise ToolError")

    # ---- structure.json not written yet: nothing to list
    # (done last in this block because it removes the fixture file)

    # ---- through the real MCP call, with and without workspace
    def call(args):
        out = asyncio.run(mcp.call_tool("list_projects", args))
        return out

    def payload(out):
        sc = getattr(out, "structured_content", None)
        if sc is None and isinstance(out, tuple):
            sc = out[1]
        if isinstance(sc, dict) and "result" in sc:
            return sc["result"]
        return sc

    assert payload(call({})) == expected, "call_tool without workspace"
    assert payload(call({"workspace": " side PROJECTS "})) == names_of(
        structure, "Side Projects"
    ), "call_tool with workspace"
    try:
        call({"workspace": "nope"})
    except ToolError:
        pass
    else:
        raise AssertionError("call_tool with an unknown workspace has to raise ToolError")

    # ---- read-only: nothing written anywhere
    assert list(env.inbox.iterdir()) == [], "list_projects must not write to the inbox"
    assert env.trap_entries() == [], "list_projects must not touch the trap folder"

    doc = (list_projects.__doc__ or "").lower()
    assert "create_issue" in doc, (
        "the docstring has to say the names are for create_issue"
    )
    assert "read-only" in doc, "the docstring has to say it is read-only"
    assert "workspace" in doc, "the docstring has to explain the workspace filter"
    assert "as written in orbit" in " ".join(doc.split()) and "case-sensitive" in doc, (
        "the docstring has to say the names are as written in Orbit (case-sensitive)"
    )
    assert "QA" in result and "qa" in result, "'QA' and 'qa' both appear, as written"
    try:
        list_projects(" Nope ")
    except ToolError as error:
        assert str(error) == 'No workspace named "Nope". Use list_workspaces to see them.'
    else:
        raise AssertionError("an unknown workspace has to raise ToolError")

    env.structure.unlink()
    assert list_projects() == [], "no structure.json yet -> []"
print("Tool list_projects OK")
