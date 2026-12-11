"""The leaderboard service as a Vercel function.

Vercel sends every `/v1/...` request here (see `vercel.json`) and serves `public/index.html`
itself. The boards live in MongoDB; the address comes from the project's environment, never from
the code:

    MONGODB_URI        mongodb+srv://... (required)
    KEYSTAT_MONGO_DB   database name (default keystat_boards)
"""

import os
import sys
from urllib.parse import unquote

sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), ".."))
import keystat_boards as kb  # noqa: E402


class Unconfigured:
    """Stands in for the service when no database address is set, so the cause is said plainly."""

    def handle(self, method, target, headers, body):
        return 503, {"error": "the board service has no database configured"}


def service():
    address = os.environ.get("MONGODB_URI", "")
    if not kb.is_mongo(address):
        print("keystat-boards: MONGODB_URI is not set to a mongodb:// or mongodb+srv:// address", flush=True)
        return Unconfigured()
    return kb.Service(address)


ROUTED = "keystat_path="


def original_target(target):
    """The path the caller asked for and signed.

    Vercel hands this function `/api/index?<the caller's query>` with the part of the path after
    `/v1/` added as one more query item (`vercel.json` names it `keystat_path`). The caller's
    query arrives untouched, so taking that item out and putting its value back in front gives
    the caller's request exactly, which is what its signature covers.
    """
    path, _, query = target.partition("?")
    items = query.split("&") if query else []
    routed = [item for item in items if item.startswith(ROUTED)]
    if not routed:
        return target
    asked = unquote(routed[0][len(ROUTED):])
    # Vercel also adds the same value again under the route's own name, `path`. Neither item was
    # in what the caller sent.
    added = lambda item: item.startswith(ROUTED) or (item.startswith("path=") and unquote(item[5:]) == asked)
    rest = [item for item in items if not added(item)]
    return "/v1/" + asked + ("?" + "&".join(rest) if rest else "")


class handler(kb.make_handler(service(), serve_page=False)):
    """The name and shape Vercel looks for: a request handler class called `handler`. The
    service is made once per warm function instance, so requests share one connection pool."""

    def serve(self):
        self.path = original_target(self.path)
        return super().serve()

    do_GET = do_POST = do_PUT = do_DELETE = serve
