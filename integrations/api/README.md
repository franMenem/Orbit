# orbit-api

The `orbit_api` package: everything needed to talk to Orbit through its inbox and export files. The MCP server in [`../mcp`](../mcp) reuses it.

| Module | Role |
| --- | --- |
| `inbox.py` | The only module that touches files. Writes orders to the inbox, reads the export (`issues.json`) and `structure.json` (workspaces and projects). Knows nothing about HTTP; returns `None` when something does not exist. |
| `models.py` | Pydantic models (`NewIssue`, `Issue`, `IssueUpdate`, `Comment`, `NewComment`; `workspace` is required on a new issue) and the enums (`IssueStatus`, `IssuePriority`) that mirror Orbit's Swift enums. |
| `main.py` | FastAPI app: routes, status codes and `HTTPException`s. |
| `new_issue.py` | CLI that creates an issue without the server running. |

## Run the API

From `integrations/api/` (or with the loop in the [top README](../README.md#tests)):

```sh
uv run fastapi dev orbit_api/main.py
```

Interactive docs are at `http://127.0.0.1:8000/docs`.

## Local only, no authentication

The API is meant for this machine only and has **no authentication**: whoever can reach it can read, create, change and delete issues. Keep it bound to `127.0.0.1` (the default).

It also answers only requests addressed to `localhost` or `127.0.0.1` (any port). Any other `Host`, including `[::1]`, gets a 400 `Invalid host header`. This stops DNS rebinding, where a web page points its own host name at `127.0.0.1` to reach the API from the browser. It is not authentication: any program on this machine can still call it.

Add authentication **before** running it with `--host 0.0.0.0`, exposing it through a tunnel or hosting it in the cloud.

## Endpoints

| Method | Path | Description |
| --- | --- | --- |
| `POST` | `/issues` | Create an issue (writes an order to the inbox, responds 201) |
| `GET` | `/issues` | List all issues, with their `comments`, from the latest Orbit export |
| `GET` | `/issues/pendientes` | List orders in the inbox that Orbit has not applied yet |
| `GET` | `/issues/{code}` | Get one issue, with its `comments`, by code (e.g. `ORB-1`, case-insensitive); optional `?workspace=&project=`. 404 if missing, 409 if the code is ambiguous |
| `PATCH` | `/issues/{code}` | Request an update; only the fields sent change; optional `?workspace=&project=` say which issue (responds 202; 404 if no issue matches, 409 if the code is ambiguous) |
| `DELETE` | `/issues/{code}` | Request a deletion; optional `?workspace=&project=` (responds 202; 404 if no issue matches, 409 if the code is ambiguous) |
| `POST` | `/issues/{code}/comments` | Request a new comment, body `{"text": "...", "workspace": null, "project": null}` (responds 202; 404 if no issue matches, 409 if the code is ambiguous or a deletion of it is pending, 422 if the text is empty, blank or has a null character) |

A new issue requires `workspace` and `project` in the body (a missing `workspace` is a 422). The HTTP API does not check that the project exists in that workspace; the MCP tools do. Orbit no longer creates unknown projects on its own, so create the project first. The API only handles issues: projects and workspaces are managed through the MCP tools.

`comments` is a list of `{id, text, created_at}`, oldest first, and `[]` when the export predates comments.

Issue codes can repeat in different workspaces or projects. A 409 carries `detail.message` and `detail.options`, the `{workspace, project, title}` choices. An issue those filters cannot single out (no workspace, or the same pair as another one) is not listed: handle it from Orbit; `options` is empty when none can be picked. The comment `POST` also answers 409 (with empty `options`) while a deletion of that code waits in the inbox, because Orbit reuses codes: try again once Orbit has applied it. `GET`, `PATCH` and `DELETE` take these filters as query parameters; the comment `POST` takes them in the body. In a `PATCH`, the body's `workspace` / `project` are where to move the issue, not which one it is. Only when the code repeats, the update and delete orders name the issue's workspace and project (`issue_workspace` / `issue_project` in an update). So for a repeated code, one sent right after a move or a rename is rejected by Orbit: wait until a `GET` shows the change.

### Client notes

A comment starting with `[client]` is text meant for the client; a comment without the mark is internal. Neither Orbit nor this API checks the mark. A client note is in English, 2 to 4 sentences, saying what happened and the real current state (no promises of work that has not started), with no technical IDs, internal data or names of other clients, and with no email addresses and none of these words, singular or plural: password / passwd / pwd, passcode, passphrase, token, secret, bearer, credential, API key or private key (a safety filter would hide the whole issue from the client sync). The most recent `[client]` comment counts. Comments cannot be edited or deleted here: to correct a note add a newer one, to withdraw it add `[client]` with no other text.

`PATCH`, `DELETE` and the comment `POST` answer 202 (Accepted) because Orbit applies the order after the response. `PATCH` with an empty body is a 422 and an unknown code is a 404; neither writes anything. (`pendientes` is Spanish for "pending"; the path is part of the public contract and was kept as is.)

## CLI

```sh
uv run python -m orbit_api.new_issue "Fix login" --project Web --workspace Work --priority 3 \
    --due 2026-12-24 --label bug --label api
```

A whitespace-only title is rejected (exit 1, nothing written) and a padded one is stored stripped. Options: `--project` and `--workspace` (both required), `--details`, `--solution`, `--status`, `--priority`, `--due`, `--label` (repeatable) and `--inbox` (write somewhere other than Orbit's real inbox, used by the tests).

## Known limitation: names are not validated here

The HTTP API (`POST /issues`, `PATCH /issues/{code}`) and the CLI do **not** check `workspace` / `project` against `structure.json`: they only check that the fields are present. Only the MCP tools (`../mcp/server.py`) validate them against Orbit's structure before writing an order. This is known and not fixed yet.

Titles are validated everywhere (`NewIssue` / `IssueUpdate`): not empty and not only whitespace, and stored stripped.

## Tests

From `integrations/api/` (or with the loop in the [top README](../README.md#tests)):

```sh
for f in test_*.py; do uv run python "$f"; done
```

| File | Covers |
| --- | --- |
| `test_guard.py` | the write guard itself (against a temporary folder): `Path`/`os`/`open`/`io.FileIO` writes, links, `chmod`/`truncate`/`utime`/`mkfifo`, `dir_fd` calls and `shutil.rmtree`; plus the Env's real-inbox check |
| `test_inbox.py` | `save_new_issue`: atomic write (`.tmp` then rename), folder creation, no leftovers; `get_pending_orders` ignores `Failed/` and `.tmp`; exact code lookup; `find_issue` (NFC, blank code, which choices an ambiguous code offers); enum values |
| `test_api_create.py` | `POST /issues`, validation errors (missing `project`/`workspace`, whitespace-only title), `GET /issues/pendientes` |
| `test_api_read.py` | `GET /issues` and `GET /issues/{code}` against the fixture export (prefix and substring codes give 404) |
| `test_api_update_delete.py` | `PATCH`, `DELETE` and comment `POST` commands, 404/409/422 paths |
| `test_api_host.py` | only `localhost` / `127.0.0.1` are answered; another `Host` gets a 400 on reads and on every writing route, and nothing is written |
| `test_new_issue_cli.py` | the CLI, including exit codes (missing `--project`/`--workspace`, bad `--due`/`--priority`, whitespace title), `--inbox` being honoured and its default |

All of them are hermetic: they point `main.INBOX` / `main.EXPORT` at a temp inbox and a fixture export (`TST-n` codes), patch the "real" constants in `orbit_api.inbox` at a trap folder that must stay empty, and run under the write guard from `../testkit/orbit_testkit.py`, which aborts any write under `~/Library/Application Support/Orbit`.
