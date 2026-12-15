"""
new_issue.py: command-line script to create an issue in Orbit.

Lets you load issues without the FastAPI server running. It does the same as
POST /issues: it validates the data with NewIssue and leaves the order in the
inbox (see inbox.py), from where Orbit imports it.

Example:
    uv run python -m orbit_api.new_issue "Fix login" --project Web --workspace Work --priority 3
"""

import argparse
import pathlib
import sys

from pydantic import ValidationError

from .inbox import INBOX, save_new_issue
from .models import NewIssue


def main(args) -> int:
    """Create an issue from the command-line arguments.

    - args: list of strings (like sys.argv[1:]). It is received as a parameter
      instead of reading sys.argv inside so tests can call main() directly.
    Returns 0 if the issue was saved, 1 if the data is not valid. If required
    arguments are missing, argparse exits by itself with code 2.
    """
    parser = argparse.ArgumentParser(description="Create a new issue")
    parser.add_argument("title")
    parser.add_argument("--project", required=True)
    parser.add_argument("--workspace", required=True)
    parser.add_argument("--details")
    parser.add_argument("--solution")
    parser.add_argument("--status")
    parser.add_argument("--priority", type=int)
    # dest=: the argparse attribute name matches the NewIssue field
    # (due_date, labels), so NewIssue(**...) can be used afterwards.
    parser.add_argument("--due", dest="due_date")
    # action="append": it can be repeated (--label a --label b) and builds a list.
    parser.add_argument("--label", action="append", dest="labels")
    # It exists for the tests: it lets them point to a temporary folder
    # instead of the real inbox.
    parser.add_argument("--inbox", type=pathlib.Path, default=INBOX)

    values = vars(parser.parse_args(args))
    # We drop the None values (options that were not passed) so NewIssue uses
    # its own defaults instead of receiving an explicit None. "inbox" is
    # dropped too because it is not a NewIssue field.
    new_issue = {
        key: value
        for key, value in values.items()
        if value is not None and key != "inbox"
    }
    print(f"The new issue is {new_issue}")
    try:
        ticket = NewIssue(**new_issue)
        print(f"The ticket is {ticket}")

    except ValidationError as error:
        # Readable message instead of the traceback; we return 1 to tell the shell.
        print(f"The error was {error}")
        return 1
    else:
        issue = save_new_issue(ticket, values["inbox"])
        print(f"The issue id is {issue['id']}")
        return 0


if __name__ == "__main__":
    # sys.exit passes main()'s return value to the shell as the exit code
    # (0 = ok, non-zero = error).
    sys.exit(main(sys.argv[1:]))
