"""
main.py: the HTTP API (FastAPI) to create and manage Orbit issues.

Only HTTP things live here: routes, status codes and errors (HTTPException).
Everything related to files is in inbox.py.

How it connects with Orbit (details in inbox.py):

    client (curl / Claude) ─► this API ─► Inbox/*.json ─► Orbit applies them
                                  ▲
                                  └──────── Export/issues.json ◄─ Orbit

  - To create, update, delete or comment, the API leaves an order in the
    inbox (INBOX). Orbit applies it later, which is why PATCH, DELETE and the
    comment POST answer 202.
  - To read issues, the API reads the snapshot Orbit writes (EXPORT).

The endpoints read INBOX and EXPORT from this module and pass them to the
functions in inbox.py. Tests replace `main.INBOX` / `main.EXPORT` with
temporary folders so they never write to the real inbox.
"""

from fastapi import FastAPI, HTTPException, status
from fastapi.middleware.trustedhost import TrustedHostMiddleware

from .inbox import (
    EXPORT,
    INBOX,
    AmbiguousCode,
    PendingDelete,
    add_comment,
    find_issue,
    delete_issue,
    get_all_issues,
    get_pending_orders,
    save_new_issue,
    update_issue,
)
from .models import IssueUpdate, NewComment, NewIssue

app = FastAPI()
# The API has no authentication: answer only requests addressed to this machine,
# so a web page cannot reach it by pointing its own host name at 127.0.0.1
# (DNS rebinding). Any other Host gets a 400 before reaching a route.
app.add_middleware(TrustedHostMiddleware, allowed_hosts=["127.0.0.1", "localhost"])


def _with_comments(issue):
    """An export written by an older Orbit has no `comments` key: the HTTP API
    always answers with the list, empty in that case."""
    return {**issue, "comments": issue.get("comments", [])}


def _conflict(error):
    """409 for a code that matches several issues, with the possible choices."""
    return HTTPException(
        status_code=status.HTTP_409_CONFLICT,
        detail={"message": str(error), "options": error.options},
    )


@app.post("/issues", status_code=status.HTTP_201_CREATED)
async def create_issue(issue: NewIssue):
    """Create a new issue: leave the order in the inbox for Orbit to import.

    Body: NewIssue (FastAPI validates it by itself; an invalid one answers 422).
    Answers 201 with the issue and its "id".
    """
    return save_new_issue(issue, INBOX)


@app.get("/issues")
async def get_issues():
    """Return all the issues Orbit has (according to its latest export).

    Answers 200 with a list; empty if the export does not exist yet.
    """
    return [_with_comments(issue) for issue in get_all_issues(EXPORT)]


# This route has to be declared BEFORE "/issues/{code}": FastAPI tries routes
# from top to bottom, and otherwise "pendientes" would be interpreted as a code.
# The path keeps its original name ("pendientes" = pending) because renaming it
# would change the public HTTP contract.
@app.get("/issues/pendientes")
async def read_issue():
    """Return the orders sitting in the inbox that Orbit has not applied yet.

    Answers 200 with a list; empty if there are none.
    """
    return get_pending_orders(INBOX)


@app.get("/issues/{code}")
async def get_ticket(code, workspace: str | None = None, project: str | None = None):
    """Return one issue by its code (e.g. "ORB-1"; case-insensitive).

    Codes can repeat across projects: ?workspace= and ?project= say which one.
    Answers 200 with the issue, 404 if it is not in Orbit's export, or 409 if
    more than one issue matches, with the possible choices (workspace, project
    and title).
    """
    try:
        ticket = find_issue(EXPORT, code, workspace, project)
    except AmbiguousCode as error:
        raise _conflict(error)
    if ticket is None:
        raise HTTPException(status_code=404, detail="Ticket not found")
    return _with_comments(ticket)


@app.patch("/issues/{code}", status_code=status.HTTP_202_ACCEPTED)
async def update_ticket(
    code: str,
    changes: IssueUpdate,
    workspace: str | None = None,
    project: str | None = None,
):
    """Ask Orbit to update an issue; only the fields you send change.

    Body: IssueUpdate (every field is optional).
    Codes can repeat across projects: ?workspace= and ?project= say which
    issue. The "workspace" and "project" of the body are where to move it.
    Answers 202 (Accepted: Orbit applies it later) with the order written,
    404 if no issue matches, 409 if more than one does, with the possible
    choices, or 422 if the body has no fields.
    """
    # exclude_unset=True: keeps only the fields the client really sent.
    # Without it all of them would go, and the ones not sent would overwrite
    # Orbit's values with None. An explicit "due_date": null does count: it
    # means "clear the date". mode="json" is so dates and enums can be
    # written as JSON.
    data = changes.model_dump(mode="json", exclude_unset=True)
    if not data:
        raise HTTPException(status_code=422, detail="No fields to change were sent")
    try:
        order = update_issue(code, data, EXPORT, INBOX, workspace, project)
    except AmbiguousCode as error:
        raise _conflict(error)
    if order is None:
        raise HTTPException(status_code=404, detail="That ticket does not exist")
    return order


@app.delete("/issues/{code}", status_code=status.HTTP_202_ACCEPTED)
async def delete_ticket(
    code: str, workspace: str | None = None, project: str | None = None
):
    """Ask Orbit to delete an issue.

    Codes can repeat across projects: ?workspace= and ?project= say which one.
    Answers 202 (Accepted: Orbit deletes it later) with the order written,
    404 if no issue matches, or 409 if more than one does, with the possible
    choices.
    """
    try:
        deleted = delete_issue(code, EXPORT, INBOX, workspace, project)
    except AmbiguousCode as error:
        raise _conflict(error)
    if deleted is None:
        raise HTTPException(status_code=404, detail="That ticket does not exist")
    return deleted


@app.post("/issues/{code}/comments", status_code=status.HTTP_202_ACCEPTED)
async def create_comment(code: str, comment: NewComment):
    """Ask Orbit to add a comment to an issue.

    Body: {"text": "...", "workspace": null, "project": null}. The last two are
    only needed when several issues share the code.
    Answers 202 (Accepted: Orbit adds it later) with the order written, 404 if
    no issue matches, 409 if more than one does (with the possible workspace /
    project pairs) or a deletion of that code is still pending (try again once
    Orbit has applied it), or 422 if the text is empty, blank or has a null
    character.

    Adding is asynchronous: do not send it again because a GET does not show
    the comment yet, that would add it twice. Right after moving the issue or
    renaming its project, wait until a GET shows the change.

    Client notes: a comment starting with `[client]` is text meant for the
    client; without the mark it is internal. Write it in English, 2 to 4
    sentences: what happened and the real current state. No promises of work
    that has not started, no technical IDs, internal data or names of other
    clients. No email addresses and none of these words, singular or plural:
    password / passwd / pwd, passcode, passphrase, token, secret, bearer,
    credential, API key or private key. A safety filter would hide the whole
    issue from the client sync. The most recent `[client]` comment counts.
    Comments cannot be edited or deleted here: to correct a note add a newer
    one, to withdraw it add `[client]` with no text.
    """
    try:
        order = add_comment(
            code, comment.text, EXPORT, INBOX, comment.workspace, comment.project
        )
    except AmbiguousCode as error:
        raise _conflict(error)
    except PendingDelete as error:
        raise HTTPException(
            status_code=status.HTTP_409_CONFLICT,
            detail={"message": str(error), "options": []},
        )
    if order is None:
        raise HTTPException(status_code=404, detail="That ticket does not exist")
    return order
