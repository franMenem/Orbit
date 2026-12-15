import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "testkit"))
import orbit_testkit as testkit  # installs the write guard: keep it before product code

import asyncio

from orbit_api import inbox
import server
from server import list_projects, mcp

env = testkit.Env()

with env:
    env.point_mcp(inbox, server)
    raw_issues = inbox.get_all_issues(inbox.EXPORT)
    assert inbox.EXPORT == env.export, (
        "the test must read the fixture, not Orbit's export"
    )

    registered = [t.name for t in asyncio.run(mcp.list_tools())]
    assert "list_projects" in registered, (
        "the @mcp.tool() is missing: the function exists but Claude cannot see it"
    )

    tool = next(t for t in asyncio.run(mcp.list_tools()) if t.name == "list_projects")
    assert not tool.input_schema.get("properties"), "it takes no parameters"

    result = list_projects()
    assert type(result) is list, "it has to return a list, not a set or a tuple"
    assert all(isinstance(p, str) for p in result), "every item has to be a str"

    # The fixture has more than 10 distinct projects, mixed case and duplicates:
    # this catches truncation, a missing dedupe, and a case-insensitive sort.
    all_names = [d["project"] for d in raw_issues]
    assert len(set(all_names)) > 10, "the fixture needs more than 10 distinct projects"
    assert len(all_names) > len(set(all_names)), "the fixture needs duplicate projects"
    assert len({n.lower() for n in all_names}) < len(set(all_names)), (
        "the fixture needs names that differ only in case"
    )

    # Exact comparison: catches duplicates, missing names and wrong order at once.
    expected = sorted(set(all_names))
    assert result == expected, (
        f"expected the distinct projects sorted ascending: {expected}, got {result}"
    )
    assert result != sorted(set(all_names), key=str.lower), (
        "the fixture has to tell a plain sort from a case-insensitive one"
    )
    assert result[0] == "Alpha" and "alpha team" in result and "zeta" in result[-1:], (
        "a plain string sort puts uppercase names before lowercase ones"
    )

    doc = (list_projects.__doc__ or "").lower()
    assert "create_issue" in doc, (
        "the docstring has to say the names are for create_issue"
    )
    assert "read-only" in doc, "the docstring has to say it is read-only"
print("Tool list_projects OK")
