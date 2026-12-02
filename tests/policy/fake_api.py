"""Local fake of the two Tailscale API calls scripts/validate-policy.sh makes.

Usage: fake_api.py MODE PORT_FILE REQUEST_LOG

Listens on 127.0.0.1 on a free port, writes the port to PORT_FILE, and
appends "METHOD PATH CONTENT_TYPE" for every request to REQUEST_LOG.

- POST /api/v2/oauth/token checks the client credentials form and returns
  an access token.
- POST /api/v2/tailnet/-/acl/validate checks the token. Like Tailscale, it
  answers HTTP 200 with an empty object when the policy passes, and HTTP 200
  with "test(s) failed" in the body when a rule lets "*" reach everything
  and the policy has tests. HuJSON bodies are not parsed: they pass if they
  have a tests block.

MODE changes the answers, to check that the script fails:
  ok           as above
  accept-all   validate always passes, as if the tests did not catch the rule
  bad-token    the token request answers HTTP 401
  server-error validate answers HTTP 500
  warnings     as ok, plus a warning on every passing policy
"""

import http.server
import json
import sys
import urllib.parse

CLIENT_ID = "fake-client-id"
CLIENT_SECRET = "tskey-client-fake-secret"
TOKEN = "tskey-fake-access-token"

TESTS_FAILED = {
    "message": "test(s) failed",
    "data": [
        {
            "user": "tag:notte-exit",
            "errors": ['address "tag:notte-exit:22": want: Drop, got: Accept'],
        }
    ],
}
WARNING = {
    "message": "warning(s) found",
    "data": [{"user": "group:example", "warnings": ["a fake warning"]}],
}


def allows_all(policy: dict) -> bool:
    for grant in policy.get("grants", []):
        if "*" in grant.get("src", []) and "*" in grant.get("dst", []):
            return True
    for acl in policy.get("acls", []):
        if "*" in acl.get("src", []) and "*:*" in acl.get("dst", []):
            return True
    return False


def main() -> None:
    mode, port_file, log_file = sys.argv[1:4]

    class Handler(http.server.BaseHTTPRequestHandler):
        def _reply(self, code: int, body: object) -> None:
            data = json.dumps(body).encode()
            self.send_response(code)
            self.send_header("Content-Type", "application/json")
            self.send_header("Content-Length", str(len(data)))
            self.end_headers()
            self.wfile.write(data)

        def do_POST(self) -> None:  # noqa: N802
            content_type = self.headers.get("Content-Type", "")
            with open(log_file, "a") as log:
                log.write(f"{self.command} {self.path} {content_type}\n")
            body = self.rfile.read(int(self.headers.get("Content-Length", "0")))

            if self.path == "/api/v2/oauth/token":
                form = urllib.parse.parse_qs(body.decode())
                if mode == "bad-token":
                    self._reply(401, {"message": "invalid client"})
                elif form == {
                    "grant_type": ["client_credentials"],
                    "client_id": [CLIENT_ID],
                    "client_secret": [CLIENT_SECRET],
                }:
                    self._reply(
                        200,
                        {"access_token": TOKEN, "token_type": "Bearer", "expires_in": 3600},
                    )
                else:
                    self._reply(401, {"message": "invalid client"})
                return

            if self.path != "/api/v2/tailnet/-/acl/validate":
                self.send_error(404)
                return
            if self.headers.get("Authorization") != f"Bearer {TOKEN}":
                self._reply(401, {"message": "unauthorized"})
                return
            if mode == "server-error":
                self._reply(500, {"message": "internal error"})
                return
            if mode == "accept-all":
                self._reply(200, {})
                return

            if content_type == "application/hujson":
                ok = b'"tests"' in body
            elif content_type == "application/json":
                try:
                    policy = json.loads(body)
                except ValueError:
                    self._reply(400, {"message": "parse error"})
                    return
                ok = not (allows_all(policy) and policy.get("tests"))
            else:
                self._reply(400, {"message": "unsupported content type"})
                return
            if not ok:
                self._reply(200, TESTS_FAILED)
            else:
                self._reply(200, WARNING if mode == "warnings" else {})

        def _not_found(self) -> None:
            with open(log_file, "a") as log:
                log.write(f"{self.command} {self.path}\n")
            self.send_error(404)

        do_GET = do_PUT = do_PATCH = do_DELETE = _not_found  # noqa: N815

        def log_message(self, format: str, *args: object) -> None:  # noqa: A002
            pass

    server = http.server.HTTPServer(("127.0.0.1", 0), Handler)
    with open(port_file, "w") as f:
        f.write(str(server.server_address[1]))
    server.serve_forever()


if __name__ == "__main__":
    main()
