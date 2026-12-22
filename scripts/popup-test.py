#!/usr/bin/env python3
"""Checks that an agent can finish a sign-in in every kind of pop-up window a site opens (sized, slow, without a size,
blank, posted to, nested, asking to confirm), clicked for real, by key and by script. Uses scripts/test-copy.sh.
The pop-ups are real windows, so run it on another Mac: mbp2 sh -c "cargo build && python3 scripts/popup-test.py"."""
import http.server
import json
import re
import subprocess
import threading
import time

P = "http://localhost:8124"
SIZE = "width=460,height=600"
KINDS = {
    "sized": f"window.open('{P}/ok','a','{SIZE}')",
    "delayed": f"setTimeout(()=>window.open('{P}/ok','a','{SIZE}'),2500)",
    "after_fetch": f"fetch('/slow').then(()=>window.open('{P}/ok','a','{SIZE}'))",
    "no_size_oauth": f"window.open('{P}/ok?client_id=a&redirect_uri=b&response_type=code')",
    "blank_no_size": f"const w=window.open('');setTimeout(()=>w.location='{P}/ok',500)",
    "open_nothing": f"const w=window.open();setTimeout(()=>w.location='{P}/ok',500)",
    "blank_sized": f"const w=window.open('about:blank','a','{SIZE}');setTimeout(()=>w.location='{P}/ok',500)",
    "written_in": f"const w=window.open('','a','{SIZE}');w.document.write('<title>Written</title><button onclick=\"opener.postMessage(1,`*`);window.close()\">Allow</button>')",
    "form_post": f"window.open('about:blank','fp','{SIZE}');const f=document.createElement('form');f.method='POST';f.action='{P}/ok';f.target='fp';document.body.append(f);f.submit()",
    "confirming": f"window.open('{P}/confirm','a','{SIZE}')",
    "nested": f"window.open('{P}/nest','a','{SIZE}')",
}
OPENER = (
    "<title>Opener</title><p id=o>signed out</p><script>addEventListener('message',e=>{o.textContent='signed in'})</script>"
    + "".join(f'<button id={k} onclick="{v.replace(chr(34), "&quot;")}">{k}</button>' for k, v in KINDS.items())
    + f"<iframe src='{P}/frame' style='position:fixed;left:0;top:400px;width:300px;height:100px;border:0'></iframe>"
)
# window.close(): in an onclick, a bare close() is document.close().
ALLOW = """<title>Consent</title><button onclick="if(%s){opener.postMessage(1,'*');setTimeout(()=>window.close(),300)}">Allow</button>"""
PAGES = {
    "/ok": ALLOW % "event.isTrusted",
    "/confirm": ALLOW % "confirm('Sure?')",
    "/nest": f"""<title>Outer</title><script>addEventListener('message',()=>{{opener.postMessage(1,'*');window.close()}})</script>
        <button onclick="window.open('{P}/ok','b','width=400,height=500')">Choose provider</button>""",
    "/frame": """<body style="margin:0"><button style="width:300px;height:100px" onclick="parent.postMessage(1,'*')">Continue as Ann</button>""",
}


class Handler(http.server.BaseHTTPRequestHandler):
    def do_GET(self):
        path = self.path.split("?")[0]
        if path == "/slow":
            time.sleep(1.5)
        self.send_response(200)
        self.send_header("Content-Type", "text/html")
        self.end_headers()
        self.wfile.write(PAGES.get(path, OPENER).encode())

    def do_POST(self):
        self.rfile.read(int(self.headers.get("Content-Length", 0)))
        self.do_GET()

    def log_message(self, *args):
        pass


calls = []


def call(tool, **args):
    r = subprocess.run(["scripts/test-copy.sh", "call", tool, json.dumps(args)], capture_output=True, text=True)
    out = (r.stdout + r.stderr).strip()
    calls.append(f">>> {tool} {args}\n{out[:600]}")
    return out


def popups():
    return [t["tab"] for t in json.loads(call("list_tabs", limit=200)) if t.get("section") == "popup"]


def wait_for(check, seconds=5):
    until = time.time() + seconds
    while not (found := check()) and time.time() < until:
        time.sleep(0.25)
    return found


def click(tab, kind):
    call("click", tab=tab, selector=f"#{kind}")


def enter(tab, kind):
    call("eval_js", tab=tab, script=f"document.getElementById('{kind}').focus()")
    call("press_key", tab=tab, key="Enter")


def script(tab, kind):
    call("eval_js", tab=tab, script=f"document.getElementById('{kind}').click()")


def signed_in(tab):
    return "signed in" in call("eval_js", tab=tab, script="return o.textContent")


def run(kind, press, hidden=True):
    calls.clear()
    where = {"hidden": True} if hidden else {"activate": True}
    tab = json.loads(call("open_tab", url="http://127.0.0.1:8123/", **where))["tab"]
    call("wait_for", tab=tab, text="signed out")
    press(tab, kind)
    if ids := wait_for(popups):
        wait_for(lambda: re.search("Allow|provider", call("snapshot", tab=ids[-1])))
        if kind == "nested":
            call("click", tab=ids[-1], text="Choose provider")
            ids = wait_for(lambda: len(p := popups()) > 1 and p) or ids
        call("click", tab=ids[-1], text="Allow", **({"dialog": "accept"} if kind == "confirming" else {}))
    ok = bool(wait_for(lambda: signed_in(tab) and not popups()))
    print("PASS" if ok else "FAIL", kind, press.__name__, "hidden" if hidden else "visible", flush=True)
    if not ok:
        print("\n".join(calls))
    for left in [*popups(), tab]:
        call("close_tab", tab=left)
    return ok


def main():
    for port in (8123, 8124):
        threading.Thread(target=http.server.ThreadingHTTPServer(("", port), Handler).serve_forever, daemon=True).start()
    subprocess.run(["scripts/test-copy.sh", "up"], check=True)
    try:
        results = [run(k, click) for k in KINDS]
        results += [run(k, press) for k in ("sized", "delayed", "no_size_oauth") for press in (enter, script)]
        results += [run(k, press, hidden=False) for k in ("sized", "delayed", "no_size_oauth") for press in (click, script)]
        # A sign-in another site embeds in the page: its buttons can't be listed, but a click at a spot reaches them.
        tab = json.loads(call("open_tab", url="http://127.0.0.1:8123/", hidden=True))["tab"]
        time.sleep(1)
        call("click", tab=tab, x=150, y=450)
        results.append(bool(wait_for(lambda: signed_in(tab))))
        print("PASS" if results[-1] else "FAIL", "embedded frame by x and y")
    finally:
        subprocess.run(["scripts/test-copy.sh", "down"])
    print(f"{sum(results)} of {len(results)} passed")
    return 0 if all(results) else 1


if __name__ == "__main__":
    raise SystemExit(main())
