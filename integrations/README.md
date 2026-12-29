# Orbit integrations

Python code that lets other programs (curl, scripts, AI clients such as Claude) read and change the issues in [Orbit](../Orbit), the macOS issue tracker in this repo.

This folder is a [uv workspace](https://docs.astral.sh/uv/concepts/projects/workspaces/) with two members:

| Member | What it is |
| --- | --- |
| [`api/`](api/) | `orbit_api`, an installable package: the file-based bridge to Orbit (`inbox.py`), the Pydantic models, a FastAPI app and a CLI. |
| [`mcp/`](mcp/) | An [MCP](https://modelcontextprotocol.io) server with 14 tools: issues (`list_issues`, `get_issue`, `create_issue`, `update_issue`, `delete_issue`, `add_comment`), projects (`list_projects`, `create_project`, `update_project`, `delete_project`) and workspaces (`list_workspaces`, `create_workspace`, `update_workspace`, `delete_workspace`). It imports `orbit_api`. |

## How it talks to Orbit

Python cannot touch Orbit's database, so both sides exchange files under `~/Library/Application Support/Orbit/`:

```
 Python (API / CLI / MCP)                       Orbit (Swift app)
 ────────────────────────                       ─────────────────
 writes one .json per order ──► Inbox/ ───────► watches the folder, applies
                                                the order, deletes the file
                                Inbox/Failed/ ◄─ files it could not apply

 reads (never writes)       ◄── Export/issues.json ◄── snapshot of all issues,
                                                       written ~1 s after any change
```

- To create, update, delete or comment on an issue, Python writes one JSON file per order into `Inbox/`. The write is atomic (`.tmp` file, then rename) so Orbit never sees a half-written file.
- An order is either a new issue, or an object with an `"action"` (`update`, `delete`, `add_comment`, `create_project`, `update_project`, `delete_project`, `create_workspace`, `update_workspace`, `delete_workspace`) plus what it applies to (the issue `code`, or the project / workspace names). A comment also carries the issue's workspace and project, because codes can repeat across projects. Update and delete orders carry them only when the code repeats (`issue_workspace` / `issue_project` in an update, where `workspace` / `project` mean the destination).
- Every issue belongs to a project, and every project to a workspace, so creating an issue requires a `workspace` (API body field, CLI `--workspace`). Project names are unique per workspace (case-insensitive); the same name can exist in two workspaces. A project that does not exist is no longer created automatically: create it first.
- Reads come from `Export/issues.json` (all issues) and `Export/structure.json` (workspaces and their projects), which only Orbit writes. The MCP tools use `structure.json` to validate workspace and project names before leaving an order.
- Because Orbit applies orders after the fact, writes are asynchronous: a new issue gets its `code` (e.g. `ORB-31`) only when Orbit imports it.

## History sync button

On macOS, Orbit has a "Sincronizar historial…" command (File menu, command palette and the sidebar footer) that runs the sync script of a separate agent repository. Choose that repository's folder in Orbit's Settings, under "Historial de clientes".

From that folder, Orbit runs a read-only preview and, only when you press "Subir", the upload of exactly that preview, identified by its hash:

```sh
uv run --env-file .env python -m scripts.sync_orbit --dry-run --json
uv run --env-file .env python -m scripts.sync_orbit --json --yes HASH
```

- Orbit sets `ORBIT_EXPORT_PATH` itself, to its own `Export/` folder.
- It never reads the `.env` (it only checks that it exists; `uv` hands it to the script), and it never passes `--allow-*` or `--purge`: run those by hand in a terminal.
- Exit codes: `0` success, `2` some workspaces are blocked, `1` error.
- An upload that fails may have written part of the changes. Load the preview again to see what is left.
- `uv run` (without `--frozen`) may update that repository's `.venv` or `uv.lock`, exactly as when you run it by hand.

## Layout

```
integrations/
├── pyproject.toml          # virtual workspace root (members: api, mcp)
├── uv.lock                 # one lockfile for the whole workspace
├── api/
│   ├── pyproject.toml      # package `orbit-api` (hatchling)
│   ├── orbit_api/
│   │   ├── inbox.py        # inbox/export file access (no HTTP)
│   │   ├── models.py       # Pydantic models and enums
│   │   ├── main.py         # FastAPI app
│   │   └── new_issue.py    # CLI to create an issue
│   └── test_*.py           # script-style tests
├── testkit/
│   └── orbit_testkit.py    # shared by the tests: write guard + fixture export and structure.json
└── mcp/
    ├── pyproject.toml      # package `orbit-mcp`, depends on `orbit-api`
    ├── server.py           # the MCP server
    └── test_*.py           # script-style tests
```

## Setup

Requires [uv](https://docs.astral.sh/uv/) and Python 3.12+.

```sh
cd integrations
uv sync --all-packages
```

This creates a single `.venv` at `integrations/` with both packages installed (`orbit_api` in editable mode, so changes show up in the MCP server immediately).

## Running things

All commands run from `integrations/`.

```sh
# HTTP API (see api/README.md for the endpoints)
cd api && uv run fastapi dev orbit_api/main.py

# CLI: leave an order to create an issue
uv run python -m orbit_api.new_issue "Fix login" --project Web --workspace Work --priority 3 --label bug

# MCP server (see mcp/README.md)
uv run --directory mcp mcp run server.py
```

## Tests

The tests are plain scripts, not pytest. Each one prints an `OK` line and fails with an `AssertionError` otherwise.

```sh
for f in api/test_*.py mcp/test_*.py; do uv run python "$f"; done
```

- Every test is hermetic: it reads a fixture export and a fixture `structure.json` (workspaces `Kleva`, `personal`, `Side Projects` and `Empty Space`; `TST-n` codes, never Orbit's real ones) and writes to temporary folders, so none of them needs Orbit's export or touches Orbit's real folders.
- Each script first imports the shared helper [`testkit/orbit_testkit.py`](testkit/orbit_testkit.py), which installs a **write guard**: any write whose target is under `~/Library/Application Support/Orbit` raises `RealOrbitWriteError` before anything is written (see [`mcp/README.md`](mcp/README.md#tests)). `api/test_guard.py` tests the guard itself against a temporary folder.
