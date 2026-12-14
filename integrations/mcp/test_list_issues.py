import asyncio

from orbit_api.inbox import EXPORT, get_all_issues
from orbit_api.models import Issue

from server import list_issues, mcp

raw_issues = get_all_issues(EXPORT)
assert raw_issues, "the export is empty: open Orbit so it generates it"
result = list_issues()

registered = [t.name for t in asyncio.run(mcp.list_tools())]
assert "list_issues" in registered, (
    "the @mcp.tool() is missing: the function exists but Claude cannot see it"
)

assert isinstance(result, list)
assert all(isinstance(i, Issue) for i in result), "they have to be Issue, not dicts"
expected = [Issue.model_validate(d) for d in raw_issues]
by_code = lambda i: i.code
assert sorted(result, key=by_code) == sorted(expected, key=by_code), (
    "issues are missing or extra, or they come incomplete"
)

assert mcp.name != "Sumar", "rename the server"
doc = (list_issues.__doc__ or "").lower()
assert "code" in doc and "read-only" in doc, (
    "the docstring has to say what it returns (code) and that it is read-only"
)
print("Tool list_issues OK")
