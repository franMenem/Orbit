import asyncio

from mcp.server.mcpserver.exceptions import ToolError

from orbit_api.inbox import EXPORT, get_all_issues
from orbit_api.models import Issue
from server import get_issue, mcp

raw_issues = get_all_issues(EXPORT)
assert raw_issues, "the export is empty: open Orbit so it generates it"

registered = [t.name for t in asyncio.run(mcp.list_tools())]
assert "get_issue" in registered, (
    "the @mcp.tool() is missing: the function exists but Claude cannot see it"
)

# All the issues, not just one: so "always return the first / the last" fails.
for d in raw_issues:
    found = get_issue(d["code"])
    assert isinstance(found, Issue), "it has to return an Issue, not a dict"
    assert found == Issue.model_validate(d), (
        f"{d['code']}: it returned another issue or an incomplete one"
    )
    assert get_issue(d["code"].lower()).code == d["code"], "it must be case-insensitive"
    assert get_issue(d["code"].swapcase()).code == d["code"], (
        "it must be case-insensitive"
    )

# Codes that do NOT exist. The truncated ones ("ORB-" from "ORB-1") catch a
# "contains" or "starts with" lookup instead of an "is equal to" one.
for bad in ("", raw_issues[0]["code"][:-1], raw_issues[-1]["code"][:-1], "ZZZ-12345"):
    try:
        get_issue(bad)
        assert False, f"{bad!r} does not exist: it has to raise ToolError, not return"
    except ToolError as e:
        assert bad in str(e), "the message has to say which code it did not find"
        assert "list_issues" in str(e), "the message has to point to list_issues"

assert "- code:" in (get_issue.__doc__ or ""), (
    "the docstring has to explain the code parameter"
)
print("Tool get_issue OK")
