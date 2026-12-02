"""Local fake of the one Tailscale API call the module reads: the device list.

Usage: fake_api.py DEVICES_JSON PORT_FILE REQUEST_LOG

Listens on 127.0.0.1 on a free port, writes the port to PORT_FILE, and
appends "METHOD PATH" for every request to REQUEST_LOG. Any request other
than GET /api/v2/tailnet/-/devices gets a 404, so an unexpected call fails
the test instead of reaching a real tailnet.
"""

import http.server
import sys
import urllib.parse

DEVICES_PATH = "/api/v2/tailnet/-/devices"


def main() -> None:
    devices_file, port_file, log_file = sys.argv[1:4]
    with open(devices_file, "rb") as f:
        devices = f.read()

    class Handler(http.server.BaseHTTPRequestHandler):
        def _log(self) -> None:
            with open(log_file, "a") as log:
                log.write(f"{self.command} {self.path}\n")

        def do_GET(self) -> None:  # noqa: N802
            self._log()
            if urllib.parse.urlsplit(self.path).path == DEVICES_PATH:
                self.send_response(200)
                self.send_header("Content-Type", "application/json")
                self.send_header("Content-Length", str(len(devices)))
                self.end_headers()
                self.wfile.write(devices)
            else:
                self.send_error(404)

        def _not_found(self) -> None:
            self._log()
            self.send_error(404)

        do_POST = do_PUT = do_PATCH = do_DELETE = _not_found  # noqa: N815

        def log_message(self, format: str, *args: object) -> None:  # noqa: A002
            pass

    server = http.server.HTTPServer(("127.0.0.1", 0), Handler)
    with open(port_file, "w") as f:
        f.write(str(server.server_address[1]))
    server.serve_forever()


if __name__ == "__main__":
    main()
