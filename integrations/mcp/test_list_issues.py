import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "testkit"))
import orbit_testkit as testkit  # installs the write guard: keep it before product code

import asyncio

from orbit_api import inbox
from orbit_api.inbox import get_all_issues
from orbit_api.models import Issue

import server
from server import list_issues, mcp

env = testkit.Env()

with env:
    env.point_mcp(inbox, server)
    raw_issues = get_all_issues(env.export)
    assert len(raw_issues) == len(testkit.FIXTURE_ISSUES)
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
    assert len(result) == len(expected), "duplicates or missing issues"
    assert [i.code for i in result] == [d["code"] for d in raw_issues], (
        "list_issues has to keep the order of Orbit's export"
    )
    assert [i.code for i in result] != sorted(i.code for i in result), (
        "the fixture has to tell the export order from a sorted one"
    )
    assert {i.code: i.workspace for i in result} == {
        d["code"]: d["workspace"] for d in raw_issues
    }, "every issue has to come with its workspace"
    assert sorted(i.code for i in result) == sorted(testkit.FIXTURE_CODES)

    assert mcp.name != "Sumar", "rename the server"
    doc = (list_issues.__doc__ or "").lower()
    assert "code" in doc and "read-only" in doc, (
        "the docstring has to say what it returns (code) and that it is read-only"
    )
print("Tool list_issues OK")
