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
        server.create_project(*args, **kwargs)
    except ToolError as error:
        return error
    raise AssertionError(f"create_project{args} should have raised ToolError")


assert server.INBOX_DIR == REAL_INBOX, (
    "in the server, INBOX_DIR has to be the real inbox"
)

tool = next(
    (t for t in asyncio.run(server.mcp.list_tools()) if t.name == "create_project"),
    None,
)
assert tool is not None, "the @mcp.tool() is missing on create_project"
assert set(tool.input_schema["properties"]) == {"name", "workspace", "details"}, (
    "Claude should only see name, workspace and details: no folders or paths"
)
assert set(tool.input_schema["required"]) == {"name", "workspace"}, (
    "details has to be optional"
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
    assert workspaces["personal"] != [] and "Voice Agents" in workspaces["Kleva"]
    assert "Voice Agents" not in workspaces["personal"], (
        "the fixture needs a name that exists in Kleva only"
    )
    assert "Roadmap" in workspaces["Kleva"] and "Roadmap" in workspaces["personal"], (
        "the fixture needs the same project name in two workspaces"
    )

    # ------------------------------------------------------------ happy path
    with testkit.record_writes() as events:
        result = server.create_project("  Fresh Idea  ", "  kLEVA ", "some details")
    assert not files(env.trap), (
        "the tool wrote to inbox.INBOX: it has to use INBOX_DIR (otherwise the tests write to the real inbox)"
    )
    written = list(tmp.glob("*.json"))
    assert len(written) == 1, (
        f"it should have left ONE order in the inbox, it left {len(written)}"
    )
    assert files(tmp) == [written[0].name], "no .tmp or other file may be left behind"
    order = json.loads(written[0].read_text(encoding="utf-8"))
    assert set(order) == {"action", "name", "workspace", "details", "id"}, (
        f"unexpected keys in the order: {sorted(order)}"
    )
    assert order["action"] == "create_project"
    assert order["name"] == "Fresh Idea", "the name has to travel stripped"
    assert order["workspace"] == "Kleva", (
        "the workspace has to travel with Orbit's exact name, not the user's casing/spaces"
    )
    assert order["details"] == "some details"
    assert order["id"] == written[0].stem, "the file has to be named <id>.json"
    assert result == order, "the tool has to return the order it wrote, with its id"
    final = str(written[0].resolve()).casefold()
    assert any(final in paths for op, paths in events), (
        "the order was not written via the guard"
    )

    # details is optional and defaults to an empty string
    clear(tmp)
    result = server.create_project("No Details", "personal")
    (order,) = orders(tmp)
    assert order["details"] == "" and order["workspace"] == "personal"
    assert result == order
    clear(tmp)

    # A workspace name with an inner space, called in another case.
    result = server.create_project("Blog", "side projects")
    assert result["workspace"] == "Side Projects"
    clear(tmp)

    # A workspace with no projects accepts its first project.
    result = server.create_project("First", "empty space")
    assert result["workspace"] == "Empty Space" and result["name"] == "First"
    assert len(orders(tmp)) == 1
    clear(tmp)

    # The name exists only in ANOTHER workspace: it is allowed (unique per workspace).
    result = server.create_project("Voice Agents", "personal")
    assert result["name"] == "Voice Agents" and result["workspace"] == "personal", (
        "a name that exists only in another workspace has to be allowed"
    )
    assert len(orders(tmp)) == 1
    clear(tmp)
    # Same, for a name that differs only in case from one in another workspace.
    result = server.create_project("QA", "Side Projects")
    assert result["workspace"] == "Side Projects"
    clear(tmp)

    # The name is stored as given inside (only the ends are stripped).
    result = server.create_project("\t Two  Words \n", "Kleva")
    assert result["name"] == "Two  Words"
    clear(tmp)

    # --------------------------------------------------------- rejections
    bad_calls = {
        "duplicate, same case": ("Voice Agents", "Kleva"),
        "duplicate, other case": ("voice agents", "Kleva"),
        "duplicate, upper case": ("VOICE AGENTS", "Kleva"),
        "duplicate with spaces": ("  Voice Agents  ", "Kleva"),
        "duplicate, workspace in other case": ("QA", "KLEVA"),
        "duplicate where the project is lower case": ("QA", "  Personal "),
        "duplicate in a shared name": ("roadmap", "Side Projects"),
        "empty name": ("", "Kleva"),
        "blank name": ("   ", "Kleva"),
        "whitespace-only name": ("\t\n ", "Kleva"),
        "empty name, unknown workspace": ("", "Nope"),
        "unknown workspace": ("Brand New", "Nope"),
        "empty workspace": ("Brand New", ""),
        "blank workspace": ("Brand New", "   "),
        "workspace is a prefix of a real one": ("Brand New", "Kle"),
        "workspace is a project name": ("Brand New", "Orbit"),
    }
    for label, (name, workspace) in bad_calls.items():
        error = rejected(name, workspace, "d")
        assert str(error).strip(), f"{label}: the error has to say something"
        assert files(tmp) == [], f"{label}: a rejected call must not write anything"
        assert files(env.trap) == []

    # The message helps the model fix the call.
    assert "empty" in str(rejected("  ", "Kleva")).lower()
    assert "Nope" in str(rejected("X", "Nope")), "the error should name the workspace"
    dup = str(rejected("roadmap", "Kleva"))
    assert dup == 'Workspace "Kleva" already has a project named "Roadmap". Choose another name.', (
        f"the duplicate error should name the workspace and the existing project: {dup}"
    )
    assert "Voice Agents" not in dup, "the duplicate error must not dump the projects list"

    # A rejection never alters structure.json (read-only).
    assert json.loads(env.structure.read_text(encoding="utf-8")) == structure

    # --------------------------------------------- through the MCP SDK (JSON)
    asyncio.run(
        server.mcp.call_tool(
            "create_project",
            {"name": " Via SDK ", "workspace": "kleva", "details": "x"},
        )
    )
    (order,) = orders(tmp)
    assert order["name"] == "Via SDK" and order["workspace"] == "Kleva"
    assert order["action"] == "create_project" and order["details"] == "x"
    clear(tmp)

    try:
        asyncio.run(
            server.mcp.call_tool(
                "create_project", {"name": "roadmap", "workspace": "kleva"}
            )
        )
    except ToolError:
        pass
    else:
        raise AssertionError(
            "a duplicate through call_tool should have raised ToolError"
        )
    assert files(tmp) == [], "the duplicate through call_tool must not write anything"

    # ------------------------------- no structure.json: Orbit has not written it
    env.structure.unlink()
    for workspace in ("Kleva", "personal", ""):
        rejected("Anything", workspace)
        assert files(tmp) == [], "with no structure.json nothing can be written"
    assert files(env.trap) == []

with env:
    env.point_mcp(inbox, server)
    tmp = env.inbox
    # ------------------------- loopholes found by the review: new names, details
    env.structure.write_text(
        json.dumps(testkit.fixture_structure()), encoding="utf-8"
    )
    clear(tmp)
    structure = testkit.fixture_structure()
    # a new name that is a prefix / substring / superstring of an existing one is free
    for new in ("Voice", "Agents", "ice Ag", "Voice Agents 2", "Alph", "Road", "Q"):
        order = server.create_project(new, "Kleva")
        assert (order["name"], order["workspace"]) == (new, "Kleva"), new
        assert orders(tmp) == [order]
        clear(tmp)
    # a duplicate of the LAST project of the largest workspace is rejected
    largest = max(len(w["projects"]) for w in structure["workspaces"])
    for w in structure["workspaces"]:
        if len(w["projects"]) != largest:
            continue
        last = w["projects"][-1]["name"]
        for variant in (last, last.upper(), f"  {last.title()} "):
            rejected(variant, w["name"])
            assert files(tmp) == [], f"{variant!r} in {w['name']}: nothing written"
    # details travel exactly as sent (no strip, no normalisation)
    for details in ("  padded  ", "\n\nline1\nline2\n", "\t", " "):
        order = server.create_project("Detailed", "Kleva", details)
        assert order["details"] == details, f"details {details!r} changed"
        assert orders(tmp) == [order]
        clear(tmp)
    # error texts for an unknown workspace
    assert str(rejected(" X ", " Nope ")) == (
        'No workspace named "Nope". Use list_workspaces to see them.'
    )
    assert files(tmp) == []

print("Tool create_project OK")
