"""
models.py: the Pydantic models and the enums for issues.

Pydantic validates incoming data (from the API or from the command-line
script) before it is written to Orbit's inbox. The enums mirror Orbit's own
(the app is written in Swift), so the values must match theirs exactly.
"""

from datetime import date, datetime
from enum import Enum

from pydantic import BaseModel, Field, field_validator


class IssueStatus(str, Enum):
    """Status of an issue. The values are the strings Orbit uses."""

    backlog = "backlog"
    todo = "todo"
    # The Python name is in_progress, but the value is "inProgress" because
    # that is the raw value in the Swift enum.
    in_progress = "inProgress"
    done = "done"
    cancelled = "cancelled"


class IssuePriority(int, Enum):
    """Priority of an issue, from 0 (none) to 4 (urgent), as in Orbit."""

    none = 0
    low = 1
    medium = 2
    high = 3
    urgent = 4


def strip_comment(value):
    """Strip a comment's text; reject null characters and blank text."""
    value = value.strip()
    if "\x00" in value:
        raise ValueError("text cannot contain null characters")
    # Orbit (Swift) also trims U+200B (zero width space), Python does not.
    if not value.replace("\u200b", "").strip():
        raise ValueError("text cannot be empty or only whitespace")
    return value


def strip_title(value):
    """Strip a title and reject it if nothing is left ("   " is not a title)."""
    if value is None:
        return value
    value = value.strip()
    if not value:
        raise ValueError("title cannot be empty or only whitespace")
    return value


class NewIssue(BaseModel):
    """Data to create a new issue.

    Only `title` and `project` are required; the rest have a default value.
    """

    title: str = Field(min_length=1)  # an empty title is not allowed
    project: str
    details: str = ""
    status: IssueStatus = IssueStatus.backlog
    priority: IssuePriority = IssuePriority.none
    # Either a date or None; defaults to None (no date).
    due_date: date | None = None
    solution: str = ""
    labels: list[str] = []
    workspace: str

    # mode="after": min_length=1 still runs first; this also rejects "   "
    # and stores the stripped title.
    title_not_blank = field_validator("title")(strip_title)


class Comment(BaseModel):
    """One comment of an issue, as exported by Orbit."""

    id: str
    text: str
    created_at: datetime


class NewComment(BaseModel):
    """Data to add a comment to an issue.

    `workspace` and `project` are only needed to tell apart issues that share
    a code.
    """

    text: str
    workspace: str | None = None
    project: str | None = None

    text_not_blank = field_validator("text")(strip_comment)


class Issue(NewIssue):
    """Data returned when reading issues (as exported by Orbit)."""

    code: str
    created_at: datetime
    updated_at: datetime
    # Oldest first. Empty if the export predates comments.
    comments: list[Comment] = []


class IssueUpdate(BaseModel):
    """Data to update an issue: all optional, a PATCH only carries what changes.

    That is why the default is None. To tell "not sent" apart from "sent null"
    (e.g. clearing the date), exclude_unset is used when dumping the model.
    """

    title: str | None = Field(default=None, min_length=1)
    project: str | None = None
    details: str | None = None
    status: IssueStatus | None = None
    priority: IssuePriority | None = None
    due_date: date | None = None
    solution: str | None = None
    labels: list[str] | None = None
    workspace: str | None = None

    title_not_blank = field_validator("title")(strip_title)
