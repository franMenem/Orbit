"""
server.py: MCP server that exposes Orbit issues to MCP clients (e.g. Claude).

Six tools: list_issues, get_issue, list_projects, create_issue, update_issue,
delete_issue.
Reads come from Orbit's export file; writes leave an order in Orbit's inbox
(see orbit_api/inbox.py), so they are asynchronous.

The tool docstrings are the prompts the model reads: edit them with care.
"""

from typing import Any

from mcp.server import MCPServer
from mcp.server.mcpserver.exceptions import ToolError

from orbit_api import inbox
from orbit_api.models import Issue, IssueUpdate, NewIssue

mcp = MCPServer("Orbit")

# Folder where the tools write their orders. It is a server constant, never a
# tool parameter: the model cannot choose where to write. It is read at call
# time, so tests can point it to a temporary folder.
INBOX_DIR = inbox.INBOX


@mcp.tool()
def list_issues() -> list[Issue]:
    """Return all the issues that exist in Orbit.

    Each issue comes complete: code, title, project, details, status,
    priority, due_date, labels, solution, created_at and updated_at.

    Use it when the user wants to know which issues exist. Also use it
    before updating or deleting an issue: those tools need the exact `code`
    (for example "ORB-7"), so look it up here instead of making it up or
    asking the user for it.

    Read-only: it does not create, update or delete any issue.
    """
    results = []
    for issue in inbox.get_all_issues(inbox.EXPORT):
        results.append(Issue.model_validate(issue))
    return results


@mcp.tool()
def get_issue(code: str) -> Issue:
    """Return one Orbit issue from its code.

    The issue comes complete: code, title, project, details, status,
    priority, due_date, labels, solution, created_at and updated_at.

    Use it when the user asks about one particular issue and you already
    have its code. If you do not have it (for example, they say "the login
    one"), look it up first with list_issues.

    If the code does not exist, it returns an error.

    Read-only: it does not create, update or delete anything.

    - code: the issue code, for example "ORB-7". Case-insensitive.
    """
    issue = inbox.get_issue(inbox.EXPORT, code)
    if issue is None:
        raise ToolError(f"{code} does not exist. Use list_issues to see the codes")
    return Issue.model_validate(issue)


@mcp.tool()
def create_issue(issue: NewIssue) -> dict[str, Any]:
    """Create a new issue in Orbit.

    It is not created instantly: it leaves a request in Orbit's inbox, which
    imports it a few seconds later and only then assigns its code (for
    example "ORB-31"). It returns the request with its id, which is NOT the
    code. Do not make up the code: if you need it, look it up afterwards
    with list_issues.

    Use it when the user wants to create an issue. If they do not say which
    project, pick it with list_projects and pass the name exactly as it is
    listed. If the user's project is not there, ask them.

    Create-only: it does not update or delete any issue.

    - issue: the issue data. Required: title (not empty) and project.
      Optional: details, status, priority (0 to 4), due_date (YYYY-MM-DD),
      solution and labels.
    """
    return inbox.save_new_issue(issue, INBOX_DIR)


@mcp.tool()
def delete_issue(code: str) -> dict[str, Any]:
    """Delete an Orbit issue.

    It is not deleted instantly: it leaves a request in Orbit's inbox, which
    imports it a few seconds later and only then deletes the issue with that
    code. It returns the request with its id (the id is NOT the code).

    Use it when the user wants to delete an issue. Deleting cannot be
    undone: before calling it, confirm with the user by showing them the
    code and the title of the issue. If you do not have the exact code,
    look it up with list_issues; do not make it up.

    If the code does not exist, it returns an error and deletes nothing.

    Delete-only: it does not create or update any issue.

    - code: the issue code, for example "ORB-7". Case-insensitive.
    """
    if inbox.get_issue(inbox.EXPORT, code) is None:
        raise ToolError(f"{code} does not exist. Use list_issues to see the codes")
    return inbox.delete_issue(code, inbox.EXPORT, INBOX_DIR)


@mcp.tool()
def update_issue(code: str, changes: IssueUpdate) -> dict[str, Any]:
    """Update an Orbit issue.

    It is not updated instantly: it leaves a request in Orbit's inbox, which
    imports it a few seconds later and only then updates the issue with that
    code. It returns the request with its id (the id is NOT the code).

    Use it when the user wants to change something in an issue. Before
    calling it, confirm with the user by showing them the code and the title
    of the issue. If you do not have the exact code, look it up with
    list_issues; do not make it up.

    If the code does not exist, it returns an error and updates nothing.
    If you send no changes, it returns an error.

    Update-only: it does not create or delete any issue.

    - code: the issue code, for example "ORB-7". Case-insensitive.
    - changes: only the fields that change (title, project, details,
      status, priority, due_date, solution, labels). The ones you do not
      send stay as they are. To remove the due date, send
      due_date: null.
    """
    # exclude_unset=True: only what the model really sent travels in the order;
    # an explicit due_date: null is kept (it means "clear the date").
    data = changes.model_dump(mode="json", exclude_unset=True)
    if inbox.get_issue(inbox.EXPORT, code) is None:
        raise ToolError(f"{code} does not exist. Use list_issues to see the codes")
    if not data:
        raise ToolError("No changes to make. Send at least one field to update")
    return inbox.update_issue(code, data, inbox.EXPORT, INBOX_DIR)

@mcp.tool()
def list_projects() -> list[str]:
    """Return the names of all the projects that exist in Orbit.

    Each name appears once, sorted alphabetically.

    Use it before create_issue to pick the project: pass the name exactly
    as it appears here. A name that does not match an existing project
    creates a new project by mistake. If the user's project is not in the
    list, ask them instead of guessing.

    Read-only: it does not create, update or delete anything.
    """
    projects = set()
    for issue in inbox.get_all_issues(inbox.EXPORT):
        projects.add(Issue.model_validate(issue).project)
    
    return sorted(projects, reverse=False)

if __name__ == "__main__":
    mcp.run()
