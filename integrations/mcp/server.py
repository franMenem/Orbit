"""
server.py: MCP server that exposes Orbit issues to MCP clients (e.g. Claude).

Fourteen tools: list_issues, get_issue, list_projects, list_workspaces,
create_issue, update_issue, delete_issue, add_comment, create_project,
update_project, delete_project, create_workspace, update_workspace,
delete_workspace.
Reads come from Orbit's export files (issues.json and structure.json); writes
leave an order in Orbit's inbox (see orbit_api/inbox.py), so they are
asynchronous.

The tool docstrings are the prompts the model reads: edit them with care.
"""

from typing import Any

from mcp.server import MCPServer
from mcp.server.mcpserver.exceptions import ToolError

from orbit_api import inbox
from orbit_api.models import Issue, IssueUpdate, NewComment, NewIssue

mcp = MCPServer("Orbit")

# Folder where the tools write their orders. It is a server constant, never a
# tool parameter: the model cannot choose where to write. It is read at call
# time, so tests can point it to a temporary folder.
INBOX_DIR = inbox.INBOX


@mcp.tool()
def list_issues() -> list[Issue]:
    """Return all the issues that exist in Orbit.

    Each issue comes complete: code, title, project, details, status,
    priority, due_date, labels, solution, created_at, updated_at and comments
    (oldest first).

    Use it when the user wants to know which issues exist. Also use it
    before updating, deleting or commenting on an issue: those tools need the exact `code`
    (for example "ORB-7"), so look it up here instead of making it up or
    asking the user for it.

    Read-only: it does not create, update or delete any issue.
    """
    results = []
    for issue in inbox.get_all_issues(inbox.EXPORT):
        results.append(Issue.model_validate(issue))
    return results


@mcp.tool()
def get_issue(
    code: str, workspace: str | None = None, project: str | None = None
) -> Issue:
    """Return one Orbit issue from its code.

    The issue comes complete: code, title, project, details, status,
    priority, due_date, labels, solution, created_at, updated_at and comments
    (oldest first, each with id, full text and created_at).

    Use it when the user asks about one particular issue and you already
    have its code. If you do not have it (for example, they say "the login
    one"), look it up first with list_issues.

    Codes can repeat in different workspaces or projects. If the code is
    ambiguous it returns an error listing the choices: call again with
    workspace (and project if needed). It also fails if no issue matches.

    Read-only: it does not create, update or delete anything.

    - code: the issue code, for example "ORB-7". Case-insensitive.
    - workspace, project: optional, to say which issue when codes repeat.
      Case-insensitive.
    """
    try:
        issue = inbox.find_issue(inbox.EXPORT, code, workspace, project)
    except inbox.AmbiguousCode as error:
        raise ToolError(str(error))
    if issue is None:
        raise not_found(code, workspace, project)
    return Issue.model_validate(issue)


def not_found(code: str, workspace: str | None, project: str | None) -> ToolError:
    """The error of the tools that take a code when no issue matches."""
    where = "".join(
        f' in {kind} "{name.strip()}"'
        for kind, name in (("workspace", workspace), ("project", project))
        if name and name.strip()
    )
    return ToolError(f"{code} does not exist{where}. Use list_issues to see the codes")


@mcp.tool()
def create_issue(issue: NewIssue) -> dict[str, Any]:
    """Create a new issue in Orbit.

    It is not created instantly: it leaves a request in Orbit's inbox, which
    imports it a few seconds later and only then assigns its code (for
    example "ORB-31"). It returns the request with its id, which is NOT the
    code. Do not make up the code: if you need it, look it up afterwards
    with list_issues.

    Use it when the user wants to create an issue. Every issue goes in a
    project, and every project lives in a workspace: the same project name
    can exist in two workspaces, so both are required. If the user did not
    say which workspace or project, look them up with list_workspaces and
    list_projects and ask instead of guessing. If the project does not
    exist, offer to create it with create_project first.

    Create-only: it does not update or delete any issue.

    - issue: the issue data. Required: title (not empty), project and
      workspace. Optional: details, status, priority (0 to 4), due_date
      (YYYY-MM-DD), solution and labels.

    Fails with an error, without creating anything, if the workspace does
    not exist or has no project with that name.
    """
    workspace, project = find_project(issue.workspace, issue.project)
    issue.workspace = workspace
    issue.project = project

    return inbox.save_new_issue(issue, INBOX_DIR)


@mcp.tool()
def delete_issue(
    code: str, workspace: str | None = None, project: str | None = None
) -> dict[str, Any]:
    """Delete an Orbit issue.

    It is not deleted instantly: it leaves a request in Orbit's inbox, which
    imports it a few seconds later and only then deletes the issue. It returns
    the request with its id (the id is NOT the code).

    Use it when the user wants to delete an issue. Deleting cannot be
    undone: before calling it, confirm with the user by showing them the
    code and the title of the issue, plus its workspace and project if the
    code repeats. If you do not have the exact code, look it up with
    list_issues; do not make it up.

    Codes can repeat in different workspaces or projects: pass workspace (and
    project) when you know them. If the tool says the code is ambiguous,
    nothing was deleted: ask the user which issue they mean and call again
    with its workspace (and project). If none of the choices is that issue,
    tell them to delete it from Orbit.

    When the code repeats, right after moving the issue or renaming its
    project or workspace, wait until get_issue shows the change before calling
    this: otherwise Orbit rejects the request and nothing is deleted.

    It returns an error and deletes nothing if no issue matches or the code is
    ambiguous.

    Delete-only: it does not create or update any issue.

    - code: the issue code, for example "ORB-7". Case-insensitive.
    - workspace, project: optional, the issue's workspace and project.
      Case-insensitive.
    """
    try:
        order = inbox.delete_issue(code, inbox.EXPORT, INBOX_DIR, workspace, project)
    except inbox.AmbiguousCode as error:
        raise ToolError(str(error))
    if order is None:
        raise not_found(code, workspace, project)
    return order


@mcp.tool()
def update_issue(
    code: str,
    changes: IssueUpdate,
    workspace: str | None = None,
    project: str | None = None,
) -> dict[str, Any]:
    """Update an Orbit issue.

    It is not updated instantly: it leaves a request in Orbit's inbox, which
    imports it a few seconds later and only then updates the issue. It returns
    the request with its id (the id is NOT the code).

    Use it when the user wants to change something in an issue. Before
    calling it, confirm with the user by showing them the code and the title
    of the issue, plus its workspace and project if the code repeats. If you
    do not have the exact code, look it up with list_issues; do not make it
    up.

    Codes can repeat in different workspaces or projects: pass workspace (and
    project) when you know them. If the tool says the code is ambiguous,
    nothing was updated: ask the user which issue they mean and call again
    with its workspace (and project). If none of the choices is that issue,
    tell them to update it from Orbit.

    The workspace and project arguments say WHICH issue it is, where it is
    now. The ones inside changes say where to move it. Do not mix them up.

    When the code repeats, right after moving the issue or renaming its
    project or workspace, wait until get_issue shows the change before
    updating it again: otherwise Orbit rejects the request and nothing
    changes.

    It returns an error and updates nothing if no issue matches, the code is
    ambiguous, or you send no changes.

    Update-only: it does not create or delete any issue.

    - code: the issue code, for example "ORB-7". Case-insensitive.
    - changes: only the fields that change (title, project, workspace,
      details, status, priority, due_date, solution, labels). The ones you
      do not send stay as they are: leave them out, do not send null. The
      only field that accepts null is due_date, to remove the date
      (due_date: null). A null in any other field (except project and
      workspace, which count as "not sent") returns an error and updates
      nothing. The title cannot be empty or only spaces.
    - workspace, project: optional, the issue's current workspace and project.
      Case-insensitive.

    To move the issue to another project, send project AND workspace inside
    changes (the same project name can exist in several workspaces); look
    them up with list_workspaces and list_projects. Sending only one of the
    two, or a project that does not exist in that workspace, returns an
    error and updates nothing.
    """
    # exclude_unset=True: only what the model really sent travels in the order;
    # an explicit due_date: null is kept (it means "clear the date").
    data = changes.model_dump(mode="json", exclude_unset=True)
    # Which issue first: an ambiguous code is refused before anything else.
    try:
        if inbox.find_issue(inbox.EXPORT, code, workspace, project) is None:
            raise not_found(code, workspace, project)
    except inbox.AmbiguousCode as error:
        raise ToolError(str(error))
    # A null project/workspace in changes is the same as not sending it.
    for key in ("project", "workspace"):
        if key in data and data[key] is None:
            del data[key]
    # Only due_date may be null (it clears the date). For any other field a
    # null would travel to Orbit as "set it to nothing": reject it.
    for key, value in data.items():
        if value is None and key != "due_date":
            raise ToolError(
                f'"{key}" cannot be null. Leave it out to keep it as it is'
            )
    if not data:
        raise ToolError("No changes to make. Send at least one field to update")
    if ("project" in data) != ("workspace" in data):
        raise ToolError("Project or workspace are missing")
    if "project" in data:
        data["workspace"], data["project"] = find_project(
            data["workspace"], data["project"]
        )

    # Orbit may have rewritten the export since the check above.
    try:
        order = inbox.update_issue(
            code, data, inbox.EXPORT, INBOX_DIR, workspace, project
        )
    except inbox.AmbiguousCode as error:
        raise ToolError(str(error))
    if order is None:
        raise not_found(code, workspace, project)
    return order


@mcp.tool()
def add_comment(
    code: str, text: str, workspace: str | None = None, project: str | None = None
) -> dict[str, Any]:
    """Add a comment to an Orbit issue.

    It is asynchronous: this leaves an order in Orbit's inbox and Orbit adds
    the comment within seconds (or the next time it is opened). The returned
    dict is that order with its "id" (NOT the issue code). Do not call it
    again because get_issue does not show the comment yet: that would add it
    twice. Right after moving the issue or renaming its project, wait until
    get_issue shows the change before commenting.

    If you do not have the exact code, look it up with list_issues. Codes can
    repeat in different workspaces or projects: pass workspace (and project)
    when you know them, and if the tool says the code is ambiguous, ask the
    user which issue they mean.

    Client notes: a comment starting with `[client]` is text meant for the
    client. Anything meant for the client must start with that mark; a comment
    without it is internal. A client note:
    - is in English, 2 to 4 sentences: what happened and the real current
      state, without promising work that has not started;
    - has no technical IDs, internal data or names of other clients;
    - has no email addresses and none of these words, singular or plural:
      password / passwd / pwd, passcode, passphrase, token, secret, bearer,
      credential, API key or private key. A safety filter would hide the whole
      issue from the client sync.
    The most recent `[client]` comment is the one that counts.

    Comments cannot be edited or deleted with these tools: to correct a client
    note add a newer one, to withdraw it add `[client]` with no other text.

    It returns an error and adds nothing if the text is blank or has a null
    character, no issue matches, the code is ambiguous, or a deletion of that
    code is still pending (try again once Orbit has applied it).

    - code: the issue code, for example "ORB-7". Case-insensitive.
    - text: the comment. Surrounding whitespace is removed.
    - workspace, project: optional, the issue's workspace and project.
      Case-insensitive.
    """
    try:
        comment = NewComment(text=text)
    except ValueError:
        if "\x00" in text:
            raise ToolError("The comment has a null character (\\x00). Remove it")
        raise ToolError("The comment is empty. Ask the user what it should say")
    try:
        order = inbox.add_comment(
            code, comment.text, inbox.EXPORT, INBOX_DIR, workspace, project
        )
    except (inbox.AmbiguousCode, inbox.PendingDelete) as error:
        raise ToolError(str(error))
    if order is None:
        raise not_found(code, workspace, project)
    return order


@mcp.tool()
def list_projects(workspace: str | None = None) -> list[str]:
    """Return the names of the projects that exist in Orbit.

    - workspace: optional. If given, only the projects of that workspace
      (use list_workspaces to see them). If not, the projects of every
      workspace.

    Each name appears once, as written in Orbit (case-sensitive: "QA" and
    "qa" are different names, so both may appear), sorted alphabetically.
    Projects with no issues are included.

    Use it before create_issue, update_issue, update_project or
    delete_project to pick the project, and pass the name exactly as it
    appears here. The same project name can exist in several workspaces,
    and those tools also need the workspace: list one workspace at a time
    to know where each project lives. If the user's project is not in the
    list, ask them (or offer create_project) instead of guessing.

    Read-only: it does not create, update or delete anything.
    """
    # Read from structure.json, not from the issues: a project with no
    # issues yet has to show up too.
    if workspace is not None:
        workspaces = [find_workspace(workspace)]
    else:
        workspaces = inbox.get_structure(inbox.STRUCTURE)["workspaces"]

    projects = set()
    for ws in workspaces:
        for project in ws["projects"]:
            projects.add(project["name"])

    return sorted(projects)


@mcp.tool()
def create_project(name: str, workspace: str, details: str = "") -> dict[str, Any]:
    """Create a new project inside an existing Orbit workspace.

    It is asynchronous: this leaves an order in Orbit's inbox and Orbit
    applies it within seconds (or the next time it is opened). The returned
    dict is that order with its "id", which becomes the project's id. It is
    not an issue code.

    - name: name of the new project. It cannot be empty. Project names are
      unique within a workspace (case-insensitive), but the same name can
      exist in another workspace.
    - workspace: name of an existing workspace. Use list_workspaces to see
      them. If the user did not say which workspace, ask them instead of
      guessing. This tool never creates workspaces.
    - details: optional description of the project.

    New issues in this project get codes from the first three letters of
    its name (for example "Orbit Web" -> "ORB-1").

    Fails with an error if the name is empty, the workspace does not exist,
    or that workspace already has a project with this name.
    """
    if not name.strip():
        raise ToolError("The name is empty. Ask again for a name")
    structure = inbox.get_structure(inbox.STRUCTURE)
    for w in structure["workspaces"]:
        if w["name"].strip().lower() == workspace.strip().lower():
            for project in w["projects"]:
                if project["name"].strip().lower() == name.strip().lower():
                    raise ToolError(
                        f'Workspace "{w["name"]}" already has a project named '
                        f'"{project["name"]}". Choose another name.'
                    )
            order = {
                "action": "create_project",
                "name": name.strip(),
                "workspace": w["name"],
                "details": details,
            }
            return inbox.write_to_inbox(order, INBOX_DIR)
    raise ToolError(
        f'No workspace named "{workspace.strip()}". Use list_workspaces to see them.'
    )


@mcp.tool()
def list_workspaces() -> list[str]:
    """Return the names of all Orbit workspaces, in Orbit's order.

    Use it before create_project to pick the workspace, and pass the name
    exactly as it comes here. When the user names a workspace that is not in
    this list, tell them which ones exist instead of guessing.

    Fails with an error if Orbit has no workspaces yet (or has not been
    opened, so it has not written its snapshot).

    Read-only: it does not create, rename or delete anything.
    """
    results = []
    structure = inbox.get_structure(inbox.STRUCTURE)
    for ws in structure["workspaces"]:
        results.append(ws["name"])

    if not results:
        raise ToolError("There are no workspaces")

    return results


def find_project(workspace: str, project: str) -> tuple[str, str]:
    """Return (workspace, project) with their exact names in Orbit.

    Not a tool: create_issue and update_issue use it to check that the
    project exists in that workspace before leaving an order. Names are
    compared trimmed and case-insensitive. Raises ToolError if the workspace
    does not exist or does not have that project.
    """
    structure = inbox.get_structure(inbox.STRUCTURE)
    for ws in structure["workspaces"]:
        if ws["name"].lower().strip() == workspace.lower().strip():
            for pjt in ws["projects"]:
                if pjt["name"].lower().strip() == project.lower().strip():
                    return ws["name"], pjt["name"]
            raise ToolError(
                f'Workspace "{ws["name"]}" has no project named "{project.strip()}". '
                "Use list_projects to see them, or create_project to create it."
            )
    raise ToolError(
        f'No workspace named "{workspace.strip()}". Use list_workspaces to see them.'
    )


@mcp.tool()
def delete_project(project: str, workspace: str) -> dict[str, Any]:
    """Delete a project from Orbit, together with ALL of its issues.

    This cannot be undone: the project and every issue in it disappear.
    Before calling it, confirm with the user: show them the project, its
    workspace and how many issues it has (list_issues shows the issues of
    each project), and only call it after they say yes.

    It is asynchronous: this leaves an order in Orbit's inbox and Orbit
    applies it within seconds (or the next time it is opened). The returned
    dict is that order with its "id".

    - project: name of the project, as list_projects shows it.
    - workspace: name of its workspace (the same project name can exist in
      several workspaces). Use list_workspaces to see them.

    Fails with an error, without deleting anything, if the workspace does
    not exist or has no project with that name.
    """
    ws, pj = find_project(workspace, project)
    order = {"action": "delete_project", "workspace": ws, "project": pj}
    return inbox.write_to_inbox(order, INBOX_DIR)


@mcp.tool()
def update_project(
    project: str,
    workspace: str,
    name: str | None = None,
    details: str | None = None,
    move_to_workspace: str | None = None,
) -> dict[str, Any]:
    """Rename a project, change its description or move it to another workspace.

    It is asynchronous: this leaves an order in Orbit's inbox and Orbit
    applies it within seconds (or the next time it is opened). The returned
    dict is that order with its "id".

    - project: current name of the project, as list_projects shows it.
    - workspace: workspace where the project is now (the same project name
      can exist in several workspaces). Use list_workspaces to see them.
    - name: new name. Send it only to rename. It cannot be empty.
    - details: new description. Send "" to clear it.
    - move_to_workspace: name of the workspace to move the project to, with
      all its issues. Send it only to move.

    Send at least one of name, details or move_to_workspace (a workspace
    other than the current one: moving to the same one is "nothing to
    change"). Renaming does
    not change the codes of existing issues; only new issues use the new
    name's first three letters. Before moving or renaming, confirm with the
    user.

    Fails with an error, without changing anything, if the project or a
    workspace does not exist, the new name is empty, or the workspace where
    the project ends up already has another project with that name.
    """
    ws, pjt = find_project(workspace, project)
    final_name = pjt
    final_ws = find_workspace(ws)
    if name is None and details is None and move_to_workspace is None:
        raise ToolError("There is nothing to change")
    if move_to_workspace is not None:
        final_ws = find_workspace(move_to_workspace)
    if name is not None:
        final_name = name.strip()
        if not final_name:
            raise ToolError("The new name is empty. Ask the user for a name")
    # Moving to the workspace it is already in is not a move.
    moving = final_ws["name"] != ws
    if name is None and details is None and not moving:
        raise ToolError("There is nothing to change")
    for pjts in final_ws["projects"]:
        # The project itself is not a duplicate (e.g. only changing details,
        # or only changing the case of its name), unless it is being moved.
        if pjts["name"] == pjt and not moving:
            continue
        if pjts["name"].lower().strip() == final_name.lower():
            raise ToolError(
                f'Workspace "{final_ws["name"]}" already has a project named '
                f'"{pjts["name"]}". Choose another name.'
            )

    order = {
        "action": "update_project",
        "project": pjt,
        "workspace": ws,
        "name": final_name if name is not None else None,
        "details": details,
        "move_to_workspace": final_ws["name"] if moving else None,
    }
    return inbox.write_to_inbox(
        {k: v for k, v in order.items() if v is not None}, INBOX_DIR
    )


def find_workspace(workspace: str) -> dict[str, Any]:
    structure = inbox.get_structure(inbox.STRUCTURE)
    for ws in structure["workspaces"]:
        if ws["name"].lower().strip() == workspace.strip().lower():
            return ws
    raise ToolError(
        f'No workspace named "{workspace.strip()}". Use list_workspaces to see them.'
    )


@mcp.tool()
def create_workspace(name: str, details: str = "") -> dict[str, Any]:
    """Create a new, empty workspace in Orbit.

    A workspace groups projects (and their issues and labels). Use it only
    when the user asks for a new workspace; to add a project to an existing
    one, use create_project instead.

    It is asynchronous: this leaves an order in Orbit's inbox and Orbit
    applies it within seconds (or the next time it is opened). The returned
    dict is that order with its "id", which becomes the workspace's id.

    - name: name of the new workspace. It cannot be empty, and no other
      workspace can have the same name (case-insensitive).
    - details: optional description.

    Fails with an error, without creating anything, if the name is empty or
    already used.
    """
    if not name.strip():
        raise ToolError("Ask the user for a name")
    structure = inbox.get_structure(inbox.STRUCTURE)
    for ws in structure["workspaces"]:
        if ws["name"].lower().strip() == name.lower().strip():
            raise ToolError(f"The workspace {name} already exists")
    order = {"action": "create_workspace", "name": name.strip(), "details": details}
    return inbox.write_to_inbox(order, INBOX_DIR)

@mcp.tool()
def update_workspace(workspace: str, name: str | None = None, details: str | None = None) -> dict[str, Any]:
    """Rename a workspace or change its description.

    It is asynchronous: this leaves an order in Orbit's inbox and Orbit
    applies it within seconds (or the next time it is opened). The returned
    dict is that order with its "id".

    - workspace: current name of the workspace. Use list_workspaces to see
      them.
    - name: new name. Send it only to rename. It cannot be empty, and no
      other workspace can already have it (case-insensitive).
    - details: new description. Send "" to clear it.

    Send at least one of name or details. Before renaming, confirm with the
    user.

    Fails with an error, without changing anything, if the workspace does
    not exist, there is nothing to change, or the new name is empty or used
    by another workspace.
    """
    # Not "not name": an empty string is a change to validate, not "nothing".
    if name is None and details is None:
        raise ToolError("There is nothing to change. Send name or details")
    ws = find_workspace(workspace)

    final_name = None
    if name is not None:
        final_name = name.strip()
        if not final_name:
            raise ToolError("The new name is empty. Ask the user for a name")
        structure = inbox.get_structure(inbox.STRUCTURE)
        for other in structure["workspaces"]:
            if other["name"] == ws["name"]:
                continue  # the workspace itself (e.g. only changing case)
            if other["name"].lower().strip() == final_name.lower():
                raise ToolError(
                    f'A workspace named "{other["name"]}" already exists. '
                    "Choose another name."
                )

    order = {
        "action": "update_workspace",
        "workspace": ws["name"],
        "name": final_name,
        "details": details,
    }
    return inbox.write_to_inbox(
        {k: v for k, v in order.items() if v is not None}, INBOX_DIR
    )

@mcp.tool()
def delete_workspace(workspace: str, force: bool = False) -> dict[str, Any]:
    """Delete a workspace from Orbit, with ALL its projects, issues and labels.

    This cannot be undone. Before calling it, confirm with the user: show
    them the workspace and its projects (list_projects) and only call it
    after they say yes.

    It is asynchronous: this leaves an order in Orbit's inbox and Orbit
    applies it within seconds (or the next time it is opened). The returned
    dict is that order with its "id".

    - workspace: name of the workspace. Use list_workspaces to see them.
    - force: must be true to delete a workspace that still has projects.
      Send it only after the user confirmed they want to lose them.

    Fails with an error, without deleting anything, if the workspace does
    not exist, it is the last workspace (Orbit always keeps one), or it has
    projects and force is not true.
    """
    ws = find_workspace(workspace)
    structure = inbox.get_structure(inbox.STRUCTURE)
    if len(structure["workspaces"]) == 1:
        raise ToolError(
            f'"{ws["name"]}" is the last workspace and Orbit always keeps one. '
            "Create another workspace first if the user wants to replace it."
        )
    if ws["projects"] and not force:
        names = ", ".join(p["name"] for p in ws["projects"])
        raise ToolError(
            f'Workspace "{ws["name"]}" still has {len(ws["projects"])} '
            f"project(s): {names}. Deleting it also deletes them and all their "
            "issues. Confirm with the user, then call again with force=true."
        )
    order = {"action": "delete_workspace", "workspace": ws["name"], "force": force}
    return inbox.write_to_inbox(order, INBOX_DIR)

if __name__ == "__main__":
    mcp.run()
