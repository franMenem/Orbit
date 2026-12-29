# Orbit MCP server

An [MCP](https://modelcontextprotocol.io) server that lets an AI client (Claude Code, Claude Desktop, ...) list, read, create, update, delete and comment on [Orbit](../../Orbit) issues, projects and workspaces. It is built with the MCP Python SDK (`from mcp.server import MCPServer`, tools declared with `@mcp.tool()`) and reuses the [`orbit_api`](../api) package for all file access.

```
Claude ──MCP (stdio)──► server.py ──► orbit_api.inbox ──► Inbox/*.json ──► Orbit applies them
                            ▲
                            └── Export/issues.json + structure.json ◄── Orbit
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
| `list_issues` | Returns every issue in Orbit, complete, including `comments`. Read-only. |
| `get_issue(code, workspace=None, project=None)` | Returns one issue by code (case-insensitive) with its full `comments`; errors if it does not exist or the code is ambiguous (the error lists the workspace / project choices). Read-only. |
| `list_projects(workspace=None)` | Returns the distinct project names (as written in Orbit, case-sensitive: `QA` and `qa` can both appear), sorted, read from `structure.json` (so projects with no issues show up). With `workspace` (case/spaces-insensitive) only that workspace's projects; errors if it does not exist. Read-only. |
| `list_workspaces` | Returns the workspace names, in Orbit's order (from `structure.json`); errors if there are none. Read-only. |
| `create_issue(issue)` | Leaves an order to create an issue; `workspace` and `project` are required and must exist together (the project has to exist in that workspace). Returns the order with its `id`. |
| `update_issue(code, changes, workspace=None, project=None)` | Leaves an order to change only the fields given; errors if no issue matches, the code is ambiguous or there are no changes. The top-level `workspace` / `project` say which issue; to move it, send `project` AND `workspace` inside `changes`. Only `due_date` may be `null` (it clears the date); `project`/`workspace` sent as `null` count as "not sent"; `null` in any other field is an error naming the field. A whitespace-only `title` is rejected. |
| `delete_issue(code, workspace=None, project=None)` | Leaves an order to delete an issue; errors if no issue matches or the code is ambiguous. |
| `add_comment(code, text, workspace=None, project=None)` | Leaves an order to add a comment to an issue (text stripped); errors if no issue matches, the code is ambiguous, a deletion of that code is still pending, or the text is blank or has a null character. See [Comments](#comments). |
| `create_project(name, workspace, details="")` | Leaves an order to create a project in an existing workspace; errors if the name is empty or the workspace already has it (case-insensitive; the error names the workspace and the existing project). |
| `update_project(project, workspace, name=None, details=None, move_to_workspace=None)` | Renames, changes the description and/or moves a project; errors if there is nothing to change or the final workspace already has that name. |
| `delete_project(project, workspace)` | Leaves an order to delete a project with all its issues; errors if it does not exist. |
| `create_workspace(name, details="")` | Leaves an order to create an empty workspace; errors if the name is empty or already used (case-insensitive). |
| `update_workspace(workspace, name=None, details=None)` | Renames a workspace and/or changes its description; errors if there is nothing to change or another workspace has the name (renaming only the case of its own name is fine). |
| `delete_workspace(workspace, force=False)` | Leaves an order to delete a workspace with all its projects and issues. A workspace with projects needs `force=true`; the last workspace can never be deleted. |

Writes are asynchronous: Orbit imports the order a few seconds later. The return value is the order (with its `id`), not the final issue.

## Comments

A comment starting with `[client]` is text meant for the client; a comment without the mark is internal. The mark is not checked by Orbit or by this server: it is a convention for whoever writes comments and whoever reads them.

A client note:

- is in English, 2 to 4 sentences, saying what happened and the real current state, without promising work that has not started;
- has no technical IDs, internal data or names of other clients;
- has no email addresses and none of these words, singular or plural: password / passwd / pwd, passcode, passphrase, token, secret, bearer, credential, API key or private key: a safety filter would hide the whole issue from the client sync.

The most recent `[client]` comment is the one that counts. Comments cannot be edited or deleted through the MCP server or the API: to correct a note add a newer one, to withdraw it add `[client]` with no other text.

Issue codes can repeat in different workspaces or projects, so `get_issue`, `add_comment`, `update_issue` and `delete_issue` take an optional `workspace` / `project` and refuse an ambiguous code. Only when the code repeats, the update and delete orders also name the issue's workspace and project (`issue_workspace` / `issue_project` in an update, where `workspace` / `project` mean the destination of a move). So for a repeated code, one sent right after a move or a rename is rejected by Orbit: wait until `get_issue` shows the change. An Orbit app built before those keys ignores them and rejects an update or delete on a repeated code.

## Design decisions

- **Monorepo with a uv workspace and an editable path package.** `orbit-mcp` depends on `orbit-api` as a workspace member, so the MCP server imports the same `inbox` and `models` code as the HTTP API instead of a copy. One lockfile, one `.venv`, one `uv sync`.
- **The inbox is asynchronous, so write tools return the order id, not the issue code.** Orbit assigns the `code` (e.g. `ORB-31`) only when it imports the order. The tool docstrings say so explicitly: the model must not invent a code, and must get it from `list_issues` afterwards.
- **Typed return models.** `list_issues` and `get_issue` return `Issue` (Pydantic), so the SDK publishes a structured `outputSchema` and the client gets validated, typed data instead of free text. Inputs (`NewIssue`, `IssueUpdate`) are the same models the HTTP API uses, so validation rules (title not empty and not only whitespace, stored stripped; priority 0-4; status enum) live in one place.
- **`ToolError` messages guide the model.** Errors include the offending code and point to `list_issues` (for example `ORB-999 does not exist. Use list_issues to see the codes`), so the model can recover on its own. The docstrings also tell it to confirm with the user before update and delete.
- **The inbox directory is a server constant, never a tool parameter.** `INBOX_DIR` lives in `server.py`; the tools' input schemas never expose a path. The model cannot choose where files are written.
- **`exclude_unset` for partial updates.** `update_issue` dumps `changes` with `exclude_unset=True`, so only the fields the model actually sent travel in the order. An explicit `due_date: null` is kept and means "clear the date"; omitted fields are left alone. Any other explicit `null` (title, status, priority, details, solution, labels) is rejected with a `ToolError` naming the field and nothing is written, because Orbit would read it as "set it to nothing". `project: null` / `workspace: null` are dropped (treated as not sent) before the "project and workspace together" rule is applied.
- **Names are validated against `structure.json` before any order is written.** Orbit no longer creates unknown projects when an issue arrives, so `create_issue` and `update_issue` (when moving) check that the project exists in the given workspace, and every tool answers with Orbit's exact spelling (matching is trimmed and case-insensitive). A rejected call writes nothing. Unknown names always read the same, with the names in quotes: `Workspace "W" has no project named "P". Use list_projects to see them, or create_project to create it.` and `No workspace named "W". Use list_workspaces to see them.` `update_project` with `move_to_workspace` equal to the project's current workspace and nothing else is "nothing to change" (no no-op order is written).
- **Project names are unique per workspace, not globally,** so project tools take the workspace as well. Workspace names are unique globally.
- **Destructive tools ask for confirmation in their docstrings.** `delete_project` and `delete_workspace` also delete every issue below them; `delete_workspace` refuses a workspace with projects unless `force=true`, and never deletes the last workspace (Orbit always keeps one).
- **Tests never touch the real inbox.** See below.

## Tests

The tests are scripts, not pytest. From `integrations/`:

```sh
for f in mcp/test_*.py; do uv run python "$f"; done
```

Run them from `integrations/` (they find the shared kit through their own path, not the current folder).

They are hermetic and never write to Orbit's real folders:

1. The first import of every script is `testkit/orbit_testkit.py`, which installs a write guard: any write (`Path.write_text`, `open(..., "w")`, `os.replace`, `mkdir`, ...) whose resolved target is under `~/Library/Application Support/Orbit` raises `RealOrbitWriteError` immediately, even if the code hardcodes the path. It covers the `Path` and `os` write calls, `open`/`io.open`/`io.FileIO` in write modes, and also links (`os.link`, `os.symlink`, `Path.symlink_to`, `Path.hardlink_to`), `os.truncate`/`chmod`/`chown`/`utime`/`mkfifo`, and every `dir_fd` form of `rename`, `replace`, `unlink`, `remove`, `mkdir`, `rmdir` and `open` (the fd is resolved to its real directory), so `shutil.rmtree` cannot empty the folder. At exit each test also checks that no new `.json`/`.tmp` entry appeared in the real `Inbox/` (a `.DS_Store`, or Orbit consuming old files, is ignored).
2. The tools read a fixture export and a fixture `structure.json` written to a temp dir (`inbox.EXPORT` and `inbox.STRUCTURE` are patched to them). The fixture uses `TST-n` codes, so a leaked order could never touch a real issue, and five workspaces (`Kleva`, `personal`, `Side Projects`, `Solo` with exactly one project, `Empty Space`) with repeated and case-different project names.
3. `server.INBOX_DIR` is pointed at a temp inbox. The "real" constant `inbox.INBOX` is patched to a second temp "trap" dir: if a tool bypasses `INBOX_DIR`, the file lands in the trap and the test fails.
4. When the script ends (even after a failed assert) the temp dirs are removed, and the real `Inbox/` folder (all entries, not only `*.json`) is checked to be unchanged.

| File | Covers |
| --- | --- |
| `test_model.py` | the `Issue` model against the fixture export (types, enums, exact values, with and without due date) |
| `test_list_issues.py` | `list_issues` |
| `test_list_projects.py` | `list_projects`: reads `structure.json` (projects without issues), mixed-case names, duplicates across workspaces, plain `sorted`, optional `workspace` filter |
| `test_get_issue.py` | `get_issue`, including case-insensitivity, prefix (`TST-1` vs `TST-10`) and substring codes |
| `test_create_issue.py` | `create_issue`: order content, defaults, atomic write, invalid input writes nothing |
| `test_update_issue.py` | `update_issue`: only sent fields travel, `due_date: null`, explicit nulls (rejected except `due_date`; null `project`/`workspace` = not sent), whitespace titles, exact enum values, error paths |
| `test_delete_issue.py` | `delete_issue`: order content, prefix codes, error paths (also through `call_tool`) |
| `test_add_comment.py` | `add_comment`: order content, error paths, and `comments` in `get_issue` / `list_issues` |
| `test_list_workspaces.py` | `list_workspaces`: Orbit's order, exact names, no structure file |
| `test_create_project.py` | `create_project`: exact workspace name, per-workspace uniqueness, blank names, nothing written on error |
| `test_update_project.py` | `update_project`: rename, details, move, collisions in the final workspace, error paths |
| `test_delete_project.py` | `delete_project`: exact names, same name in two workspaces, error paths |
| `test_create_workspace.py` | `create_workspace`: stripped name, `details` default, case-insensitive duplicates, blank names, no `structure.json` |
| `test_update_workspace.py` | `update_workspace`: rename, details only (including `""`), case-only rename of itself, duplicates, nothing to change |
| `test_delete_workspace.py` | `delete_workspace`: empty workspace without `force`, projects need `force`, last workspace never deleted |
