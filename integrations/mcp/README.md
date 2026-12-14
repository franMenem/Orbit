# Orbit MCP server

An [MCP](https://modelcontextprotocol.io) server that lets an AI client (Claude Code, Claude Desktop, ...) list, read, create, update and delete [Orbit](../../Orbit) issues. It is built with the MCP Python SDK (`from mcp.server import MCPServer`, tools declared with `@mcp.tool()`) and reuses the [`orbit_api`](../api) package for all file access.

```
Claude ──MCP (stdio)──► server.py ──► orbit_api.inbox ──► Inbox/*.json ──► Orbit applies them
                            ▲
                            └─────────── Export/issues.json ◄── Orbit
```

## Setup

From `integrations/`:

```sh
uv sync --all-packages
```

## Register it in Claude Code

```sh
claude mcp add -s user orbit -- uv run --directory <absolute path to integrations/mcp> mcp run server.py
```

Replace `<absolute path to integrations/mcp>` with the real path of this folder on your machine. `-s user` makes the server available in every project.

## Tools

| Tool | What it does |
| --- | --- |
| `list_issues` | Returns every issue in Orbit. Read-only. |
| `get_issue(code)` | Returns one issue by code (case-insensitive); errors if it does not exist. Read-only. |
| `list_projects` | Returns the distinct project names, to pick an exact project before `create_issue`. Read-only. |
| `create_issue(issue)` | Leaves an order to create an issue; returns the order with its `id`. |
| `update_issue(code, changes)` | Leaves an order to change only the fields given; errors if the code is missing or there are no changes. |
| `delete_issue(code)` | Leaves an order to delete an issue; errors if the code does not exist. |

Writes are asynchronous: Orbit imports the order a few seconds later. The return value is the order (with its `id`), not the final issue.

## Design decisions

- **Monorepo with a uv workspace and an editable path package.** `orbit-mcp` depends on `orbit-api` as a workspace member, so the MCP server imports the same `inbox` and `models` code as the HTTP API instead of a copy. One lockfile, one `.venv`, one `uv sync`.
- **The inbox is asynchronous, so write tools return the order id, not the issue code.** Orbit assigns the `code` (e.g. `ORB-31`) only when it imports the order. The tool docstrings say so explicitly: the model must not invent a code, and must get it from `list_issues` afterwards.
- **Typed return models.** `list_issues` and `get_issue` return `Issue` (Pydantic), so the SDK publishes a structured `outputSchema` and the client gets validated, typed data instead of free text. Inputs (`NewIssue`, `IssueUpdate`) are the same models the HTTP API uses, so validation rules (non-empty title, priority 0-4, status enum) live in one place.
- **`ToolError` messages guide the model.** Errors include the offending code and point to `list_issues` (for example `ORB-999 does not exist. Use list_issues to see the codes`), so the model can recover on its own. The docstrings also tell it to confirm with the user before update and delete.
- **The inbox directory is a server constant, never a tool parameter.** `INBOX_DIR` lives in `server.py`; the tools' input schemas only expose `code`, `issue` and `changes`. The model cannot choose where files are written.
- **`exclude_unset` for partial updates.** `update_issue` dumps `changes` with `exclude_unset=True`, so only the fields the model actually sent travel in the order. An explicit `due_date: null` is kept and means "clear the date"; omitted fields are left alone.
- **An unknown project name makes Orbit create a new project in the first workspace,** so the MCP exposes `list_projects` and the `create_issue` docstring requires an exact name.
- **Tests never touch the real inbox.** See below.

## Tests

The tests are scripts, not pytest. From `integrations/`:

```sh
for f in mcp/test_*.py; do uv run python "$f"; done
```

They are hermetic and never write to Orbit's real folders:

1. The first import of every script is `testkit/orbit_testkit.py`, which installs a write guard: any write (`Path.write_text`, `open(..., "w")`, `os.replace`, `mkdir`, ...) whose resolved target is under `~/Library/Application Support/Orbit` raises `RealOrbitWriteError` immediately, even if the code hardcodes the path.
2. The tools read a fixture export written to a temp dir (`inbox.EXPORT` is patched to it). The fixture uses `TST-n` codes, so a leaked order could never touch a real issue.
3. `server.INBOX_DIR` is pointed at a temp inbox. The "real" constant `inbox.INBOX` is patched to a second temp "trap" dir: if a tool bypasses `INBOX_DIR`, the file lands in the trap and the test fails.
4. When the script ends (even after a failed assert) the temp dirs are removed, and the real `Inbox/` folder (all entries, not only `*.json`) is checked to be unchanged.

| File | Covers |
| --- | --- |
| `test_model.py` | the `Issue` model against the fixture export (types, enums, exact values, with and without due date) |
| `test_list_issues.py` | `list_issues` |
| `test_list_projects.py` | `list_projects`: more than 10 mixed-case projects, duplicates, plain `sorted(set(...))` |
| `test_get_issue.py` | `get_issue`, including case-insensitivity, prefix (`TST-1` vs `TST-10`) and substring codes |
| `test_create_issue.py` | `create_issue`: order content, defaults, atomic write, invalid input writes nothing |
| `test_update_issue.py` | `update_issue`: only sent fields travel, `due_date: null`, exact enum values, error paths |
| `test_delete_issue.py` | `delete_issue`: order content, prefix codes, error paths (also through `call_tool`) |
