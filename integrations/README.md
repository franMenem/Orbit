# Orbit integrations

Python code that lets other programs (curl, scripts, AI clients such as Claude) read and change the issues in [Orbit](../Orbit), the macOS issue tracker in this repo.

This folder is a [uv workspace](https://docs.astral.sh/uv/concepts/projects/workspaces/) with two members:

| Member | What it is |
| --- | --- |
| [`api/`](api/) | `orbit_api`, an installable package: the file-based bridge to Orbit (`inbox.py`), the Pydantic models, a FastAPI app and a CLI. |
| [`mcp/`](mcp/) | An [MCP](https://modelcontextprotocol.io) server that exposes Orbit issues as tools (`list_issues`, `get_issue`, `list_projects`, `create_issue`, `update_issue`, `delete_issue`; `list_projects` returns the distinct project names, to pick an exact project before `create_issue`). It imports `orbit_api`. |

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

- To create, update or delete an issue, Python writes one JSON file per order into `Inbox/`. The write is atomic (`.tmp` file, then rename) so Orbit never sees a half-written file.
- An order is either a new issue, or an object with `"action": "update"` / `"action": "delete"` plus the issue `code`.
- Reads come from `Export/issues.json`, which only Orbit writes.
- Because Orbit applies orders after the fact, writes are asynchronous: a new issue gets its `code` (e.g. `ORB-31`) only when Orbit imports it.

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
│   └── orbit_testkit.py    # shared by the tests: write guard + fixture export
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
uv run python -m orbit_api.new_issue "Fix login" --project Web --priority 3 --label bug

# MCP server (see mcp/README.md)
uv run --directory mcp mcp run server.py
```

## Tests

The tests are plain scripts, not pytest. Each one prints an `OK` line and fails with an `AssertionError` otherwise.

```sh
for f in api/test_*.py mcp/test_*.py; do uv run python "$f"; done
```

- Every test is hermetic: it reads a fixture export (`TST-n` codes, never Orbit's real ones) and writes to temporary folders, so none of them needs Orbit's export or touches Orbit's real folders.
- Each script first imports the shared helper [`testkit/orbit_testkit.py`](testkit/orbit_testkit.py), which installs a **write guard**: any write whose target is under `~/Library/Application Support/Orbit` raises `RealOrbitWriteError` before anything is written (see [`mcp/README.md`](mcp/README.md#tests)). `api/test_guard.py` tests the guard itself against a temporary folder.
