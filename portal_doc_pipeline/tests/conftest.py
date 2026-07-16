from __future__ import annotations

import functools
import glob
import http.server
import threading
from pathlib import Path

import pytest

FIXTURES_DIR = Path(__file__).parent / "fixtures" / "portal"


def _find_sandboxed_chromium() -> str | None:
    """In some containers the Playwright pip package expects a browser revision that
    differs from the one actually pre-installed on disk. If we can find *any*
    installed Chromium build, pin to it explicitly so tests don't depend on
    downloading a browser (which may be blocked). Returns None (use Playwright's own
    resolution) if nothing is found -- the normal case on a developer machine.
    """
    candidates = sorted(glob.glob("/opt/pw-browsers/chromium-*/chrome-linux/chrome"))
    return candidates[0] if candidates else None


SANDBOXED_CHROMIUM = _find_sandboxed_chromium()


class _QuietHandler(http.server.SimpleHTTPRequestHandler):
    def log_message(self, format, *args):  # noqa: A002 - matches base class signature
        pass


@pytest.fixture(scope="session")
def fake_portal_base_url() -> str:
    handler = functools.partial(_QuietHandler, directory=str(FIXTURES_DIR))
    server = http.server.ThreadingHTTPServer(("127.0.0.1", 0), handler)
    port = server.server_address[1]
    thread = threading.Thread(target=server.serve_forever, daemon=True)
    thread.start()
    try:
        yield f"http://127.0.0.1:{port}"
    finally:
        server.shutdown()
        thread.join(timeout=5)


@pytest.fixture()
def browser_launch_kwargs() -> dict:
    """Extra ClientConfig.browser fields needed to launch Chromium reliably in a
    sandboxed/root CI container. On a normal developer machine both are no-ops.
    """
    return {
        "extra_chromium_args": ["--no-sandbox"],
        "executable_path": SANDBOXED_CHROMIUM,
    }
