#!/usr/bin/env python3
"""Read or write one piece of external state for a termination clause.

    external-state.py read clickup-task <ticket id>
    external-state.py read clickup-comments <ticket id>
    external-state.py read jenkins-build --cred <file> <job path> [<build>|lastSuccessfulBuild]
    external-state.py read github-issue <owner/repo> <number> [--comments]
    external-state.py read http-get [--cred <file> --prefix <PREFIX>] <path|URL>
    external-state.py write clickup-comment <ticket id> --body-file <file>
    external-state.py write clickup-status <ticket id> <status>

Only the gate runs this, from `act --kind external-read` and
`act --kind external-write`; the gate grades a direct call as an external
state change. It prints one JSON object on standard output.

Credentials are read inside this process from the credential store
(`cc_tracker.cred_store()`): ClickUp from `clickup.env`, Jenkins from the
named file's `JENKINS_URL`/`JENKINS_USER`/`JENKINS_PASS`, a credentialed
`http-get` from the named file's `<PREFIX>_URL` and `<PREFIX>_TOKEN` (bearer)
or `<PREFIX>_USER`/`<PREFIX>_PASS` (basic) - a file holding both forms is
refused, and a prefix reaches only the read-only paths
`CRED_READ_PATHS_BY_PREFIX` lists for it. No prefix is listed there, so every
`http-get` with `--cred` is refused. Only those keys are read. The
argv carries a file name and a prefix, never a value, and every value read but
the base URL (`<PREFIX>_URL`, an address and not a secret) is replaced by
`<가림>` wherever it would appear in the output or an error line.
GitHub goes through `gh api` with whatever authentication `gh` finds in the
environment.

No request follows a redirect: a 3xx comes back as its status code, so a
credential header never travels to a host other than the base URL's.

Exit codes: 0 the remote answered (`http-get`: any status; every other
adapter: a 2xx), 1 a remote failure (the output names the failure kind
only; a 2xx answer of any adapter but `http-get` that lacks a value the
adapter returns, or that is too large, is the kind `응답 꼴`, and a credential
file that is absent, unusable or short of a key is the kind `자격`, with
nothing sent), 2 an argument refused - nothing was sent.

Sizes: `http-get` keeps the first 64 KiB of the masked body and marks the
output `"truncated": true` when anything was left out. Every other read
adapter's output is whole or a failure: over 64 KiB it is `응답 꼴`, and so is
a JSON answer over 4 MiB, which is not parsed.

Run it by path, with no interpreter in front.
"""
import sys

sys.dont_write_bytecode = True

import base64  # noqa: E402
import codecs  # noqa: E402
import json  # noqa: E402
import os  # noqa: E402
import re  # noqa: E402
import select  # noqa: E402
import subprocess  # noqa: E402
import time  # noqa: E402
import urllib.parse  # noqa: E402

sys.path.insert(0, os.path.dirname(os.path.realpath(__file__)))
import cc_tracker  # noqa: E402

PROG = "external-state.py"
MASK = "<가림>"
# The most an `http-get` body value holds, and the most any other read
# adapter's whole output may be.
OUTPUT_CAP = cc_tracker.RESPONSE_CAP
# The most a JSON answer may be before it is parsed.
RAW_CAP = 4 * 1024 * 1024
TIMEOUT = cc_tracker.EXTERNAL_TIMEOUT

TICKET_RE = re.compile(r"^[A-Za-z0-9]+$")
REPO_RE = re.compile(r"^[A-Za-z0-9._-]+/[A-Za-z0-9._-]+$")
NUMBER_RE = re.compile(r"^[0-9]+$")
BUILD_RE = re.compile(r"^([0-9]+|lastSuccessfulBuild)$")
JOB_RE = re.compile(r"^[A-Za-z0-9._-]+(/[A-Za-z0-9._-]+)*$")
PREFIX_RE = re.compile(r"^[A-Z][A-Z0-9_]*$")
STATUS_RE = re.compile(r"^[A-Za-z0-9_-]+( [A-Za-z0-9_-]+)*$")

# The read-only path forms a credentialed `http-get` may reach, per credential
# file prefix (`--prefix`): a tuple of compiled patterns. A prefix with no
# entry is refused with `--cred`, before the credential file is read, and no
# prefix has one, so every credentialed `http-get` is refused. A form belongs
# here only when a GET of it cannot change state on that service.
CRED_READ_PATHS_BY_PREFIX = {}
QUERY_KEY_RE = re.compile(r"^[a-z_]+$")


class Refused(Exception):
    """An argument this helper does not take; exit 2, nothing sent."""


class Remote(Exception):
    """A remote failure; the message is the failure kind only."""


# The one failure kind of a credential that cannot be used, whichever file and
# whatever is wrong with it.
CRED = "자격"


# ---------------------------------------------------------------------------
# Masking and output
# ---------------------------------------------------------------------------

SECRETS = []


def remember(values):
    for v in values:
        if v and v not in SECRETS:
            SECRETS.append(v)
    SECRETS.sort(key=len, reverse=True)


def mask(text):
    for v in SECRETS:
        text = text.replace(v, MASK)
    return text


def mask_obj(value):
    """The value with every string in it masked. This runs before the JSON is
    made: escaping can change how a credential value is spelled."""
    if isinstance(value, str):
        return mask(value)
    if isinstance(value, list):
        return [mask_obj(v) for v in value]
    if isinstance(value, dict):
        return {mask_obj(k): mask_obj(v) for k, v in value.items()}
    return value


def encode(obj):
    return json.dumps(mask_obj(obj), ensure_ascii=False).encode("utf-8", errors="replace")


def longest_secret():
    return max((len(v.encode("utf-8")) for v in SECRETS), default=0)


def body_text(raw, cut):
    """The masked text of a response body, at most OUTPUT_CAP bytes of UTF-8,
    and whether anything was left out. `cut` says the read stopped before the
    body's end: a credential value or a character may then be broken at the
    end of `raw`, and that broken piece is dropped."""
    if cut:
        secrets = [v.encode("utf-8") for v in SECRETS]
        for n in range(min(longest_secret() - 1, len(raw)), 0, -1):
            if any(len(s) > n and s.startswith(raw[-n:]) for s in secrets):
                raw = raw[:-n]
                break
    text = codecs.getincrementaldecoder("utf-8")("replace").decode(raw, not cut)
    out = mask(text).encode("utf-8")
    return out[:OUTPUT_CAP].decode("utf-8", errors="ignore"), cut or len(out) > OUTPUT_CAP


def emit(obj):
    sys.stdout.buffer.write(encode(obj) + b"\n")
    sys.stdout.flush()


def say(line):
    sys.stderr.write(mask("%s: %s\n" % (PROG, line)))


# ---------------------------------------------------------------------------
# Argument rules
# ---------------------------------------------------------------------------

def need(cond, why):
    if not cond:
        raise Refused(why)


def ticket(value):
    need(value is not None and TICKET_RE.match(value), "ticket id must match ^[A-Za-z0-9]+$")
    return value


def base_url_ok(url):
    """A base URL from a credential file: https, or http to this machine."""
    p = urllib.parse.urlsplit(url)
    if p.username is not None or p.password is not None:
        return False
    if p.scheme == "https" and p.hostname:
        return True
    return p.scheme == "http" and p.hostname in ("127.0.0.1", "localhost")


def no_dot_pieces(pieces):
    """No piece is `.` or `..`: a server normalising the path would otherwise
    move the request outside the adapter's read-only prefix."""
    return all(p not in (".", "..") for p in pieces)


def cred_path_ok(path, prefix):
    """A credentialed `http-get` target: a path under the base URL, with no
    scheme, no `//`, no `..`, no `%` (an escape can spell any of these), and
    only a read-only form listed for the prefix."""
    if not path.startswith("/") or any(s in path for s in ("//", "..", ":", "#", "%")):
        return False
    bare, _, query = path.partition("?")
    if not no_dot_pieces(bare.split("/")[1:]):
        return False
    if not any(r.match(bare) for r in CRED_READ_PATHS_BY_PREFIX[prefix]):
        return False
    if query:
        for part in query.split("&"):
            key, sep, _value = part.partition("=")
            if not sep or not QUERY_KEY_RE.match(key) or "token" in key or "hook" in key:
                return False
    return True


def open_url_ok(url):
    """An `http-get` target with no credential: https, no user part and no
    `?` - a query can carry a token, and the argv is recorded."""
    p = urllib.parse.urlsplit(url)
    return (p.scheme == "https" and bool(p.hostname) and "@" not in p.netloc
            and p.username is None and p.password is None and "?" not in url)


def cred_values(name, keys):
    values, why = cc_tracker.read_cred_keys(name, keys)
    if why == "cred-name":
        raise Refused("credential file name must match ^[a-z0-9][a-z0-9-]*\\.env$")
    remember(v for k, v in values.items() if not k.endswith("_URL"))
    if why is not None:
        raise Remote(CRED)
    return values


def take_option(args, flag):
    """Remove `flag <value>` from args; the value, or None when absent."""
    if flag not in args:
        return None
    i = args.index(flag)
    need(i + 1 < len(args), "%s needs a value" % flag)
    value = args[i + 1]
    del args[i:i + 2]
    need(flag not in args, "%s given twice" % flag)
    return value


# ---------------------------------------------------------------------------
# Remote calls
# ---------------------------------------------------------------------------

def clickup_token():
    try:
        base = cc_tracker.clickup_base()
    except cc_tracker.UsageError as e:
        raise Refused(str(e))
    token, _why = cc_tracker.read_clickup_token()
    if token is None:
        raise Remote(CRED)
    remember([token])
    return base, token


def get_json(url, headers):
    status, _ctype, raw, failure = cc_tracker.http_request(url, headers=headers, timeout=TIMEOUT, cap=RAW_CAP + 1)
    if failure is not None:
        raise Remote(failure)
    if not 200 <= status < 300:
        raise Remote("http:%s" % status)
    if len(raw) > RAW_CAP:
        raise Remote(SHAPE)
    try:
        return json.loads(raw)
    except ValueError:
        raise Remote("json")


def clickup_read(path):
    base, token = clickup_token()
    return get_json(base + path, {"Authorization": token})


SHAPE = "응답 꼴"
GH_PAGE = 100  # the most comments GitHub gives in one page


def need_keys(data, keys):
    """A 2xx answer that lacks a value the adapter table promises is a remote
    failure of kind `응답 꼴`, never an output with that value left empty."""
    if not isinstance(data, dict) or any(k not in data for k in keys):
        raise Remote(SHAPE)


def task_fields(data):
    need_keys(data, ("name", "status", "date_updated"))
    st = data["status"]
    if isinstance(st, dict):
        need_keys(st, ("status",))
        st = st["status"]
    return {"name": data["name"], "status": st, "date_updated": data["date_updated"]}


def comment_list(data):
    need_keys(data, ("comments",))
    if not isinstance(data["comments"], list):
        raise Remote(SHAPE)
    out = []
    for c in data["comments"]:
        need_keys(c, ("id", "date", "comment_text"))
        out.append({"id": str(c["id"]), "date": c["date"], "text": c["comment_text"]})
    return out


def need_fit(comments):
    """A list already over the output cap ends the read with no more pages."""
    if len(encode(comments)) > OUTPUT_CAP:
        raise Remote(SHAPE)


def clickup_comments(tid):
    """Every comment of a ticket. ClickUp answers newest first, one page at a
    time, and gives the next page for the date and id of the last comment
    held. The read ends at a page with nothing new. A page that repeats any
    comment but that last one did not go on from it, so whether the list is
    whole is unknown, and that is a failed read."""
    path = "/task/%s/comment" % tid
    found, seen, query = [], set(), ""
    while True:
        page = comment_list(clickup_read(path + query))
        if any(c["id"] in seen and c["id"] != found[-1]["id"] for c in page):
            raise Remote(SHAPE)
        new = [c for c in page if c["id"] not in seen]
        if not new:
            return found
        found += new
        seen.update(c["id"] for c in new)
        need_fit(found)
        query = "?" + urllib.parse.urlencode({"start": found[-1]["date"], "start_id": found[-1]["id"]})


def github_comments(repo, number):
    """Every comment of an issue; a page short of GH_PAGE is the last one."""
    found, n = [], 1
    while True:
        page = gh_api("repos/%s/issues/%s/comments?per_page=%d&page=%d" % (repo, number, GH_PAGE, n))
        if not isinstance(page, list):
            raise Remote(SHAPE)
        for c in page:
            need_keys(c, ("id", "created_at", "body"))
            found.append({"id": str(c["id"]), "date": c["created_at"], "text": c["body"]})
        need_fit(found)
        if len(page) < GH_PAGE:
            return found
        n += 1


def basic(user, password):
    return "Basic " + base64.b64encode(("%s:%s" % (user, password)).encode()).decode()


def auth_header(value):
    """The `Authorization` header, its encoded value masked from the output."""
    remember([value, value.split(" ", 1)[1]])
    return {"Authorization": value}


def jenkins_commits(data):
    shas = []

    def add(v):
        if isinstance(v, str) and re.match(r"^[0-9a-f]{7,64}$", v) and v not in shas:
            shas.append(v)

    for a in data.get("actions") or []:
        if isinstance(a, dict) and isinstance(a.get("lastBuiltRevision"), dict):
            add(a["lastBuiltRevision"].get("SHA1"))
    sets = list(data.get("changeSets") or [])
    if isinstance(data.get("changeSet"), dict):
        sets.append(data["changeSet"])
    for s in sets:
        for item in (s.get("items") or []) if isinstance(s, dict) else []:
            if isinstance(item, dict):
                add(item.get("commitId"))
    return shas


def gh_api(path):
    """`gh api <path>`, decoded. The answer is read up to RAW_CAP bytes within
    TIMEOUT seconds; past either, `gh` is ended and nothing is parsed."""
    end = time.monotonic() + TIMEOUT
    try:
        p = subprocess.Popen(["gh", "api", path], stdout=subprocess.PIPE, stderr=subprocess.DEVNULL)
    except OSError:
        raise Remote("gh-absent")
    raw = bytearray()
    try:
        fd = p.stdout.fileno()
        while True:
            left = end - time.monotonic()
            if left <= 0 or not select.select([fd], [], [], left)[0]:
                raise Remote("timeout")
            piece = os.read(fd, 65536)
            if not piece:
                break
            raw += piece
            if len(raw) > RAW_CAP:
                raise Remote(SHAPE)
        try:
            code = p.wait(timeout=max(0.0, end - time.monotonic()))
        except subprocess.TimeoutExpired:
            raise Remote("timeout")
    finally:
        if p.poll() is None:
            p.kill()
        p.wait()
        p.stdout.close()
    if code != 0:
        raise Remote("gh:%s" % code)
    try:
        return json.loads(raw)
    except ValueError:
        raise Remote("json")


# ---------------------------------------------------------------------------
# Adapters
# ---------------------------------------------------------------------------

def read_adapter(adapter, args):
    out = {"adapter": adapter}
    if adapter in ("clickup-task", "clickup-comments"):
        need(len(args) == 1, "%s takes one ticket id" % adapter)
        tid = ticket(args[0])
        out["target"] = tid
        if adapter == "clickup-task":
            out.update(task_fields(clickup_read("/task/%s" % tid)))
        else:
            out["comments"] = clickup_comments(tid)
        return out
    if adapter == "jenkins-build":
        cred = take_option(args, "--cred")
        need(cred is not None, "jenkins-build needs --cred <file>")
        need(len(args) in (1, 2), "jenkins-build takes <job path> [<build>]")
        job = args[0]
        build = args[1] if len(args) == 2 else "lastSuccessfulBuild"
        need(JOB_RE.match(job), "job path must be /-joined [A-Za-z0-9._-]+ pieces")
        need(no_dot_pieces(job.split("/")), "no piece of the job path may be . or ..")
        need(BUILD_RE.match(build), "build must be a number or lastSuccessfulBuild")
        v = cred_values(cred, ("JENKINS_URL", "JENKINS_USER", "JENKINS_PASS"))
        if not all(k in v for k in ("JENKINS_URL", "JENKINS_USER", "JENKINS_PASS")):
            raise Remote(CRED)
        need(base_url_ok(v["JENKINS_URL"]), "the credential file's base URL must be https")
        out["target"] = "%s %s" % (job, build)
        url = "%s%s/%s/api/json" % (v["JENKINS_URL"].rstrip("/"),
                                    "".join("/job/" + p for p in job.split("/")), build)
        data = get_json(url, auth_header(basic(v["JENKINS_USER"], v["JENKINS_PASS"])))
        need_keys(data, ("number", "result", "timestamp"))
        commits = jenkins_commits(data)
        if not commits:
            raise Remote(SHAPE)
        out.update({"number": data["number"], "result": data["result"],
                    "timestamp": data["timestamp"], "commits": commits})
        return out
    if adapter == "github-issue":
        comments = "--comments" in args
        args = [a for a in args if a != "--comments"]
        need(len(args) == 2, "github-issue takes <owner/repo> <number> [--comments]")
        need(REPO_RE.match(args[0]), "repository must be owner/repo")
        need(no_dot_pieces(args[0].split("/")), "no piece of the repository may be . or ..")
        need(NUMBER_RE.match(args[1]), "issue number must be digits")
        out["target"] = "%s#%s" % (args[0], args[1])
        data = gh_api("repos/%s/issues/%s" % (args[0], args[1]))
        need_keys(data, ("state", "title", "labels", "closed_at"))
        if not isinstance(data["labels"], list):
            raise Remote(SHAPE)
        out.update({"state": data["state"], "title": data["title"],
                    "labels": [lb.get("name") if isinstance(lb, dict) else lb for lb in data["labels"]],
                    "closed_at": data["closed_at"]})
        if comments:
            out["comments"] = github_comments(args[0], args[1])
        return out
    if adapter == "http-get":
        cred = take_option(args, "--cred")
        prefix = take_option(args, "--prefix")
        need((cred is None) == (prefix is None), "--cred and --prefix go together")
        need(len(args) == 1, "http-get takes one path or URL")
        target = args[0]
        headers = {}
        if cred is None:
            need(open_url_ok(target), "without --cred the target is an https URL with no user part and no ?")
            url = target
            out["target"] = urllib.parse.urlsplit(target)._replace(query="", fragment="").geturl()
        else:
            need(PREFIX_RE.match(prefix), "prefix must match ^[A-Z][A-Z0-9_]*$")
            need(prefix in CRED_READ_PATHS_BY_PREFIX,
                 "prefix %s has no read-only path list (listed: %s)"
                 % (prefix, ", ".join(sorted(CRED_READ_PATHS_BY_PREFIX)) or "none"))
            need(cred_path_ok(target, prefix), "the path is not a read-only path listed for prefix %s" % prefix)
            keys = tuple(prefix + s for s in ("_URL", "_TOKEN", "_USER", "_PASS"))
            v = cred_values(cred, keys)
            base = v.get(prefix + "_URL")
            if base is None:
                raise Remote(CRED)
            need(base_url_ok(base), "the credential file's base URL must be https")
            need(not (prefix + "_TOKEN" in v and (prefix + "_USER" in v or prefix + "_PASS" in v)),
                 "the credential file holds both %s_TOKEN and %s_USER/%s_PASS - which one reads is unclear"
                 % (prefix, prefix, prefix))
            if prefix + "_TOKEN" in v:
                headers = auth_header("Bearer " + v[prefix + "_TOKEN"])
            elif prefix + "_USER" in v and prefix + "_PASS" in v:
                headers = auth_header(basic(v[prefix + "_USER"], v[prefix + "_PASS"]))
            else:
                raise Remote(CRED)
            url = base.rstrip("/") + target
            out["target"] = target.partition("?")[0]
        # Read past the body cap by the longest credential value, so one that
        # crosses the cap is seen whole and masked before the cut.
        cap = OUTPUT_CAP + longest_secret() + 1
        status, ctype, raw, failure = cc_tracker.http_request(url, headers=headers, timeout=TIMEOUT, cap=cap)
        if failure is not None:
            raise Remote(failure)
        body, cut = body_text(raw, len(raw) >= cap)
        out.update({"status_code": status, "content_type": ctype, "body": body})
        if cut:
            out["truncated"] = True
        return out
    raise Refused("unknown read adapter: %s" % adapter)


def write_adapter(adapter, args):
    out = {"adapter": adapter}
    if adapter == "clickup-comment":
        body_file = take_option(args, "--body-file")
        need(body_file is not None, "clickup-comment needs --body-file <file>")
        need(len(args) == 1, "clickup-comment takes one ticket id")
        tid = ticket(args[0])
        try:
            with open(body_file, encoding="utf-8") as f:
                body = f.read()
        except (OSError, UnicodeDecodeError):
            raise Refused("cannot read the body file")
        need(body.strip() != "", "the body file is empty")
        out["target"] = tid
        base, token = clickup_token()
        status, data, failure = cc_tracker.clickup_write(
            "POST", "/task/%s/comment" % tid, token, {"comment_text": body, "notify_all": False}, TIMEOUT)
        if failure is not None:
            raise Remote(failure)
        out["status_code"] = status
        if not 200 <= status < 300:
            raise Remote("http:%s" % status)
        rid = data.get("id") if isinstance(data, dict) else None
        out["response_id"] = None if rid is None else str(rid)
        out["recheck"] = "실패"
        if rid is not None:
            # The newest comments come first, so the one just posted is on the
            # first page.
            try:
                comments = comment_list(clickup_read("/task/%s/comment" % tid))
            except Remote:
                comments = None
            if comments is not None:
                hit = [c for c in comments if c["id"] == str(rid)]
                same = bool(hit) and (hit[0]["text"] or "").strip() == body.strip()
                out["recheck"] = "일치" if same else "불일치"
        return out
    if adapter == "clickup-status":
        need(len(args) == 2, "clickup-status takes <ticket id> <status> - a multi-word status is one argument")
        tid = ticket(args[0])
        need(STATUS_RE.match(args[1]), "status must be words of [A-Za-z0-9_-] joined by one space")
        out["target"] = tid
        base, token = clickup_token()
        status, _data, failure = cc_tracker.clickup_write("PUT", "/task/%s" % tid, token, {"status": args[1]}, TIMEOUT)
        if failure is not None:
            raise Remote(failure)
        out["status_code"] = status
        if not 200 <= status < 300:
            raise Remote("http:%s" % status)
        out["response_id"] = None
        try:
            now = task_fields(clickup_read("/task/%s" % tid))["status"]
            out["recheck"] = "일치" if isinstance(now, str) and now.casefold() == args[1].casefold() else "불일치"
        except Remote:
            out["recheck"] = "실패"
        return out
    raise Refused("unknown write adapter: %s" % adapter)


def main(argv=None):
    argv = list(sys.argv[1:] if argv is None else argv)
    if len(argv) < 2 or argv[0] not in ("read", "write"):
        say("usage: read|write <adapter> <args...>")
        return 2
    verb, adapter, args = argv[0], argv[1], argv[2:]
    try:
        out = read_adapter(adapter, args) if verb == "read" else write_adapter(adapter, args)
        # A list cut short would read as the whole answer, so an output that
        # does not fit is a failed read. `http-get` cuts its one body value
        # itself; a write has happened, and its size is no reason to fail it.
        if verb == "read" and adapter != "http-get" and len(encode(out)) > OUTPUT_CAP:
            raise Remote(SHAPE)
    except Refused as e:
        say("refused: %s" % e)
        return 2
    except Remote as e:
        emit({"adapter": adapter, "failure": str(e)})
        return 1
    except Exception as e:  # never echo a value that might carry a credential
        say("internal error (%s)" % type(e).__name__)
        emit({"adapter": adapter, "failure": "internal"})
        return 1
    emit(out)
    return 0


if __name__ == "__main__":
    sys.exit(main())
