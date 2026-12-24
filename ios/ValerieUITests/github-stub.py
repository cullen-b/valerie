#!/usr/bin/env python3
"""Pretends to be the part of GitHub that sync uses, with a folder as the repo: github-stub.py <folder> <port>.
Tokens are github_pat_<name> with underscores up to the length of a real one. The names: "good" works, "readonly" can't save, "flaky" fails to save the first time, "norepos" reaches nothing, "two" reaches two repos, "wrong" reaches one that isn't Valerie's, "empty" one with nothing in it, "closed" may not read what's in it, anything else is refused.
"Sign In With GitHub" works too, once you press Authorize on its page for the code: it gives "good" in the shape of an app's sign-in.
It also has the pages for making a token, with GitHub's addresses and words: any name and password signs you in, and the token you get is "good"."""
import base64, hashlib, json, pathlib, re, sys
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

root, repo = pathlib.Path(sys.argv[1]), "/repos/someone/valerie-sync"
failed, allowed = [], []
sha = lambda data: hashlib.sha1(data).hexdigest()
tokens = "/settings/personal-access-tokens"
style = "body{font:17px system-ui;margin:20px}input,button{font:inherit;display:block;margin:6px 0 18px;padding:8px}"
page = lambda body: f"<!doctype html><meta name=viewport content='width=device-width'><style>{style}</style><p>Pretend GitHub</p>{body}".encode()
login = page("""<h1>Sign in to GitHub</h1><form method=post action=/session><label>Username <input name=login></label>
<label>Password <input name=password type=password></label><button>Sign in</button></form>""")
form = page(f"""<h1>New fine-grained personal access token</h1><form method=post action={tokens}><label>Token name <input name=name></label>
<h2>Repository access</h2><label><input type=radio name=r checked>Public repositories</label><label><input type=radio name=r>All repositories</label>
<label><input type=radio name=r>Only select repositories</label><h2>Permissions</h2><p>Contents: Read and write</p><button>Generate token</button></form>
<script>document.forms[0].name.value = new URLSearchParams(location.search).get("name")</script>""")
device = page("<h1>Device Activation</h1><form method=post action=/login/device><label>Code <input name=code></label><button>Authorize Valerie</button></form>")
made = page(f"""<h1>Fine-grained personal access tokens</h1><p>Make sure to copy your personal access token now as you will not be able to see this again.</p>
<input id=t readonly value="github_pat_good{'_' * 40}">
<button onclick="t.select();document.execCommand('copy');this.textContent='Copied!'">Copy token</button>""")


class GitHub(BaseHTTPRequestHandler):
    def reply(self, code, body, headers={}):
        data = body if isinstance(body, bytes) else json.dumps(body).encode()
        self.send_response(code)
        for k, v in headers.items():
            self.send_header(k, v)
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)

    def token(self):
        return re.sub("^Bearer (github_pat_|gho_)", "", self.headers.get("Authorization") or "").strip("_")

    def website(self, path):
        html = {"Content-Type": "text/html; charset=utf-8"}
        if path == "/login":
            return self.reply(200, login, html)
        if "in=1" not in (self.headers.get("Cookie") or ""):
            return self.reply(302, b"", {"Location": "/login?return_to=" + path})
        self.reply(200, form if path.endswith("/new") else made, html)

    def do_POST(self):
        self.rfile.read(int(self.headers.get("Content-Length") or 0))
        if self.path == "/login/device/code":
            allowed.clear()
            address = f"http://{self.headers['Host']}/login/device"
            return self.reply(200, {"device_code": "d", "user_code": "C0DE-1234", "verification_uri": address, "expires_in": 900, "interval": 1})
        if self.path == "/login/oauth/access_token":
            return self.reply(200, {"access_token": "gho_good" + "_" * 40} if allowed else {"error": "authorization_pending"})
        if self.path == "/login/device":
            allowed.append(True)
            return self.reply(200, page("<h1>Congratulations, you're all set!</h1>"), {"Content-Type": "text/html; charset=utf-8"})
        if self.path == "/session":
            return self.reply(302, b"", {"Location": tokens + "/new?name=Valerie", "Set-Cookie": "in=1; Path=/"})
        self.reply(302, b"", {"Location": tokens})

    def do_GET(self):
        path, token = self.path.split("?")[0], self.token()
        if path == "/login/device":
            return self.reply(200, device, {"Content-Type": "text/html; charset=utf-8"})
        if path == "/login" or path.startswith(tokens):
            return self.website(path)
        if token not in ("good", "readonly", "flaky", "norepos", "two", "wrong", "empty", "closed"):
            return self.reply(401, {})
        files = {str(p.relative_to(root)): p.read_bytes() for p in root.rglob("*") if p.is_file()}
        devices = [{"path": n[8:], "type": "blob", "sha": sha(d)} for n, d in files.items() if n.startswith("devices/")]
        tree = sha(json.dumps(devices).encode())
        if path == "/user/repos":
            repos = {"norepos": [], "two": ["someone/notes", "someone/settings"], "wrong": ["someone/notes"]}.get(token, ["someone/notes", "someone/valerie-sync"])
            return self.reply(200, [{"full_name": "someone/site", "private": False}] + [{"full_name": r, "private": True} for r in repos])
        if path in ("/repos/someone/notes/git/trees/main", "/repos/someone/settings/git/trees/main"):
            return self.reply(200, {"tree": [{"path": "README.md", "type": "blob", "sha": "0"}]})
        if path == f"{repo}/git/trees/main":
            if token in ("empty", "closed"):
                return self.reply(409 if token == "empty" else 403, {})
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
        file.parent.mkdir(exist_ok=True)
        file.write_bytes(data)
        self.reply(200, {"content": {"sha": sha(data)}})


ThreadingHTTPServer(("127.0.0.1", int(sys.argv[2])), GitHub).serve_forever()
