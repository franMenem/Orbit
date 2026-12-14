import asyncio

from orbit_api import inbox
from server import list_projects, mcp

raw_issues = inbox.get_all_issues(inbox.EXPORT)
assert raw_issues, "the export is empty: open Orbit so it generates it"

registered = [t.name for t in asyncio.run(mcp.list_tools())]
assert "list_projects" in registered, (
    "the @mcp.tool() is missing: the function exists but Claude cannot see it"
)

tool = next(t for t in asyncio.run(mcp.list_tools()) if t.name == "list_projects")
assert not tool.input_schema.get("properties"), "it takes no parameters"

result = list_projects()
assert type(result) is list, "it has to return a list, not a set or a tuple"
assert all(isinstance(p, str) for p in result), "every item has to be a str"

# Exact comparison: catches duplicates, missing names and wrong order at once.
expected = sorted({d["project"] for d in raw_issues})
assert result == expected, (
    f"expected the distinct projects sorted ascending: {expected}, got {result}"
)

doc = (list_projects.__doc__ or "").lower()
assert "create_issue" in doc, "the docstring has to say the names are for create_issue"
assert "read-only" in doc, "the docstring has to say it is read-only"
print("Tool list_projects OK")
