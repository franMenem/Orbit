import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "testkit"))
import orbit_testkit as testkit  # installs the write guard: keep it before product code

import asyncio

from mcp.server.mcpserver.exceptions import ToolError

from orbit_api import inbox
from orbit_api.models import Issue

import server
from server import get_issue, mcp

env = testkit.Env()

with env:
    env.point_mcp(inbox, server)
    raw_issues = inbox.get_all_issues(inbox.EXPORT)
    assert [d["code"] for d in raw_issues] == testkit.FIXTURE_CODES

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
        assert found.workspace == d["workspace"], "the workspace has to come along"
        assert get_issue(d["code"].lower()).code == d["code"], (
            "it must be case-insensitive"
        )
        assert get_issue(d["code"].swapcase()).code == d["code"], (
            "it must be case-insensitive"
        )

    # TST-1 is a prefix of TST-10 and TST-11, which come first in the export:
    # a "startswith" or "contains" lookup returns the wrong issue.
    assert get_issue("TST-1").code == "TST-1"
    assert get_issue("tst-1").code == "TST-1"
    assert get_issue("TST-10").code == "TST-10"
    assert get_issue("TST-11").code == "TST-11"

    # Codes that do NOT exist: prefixes ("TST-"), substrings ("ST-1"), a longer
    # code, an empty one. They catch a "contains" / "starts with" lookup.
    for bad in testkit.UNKNOWN_CODES:
        try:
            get_issue(bad)
            assert False, (
                f"{bad!r} does not exist: it has to raise ToolError, not return"
            )
        except ToolError as e:
            message = str(e)
            assert "does not exist" in message, (
                "the message has to say it was not found"
            )
            assert "list_issues" in message, "the message has to point to list_issues"
            if bad:
                assert bad in message, (
                    "the message has to say which code it did not find"
                )

    assert "- code:" in (get_issue.__doc__ or ""), (
        "the docstring has to explain the code parameter"
    )
print("Tool get_issue OK")
