#!/usr/bin/env python3
"""The size and masking rules of `external-state.py`, case by case.

    helper-check.py <external-state.py> <work dir>

A credentialed `http-get` is refused and an open one takes https only, so no
loopback stand-in can answer one. This loads the helper as a module, puts a
canned answer in the place of `cc_tracker.http_request` (cut at `cap` as the
real one cuts it), or a `gh` written into the work dir first on PATH, and runs
the helper's `main`. One line per case: `<case>=ok` or `<case>=<what came>`.
"""
import importlib.util
import io
import json
import os
import sys
import time

HELPER, WORK = sys.argv[1], sys.argv[2]
sys.dont_write_bytecode = True
spec = importlib.util.spec_from_file_location("external_state", HELPER)
m = importlib.util.module_from_spec(spec)
spec.loader.exec_module(m)
CAP = 64 * 1024


def run(argv, raw=None, secrets=()):
    """(exit code, decoded output or None) of one call of `main`."""
    m.SECRETS[:] = []
    m.remember(secrets)
    answer = raw if callable(raw) else lambda url: raw
    m.cc_tracker.http_request = lambda url, cap=None, **kw: (
        200, "text/plain", answer(url) if cap is None else answer(url)[:cap], None)
    m.clickup_token = lambda: ("http://127.0.0.1:1", "t")
    keep, sys.stdout = sys.stdout, io.TextIOWrapper(io.BytesIO(), encoding="utf-8")
    try:
        rc = m.main(argv)
        sys.stdout.flush()
        text = sys.stdout.buffer.getvalue().decode("utf-8")
    finally:
        sys.stdout = keep
    try:
        return rc, json.loads(text)
    except ValueError:
        return rc, None


def say(case, good, rc, out):
    print("%s=%s" % (case, "ok" if good else "rc=%s %s" % (rc, json.dumps(out, ensure_ascii=False)[-160:])))


def body(case, raw, want, cut, secrets=()):
    rc, out = run(["read", "http-get", "https://x.example.invalid/a"], raw, secrets)
    good = rc == 0 and out is not None and out["body"] == want and out.get("truncated", False) == cut
    say(case, good, rc, out)


def fails(case, argv, raw, kind):
    rc, out = run(argv, raw)
    say(case, rc == 1 and out is not None and out.get("failure") == kind, rc, out)


def gh(script):
    d = os.path.join(WORK, "helper-check-bin")
    os.makedirs(d, exist_ok=True)
    with open(os.path.join(d, "gh"), "w", encoding="utf-8") as f:
        f.write("#!/bin/sh\n" + script + "\n")
    os.chmod(os.path.join(d, "gh"), 0o755)
    os.environ["PATH"] = d + os.pathsep + PATH


PATH = os.environ.get("PATH", "")
TASK = b'{"name": "n", "status": "s", "date_updated": "1"}'
ISSUE = '{"state":"open","title":"t","labels":[],"closed_at":null}'

body("exact", b"a" * CAP, "a" * CAP, False)
body("over", b"a" * (CAP + 1) + b"b" * 5000, "a" * CAP, True)
body("multibyte", ("가" * 30000).encode(), "가" * (CAP // 3), True)
# The value starts ten bytes before the cap: masked whole, then the cut.
secret = "S3cret-" + "x" * 33
body("secret-at-cap", ("a" * (CAP - 10) + secret + "b" * 1000).encode(),
     "a" * (CAP - 10) + m.MASK + "bb", True, [secret])
# Masking shortens the text, so the end of the read itself is in the output;
# the value the read broke off there must leave no piece.
secret = "S3cret-" + "y" * 93
fill = "a" * (CAP + 101 - 5000 - 30)
body("secret-at-read-end", (secret * 50 + fill + secret + "b" * 1000).encode(),
     m.MASK * 50 + fill, True, [secret])

# A value JSON spells with escapes is masked too.
secret = 'q"uo\\te'
rc, out = run(["read", "clickup-task", "T1"],
              json.dumps({"name": "x " + secret, "status": "s", "date_updated": "1"}).encode(), [secret])
say("escaped-secret", rc == 0 and out is not None and out["name"] == "x " + m.MASK, rc, out)

# No prefix is listed, so the path rule is reached with a list put in for it:
# one that takes any path, and the rule still refuses a path that can move.
paths = ("/job/a/api/json", "/job/%2e%2e/api/json", "/job/a/api/json#x", "/job/../api/json", "//h/a", "/a?token=x")
m.CRED_READ_PATHS_BY_PREFIX = {"ANY": (m.re.compile(r"^/"),)}
got = [m.cred_path_ok(p, "ANY") for p in paths]
say("cred-path", got == [True] + [False] * 5, None, got)

# Past the raw cap an answer is not parsed, even one whose first bytes would
# decode; at the cap it is.
fails("json-over", ["read", "clickup-task", "T1"], TASK + b" " * m.RAW_CAP, m.SHAPE)
rc, out = run(["read", "clickup-task", "T1"], TASK + b" " * (m.RAW_CAP - len(TASK)))
say("json-at-cap", rc == 0 and out is not None and out["name"] == "n", rc, out)

# A key of an object the remote sent is output too.
rc, out = run(["read", "clickup-task", "T1"],
              json.dumps({"name": {"k " + secret: 1}, "status": "s", "date_updated": "1"}).encode(), [secret])
say("secret-key", rc == 0 and out is not None and out["name"] == {"k " + m.MASK: 1}, rc, out)


# A comment list is every page of it, or a failure.
def pages(goes_on, inclusive=False):
    ids = [str(n) for n in range(60, 0, -1)]

    def answer(url):
        q = m.urllib.parse.parse_qs(m.urllib.parse.urlsplit(url).query)
        at = ids.index(q["start_id"][0]) + (0 if inclusive else 1) if goes_on and "start_id" in q else 0
        return json.dumps({"comments": [{"id": i, "date": "d" + i, "comment_text": "t"} for i in ids[at:at + 25]]}).encode()
    return answer


for case, inclusive in (("comment-pages", False), ("comment-pages-inclusive", True)):
    rc, out = run(["read", "clickup-comments", "T1"], pages(True, inclusive))
    say(case, rc == 0 and out is not None
        and [c["id"] for c in out["comments"]] == [str(n) for n in range(60, 0, -1)], rc, out)
fails("comment-pages-stuck", ["read", "clickup-comments", "T1"], pages(False), m.SHAPE)

issue = ["read", "github-issue", "t/infra", "7"]
gh("""case "$2" in
  *"&page=1") n=100 ;; *"&page=2") n=100 ;; *"&page=3") n=1 ;; *) printf '%%s' '%s'; exit 0 ;;
esac
awk -v n="$n" -v p="${2##*=}" 'BEGIN { printf "["; for (i = 1; i <= n; i++) printf "%%s{\\"id\\":%%d,\\"created_at\\":\\"d\\",\\"body\\":\\"t\\"}", (i > 1 ? "," : ""), p * 1000 + i; print "]" }'""" % ISSUE)
rc, out = run(issue + ["--comments"])
say("gh-pages", rc == 0 and out is not None and len(out["comments"]) == 201
    and out["comments"][-1]["id"] == "3001", rc, out)
gh("printf '%%s' '%s'; head -c %d /dev/zero | tr '\\0' ' '; exec sleep 30" % (ISSUE, m.RAW_CAP + 1))
t0 = time.monotonic()
rc, out = run(issue)
say("gh-over", rc == 1 and out == {"adapter": "github-issue", "failure": m.SHAPE}
    and time.monotonic() - t0 < 15, rc, out)
gh("exit 3")
fails("gh-exit", issue, None, "gh:3")
m.TIMEOUT = 1.0
gh("exec sleep 30")
t0 = time.monotonic()
rc, out = run(issue)
say("gh-timeout", rc == 1 and out == {"adapter": "github-issue", "failure": "timeout"}
    and time.monotonic() - t0 < 15, rc, out)
