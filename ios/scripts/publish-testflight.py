#!/usr/bin/env python3
"""Gives the public TestFlight link the newest uploaded build: adds it to the group "Public" and asks Apple's beta review for it.

.github/workflows/testflight-public.yml runs this every night. It builds nothing. Builds uploaded with TESTFLIGHT_INTERNAL=1 are left out.
  ios/scripts/publish-testflight.py [--dry-run]
Reads ASC_KEY (the .p8's text), ASC_KEY_ID and ASC_ISSUER from the environment.
"""
import base64
import json
import os
import subprocess
import sys
import tempfile
import time
import urllib.error
import urllib.parse
import urllib.request

APP = "6849610792"
GROUP = "Public"
IN_REVIEW = {"WAITING_FOR_BETA_REVIEW", "IN_BETA_REVIEW"}
APPROVED = {"BETA_APPROVED", "READY_FOR_BETA_TESTING", "IN_BETA_TESTING"}


class AppleError(Exception):
    def __init__(self, status, body):
        super().__init__(f"Apple answered {status}: {body[:1500]}")
        self.status, self.body = status, body


def b64(data):
    return base64.urlsafe_b64encode(data).rstrip(b"=").decode()


def raw_signature(der):
    """OpenSSL's DER signature as the 64 bytes that a token carries."""
    out, at = b"", 2
    for _ in range(2):
        size = der[at + 1]
        out += int.from_bytes(der[at + 2 : at + 2 + size], "big").to_bytes(32, "big")
        at += 2 + size
    return out


def token():
    now = int(time.time())
    head = {"alg": "ES256", "kid": os.environ["ASC_KEY_ID"], "typ": "JWT"}
    claims = {"iss": os.environ["ASC_ISSUER"], "iat": now, "exp": now + 900, "aud": "appstoreconnect-v1"}
    text = ".".join(b64(json.dumps(part).encode()) for part in (head, claims))
    with tempfile.NamedTemporaryFile("w", suffix=".p8") as key:  # only this user can read it
        key.write(os.environ["ASC_KEY"])
        key.flush()
        der = subprocess.run(["openssl", "dgst", "-sha256", "-sign", key.name], input=text.encode(), capture_output=True, check=True).stdout
    return f"{text}.{b64(raw_signature(der))}"


def apple(method, path, body=None, **query):
    url = f"https://api.appstoreconnect.apple.com/v1/{path}" + (f"?{urllib.parse.urlencode(query)}" if query else "")
    request = urllib.request.Request(url, method=method, data=json.dumps(body).encode() if body else None)
    request.add_header("Authorization", f"Bearer {TOKEN}")
    request.add_header("Content-Type", "application/json")
    try:
        with urllib.request.urlopen(request, timeout=60) as answer:
            text = answer.read()
    except urllib.error.HTTPError as error:
        raise AppleError(error.code, error.read().decode(errors="replace")) from None
    return json.loads(text) if text else {}


def state(build):
    return apple("GET", f"builds/{build['id']}/buildBetaDetail")["data"]["attributes"]["externalBuildState"]


def notes(build):
    return apple("GET", f"builds/{build['id']}/betaBuildLocalizations")["data"]


def copy_notes(old, new):
    """What to Test, from the build that the link gives out now, when the new one has none."""
    there = {n["attributes"]["locale"]: n for n in notes(new)}
    for note in notes(old):
        locale, text = note["attributes"]["locale"], note["attributes"]["whatsNew"]
        if not text or (locale in there and there[locale]["attributes"]["whatsNew"]):
            continue
        if locale in there:
            data = {"type": "betaBuildLocalizations", "id": there[locale]["id"], "attributes": {"whatsNew": text}}
            apple("PATCH", f"betaBuildLocalizations/{there[locale]['id']}", {"data": data})
        else:
            build = {"build": {"data": {"type": "builds", "id": new["id"]}}}
            data = {"type": "betaBuildLocalizations", "attributes": {"locale": locale, "whatsNew": text}, "relationships": build}
            apple("POST", "betaBuildLocalizations", {"data": data})


def main():
    dry = "--dry-run" in sys.argv[1:]
    group = next(g for g in apple("GET", f"apps/{APP}/betaGroups", limit=50)["data"] if g["attributes"]["name"] == GROUP)
    ready = {"filter[app]": APP, "filter[expired]": "false", "filter[processingState]": "VALID", "sort": "-uploadedDate"}
    builds = apple("GET", "builds", **ready, **{"filter[buildAudienceType]": "APP_STORE_ELIGIBLE", "limit": 1})["data"]
    if not builds:
        print("No uploaded build may go to the public link.")
        return
    new, number = builds[0], builds[0]["attributes"]["version"]
    public = apple("GET", "builds", **ready, **{"filter[betaGroups]": group["id"], "limit": 10})["data"]
    now = state(new)
    print(f"Newest build: {number} ({now}). In the group: {', '.join(b['attributes']['version'] for b in public) or 'none'}.")
    has = any(b["id"] == new["id"] for b in public)
    if has and now in IN_REVIEW | APPROVED:
        print("Nothing to do.")
        return
    if now == "BETA_REJECTED":
        sys.exit(f"Apple's beta review rejected build {number}: see App Store Connect.")
    waiting = [b["attributes"]["version"] for b in public if b["id"] != new["id"] and state(b) in IN_REVIEW]
    if waiting:
        print(f"Apple still reviews build {waiting[0]}, and takes one at a time. The next run tries again.")
        return
    if dry:
        print(f"Would give build {number} to the group {GROUP} and ask for its review.")
        return
    if public:
        copy_notes(public[0], new)
    if not has:
        apple("POST", f"betaGroups/{group['id']}/relationships/builds", {"data": [{"type": "builds", "id": new["id"]}]})
    if state(new) not in IN_REVIEW | APPROVED:
        build = {"build": {"data": {"type": "builds", "id": new["id"]}}}
        apple("POST", "betaAppReviewSubmissions", {"data": {"type": "betaAppReviewSubmissions", "relationships": build}})
    print(f"Build {number} is in the group {GROUP}: {state(new)}. The link gives it out as soon as Apple approves it.")


if __name__ == "__main__":
    TOKEN = token()
    try:
        main()
    except AppleError as error:
        sys.exit(str(error))
