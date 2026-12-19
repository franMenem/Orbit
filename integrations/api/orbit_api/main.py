"""
main.py: the HTTP API (FastAPI) to create and manage Orbit issues.

Only HTTP things live here: routes, status codes and errors (HTTPException).
Everything related to files is in inbox.py.

How it connects with Orbit (details in inbox.py):

    client (curl / Claude) ─► this API ─► Inbox/*.json ─► Orbit applies them
                                  ▲
                                  └──────── Export/issues.json ◄─ Orbit

  - To create, update or delete, the API leaves an order in the inbox
    (INBOX). Orbit applies it later, which is why PATCH and DELETE answer 202.
  - To read issues, the API reads the snapshot Orbit writes (EXPORT).

The endpoints read INBOX and EXPORT from this module and pass them to the
functions in inbox.py. Tests replace `main.INBOX` / `main.EXPORT` with
temporary folders so they never write to the real inbox.
"""

from fastapi import FastAPI, HTTPException, status

from .inbox import (
    EXPORT,
    INBOX,
    delete_issue,
    get_all_issues,
    get_issue,
    get_pending_orders,
    save_new_issue,
    update_issue,
)
from .models import IssueUpdate, NewIssue

app = FastAPI()


def _without_comments(issue):
    """Orbit's export carries each issue's comments for an external script that
    reads the file; the HTTP API does not expose them."""
    return {key: value for key, value in issue.items() if key != "comments"}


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
    return [_without_comments(issue) for issue in get_all_issues(EXPORT)]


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
async def get_ticket(code):
    """Return one issue by its code (e.g. "ORB-1"; case-insensitive).

    Answers 200 with the issue, or 404 if it is not in Orbit's export.
    """
    ticket = get_issue(EXPORT, code)
    if ticket is None:
        raise HTTPException(status_code=404, detail="Ticket not found")
    return _without_comments(ticket)


@app.patch("/issues/{code}", status_code=status.HTTP_202_ACCEPTED)
async def update_ticket(code: str, changes: IssueUpdate):
    """Ask Orbit to update an issue; only the fields you send change.

    Body: IssueUpdate (every field is optional).
    Answers 202 (Accepted: Orbit applies it later) with the order written,
    404 if the code does not exist, or 422 if the body has no fields.
    """
    # exclude_unset=True: keeps only the fields the client really sent.
    # Without it all of them would go, and the ones not sent would overwrite
    # Orbit's values with None. An explicit "due_date": null does count: it
    # means "clear the date". mode="json" is so dates and enums can be
    # written as JSON.
    data = changes.model_dump(mode="json", exclude_unset=True)
    if not data:
        raise HTTPException(status_code=422, detail="No fields to change were sent")
    order = update_issue(code, data, EXPORT, INBOX)
    if order is None:
        raise HTTPException(status_code=404, detail="That ticket does not exist")
    return order


@app.delete("/issues/{code}", status_code=status.HTTP_202_ACCEPTED)
async def delete_ticket(code):
    """Ask Orbit to delete an issue.

    Answers 202 (Accepted: Orbit deletes it later) with the order written,
    or 404 if the code does not exist.
    """
    deleted = delete_issue(code, EXPORT, INBOX)
    if deleted is None:
        raise HTTPException(status_code=404, detail="That ticket does not exist")
    return deleted
