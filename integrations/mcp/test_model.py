from datetime import date, datetime

from orbit_api.inbox import EXPORT, get_all_issues
from orbit_api.models import Issue, IssuePriority, IssueStatus

raw_issues = get_all_issues(EXPORT)
assert raw_issues, "the export is empty: open Orbit so it generates it"
issues = [Issue.model_validate(d) for d in raw_issues]

first, d0 = issues[0], raw_issues[0]
assert first.code == d0["code"]
assert isinstance(first.created_at, datetime), (
    "created_at has to be a datetime, not text"
)
assert isinstance(first.updated_at, datetime), "updated_at has to be a datetime"
assert isinstance(first.status, IssueStatus), "status has to be the enum"
assert type(first.priority) is IssuePriority and first.priority.value == d0["priority"], (
    "priority has to be the IssuePriority enum"
)
assert (first.labels, first.details, first.solution) == (
    d0["labels"],
    d0["details"],
    d0["solution"],
), "the model has to carry ALL the fields, not just some"

with_date = next((i for i, d in zip(issues, raw_issues) if d["due_date"]), None)
if with_date is not None:
    # type(...) is date, because a datetime also "is" a date (it is a subclass)
    assert type(with_date.due_date) is date, (
        "due_date has to be a date, not text nor a datetime"
    )

in_progress = Issue.model_validate({**d0, "status": "inProgress"})
assert in_progress.status is IssueStatus.in_progress, (
    "'inProgress' (as Swift writes it) has to be in_progress"
)

assert "code" in Issue.model_json_schema()["required"], "code cannot be optional"
print("Issue model OK")
