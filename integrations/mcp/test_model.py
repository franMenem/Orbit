import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "testkit"))
import orbit_testkit as testkit  # installs the write guard: keep it before product code

from datetime import date, datetime

from orbit_api.inbox import get_all_issues
from orbit_api.models import Issue, IssuePriority, IssueStatus, IssueUpdate, NewIssue

env = testkit.Env()

with env:
    raw_issues = get_all_issues(env.export)
    assert raw_issues == testkit.FIXTURE_ISSUES, "the fixture export was not read"
    issues = [Issue.model_validate(d) for d in raw_issues]

    # Every issue, every field.
    for issue, d in zip(issues, raw_issues):
        assert issue.code == d["code"]
        assert isinstance(issue.created_at, datetime), (
            "created_at has to be a datetime, not text"
        )
        assert isinstance(issue.updated_at, datetime), "updated_at has to be a datetime"
        assert isinstance(issue.status, IssueStatus), "status has to be the enum"
        assert issue.status.value == d["status"]
        assert (
            type(issue.priority) is IssuePriority
            and issue.priority.value == d["priority"]
        ), "priority has to be the IssuePriority enum"
        assert (
            issue.title,
            issue.project,
            issue.labels,
            issue.details,
            issue.solution,
            issue.workspace,
        ) == (
            d["title"],
            d["project"],
            d["labels"],
            d["details"],
            d["solution"],
            d["workspace"],
        ), "the model has to carry ALL the fields, not just some"

    # The fixture guarantees every status, every priority, and both kinds of due date.
    assert {i.status for i in issues} == set(IssueStatus), "fixture lacks a status"
    assert {i.priority for i in issues} == set(IssuePriority), (
        "fixture lacks a priority"
    )
    with_date = [i for i in issues if i.due_date is not None]
    without_date = [i for i in issues if i.due_date is None]
    assert with_date and without_date, (
        "the fixture needs issues with and without due date"
    )
    for i in with_date:
        # type(...) is date, because a datetime also "is" a date (it is a subclass)
        assert type(i.due_date) is date, (
            "due_date has to be a date, not text nor a datetime"
        )
    assert all(i.due_date is None for i in without_date)
    assert next(i for i in issues if i.code == "TST-10").due_date == date(2026, 11, 10)

    assert [s.value for s in IssueStatus] == [
        "backlog",
        "todo",
        "inProgress",
        "done",
        "cancelled",
    ], "the enum values have to match Orbit's Swift raw values exactly"
    assert [p.value for p in IssuePriority] == [0, 1, 2, 3, 4]

    d0 = raw_issues[0]
    in_progress = Issue.model_validate({**d0, "status": "inProgress"})
    assert in_progress.status is IssueStatus.in_progress, (
        "'inProgress' (as Swift writes it) has to be in_progress"
    )
    cancelled = Issue.model_validate({**d0, "status": "cancelled"})
    assert cancelled.status is IssueStatus.cancelled
    for wrong in ("canceled", "in_progress", "Done", ""):
        try:
            Issue.model_validate({**d0, "status": wrong})
            raise AssertionError(f"status {wrong!r} should be rejected")
        except ValueError:
            pass

    assert "code" in Issue.model_json_schema()["required"], "code cannot be optional"
    assert "workspace" in Issue.model_json_schema()["required"], (
        "workspace is required (Orbit exports it on every row)"
    )
    assert {i.workspace for i in issues} > {"Kleva"}, "the fixture mixes workspaces"
    no_workspace = {k: v for k, v in d0.items() if k != "workspace"}
    try:
        Issue.model_validate(no_workspace)
        raise AssertionError("an issue row without workspace should be rejected")
    except ValueError:
        pass
    try:
        NewIssue(title="T", project="P")
        raise AssertionError("NewIssue without workspace should be rejected")
    except ValueError:
        pass
    assert IssueUpdate().workspace is None, "workspace is optional in IssueUpdate"
    assert "workspace" not in IssueUpdate().model_dump(exclude_unset=True)
    assert IssueUpdate(workspace="Kleva").model_dump(exclude_unset=True) == {
        "workspace": "Kleva"
    }
print("Issue model OK")
