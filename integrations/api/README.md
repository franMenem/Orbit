# orbit-api

The `orbit_api` package: everything needed to talk to Orbit through its inbox and export files. The MCP server in [`../mcp`](../mcp) reuses it.

| Module | Role |
| --- | --- |
| `inbox.py` | The only module that touches files. Writes orders to the inbox, reads the export (`issues.json`) and `structure.json` (workspaces and projects). Knows nothing about HTTP; returns `None` when something does not exist. |
| `models.py` | Pydantic models (`NewIssue`, `Issue`, `IssueUpdate`; `workspace` is required on a new issue) and the enums (`IssueStatus`, `IssuePriority`) that mirror Orbit's Swift enums. |
| `main.py` | FastAPI app: routes, status codes and `HTTPException`s. |
| `new_issue.py` | CLI that creates an issue without the server running. |

## Run the API

From `integrations/api/` (or with the loop in the [top README](../README.md#tests)):

```sh
uv run fastapi dev orbit_api/main.py
```

Interactive docs are at `http://127.0.0.1:8000/docs`.

## Endpoints

| Method | Path | Description |
| --- | --- | --- |
| `POST` | `/issues` | Create an issue (writes an order to the inbox, responds 201) |
| `GET` | `/issues` | List all issues from the latest Orbit export |
| `GET` | `/issues/pendientes` | List orders in the inbox that Orbit has not applied yet |
| `GET` | `/issues/{code}` | Get one issue by code (e.g. `ORB-1`, case-insensitive), 404 if missing |
| `PATCH` | `/issues/{code}` | Request an update; only the fields sent change (responds 202) |
| `DELETE` | `/issues/{code}` | Request a deletion (responds 202) |

A new issue requires `workspace` and `project` in the body (a missing `workspace` is a 422). The HTTP API does not check that the project exists in that workspace; the MCP tools do. Orbit no longer creates unknown projects on its own, so create the project first. The API only handles issues: projects and workspaces are managed through the MCP tools.

`PATCH` and `DELETE` answer 202 (Accepted) because Orbit applies the order after the response. `PATCH` with an empty body is a 422 and an unknown code is a 404; neither writes anything. (`pendientes` is Spanish for "pending"; the path is part of the public contract and was kept as is.)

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
| `test_inbox.py` | `save_new_issue`: atomic write (`.tmp` then rename), folder creation, no leftovers; `get_pending_orders` ignores `Failed/` and `.tmp`; exact code lookup; enum values |
| `test_api_create.py` | `POST /issues`, validation errors (missing `project`/`workspace`, whitespace-only title), `GET /issues/pendientes` |
| `test_api_read.py` | `GET /issues` and `GET /issues/{code}` against the fixture export (prefix and substring codes give 404) |
| `test_api_update_delete.py` | `PATCH` and `DELETE` commands, 404/422 paths |
| `test_new_issue_cli.py` | the CLI, including exit codes (missing `--project`/`--workspace`, bad `--due`/`--priority`, whitespace title), `--inbox` being honoured and its default |

All of them are hermetic: they point `main.INBOX` / `main.EXPORT` at a temp inbox and a fixture export (`TST-n` codes), patch the "real" constants in `orbit_api.inbox` at a trap folder that must stay empty, and run under the write guard from `../testkit/orbit_testkit.py`, which aborts any write under `~/Library/Application Support/Orbit`.
