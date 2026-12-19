"""Wrap a test command in an isolated, short-lived Unix HTTP fixture."""
import http.server
import os
import socketserver
import subprocess
import sys
import tempfile
import threading

class Handler(http.server.BaseHTTPRequestHandler):
    def log_message(self, *args):
        pass

    def do_GET(self):
        self.server.requests.append((self.command, self.path))
        self.send_response(200)
        self.end_headers()
        self.wfile.write(b"hello")

    def do_POST(self):
        body = self.rfile.read(int(self.headers["Content-Length"]))
        self.server.requests.append((self.command, self.path, self.headers["X-Fixture"], body))
        self.send_response(201)
        self.send_header("X-Reply", "yes")
        self.end_headers()
        self.wfile.write(body)

def main():
    with tempfile.TemporaryDirectory(dir="/private/tmp") as directory:
        path = directory + "/fixture.sock"
        with socketserver.UnixStreamServer(path, Handler) as server:
            server.requests = []
            thread = threading.Thread(target=server.serve_forever, daemon=True)
            thread.start()
            try:
                subprocess.run(sys.argv[1:], check=True, env=dict(os.environ, KEYLANE_UNIX_PATH=path))
            finally:
                server.shutdown()
                thread.join()
            expected = [("GET", "/probe?a=1"), ("POST", "/binary", "yes", bytes([0, 1, 255]))]
            if server.requests != expected:
                raise AssertionError(server.requests)
            print("PASS Unix HTTP exact two requests")

if __name__ == "__main__":
    main()
