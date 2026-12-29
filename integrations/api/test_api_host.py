"""
Orbit API: only requests addressed to localhost
===============================================

Run it with:
    uv run python test_api_host.py

The API has no authentication. It listens on 127.0.0.1, but a web page can
still reach it through DNS rebinding: its own host name is re-pointed to
127.0.0.1 and the browser then talks to this API. Such a request carries the
page's host name in `Host`, so only "localhost" and "127.0.0.1" are accepted.
"""

import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "testkit"))
import orbit_testkit as testkit  # installs the write guard: keep it before product code

from fastapi.testclient import TestClient

from orbit_api import inbox, main

env = testkit.Env()
client = TestClient(main.app, base_url="http://localhost")

# Every route that writes an order, with a body that would be accepted. DELETE
# goes last: a pending deletion makes a comment on that code answer 409.
WRITES = (
    ("POST", "/issues", {"title": "A", "project": "P", "workspace": "W"}),
    ("PATCH", "/issues/TST-2", {"status": "done"}),
    ("POST", "/issues/TST-2/comments", {"text": "x"}),
    ("DELETE", "/issues/TST-2", None),
)


def point_at_temp_dirs():
    env.patch(main, "INBOX", env.inbox)
    env.patch(main, "EXPORT", env.export)
    env.patch(inbox, "INBOX", env.trap)
    env.patch(inbox, "EXPORT", env.trap / "issues.json")


def test_local_hosts_answer_normally():
    for host in ("localhost", "localhost:8000", "127.0.0.1", "127.0.0.1:8000"):
        response = client.get("/issues/TST-2", headers={"host": host})
        assert response.status_code == 200, host
        assert response.json()["code"] == "TST-2"


def test_other_hosts_cannot_read():
    for host in ("evil.example", "evil.example:8000", "localhost.evil.example", "[::1]:8000"):
        for path in ("/issues", "/issues/TST-2", "/issues/pendientes", "/docs"):
            response = client.get(path, headers={"host": host})
            assert response.status_code == 400, (host, path)
            assert response.text == "Invalid host header"


def test_other_hosts_cannot_write():
    main.INBOX = env.new_dir()
    for method, path, body in WRITES:
        response = client.request(
            method, path, json=body, headers={"host": "evil.example"}
        )
        assert response.status_code == 400, (method, path)
        assert response.text == "Invalid host header"
    assert list(main.INBOX.iterdir()) == [], "a rejected request must write nothing"


def test_the_same_writes_work_from_localhost():
    """Otherwise the test above could pass on requests that are simply wrong."""
    main.INBOX = env.new_dir()
    for method, path, body in WRITES:
        response = client.request(method, path, json=body)
        assert response.status_code in (201, 202), (method, path)
    assert len(list(main.INBOX.iterdir())) == len(WRITES)


if __name__ == "__main__":
    with env:
        point_at_temp_dirs()
        test_local_hosts_answer_normally()
        test_other_hosts_cannot_read()
        test_other_hosts_cannot_write()
        test_the_same_writes_work_from_localhost()
        print("Orbit API host tests complete")
    print("test_api_host OK")
