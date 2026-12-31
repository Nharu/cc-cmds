"""dashboard_read.py — the dashboard's read-only model of every run on this host.

NOTHING HERE WRITES, AND NOTHING HERE CALLS THE GATE. Entering `gate.sh` with
any verb rewrites the run's `started-at`, settles lost dispatches as
`외부 종료` rows and starts a metrics round, so a viewer that called it would
change what it is looking at. Calling the shell predicates in `liveness.sh`
once per run is ruled out for a different reason: measured, it costs about a
tenth of a second per run, so a host with five hundred run directories would
need most of a minute per refresh.

THE PREDICATES ARE THEREFORE PORTED, ONE TO ONE. `cc_stage_is_live`,
`cc_live_stages`, `cc_run_state`, `cc_run_grade`, `cc_nonterminal_segments`,
`cc_segment_count`, `cc_open_approvals`, `cc_unresolved_blocked` with its
`cc__blocked_fold`, `cc_waiting_fresh_count` with the waiting-marker chain it
calls (`cc_waiting_is_member`, `cc_waiting_field`, `cc_rows_naming_lineage`,
`cc_waiting_age_base`, `cc_effective_stall`, `wake_epoch`, `platform_supported`),
`cc_shift_is_live`, `cc_relay_is_effective` with the relay chain it calls (all
of `cc_relay_wake_keys` but its two CI keys), `cc_run_ends_on_done`, `cc_run_end_settled`,
`cc_unanswered_halts` with its `cc__halt_answer_state`, `cc_stage_kind`,
`cc_run_liveness` with its `cc__run_alive_judge`, `cc_run_deadline_epoch`,
`cc_display_tz_load` (`display-tz.sh`), `cc_ledger_growth_at` and `cc_mtime`
each have a function below that reads the
same bytes the same way, down to the greedy `sed` captures and the word
splitting of a `for` loop. That is deliberate: two implementations of one
predicate are only safe while something holds them together, and
`scripts/test-liveness-agreement.sh` is that something — it runs this port and
the shell functions over the same fixtures and fails on any disagreement. A
"cleaner" reading here is a disagreement there.

The one substitution is how a process is identified. The shell asks `kill -0`
and `ps -o lstart= -p` per pid; this module takes one `ps` table per scan and
answers both questions from it, with the same whitespace normalisation the
shell applies to a fingerprint.

Python 3.9 standard library only.
"""

import calendar
import json
import os
import re
import stat
import subprocess
import time
import zlib

STALL_S = 180
ABANDON_S = 3600
WINDOW_S = 3 * 86400
TERMINAL_SEGMENT_STATES = "머지됨 완료 park"
LEDGER_H1 = ("# 파이프라인 런 보고서", "# 아침 보고서")
KEEP_SERIES = frozenset(
    ["segment", "승인", "blocked", "cycle", "stage-result", "cost", "교대 기동", "run", "종료 절",
     "handoff", "중단 답", "승인 이월", "계정 이전", "버전 이동"]
)
# The row families, outside KEEP_SERIES, whose `PR` field names a pull request
# of a segment; `Ledger.pr_refs` gathers them for `run_prs`.
PR_REF_SERIES = frozenset(["checks", "원격 판독"])
# The rows that record an event of the run itself, each with the field holding
# its stamp. A run with no `run` row takes its start from the earliest of these;
# a row family outside this map (`master 판독`, `pace` and any later one) records
# something observed outside the run and is never a start.
RUN_OWN_STAMPS = {
    "교대 기동": "기록 시각", "handoff": "기록 시각", "승인": "발행 시각", "cost": "관측 시각",
    "blocked": "관측", "문서 해시": "관측",
}
# A run id dated YYYYMMDD in any local time zone cannot start before that day's
# 00:00 at UTC+14, so a start older than this is read as no start.
RUN_DATE_SLACK_S = 14 * 3600
_RUN_ID_DATE = re.compile(r"^(\d{8})-")
HALT_READ_LIMIT = 16384
WAITING_TEXT_BYTES = 400
# Halt record fields only the run detail draws, left out of the run list.
LIST_DROPPED_WAIT_KEYS = frozenset(["options", "gist", "risk", "recommend_reason"])

_ROW_HEAD = re.compile(r"^- `([^`]*)`")
_ISO = re.compile(r"(\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}(?:Z|[+-]\d{2}:\d{2}))")
_HB_GROWTH = re.compile(r".*마지막성장=([0-9][0-9]*)")
_DIGITS = re.compile(r"[0-9]+")
# A `PR` field of a checks or 원격 판독 row: `<owner>/<repo>#<n>` or a bare `<n>`.
_PR_REF = re.compile(r"(?:([A-Za-z0-9._-]+/[A-Za-z0-9._-]+)#)?([0-9]+)")


def state_home():
    return os.environ.get("XDG_STATE_HOME") or os.path.join(os.path.expanduser("~"), ".local", "state")


def run_root():
    return os.path.join(state_home(), "cc-cmds", "run")


def iso_epoch(s):
    """An ISO stamp (`Z` or a `+HH:MM` offset) as epoch seconds, or None."""
    if not s:
        return None
    m = _ISO.search(s)
    if not m:
        return None
    v = m.group(1)
    try:
        if v.endswith("Z"):
            return calendar.timegm(time.strptime(v, "%Y-%m-%dT%H:%M:%SZ"))
        base = calendar.timegm(time.strptime(v[:19], "%Y-%m-%dT%H:%M:%S"))
        sign = 1 if v[19] == "+" else -1
        return base - sign * (int(v[20:22]) * 3600 + int(v[23:25]) * 60)
    except ValueError:
        return None


def read_text(path, limit=None):
    try:
        with open(path, "rb") as f:
            data = f.read() if limit is None else f.read(limit)
    except OSError:
        return None
    return data.decode("utf-8", "replace")


def cmd_subst(path):
    """`$(cat path 2>/dev/null)` — the file with its trailing newlines removed."""
    t = read_text(path)
    return "" if t is None else t.rstrip("\n")


# ---------------------------------------------------------------------------
# Processes
# ---------------------------------------------------------------------------

def _ps_env(**extra):
    env = dict(os.environ)
    env["LC_ALL"] = "C"
    env.update(extra)
    return env


class ProcTable:
    """One `ps` reading, answering `kill -0` and the fingerprint for every pid.

    `-axo` is the spelling the shell side uses on macOS. A `ps` that rejects it
    is asked again with `-A`, which is the same selection, so the table is the
    same set of processes on either host.
    """

    def __init__(self):
        self.rows = None
        self._wake = None
        env = _ps_env()
        for argv in (["ps", "-axo", "pid=,pgid=,lstart="], ["ps", "-A", "-o", "pid=,pgid=,lstart="]):
            try:
                r = subprocess.run(argv, env=env, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL,
                                   stdin=subprocess.DEVNULL, timeout=10)
            except (OSError, subprocess.SubprocessError):
                continue
            if r.returncode != 0 or not r.stdout.strip():
                continue
            rows = {}
            for raw in r.stdout.decode("utf-8", "replace").splitlines():
                parts = raw.split(None, 2)
                if len(parts) < 3 or not parts[0].isdigit():
                    continue
                rows[int(parts[0])] = (parts[1], " ".join(parts[2].split()))
            self.rows = rows
            break

    def exists(self, pid):
        if self.rows is not None:
            return pid in self.rows
        try:
            os.kill(pid, 0)
        except (OSError, OverflowError):
            return False
        return True

    def fingerprint(self, pid):
        if self.rows is None:
            return ""
        row = self.rows.get(pid)
        return row[1] if row else ""

    def fingerprint_utc(self, pid):
        """The start time in UTC, as `fleet.sh` writes it into a run marker. The
        table's text is in this process's zone, so the pid is asked on its own."""
        try:
            r = subprocess.run(["ps", "-o", "lstart=", "-p", str(pid)], env=_ps_env(TZ="UTC0"),
                               stdout=subprocess.PIPE, stderr=subprocess.DEVNULL,
                               stdin=subprocess.DEVNULL, timeout=10)
        except (OSError, subprocess.SubprocessError):
            return ""
        return " ".join(r.stdout.decode("utf-8", "replace").split())

    def pgid(self, pid):
        if self.rows is None:
            return ""
        row = self.rows.get(pid)
        return row[0] if row else ""

    def wake(self):
        """`wake_epoch`, read once per scan as the shell reads it once per walk."""
        if self._wake is None:
            self._wake = wake_epoch()
        return self._wake


class ProcRecorder:
    """A `ProcTable` stand-in that passes every question to the table behind it
    and keeps (question, argument, answer) in the order they were asked.

    One recorder wraps one `evaluate` of one source, so the list is exactly the
    process facts that evaluation read. `alive` is set by a raw answer: an
    `exists` that came back true counts as alive whether or not the recorded
    fingerprint or group then matched, so a stage whose pid alone was reused is
    alive here too. A `wake` question counts the same way, since it is only
    asked for a waiter whose holder lives.
    """

    def __init__(self, table):
        self.table = table
        self.rows = table.rows
        self.asked = []
        self.alive = False

    def _ask(self, kind, arg, answer):
        self.asked.append((kind, arg, answer))
        return answer

    def exists(self, pid):
        a = self.table.exists(pid)
        if a:
            self.alive = True
        return self._ask("exists", pid, a)

    def fingerprint(self, pid):
        return self._ask("fingerprint", pid, self.table.fingerprint(pid))

    def fingerprint_utc(self, pid):
        return self._ask("fingerprint_utc", pid, self.table.fingerprint_utc(pid))

    def pgid(self, pid):
        return self._ask("pgid", pid, self.table.pgid(pid))

    def wake(self):
        self.alive = True
        return self._ask("wake", None, self.table.wake())


def answers_hold(asked, table):
    """Whether every recorded question asked again of `table` gets the same answer."""
    for kind, arg, answer in asked:
        a = table.wake() if kind == "wake" else getattr(table, kind)(arg)
        if a != answer:
            return False
    return True


def _pid_of(text):
    """`kill -0 "$pid"` accepts a plain decimal and nothing padded."""
    if not text or not _DIGITS.fullmatch(text):
        return None
    try:
        return int(text)
    except ValueError:
        return None


# ---------------------------------------------------------------------------
# The ported predicates (liveness.sh)
# ---------------------------------------------------------------------------

def stage_is_live(run_dir, seg, procs):
    """cc_stage_is_live."""
    if not run_dir or not seg:
        return False
    f = os.path.join(run_dir, seg + ".pid")
    if not os.path.isfile(f):
        return False
    start_f = os.path.join(run_dir, seg + ".start")
    pgid_f = os.path.join(run_dir, seg + ".pgid")
    if not (os.path.isfile(start_f) or os.path.isfile(pgid_f)):
        return False
    pid = _pid_of(cmd_subst(f))
    if pid is None or not procs.exists(pid):
        return False
    rec = cmd_subst(start_f)
    if rec:
        return rec == procs.fingerprint(pid)
    rec = "".join(cmd_subst(pgid_f).split())
    if not rec:
        return False
    now = procs.pgid(pid)
    return bool(now) and rec == now


def pid_files(run_dir):
    try:
        names = os.listdir(run_dir)
    except OSError:
        return []
    return sorted(n for n in names if n.endswith(".pid") and not n.startswith(".")
                  and os.path.isfile(os.path.join(run_dir, n)))


def live_stages(run_dir, procs):
    """cc_live_stages, returning the names — its length is the census."""
    if not run_dir:
        return []
    return [n[:-4] for n in pid_files(run_dir) if stage_is_live(run_dir, n[:-4], procs)]


def _rows(lines, series):
    head = "- `%s`" % series
    return [ln for ln in lines if ln.startswith(head)]


def _field_values(line, key):
    """`tr '|' '\\n' | sed -n 's/^ *KEY=//p' | sed 's/[[:space:]]*$//'`."""
    out = []
    pat = re.compile(r"^ *" + re.escape(key) + "=")
    for part in line.split("|"):
        m = pat.match(part)
        if m:
            out.append(part[m.end():].rstrip())
    return out


def _field_last(line, key):
    vals = _field_values(line, key)
    return vals[-1] if vals else ""


def _field_whole_values(line, key):
    """awk `split($0, f, / \\| /)`, then every piece from the second on that
    starts with `KEY=`, its value with trailing blanks dropped."""
    out = []
    head = key + "="
    for part in line.split(" | ")[1:]:
        if part.startswith(head):
            out.append(part[len(head):].rstrip(_BLANKS))
    return out


def _field_whole_is(line, key, value):
    """Whether any `KEY=` field of the line is exactly `value`."""
    return value in _field_whole_values(line, key)


def _greedy_id(line):
    """`sed -n 's/.*id=\\([^|]*\\).*/\\1/p'` — the LAST `id=` on the line."""
    i = line.rfind("id=")
    if i < 0:
        return None
    return line[i + 3:].split("|", 1)[0].rstrip()


def segment_ids(lines):
    vals = set()
    for ln in _rows(lines, "segment"):
        v = _greedy_id(ln)
        if v is not None:
            vals.add(v)
    return vals


def segment_count(lines):
    """cc_segment_count."""
    return len([v for v in segment_ids(lines) if v])


def _loop_words(values):
    """`for w in $(… | sort -u)` — unique lines, then word splitting.

    A word that occurs on two distinct lines is visited twice, as the shell
    loop visits it twice; collapsing to a set here would count it once.
    """
    out = []
    for v in sorted(values):
        out.extend(v.split())
    return out


def nonterminal_segments(lines):
    """cc_nonterminal_segments, returning the ids — its length is the count."""
    seg_rows = _rows(lines, "segment")
    out = []
    for sid in _loop_words(segment_ids(lines)):
        last = None
        needle = "id=%s " % sid
        for ln in seg_rows:
            if needle in ln:
                last = ln
        st = _field_last(last, "상태") if last is not None else ""
        ap = _field_last(last, "적용") if last is not None else ""
        if st == "머지됨" and ap == "대기":
            out.append(sid)
            continue
        if (" %s " % st) not in (" %s " % TERMINAL_SEGMENT_STATES):
            out.append(sid)
    return out


def open_approval_rows(lines):
    """cc_open_approvals' walk — (승인 id, its last row) per open approval, a
    word the loop visits twice listed twice, as the shell counts it twice."""
    rows = _rows(lines, "승인")
    values = set()
    for ln in rows:
        values.update(_field_values(ln, "승인 id"))
    out = []
    for aid in _loop_words(values):
        last = None
        needle = "| 승인 id=%s |" % aid
        for ln in rows:
            if needle in ln:
                last = ln
        if last is not None and _field_last(last, "상태") == "대기":
            out.append((aid, last))
    return out


def open_approvals(lines):
    """cc_open_approvals."""
    return len(open_approval_rows(lines))


# The path up to its `.md`, with no backtick and no closing punctuation, the
# same bytes liveness.sh's sed takes: a stage may wrap the token in backticks
# or end the sentence right after it.
_GATE_RECORD = re.compile(r"게이트 기록=`?([^ `]*\.md)")


def _halt_answer_state(numbered, tail, record=None):
    """cc__halt_answer_state over (line number, row) pairs in ledger order.

    A record no `중단 답` names takes the state of the gate record its
    `**관측 상세**` points at as `게이트 기록=<경로>`, one step only. When
    both read `없음`, the record is `자동처리` if a later attempt of its key
    ran (`_halt_auto_next`, on the original record's tail) and the record
    does not put options before a person (`_halt_person_held`); `답함` and
    `되돌림` always come first. The person-held test reads `record`, or when
    none is given the tail resolved as liveness.sh resolves it. A shift's
    evidence request about a parked segment's clauses reads `거둠` in place of
    `없음` or `되돌림` once the segment resumed (`_halt_withdrawn_line`).
    """
    st = _halt_answer_state_of(numbered, tail)
    if st == "없음" and record:
        st = _halt_pointer_state(numbered, tail, record, st)
    if st == "없음" and _halt_auto_next(numbered, tail) is not None:
        if not _halt_person_held(record or _halt_record_of_tail(tail)):
            st = "자동처리"
    return st


def _halt_record_of_tail(tail):
    """The record file a tail names: under `RUN_DIR` when its last component
    is the tail's run id, else under the state home's run directory."""
    t = tail[1:] if tail.startswith("/") else tail
    leaf = t.split("/", 1)[0]
    rest = t[len(leaf) + 1:] if t.startswith(leaf + "/") else t
    run_dir = os.environ.get("RUN_DIR", "")
    if run_dir and run_dir.rstrip("/").rsplit("/", 1)[-1] == leaf:
        return "%s/%s" % (run_dir.rstrip("/"), rest)
    state = os.environ.get("XDG_STATE_HOME") or os.path.join(os.environ.get("HOME", ""), ".local/state")
    return "%s/cc-cmds/run/%s/%s" % (state, leaf, rest)


_HALT_FENCE = "<!-- /cc-pipeline-halt v1 -->"
_HALT_OPTIONS_OPEN = re.compile(r"^\*\*선택지\*\*:[ \t]*$")
_HALT_OPTION_BARE = re.compile(r"^- `[^`]+`$")
_HALT_OPTION_DESC = re.compile(r"^- `[^`]+` — ")
_HALT_REFUTATION_STEPS = ("Step 1.5d", "Step 3 구현 중 반증", "Step 3 구현 결함 반증")


def halt_option_lines(text):
    """liveness.sh's `halt_option_lines` — the option lines of a halt record's
    `**선택지**:` block, verbatim, by the same rule: the block opens only on a
    `**선택지**:` line with nothing after the colon, closes on the next line
    starting with `**`, and the closing fence ends the read."""
    out = []
    inb = False
    for line in text.split("\n"):
        if line == _HALT_FENCE:
            break
        if inb and line.startswith("**"):
            inb = False
        if _HALT_OPTIONS_OPEN.match(line):
            inb = True
            continue
        if inb and (_HALT_OPTION_BARE.match(line) or _HALT_OPTION_DESC.match(line)):
            out.append(line)
    return out


def _halt_person_held(record):
    """liveness.sh's `cc_halt_person_held` — the record exists, is complete
    the way the gate's `중단 답` requires (its first line opens with the
    `<!-- cc-pipeline-halt v1;` header and one line is the closing fence),
    offers at least one option and its `**스텝**` begins with none of the
    three refutation tokens the gate's decision function routes without a
    person."""
    if not record:
        return False
    try:
        # newline="" keeps a carriage return where the shell's `grep -x` and
        # `awk` see it, so a CRLF record is not held here while the shell
        # passes it.
        with open(record, encoding="utf-8", errors="replace", newline="") as fh:
            text = fh.read()
    except OSError:
        return False
    lines = text.split("\n")
    if not lines[0].startswith("<!-- cc-pipeline-halt v1;") or _HALT_FENCE not in lines:
        return False
    if not halt_option_lines(text):
        return False
    step = ""
    for line in text.split("\n"):
        if line.startswith("**스텝**: "):
            step = line[len("**스텝**: "):]
            break
    return not step.startswith(_HALT_REFUTATION_STEPS)


def _halt_pointer_state(numbered, tail, record, st):
    """The state of the gate record `record` points at, or `st` unchanged."""
    try:
        with open(record, encoding="utf-8", errors="replace") as fh:
            text = fh.read()
    except OSError:
        return st
    for line in text.splitlines():
        if not line.startswith("**관측 상세**:"):
            continue
        found = _GATE_RECORD.findall(line)
        if not found:
            continue
        g = found[-1]
        if "/halt/" not in g:
            break
        pre, rest = g.rsplit("/halt/", 1)
        gtail = "/%s/halt/%s" % (pre.rsplit("/", 1)[-1], rest)
        if gtail != tail:
            st = _halt_answer_state_of(numbered, gtail)
        break
    return st


_HALT_ATTEMPT_NAME = re.compile(r"^(.+)#([0-9]+)\.md$")


def _halt_auto_next(numbered, tail):
    """cc__halt_auto_next — (M, 종류 or `-`) when a later attempt of the
    record's key left a launch evidence row, else None.

    The name after the tail's `/halt/` has no slash and reads `<key>#<N>.md`
    with N decimal, the key being everything before the last `#`; the row's
    `스테이지` equals the key and its `실행 버전` M exceeds N. M is the smallest
    such attempt, 종류 that of its first row in the ledger.
    """
    if "/halt/" not in tail:
        return None
    rest = tail.split("/halt/", 1)[1] if tail.startswith("/") else None
    if rest is None or "/" in rest:
        return None
    m = _HALT_ATTEMPT_NAME.match(rest)
    if not m:
        return None
    key, n = m.group(1), int(m.group(2))
    best = None
    kind = "-"
    for _no, ln in numbered:
        if not _launch_evidence(ln):
            continue
        if _awk_fld(ln, "스테이지") != key:
            continue
        mv = _awk_fld(ln, "실행 버전")
        if not re.fullmatch(r"[0-9]+", mv) or int(mv) <= n:
            continue
        if best is None or int(mv) < best:
            best = int(mv)
            kind = _awk_fld(ln, "종류") or "-"
    return None if best is None else (best, kind)


def _halt_answer_state_of(numbered, tail):
    """The state of the record `tail` names alone. A record a `승인 이월` row
    with `결과=들임` names is answered too, as liveness.sh reads it."""
    last = None
    stamped = set()
    for no, ln in numbered:
        if ln.startswith("- `중단 답` | ") or (
                ln.startswith("- `승인 이월` | ") and " | 결과=들임 " in ln + " "):
            for v in _field_whole_values(ln, "중단 기록"):
                if v.endswith(tail):
                    last = no
        if ln.startswith("- `blocked` | "):
            stamped.update(_field_whole_values(ln, "막힌 답 줄"))
    if last is not None and str(last) not in stamped:
        return "답함"
    if "/halt/shift/" in tail and _halt_withdrawn_line(numbered, tail) is not None:
        return "거둠"
    return "없음" if last is None else "되돌림"


def _halt_withdrawn_line(numbered, tail):
    """liveness.sh's `cc_halt_withdrawn_line` — the line that withdrew the
    evidence request whose record path ends in `tail`, or None: the first
    `segment` row, after the last cone row vouching for the record, that gives
    the row's `park 세그먼트` a `상태` other than `park`."""
    seg = ""
    line = None

    def last_of(ln, key):
        vals = _field_whole_values(ln, key)
        return vals[-1] if vals else ""

    for no, ln in numbered:
        if ln.startswith("- `blocked` | "):
            if (last_of(ln, "중단 기록").endswith(tail) and last_of(ln, "스코프") == "cone"
                    and last_of(ln, "기록 다이제스트")):
                seg = last_of(ln, "park 세그먼트")
                line = None
        elif seg and line is None and ln.startswith("- `segment` | "):
            if last_of(ln, "id") == seg and last_of(ln, "상태") not in ("", "park"):
                line = no
    return line


def unanswered_halt_records(run_dir, numbered):
    """cc_unanswered_halts — (path, `없음` or `되돌림`) per record still waiting.

    A record that reads `답함`, `자동처리` or `거둠` no longer waits for a person
    and is left out. `numbered` is None for an empty ledger argument: no `중단 답`
    is looked for and every record counts.
    """
    if run_dir.endswith("/"):
        run_dir = run_dir[:-1]
    if not run_dir or not os.path.isdir(os.path.join(run_dir, "halt")):
        return []
    leaf = run_dir.rsplit("/", 1)[-1]
    out = []
    for sub in ("halt", "halt/shift"):
        d = os.path.join(run_dir, sub)
        try:
            names = sorted(os.listdir(d))
        except OSError:
            continue
        for name in names:
            if name.startswith(".") or not name.endswith(".md") or name.endswith(".answer.md"):
                continue
            f = os.path.join(d, name)
            if not os.path.isfile(f):
                continue
            state = "없음"
            if numbered is not None:
                state = _halt_answer_state(numbered, "/%s/%s/%s" % (leaf, sub, name), f)
                if state in ("답함", "자동처리", "거둠"):
                    continue
            out.append((f, state))
    return out


_HALT_FIELD = re.compile(r"^\*\*[^*][^*]*\*\*:")
_HALT_QUESTION = "**질문 문면**:"
_HALT_BLOCKS = {"**질문 문면**:": "question", "**판정 요지**:": "gist",
                "**선택지 리스크**:": "risk", "**추천 근거**:": "recommend_reason"}
_HALT_INDENT = re.compile(r"^[ \t]*")


def _halt_block_text(lines):
    """A field block's lines as one string that keeps the record's line breaks.

    Each line loses its trailing `\\r`, spaces and tabs, keeps its leading
    indentation, and has every run of spaces and tabs after that indentation
    folded to one space. Blank lines before and after the block are dropped
    and a run of inner blank lines becomes one."""
    out = []
    for ln in lines:
        ln = ln.rstrip(" \t\r")
        ind = _HALT_INDENT.match(ln).group(0)
        body = re.sub(r"[ \t]+", " ", ln[len(ind):])
        ln = ind + body if body else ""
        if not ln and (not out or not out[-1]):
            continue
        out.append(ln)
    while out and not out[-1]:
        out.pop()
    return "\n".join(out)


def halt_record_fields(text):
    """The record's `**스킬**`·`**스텝**`·`**분류**`·`**추천**` lines, its
    `**질문 문면**` and its `**판정 요지**`·`**선택지 리스크**`·`**추천 근거**`
    blocks. A block's bounds are read as the gate's `gate_halt_record_question`
    reads the question's — it starts on its field line and ends on the next
    field line or the closing fence — and its line breaks are kept."""
    out = {"skill": None, "step": None, "class": None, "recommend": None}
    heads = {"**스킬**:": "skill", "**스텝**:": "step", "**분류**:": "class", "**추천**:": "recommend"}
    blocks = {}
    cur = None
    for ln in (text or "").split("\n"):
        for head, key in heads.items():
            if out[key] is None and ln.startswith(head):
                out[key] = ln[len(head):].strip()
        ended = None
        if cur is not None and (_HALT_FIELD.match(ln) or ln.startswith("<!-- /cc-pipeline-halt")):
            ended, cur = cur, None
        if cur is None:
            for head, key in _HALT_BLOCKS.items():
                if ln.startswith(head) and (key not in blocks or (key == "question" and ended != key)):
                    # The gate restarts the question on a later question line
                    # but takes only that line once one block has ended.
                    first = ln[len(head):].lstrip(" \t")
                    if key in blocks:
                        blocks[key] = [first]
                    else:
                        cur = key
                        blocks[key] = [first]
                    break
            continue
        blocks[cur].append(ln)
    out["question"] = _halt_block_text(blocks.get("question", []))
    for key in ("gist", "risk", "recommend_reason"):
        out[key] = _halt_block_text(blocks[key]) or None if key in blocks else None
    return out


def halt_options(text):
    """The record's options as `{"label", "text"}`, from `halt_option_lines`
    alone: a `` - `<label>` `` line has no text, and on a
    `` - `<label>` — <text> `` line the text is what follows the first ` — `."""
    out = []
    for ln in halt_option_lines(text or ""):
        ln = ln.rstrip("\r")
        end = ln.index("`", 3)
        rest = ln[end + 1:]
        out.append({"label": ln[3:end], "text": rest[len(" — "):] if rest.startswith(" — ") else None})
    return out


def stage_kind(run_dir, lines, seg):
    """cc_stage_kind — the `.kind` file, else the last `stage-result` naming the
    segment as a whole field; None for neither."""
    if not seg:
        return None
    if run_dir:
        f = os.path.join(run_dir, seg + ".kind")
        if os.path.isfile(f):
            k = _strip_blanks(read_text(f) or "")
            if k:
                return k
    last = None
    for ln in _rows(lines, "stage-result"):
        hit = False
        k = ""
        for part in ln.split("|")[1:]:
            part = part.strip(" \t")
            if part == "세그먼트=" + seg:
                hit = True
            elif part.startswith("종류="):
                k = part[len("종류="):]
        if hit:
            last = k
    return last or None


def _awk_fld(line, name):
    """The fold's awk `fld`: the last `|` piece, from the second on, that starts
    with `name=` once its leading blanks are gone, trailing blanks dropped."""
    v = ""
    head = name + "="
    for s in line.split("|")[1:]:
        s = s.lstrip(" \t")
        if s.startswith(head):
            v = s[len(head):].rstrip(" \t")
    return v


def _awk_has(line, name):
    """Whether a `|` piece, from the second on, starts with `name=` once its
    leading blanks are gone — liveness.sh's `le_has`."""
    head = name + "="
    return any(s.lstrip(" \t").startswith(head) for s in line.split("|")[1:])


def _launch_evidence(line):
    """liveness.sh's awk `launch_evidence`: a `stage-result` row of an attempt
    that really ran — a `세션 id` that is not `-` or `미상`, no `차단` field, not
    a death before the session (`답 운반` with `세션 id=미상`, or `관측`
    beginning `스폰 전 대기 중`), no `런 종료 멈춤` field (the run's own end
    stopped it and no halt record stands behind it), and `종단 부류`
    `정상 완료` or `의도된 park`.
    """
    if not line.startswith("- `stage-result`"):
        return False
    sid = _awk_fld(line, "세션 id")
    if sid in ("", "-", "미상"):
        return False
    if _awk_has(line, "차단"):
        return False
    if _awk_fld(line, "답 운반") != "" and sid == "미상":
        return False
    if _awk_fld(line, "관측").startswith("스폰 전 대기 중"):
        return False
    if _awk_has(line, "런 종료 멈춤"):
        return False
    return _awk_fld(line, "종단 부류") in ("정상 완료", "의도된 park")


_LINEAGE_B = re.compile(r"계보=B:([^ |#]+#[0-9]+)")


def _lineage_key(lin):
    """`B:<키>#<N>` as (키, N): the awk's two `sub`s and its `+ 0`."""
    k = re.sub(r"#[0-9]+$", "", lin)
    n = re.sub(r"^.*#", "", lin)
    m = re.match(r"[0-9]+", n)
    return k, int(m.group(0)) if m else 0


def _blocked_fold(lines):
    """cc__blocked_fold — (사유, 원인, 스코프, 앵커 세그먼트) per unresolved block
    that holds the whole run, in the byte order `LC_ALL=C sort` gives.

    `lines` must be every ledger line that carries a `계보=B:` lineage, in file
    order, beside the `segment`, `stage-result` and `blocked` rows: a step cone
    is released by a later attempt's lineage on any row family, and a run-scope
    `원인=불명` row with `대상=-` — a stall the gate copied from a watcher — is
    released by a later progress row, a launch evidence row of any key
    (`_launch_evidence`) or a `segment` row whose `상태` is not `park`.
    """
    seg = set()
    blocks = []
    lins = []
    lastprog = -1
    for i, ln in enumerate(lines):
        lins.append(_LINEAGE_B.findall(ln))
        if _launch_evidence(ln):
            lastprog = i
        if ln.startswith("- `segment`"):
            sid = _awk_fld(ln, "id")
            if sid != "":
                seg.add(sid)
            if _awk_fld(ln, "상태") != "park":
                lastprog = i
            continue
        if ln.startswith("- `blocked`"):
            blocks.append((i, _awk_fld(ln, "스코프"), _awk_fld(ln, "사유"),
                           _awk_fld(ln, "앵커 세그먼트"), _awk_fld(ln, "원인"),
                           _awk_fld(ln, "대상")))
    last = {}
    for i, scope, why, anchor, cause, target in blocks:
        if why == "":
            continue
        if scope == "run":
            step = False
        elif (scope == "cone" and anchor != "" and anchor not in seg
              and not anchor.startswith("clause-")
              and not anchor.startswith("베이스-")):
            # A `clause-<id>` anchor is a termination clause's evidence
            # request: it holds that clause alone, not the run. A
            # `베이스-<별칭>` anchor is the base-move check's target key: the
            # gate's condition 5 reads the base-move latch files and refuses
            # the end while one names an unanswered record, so this set does
            # not hold the run on that stop.
            step = True
        else:
            continue
        last[why] = (i, cause, step, scope, anchor, target)
    out = []
    for why, (i, cause, step, scope, anchor, target) in last.items():
        if cause == "해소":
            continue
        if not step and cause == "불명" and target == "-" and lastprog > i:
            continue
        if step and lins[i]:
            k, nn = _lineage_key(lins[i][0])
            released = False
            for later in lins[i + 1:]:
                for lin in later:
                    lk, ln_ = _lineage_key(lin)
                    if lk == k and ln_ > nn:
                        released = True
                        break
                if released:
                    break
            if released:
                continue
        out.append((why, cause, scope, anchor))
    out.sort(key=lambda t: "\t".join(t).encode("utf-8"))
    return out


def unresolved_blocked(lines):
    """cc_unresolved_blocked — (원인, 사유) per unresolved block holding the run."""
    return [(cause, why) for why, cause, _scope, _anchor in _blocked_fold(lines)]


def mtime_s(path):
    """cc_mtime — whole epoch seconds, or None."""
    try:
        if not os.path.isfile(path):
            return None
        return int(os.stat(path).st_mtime // 1)
    except OSError:
        return None


def heartbeat_growth(run_dir):
    """The `마지막성장` field: (value or None, whether the file was there)."""
    hb = os.path.join(run_dir, "watch.heartbeat")
    if not os.path.isfile(hb):
        return None, False
    text = read_text(hb)
    v = None
    for ln in (text or "").split("\n"):
        m = _HB_GROWTH.match(ln)
        if m:
            v = int(m.group(1))
    return v, True


def ledger_growth_at(run_dir, ledger_path, hb_value=None):
    """cc_ledger_growth_at. `hb_value` lets a caller hand in a remembered field."""
    if not run_dir:
        return None
    v, _present = heartbeat_growth(run_dir) if hb_value is None else (hb_value, True)
    if v is not None:
        return v
    if not ledger_path:
        return None
    return mtime_s(ledger_path)


def shift_is_live(run_dir, procs):
    """cc_shift_is_live — pid on line 1, its fingerprint on line 2, both required."""
    f = os.path.join(run_dir, "shift.live")
    if not os.path.isfile(f):
        return False
    t = read_text(f)
    rows = (t or "").split("\n")
    pid_text = "".join(rows[0].split()) if rows else ""
    rec = rows[1] if len(rows) > 1 else ""
    if not pid_text or not rec:
        return False
    pid = _pid_of(pid_text)
    if pid is None or not procs.exists(pid):
        return False
    return rec == procs.fingerprint(pid)


def run_ends_on_done(run_dir):
    """cc_run_ends_on_done."""
    return os.path.exists(os.path.join(run_dir, "ends-on-done"))


def run_end_settled(run_dir, procs):
    """cc_run_end_settled — `done` exists and no shift is still settling it."""
    if not os.path.isfile(os.path.join(run_dir, "done")):
        return False
    if not run_ends_on_done(run_dir):
        return True
    return not shift_is_live(run_dir, procs)


GRADES = {"도는중": 1, "승인대기": 2, "진행중": 3, "정산중": 3, "정지경고": 4, "종단": 5, "버려짐": 6}


def run_grade(token):
    """cc_run_grade."""
    return GRADES.get(token, 9)


# ---------------------------------------------------------------------------
# Stages waiting for an account (liveness.sh, the waiting-marker block)
# ---------------------------------------------------------------------------

_BLANKS = " \t\n\v\f\r"
_STALL_DECL = re.compile(r"(?:^|[;" + _BLANKS + r"])STALL=[0-9]+", re.M)


def _strip_blanks(s):
    """`tr -d '[:space:]'`."""
    return "".join(ch for ch in s if ch not in _BLANKS)


def _sed_line(path, n):
    """`sed -n '<n>p' path`, as `$(…)` reads it."""
    t = read_text(path)
    if t is None:
        return ""
    rows = t.split("\n")
    if rows and rows[-1] == "":
        rows.pop()
    return rows[n - 1] if len(rows) >= n else ""


def platform_supported():
    """`platform_supported` — the host seam, then `uname -s`."""
    host = os.environ.get("ORCH_HOST_OS") or os.environ.get("CC_CMDS_ORCH_HOST_OS")
    if not host:
        try:
            host = os.uname().sysname
        except AttributeError:
            host = ""
    return host == "Darwin"


def _sysctl_sec(name):
    """The field two after `sec` in `sysctl -n <name>`, or "" off macOS or on any failure."""
    if not platform_supported():
        return ""
    try:
        r = subprocess.run(["sysctl", "-n", name], stdout=subprocess.PIPE,
                           stderr=subprocess.DEVNULL, stdin=subprocess.DEVNULL, timeout=10)
    except (OSError, subprocess.SubprocessError):
        return ""
    for ln in r.stdout.decode("utf-8", "replace").split("\n"):
        f = re.split(r"[ ,]+", ln)
        for i, w in enumerate(f):
            if w == "sec":
                return f[i + 2] if i + 2 < len(f) else ""
    return ""


def wake_epoch():
    """`wake_epoch` — the field two after `sec` in `sysctl -n kern.waketime`, or ""."""
    return _sysctl_sec("kern.waketime")


def boot_epoch():
    """The host's boot time in epoch seconds, read from `sysctl -n kern.boottime`
    the way `wake_epoch` reads `kern.waketime`; None when it cannot be read."""
    v = _sysctl_sec("kern.boottime")
    return int(v) if _DIGITS.fullmatch(v) else None


# ---------------------------------------------------------------------------
# Seat sessions (the session status snapshots of the attention spool)
# ---------------------------------------------------------------------------

_UNSAFE_SID = re.compile(r"[^A-Za-z0-9_.-]")
_MEASURE = object()


def attention_root():
    """The attention spool root, or None when it is not a directory.

    Twin of `cc_attention_root` in `orchestrator/attention.sh`: a non-empty
    `CC_CMDS_ATTENTION_ROOT`, else `$HOME/.local/state/cc-cmds/attention`. The
    XDG values play no part, and the root is never created.
    """
    root = os.environ.get("CC_CMDS_ATTENTION_ROOT", "")
    if not root:
        home = os.environ.get("HOME", "")
        if not home:
            return None
        root = os.path.join(home, ".local", "state", "cc-cmds", "attention")
    return root if os.path.isdir(root) else None


def safe_sid(sid):
    """Twin of `safe_sid` in `hooks/session-status-snapshot.sh`: every character
    outside `[A-Za-z0-9_.-]` becomes `_`."""
    return _UNSAFE_SID.sub("_", sid)


class SeatTable:
    """One reading of the live session snapshots, answering whether a run's seat
    session is alive.

    A snapshot `<root>/status/<safe_sid>.json` lives while its session lives and
    is removed at `SessionEnd`. One whose `last_activity_ms` is older than the
    host's boot time cannot belong to a live session and is not counted. `boot`
    is that time in epoch seconds; left out, it is measured, and None skips the
    filter.
    """

    def __init__(self, boot=_MEASURE):
        self.root = attention_root()
        self.live = set()
        if self.root is None:
            return
        if boot is _MEASURE:
            boot = boot_epoch()
        d = os.path.join(self.root, "status")
        try:
            names = os.listdir(d)
        except OSError:
            return
        for n in names:
            if n.startswith(".") or not n.endswith(".json"):
                continue
            t = read_text(os.path.join(d, n))
            if t is None:
                continue
            try:
                ms = json.loads(t).get("last_activity_ms")
            except (ValueError, AttributeError):
                continue
            if not isinstance(ms, int) or isinstance(ms, bool):
                continue
            if boot is not None and ms < boot * 1000:
                continue
            self.live.add(n[:-len(".json")])

    def seat_active(self, run_dir):
        """None with no spool root; True when a session the run's
        `session-lineage` names has a live snapshot; False otherwise, a run
        without a lineage file included."""
        if self.root is None:
            return None
        t = read_text(os.path.join(run_dir, "session-lineage"))
        for ln in (t or "").split("\n"):
            if ln and safe_sid(ln) in self.live:
                return True
        return False


def effective_stall(run_dir, procs):
    """cc_effective_stall — the live watcher's threshold, else the watcher's one
    default declaration beside this module, else None."""
    f = os.path.join(run_dir, "watch.stall") if run_dir else ""
    if run_dir and os.path.isfile(f):
        v = _strip_blanks(_sed_line(f, 1))
        pid_text = _strip_blanks(_sed_line(f, 2))
        rec = _sed_line(f, 3)
        if _DIGITS.fullmatch(v) and _DIGITS.fullmatch(pid_text):
            pid = int(pid_text)
            if int(v) > 0 and rec and procs.exists(pid) and rec == procs.fingerprint(pid):
                return int(v)
    t = read_text(os.path.join(os.path.dirname(os.path.abspath(__file__)), "watch.sh"))
    decl = _STALL_DECL.findall(t or "")
    if len(decl) != 1:
        return None
    v = int(decl[0].rsplit("=", 1)[1])
    return v if v > 0 else None


def waiting_field(path, key):
    """cc_waiting_field — the last `key=` line's value."""
    t = read_text(path)
    if t is None:
        return ""
    head = key + "="
    v = ""
    for ln in t.split("\n"):
        if ln.startswith(head):
            v = ln[len(head):]
    return v


def rows_naming_lineage(rows, lin):
    """cc_rows_naming_lineage — the rows carrying `계보=<lin>` as a whole value."""
    pat = "계보=" + lin
    out = []
    for row in rows:
        s = row
        while True:
            i = s.find(pat)
            if i < 0:
                break
            c = s[i + len(pat):i + len(pat) + 1]
            if not re.match(r"[0-9A-Za-z_.#:-]", c):
                out.append(row)
                break
            s = s[i + len(pat):]
    return out


def waiting_is_member(run_dir, lines, ledger_path, key, procs):
    """cc_waiting_is_member — the holder still lives, no live stage holds the
    key, and the attempt has neither a `stage-result` nor a `blocked` row."""
    if not run_dir or not key:
        return False
    f = os.path.join(run_dir, key + ".waiting")
    if not os.path.isfile(f):
        return False
    pid_text = _strip_blanks(waiting_field(f, "보유자"))
    fp = waiting_field(f, "지문")
    if not _DIGITS.fullmatch(pid_text) or not fp:
        return False
    pid = int(pid_text)
    if not procs.exists(pid) or fp != procs.fingerprint(pid):
        return False
    if stage_is_live(run_dir, key, procs):
        return False
    if not ledger_path or not os.path.isfile(ledger_path):
        return True
    att = _strip_blanks(waiting_field(f, "시도"))
    lin = waiting_field(f, "계보")
    if att:
        seg_k, stage_k, att_k = "세그먼트=%s " % key, "스테이지=%s " % key, "실행 버전=%s " % att
        for ln in _rows(lines, "stage-result"):
            if (seg_k in ln or stage_k in ln) and att_k in ln:
                return False
    if lin and rows_naming_lineage(_rows(lines, "blocked"), lin):
        return False
    return True


def waiting_age_base(refreshed, wake):
    """cc_waiting_age_base — the later of refresh and wake, 0 for a non-number."""
    r = int(refreshed) if _DIGITS.fullmatch(refreshed or "") else 0
    w = int(wake) if _DIGITS.fullmatch(wake or "") else 0
    return w if w > r else r


def waiting_fresh_count(run_dir, lines, ledger_path, procs, now=None, stall=None):
    """cc_waiting_fresh_count — members whose later of refresh and wake is
    younger than the effective stall threshold."""
    return len(waiting_fresh(run_dir, lines, ledger_path, procs, now=now, stall=stall))


def waiting_fresh(run_dir, lines, ledger_path, procs, now=None, stall=None):
    """The fresh members `waiting_fresh_count` counts, as (file name, the later
    of refresh and wake) in name order."""
    return [(name, base) for name, base, fresh
            in waiting_records(run_dir, lines, ledger_path, procs, now=now, stall=stall) if fresh]


def waiting_records(run_dir, lines, ledger_path, procs, now=None, stall=None):
    """cc_waiting_records — every member as (file name, the later of refresh and
    wake, whether it is fresh) in name order."""
    if not run_dir:
        return []
    try:
        names = sorted(os.listdir(run_dir))
    except OSError:
        return []
    out = []
    first = True
    wake = ""
    for name in names:
        if not name.endswith(".waiting") or name.startswith("."):
            continue
        f = os.path.join(run_dir, name)
        if not os.path.isfile(f):
            continue
        key = name[:-len(".waiting")]
        if not waiting_is_member(run_dir, lines, ledger_path, key, procs):
            continue
        if first:
            first = False
            if now is None:
                now = int(time.time())
            wake = procs.wake()
            if stall is None:
                stall = effective_stall(run_dir, procs)
        base = waiting_age_base(_strip_blanks(waiting_field(f, "갱신")), wake)
        out.append((name, base, stall is not None and base > 0 and now - base < stall))
    return out


# ---------------------------------------------------------------------------
# The effective relay (liveness.sh, `cc_relay_is_effective` and what it calls)
# ---------------------------------------------------------------------------

_LIVENESS_DECL = {}


def liveness_decl(name):
    """The value of `<name>=<digits>` as liveness.sh declares it, read once from
    the file beside this module; None when the file holds no single declaration.
    The relay's two thresholds and the reset grace are declared there once, so
    this port reads them rather than keeping its own copy."""
    if name not in _LIVENESS_DECL:
        t = read_text(os.path.join(os.path.dirname(os.path.abspath(__file__)), "liveness.sh"))
        decl = re.findall(r"(?m)^" + re.escape(name) + r"=([0-9]+)$", t or "")
        _LIVENESS_DECL[name] = int(decl[0]) if len(decl) == 1 else None
    return _LIVENESS_DECL[name]


def relay_field(run_dir, name):
    """cc_relay_field — the last `<name>=` line of `relay.live`, or ""."""
    return waiting_field(os.path.join(run_dir, "relay.live"), name) if run_dir else ""


def relay_is_live(run_dir, procs):
    """cc_relay_is_live — pid on line 1, its fingerprint on line 2, judged as
    `cc_holder_is_live` judges them."""
    f = os.path.join(run_dir, "relay.live")
    if not os.path.isfile(f):
        return False
    pid_text = _strip_blanks(_sed_line(f, 1))
    rec = _sed_line(f, 2)
    if not _DIGITS.fullmatch(pid_text) or not rec:
        return False
    pid = int(pid_text)
    return procs.exists(pid) and procs.fingerprint(pid) == rec


def _pair_live(pid_f, rec_f, procs):
    """cc__apply_pair_live — and `cc_supervisor_is_live` on `<seg>.sup`."""
    if not os.path.isfile(pid_f):
        return False
    pid = _pid_of(_strip_blanks(read_text(pid_f) or ""))
    if pid is None or not procs.exists(pid):
        return False
    rec = cmd_subst(rec_f)
    return not rec or rec == procs.fingerprint(pid)


def supervisor_is_live(run_dir, seg, procs):
    """cc_supervisor_is_live."""
    return _pair_live(os.path.join(run_dir, seg + ".sup"), os.path.join(run_dir, seg + ".sup.start"), procs)


def _detached_records_live(d, name, procs, now):
    """cc__detached_records_live — either pair under <d>, or a launch token at
    most 60 seconds old."""
    if not d or not name:
        return False
    if _pair_live(os.path.join(d, name + ".sup"), os.path.join(d, name + ".sup.start"), procs):
        return True
    if _pair_live(os.path.join(d, name + ".sup.self"), os.path.join(d, name + ".sup.self.start"), procs):
        return True
    mt = mtime_s(os.path.join(d, name + ".launch"))
    return mt is not None and now - mt <= 60


def apply_supervisor_is_live(run_dir, seg, procs, now):
    """cc_apply_supervisor_is_live — either pair, or a launch token at most 60
    seconds old."""
    if not run_dir or not seg:
        return False
    return _detached_records_live(os.path.join(run_dir, "apply"), seg, procs, now)


def supervisor_key_is_live(run_dir, key, procs, now):
    """cc_supervisor_key_is_live — `apply:<seg>` judged under `apply/`,
    `cx:<clause id>#<round>` under `clause-exec/`; any other key is not a
    supervised run."""
    if not run_dir:
        return False
    if key.startswith("apply:") and len(key) > len("apply:"):
        return _detached_records_live(os.path.join(run_dir, "apply"), key[len("apply:"):], procs, now)
    if key.startswith("cx:") and len(key) > len("cx:"):
        return _detached_records_live(os.path.join(run_dir, "clause-exec"), key[len("cx:"):], procs, now)
    return False


def shell_iso_epoch(s):
    """cc_iso_to_epoch — the first fourteen digits as a UTC civil time, which is
    how the shell reads a stamp: an offset is not applied."""
    digits = "".join(ch for ch in (s or "") if "0" <= ch <= "9")
    if len(digits) < 14:
        return None
    y, m, d = int(digits[0:4]), int(digits[4:6]), int(digits[6:8])
    hh, mm, ss = int(digits[8:10]), int(digits[10:12]), int(digits[12:14])
    if y < 1970 or not 1 <= m <= 12 or not 1 <= d <= 31:
        return None
    return calendar.timegm((y, m, 1, hh, mm, ss, 0, 0, 0)) + (d - 1) * 86400


def _bar_fields(line):
    """awk -F'|' fields two onwards, trimmed of blanks and tabs."""
    return [p.strip(" \t") for p in line.split("|")[1:]]


def relay_result_after_ref(all_lines, run_dir):
    """cc_relay_result_after_ref over every ledger line."""
    anyref = any(v.startswith("교대#") for v in relay_field(run_dir, "reset").split(","))
    if not anyref and os.path.isfile(os.path.join(run_dir, "relay.live")):
        last = ""
        for ln in all_lines:
            if ln.startswith("- `handoff` "):
                last = ln
        if " | 사유=무기록 | " in last or last.endswith(" | 사유=무기록"):
            anyref = True
    ref = after = False
    for ln in all_lines:
        if ln.startswith("- `handoff` "):
            if anyref or " | 사유=대기 | " in ln or " | 사유=이월 | " in ln:
                ref, after = True, False
        if ln.startswith("- `stage-result` ") and ref:
            after = True
    return after


def relay_cut_cleared_at(all_lines, key):
    """cc_relay_cut_cleared_at — the `기록 시각` of the first `한도 해제` row
    below the cut row of <key>, as epoch seconds, or None."""
    if not key:
        return None
    shift = key[len("교대#"):] if key.startswith("교대#") else ""
    cut = False
    at = ""
    for ln in all_lines:
        if ln.startswith("- `stage-result` "):
            if shift == "" and ("스테이지=" + key) in _bar_fields(ln):
                cut, at = True, ""
            continue
        if ln.startswith("- `handoff` "):
            fs = _bar_fields(ln)
            if shift != "" and ("교대=" + shift) in fs and "사유=무기록" in fs:
                cut, at = True, ""
            continue
        if ln.startswith("- `한도 해제` ") and cut and at == "":
            for f in _bar_fields(ln):
                if f.startswith("기록 시각="):
                    at = f[len("기록 시각="):]
                    break
    return shell_iso_epoch(at) if at else None


def reset_grace():
    """cc_reset_grace — the declared grace, which the test hook may only shorten."""
    g = liveness_decl("CC_RESET_GRACE_SECONDS")
    t = os.environ.get("CC_GATE_RESET_GRACE_TEST_SECONDS", "")
    if g is not None and _DIGITS.fullmatch(t) and int(t) < g:
        return int(t)
    return g


def relay_wake_keys(run_dir, ledger_path, procs, now):
    """cc_relay_wake_keys, as (key, clock or None) pairs.

    THE TWO CI KEYS ARE NOT PORTED. `ci:` and `ce:` stand on the CI poller's
    verdicts and their wait clocks, which nothing here reads; a live relay
    launches the shift within one poll of either standing, so a relay this port
    calls effective while one of them is overdue would be a hung relay that
    also has a fresh `refreshed`."""
    if not os.path.isfile(os.path.join(run_dir, "relay.live")):
        return []
    all_lines = read_ledger_lines(ledger_path) if ledger_path and os.path.isfile(ledger_path) else []
    out = []
    if all_lines and relay_result_after_ref(all_lines, run_dir):
        out.append(("sr", None))
    grace = reset_grace()
    for v in relay_field(run_dir, "reset").replace(",", " ").split():
        if v == "-" or ":" not in v:
            continue
        k, ep = v.rsplit(":", 1)
        if not _DIGITS.fullmatch(ep) or not k:
            continue
        if grace is not None and now >= int(ep) + grace:
            out.append(("rl:" + k, int(ep) + grace))
        at = relay_cut_cleared_at(all_lines, k)
        if at is not None:
            out.append(("lc:" + k, at))
    for name, label in (("defer", "dl:이월"), ("resume", "fr:계정 이전")):
        ep = relay_field(run_dir, name)
        if _DIGITS.fullmatch(ep) and now >= int(ep):
            out.append((label, int(ep)))
    for k in relay_field(run_dir, "stages").replace(",", " ").split():
        if k == "-":
            continue
        if k.startswith("apply:") or k.startswith("cx:"):
            if not supervisor_key_is_live(run_dir, k, procs, now):
                out.append(("st:" + k, None))
            continue
        if not stage_is_live(run_dir, k, procs) and not supervisor_is_live(run_dir, k, procs):
            out.append(("st:" + k, None))
    return out


def relay_seen_at(run_dir, started, key):
    """cc_relay_seen_at — the watcher's first sighting of <key> for that relay."""
    t = read_text(os.path.join(run_dir, "watch.relay-seen"))
    for ln in (t or "").split("\n"):
        f = ln.split("\t")
        if len(f) >= 3 and f[0] == started and f[1] == key:
            return f[2]
    return ""


def relay_is_effective(run_dir, ledger_path, procs, now=None):
    """cc_relay_is_effective with liveness.sh's declared thresholds: a live
    relay, a `refreshed` younger than the silence, and no wake condition that
    has stood longer than the after-stage allowance."""
    if not run_dir or not relay_is_live(run_dir, procs):
        return False
    silence = liveness_decl("CC_RELAY_SILENCE_SECONDS")
    after = liveness_decl("CC_RELAY_AFTER_STAGE_SECONDS")
    if silence is None or after is None:
        return False
    if now is None:
        now = int(time.time())
    ref = relay_field(run_dir, "refreshed")
    if not _DIGITS.fullmatch(ref) or now - int(ref) >= silence:
        return False
    started = relay_field(run_dir, "started")
    for k, c in relay_wake_keys(run_dir, ledger_path, procs, now):
        if c is None:
            seen = relay_seen_at(run_dir, started, k)
            if not _DIGITS.fullmatch(seen):
                continue
            c = int(seen)
        if now - c > after:
            return False
    return True


# ---------------------------------------------------------------------------
# What is alive (liveness.sh, `cc_run_liveness` and what it calls)
# ---------------------------------------------------------------------------

def ledger_readable(path):
    """cc__readable_file — a regular file that can be read."""
    return bool(path) and os.path.isfile(path) and os.access(path, os.R_OK)


def _pid_word(text):
    """The pid a record's line spells, as `cc__pid_alive` takes it, or None when it
    is not a positive decimal."""
    v = _strip_blanks(text or "")
    return int(v) if re.fullmatch(r"[1-9][0-9]*", v) else None


def _pid_word_exists(text, procs):
    pid = _pid_word(text)
    return pid is not None and procs.exists(pid)


def holder_is_live(pid_text, rec, procs):
    """cc_holder_is_live."""
    if not _DIGITS.fullmatch(pid_text) or not rec:
        return False
    pid = int(pid_text)
    return procs.exists(pid) and procs.fingerprint(pid) == rec


def _plain_files(d, suffix):
    """The names a shell glob `<d>/*<suffix>` gives, regular files only, sorted."""
    try:
        names = os.listdir(d)
    except OSError:
        return []
    return sorted(n for n in names if n.endswith(suffix) and not n.startswith(".")
                  and os.path.isfile(os.path.join(d, n)))


def supervised_run_is_live(run_dir, procs, now):
    """cc_supervised_run_is_live — any detached apply or clause execution whose
    records `cc_supervisor_key_is_live` accepts."""
    for sub in ("apply", "clause-exec"):
        d = os.path.join(run_dir, sub)
        names = set()
        for suffix in (".sup", ".sup.self", ".launch"):
            names.update(n[:-len(suffix)] for n in _plain_files(d, suffix))
        for name in sorted(names):
            if _detached_records_live(d, name, procs, now):
                return True
    return False


def busy_dir():
    """The fleet run markers' directory, resolved as `fleet.sh` resolves it."""
    return os.path.join(os.environ.get("FLEET_PACE_ROOT") or os.path.join(state_home(), "cc-cmds", "pace"),
                        "busy")


def busy_markers(run_dir):
    """(pid text, fingerprint) of every fleet run marker carrying this run's id."""
    name = os.path.basename(run_dir.rstrip("/"))
    out = []
    if not name:
        return out
    d = busy_dir()
    for n in _plain_files(d, ""):
        rows = ((read_text(os.path.join(d, n)) or "") + "\n\n\n").split("\n")
        if _strip_blanks(rows[2]) == name:
            out.append((_strip_blanks(rows[0]), rows[1]))
    return out


def fleet_busy_is_live(run_dir, procs):
    """cc_fleet_busy_is_live — a marker of this run names a live holder."""
    for pid_text, rec in busy_markers(run_dir):
        if _DIGITS.fullmatch(pid_text) and rec and procs.exists(int(pid_text)) \
                and procs.fingerprint_utc(int(pid_text)) == rec:
            return True
    return False


def relay_wait_kind(run_dir, readable, procs):
    """cc__relay_wait_kind_into — (what a live relay waits for, the field that
    says so), or (None, None) when no relay is live. `readable` says whether
    the ledger can be read."""
    if not relay_is_live(run_dir, procs):
        return None, None
    for field, kind in (("stages", "직접작업"), ("defer", "직접작업"), ("reset", "할당량대기"),
                        ("resume", "할당량대기"), ("ci", "CI대기")):
        if relay_field(run_dir, field) in ("", "-") or (field == "ci" and not readable):
            continue
        return kind, field
    return "직접작업", "없음"


def failover_waiting_now(lines, now):
    """cc_failover_waiting_now with no slack — the latest `계정 이전` row after
    the latest `handoff` waits, and its resume time is ahead."""
    row = ""
    for ln in lines:
        if ln.startswith("- `handoff` "):
            row = ""
        elif ln.startswith("- `계정 이전` "):
            row = ln
    if " | 결과=대기 | " not in row:
        return False
    at = ""
    for f in _bar_fields(row):
        if f.startswith("재개 시각="):
            at = f[len("재개 시각="):]
    if at in ("", "-"):
        return False
    ep = shell_iso_epoch(at)
    return ep is not None and now < ep


def _record_lines(path, n):
    """The first `n` lines of a record, each \"\" when the file does not have it."""
    t = read_text(path) if os.path.isfile(path) else None
    return ((t or "").split("\n") + [""] * n)[:n]


def run_alive_judge(run_dir, lines, ledger_path, procs, now, numbered=None):
    """cc__run_alive_judge — (verdict, basis): the first clause that holds, from
    `스테이지` to `죽음`. `numbered` is the ledger as (line number, row) pairs,
    taken from `lines` when it is not given."""
    readable = ledger_readable(ledger_path)
    led = ledger_path if readable else ""
    if not readable:
        lines = []
    keys = [n[:-4] for n in pid_files(run_dir) if n[:-4] not in ("watch", "checks")]
    for k in keys:
        if stage_is_live(run_dir, k, procs):
            return "스테이지", "stage"
    waits = waiting_records(run_dir, lines, led, procs, now=now)
    fresh = set(n[:-len(".waiting")] for n, _base, is_fresh in waits if is_fresh)
    for n in _plain_files(run_dir, ".sup"):
        k = n[:-len(".sup")]
        if k not in ("watch", "checks") and k not in fresh and supervisor_is_live(run_dir, k, procs):
            return "스테이지", "supervisor"
    for k in keys:
        p = os.path.join(run_dir, k)
        if _strip_blanks(cmd_subst(p + ".start") + cmd_subst(p + ".pgid")):
            continue
        if _pid_word_exists(cmd_subst(p + ".pid"), procs):
            return "스테이지", "stage:unpaired"

    # The shift and the relay hand the run to each other, so they are read a
    # second time from their files when the first reading found neither.
    for again in (False, True):
        if shift_is_live(run_dir, procs):
            return "직접작업", "shift.live"
        pid_text, rec, l_pid, l_rec = _record_lines(os.path.join(run_dir, "shift.live"), 4)
        if not _strip_blanks(rec) and _pid_word_exists(pid_text, procs):
            return "직접작업", "shift.live:unpaired"
        if holder_is_live(_strip_blanks(l_pid), l_rec, procs):
            return "직접작업", "shift.launcher"
        if not again:
            if supervised_run_is_live(run_dir, procs, now):
                return "직접작업", "supervised"
            if fleet_busy_is_live(run_dir, procs):
                return "직접작업", "busy"
        kind, field = relay_wait_kind(run_dir, readable, procs)
        if kind == "직접작업":
            return kind, "relay:" + field
        pid_text, rec = _record_lines(os.path.join(run_dir, "relay.live"), 2)
        if not _strip_blanks(rec) and _pid_word_exists(pid_text, procs):
            return "직접작업", "relay:unpaired"
        if not again:
            held = any(not is_fresh for _n, _base, is_fresh in waits)
            for n in _plain_files(run_dir, ".waiting"):
                f = os.path.join(run_dir, n)
                if not held and not waiting_field(f, "지문"):
                    held = _pid_word_exists(waiting_field(f, "보유자"), procs)
            if held:
                return "직접작업", "waiting:holder"
            if fresh:
                return "할당량대기", "waiting"
            if failover_waiting_now(lines, now):
                return "할당량대기", "failover"
        if kind:
            return kind, "relay:" + field

    if not readable:
        return "불명", "원장없음"
    n = open_approvals(lines)
    if n > 0:
        return "사람대기", "승인:%d" % n
    n = len(unanswered_halt_records(run_dir, list(enumerate(lines, 1)) if numbered is None else numbered))
    if n > 0:
        return "사람대기", "정지기록:%d" % n
    return "죽음", "없음"


def run_liveness(run_dir, lines, ledger_path, procs, now, numbered=None):
    """cc_run_liveness's verdict and basis: `종단` first, then what is alive."""
    done = os.path.join(run_dir, "done")
    try:
        if os.stat(done).st_size > 0:
            return "종단", "done"
    except OSError:
        pass
    if ledger_readable(ledger_path) and not os.path.exists(done) and not run_ends_on_done(run_dir):
        if _run_state_front(run_dir, lines, ledger_path, procs, now)[0] == "종단":
            return "종단", "원장종단"
    return run_alive_judge(run_dir, lines, ledger_path, procs, now, numbered=numbered)


def _run_state_front(run_dir, lines, ledger_path, procs, now, live=None):
    """cc__run_state_front — (도는중, 종단, 정산중, 승인대기 or None, whether the
    run sits in the settlement window)."""
    if live is None:
        live = live_stages(run_dir, procs)
    # A fresh waiter and an effective relay are folded into the live count, as
    # the shell folds them; the names list stays the running stages, which is
    # what the detail shows.
    if (len(live) > 0 or waiting_fresh_count(run_dir, lines, ledger_path, procs, now=now) > 0
            or relay_is_effective(run_dir, ledger_path, procs, now=now)):
        return "도는중", False
    blocked_n = len(unresolved_blocked(lines))
    pend = open_approvals(lines)
    nonterm = len(nonterminal_segments(lines))
    n_seg = segment_count(lines)
    settle = False
    if blocked_n == 0:
        if os.path.isfile(os.path.join(run_dir, "done")):
            return ("종단" if run_end_settled(run_dir, procs) else "정산중"), False
        if pend == 0 and nonterm == 0 and n_seg >= 1:
            if run_ends_on_done(run_dir):
                settle = True
            else:
                return "종단", False
    if pend > 0:
        return "승인대기", settle
    return None, settle


def run_state(run_dir, lines, ledger_path, procs, stall=STALL_S, abandon=ABANDON_S,
              now=None, growth=None, live=None):
    """cc_run_state over a ledger already read into `lines`."""
    return run_state_wait(run_dir, lines, ledger_path, procs, stall, abandon,
                          now=now, growth=growth, live=live)[0]


def run_state_wait(run_dir, lines, ledger_path, procs, stall=STALL_S, abandon=ABANDON_S,
                   now=None, growth=None, live=None, numbered=None):
    """cc_run_state's token and its `CC_RUN_STATE_WAIT`: the verdict a 진행중 or
    정산중 came from, else None."""
    if now is None:
        now = int(time.time())
    token, settle = _run_state_front(run_dir, lines, ledger_path, procs, now, live=live)
    if token:
        return token, None
    verdict, _basis = run_alive_judge(run_dir, lines, ledger_path, procs, now, numbered=numbered)
    if verdict == "스테이지":
        return "도는중", None
    if verdict in ("직접작업", "할당량대기", "CI대기"):
        return ("정산중" if settle else "진행중"), verdict
    return _run_state_idle(run_dir, ledger_path, verdict, settle, stall, abandon, now, growth), None


def _run_state_idle(run_dir, ledger_path, verdict, settle, stall, abandon, now, growth):
    """The rest of `cc_run_state`: a run with nothing alive, by its ledger's age."""
    grew = growth if growth is not None else ledger_growth_at(run_dir, ledger_path)
    if grew is None:
        return "버려짐"
    idle = now - grew
    if idle < 0:
        idle = 0
    if idle >= abandon:
        return "버려짐"
    if verdict == "죽음" or idle >= stall:
        return "정지경고"
    if settle:
        return "정산중"
    return "진행중"


def read_ledger_lines(path):
    if not path:
        return []
    t = read_text(path)
    if t is None:
        return []
    lines = t.split("\n")
    if lines and lines[-1] == "":
        lines.pop()
    return lines


# ---------------------------------------------------------------------------
# Incremental ledger reading
# ---------------------------------------------------------------------------

def split_fields(line):
    """A row's fields as a dict, first value winning, `|` inside backticks kept."""
    parts, buf, in_code = [], [], False
    for ch in line:
        if ch == "`":
            in_code = not in_code
            buf.append(ch)
        elif ch == "|" and not in_code:
            parts.append("".join(buf))
            buf = []
        else:
            buf.append(ch)
    parts.append("".join(buf))
    out = {}
    for p in parts[1:]:
        p = p.strip()
        if "=" not in p:
            continue
        k, v = p.split("=", 1)
        k = k.strip()
        if k and k not in out:
            v = v.strip()
            if len(v) >= 2 and v[0] == "`" and v[-1] == "`":
                v = v.strip("`")
            out[k] = v
    return out


class Ledger:
    """An append-only ledger read by offset.

    Remembered by (dev, inode, offset). Bytes after the last newline are left
    for the next read, so a row being written is never parsed in half. A
    shorter file or a different inode starts over. Only the row families the
    dashboard reads are kept, and beside them every line carrying a `계보=B:`
    lineage; `자율 승인`, which is most of every ledger, is otherwise passed over.
    `stage-wait` is not a kept family; besides whatever its lineage keeps of
    it, the last such row per lineage is held in `last_wait`, because the wait
    heartbeat rewrites it every chunk and the dashboard reads only the latest
    cause.

    Every kept row's ledger line number (the first line is 1, as awk's `NR`)
    is held in `linenos`, beside `rows` and as long. The count stops where the
    read stops, at the last newline, so a row being written is numbered when
    it is read. A `자율 승인` row is a judgment only when its head says so and
    its `kind` field is exactly `judgment`; those go to `judged` as (line
    number, row), and a `자율 승인` line kept for its lineage is not one.

    `own_times` holds, in file order, the stamp of every row of a family in
    `RUN_OWN_STAMPS`, read from that family's field; `run_started_at` reads it
    when the ledger has no `run` row.

    `pr_refs` holds the pull requests the `checks` and `원격 판독` rows name,
    which are not kept families, as (line number, segment, number, slug or
    None) in file order. The segment is the row's `세그먼트`, `-` when empty or
    absent; the slug is the `<owner>/<repo>` of a `PR=<owner>/<repo>#<n>`, and
    a bare `PR=<n>` has none. A (segment, number, slug) already held is not
    added again, so the checks rows a poll rewrites do not grow it.
    """

    def __init__(self, path):
        self.path = path
        self.ident = None
        self.offset = 0
        self.size = None
        self.mtime_ns = None
        self.mtime = None
        self.missing = True
        self._reset()

    def _reset(self):
        self.offset = 0
        self.rows = []
        self.linenos = []
        self.judged = []
        self.last_wait = {}
        self.nlines = 0
        self.first_line = None
        self.own_times = []
        self.pr_refs = []
        self._pr_seen = set()

    def refresh(self):
        try:
            st = os.stat(self.path)
        except OSError:
            self.missing = True
            self.ident = None
            self.size = self.mtime_ns = self.mtime = None
            self._reset()
            return
        self.missing = False
        ident = (st.st_dev, st.st_ino)
        if ident != self.ident or st.st_size < self.offset:
            self.ident = ident
            self._reset()
        self.size = st.st_size
        self.mtime_ns = st.st_mtime_ns
        self.mtime = int(st.st_mtime // 1)
        if st.st_size <= self.offset:
            return
        try:
            with open(self.path, "rb") as f:
                f.seek(self.offset)
                data = f.read(st.st_size - self.offset)
        except OSError:
            return
        cut = data.rfind(b"\n")
        if cut < 0:
            return
        self.offset += cut + 1
        for raw in data[:cut].split(b"\n"):
            self.nlines += 1
            self._ingest(raw.decode("utf-8", "replace"), self.nlines)

    def _ingest(self, line, no):
        if self.first_line is None:
            self.first_line = line
        m = _ROW_HEAD.match(line)
        if m and m.group(1) in RUN_OWN_STAMPS:
            t = iso_epoch(split_fields(line).get(RUN_OWN_STAMPS[m.group(1)]))
            if t is not None:
                self.own_times.append(t)
        if (m and m.group(1) == "자율 승인" and "| kind=judgment |" in line
                and _field_whole_is(line, "kind", "judgment")):
            self.judged.append((no, line))
        if m and m.group(1) == "stage-wait":
            lin = split_fields(line).get("계보", "")
            if lin:
                self.last_wait[lin] = line
        if m and m.group(1) in PR_REF_SERIES:
            f = split_fields(line)
            pm = _PR_REF.fullmatch(f.get("PR") or "")
            if pm:
                key = (f.get("세그먼트") or "-", pm.group(2), pm.group(1))
                if key not in self._pr_seen:
                    self._pr_seen.add(key)
                    self.pr_refs.append((no,) + key)
        if m and m.group(1) in KEEP_SERIES:
            self.rows.append((m.group(1), line))
            self.linenos.append(no)
        elif "계보=B:" in line:
            # The blocked fold releases a step cone on a later attempt's lineage,
            # which any line may carry, so those lines are kept in file order.
            self.rows.append((m.group(1) if m else None, line))
            self.linenos.append(no)

    def lines(self):
        return [ln for _s, ln in self.rows]

    def numbered(self, name=None):
        """(line number, row) per kept row, or per row of one family."""
        return [(no, ln) for no, (s, ln) in zip(self.linenos, self.rows) if name is None or s == name]

    def series(self, name):
        return [ln for s, ln in self.rows if s == name]


def run_started_at(led, run_id):
    """A run's start as epoch seconds, or None when no record supports one.

    The first `run` row's `시작`, else the first of the ledger's `own_times`.
    When the run id begins with a date, a candidate before that date's 00:00Z
    less `RUN_DATE_SLACK_S` is not taken.
    """
    if led is None:
        return None
    floor = None
    m = _RUN_ID_DATE.match(run_id or "")
    if m:
        try:
            floor = calendar.timegm(time.strptime(m.group(1), "%Y%m%d")) - RUN_DATE_SLACK_S
        except ValueError:
            floor = None
    for ln in led.series("run"):
        t = iso_epoch(split_fields(ln).get("시작"))
        if t is not None and (floor is None or t >= floor):
            return t
        break
    for t in led.own_times:
        if floor is None or t >= floor:
            return t
    return None


def ledger_h1(path):
    t = read_text(path, 512)
    if not t:
        return None
    return t.split("\n", 1)[0]


def is_ledger_file(path):
    name = os.path.basename(path)
    if not name.endswith(".md"):
        return False
    if "." in name[:-3]:
        return False
    h1 = ledger_h1(path) or ""
    return any(h1.startswith(h) for h in LEDGER_H1)


def base_of(ledger_path):
    marker = "/docs/pipeline-run/"
    i = ledger_path.find(marker)
    if i < 0:
        return None
    return ledger_path[:i]


# ---------------------------------------------------------------------------
# Manifest
# ---------------------------------------------------------------------------

def parse_manifest(path):
    text = read_text(path)
    if text is None:
        return None
    out = {"steps": [], "goal": None, "deadline": None, "ceiling": None, "clauses": [], "anchor": None,
           "targets": [], "adoptions": {}}
    section = None
    in_json = False
    buf = []
    for ln in text.split("\n"):
        if ln.startswith("## "):
            section = ln[3:].strip()
            continue
        if section == "실행 계획":
            if ln.startswith("```json"):
                in_json = True
                buf = []
                continue
            if in_json and ln.startswith("```"):
                in_json = False
                try:
                    plan = json.loads("\n".join(buf))
                    for s in plan.get("steps") or []:
                        out["steps"].append({
                            "id": str(s.get("id", "")),
                            "skill": str(s.get("skill", "")),
                            "depends_on": [str(d) for d in (s.get("depends_on") or [])],
                        })
                except (ValueError, AttributeError, TypeError):
                    pass
                continue
            if in_json:
                buf.append(ln)
        if ln.startswith("**앵커 키**:"):
            out["anchor"] = ln.split(":", 1)[1].strip()
        elif ln.startswith("**종료 지점**:"):
            out["goal"] = ln.split(":", 1)[1].strip()
        elif ln.startswith("**벽시계 마감**:"):
            out["deadline"] = ln.split(":", 1)[1].strip()
        elif ln.startswith("**비용 천장**:"):
            out["ceiling"] = ln.split(":", 1)[1].strip()
        elif ln.startswith("- `종료 절`"):
            f = split_fields(ln)
            if f.get("id"):
                out["clauses"].append({"id": f["id"], "text": f.get("문면", "")})
        elif ln.startswith("- `target`"):
            f = split_fields(ln)
            out["targets"].append({"alias": f.get("별칭"), "slug": f.get("원격 슬러그"),
                                   "main": f.get("메인 워크트리")})
        elif ln.startswith("- `세그먼트 입양`"):
            f = split_fields(ln)
            seg, wt = f.get("세그먼트"), f.get("워크트리")
            if seg and wt and wt != "-":
                out["adoptions"][seg] = wt
    return out


_LAUNCH_STAMP = r"[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z"
_LAUNCH = re.compile(r"schema=cc-run-launch v1\nauthorized_at=(" + _LAUNCH_STAMP + r")\nlaunched_at=("
                     + _LAUNCH_STAMP + r")\nshift_s=(0|[1-9][0-9]{0,9})\nclass=(?:급함|사람|무인)\n")
_INSTANT = re.compile(r"([0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2})(?:Z|([+-])([0-9]{2}):([0-9]{2}))")


def iso_instant(s):
    """cc__iso_instant_into — epoch seconds of a stamp ending in `Z` or `±HH:MM`,
    or None. The wall-clock part must render back to itself, and an offset has at
    most 59 minutes and lies within ±14:00."""
    m = _INSTANT.fullmatch(s)
    ep = shell_iso_epoch(m.group(1)) if m else None
    if ep is None or time.strftime("%Y-%m-%dT%H:%M:%S", time.gmtime(ep)) != m.group(1):
        return None
    if m.group(2):
        off = int(m.group(3)) * 3600 + int(m.group(4)) * 60
        if int(m.group(4)) > 59 or off > 50400:
            return None
        ep += -off if m.group(2) == "+" else off
    return ep


def manifest_deadline(text):
    """cc__manifest_deadline_into — the value of the first `**벽시계 마감**: ` line
    of the `## 인가` section, or \"\"."""
    head = "**벽시계 마감**: "
    inb = False
    for ln in text.split("\n"):
        if ln == "## 인가":
            inb = True
        elif inb and ln.startswith("## "):
            break
        elif inb and ln.startswith(head):
            return ln[len(head):]
    return ""


def launch_shift(path):
    """cc__launch_shift_into — the `shift_s` of a launch record, or None when the
    file is not exactly its five lines."""
    m = _LAUNCH.fullmatch(read_text(path) or "") if os.path.isfile(path) else None
    if not m or shell_iso_epoch(m.group(1)) is None or shell_iso_epoch(m.group(2)) is None:
        return None
    return int(m.group(3))


def effective_deadline(run_dir, manifest_path):
    """cc_run_deadline_epoch, telling apart the two cases the shell answers with
    one status: (`있음`, epoch), (`없음`, the manifest's text or None) when the
    manifest sets no deadline, and (`판독실패`, that text or None) when the
    manifest, the deadline or the `launch` record does not read. `run_dir` is
    None for a run whose directory is gone."""
    text = read_text(manifest_path) if manifest_path and os.path.isfile(manifest_path) else None
    if text is None:
        return "판독실패", None
    raw = manifest_deadline(text)
    if raw in ("", "없음", "(없음)"):
        return "없음", raw or None
    ep = iso_instant(raw)
    if ep is None:
        return "판독실패", raw
    launch = os.path.join(run_dir, "launch") if run_dir else ""
    if launch and os.path.lexists(launch):
        shift = launch_shift(launch)
        if shift is None:
            return "판독실패", raw
        ep += shift
    return "있음", ep


_SLUG = re.compile(r"[A-Za-z0-9._-]+/[A-Za-z0-9._-]+")


def _target_slug_of_worktree(targets, worktree):
    """The `원격 슬러그` of the target whose main worktree the worktree is or
    was cut from as `<main>-run-…`; the longest main wins, so `/w/cc` does not
    claim `/w/cc-cmds-run-…`. None when no target matches."""
    best = None
    for t in targets:
        main = t.get("main")
        if main and (worktree == main or worktree.startswith(main + "-run-")):
            if best is None or len(main) > len(best.get("main")):
                best = t
    return best.get("slug") if best else None


def run_prs(segment_rows, pr_refs, manifest):
    """`{seg, number, url}` per pull request the ledger names for a segment.

    `segment_rows` is (line number, row) per `segment` row and `pr_refs` is
    `Ledger.pr_refs`. Every (segment, number) a `segment` row's `PR=<n>` or a
    checks or 원격 판독 row names is listed once, in the order its first line
    stands in the ledger. A number named under segment `-` joins the first
    pair a real segment holds for the same number, and is listed under `-`
    only when there is none.

    The slug is the first of these that is `<owner>/<repo>`: the pair's
    checks slug (the first one named), the segment's last `레포=`, the target
    whose main worktree matches the segment's last `워크트리=` (else its
    `세그먼트 입양` worktree in the manifest), and the one target's
    `원격 슬러그` when the manifest has exactly one. None of them leaves `url`
    null.
    """
    manifest = manifest or {}
    targets = manifest.get("targets") or []
    adoptions = manifest.get("adoptions") or {}
    single = targets[0].get("slug") if len(targets) == 1 else None
    pairs = {}

    def add(seg, n, no, slug):
        p = pairs.get((seg, n))
        if p is None:
            pairs[(seg, n)] = p = {"line": no, "slugs": []}
        elif no < p["line"]:
            p["line"] = no
        if slug and slug not in p["slugs"]:
            p["slugs"].append(slug)

    repo, worktree = {}, {}
    for no, ln in segment_rows:
        f = split_fields(ln)
        sid = f.get("id")
        if not sid:
            continue
        if f.get("레포"):
            repo[sid] = f["레포"]
        w = f.get("워크트리")
        if w and w != "-":
            worktree[sid] = w
        n = f.get("PR")
        if n and _DIGITS.fullmatch(n):
            add(sid, n, no, None)
    loose = []
    for no, seg, n, slug in pr_refs:
        if seg == "-":
            loose.append((no, n, slug))
        else:
            add(seg, n, no, slug)
    for no, n, slug in loose:
        owners = [k for k in pairs if k[0] != "-" and k[1] == n]
        if owners:
            p = pairs[min(owners, key=lambda k: pairs[k]["line"])]
            if slug and slug not in p["slugs"]:
                p["slugs"].append(slug)
        else:
            add("-", n, no, slug)

    out = []
    for (seg, n), p in sorted(pairs.items(), key=lambda kv: kv[1]["line"]):
        w = worktree.get(seg) or adoptions.get(seg)
        cands = p["slugs"] + [repo.get(seg), _target_slug_of_worktree(targets, w) if w else None, single]
        slug = next((c for c in cands if c and _SLUG.fullmatch(c)), None)
        url = "https://github.com/%s/pull/%s" % (slug, n) if slug else None
        out.append({"seg": seg, "number": int(n), "url": url})
    return out


# ---------------------------------------------------------------------------
# The display time zone (display-tz.sh)
# ---------------------------------------------------------------------------

_TZ_UTC = re.compile(r"[Uu][Tt][Cc]|[Zz]")
_TZ_OFFSET = re.compile(r"[+-][0-9][0-9]:[0-9][0-9]")


def display_tz(value=None):
    """cc_display_tz_load — (offset seconds, label) for `CC_CMDS_AUTOPILOT_TZ`,
    read verbatim. `[0-9]` and `fullmatch` keep to the shell's `case`: ASCII
    digits only, and the whole string, a trailing newline included."""
    v = os.environ.get("CC_CMDS_AUTOPILOT_TZ", "") if value is None else value
    if _TZ_UTC.fullmatch(v):
        return 0, "UTC"
    if not _TZ_OFFSET.fullmatch(v):
        return 32400, "KST"
    hh, mm = int(v[1:3]), int(v[4:6])
    if mm > 59:
        return 32400, "KST"
    off = hh * 3600 + mm * 60
    if v[0] == "-":
        off = -off
    if off < -43200 or off > 50400:
        return 32400, "KST"
    if off == 32400:
        return off, "KST"
    if off == 0:
        return off, "UTC"
    return off, "UTC" + v


def day_key(epoch, off):
    """`YYYY-MM-DD` of an instant in the display zone."""
    return time.strftime("%Y-%m-%d", time.gmtime(epoch + off))


def day_start(epoch, off):
    """The display zone's midnight on or before an instant, as epoch seconds."""
    return epoch - (epoch + off) % 86400


def ceiling_usd(ceiling):
    if not ceiling:
        return None
    m = re.search(r"[0-9]+(?:\.[0-9]+)?", ceiling)
    return float(m.group(0)) if m else None


# ---------------------------------------------------------------------------
# Stage logs
# ---------------------------------------------------------------------------

_SUP_END = "스테이지 종단 — "
_SUP_REATTACH = "스테이지 재부착 — "


def read_sup(path):
    """First-line start, the stage's terminal line, and re-attach times."""
    text = read_text(path)
    if text is None:
        return None
    lines = text.split("\n")
    start = iso_epoch(lines[0][:25]) if lines and lines[0] else None
    end = None
    reattach = []
    for ln in lines:
        if _SUP_END in ln and end is None:
            tok = ln.split(_SUP_END, 1)[1].split(" ", 1)[0]
            if "#" not in tok:
                end = iso_epoch(ln[:25])
        elif _SUP_REATTACH in ln:
            t = iso_epoch(ln[:25])
            if t is not None:
                reattach.append(t)
    return {"start": start, "end": end, "reattach": reattach}


def result_duration_ms(path):
    """`duration_ms` of the stream's last `"type":"result"` line, read from the end."""
    try:
        size = os.path.getsize(path)
        with open(path, "rb") as f:
            back = min(size, 1 << 20)
            f.seek(size - back)
            tail = f.read(back)
    except OSError:
        return None
    for raw in reversed(tail.split(b"\n")):
        if b'"type":"result"' not in raw and b'"type": "result"' not in raw:
            continue
        try:
            obj = json.loads(raw.decode("utf-8", "replace"))
        except ValueError:
            continue
        v = obj.get("duration_ms") if isinstance(obj, dict) else None
        return v if isinstance(v, (int, float)) else None
    return None


# ---------------------------------------------------------------------------
# Runs
# ---------------------------------------------------------------------------

class RunSource:
    """One run as found on disk: a run directory with a ledger, or a ledger alone."""

    def __init__(self, run_id, run_dir, ledger_path):
        self.id = run_id
        self.run_dir = run_dir
        self.ledger_path = ledger_path
        self.base = base_of(ledger_path) if ledger_path else None
        self.ledger = Ledger(ledger_path) if ledger_path else None
        self.hb_value = None
        # The last evaluation kept for reuse (`Reuse`), or None.
        self.kept = None
        # (관측 시각, 누적 usd) per `cost` row, kept beside a reused evaluation:
        # the day's share is taken from it at every request.
        self.cost_points = []


# The states whose evaluation can be reused. While the files and the process
# facts an evaluation read stay as they were, time moving forward does not
# take a run out of any of them: an abandoned run's idle time only grows, a
# waiter that is not fresh only gets staler, and a dead relay or supervisor
# does not come back by the clock alone. A state the clock does move
# (진행중 to 정지경고, 정지경고 to 버려짐) is evaluated at every request.
REUSABLE_STATES = ("종단", "버려짐", "승인대기")


class Reuse:
    """One evaluation kept on its source: the row before banding, the `now` it
    was taken at, its reuse key, the process questions it asked with their
    answers, whether any answer was alive, whether that `ps` reading succeeded,
    and the heartbeat mtime the per-request `watch_age_s` is computed from.

    A model with `full_every` set also keeps the cheap key (`quick_key`) taken
    with the evaluation and the wall-clock second (`full_due`) before which a
    matching cheap key stands in for the full one; both stay None otherwise."""

    __slots__ = ("out", "now", "key", "asked", "alive", "ps_ok", "hbm", "quick", "full_due")

    def __init__(self, out, now, key, asked, alive, ps_ok, hbm, quick=None, full_due=None):
        self.out = out
        self.now = now
        self.key = key
        self.asked = asked
        self.alive = alive
        self.ps_ok = ps_ok
        self.hbm = hbm
        self.quick = quick
        self.full_due = full_due


def _stat_key(path):
    """(inode, size, mtime_ns) of `path`, or None when it cannot be stat'ed."""
    try:
        st = os.stat(path)
    except OSError:
        return None
    return (st.st_ino, st.st_size, st.st_mtime_ns)


def manifest_path(src):
    """The manifest `Model.manifest` reads for a source, or None without a base."""
    if not src.base:
        return None
    return os.path.join(src.base, "docs", "pipeline-run", src.id + ".plan.md")


def dir_entries_stamp(run_dir):
    """(name, kind, size, mtime_ns, inode) for every entry right under the run
    directory, in name order. A pid, `.start` or `.pgid` file rewritten in
    place, and an entry created, removed or renamed, each change this."""
    out = []
    try:
        it = os.scandir(run_dir)
    except OSError:
        return None
    with it:
        for e in it:
            try:
                st = e.stat()
            except OSError:
                try:
                    st = e.stat(follow_symlinks=False)
                except OSError:
                    out.append((e.name, None, None, None, None))
                    continue
            out.append((e.name, stat.S_IFMT(st.st_mode), st.st_size, st.st_mtime_ns, st.st_ino))
    out.sort()
    return tuple(out)


def reuse_key(src):
    """What a kept evaluation stands on besides the process facts.

    Every source: the ledger's size and mtime and the manifest's stat. A source
    with a run directory adds the directory's own mtime, every entry right
    under it, the `halt/` and `halt/shift/` listings with their mtimes, the
    mtime of `log/`, every entry of `apply/` and `clause-exec/`, and the fleet
    run markers that carry this run's id. Evaluation reads nothing under
    `log/`, so its entries are not part of the key."""
    led = src.ledger
    mp = manifest_path(src)
    key = (
        led.size if led else None,
        led.mtime_ns if led else None,
        _stat_key(mp) if mp else None,
    )
    rd = src.run_dir
    if not rd:
        return key
    try:
        rd_mt = os.stat(rd).st_mtime_ns
    except OSError:
        rd_mt = None
    log = _stat_key(os.path.join(rd, "log"))
    return key + (rd_mt, dir_entries_stamp(rd), halt_stamp(rd), log[2] if log else None,
                  dir_entries_stamp(os.path.join(rd, "apply")),
                  dir_entries_stamp(os.path.join(rd, "clause-exec")), tuple(busy_markers(rd)))


def _mtime_ns(path):
    try:
        return os.stat(path).st_mtime_ns
    except OSError:
        return None


def quick_key(src):
    """The cheap part of `reuse_key`, or None for a source without a run
    directory (whose full key already lists no directory).

    The ledger's size and mtime, the manifest's stat, and the mtimes of the run
    directory, `halt/`, `halt/shift/`, `log/`, `apply/`, `clause-exec/` and the
    fleet run markers' directory: one stat each. An entry created, removed or
    renamed right under the run directory, or a new file in one of the others,
    changes one of those mtimes; a file rewritten in place does not, and only
    the full key sees it."""
    rd = src.run_dir
    if not rd:
        return None
    led = src.ledger
    mp = manifest_path(src)
    return (
        led.size if led else None,
        led.mtime_ns if led else None,
        _stat_key(mp) if mp else None,
        _mtime_ns(rd),
        _mtime_ns(os.path.join(rd, "halt")),
        _mtime_ns(os.path.join(rd, "halt", "shift")),
        _mtime_ns(os.path.join(rd, "log")),
        _mtime_ns(os.path.join(rd, "apply")),
        _mtime_ns(os.path.join(rd, "clause-exec")),
        _mtime_ns(busy_dir()),
    )


def due_offset(name, every):
    """A fixed second in [0, every) for a run id, the same in every process,
    so the first full comparisons of many runs kept at once spread out."""
    return zlib.crc32(os.fsencode(name)) % every


def watch_age(hbm, now):
    """`watch_age_s` at `now` from the heartbeat mtime, None without one."""
    return None if hbm is None else max(0, now - hbm)


def halt_stamp(run_dir):
    out = []
    for sub in ("halt", "halt/shift"):
        d = os.path.join(run_dir, sub)
        try:
            names = sorted(os.listdir(d))
        except OSError:
            continue
        for n in names:
            try:
                out.append((sub, n, os.stat(os.path.join(d, n)).st_mtime_ns))
            except OSError:
                pass
    return tuple(out)


_ACTION_TAIL = ("대상", "절단점", "막는 세그먼트")


def approval_text(row):
    """The approval's question. An action approval's question is one fixed
    sentence, so its target, cut point and blocked segment follow it."""
    f = split_fields(row)
    text = f.get("질문 문면", "")
    if f.get("절단점") in ("판단", "경계"):
        return text
    tail = ["%s %s" % (k, f[k]) for k in _ACTION_TAIL if f.get(k) and f[k] != "-"]
    return text + (" — " + " · ".join(tail) if tail else "")


VISUAL_NO_DOC = "볼 화면 없음 — 이 런에 설계 문서가 없습니다"
VISUAL_NO_SIDECAR = "캔버스 아직 없음 — 시각 단계(S2V)가 화면을 아직 만들지 않았습니다"
VISUAL_NO_SCREENS = "캔버스 아직 없음 — 시각 사이드카에 화면이 없습니다"
VISUAL_PUBLISH_FAILED = "캔버스 아직 없음 — S2P 발행이 실패해 중단 기록이 답을 기다립니다"
VISUAL_UNPUBLISHED = "캔버스 아직 없음 — S2P 가 아직 발행하지 않았습니다"
_SCREEN_URL = re.compile(r"https?://\S+")


def _step_is(step, prefixes):
    """Whether a halt step equals one of `prefixes` or starts with `<prefix> — `."""
    s = step or ""
    return any(s == p or s.startswith(p + " — ") for p in prefixes)


def _visual_halts(waiting, prefixes):
    """The visual publish stage's halt items of `waiting` whose step matches."""
    return [w for w in waiting if w.get("kind") == "중단 기록"
            and (w.get("skill") or "").startswith("visual-publish")
            and _step_is(w.get("step"), prefixes)]


def visual_answer_ref(waiting):
    """The `ref` of the latest visual-judgement, design-system or direction
    halt among `waiting`, or None. An item with no `since` counts as the
    earliest."""
    best = None
    for w in _visual_halts(waiting, ("시각-판정", "디자인-시스템-판정", "방향-판정")):
        if best is None or (w.get("since") or 0) >= (best.get("since") or 0):
            best = w
    return best["ref"] if best else None


def visual_doc_key(base, design_doc):
    """The design document as a path relative to `base`, or None when it is
    absolute and outside `base`."""
    if not design_doc:
        return None
    if os.path.isabs(design_doc):
        root = (base or "").rstrip("/") + "/"
        if not base or not design_doc.startswith(root):
            return None
        return design_doc[len(root):]
    return design_doc


def sidecar_screens(text):
    """[(screen id, canvas url or None)] in the sidecar's order. A screen's url
    is the value of the first `**아티팩트**: ` line of its block when it is one
    http or https address with no space."""
    out = []
    cur = None
    for ln in text.split("\n"):
        if ln.startswith("### "):
            cur = None
            if ln.startswith("### 화면 "):
                cur = [ln[len("### 화면 "):].strip(), None, False]
                out.append(cur)
            continue
        if cur is not None and not cur[2] and ln.startswith("**아티팩트**: "):
            cur[2] = True
            v = ln[len("**아티팩트**: "):].strip()
            if _SCREEN_URL.fullmatch(v):
                cur[1] = v
    return [(sid, url) for sid, url, _seen in out]


def slice_screen_ids(text, segment):
    """The id list of the `**화면**: ` line of `### 슬라이스 <segment>` inside
    the design document's `## 구현 슬라이싱`, or None when there is no such
    list (no section, block or line, or the value `없음`)."""
    if not text or not segment:
        return None
    in_sec = in_blk = False
    head = "### 슬라이스 " + segment
    for ln in text.split("\n"):
        if ln.startswith("## "):
            in_sec = ln == "## 구현 슬라이싱"
            in_blk = False
            continue
        if not in_sec:
            continue
        if ln.startswith("### "):
            in_blk = ln == head or ln.startswith(head + " — ")
            continue
        if in_blk and ln.startswith("**화면**: "):
            v = ln[len("**화면**: "):].strip()
            if not v or v == "없음":
                return None
            return [s.strip() for s in v.split(", ") if s.strip()]
    return None


def visual_info(base, design_doc, segment, waiting, docs):
    """The `visual` of a visual approval item: the screens its blocked segment
    builds, the reason when none has a canvas, and the halt to answer.

    `docs` caches the design document and sidecar texts across the items of
    one detail request; this reads files and writes none."""
    info = {"segment": segment, "screens": [], "missing": None,
            "answer_ref": visual_answer_ref(waiting)}
    if not design_doc:
        info["missing"] = VISUAL_NO_DOC
        return info
    if "sidecar" not in docs:
        key = visual_doc_key(base, design_doc)
        docs["sidecar"] = docs["doc"] = None
        if key is not None and base:
            name = (key[:-3] if key.endswith(".md") else key).replace("/", "-") + ".md"
            docs["sidecar"] = read_text(os.path.join(base, "docs", "visual", name))
            docs["doc"] = read_text(os.path.join(base, key))
    if docs["sidecar"] is None:
        info["missing"] = VISUAL_NO_SIDECAR
        return info
    screens = sidecar_screens(docs["sidecar"])
    if not screens:
        info["missing"] = VISUAL_NO_SCREENS
        return info
    ids = slice_screen_ids(docs["doc"], segment)
    if ids is not None:
        urls = dict(screens)
        screens = [(sid, urls.get(sid)) for sid in ids]
    info["screens"] = [{"id": sid, "url": url} for sid, url in screens]
    if not any(url for _sid, url in screens):
        info["missing"] = (VISUAL_PUBLISH_FAILED if _visual_halts(waiting, ("발행-실패",))
                           else VISUAL_UNPUBLISHED)
    return info


def detail_waiting(waiting, lines, base, design_doc):
    """The detail response's `waiting`: a new list in which each visual
    approval item (an approval whose row reads `판단 부류=시각-승인`) is a copy
    carrying `visual`. The items of `waiting` are shared with the list
    response and are not changed."""
    rows = None
    docs = {}
    out = []
    for w in waiting:
        if w.get("kind") == "승인":
            if rows is None:
                rows = dict(open_approval_rows(lines))
            f = split_fields(rows[w["ref"]]) if w.get("ref") in rows else {}
            if f.get("판단 부류") == "시각-승인":
                seg = f.get("막는 세그먼트")
                w = dict(w)
                w["visual"] = visual_info(base, design_doc, seg if seg and seg != "-" else None,
                                          waiting, docs)
        out.append(w)
    return out


WAIT_UNKNOWN = "원인 미상"
WAIT_REASON_GROUP = {
    "group-exhausted": "계정 한도",
    "resume-bound-exhausted": "계정 한도",
    "no-room": "계정 여유 부족",
    "unknown-concurrency": "계정 여유 부족",
    "resume-bound-no-room": "계정 여유 부족",
    "resume-bound-borrowed": "계정 여유 부족",
    "pinned-borrowed": "계정 여유 부족",
    "host-saturated": "호스트 포화",
    "fifo-yield": "차례·임대 대기",
    "lease-lock-busy": "차례·임대 대기",
    "lease-contention": "차례·임대 대기",
    "lease-hold-busy": "차례·임대 대기",
    "lease-hold-lost": "차례·임대 대기",
    "wait-end-refused": "차례·임대 대기",
}
WAIT_GROUP_TEXT = {
    "계정 한도": "계정 한도 대기",
    "계정 여유 부족": "계정 여유 부족 대기",
    "호스트 포화": "호스트 포화 대기",
    "차례·임대 대기": "차례·임대 대기",
    WAIT_UNKNOWN: "원인 미상 대기",
}
_HOST_CELL = re.compile(r"^포화 ratio=(\d+) ncpu=(\d+) 표본=(\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}Z)$")
_FLEET_DECL = {}


def fleet_leave_permille():
    """The value of `readonly FLEET_HOST_LEAVE_PERMILLE=<digits>` as fleet.sh
    declares it, read once from the file beside this module; None when the file
    holds no single declaration. The declaration carries a `readonly` prefix and
    a trailing comment, so `liveness_decl` cannot read it."""
    if "leave" not in _FLEET_DECL:
        t = read_text(os.path.join(os.path.dirname(os.path.abspath(__file__)), "fleet.sh"))
        decl = re.findall(r"(?m)^readonly FLEET_HOST_LEAVE_PERMILLE=([0-9]+)(?:\s.*)?$", t or "")
        _FLEET_DECL["leave"] = int(decl[0]) if len(decl) == 1 else None
    return _FLEET_DECL["leave"]


def wait_host(cell):
    """A `stage-wait` row's `호스트` cell as the gate writes it for a saturated
    host, or None for `-` or any other shape."""
    m = _HOST_CELL.match(cell or "")
    if not m:
        return None
    return {"ratio_permille": int(m.group(1)), "ncpu": int(m.group(2)),
            "sampled_at": iso_epoch(m.group(3)), "leave_permille": fleet_leave_permille()}


def wait_item(name, base, row):
    """One fresh waiter as a `waiting` item: its group comes from the `근거` of
    the last `stage-wait` row of its lineage, and is `원인 미상` when there is no
    row, no `근거` cell or a value outside the vocabulary."""
    f = split_fields(row) if row else {}
    reason = f.get("근거")
    group = WAIT_REASON_GROUP.get(reason, WAIT_UNKNOWN)
    until = f.get("까지")
    return {"kind": group, "text": WAIT_GROUP_TEXT[group], "reason": reason,
            "until": iso_epoch(until) if until and until != "-" else None,
            "host": wait_host(f.get("호스트")),
            "ref": name, "since": base, "returned": False}


def waiting_items(approvals, halts, waiters, run_dir=None, last_wait=None):
    """`waiting`: open approvals, then unanswered halt records, then fresh waiters.

    A waiter's cause is looked up by the `계보` of its marker in `last_wait`,
    the ledger's last `stage-wait` row per lineage."""
    last_wait = last_wait or {}
    out = []
    seen = set()
    for aid, row in approvals:
        if aid in seen:
            continue
        seen.add(aid)
        out.append({"kind": "승인", "text": approval_text(row), "ref": aid,
                    "since": iso_epoch(split_fields(row).get("발행 시각")), "returned": False})
    for path, state in halts:
        body = read_text(path, HALT_READ_LIMIT)
        rec = halt_record_fields(body)
        out.append({"kind": "중단 기록", "text": rec["question"], "ref": path, "since": mtime_s(path),
                    "returned": state == "되돌림", "skill": rec["skill"], "step": rec["step"],
                    "class": rec["class"], "recommend": rec["recommend"],
                    "options": halt_options(body), "gist": rec["gist"], "risk": rec["risk"],
                    "recommend_reason": rec["recommend_reason"]})
    for name, base in waiters:
        lin = waiting_field(os.path.join(run_dir, name), "계보") if run_dir else ""
        out.append(wait_item(name, base, last_wait.get(lin) if lin else None))
    return out


def clip_bytes(text, n=WAITING_TEXT_BYTES):
    """The text cut at `n` UTF-8 bytes, never inside a character."""
    b = (text or "").encode("utf-8")
    if len(b) <= n:
        return text
    return b[:n].decode("utf-8", "ignore")


def run_now(run_dir, lines, numbered, live, ended):
    """`now`: the live stage, else the last handoff's blocked point while no
    stage result has followed it; None for an ended or reclaimed run and for
    neither."""
    if run_dir is None:
        return None
    if live:
        name = live[0]
        attempt = None
        f = os.path.join(run_dir, name + ".attempt")
        if os.path.isfile(f):
            attempt = _strip_blanks(read_text(f) or "") or None
        return {"stage": name, "kind": stage_kind(run_dir, lines, name), "attempt": attempt, "blocked": None}
    if ended:
        return None
    last_handoff = None
    for no, ln in numbered:
        if ln.startswith("- `handoff`"):
            last_handoff = ln
        elif ln.startswith("- `stage-result`"):
            last_handoff = None
    if last_handoff is None:
        return None
    point = split_fields(last_handoff).get("막힌 지점")
    if not point:
        return None
    return {"stage": None, "kind": None, "attempt": None, "blocked": point.split("\n", 1)[0]}


_RESULT_PREFIX = (("종료 조건 성립", "종료 조건 성립"), ("경계 ", "경계"), ("무효화", "무효화"),
                  ("질의 잔여 ", "질의 잔여"), ("P0 잔존", "P0 잔존"))


def run_result(run_dir, state):
    """`result` of an ended run, from the first line of `done`."""
    if state != "종단":
        return None
    if run_dir is None:
        return {"class": "미상", "label": None, "line": None}
    text = read_text(os.path.join(run_dir, "done"))
    if text is None:
        return {"class": "파생 종단", "label": None, "line": None}
    line = text.split("\n", 1)[0]
    head, _sp, rest = line.partition(" ")
    if not _ISO.fullmatch(head):
        rest = line
    out = {"class": "미상", "label": None, "line": line}
    if rest.startswith("종단 — "):
        body = rest[len("종단 — "):]
        for prefix, cls in _RESULT_PREFIX:
            if body.startswith(prefix):
                out["class"] = cls
                if cls == "경계":
                    out["label"] = "경계 " + body[len(prefix):].split(" ", 1)[0]
                break
    return out


def is_experiment(base):
    """Whether a run's base sits under `<state home>/cc-cmds/`."""
    if not base:
        return False
    b = os.path.realpath(base.rstrip("/") or "/")
    home = os.path.realpath(state_home().rstrip("/") or "/")
    return b.startswith(home.rstrip("/") + "/cc-cmds/")


def today_share(points, midnight):
    """The last cumulative cost less the last one observed before midnight."""
    if not points:
        return 0.0
    before = 0.0
    for t, cum in points:
        if t is not None and t < midnight:
            before = cum
    return points[-1][1] - before


class ListSnapshot:
    """Every run evaluated once at one `now`, which every filter's view reads.

    `pairs` holds (row, cost points) per source in key order and then
    (row, None) per run directory without a `ledger-path`. The cost points are
    the list the evaluation left on its source; an evaluation replaces that
    list rather than changing it, so a later evaluation does not touch it. A
    view never changes a row or anything inside one."""

    __slots__ = ("now", "pairs", "tz_off", "tz_label")

    def __init__(self, now, pairs, tz_off, tz_label):
        self.now = now
        self.pairs = pairs
        self.tz_off = tz_off
        self.tz_label = tz_label


class Model:
    """Every run under the run root and every reclaimed ledger beside them."""

    def __init__(self, root=None, stall=STALL_S, abandon=ABANDON_S, window=WINDOW_S, reuse=True,
                 full_every=0):
        """`reuse=False` evaluates every run afresh at every request and keeps
        nothing; it exists for the tests that hold reuse against a fresh
        evaluation, and no setting outside the code turns it on.

        `full_every=0` compares the whole `reuse_key` of a kept evaluation at
        every request. A positive `full_every` (seconds) compares only
        `quick_key` until the kept evaluation's `full_due`, and the whole key
        from then on, so a file rewritten in place under a kept run is seen at
        the latest `2 × full_every` after the first keep and `full_every` after
        each full comparison. Run directories without a `ledger-path` keep
        their `shell_time` the same way. Only the dashboard server's list
        model sets it."""
        self.root = root or run_root()
        self.stall = stall
        self.abandon = abandon
        self.window = window
        self.reuse = reuse
        self.full_every = full_every
        self.sources = {}
        self.shells = []
        # name -> (run directory mtime_ns, shell_time, full_due), with full_every.
        self.shell_times = {}
        self.manifests = {}
        self.dur_cache = {}

    # -- discovery ---------------------------------------------------------

    def discover(self):
        try:
            names = sorted(os.listdir(self.root))
        except OSError:
            names = []
        seen = set()
        shells = []
        ledgers = set()
        for name in names:
            rd = os.path.join(self.root, name)
            if not os.path.isdir(rd):
                continue
            lp_file = os.path.join(rd, "ledger-path")
            if not os.path.isfile(lp_file):
                shells.append(name)
                continue
            lp = cmd_subst(lp_file).strip()
            seen.add(name)
            src = self.sources.get(name)
            if src is None or src.ledger_path != lp or src.run_dir != rd:
                src = RunSource(name, rd, lp)
                self.sources[name] = src
            if lp:
                ledgers.add(os.path.realpath(lp))
        bases = set()
        for src in list(self.sources.values()):
            if src.run_dir and src.id in seen and src.base and os.path.exists(os.path.join(src.base, ".git")):
                bases.add(src.base)
        for base in sorted(bases):
            pdir = os.path.join(base, "docs", "pipeline-run")
            try:
                files = sorted(os.listdir(pdir))
            except OSError:
                continue
            for fn in files:
                stem = fn[:-3] if fn.endswith(".md") else None
                if stem is None or "." in stem:
                    continue
                if os.path.isdir(os.path.join(self.root, stem)):
                    continue
                path = os.path.join(pdir, fn)
                if os.path.realpath(path) in ledgers:
                    continue
                key = "reclaimed:" + path
                src = self.sources.get(key)
                if src is None:
                    if not is_ledger_file(path):
                        continue
                    src = RunSource(stem, None, path)
                    self.sources[key] = src
                seen.add(key)
        for key in list(self.sources):
            if key not in seen:
                del self.sources[key]
        self.shells = shells
        kept_shells = set(shells)
        for name in [n for n in self.shell_times if n not in kept_shells]:
            del self.shell_times[name]

    def find(self, run_id):
        src = self.sources.get(run_id)
        if src is not None:
            return src
        for key, s in self.sources.items():
            if s.run_dir is None and s.id == run_id:
                return s
        return None

    def lookup(self, run_id):
        """The source the detail shows for `run_id`, without a full discovery
        when the run directory is there.

        An id that is empty, starts with `.` or holds `/`, a backslash or NUL
        names no source. A directory of that name under the run root is judged
        as `discover` judges it: without a `ledger-path` file it is a shell and
        names no source, otherwise its kept source is used, made anew when the
        ledger path or the directory differs. Only when no such directory
        exists is the full discovery run, to find a reclaimed run. Kept
        directory sources whose directory is gone are dropped first, so the
        kept set never outgrows the runs on disk."""
        for key in [k for k, s in self.sources.items() if s.run_dir and not os.path.isdir(s.run_dir)]:
            del self.sources[key]
        if (not run_id or run_id.startswith(".") or "/" in run_id or "\\" in run_id
                or "\0" in run_id):
            return None
        rd = os.path.join(self.root, run_id)
        if os.path.isdir(rd):
            lp_file = os.path.join(rd, "ledger-path")
            if not os.path.isfile(lp_file):
                return None
            lp = cmd_subst(lp_file).strip()
            src = self.sources.get(run_id)
            if src is None or src.ledger_path != lp or src.run_dir != rd:
                src = RunSource(run_id, rd, lp)
                self.sources[run_id] = src
            return src
        self.discover()
        return self.find(run_id)

    def manifest(self, src):
        path = manifest_path(src)
        if path is None:
            return None
        try:
            st = os.stat(path)
        except OSError:
            return None
        key = (st.st_ino, st.st_size, st.st_mtime_ns)
        hit = self.manifests.get(path)
        if hit and hit[0] == key:
            return hit[1]
        m = parse_manifest(path)
        self.manifests[path] = (key, m)
        return m

    # -- per-run evaluation ------------------------------------------------

    def _growth(self, src):
        if src.run_dir is None:
            return src.ledger.mtime if src.ledger and not src.ledger.missing else None
        v, present = heartbeat_growth(src.run_dir)
        if v is not None:
            src.hb_value = v
        elif present and src.hb_value is not None:
            # A heartbeat is rewritten with `>`, so a reader can catch it empty.
            # An empty read keeps the previous value rather than falling back.
            v = src.hb_value
        if v is not None:
            return v
        if src.ledger and not src.ledger.missing:
            return src.ledger.mtime
        return None

    def evaluate(self, src, procs, now, seats=None):
        """One run's row. `seats` is the `SeatTable` of this request; without
        one, no seat is judged and a waiting run's attention does not depend on
        its seat."""
        if src.ledger:
            src.ledger.refresh()
        if not self.reuse:
            out, _hbm = self._evaluate(src, procs, now)
            self._band(out, now, seats)
            return out
        every = self.full_every
        quick = quick_key(src) if every > 0 else None
        kept = src.kept
        if (quick is not None and kept is not None and kept.quick is not None
                and kept.full_due is not None and now < kept.full_due and quick == kept.quick
                and self._holds(src, kept, procs, now)):
            return self._reused(kept, now, seats)
        key = reuse_key(src)
        if kept is not None and self._reusable(src, kept, key, procs, now):
            if every > 0:
                kept.quick = quick
                kept.full_due = now + every
            return self._reused(kept, now, seats)
        rec = ProcRecorder(procs)
        out, hbm = self._evaluate(src, rec, now)
        if out["state"] in REUSABLE_STATES:
            src.kept = Reuse(dict(out), now, key, rec.asked, rec.alive, rec.rows is not None, hbm)
            if every > 0:
                src.kept.quick = quick
                src.kept.full_due = now + every + due_offset(src.id, every)
        else:
            src.kept = None
        self._band(out, now, seats)
        return out

    def _reused(self, kept, now, seats):
        out = dict(kept.out)
        out["watch_age_s"] = watch_age(kept.hbm, now)
        self._band(out, now, seats)
        return out

    @staticmethod
    def _reusable(src, kept, key, procs, now):
        """Whether the kept evaluation stands at this request: the key is the
        same and `_holds` holds."""
        if kept.key != key:
            return False
        return Model._holds(src, kept, procs, now)

    @staticmethod
    def _holds(src, kept, procs, now):
        """Every reuse condition but the key: the kept state is one of the
        three, it read no live process fact out of a successful `ps`, this
        request's `ps` succeeded and answers every recorded question the same
        way, and the clock has not gone back. A reclaimed run reads no process
        fact, so `ps` does not decide it. The process facts are checked at
        every request whatever `full_every` says."""
        if kept.out["state"] not in REUSABLE_STATES or now < kept.now:
            return False
        if src.run_dir is None:
            return True
        if not kept.ps_ok or kept.alive or procs.rows is None:
            return False
        return answers_hold(kept.asked, procs)

    def _evaluate(self, src, procs, now):
        """One run's row before banding, and the heartbeat mtime its
        `watch_age_s` was computed from."""
        lines = src.ledger.lines() if src.ledger else []
        live = live_stages(src.run_dir, procs) if src.run_dir else []
        growth = self._growth(src)
        numbered = src.ledger.numbered() if src.ledger else []
        wait = None
        if src.run_dir is None:
            state = run_state_reclaimed(lines)
        else:
            state, wait = run_state_wait(src.run_dir, lines, src.ledger_path, procs, self.stall,
                                         self.abandon, now=now, growth=growth, live=live,
                                         numbered=numbered)
            # The shell answers a `done` run before it reads any growth clock,
            # so the done-tail's 정산중 is not the age ladder's and stays. A run
            # with something alive reads 도는중, or carries the verdict it came
            # from in `wait`, and is left alone here, whatever its growth clock
            # says.
            if (growth is None and wait is None and state not in ("도는중", "종단", "승인대기")
                    and not os.path.isfile(os.path.join(src.run_dir, "done"))):
                state = "버려짐"
        seg_state = {}
        seg_merged = set()
        for ln in src.ledger.series("segment") if src.ledger else []:
            f = split_fields(ln)
            sid = f.get("id")
            if sid:
                seg_state[sid] = f.get("상태", "")
                if seg_state[sid] == "머지됨":
                    seg_merged.add(sid)
        # A segment that went through 머지됨 and ended 완료 counts as merged;
        # `done` is a 완료 with no merge in its history. One that ended in any
        # other state after a merge counts by that last state.
        seg = {"total": len(seg_state), "merged": 0, "done": 0, "park": 0, "open": 0}
        for sid, st in seg_state.items():
            if st == "머지됨" or (st == "완료" and sid in seg_merged):
                seg["merged"] += 1
            elif st == "완료":
                seg["done"] += 1
            elif st == "park":
                seg["park"] += 1
            else:
                seg["open"] += 1
        cost = None
        points = []
        for ln in src.ledger.series("cost") if src.ledger else []:
            f = split_fields(ln)
            try:
                cost = float(f.get("누적 usd"))
            except (TypeError, ValueError):
                continue
            points.append((iso_epoch(f.get("관측 시각")), cost))
        src.cost_points = points
        manifest = self.manifest(src)
        hbm = mtime_s(os.path.join(src.run_dir, "watch.heartbeat")) if src.run_dir else None
        if src.run_dir is None:
            ended = None
            for ln in src.ledger.series("cost") if src.ledger else []:
                t = iso_epoch(split_fields(ln).get("관측 시각"))
                if t is not None:
                    ended = t
            if ended is None and src.ledger:
                ended = src.ledger.mtime
        elif state == "종단":
            ended = mtime_s(os.path.join(src.run_dir, "done"))
            if ended is None and src.ledger:
                ended = src.ledger.mtime
        else:
            ended = src.ledger.mtime if src.ledger and not src.ledger.missing else None
        notes = []
        if src.run_dir is None:
            notes.append("런 디렉터리 회수됨")
        if src.ledger is None or src.ledger.missing:
            notes.append("원장 없음")
        if manifest is None:
            notes.append("매니페스트 없음")
        out = {
            "id": src.id,
            "base": src.base,
            "slug": (manifest or {}).get("anchor"),
            "state": state,
            "wait": wait,
            "grade": run_grade(state),
            "goal": (manifest or {}).get("goal"),
            "last_growth": growth,
            "cost_usd": cost,
            "seg": seg,
            "live_stages": live,
            "watch_age_s": watch_age(hbm, now),
            "run_dir": src.run_dir,
            "ended_at": ended,
            "notes": notes,
        }
        led = src.ledger
        halts = unanswered_halt_records(src.run_dir, numbered) if src.run_dir else []
        waiters = (waiting_fresh(src.run_dir, lines, src.ledger_path, procs, now=now)
                   if src.run_dir else [])
        out["waiting"] = waiting_items(open_approval_rows(lines), halts, waiters, src.run_dir,
                                       led.last_wait if led else {})
        out["now"] = run_now(src.run_dir, lines, numbered, live, state == "종단")
        out["result"] = run_result(src.run_dir, state)
        out["prs"] = run_prs(led.numbered("segment") if led else [], led.pr_refs if led else [], manifest)
        out["started_at"] = run_started_at(led, src.id)
        out["deadline_state"], out["deadline"] = effective_deadline(src.run_dir, manifest_path(src))
        out["experiment"] = is_experiment(src.base)
        return out, hbm

    def _band(self, out, now, seats=None):
        state = out["state"]
        notes = [n for n in out["notes"] if n != "승인대기(오래됨)"]
        if out["run_dir"] is None:
            band = "older"
        elif state in ("도는중", "진행중", "정산중", "정지경고"):
            band = "live"
        elif state == "승인대기":
            g = out.get("last_growth")
            if g is not None and now - g < self.window:
                band = "live"
            else:
                band = "older"
                notes.append("승인대기(오래됨)")
        else:
            e = out.get("ended_at")
            band = "recent" if e is not None and now - e < self.window else "older"
        out["band"] = band
        out["notes"] = notes
        # A run asking a person needs one only while its seat session is alive
        # and it is not abandoned; the seat is judged for asking runs alone.
        asking = any(w["kind"] in ("승인", "중단 기록") for w in out["waiting"])
        seat = None
        if state == "종단":
            attention = "ended"
        elif out["run_dir"] is not None and asking:
            if seats is not None:
                seat = seats.seat_active(out["run_dir"])
            attention = "dead" if state == "버려짐" or seat is False else "need"
        elif state == "버려짐":
            attention = "dead"
        else:
            attention = "watch"
        out["attention"] = attention
        out["hidden"] = attention == "dead"
        out["seat_active"] = seat
        s = out["started_at"]
        if s is None:
            out["elapsed_s"] = None
        elif state == "종단":
            out["elapsed_s"] = out["ended_at"] - s if out["ended_at"] is not None else None
        else:
            out["elapsed_s"] = now - s
        out["deadline_left_s"] = out["deadline"] - now if out["deadline_state"] == "있음" else None
        e = out["ended_at"]
        out["ended_day"] = day_key(e, display_tz()[0]) if e is not None else None

    # -- the list ----------------------------------------------------------

    def shell_row(self, name, now):
        """The list row of a run directory with no `ledger-path`: abandoned and
        hidden, its time the latest file time `shell_time` reads. No manifest can
        be found from it, so its deadline is one that did not read."""
        t = self._shell_time(name, now)
        return {
            "id": name, "base": None, "slug": None, "state": "버려짐", "wait": None, "grade": 6,
            "band": "older", "goal": None, "last_growth": t, "cost_usd": None,
            "seg": {"total": 0, "merged": 0, "done": 0, "park": 0, "open": 0},
            "live_stages": [], "watch_age_s": None,
            "run_dir": os.path.join(self.root, name), "ended_at": t,
            "notes": ["ledger-path 없음"], "hidden": True,
            "attention": "dead", "seat_active": None, "waiting": [], "now": None, "result": None, "prs": [],
            "experiment": False, "started_at": None, "elapsed_s": None, "deadline": None,
            "deadline_state": "판독실패", "deadline_left_s": None,
            "ended_day": day_key(t, display_tz()[0]) if t is not None else None,
        }

    def _shell_time(self, name, now):
        """`shell_time` of a run directory without a `ledger-path`. With
        `full_every` set, a value is kept per name and read again only when the
        directory's own mtime moved or its `full_due` has come."""
        rd = os.path.join(self.root, name)
        every = self.full_every
        if every <= 0:
            return shell_time(rd)
        try:
            mt = os.lstat(rd).st_mtime_ns
        except OSError:
            self.shell_times.pop(name, None)
            return shell_time(rd)
        hit = self.shell_times.get(name)
        if hit is not None and hit[0] == mt and now < hit[2]:
            return hit[1]
        t = shell_time(rd)
        due = now + every + (0 if hit is not None else due_offset(name, every))
        self.shell_times[name] = (mt, t, due)
        return t

    def snapshot(self, now=None):
        """Every run evaluated once at `now`, before any filter: the part of
        the list that does not depend on the request's filters."""
        if now is None:
            now = int(time.time())
        self.discover()
        procs = ProcTable()
        seats = SeatTable()
        off, label = display_tz()
        pairs = []
        for key in sorted(self.sources):
            src = self.sources[key]
            row = self.evaluate(src, procs, now, seats)
            pairs.append((row, src.cost_points))
        for name in self.shells:
            pairs.append((self.shell_row(name, now), None))
        return ListSnapshot(now, pairs, off, label)

    def runs(self, days="3", base=None, dead=False, now=None, exp=False):
        """The list: `view` of a fresh `snapshot`."""
        return self.view(self.snapshot(now), days=days, base=base, dead=dead, exp=exp)

    def view(self, snap, days="3", base=None, dead=False, exp=False):
        """The list of one snapshot under one set of filters. Every row, the
        run directories without a `ledger-path` after the evaluated sources,
        goes through one order: the base filter, then the period (which a
        `need` or live run does not get), then experiment hiding, then
        abandoned hiding. So a hidden count holds only rows the chosen base and
        period keep, and turning a view switch on adds exactly as many rows as
        its hidden count said. `bases` is gathered before any filter, after
        experiment hiding alone. `hidden_no_seat` is the part of `hidden`
        hidden for a dead seat alone: a waiting run that is not abandoned.

        The snapshot is shared by every view, so nothing in it is changed: a
        kept row is a shallow copy carrying its own clipped `waiting` list."""
        now = snap.now
        span = None if days == "all" else int(days) * 86400
        off, label = snap.tz_off, snap.tz_label
        midnight = day_start(now, off)
        rows = []
        hidden = 0
        hidden_no_seat = 0
        hidden_exp = 0
        bases = set()
        period_usd = today_usd = 0.0
        by_base = {}
        for r, points in snap.pairs:
            if exp or not r["experiment"]:
                if r["base"]:
                    bases.add(r["base"])
            if base and r["base"] != base:
                continue
            if r["attention"] != "need" and r["band"] != "live" and span is not None:
                t = r["ended_at"] if r["ended_at"] is not None else r["last_growth"]
                if t is None or now - t > span:
                    continue
            if r["experiment"] and not exp:
                hidden_exp += 1
                continue
            if r["hidden"] and not dead:
                hidden += 1
                if r["seat_active"] is False and r["state"] != "버려짐":
                    hidden_no_seat += 1
                continue
            r = dict(r)
            r["waiting"] = [{k: (clip_bytes(v) if k == "text" else v) for k, v in w.items()
                             if k not in LIST_DROPPED_WAIT_KEYS} for w in r["waiting"]]
            rows.append(r)
            k = r["base"] or "-"
            by_base[k] = by_base.get(k, 0.0) + (r["cost_usd"] or 0.0)
            period_usd += r["cost_usd"] or 0.0
            if points is not None:
                today_usd += today_share(points, midnight)
        rows.sort(key=lambda r: (0 if r["band"] == "live" else 1,
                                 r["grade"] if r["band"] == "live" else 0,
                                 -(r["ended_at"] or r["last_growth"] or 0)))
        return {"generated_at": now, "runs": rows, "hidden": hidden, "hidden_no_seat": hidden_no_seat,
                "bases": sorted(bases), "hidden_experiment": hidden_exp,
                "totals": {"period_usd": period_usd, "today_usd": today_usd, "by_base": by_base},
                "today": day_key(now, off), "tz_label": label, "tz_offset_s": off}

    def live_count(self, now=None):
        """The idle check's census: live as the top band defines it.

        A directory whose `done` is settled reads 종단 and is skipped; one whose
        `done` is not settled yet is the done-tail's 정산중 and is evaluated
        whatever its growth clock says. Otherwise only directories whose growth
        clock is inside the window are evaluated, since nothing outside that set
        can be in the top band.
        """
        if now is None:
            now = int(time.time())
        self.discover()
        procs = None
        n = 0
        for src in self.sources.values():
            if src.run_dir is None:
                continue
            done = os.path.isfile(os.path.join(src.run_dir, "done"))
            if done:
                if procs is None:
                    procs = ProcTable()
                if run_end_settled(src.run_dir, procs):
                    continue
            if src.ledger:
                src.ledger.refresh()
            g = self._growth(src)
            if not done and (g is None or now - g >= self.window):
                continue
            if procs is None:
                procs = ProcTable()
            r = self.evaluate(src, procs, now)
            if r["band"] == "live":
                n += 1
        return n

    # -- the detail --------------------------------------------------------

    def shell_detail(self, run_id):
        """The detail of a run directory with no `ledger-path`, or None.

        It answers only an id that `lookup` accepts the form of and that names
        a real directory (not a link) under the run root without a
        `ledger-path` file. It shows what is left on disk: `started-at`, the
        latest file time, the halt records under `halt/` and `halt/shift/`
        chosen as `unanswered_halt_records` chooses them (each cut at
        SHELL_HALT_BYTES, at most SHELL_HALTS of them) and the file names
        under `log/` (at most SHELL_LOGS). A symbolic link is neither read nor
        listed, so no file outside the run directory reaches the screen; an
        entry that cannot be read is left out."""
        if (not run_id or run_id.startswith(".") or "/" in run_id or "\\" in run_id
                or "\0" in run_id):
            return None
        rd = os.path.join(self.root, run_id)
        if os.path.islink(rd) or not os.path.isdir(rd):
            return None
        if os.path.lexists(os.path.join(rd, "ledger-path")):
            return None
        started = None
        sa = os.path.join(rd, "started-at")
        if not os.path.islink(sa):
            try:
                with open(sa, encoding="utf-8", errors="replace") as fh:
                    first = fh.readline().strip()
                if first.isascii() and first.isdigit():
                    started = int(first)
            except OSError:
                pass
        halts = []
        for sub in ("halt", "halt/shift"):
            d = os.path.join(rd, sub)
            if os.path.islink(d) or not os.path.isdir(d):
                continue
            try:
                names = sorted(os.listdir(d))
            except OSError:
                continue
            for name in names:
                if name.startswith(".") or not name.endswith(".md") or name.endswith(".answer.md"):
                    continue
                f = os.path.join(d, name)
                if os.path.islink(f) or not os.path.isfile(f):
                    continue
                halts.append((sub + "/" + name, f))
        shown = []
        for name, f in halts[:SHELL_HALTS]:
            try:
                with open(f, encoding="utf-8", errors="replace") as fh:
                    text = fh.read()
            except OSError:
                continue
            shown.append({"name": name, "text": clip_bytes(text, SHELL_HALT_BYTES)})
        logs = []
        ld = os.path.join(rd, "log")
        if not os.path.islink(ld) and os.path.isdir(ld):
            try:
                names = sorted(os.listdir(ld))
            except OSError:
                names = []
            for name in names:
                f = os.path.join(ld, name)
                if os.path.islink(f) or not os.path.isfile(f):
                    continue
                logs.append(name)
        off, label = display_tz()
        return {
            "shell": True,
            "id": run_id,
            "run_dir": os.path.abspath(rd),
            "reason": "ledger-path 없음",
            "started_at": started,
            "last_file_at": shell_time(rd),
            "halts": shown,
            "halts_more": max(0, len(halts) - SHELL_HALTS),
            "logs": logs[:SHELL_LOGS],
            "logs_more": max(0, len(logs) - SHELL_LOGS),
            "tz_offset_s": off,
            "tz_label": label,
        }

    def detail(self, run_id, now=None):
        if now is None:
            now = int(time.time())
        src = self.lookup(run_id)
        if src is None:
            return self.shell_detail(run_id)
        procs = ProcTable()
        summary = self.evaluate(src, procs, now, SeatTable())
        manifest = self.manifest(src)
        led = src.ledger
        lines = led.lines() if led else []

        clauses = []
        latest = {}
        for ln in led.series("종료 절") if led else []:
            f = split_fields(ln)
            if f.get("id"):
                latest[f["id"]] = f.get("상태", "")
        for c in (manifest or {}).get("clauses", []):
            clauses.append({"id": c["id"], "text": c["text"], "state": latest.get(c["id"]) or "미판정"})

        segments = []
        index = {}
        for ln in led.series("segment") if led else []:
            f = split_fields(ln)
            sid = f.get("id")
            if not sid:
                continue
            if sid not in index:
                index[sid] = {"id": sid, "state": "", "history": [], "deps": [], "branch": None, "cycles": []}
                segments.append(index[sid])
            s = index[sid]
            s["state"] = f.get("상태", "")
            s["history"].append(f.get("상태", ""))
            dep = f.get("선행")
            if dep is not None:
                s["deps"] = [d for d in re.split(r"[,\s]+", dep) if d and d not in ("없음", "-")]
            if f.get("브랜치"):
                s["branch"] = f["브랜치"]
        for ln in led.series("cycle") if led else []:
            f = split_fields(ln)
            sid = f.get("세그먼트")
            if not sid:
                continue
            if sid not in index:
                index[sid] = {"id": sid, "state": "", "history": [], "deps": [], "branch": None, "cycles": []}
                segments.append(index[sid])
            index[sid]["cycles"].append({
                "cycle": f.get("사이클"), "p0": _int(f.get("P0")), "p1": _int(f.get("P1")),
                "mode": f.get("모드"),
            })

        timeline = self._timeline(src)
        shifts = []
        for ln in led.series("교대 기동") if led else []:
            f = split_fields(ln)
            shifts.append({"ordinal": f.get("서수"), "reason": f.get("사유"), "at": iso_epoch(f.get("기록 시각"))})

        run_start = run_started_at(led, src.id)

        ceiling = ceiling_usd((manifest or {}).get("ceiling"))
        cost = {
            "usd": summary["cost_usd"],
            "ceiling": ceiling,
            "ratio": (summary["cost_usd"] / ceiling) if (ceiling and summary["cost_usd"] is not None) else None,
            "unknown": sum(1 for t in timeline if t["usd"] is None),
            "external_end": sum(1 for t in timeline if t["class"] == "외부 종료"),
        }
        hb = {"watch_age_s": summary["watch_age_s"], "last_growth": summary["last_growth"],
              "feed_age_s": None, "live_stages": summary["live_stages"]}
        done_text = None
        if src.run_dir:
            fm = mtime_s(os.path.join(src.run_dir, "feed.heartbeat"))
            if fm is not None:
                hb["feed_age_s"] = max(0, now - fm)
            t = read_text(os.path.join(src.run_dir, "done"))
            if t is not None:
                done_text = t.strip()
        attempts = run_attempts(led, timeline)
        running = live_items(src.run_dir, lines, summary["live_stages"], attempts,
                             {s["id"] for s in segments})
        steps, owner = run_steps((manifest or {}).get("steps") or [], attempts, segments,
                                 summary["live_stages"], src.run_dir, running)
        for t in timeline:
            t["step"] = owner.get(t["_line"])
        timeline = timeline + running
        cost.update(cost_split(summary["cost_usd"], attempts, owner))
        mpath = os.path.join(src.base, "docs", "pipeline-run", src.id + ".plan.md") if src.base else None
        run_fields = split_fields(led.series("run")[0]) if led and led.series("run") else {}
        reviews = run_reviews(led.series("cycle") if led else [])
        return {
            "summary": summary,
            "steps": steps,
            "waiting": detail_waiting(summary["waiting"], lines, src.base, run_fields.get("설계 문서")),
            "judgments": run_judgments(led),
            "reviews": reviews,
            "links": {
                "prs": summary["prs"],
                "branches": [{"seg": s["id"], "branch": s["branch"]} for s in segments if s["branch"]],
                "design_doc": run_fields.get("설계 문서"),
                "report": run_fields.get("보고서"),
                "review_reports": [{"seg": r["seg"], "cycle": c["사이클"], "path": c["리포트 경로"]}
                                   for r in reviews for c in r["cycles"] if c["리포트 경로"]],
                "ledger": src.ledger_path,
                "manifest": mpath if mpath and os.path.isfile(mpath) else None,
            },
            "result": summary["result"],
            "tz_offset_s": display_tz()[0],
            "manifest": None if manifest is None else {
                "steps": manifest["steps"], "goal": manifest["goal"],
                "deadline": manifest["deadline"], "ceiling": manifest["ceiling"],
            },
            "clauses": clauses,
            "derived": {
                "nonterminal_segments": nonterminal_segments(lines),
                "open_approvals": open_approvals(lines),
                "unresolved_blocks": len(unresolved_blocked(lines)),
            },
            "segments": segments,
            "timeline": [{k: v for k, v in t.items() if k != "_line"} for t in timeline],
            "shifts": shifts,
            "run_start": run_start,
            "cost": cost,
            "heartbeat": hb,
            "done_text": done_text,
            "has_sup": bool(src.run_dir) and self._has_sup(src.run_dir),
        }

    def _has_sup(self, run_dir):
        try:
            return any(n.endswith(".sup.log") for n in os.listdir(os.path.join(run_dir, "log")))
        except OSError:
            return False

    def _duration(self, path):
        try:
            st = os.stat(path)
        except OSError:
            return None
        key = (st.st_ino, st.st_size, st.st_mtime_ns)
        hit = self.dur_cache.get(path)
        if hit and hit[0] == key:
            return hit[1]
        v = result_duration_ms(path)
        self.dur_cache[path] = (key, v)
        return v

    def _timeline(self, src):
        led = src.ledger
        if not led:
            return []
        logd = os.path.join(src.run_dir, "log") if src.run_dir else None
        has_sup = bool(logd) and self._has_sup(src.run_dir)
        out = []
        pending = None
        prev_cum = None
        for (series, ln), no in zip(led.rows, led.linenos):
            if series == "stage-result":
                f = split_fields(ln)
                segs = _field_whole_values(ln, "세그먼트")
                pending = {
                    # The ledger line of the row that opened the attempt, which
                    # the step and cost views key on; never in the response.
                    "_line": no,
                    "stage": f.get("스테이지") or f.get("세그먼트"),
                    "attempt": f.get("실행 버전"),
                    "kind": f.get("종류"),
                    "class": f.get("종단 부류"),
                    "rc": _int(f.get("종료 코드")),
                    "shift": f.get("교대"),
                    "start": None, "start_src": "없음",
                    "end": None, "end_src": "없음",
                    "duration_s": None,
                    "usd": None,
                    "reattach": None,
                    "live": False,
                    "seg": segs[0] if len(segs) == 1 and segs[0] not in ("", "-") else None,
                    # The step id the attempt is counted under, filled from
                    # `run_steps`' owner once the steps are known.
                    "step": None,
                }
                # The boundary whose run end stopped the attempt, on such an
                # attempt only.
                if f.get("런 종료 멈춤"):
                    pending["run_end_stop"] = f["런 종료 멈춤"]
                out.append(pending)
            elif series == "cost":
                f = split_fields(ln)
                try:
                    cum = float(f.get("누적 usd"))
                except (TypeError, ValueError):
                    cum = None
                if pending is not None:
                    if cum is not None:
                        pending["usd"] = cum - (prev_cum or 0.0)
                    t = iso_epoch(f.get("관측 시각"))
                    if t is not None:
                        pending["end"], pending["end_src"] = t, "cost"
                    pending = None
                if cum is not None:
                    prev_cum = cum
        for t in out:
            if not logd or not t["stage"]:
                continue
            stem = os.path.join(logd, "%s#%s" % (t["stage"], t["attempt"]))
            sup = read_sup(stem + ".sup.log") if has_sup else None
            if sup:
                if sup["start"] is not None:
                    t["start"], t["start_src"] = sup["start"], "sup"
                if sup["end"] is not None:
                    t["end"], t["end_src"] = sup["end"], "sup"
                t["reattach"] = sup["reattach"]
            if t["start"] is None:
                try:
                    st = os.stat(stem + ".err")
                    if st.st_size == 0:
                        t["start"], t["start_src"] = int(st.st_mtime // 1), "err"
                except OSError:
                    pass
            if t["start"] is None and t["end"] is not None:
                d = self._duration(stem + ".json")
                if d is not None:
                    t["start"], t["start_src"] = int(t["end"] - d / 1000.0), "duration"
            if t["start"] is not None and t["end"] is not None:
                t["duration_s"] = max(0, t["end"] - t["start"])
            elif t["end"] is None or t["start"] is None:
                d = self._duration(stem + ".json")
                if d is not None and t["start"] is None and t["end"] is None:
                    t["duration_s"] = int(d / 1000.0)
                    t["start_src"] = "duration"
        return out


SHELL_HALT_BYTES = 8192
SHELL_HALTS = 20
SHELL_LOGS = 200


def shell_time(run_dir):
    """The latest mtime, in whole seconds, among the run directory, the entries
    right under it and the entries right inside its subdirectories; None when
    the run directory itself cannot be read. Every entry is read with `lstat`
    and a linked directory is not entered, so nothing outside the run
    directory is looked at; an entry that cannot be read is skipped."""
    try:
        best = os.lstat(run_dir).st_mtime
    except OSError:
        return None
    try:
        names = os.listdir(run_dir)
    except OSError:
        names = []
    for name in names:
        p = os.path.join(run_dir, name)
        try:
            st = os.lstat(p)
        except OSError:
            continue
        best = max(best, st.st_mtime)
        if not stat.S_ISDIR(st.st_mode):
            continue
        try:
            inner = os.listdir(p)
        except OSError:
            continue
        for sub in inner:
            try:
                best = max(best, os.lstat(os.path.join(p, sub)).st_mtime)
            except OSError:
                continue
    return int(best)


def run_state_reclaimed(lines):
    """A reclaimed run's state: `종단` or `버려짐`.

    The terminal test is `cc_run_state`'s: no unresolved block, no open
    approval, no non-terminal segment and at least one segment. Any other
    reclaimed run is `버려짐`, whatever its approvals or its ledger's mtime
    say: with the run directory gone, nothing is left to carry it on.
    """
    blocked_n = len(unresolved_blocked(lines))
    pend = open_approvals(lines)
    nonterm = len(nonterminal_segments(lines))
    if blocked_n == 0 and pend == 0 and nonterm == 0 and segment_count(lines) >= 1:
        return "종단"
    return "버려짐"


# ---------------------------------------------------------------------------
# The detail's step, judgment and review views
# ---------------------------------------------------------------------------

# The gate's `gate_run_scope_skill_of`, read backwards: plan skill → row kind.
_SKILL_KIND = {"design": "design", "design-audit": "audit", "split": "split",
               "visual": "visual", "visual-publish": "visual-publish"}
# The driver's names for a run-scope kind, as `gate_run_scope_rows` reads them.
_DRIVER_NAME = {"audit": "S2", "split": "S2split", "visual": "S2V", "visual-publish": "S2P"}
# The driver's `stage_kind_of` for a segment stage that wrote no `종류`.
_DRIVER_KIND = {"S4": "implement", "S5": "review", "S5R": "review", "S5F": "lead-fix"}
# The plan skill of the step a segment attempt of that kind belongs to.
_SEG_STEP_SKILL = {"implement": "implement", "review": "review", "lead-fix": "review"}
_STATUS_ORDER = ("도는 중", "실패", "대기", "런 종료로 멈춤", "park", "끝남")


def run_attempts(led, timeline):
    """One record per `stage-result` row, keyed to its timeline entry by line."""
    by_line = {t["_line"]: t for t in timeline}
    out = []
    for no, ln in led.numbered("stage-result") if led else []:
        kinds = _field_whole_values(ln, "종류")
        segs = _field_whole_values(ln, "세그먼트")
        stages = _field_whole_values(ln, "스테이지")
        kind = kinds[-1] if kinds and kinds[-1] else None
        stage = stages[0] if stages else None
        f = split_fields(ln)
        out.append({
            "line": no, "segs": segs, "stage": stage, "kind": kind, "has_kind": bool(kinds),
            "seg_kind": kind or _DRIVER_KIND.get(stage or ""),
            "class": f.get("종단 부류"), "run_end_stop": f.get("런 종료 멈춤"),
            "item": by_line.get(no),
        })
    return out


def _status_of(tries):
    if not tries:
        return "대기"
    cls = tries[-1]["class"]
    if tries[-1]["run_end_stop"]:
        return "런 종료로 멈춤"
    if cls == "정상 완료":
        return "끝남"
    if cls == "의도된 park":
        return "park"
    if cls == "한도 종료":
        return "대기"
    return "실패"


def _span(tries):
    items = [a["item"] for a in tries if a["item"]]
    starts = [t["start"] for t in items if t["start"] is not None]
    ends = [t["end"] for t in items if t["end"] is not None]
    usds = [t["usd"] for t in items if t["usd"] is not None]
    return (min(starts) if starts else None, max(ends) if ends else None,
            sum(usds) if usds else None)


def _run_scope_tries(step_id, kind, attempts):
    """The step's attempts the way the gate finds them, its own `종류=reconverge`
    rows beside them in ledger order."""
    scoped = [a for a in attempts if "-" in a["segs"]]
    own = [a for a in scoped if a["stage"] == step_id and a["kind"] == kind] if kind else []
    if not own and kind in _DRIVER_NAME:
        name = _DRIVER_NAME[kind]
        own = [a for a in scoped if a["stage"] == name
               and (a["kind"] == kind or (kind == "audit" and not a["has_kind"]))]
    if kind is None:
        own = [a for a in scoped if a["stage"] == step_id and a["kind"] != "reconverge"]
    again = [a for a in scoped if a["stage"] == step_id and a["kind"] == "reconverge"]
    return sorted(own + again, key=lambda a: a["line"])


def live_items(run_dir, lines, live, attempts, segment_ids):
    """One timeline entry per live stage, its start read from the same sources
    a finished attempt's start is read from; none for a name whose attempt
    already has its result row."""
    if not run_dir:
        return []
    done = set()
    for a in attempts:
        ver = a["item"]["attempt"] if a["item"] else None
        for name in [a["stage"]] + a["segs"]:
            if name and name != "-":
                done.add((name, ver))
    logd = os.path.join(run_dir, "log")
    out = []
    for name in live:
        attempt = None
        f = os.path.join(run_dir, name + ".attempt")
        if os.path.isfile(f):
            attempt = _strip_blanks(read_text(f) or "") or None
        if attempt is not None and (name, attempt) in done:
            continue
        start, start_src, reattach = None, "없음", None
        if attempt is not None:
            stem = os.path.join(logd, "%s#%s" % (name, attempt))
            sup = read_sup(stem + ".sup.log")
            if sup:
                reattach = sup["reattach"]
                if sup["start"] is not None:
                    start, start_src = sup["start"], "sup"
            if start is None:
                try:
                    st = os.stat(stem + ".err")
                    if st.st_size == 0:
                        start, start_src = int(st.st_mtime // 1), "err"
                except OSError:
                    pass
        out.append({
            "stage": name, "attempt": attempt, "kind": stage_kind(run_dir, lines, name),
            "class": None, "rc": None, "shift": None,
            "start": start, "start_src": start_src,
            "end": None, "end_src": "없음",
            "duration_s": None, "usd": None, "reattach": reattach,
            "live": True, "seg": name if name in segment_ids else None, "step": None,
        })
    return out


def _live_entry(item, nth):
    return {"seg": item["seg"], "attempt": item["attempt"], "nth": nth, "start": item["start"]}


def run_steps(plan_steps, attempts, segments, live, run_dir, running=()):
    """`steps` in plan order, and the step id each attempt line is counted under.

    `running` are the live timeline entries; each is attached to the step that
    counts its stage as running, and gets that step's id as its `step`."""
    owner = {}
    skills = [s["skill"] for s in plan_steps]
    by_name = {}
    for item in running:
        by_name.setdefault(item["stage"], item)
    out = []
    for step in plan_steps:
        sid, skill = step["id"], step["skill"]
        children = []
        now = []
        if skill in ("implement", "review"):
            unique = skills.count(skill) == 1
            tries = []
            for seg in segments:
                mine = [a for a in attempts if seg["id"] in a["segs"]]
                attached = [a for a in mine if unique and _SEG_STEP_SKILL.get(a["seg_kind"]) == skill]
                here = None
                if seg["state"] == "머지됨":
                    st = "끝남"
                elif seg["state"] == "park":
                    st = "park"
                elif seg["id"] in live and unique and _SEG_STEP_SKILL.get(
                        _live_kind(run_dir, seg["id"], mine)) == skill:
                    st = "도는 중"
                    item = by_name.get(seg["id"])
                    if item is not None and item["step"] is None:
                        item["step"] = sid
                        here = _live_entry(item, len(attached) + 1)
                        now.append(here)
                else:
                    st = _status_of(attached)
                children.append({"id": seg["id"], "status": st, "attempts": len(attached), "live": here})
                tries.extend(attached)
            tries.sort(key=lambda a: a["line"])
            status = next((s for s in _STATUS_ORDER if any(c["status"] == s for c in children)), "대기")
            kind = tries[-1]["seg_kind"] if tries else None
        else:
            kind = _SKILL_KIND.get(skill)
            tries = _run_scope_tries(sid, kind, attempts)
            names = {sid, _DRIVER_NAME.get(kind or "")}
            status = "도는 중" if any(n in names for n in live) else _status_of(tries)
            kind = tries[-1]["kind"] if tries else None
            for item in running:
                if item["stage"] in names and item["step"] is None:
                    item["step"] = sid
                    now.append(_live_entry(item, len(tries) + 1))
        for a in tries:
            owner.setdefault(a["line"], sid)
        started, ended, usd = _span(tries)
        end_class = None
        if tries:
            end_class = "런 종료로 멈춤" if tries[-1]["run_end_stop"] else tries[-1]["class"]
        if now:
            starts = [e["start"] for e in now if e["start"] is not None]
            started = min(starts) if starts else None
            ended = end_class = None
        out.append({"id": sid, "skill": skill, "kind": kind, "status": status, "attempts": len(tries),
                    "end_class": end_class,
                    "started": started, "ended": ended, "usd": usd, "segments": children,
                    "live": now})
    return out, owner


def _live_kind(run_dir, seg, mine):
    """A live segment stage's kind: its `.kind`, else its last attempt's kind."""
    f = os.path.join(run_dir, seg + ".kind") if run_dir else ""
    if f and os.path.isfile(f):
        k = _strip_blanks(read_text(f) or "")
        if k:
            return k
    return mine[-1]["seg_kind"] if mine else None


def cost_split(total, attempts, owner):
    """`by_step`·`by_kind`·`by_segment`, each summing to `total`; whatever no
    attempt carries goes to `기타`."""
    out = {"by_step": {}, "by_kind": {}, "by_segment": {}}
    if total is None:
        return out
    for a in attempts:
        usd = a["item"]["usd"] if a["item"] else None
        if usd is None:
            continue
        segs = [s for s in a["segs"] if s and s != "-"]
        for name, key in (("by_step", owner.get(a["line"])), ("by_kind", a["seg_kind"]),
                          ("by_segment", segs[0] if segs else None)):
            k = key or "기타"
            out[name][k] = out[name].get(k, 0.0) + usd
    for name in out:
        rest = total - sum(out[name].values())
        if abs(rest) > 1e-9:
            out[name]["기타"] = out[name].get("기타", 0.0) + rest
    return out


def run_reviews(cycle_rows):
    """Per segment, its `cycle` rows; a field an older gate did not write is null."""
    out = []
    index = {}
    for ln in cycle_rows:
        f = split_fields(ln)
        sid = f.get("세그먼트")
        if not sid:
            continue
        if sid not in index:
            index[sid] = {"seg": sid, "cycles": []}
            out.append(index[sid])
        index[sid]["cycles"].append({
            "사이클": f.get("사이클"), "P0": _int(f.get("P0")), "P1": _int(f.get("P1")),
            "모드": f.get("모드"), "리뷰 종결": f.get("리뷰 종결"), "리포트 경로": f.get("리포트 경로"),
        })
    return out


_AUTO_ANSWER = "자동 채택(구속-이탈) — "
_JUDGMENT_KEYS = ("결정", "세그먼트", "판단 부류", "등급", "기준", "되돌리는 법", "근거", "해소 승인")


_AUTO_BY = ("좌석", "교대", "스테이지")


def _answered_by(f):
    """gate_halt_answered_by — a row without `답한 주체` is the shift's when its
    reason carries the shift's prefix, and a person's otherwise. `좌석`,
    `교대` and `스테이지` are the automatic answers (`_AUTO_BY`)."""
    by = f.get("답한 주체")
    if by:
        return by
    return "교대" if (f.get("근거") or "").startswith(_AUTO_ANSWER) else "사람"


def _judgment(at, source, values):
    item = {"at": at, "source": source}
    for k in _JUDGMENT_KEYS:
        item[k] = values.get(k)
    return item


def run_judgments(led):
    """The run's autonomous decisions in ledger order, and their count per class.

    A judgment closed by an automatic resolution is two rows, the judgment
    naming the approval and the approval row closing it; the pair is one item.
    """
    if not led:
        return {"items": [], "by_class": {}}
    approvals = [(no, split_fields(ln)) for no, ln in led.numbered("승인")]
    items = []
    paired = set()
    for no, ln in led.judged:
        f = split_fields(ln)
        aid = f.get("해소 승인")
        at = None
        if aid and aid != "-":
            paired.add(aid)
            for _n, a in approvals:
                if a.get("승인 id") == aid and a.get("해소 시각") not in (None, "", "-"):
                    at = iso_epoch(a["해소 시각"])
        items.append((no, _judgment(at, "판단", f)))
    for no, ln in led.numbered("중단 답"):
        f = split_fields(ln)
        if _answered_by(f) not in _AUTO_BY:
            continue
        items.append((no, _judgment(iso_epoch(f.get("기록 시각")), "자동 답",
                                    {"결정": f.get("선택지"), "세그먼트": f.get("세그먼트"),
                                     "근거": f.get("근거")})))
    seen = set()
    for no, a in approvals:
        aid = a.get("승인 id")
        if a.get("처분 사유") != "자동 해소" or not aid or aid in paired or aid in seen:
            continue
        seen.add(aid)
        items.append((no, _judgment(iso_epoch(a.get("해소 시각")), "자동 해소",
                                    {"결정": a.get("답변 문면"), "해소 승인": aid})))
    items.sort(key=lambda p: p[0])
    by_class = {}
    for _no, it in items:
        c = it["판단 부류"]
        if c:
            by_class[c] = by_class.get(c, 0) + 1
    return {"items": [it for _no, it in items], "by_class": by_class}


def _int(v):
    try:
        return int(v)
    except (TypeError, ValueError):
        return None


# ---------------------------------------------------------------------------
# A command line, for the agreement suite
# ---------------------------------------------------------------------------

def _main(argv):
    if len(argv) >= 2 and argv[0] == "live-stages":
        print(len(live_stages(argv[1], ProcTable())))
        return 0
    if len(argv) >= 2 and argv[0] == "live-names":
        print(",".join(live_stages(argv[1], ProcTable())))
        return 0
    if len(argv) >= 3 and argv[0] == "state":
        stall = int(argv[3]) if len(argv) > 3 else STALL_S
        abandon = int(argv[4]) if len(argv) > 4 else ABANDON_S
        print(run_state(argv[1], read_ledger_lines(argv[2]), argv[2], ProcTable(), stall, abandon))
        return 0
    if len(argv) >= 2 and argv[0] == "model-state":
        # The server's path — discovery, `Ledger` and `Model.evaluate` — over
        # one run directory, so the agreement suite reaches it as well.
        rd = os.path.abspath(argv[1])
        stall = int(argv[2]) if len(argv) > 2 else STALL_S
        abandon = int(argv[3]) if len(argv) > 3 else ABANDON_S
        m = Model(root=os.path.dirname(rd), stall=stall, abandon=abandon)
        m.discover()
        src = m.find(os.path.basename(rd))
        if src is None:
            print("없음")
            return 1
        print(m.evaluate(src, ProcTable(), int(time.time()))["state"])
        return 0
    if len(argv) == 5 and argv[:2] == ["port", "liveness"]:
        lines = read_ledger_lines(argv[3])
        print("%s\t%s" % run_liveness(argv[2], lines, argv[3], ProcTable(), int(argv[4])))
        return 0
    if len(argv) == 4 and argv[:2] == ["port", "deadline"]:
        state, value = effective_deadline(argv[2], argv[3])
        print("%s\t%s" % (state, "-" if value is None else value))
        return 0
    if len(argv) >= 2 and argv[0] == "grade":
        print(run_grade(argv[1]))
        return 0
    if len(argv) >= 2 and argv[0] == "unanswered-halts":
        # The ledger goes through `Ledger`, so the line numbers the dashboard
        # keys a returned answer on are the ones the agreement suite compares.
        lp = argv[2] if len(argv) > 2 else ""
        numbered = None
        if lp:
            led = Ledger(lp)
            led.refresh()
            numbered = led.numbered()
        print(len(unanswered_halt_records(argv[1], numbered)))
        return 0
    if len(argv) >= 2 and argv[0] == "unresolved-blocked":
        # Through `Ledger`, the rows the dashboard folds, as `cc_unresolved_blocked`
        # prints them.
        led = Ledger(argv[1])
        led.refresh()
        for cause, why in unresolved_blocked(led.lines()):
            print("%s\t%s" % (cause, why))
        return 0
    if len(argv) >= 1 and argv[0] == "launch-evidence-rows":
        # One `1`/`0` per row on standard input, as `cc__launch_evidence_rows`.
        for line in sys.stdin.read().split("\n")[:-1]:
            print(1 if _launch_evidence(line) else 0)
        return 0
    if len(argv) >= 1 and argv[0] == "display-tz":
        off, label = display_tz(argv[1] if len(argv) > 1 else None)
        print("%d %s" % (off, label))
        return 0
    print("usage: dashboard_read.py live-stages|live-names <run-dir> | state <run-dir> <ledger> [stall abandon]"
          " | model-state <run-dir> [stall abandon] | grade <token> | unanswered-halts <run-dir> <ledger>"
          " | display-tz [value] | port liveness <run-dir> <ledger> <now> | port deadline <run-dir> <manifest>")
    return 2


if __name__ == "__main__":
    import sys
    sys.exit(_main(sys.argv[1:]))
