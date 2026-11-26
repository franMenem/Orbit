# Integrations

Python integrations that run alongside the Orbit app: a local HTTP API and, soon, an MCP server.

- `api/` — a small FastAPI app to create, read, update and delete Orbit issues from `curl` or an AI client.
- `mcp/` — placeholder for the upcoming MCP server (work in progress).

Note: the code comments and docstrings in the Python files are written in Spanish.

## How the API talks to Orbit

Python cannot touch Orbit's database, so both sides exchange files under `~/Library/Application Support/Orbit/`:

- To create, update or delete an issue, the API writes one JSON file per order into `Inbox/`. Orbit watches that folder, applies the order and removes the file. Files Orbit cannot apply end up in `Inbox/Failed/`.
- Orbit writes a snapshot of all its issues to `Export/issues.json` shortly after any change. The API only reads that file, it never writes it.
- Orders are either a new issue (create) or an object with `"action": "update"` or `"action": "delete"` plus the issue `code`.

## Running the API

```sh
cd integrations/api
uv sync
uv run fastapi dev main.py
```

## Endpoints

| Method | Path | Description |
| --- | --- | --- |
| `POST` | `/issues` | Create an issue (writes an order to the inbox, responds 201) |
| `GET` | `/issues` | List all issues from the latest Orbit export |
| `GET` | `/issues/pendientes` | List orders in the inbox that Orbit has not applied yet |
| `GET` | `/issues/{code}` | Get one issue by code (e.g. `ORB-1`), 404 if missing |
| `PATCH` | `/issues/{code}` | Request an update; only the fields sent change (responds 202) |
| `DELETE` | `/issues/{code}` | Request a deletion (responds 202) |
