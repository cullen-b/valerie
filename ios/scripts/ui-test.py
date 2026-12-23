#!/usr/bin/env python3
"""The one way to run the iPhone app's tests. Requests from all agents wait in a queue on this Mac and run together on mbp2:
one build, each kind of device started once, and everybody gets their own results. Uses the last commit, never unfinished edits,
except the files you name.

  ios/scripts/ui-test.py -d 17e TouchTests/testReorderTabs          one test on one device (runs before bigger requests)
  ios/scripts/ui-test.py -d closed,open,17e,pad ShapeTests --core   a class on every shape, and the core tests
  ios/scripts/ui-test.py -d 17e --files ios/ValerieKit/Sources/ValerieUI/Browser.swift -- ShapeTests
                                                                    the last commit plus these files as they are in this folder now
  ios/scripts/ui-test.py -d 17e --patch my.patch ShapeTests         the last commit plus a patch (git diff HEAD)
  ios/scripts/ui-test.py --submit -d 17e ShapeTests                 only asks, prints the id and ends
  ios/scripts/ui-test.py --wait ID                                  waits for that result and prints it; as often as you like, for a week
  ios/scripts/ui-test.py --cancel ID                                takes back a request that hasn't started
  ios/scripts/ui-test.py --status                                   what waits and what runs, with ids

A request stays in the queue when the command that asked is stopped: --wait gets its result, and asking for exactly the same
again joins the one that still waits. One that hasn't started after 12 hours is dropped.
When a test fails, it runs once more, and then without your change and with each change alone, to find out whose it is.
Exit: 0 everything passed, if need be with your change alone (skipped tests are listed), 1 something failed or didn't run, 2 it doesn't build, 64 wrong use."""
import argparse, concurrent.futures, contextlib, fcntl, json, os, pathlib, re, shutil, signal, socket, subprocess, sys, tempfile, threading, time

# name: (device type, the runtime's version, hinge angle, display for screenshots). The tests know a Duo by the name's start.
DEVICES = {
    "closed": ("iPhone Duo", 0, "1"),
    "open": ("iPhone Duo", 180, "3"),
    "17e": ("iPhone 17e", None, None),
    "pad": ("iPad Pro 11-inch (M5)", None, None),
}
# Two at once on macOS 27.3 left 38% of mbp2's memory free, and each test took about 1.5 times as long.
# One since 2026-12-23: mbp2 hung with more, and the owner asked for few.
LANES = int(os.environ.get("VALERIE_TEST_LANES", "1"))  # simulators at once; each one more also needs ROOM free
ROOM = 35  # free memory, in percent, that another simulator needs beside a running one
SHARD = 10  # tests for one device that make it worth another simulator of the same kind
EXPIRES = 12 * 3600  # seconds after which a request that never started is dropped
WAIT = 30 * 60  # seconds that a bigger request waits at most while quick ones go first
QUICK = 3  # a request with at most this many tests on one device goes before bigger ones
HOME = pathlib.Path.home() / "Library/Caches/valerie-ui-tests"
QUEUE, RUNS = HOME / "queue", HOME / "runs"
PAUSED = HOME / "paused"  # while this file is there, nothing starts; what was asked keeps its place
REPO = pathlib.Path(__file__).resolve().parents[2]


def say(*words):
    print(time.strftime("%H:%M:%S"), *words, flush=True)


def alive(pid):
    try:
        os.kill(pid, 0)
        return True
    except ProcessLookupError:
        return False
    except PermissionError:
        return True


def matches(selection, test):
    return test == selection or test.startswith(selection + "/")


# ---- On this Mac: the queue ----


def git(*args, env=None, data=None, check=True):
    return subprocess.run(["git", "-C", str(REPO), *args], input=data, capture_output=True, check=check, env={**os.environ, **(env or {})})


def tree(base, patches):
    """The commit plus the patches, made beside the shared folder and its index. Says which patches didn't fit."""
    with tempfile.TemporaryDirectory() as tmp:
        env = {"GIT_INDEX_FILE": f"{tmp}/index"}
        git("read-tree", base, env=env)
        refused = {}
        for who, patch in patches.items():
            before = git("write-tree", env=env).stdout.decode().strip()
            done = git("apply", "--cached", "--3way", "--whitespace=nowarn", "-", env=env, data=patch, check=False)
            if done.returncode:
                refused[who] = done.stderr.decode().strip()
                os.unlink(f"{tmp}/index")  # a half-applied patch leaves conflicts in it
                git("read-tree", before, env=env)
        return git("write-tree", env=env).stdout.decode().strip(), refused


def patch_of(files):
    with tempfile.TemporaryDirectory() as tmp:
        env = {"GIT_INDEX_FILE": f"{tmp}/index"}
        git("read-tree", "HEAD", env=env)
        git("add", "-f", "-A", "--", *files, env=env)
        return git("diff", "--cached", "--binary", "HEAD", env=env).stdout


def held():
    """Ids of the requests that a running batch holds."""
    ids = set()
    for lane in ("", "-core"):
        try:
            now = json.loads((HOME / f"running{lane}.json").read_text())
        except (OSError, ValueError):
            continue
        if alive(now["pid"]):
            ids |= set(now.get("ids", []))
    return ids


def pending():
    found, busy = [], held()
    for f in sorted(QUEUE.glob("*/request.json")):
        if (f.parent / "result.json").exists():
            continue
        try:
            request = json.loads(f.read_text())
            patch = (f.parent / "patch").read_bytes()
        except (OSError, ValueError):
            continue  # just taken away, or still being written
        if request["id"] not in busy and time.time() - f.stat().st_mtime > EXPIRES:
            answer({"folder": f.parent}, 1, "Dropped: it waited 12 hours without starting. Nothing is known about your tests.")
            continue
        found.append(request | {"folder": f.parent, "patch": patch})
    return found


def is_quick(r):
    return len(r["devices"]) == 1 and not r["core"] and 0 < len(r["tests"]) <= QUICK and all("/" in t for t in r["tests"])


def core_only(r):
    return r["core"] and not r["devices"]


def choose(requests):
    """Quick ones first, unless a bigger one has waited half an hour: then everything that waits."""
    quick = [r for r in requests if is_quick(r)]
    oldest = min((r["folder"].stat().st_mtime for r in requests if not is_quick(r)), default=time.time())
    return quick if quick and time.time() - oldest < WAIT else requests


def remote(name, what, plan):
    """Runs the plan, {device: [tests]}, on mbp2 with that tree. Returns what worker() found."""
    job = RUNS / name
    while job.exists():  # two batches in one second
        job = job.with_name(job.name + "+")
    (job / "job").mkdir(parents=True)
    tar = subprocess.Popen(["git", "-C", str(REPO), "archive", what, "ios", "config", "src/config.rs", "ui/content.js", ":(exclude)ios/screenshots"], stdout=subprocess.PIPE)
    subprocess.run(["tar", "-x", "-C", str(job / "job")], stdin=tar.stdout, check=True)
    if tar.wait():
        raise RuntimeError("git archive failed")
    # This script itself, and not the one in the commit, which may be older.
    for f in ("ui-test.py", "hinge_helper.m", "demo-sync"):
        src, to = REPO / "ios/scripts" / f, job / "job" / f
        shutil.copytree(src, to) if src.is_dir() else shutil.copy(src, to)
    (job / "job/plan.json").write_text(json.dumps({"plan": plan, "lanes": LANES}))
    said = False
    while True:
        with open(job / "mbp2.log", "w") as log:
            code = subprocess.run(["mbp2", "--pull", "out", "python3", "ui-test.py", "--worker"], cwd=job / "job", stdout=log, stderr=log).returncode
        if code != 75:
            break
        if not said:
            say("mbp2 can't take the job yet, trying again:", (job / "mbp2.log").read_text().strip()[-200:])
            said = True
        time.sleep(30)
    out = job / "job/out"
    if not (out / "results.json").exists():
        raise RuntimeError(f"no results from mbp2 (exit {code}), see {job / 'mbp2.log'}:\n" + (job / "mbp2.log").read_text()[-1500:])
    out.rename(job / "out")
    shutil.rmtree(job / "job")
    return json.loads((job / "out/results.json").read_text())


def failed(found, plan):
    """What failed: {device: [tests]}. Tests that never ran say nothing about a change, so they aren't run again to find one."""
    bad = {}
    for device in plan:
        names = [t for t, r in found["results"].get(device, {}).items() if r["status"] == "failed"]
        if names:
            bad[device] = names
    return bad


def run_batch(requests):
    stamp, base = time.strftime("%m%d-%H%M%S") + ("-core" if all(map(core_only, requests)) else ""), git("rev-parse", "HEAD").stdout.decode().strip()
    patches = {r["id"]: r["patch"] for r in requests if r["patch"]}
    what, refused = tree(base, patches)
    for r in requests:
        if r["id"] in refused:
            if len(requests) == 1:
                answer(r, 2, f"Your change doesn't apply to {base[:7]}:\n{refused[r['id']]}")
                return
            say(f"{r['who']}'s change doesn't fit with the others and waits for the next batch")
    # Only its own batch can tell whether such a change fits the commit at all.
    if refused:
        requests, held = [r for r in requests if r["id"] not in refused], [r for r in requests if r["id"] in refused]
        if requests:
            run_batch(requests)
        for r in held:
            run_batch([r])
        return
    plan = {}
    for r in requests:
        for d in r["devices"]:
            plan[d] = sorted(set(plan.get(d, [])) | set(r["tests"]))
        if r["core"]:
            plan["core"] = ["core"]
    # A class covers its own tests.
    plan = {d: [t for t in ts if not any(t != c and matches(c, t) for c in ts)] for d, ts in plan.items()}
    say(f"batch {stamp} on {base[:7]}: {', '.join(r['who'] for r in requests)}; {json.dumps(plan)}")
    found = remote(stamp, what, plan)
    if found["build"]:
        if len(patches) > 1:
            suspects = [r for r in requests if r["patch"] and touches(r["patch"], found["build"])]
            others = [r for r in requests if r not in suspects]
            if suspects and others:
                say("the changes don't build together, so these run apart:", ", ".join(r["who"] for r in suspects))
                run_batch(others)
                for r in suspects:
                    run_batch([r])
                return
            say("the changes don't build together, so each one runs alone")
            for r in requests:
                run_batch([r])
            return
        for r in requests:
            answer(r, 2, f"It doesn't build ({base[:7]}{' plus the change of ' + r['who'] if patches else ''}):\n" + "\n".join(found["build"]))
        return
    bad, blame = failed(found, plan), {}
    # Who has no failure doesn't wait for the search for the others' causes.
    if bad and patches:
        clean = [r for r in requests if not worth_trying(r, bad, None)]
        for r in clean:
            report(r, requests, base, stamp, found, bad, blame)
        def trial(who, some, tests):
            say("looking for the cause:", "without any change" if not who else "only the change of " + next(r["who"] for r in requests if r["id"] == who), json.dumps(tests))
            try:
                blame[who] = remote(f"{stamp}-{len(blame)}", tree(base, some)[0], tests)
            except RuntimeError as e:
                blame[who] = {"build": [], "results": {}, "broke": str(e)}

        trial("", {}, bad)
        for r in requests if len(patches) > 1 else []:
            if any(o["id"] not in {q["id"] for q in requests} and not core_only(o) for o in pending()):
                say("others wait, so the search for the cause ends here")
                break
            if r["patch"] and (tests := worth_trying(r, bad, blame[""])):
                trial(r["id"], {r["id"]: r["patch"]}, tests)
        requests_left = [r for r in requests if r not in clean]
    else:
        requests_left = requests
    for r in requests_left:
        report(r, requests, base, stamp, found, bad, blame)


def touches(patch, errors):
    """The patch changes a file that an error of the build is in."""
    files = re.findall(r"^\+\+\+ b/(ios/\S+)", patch.decode(errors="replace"), re.M)
    return any("/" + f + ":" in e for f in files for e in errors)


def worth_trying(r, bad, plain):
    """What a trial with only this change can tell. A test that fails without any change needs one only for whoever
    asked for it, because their change may be what repairs it. Without a plain run: the failed tests they asked for."""
    asked = lambda d, t: r["core"] if d == "core" else d in r["devices"] and any(matches(s, t) for s in r["tests"])
    left = {d: [t for t in ts if plain and verdict(plain, d, t) != "failed" or asked(d, t)] for d, ts in bad.items()}
    return {d: ts for d, ts in left.items() if ts}


def verdict(found, device, test):
    if found.get("broke"):
        return "didn't run"
    if found["build"]:
        return "doesn't build"
    return found["results"].get(device, {}).get(test, {"status": "not there"})["status"]


def report(r, requests, base, stamp, found, bad, blame):
    lines, code = [], 0
    with_whom = [o["who"] for o in requests if o["patch"] and o["id"] != r["id"]]
    lines.append(f"Batch {stamp}: {base[:7]}" + (" plus your change" if r["patch"] else "") + (f" plus the changes of {', '.join(with_whom)}" if with_whom else ""))
    for device in r["devices"] + (["core"] if r["core"] else []):
        wanted = r["tests"] if device != "core" else ["core"]
        got = {t: v for t, v in found["results"].get(device, {}).items() if any(matches(s, t) for s in wanted)}
        by = lambda status: [t for t, v in got.items() if v["status"] == status]
        missing = [s for s in wanted if not any(matches(s, t) for t in got)]
        lines.append(f"\n{device}: {len(by('passed'))} passed, {len(by('second try'))} passed on the second try, {len(by('failed'))} failed, {len(by('skipped'))} skipped")
        if missing:
            code = 1
            lines.append("  DID NOT RUN: " + ", ".join(missing) + (f" ({found['trouble'][device]})" if device in found["trouble"] else ""))
        for t in by("second try"):
            lines.append(f"  second try: {t}: " + " | ".join(got[t]["errors"])[:400])
        for t in by("skipped"):
            lines.append(f"  skipped: {t}: " + " | ".join(got[t]["errors"])[:200])
        for t in by("failed"):
            # Passed with this change alone (or, with no change, on the plain commit): somebody else's broke it.
            own = blame.get(r["id"] if r["patch"] else "")
            fine = {who: verdict(trial, device, t) in ("passed", "second try") for who, trial in blame.items()}
            together = len(fine) > 1 and all(fine.values())  # each change passes alone, so they only break it together
            innocent = bool(with_whom) and own is not None and verdict(own, device, t) in ("passed", "second try") and not (together and r["patch"])
            if together:
                lines.append("  only fails with these changes together:")
            code = code if innocent else 1
            lines.append(("  not yours: " if innocent else "") + f"  FAILED twice: {t}: " + " | ".join(got[t]["errors"])[:900])
            for who, trial in blame.items():
                if who and verdict(blame[""], device, t) == "failed" and verdict(trial, device, t) == "not there":
                    continue  # it fails without any change, so this one wasn't tried
                name = "without any change" if not who else "only the change of " + next(o["who"] for o in requests if o["id"] == who)
                lines.append(f"    {name}: {verdict(trial, device, t)}")
            if with_whom and r["patch"] and own is None:
                lines.append("    your change alone: not tried, because others wait. It may be another change's fault; ask again to know.")
    lines.append(f"\nLogs and pictures: {RUNS / stamp / 'out'}")
    answer(r, code, "\n".join(lines))


def answer(r, code, text):
    r["folder"].mkdir(parents=True, exist_ok=True)  # in case its asker gave up and the folder went
    tmp = r["folder"] / "result.tmp"
    tmp.write_text(json.dumps({"code": code, "text": text}))
    tmp.rename(r["folder"] / "result.json")


def run_queue(lane):
    """Runs batches until nothing waits. It is a process of its own, so a client that is stopped doesn't end everybody's batch."""
    place = open(HOME / f"lock{lane}", "w")
    try:
        fcntl.flock(place, fcntl.LOCK_EX | fcntl.LOCK_NB)
    except BlockingIOError:
        return 0  # another runner has it
    signal.signal(signal.SIGHUP, signal.SIG_IGN)
    mine = lambda: [r for r in pending() if bool(lane) == core_only(r)]
    script = pathlib.Path(__file__).resolve()
    began = script.read_bytes()
    try:
        while not PAUSED.exists() and (waiting := mine()):
            if script.read_bytes() != began and compiles(script):
                break  # the next batch gets a runner with the new script
            batch = waiting if lane else choose(waiting)
            (HOME / f"running{lane}.json").write_text(json.dumps({"pid": os.getpid(), "since": time.strftime("%H:%M:%S"), "who": [r["who"] for r in batch], "ids": [r["id"] for r in batch]}))
            try:
                run_batch(batch)
            except Exception as e:
                for r in batch:
                    if not (r["folder"] / "result.json").exists():
                        answer(r, 1, f"The run broke off, so nothing is known about your tests: {type(e).__name__}: {e}")
            finally:
                (HOME / f"running{lane}.json").unlink(missing_ok=True)
    finally:
        fcntl.flock(place, fcntl.LOCK_UN)
    if mine() and not PAUSED.exists():  # the script changed, or somebody asked while this one was ending
        start_runner(lane)
    return 0


def compiles(script):
    try:
        compile(script.read_bytes(), str(script), "exec")
    except (SyntaxError, ValueError):
        return False
    return True


def start_runner(lane):
    """Starts a runner apart from this process and its group: it outlives whoever started it."""
    log = open(HOME / f"runner{lane}.log", "a")
    # Through a shell that exits at once, so that the runner's parent is launchd and not this client's process tree.
    subprocess.run(["/bin/sh", "-c", '"$@" &', "sh", sys.executable, str(pathlib.Path(__file__).resolve()), "--run-queue", lane or "-"], cwd=REPO,
                   stdin=subprocess.DEVNULL, stdout=log, stderr=log, start_new_session=True)


def ensure_runner(folder):
    """Starts a runner when none runs. Core tests alone need no simulator, so they have a lane of their own."""
    if PAUSED.exists():
        return
    lane = "-core" if core_only(json.loads((folder / "request.json").read_text())) else ""
    with open(HOME / f"lock{lane}", "w") as place:
        try:
            fcntl.flock(place, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except BlockingIOError:
            return
    start_runner(lane)


def wait_for(folder):
    last = 0.0
    while not (folder / "result.json").exists():
        if not folder.exists():
            print("somebody took this request back")
            return 1
        if time.time() - last > 10:
            ensure_runner(folder)
            last = time.time()
        time.sleep(2)
    result = json.loads((folder / "result.json").read_text())
    print(result["text"])
    return result["code"]


def status():
    ids = []
    if PAUSED.exists():
        print("paused:", PAUSED.read_text().strip())
    for lane in ("", "-core"):
        running = HOME / f"running{lane}.json"
        now = json.loads(running.read_text()) if running.exists() else {"pid": 0}
        if now["pid"] and alive(now["pid"]):
            print(f"running{lane and ' (core tests)'} since {now['since']}: {', '.join(f'{w} ({i})' for w, i in zip(now['who'], now['ids']))}")
            ids += now.get("ids", [])
    for r in [r for r in pending() if r["id"] not in ids]:
        print(f"asked {r['at']}: {r['who']} ({r['id']}): {','.join(r['devices'])} {' '.join(r['tests'])}{' + core' if r['core'] else ''}{' + a change' if r['patch'] else ''}")


def main():
    if "--worker" in sys.argv:
        return worker()
    if sys.argv[1:2] == ["--run-queue"]:
        return run_queue("" if sys.argv[2] == "-" else sys.argv[2])
    p = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    p.error = lambda why: (p.print_usage(sys.stderr), p.exit(64, f"ui-test.py: {why}\n"))  # 2 means that it doesn't build
    p.add_argument("tests", nargs="*", help="Class or Class/test")
    p.add_argument("-d", "--devices", default="", help="of " + ",".join(DEVICES) + ", or all")
    p.add_argument("--core", action="store_true", help="also the core tests (swift test), which need no device")
    p.add_argument("--files", nargs="+", default=[], help="changed, new or deleted files to take from this folder; put -- after them")
    p.add_argument("--patch", help="a patch on the last commit")
    p.add_argument("--name", default=os.environ.get("CLAUDE_CODE_SESSION_ID", "")[:8] or "somebody", help="who asks, for the others to see")
    p.add_argument("--submit", action="store_true", help="only ask: print the id and end")
    p.add_argument("--wait", metavar="ID", help="wait for the result of an earlier request")
    p.add_argument("--cancel", metavar="ID", help="take back a request that hasn't started")
    p.add_argument("--status", action="store_true")
    a = p.parse_args()
    for d in (QUEUE, RUNS):
        d.mkdir(parents=True, exist_ok=True)
    if a.status:
        return status()
    if earlier := a.wait or a.cancel:
        folder = QUEUE / pathlib.Path(earlier).name
        if not (folder / "request.json").exists():
            p.error(f"no request {earlier}")
        return wait_for(folder) if a.wait else cancel(folder)
    devices = list(DEVICES) if a.devices == "all" else [d for d in a.devices.split(",") if d]
    tests = [t.removeprefix("ValerieUITests/") for t in a.tests]
    if unknown := [d for d in devices if d not in DEVICES]:
        p.error(f"unknown device {unknown[0]}")
    if bool(devices) != bool(tests) or not (tests or a.core):
        p.error("name tests and the devices for them, or only --core")
    patch = (pathlib.Path(a.patch).read_bytes() if a.patch else b"") + (patch_of([os.path.abspath(f) for f in a.files]) if a.files else b"")
    if (a.patch or a.files) and not patch.strip():
        p.error("that change is empty")
    for old in [*RUNS.iterdir(), *QUEUE.iterdir()]:  # both hold only what this script made
        if time.time() - old.stat().st_mtime > 7 * 86400:
            shutil.rmtree(old, ignore_errors=True)
    same = {"who": a.name, "tests": tests, "devices": devices, "core": a.core, "patch": patch}
    busy = held()
    if again := next((r for r in pending() if r["id"] not in busy and all(r[k] == v for k, v in same.items())), None):
        say("already in the queue as", again["id"])
        return asked(again["folder"], a.submit)
    name = f"{time.strftime('%m%d-%H%M%S')}-{os.getpid()}"
    folder = QUEUE / name
    folder.mkdir()
    (folder / "patch").write_bytes(patch)
    (folder / "request.tmp").write_text(json.dumps({"id": name, "who": a.name, "pid": 1, "at": time.strftime("%H:%M:%S"), "tests": tests, "devices": devices, "core": a.core}))
    (folder / "request.tmp").rename(folder / "request.json")
    say("in the queue as", name)
    return asked(folder, a.submit)


def asked(folder, submit):
    print(f"If this stops before the result is there: ios/scripts/ui-test.py --wait {folder.name}" if not submit else folder.name, flush=True)
    if submit:
        ensure_runner(folder)
        return 0
    signal.signal(signal.SIGTERM, lambda *_: sys.exit(143))
    return wait_for(folder)


def cancel(folder):
    if (folder / "result.json").exists() or folder.name in held():
        print("too late: it runs or is done; --wait shows the result")
        return 1
    shutil.rmtree(folder)
    print("taken back")
    return 0


# ---- On mbp2: one build, then each device once ----

HERE = pathlib.Path.cwd()
OUT = HERE / "out"
BUILT = HOME / "build"
STOPPED = threading.Event()


def sh(*args, log=None, env=None, timeout=None, cwd=None):
    args = [str(a) for a in args]
    if log:
        with open(log, "a") as f:
            return subprocess.run(args, stdout=f, stderr=subprocess.STDOUT, env={**os.environ, **(env or {})}, timeout=timeout, cwd=cwd).returncode
    return subprocess.run(args, capture_output=True, text=True, env={**os.environ, **(env or {})}, timeout=timeout, cwd=cwd).stdout


def simctl(*args, **kw):
    return sh("xcrun", "simctl", *args, **kw)


def booted():
    """{name: udid} of every simulator that runs."""
    found = json.loads(simctl("list", "devices", "booted", "-j"))["devices"]
    return {d["name"]: d["udid"] for ds in found.values() for d in ds}


def read_log(text):
    """{test: {status, seconds, errors}} from xcodebuild's output."""
    found = {}
    for line in text.splitlines():
        if m := re.search(r"Test Case '-\[ValerieUITests\.(\w+) (\w+)\]' (started|passed|failed|skipped)(?: \(([\d.]+) seconds\))?", line):
            test = found.setdefault(f"{m[1]}/{m[2]}", {"status": "failed", "seconds": 0, "errors": []})
            if m[3] != "started":
                test |= {"status": m[3], "seconds": float(m[4] or 0)}
                found[f"{m[1]}/{m[2]}"] = test
        elif m := re.search(r"(?:error: -|: -)\[ValerieUITests\.(\w+) (\w+)\] : (.*)", line):
            if f"{m[1]}/{m[2]}" in found:
                found[f"{m[1]}/{m[2]}"]["errors"].append(m[3][:400])
    for t in found.values():
        if t["status"] == "failed" and not t["errors"]:
            t["errors"].append("no reason in the log: it crashed, hung or was cut off")
    return found


def simulator(device, unit):
    """The unit's own simulator of that device, made when it isn't there. It stays between runs, switched off."""
    kind, _, _ = DEVICES[device]
    name = f"valerie-test-{unit}"
    for ds in json.loads(simctl("list", "devices", "available", "-j"))["devices"].values():
        for d in ds:
            if d["name"] == name:
                return d["udid"]
    types = json.loads(simctl("list", "devicetypes", "-j"))["devicetypes"]
    of_kind = [t for t in types if t["name"] == kind or t["name"].startswith(kind)]
    if not of_kind:
        raise RuntimeError(f"no device type {kind}")
    runtimes = [r for r in json.loads(simctl("list", "runtimes", "available", "-j"))["runtimes"] if any(t["identifier"] == of_kind[0]["identifier"] for t in r["supportedDeviceTypes"])]
    if not runtimes:
        raise RuntimeError(f"no installed runtime for a {kind}: {simctl('runtime', 'list').strip()[-300:]}")
    newest = max(runtimes, key=lambda r: [int(x) for x in r["version"].split(".")])
    made = simctl("create", name, of_kind[0]["identifier"], newest["identifier"]).strip()
    if not made:
        raise RuntimeError(f"could not make a {kind}")
    return made


def helper(udid, display, snap, hinge, stop):
    """Does for the tests what XCTest can't: pictures, films, turning and folding a Duo, and opening another app (see Walk.swift)."""
    seen, films = {"display": display}, {}
    screen = lambda: [f"--display={seen['display']}"] if seen["display"] else []

    def picture(to):
        simctl("io", udid, "screenshot", *screen(), to)

    def film(f):
        p = subprocess.Popen(["xcrun", "simctl", "io", udid, "recordVideo", *screen(), "--codec=h264", "--force", str(f.with_suffix(".mov"))], stdout=subprocess.DEVNULL, stderr=subprocess.PIPE, text=True)
        p.stderr.readline()  # it says when it started
        films[f.stem] = p

    def cut(name):
        if p := films.pop(name, None):
            p.send_signal(signal.SIGINT)
            with contextlib.suppress(subprocess.TimeoutExpired):
                p.wait(20)

    def later(seconds, do):
        t = threading.Timer(seconds, do)
        t.daemon = True
        t.start()

    while not stop.is_set():
        for f in list(snap.iterdir()):
            if f.suffix == ".ask":
                picture(f.with_suffix(".png"))
            elif f.suffix == ".turn":
                if f.stem in ("fold-0", "fold-180"):
                    hinge("set", f.stem[5:], 4)
                    seen["display"] = "1" if f.stem == "fold-0" else "3"
                else:
                    hinge("orient", f.stem)
            elif f.suffix == ".away":
                later(2.5, lambda: simctl("launch", udid, "com.apple.Preferences"))
            elif f.suffix == ".film":
                film(f)
            elif f.suffix == ".cut":
                cut(f.stem)
            elif f.suffix == ".later":
                later(3, lambda f=f: picture(f.with_suffix(".png")))
            else:
                continue
            f.unlink()
        time.sleep(0.1)
    for name in list(films):
        cut(name)


def expand(tests):
    """Classes become their tests (from the Swift files), so that they can be shared out between simulators."""
    of = {}
    for f in sorted((HERE / "ios/ValerieUITests").glob("*.swift")):
        cls = None
        for line in f.read_text(errors="replace").splitlines():
            if m := re.match(r"\s*(?:@\w+\s+)*(?:final\s+)?class\s+(\w+)\s*:", line):
                cls = m[1]
            elif cls and (m := re.match(r"\s*func\s+(test\w*)\s*\(\s*\)", line)):
                of.setdefault(cls, []).append(f"{cls}/{m[1]}")
    return list(dict.fromkeys(x for t in tests for x in ([t] if "/" in t else of.get(t, [t]))))


def shards(device, tests, room):
    """Splits one device's tests between up to `room` simulators: unit names closed, closed-2, ..."""
    tests = expand(tests)
    n = max(1, min(room, len(tests) // SHARD))
    return [(device if i == 0 else f"{device}-{i + 1}", tests[i::n]) for i in range(n)]


def on_device(device, tests, products, unit=None):
    _, angle, display = DEVICES[device]
    unit = unit or device
    out = OUT / unit
    snap, demo, github = out / "snap", out / "demo", out / "github"
    snap.mkdir(parents=True)
    shutil.copytree(HERE / "demo-sync", demo)
    github.mkdir()
    shutil.copy(HERE / "ios/fixtures/rust-key.json", github / "sync-key.json")
    with socket.socket() as s:
        s.bind(("127.0.0.1", 0))
        port = s.getsockname()[1]
    udid, stop, stub, tailnet = simulator(device, unit), threading.Event(), None, None
    hinge = lambda *a: simctl("spawn", udid, HERE / "hinge_helper", *a)
    try:
        if "FirstRunTests/testAskingForNotifications" in tests:
            # iOS remembers its answer about notifications even when the app is deleted, and then never asks again.
            simctl("shutdown", udid)
            simctl("erase", udid, timeout=300)
        stub = subprocess.Popen([sys.executable, str(HERE / "ios/ValerieUITests/github-stub.py"), str(github), str(port)], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        simctl("bootstatus", udid, "-b", timeout=600)
        say(unit, "started")
        simctl("spawn", udid, "defaults", "write", "com.apple.keyboard.preferences", "DidShowContinuousPathIntroduction", "-bool", "true")
        if device == "pad":
            # An iPad remembers its "Hide keyboard" key, and every later test would have no keyboard.
            simctl("spawn", udid, "defaults", "write", "com.apple.keyboard.preferences", "AutomaticMinimizationEnabled", "-bool", "false")
        if angle is not None:
            hinge("set", angle, 4)
            time.sleep(6)
        app = next(products.glob("*-iphonesimulator/Valerie.app"))
        simctl("uninstall", udid, "dev.valerie.browser")
        simctl("install", udid, app)
        if any(t.startswith("VPNTests") for t in tests):
            with socket.socket() as s:
                s.bind(("127.0.0.1", 0))
                tailport = s.getsockname()[1]
            net = out / "testnet"
            if sh("sh", BUILT / "src/ios/scripts/build-vpn.sh", "--testnet", net, log=out / "testnet.log", timeout=1200):
                raise RuntimeError("the test network didn't build: " + (out / "testnet.log").read_text(errors="replace").strip()[-400:])
            tailnet = subprocess.Popen([net, "-login", "-port", str(tailport)], stdout=subprocess.DEVNULL, stderr=open(out / "testnet.log", "a"))
        # The first start and the first drag after it are slow, so they happen before the tests.
        simctl("launch", udid, "dev.valerie.browser", env={"SIMCTL_CHILD_VALERIE_PROFILE": "warm", "SIMCTL_CHILD_VALERIE_WELCOMED": "1"})
        time.sleep(10)
        simctl("terminate", udid, "dev.valerie.browser")
        threading.Thread(target=helper, args=(udid, display, snap, hinge, stop), daemon=True).start()
        env = {"TEST_RUNNER_SNAP": str(snap), "TEST_RUNNER_SYNC": str(demo), "TEST_RUNNER_DEVICE": device, "TEST_RUNNER_GITHUB": f"http://127.0.0.1:{port}"}
        if tailnet:
            env["TEST_RUNNER_TAILNET"] = f"http://127.0.0.1:{tailport}"

        def run(some, n):
            if STOPPED.is_set():
                return {}
            log = out / f"test-{n}.log"
            with contextlib.suppress(subprocess.TimeoutExpired):
                sh("xcodebuild", "test-without-building", "-xctestrun", next(products.glob("*.xctestrun")), "-destination", f"id={udid}",
                   "-derivedDataPath", HERE / f"dd-{unit}", "-parallel-testing-enabled", "NO", "-collect-test-diagnostics", "never",
                   "-test-timeouts-enabled", "YES", "-maximum-test-execution-time-allowance", "900",
                   *[f"-only-testing:ValerieUITests/{t}" for t in some], log=log, env=env, timeout=3 * 3600)
            return read_log(log.read_text(errors="replace"))

        found = run(tests, 1)
        if again := [t for t, r in found.items() if r["status"] == "failed"]:
            for t, r in run(again, 2).items():
                if r["status"] == "passed":
                    found[t] |= {"status": "second try"}
                elif r["status"] == "failed":
                    found[t]["errors"] += ["second try: " + e for e in r["errors"]]
        if not found:
            raise RuntimeError("no test ran: " + (out / "test-1.log").read_text(errors="replace").strip()[-400:])
        return found
    finally:
        stop.set()
        if stub:
            stub.kill()
        if tailnet:
            tailnet.kill()
        simctl("shutdown", udid)
        say(unit, "switched off")


def core():
    log, kit = OUT / "core.log", BUILT / "src/ios/ValerieKit"
    code = sh("swift", "test", "-j", "4", "-c", "release", "-Xswiftc", "-enable-testing", "--scratch-path", BUILT / "core", log=log, cwd=kit, timeout=3600)
    text = log.read_text(errors="replace")
    errors = [l.strip()[:300] for l in text.splitlines() if re.search(r"error:|recorded an issue|failed after", l)][:20]
    counted = re.findall(r"Test run with (\d+) tests?", text)
    say("core tests:", counted or "none", "exit", code)
    if not counted and not code:
        code, errors = 1, ["no test ran"]
    return {"core": {"status": "failed" if code else "passed", "seconds": 0, "errors": errors or (["exit " + str(code)] if code else [])}}


def end_early(*_):
    """Ends what runs, so that each device's own cleanup switches it off."""
    STOPPED.set()
    subprocess.Popen(["pkill", "-TERM", "-P", str(os.getpid())])


def worker():
    signal.signal(signal.SIGTERM, end_early)
    signal.signal(signal.SIGHUP, end_early)
    asked = json.loads((HERE / "plan.json").read_text())
    plan, found = asked["plan"], {"build": [], "results": {}, "trouble": {}}
    global BUILT
    lane = "-core" if set(plan) == {"core"} else ""
    BUILT = HOME / f"build{lane}"  # the core lane has its own copy, so it never changes what a device run builds from
    OUT.mkdir()
    BUILT.mkdir(parents=True, exist_ok=True)
    alone = open(HOME / f"lock{lane}", "a+")
    try:
        fcntl.flock(alone, fcntl.LOCK_EX | fcntl.LOCK_NB)
    except BlockingIOError:
        # Only one run at a time comes from the other Mac, so this one lost whoever asked for it.
        alone.seek(0)
        with contextlib.suppress(ValueError, ProcessLookupError):
            os.kill(int(alone.read()), signal.SIGTERM)
        fcntl.flock(alone, fcntl.LOCK_EX)
    alone.truncate(0)
    alone.write(str(os.getpid()))
    alone.flush()
    # macOS unmounts runtimes that sat unused (seen after the 27.3 update), and then every device is "unavailable".
    if not lane and ('"isAvailable" : false' in simctl("list", "runtimes", "-j") or not json.loads(simctl("list", "runtimes", "available", "-j"))["runtimes"]):
        say("mounting the simulator runtimes again:", simctl("runtime", "scan-and-mount", timeout=300).strip()[-200:])
    for name, udid in booted().items() if not lane else []:
        if name.startswith("valerie-test-"):  # left over from a job that was killed
            simctl("shutdown", udid)
    (BUILT / "src").mkdir(exist_ok=True)
    # By content, so that only changed files get a new time and the build compiles only those.
    subprocess.run(["/usr/bin/rsync", "-a", "-c", "--delete", "--exclude", ".build", f"{HERE}/ios", f"{HERE}/config", f"{HERE}/src", f"{HERE}/ui", f"{BUILT}/src/"], check=True)
    if (vpn := BUILT / "src/ios/scripts/build-vpn.sh").exists() and sh("sh", vpn, log=OUT / "vpn.log", timeout=1800):
        found["build"] = ["ios/scripts/build-vpn.sh failed: " + (OUT / "vpn.log").read_text(errors="replace").strip()[-400:]]
    devices = [d for d in plan if d != "core"]
    if devices and not found["build"]:
        began, log = time.time(), OUT / "build.log"
        shutil.rmtree(BUILT / "dd/Build/Products", ignore_errors=True) if not (BUILT / "dd/ok").exists() else None
        (BUILT / "dd/ok").unlink(missing_ok=True)
        # Low priority and few jobs, because other builds share this Mac (owner, 2026-12-23).
        code = sh("nice", "-n", "10", "xcodebuild", "build-for-testing", "-jobs", "4", "-project", BUILT / "src/ios/Valerie.xcodeproj", "-scheme", "Valerie", "-destination", "generic/platform=iOS Simulator",
                  "-derivedDataPath", BUILT / "dd", "COMPILER_INDEX_STORE_ENABLE=NO", "ARCHS=arm64", "COMPILATION_CACHE_ENABLE_CACHING=YES", log=log, timeout=3600)
        if code:
            found["build"] = sorted({l.strip()[:400] for l in log.read_text(errors="replace").splitlines() if "error:" in l})[:20] or ["see build.log"]
        else:
            (BUILT / "dd/ok").touch()
            sh("xcrun", "-sdk", "iphonesimulator", "clang", "-arch", "arm64", "-mios-simulator-version-min=17.0", "-O2", "-fobjc-arc", "-o", HERE / "hinge_helper", HERE / "hinge_helper.m",
               *[x for f in ("IOKit", "CoreFoundation", "Foundation", "CoreMotion") for x in ("-framework", f)], log=OUT / "hinge.log")
            sh("codesign", "-f", "-s", "-", HERE / "hinge_helper", log=OUT / "hinge.log")
        say(f"built in {time.time() - began:.0f} s" if not code else "the build failed")
    if not found["build"]:
        slots, starting, busy = threading.Semaphore(asked["lanes"]), threading.Lock(), []

        def lane(device, unit, tests):
            if device == "core":
                return core()
            with slots:
                with starting:
                    if STOPPED.is_set():
                        raise RuntimeError("the run was ended")
                    # Somebody else's simulator, or too little memory beside one of ours: wait, up to half an hour.
                    for _ in range(180):
                        others = [n for n in booted() if not n.startswith("valerie-test-")]
                        free = int(sh("/usr/sbin/sysctl", "-n", "kern.memorystatus_level"))
                        if not others and (not busy or free >= ROOM):
                            break
                        time.sleep(10)
                    else:
                        raise RuntimeError(f"no room for a simulator (others running: {others}, {free}% of memory free)")
                    busy.append(unit)
                    if device != "core" and len(busy) > 1:
                        time.sleep(20)  # two starting at once slow each other down
                try:
                    return core() if device == "core" else on_device(device, tests, BUILT / "dd/Build/Products", unit)
                finally:
                    busy.remove(unit)

        # A device with many tests gets more than one simulator; the lanes take the parts in turn, biggest first.
        units = [(d, u, t) for d in plan for u, t in ([(d, plan[d])] if d == "core" else shards(d, plan[d], asked["lanes"]))]
        units.sort(key=lambda x: (x[0] != "core", -len(x[2])))
        with concurrent.futures.ThreadPoolExecutor(len(units)) as pool:
            for (device, unit, _), job in [(x, pool.submit(lane, *x)) for x in units]:
                try:
                    found["results"].setdefault(device, {}).update(job.result())
                except Exception as e:
                    trouble = f"{unit}: {type(e).__name__}: {e}"
                    found["trouble"][device] = "; ".join(filter(None, [found["trouble"].get(device), trouble]))
                    say(trouble)
    (OUT / "results.json").write_text(json.dumps(found, indent=1))


if __name__ == "__main__":
    sys.exit(main())
