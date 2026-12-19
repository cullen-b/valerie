#!/usr/bin/env python3
"""Pretends to be the part of GitHub's API that sync uses, with a folder as the repo: github-stub.py <folder> <port>.
Tokens are github_pat_<name> with underscores up to the length of a real one. The names: "good" works, "readonly" can't save, "flaky" fails to save the first time, "norepos" reaches nothing, "two" reaches two repos, anything else is refused."""
import base64, hashlib, json, pathlib, sys
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

root, repo = pathlib.Path(sys.argv[1]), "/repos/someone/valerie-sync"
failed = []
sha = lambda data: hashlib.sha1(data).hexdigest()


class GitHub(BaseHTTPRequestHandler):
    def reply(self, code, body):
        data = body if isinstance(body, bytes) else json.dumps(body).encode()
        self.send_response(code)
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)

    def token(self):
        return (self.headers.get("Authorization") or "").removeprefix("Bearer github_pat_").strip("_")

    def do_GET(self):
        path, token = self.path.split("?")[0], self.token()
        if token not in ("good", "readonly", "flaky", "norepos", "two"):
            return self.reply(401, {})
        files = {str(p.relative_to(root)): p.read_bytes() for p in root.rglob("*") if p.is_file()}
        devices = [{"path": n[8:], "type": "blob", "sha": sha(d)} for n, d in files.items() if n.startswith("devices/")]
        tree = sha(json.dumps(devices).encode())
        if path == "/user/repos":
            repos = {"norepos": [], "two": ["someone/notes", "someone/settings"]}.get(token, ["someone/notes", "someone/valerie-sync"])
            return self.reply(200, [{"full_name": "someone/site", "private": False}] + [{"full_name": r, "private": True} for r in repos])
        if path == f"{repo}/git/trees/main":
            top = [{"path": n, "type": "blob", "sha": sha(d)} for n, d in files.items() if "/" not in n]
            return self.reply(200, {"tree": top + [{"path": "devices", "type": "tree", "sha": tree}]})
        if path == f"{repo}/git/trees/{tree}":
            return self.reply(200, {"tree": devices})
        for name, data in files.items():
            if path == f"{repo}/git/blobs/{sha(data)}":
                return self.reply(200, data)
            if path == f"{repo}/contents/{name}":
                return self.reply(200, {"sha": sha(data)})
        self.reply(404, {})

    def do_PUT(self):
        body = json.loads(self.rfile.read(int(self.headers["Content-Length"])))
        if self.token() == "flaky" and not failed:
            failed.append(True)
            return self.reply(500, {})
        if self.token() not in ("good", "flaky"):
            return self.reply(403, {})
        file = root / self.path.removeprefix(f"{repo}/contents/")
        data = base64.b64decode(body["content"])
        file.write_bytes(data)
        self.reply(200, {"content": {"sha": sha(data)}})


ThreadingHTTPServer(("127.0.0.1", int(sys.argv[2])), GitHub).serve_forever()
