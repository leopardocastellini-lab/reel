#!/usr/bin/env python3
"""Local stand-in for debrid services, file hosts and their failure modes.

Used by the automated tests. Serves synthetic data only and listens on loopback.
Usage: test_server.py [--port N] [--media DIR]   (prints "READY <port>")
"""
import argparse, hashlib, json, os, random, re, sys, threading, time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from urllib.parse import parse_qs, unquote, urlparse

BLOCK = 1 << 20
BASE = random.Random(7).randbytes(BLOCK)
EBML = bytes.fromhex("1A45DFA3A3428681014286810142F7810142F2810442F381084282886D6174726F736B61")
TOKEN = "SYNTHETIC-TOKEN"
lock = threading.Lock()
state = {"ticket": 1, "resolvable": True, "salt": 0, "fail_after": None, "failures": 0, "limited": 0, "requests": [], "offline": False, "delay": 0.0}


def block(index, salt):
    shift = (index * 7919 + salt * 104729) % BLOCK
    data = BASE[shift:] + BASE[:shift]
    return EBML + data[len(EBML):] if index == 0 else data


def virtual(start, end, salt):
    """Bytes of an imaginary file of any size, without storing it."""
    while start < end:
        index, offset = divmod(start, BLOCK)
        chunk = block(index, salt)[offset:offset + min(end - start, BLOCK - offset)]
        start += len(chunk)
        yield chunk


class Handler(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"
    media = None

    def log_message(self, *args): pass

    def reply(self, status, body=b"", headers=None):
        if isinstance(body, (dict, list)):
            body, headers = json.dumps(body).encode(), {"Content-Type": "application/json", **(headers or {})}
        self.send_response(status)
        for name, value in (headers or {}).items(): self.send_header(name, value)
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def body(self):
        return parse_qs(self.rfile.read(int(self.headers.get("Content-Length") or 0)).decode())

    def file(self, name, ranges=True):
        size, path = None, None
        match = re.match(r"virtual-(\d+)", name)
        if match: size = int(match[1])
        elif self.media and os.path.isfile(os.path.join(self.media, os.path.basename(name))):
            path = os.path.join(self.media, os.path.basename(name)); size = os.path.getsize(path)
        else: return self.reply(404, b"<html>Not found</html>", {"Content-Type": "text/html"})
        start, end, status = 0, size, 200
        wanted = re.match(r"bytes=(\d+)-(\d*)", self.headers.get("Range") or "")
        if ranges and wanted:
            start = int(wanted[1]); end = min(size, int(wanted[2]) + 1 if wanted[2] else size)
            if start >= size: return self.reply(416, headers={"Content-Range": f"bytes */{size}"})
            status = 206
        self.send_response(status)
        self.send_header("Content-Type", "application/octet-stream")
        self.send_header("Content-Length", str(end - start))
        if ranges: self.send_header("Accept-Ranges", "bytes")
        if status == 206: self.send_header("Content-Range", f"bytes {start}-{end - 1}/{size}")
        self.end_headers()
        budget = None
        with lock:
            if state["failures"] > 0 and end - start > 8192:
                state["failures"] -= 1; budget = state["fail_after"]
        def chunks():
            if path is None: yield from virtual(start, end, state["salt"]); return
            with open(path, "rb") as handle:
                handle.seek(start); left = end - start
                while left > 0:
                    data = handle.read(min(65536, left)); left -= len(data); yield data
        sent = 0
        for data in chunks():
            if state["offline"] or (budget is not None and sent + len(data) > budget):
                self.close_connection = True; self.connection.close(); return
            if state["delay"]: time.sleep(state["delay"])
            self.wfile.write(data); sent += len(data)

    def handle_one_request(self):
        try: super().handle_one_request()
        except (ConnectionError, BrokenPipeError, ValueError, OSError): self.close_connection = True

    def do_POST(self): self.route()
    def do_GET(self): self.route()

    def route(self):
        url = urlparse(self.path); path = unquote(url.path); query = {k: v[0] for k, v in parse_qs(url.query).items()}
        if path == "/control":
            with lock:
                for key, value in query.items():
                    if key == "expire": state["ticket"] += 1
                    elif key == "clear": state["requests"] = []
                    else: state[key] = json.loads(value)
            return self.reply(200, {"ok": True})
        if path == "/requests": return self.reply(200, state["requests"])
        if path == "/sha":
            digest = hashlib.sha256()
            for data in virtual(0, int(query["size"]), state["salt"]): digest.update(data)
            return self.reply(200, {"sha256": digest.hexdigest()})
        if state["offline"]:
            self.close_connection = True; self.connection.close(); return
        with lock: state["requests"].append({"path": url.path, "auth": self.headers.get("Authorization"), "range": self.headers.get("Range")})
        host = f"http://{self.headers['Host']}"
        if path.startswith("/resolve/"):
            if not state["resolvable"]: return self.reply(302, headers={"Location": f"{host}/videos/download_failed_v3.mp4"})
            return self.reply(302, headers={"Location": f"{host}/dl/{state['ticket']}/{path.rsplit('/', 1)[1]}"})
        if path.startswith("/dl/"):
            _, _, ticket, name = path.split("/", 3)
            if int(ticket) != state["ticket"]: return self.reply(404, b"<html>Expired</html>", {"Content-Type": "text/html"})
            return self.file(name)
        if path.startswith("/file/"): return self.file(path[6:])
        if path.startswith("/named/"): return self.file(f"virtual-{path.split('/')[2]}")  # /named/<size>/<any name>
        if path.startswith("/norange/"): return self.file(path[9:], ranges=False)
        if path.startswith("/html/"): return self.reply(200, b"<html><body>Please log in</body></html>", {"Content-Type": "text/html; charset=utf-8"})
        if path.startswith("/lying/"): return self.reply(200, b"<!DOCTYPE html><html><body>Error page sent as video</body></html>", {"Content-Type": "video/x-matroska"})
        if path.startswith("/json/"): return self.reply(200, {"error": "nope"})
        if path.startswith("/loop/"): return self.reply(302, headers={"Location": f"{host}/loop/again.mkv"})
        if path.startswith("/evil/"): return self.reply(302, headers={"Location": "http://192.168.1.1/admin.mkv"})
        if path.startswith("/status/"): return self.reply(int(path.split("/")[2]), b"")
        if path.startswith("/rest/1.0/"): return self.debrid(path[10:], host, query)
        self.reply(404, b"")

    def debrid(self, path, host, query):
        form = self.body() if self.command == "POST" else {}
        if path == "unrestrict/check": return self.reply(200, {"host": "example", "supported": 1 if "good" in form["link"][0] else 0})
        if self.headers.get("Authorization") != f"Bearer {TOKEN}": return self.reply(401, {"error": "bad_token", "error_code": 8})
        with lock:
            if state["limited"] > 0:
                state["limited"] -= 1; return self.reply(429, {"error": "too_many_requests", "error_code": 34})
        name = "virtual-3000000.mkv"; direct = f"{host}/dl/{state['ticket']}/{name}"
        entry = {"id": "A1", "filename": name, "filesize": 3000000, "link": "https://real-debrid.com/d/STABLE", "download": direct}
        if path == "user": return self.reply(200, {"id": 1, "username": "synthetic", "email": "a@example.com", "type": "premium", "premium": 86400, "expiration": "2030-01-01T00:00:00.000Z"})
        if path == "unrestrict/link":
            if "STABLE" in form["link"][0]: return self.reply(200, entry)
            return self.reply(503, {"error": "unavailable_file", "error_code": 24})
        if path == "downloads": return self.reply(200, [entry]) if query.get("page") == "1" else self.reply(204)
        if path == "torrents": return self.reply(200, [{"id": "T1", "filename": "Pack", "hash": "a" * 40, "status": "downloaded", "links": ["https://real-debrid.com/d/ONE", "https://real-debrid.com/d/STABLE"]}])
        if path == "torrents/info/T1": return self.reply(200, {"id": "T1", "filename": "Pack", "hash": "a" * 40, "status": "downloaded",
            "files": [{"id": 1, "path": "/Pack/Example.Series.S01E01.mkv", "bytes": 5, "selected": 1}, {"id": 2, "path": "/Pack/readme.txt", "bytes": 1, "selected": 0}, {"id": 3, "path": "/Pack/Example.Series.S01E02.mkv", "bytes": 3000000, "selected": 1}],
            "links": ["https://real-debrid.com/d/ONE", "https://real-debrid.com/d/STABLE"]})
        self.reply(404, {"error": "unknown_ressource", "error_code": 7})


if __name__ == "__main__":
    parser = argparse.ArgumentParser(); parser.add_argument("--port", type=int, default=0); parser.add_argument("--media")
    options = parser.parse_args(); Handler.media = options.media
    server = ThreadingHTTPServer(("127.0.0.1", options.port), Handler); server.daemon_threads = True
    print("READY", server.server_address[1], flush=True)
    server.serve_forever()
