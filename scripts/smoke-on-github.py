#!/usr/bin/env python3
"""Opens a release's app on one of GitHub's Apple silicon Macs (.github/workflows/smoke.yml) and fails if it doesn't stay up.
GitHub often has no such Mac: a run that isn't started within a few minutes is taken back and asked for again, for up to an hour.
  scripts/smoke-on-github.py <macos-26 | macos-15> <release run id> <commit>
Needs gh, signed in or with GH_TOKEN; run by release.yml."""
import json, os, subprocess, sys, time

REPO = os.environ.get("GITHUB_REPOSITORY", "cullen-b/valerie")
QUEUE, TRIES = 4 * 60, 15  # seconds that one run may wait for a Mac, and how many runs to ask for


def gh(*args, check=True):
    for left in (3, 2, 1, 0):  # GitHub's API has short outages of its own
        r = subprocess.run(["gh", *args, "--repo", REPO] if args[0] != "api" else ["gh", *args], capture_output=True, text=True)
        if r.returncode == 0 or not check:
            return r.stdout
        if not left:
            sys.exit(f"::error::gh {' '.join(args[:3])}: {r.stderr.strip()}")
        time.sleep(10)


def state(run):
    r = json.loads(gh("run", "view", run, "--json", "status,conclusion,url,jobs"))
    # The first step starts only on a Mac; a run that never got one has none.
    r["ran"] = any(s.get("status") != "queued" for j in r["jobs"] for s in j.get("steps") or [])
    return r


def main():
    system, release, sha = sys.argv[1:4]
    for n in range(1, TRIES + 1):
        ask = f"{release}-{os.environ.get('GITHUB_RUN_ATTEMPT', '1')}-{n}-{int(time.time())}"
        gh("workflow", "run", "smoke.yml", "--ref", "main", "-f", f"os={system}", "-f", f"run={release}", "-f", f"sha={sha}", "-f", f"ask={ask}")
        run, asked = None, time.time()
        while True:
            time.sleep(8)
            waited = time.time() - asked
            if not run:
                runs = json.loads(gh("run", "list", "--workflow", "smoke.yml", "--limit", "30", "--json", "databaseId,displayTitle"))
                run = next((str(r["databaseId"]) for r in runs if r["displayTitle"].endswith(ask)), None)
                if not run and waited > QUEUE:
                    break
                continue
            now = state(run)
            if now["status"] == "completed":
                if now["conclusion"] == "success":
                    print(f"{system}: the app stays up ({now['url']})")
                    return
                if now["ran"] and now["conclusion"] != "cancelled":
                    sys.exit(f"::error::the app didn't stay up on {system}: {now['url']}")
                break
            if not now["ran"] and waited > QUEUE:
                gh("run", "cancel", run, check=False)
                break
        print(f"{system}: GitHub had no Mac for it (try {n} of {TRIES})", flush=True)
    sys.exit(f"::error::GitHub had no {system} Mac for an hour. Nothing was published; run the release again later.")


main()
