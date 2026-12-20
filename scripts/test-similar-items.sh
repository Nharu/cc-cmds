#!/usr/bin/env bash
# Test the similar-item lookup (`plugins/cc-cmds/orchestrator/similar-items.py`),
# its ClickUp adapter and field mode, the ClickUp ticket creator
# (`clickup-create.py`), the relation tool (`clickup-relate.py`) and the
# measurement harness, offline.
#
# The judgment endpoint and the ClickUp API (under the `/cu` path prefix) are
# one loopback `http.server` stub that records every request it receives, and
# `gh` is a PATH stub. Nothing here reaches a network or reads a real
# credential: the credential store is always pointed into the work directory.
# Temporary files live under one `mktemp -d` only.
#
# WHAT THE GATE'S OWN SUITE CANNOT SEE. `scripts/test-gate.sh` pins how the gate
# grades this tool's argv — a read under `--lexical-only`/`--replay-log`, an
# external state change without them. That grade is only honest if the tool
# really sends nothing under those flags, which is a property of the tool, not
# of the gate. It is pinned here (zero requests under both flags), together with
# the request bytes the recorded measurement depends on and the lookup's
# fallback behaviour.
#
# Usage: bash scripts/test-similar-items.sh

set -uo pipefail

# Inherited pipeline variables change what the tool is allowed to do inside an
# unattended stage while CI has none of them, so an assertion could pass in CI
# and fail only in a stage. Nothing below depends on them.
for v in $(compgen -v CC_PIPELINE_); do unset "$v"; done

script_dir=$(cd "$(dirname "$0")" && pwd)
repo_root=$(cd "$script_dir/.." && pwd)
# shellcheck source=wait-fixture.sh
. "$repo_root/scripts/wait-fixture.sh"
ORCH="$repo_root/plugins/cc-cmds/orchestrator"
SI="$ORCH/similar-items.py"
CREATE="$ORCH/clickup-create.py"
TRACKER="$ORCH/cc_tracker.py"
MEASURE="$repo_root/scripts/measure-similar-items.py"

python3 --version

WORK=$(mktemp -d "${TMPDIR:-/tmp}/cc-similar-items-test.XXXXXX")
STUB_PID=''
cleanup() {
  if [ -n "$STUB_PID" ]; then kill "$STUB_PID" 2>/dev/null; wait "$STUB_PID" 2>/dev/null; fi
  rm -rf "$WORK"
}
trap cleanup EXIT

passed=0
failed=0
ok()    { passed=$((passed + 1)); printf 'PASS: %s\n' "$1"; }
bad()   { failed=$((failed + 1)); printf 'FAIL: %s — %s\n' "$1" "${2:-}" >&2; }
check() { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1" "got '$2', want '$3'"; fi; }

status_before=$(cd "$repo_root" && git status --porcelain)

# ---------------------------------------------------------------------------
# Fixtures
# ---------------------------------------------------------------------------

# The judgment stub, which also answers the ClickUp API under `/cu`. The mode
# files are re-read on every request, so a case switches behaviour without
# restarting the server. A ClickUp GET is answered from `cu.json` (path with
# its query string → response) and a ClickUp POST by `cu-mode.json`; every
# ClickUp request is logged to `cu-reqlog.jsonl`.
cat > "$WORK/stub.py" <<'PYEOF'
import json, os, sys, threading, time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
work = sys.argv[1]
lock = threading.Lock()
class H(BaseHTTPRequestHandler):
    def log_message(self, *a):
        pass
    def reply(self, code, payload=b""):
        self.send_response(code)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(payload)))
        self.end_headers()
        self.wfile.write(payload)
    def clickup(self, method, raw):
        path = self.path[len("/cu"):]
        with lock, open(os.path.join(work, "cu-reqlog.jsonl"), "a") as f:
            f.write(json.dumps({"method": method, "path": path, "auth": self.headers.get("Authorization"),
                                "body": raw.decode("utf-8")}) + "\n")
        if method == "POST":
            with open(os.path.join(work, "cu-mode.json")) as f:
                code = json.load(f).get("create", 200)
            if code != 200:
                self.reply(code, b'{"err": "stub"}')
                return
            self.reply(200, json.dumps({"id": "NEW1", "url": "https://app.clickup.com/t/NEW1"}).encode())
            return
        with open(os.path.join(work, "cu.json")) as f:
            routes = json.load(f)
        if path not in routes:
            self.reply(404, b'{"err": "not found"}')
            return
        self.reply(200, json.dumps(routes[path]).encode())
    def do_GET(self):
        if self.path.startswith("/cu/"):
            self.clickup("GET", b"")
            return
        self.reply(404)
    def do_POST(self):
        raw = self.rfile.read(int(self.headers.get("Content-Length") or 0))
        if self.path.startswith("/cu/"):
            self.clickup("POST", raw)
            return
        with lock, open(os.path.join(work, "reqlog.jsonl"), "a") as f:
            f.write(json.dumps({"auth": self.headers.get("Authorization"), "body": raw.decode("utf-8")}) + "\n")
        with open(os.path.join(work, "mode.json")) as f:
            mode = json.load(f)
        kind = mode.get("kind", "fixed")
        if kind == "hang":
            time.sleep(1200)
            return
        if kind != "fixed":
            self.reply(int(kind))
            return
        cand = list(json.loads(raw)["state"].values())[1]
        if cand["title"] in mode.get("fail", []):
            self.reply(mode.get("fail_code", 422))
            return
        p = mode.get("probs", {}).get(cand["title"], 0.5)
        self.reply(200, json.dumps({"model": mode.get("model", "jev-1.13.0"),
                                    "answers": {"same_place": {"type": "noul", "noul": p}}}).encode())
srv = ThreadingHTTPServer(("127.0.0.1", 0), H)
srv.daemon_threads = True
with open(os.path.join(work, "port.tmp"), "w") as f:
    f.write(str(srv.server_address[1]))
os.rename(os.path.join(work, "port.tmp"), os.path.join(work, "port"))
srv.serve_forever()
PYEOF
printf '{"kind": "fixed"}\n' > "$WORK/mode.json"
python3 "$WORK/stub.py" "$WORK" &
STUB_PID=$!
wait_until [ -s "$WORK/port" ] || true
PORT=$(cat "$WORK/port" 2>/dev/null)
if [ -z "$PORT" ]; then
  bad "루프백 스텁이 뜬다" "포트 파일이 없다"
  exit 1
fi

# `gh` stub: records argv, answers `issue list` / `issue view` from files.
mkdir -p "$WORK/bin"
cat > "$WORK/bin/gh" <<'SHEOF'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$GH_STUB_DIR/gh.argv"
case "$1 $2" in
  "issue list") src=$(cat "$GH_STUB_DIR/gh.list") ;;
  "issue view") src=$(cat "$GH_STUB_DIR/gh.view") ;;
  *) exit 1 ;;
esac
[ "$src" = fail ] && exit 1
cat "$src"
SHEOF
chmod 755 "$WORK/bin/gh"
GH_STUB_DIR="$WORK"; export GH_STUB_DIR
PATH="$WORK/bin:$PATH"; export PATH

SENTINEL='sk-sentinel-5f3a9c'
mkdir -p "$WORK/store-empty" "$WORK/store-good" "$WORK/store-644"
printf 'TYPESAFE_API_KEY="%s"\n' "$SENTINEL" > "$WORK/store-good/typesafe.env"
chmod 600 "$WORK/store-good/typesafe.env"
printf 'TYPESAFE_API_KEY="%s"\n' "$SENTINEL" > "$WORK/store-644/typesafe.env"
chmod 644 "$WORK/store-644/typesafe.env"

CC_SIMILAR_JEV_URL="http://127.0.0.1:$PORT"; export CC_SIMILAR_JEV_URL
CC_CMDS_CRED_STORE="$WORK/store-empty"; export CC_CMDS_CRED_STORE

# Korean, English, one-syllable Hangul (which is not a token) and digits. The
# expected order below was computed beforehand from the measurement's own
# definition, not from this tool.
cat > "$WORK/lex.json" <<'JSONEOF'
[
{"number": 1, "title": "게이트 잠금 lockf 75 실패", "body": "설계 문서 잠금이 lockf 로 75 를 돌려준다. 수 차례 재시도해도 같다.", "url": "https://github.com/o/r/issues/1"},
{"number": 2, "title": "lockf 잠금 충돌", "body": "형제 세그먼트가 같은 문서를 쓴다. 75 가 나온다.", "url": "https://github.com/o/r/issues/2"},
{"number": 3, "title": "README 생성기 오류", "body": "yq 가 없으면 README 가 비는 수 가 있다.", "url": "https://github.com/o/r/issues/3"},
{"number": 4, "title": "게이트 등급 행 누락", "body": "새 스크립트 이름에 등급 미상. 게이트 사본이 오래됐다.", "url": "https://github.com/o/r/issues/4"},
{"number": 5, "title": "Merge queue stalls", "body": "The merge step waits forever when CI is red.", "url": "https://github.com/o/r/issues/5"},
{"number": 6, "title": "설계 문서 동결 해시", "body": "동결 뒤 문서 해시가 바뀌면 게이트가 멈춘다. 설계 문서 재수렴.", "url": "https://github.com/o/r/issues/6"},
{"number": 7, "title": "Notification noise", "body": "terminal-notifier fires twice per turn.", "url": "https://github.com/o/r/issues/7"},
{"number": 8, "title": "재시도 예산 초과", "body": "재시도 두 번 뒤에도 실패하면 lockf 대신 대기한다.", "url": "https://github.com/o/r/issues/8"},
{"number": 9, "title": "숫자 1234 와 75 비교", "body": "75 1234 5678 v2.25.3 실패", "url": "https://github.com/o/r/issues/9"},
{"number": 10, "title": "한 글자 수 문 제", "body": "가 나 다 라 마 바", "url": "https://github.com/o/r/issues/10"}
]
JSONEOF
LEX_ORDER='[2, 6, 9, 4, 8, 3, 5, 7, 10]'

# Two candidates and one query.
cat > "$WORK/small.json" <<'JSONEOF'
[
{"number": 1, "title": "lockf 잠금 실패", "body": "lockf 75", "url": ""},
{"number": 2, "title": "lockf 잠금 충돌", "body": "lockf 75 재현", "url": ""},
{"number": 3, "title": "잠금 파일 경로", "body": "lockf 경로", "url": ""}
]
JSONEOF
printf '[{"number": 1, "title": "lonely", "body": "only item", "url": ""}]\n' > "$WORK/alone.json"

# The synthetic pair whose request bytes are pinned. The digest was computed
# beforehand from the measurement client's request shape.
cat > "$WORK/pair.json" <<'JSONEOF'
[
{"number": 9001, "title": "Gate lock", "body": "문서 잠금 실패 #7"},
{"number": 9002, "title": "Lock skew", "body": "lockf 가 75 를 돌려준다"}
]
JSONEOF
PAIR_SHA='e03de204d603c1bd1666f317d9d61ed9abc354ecaa4fdeb22e8f9420932d39f1'

python3 - "$WORK" <<'PYEOF'
import json, os, sys
w = sys.argv[1]
# Twenty-one items sharing one token: equal overlap, so lexical order is corpus order.
json.dump([{"number": i, "title": "item-%d" % i, "body": "shared alpha-%d" % i, "url": ""} for i in range(1, 22)],
          open(os.path.join(w, "twenty.json"), "w"))
# Exactly the corpus limit.
json.dump([{"number": i, "title": "bulk %d" % i, "body": "bulk entry %d" % i, "url": "https://github.com/o/r/issues/%d" % i}
           for i in range(1, 3001)], open(os.path.join(w, "bulk.json"), "w"))
# A long candidate body, cut at 3500 characters in the request.
json.dump([{"number": 1, "title": "long query", "body": "short"},
           {"number": 2, "title": "long candidate", "body": "가" * 5000}], open(os.path.join(w, "long.json"), "w"))
PYEOF

run_si() { "$SI" "$@" > "$WORK/out" 2> "$WORK/err"; }
jf() { python3 -c 'import json,sys; d=json.load(open(sys.argv[1])); print(eval(sys.argv[2], {"d": d}))' "$WORK/out" "$1"; }
reqs() { if [ -f "$WORK/reqlog.jsonl" ]; then wc -l < "$WORK/reqlog.jsonl" | tr -d ' '; else echo 0; fi; }
reset_reqs() { : > "$WORK/reqlog.jsonl"; }
set_mode() { printf '%s\n' "$1" > "$WORK/mode.json"; }
header() { head -1 "$WORK/out"; }
has() { case "$2" in *"$3"*) ok "$1" ;; *) bad "$1" "'$3' 없음: $2" ;; esac; }
hasnt() { case "$2" in *"$3"*) bad "$1" "'$3' 있음" ;; *) ok "$1" ;; esac; }

# ---------------------------------------------------------------------------
# 1. Syntax, executable bits, documented call spelling, abbreviations
# ---------------------------------------------------------------------------
if PYTHONPYCACHEPREFIX="$WORK/pycache" python3 -m py_compile "$SI" "$TRACKER" "$MEASURE" "$CREATE"; then
  ok "네 파일이 컴파일된다"
else
  bad "네 파일이 컴파일된다" "py_compile 실패"
fi
for f in "$SI" "$MEASURE" "$CREATE"; do
  if [ -x "$f" ]; then ok "$(basename "$f") 에 실행 비트가 있다"
  else bad "$(basename "$f") 에 실행 비트가 있다" "인터프리터를 앞에 두면 게이트가 불투명한 워크트리 쓰기로 매긴다"; fi
done
check "similar-items.py 셔뱅" "$(head -1 "$SI")" "#!/usr/bin/env python3"
check "measure-similar-items.py 셔뱅" "$(head -1 "$MEASURE")" "#!/usr/bin/env python3"
check "clickup-create.py 셔뱅" "$(head -1 "$CREATE")" "#!/usr/bin/env python3"

# EVERY occurrence of a tool name must sit in a code span that begins with
# `<plugin root>/orchestrator/<that name>`. The call sits mid-bullet, so this is
# judged per occurrence, not per line start. Prose naming a wrong spelling would
# have to write something other than the tool's file name.
CALL='<plugin root>/orchestrator/similar-items.py'
CLICKUP_OPS=plugins/cc-cmds/skills/clickup-ops/SKILL.md
for pair in "github-ops/SKILL.md similar-items.py" "_common/requirements-interview.md similar-items.py" \
            "clickup-ops/SKILL.md similar-items.py" "clickup-ops/SKILL.md clickup-create.py"; do
  f="plugins/cc-cmds/skills/${pair%% *}"
  name="${pair#* }"
  pat=$(printf '%s' "$name" | sed 's/\./\\./g')
  total=$(grep -o "$pat" "$repo_root/$f" | wc -l | tr -d ' ')
  good=0
  while IFS= read -r span; do
    case "$span" in
      *"$name"*)
        case "$span" in
          '`<plugin root>/orchestrator/'"$name"*) good=$((good + $(printf '%s\n' "$span" | grep -o "$pat" | wc -l | tr -d ' '))) ;;
        esac ;;
    esac
  done < <(grep -o '`[^`]*`' "$repo_root/$f")
  if [ "$total" -gt 0 ]; then ok "$f — $name 호출이 있다"; else bad "$f — $name 호출이 있다" "매치 없음"; fi
  check "$f — $name 의 모든 출현이 \`<plugin root>/orchestrator/\` 로 시작하는 코드 스팬 안이다" "$good" "$total"
done
DEF='is the directory holding `orchestrator/` and `skills/`'
sec6=$(sed -n '/^## 6\. /,$p' "$repo_root/plugins/cc-cmds/skills/github-ops/SKILL.md")
has "github-ops — 호출 절에 <plugin root> 정의 문장이 있다" "$sec6" "$DEF"
interview_line=$(grep -F "$CALL" "$repo_root/plugins/cc-cmds/skills/_common/requirements-interview.md" || true)
has "requirements-interview — 호출 글머리에 <plugin root> 정의 문장이 있다" "$interview_line" "$DEF"
has "requirements-interview — ClickUp 티켓은 clickup --task 로 부른다" "$interview_line" \
  '`<plugin root>/orchestrator/similar-items.py clickup --task <ID|URL>`'
cu_sec3=$(sed -n '/^## 3\. /,/^## 4\. /p' "$repo_root/$CLICKUP_OPS")
cu_sec4=$(sed -n '/^## 4\. /,$p' "$repo_root/$CLICKUP_OPS")
has "clickup-ops ## 3. — <plugin root> 정의 문장이 있다" "$cu_sec3" "$DEF"
has "clickup-ops ## 4. — <plugin root> 정의 문장이 있다" "$cu_sec4" "$DEF"
STAGE_SENTENCE='When you are running as an unattended pipeline stage (`CC_PIPELINE_RUN_ID` is set), add `--lexical-only`, do not propose the candidates or ask about them, and copy the output lines — the `similar-items:` line, any `notice:` line, any `excluded:` line and the candidate lines — verbatim into the report the stage writes when it finishes. Proceed with the original ticket'"'"'s scope.'
if grep -qxF "$STAGE_SENTENCE" <<EOF
$cu_sec4
EOF
then
  ok "clickup-ops ## 4. — 무인 스테이지 문장이 바이트 그대로 있다"
else
  bad "clickup-ops ## 4. — 무인 스테이지 문장이 바이트 그대로 있다" "한 줄로 일치하는 문장 없음"
fi

"$SI" file --corpus "$WORK/lex.json" --issue 1 --lo x > /dev/null 2>&1
check "similar-items.py — 접두 약어 --lo 는 2" "$?" "2"
"$SI" file --corpus "$WORK/lex.json" --issue 1 --liv > /dev/null 2>&1
check "similar-items.py — 접두 약어 --liv 는 2" "$?" "2"
"$MEASURE" --data-dir "$WORK" --lo x > /dev/null 2>&1
check "measure-similar-items.py — 접두 약어 --lo 는 2" "$?" "2"
"$MEASURE" --data-dir "$WORK" --liv > /dev/null 2>&1
check "measure-similar-items.py — 접두 약어 --liv 는 2" "$?" "2"
"$MEASURE" --data-dir "$WORK" --patient > /dev/null 2>&1
check "measure-similar-items.py — --live 없는 --patient 는 2" "$?" "2"

# ---------------------------------------------------------------------------
# 2. Lexical order matches the measurement definition
# ---------------------------------------------------------------------------
run_si file --corpus "$WORK/lex.json" --issue 1 --lexical-only --format json
check "어휘 순서가 미리 계산한 기대 순서와 같다" \
  "$(jf '[c["id"] for c in sorted(d["candidates"], key=lambda c: c["lexical"])]')" "$LEX_ORDER"
check "어휘 전용 상태" "$(jf 'd["status"]')" "lexical"

# ---------------------------------------------------------------------------
# 3. Request shape
# ---------------------------------------------------------------------------
reset_reqs
set_mode '{"kind": "fixed"}'
CC_CMDS_CRED_STORE="$WORK/store-good" run_si file --corpus "$WORK/pair.json" --issue 9001 --format json
check "합성 쌍 요청이 1건 갔다" "$(reqs)" "1"
got_sha=$(python3 -c 'import hashlib,json,sys; r=json.loads(open(sys.argv[1]).readline()); print(hashlib.sha256(r["body"].encode("utf-8")).hexdigest())' "$WORK/reqlog.jsonl")
check "요청 본문이 미리 적은 바이트와 같다" "$got_sha" "$PAIR_SHA"
shape=$(python3 -c '
import json,sys
r=json.loads(open(sys.argv[1]).readline()); b=json.loads(r["body"])
print(b["model"], b["questions"]["same_place"]["type"], sorted(b["state"]), [sorted(v) for v in b["state"].values()], "9002" in r["body"], "9001" in r["body"])' "$WORK/reqlog.jsonl")
check "모델·질문 형식·상태 키에 번호가 없다" "$shape" "jev-1.13.0 noul ['issue_a', 'issue_b'] [['body', 'title'], ['body', 'title']] False False"
reset_reqs
CC_CMDS_CRED_STORE="$WORK/store-good" run_si file --corpus "$WORK/long.json" --issue 1 --format json
check "후보 본문은 3500자에서 잘린다" \
  "$(python3 -c 'import json,sys; r=json.loads(open(sys.argv[1]).readline()); print(len(json.loads(r["body"])["state"]["issue_b"]["body"]))' "$WORK/reqlog.jsonl")" "3500"

# ---------------------------------------------------------------------------
# 4. Semantic re-rank
# ---------------------------------------------------------------------------
# 6 and 4 tie at 0.7; 6 is ahead lexically but behind in the corpus, so the
# tie shows which order breaks it.
reset_reqs
set_mode '{"kind": "fixed", "probs": {"lockf 잠금 충돌": 0.3, "설계 문서 동결 해시": 0.7, "숫자 1234 와 75 비교": 0.9, "게이트 등급 행 누락": 0.7, "재시도 예산 초과": 0.1}}'
CC_CMDS_CRED_STORE="$WORK/store-good" run_si file --corpus "$WORK/lex.json" --issue 1 --format json
check "확률 순서, 동률은 어휘 순서" "$(jf '[c["id"] for c in d["candidates"]]')" "[9, 6, 4, 3, 5, 7, 10, 2, 8]"
check "전부 판정되면 semantic" "$(jf 'd["status"]')" "semantic"
CC_CMDS_CRED_STORE="$WORK/store-good" run_si file --corpus "$WORK/lex.json" --issue 1
check "텍스트 출력은 머리줄과 상위 3건뿐이다" "$(wc -l < "$WORK/out" | tr -d ' ')" "4"
check "첫 후보 줄" "$(sed -n 2p "$WORK/out" | cut -f1-3)" "$(printf '1\t#9\t0.90')"
has "머리줄" "$(header)" "status=semantic source=file:lex.json corpus=10 shortlist=9 judged=9 model=jev-1.13.0"

# ---------------------------------------------------------------------------
# 5. No key
# ---------------------------------------------------------------------------
reset_reqs
run_si file --corpus "$WORK/lex.json" --issue 1
has "키 없음 — lexical" "$(header)" "status=lexical"
check "키 없음 — 알림 한 줄" "$(grep -c '^notice: ' "$WORK/out")" "1"
has "키 없음 — 알림 문면" "$(grep '^notice: ' "$WORK/out")" "(사유: 판정 키 없음)"
check "키 없음 — 후보 줄이 있다" "$(grep -c "$(printf '^[0-9]\t')" "$WORK/out")" "3"
check "키 없음 — 요청 0건" "$(reqs)" "0"
run_si file --corpus "$WORK/lex.json" --issue 1 --format json
check "키 없음 — reason" "$(jf 'd["reason"]')" "key-absent"

# ---------------------------------------------------------------------------
# 6. Key file mode 644, and the key value never leaves the process
# ---------------------------------------------------------------------------
reset_reqs
CC_CMDS_CRED_STORE="$WORK/store-644" run_si file --corpus "$WORK/lex.json" --issue 1 --format json --log "$WORK/k644.log"
check "모드 644 — key-invalid" "$(jf 'd["reason"]')" "key-invalid"
check "모드 644 — 요청 0건" "$(reqs)" "0"
leak=$(cat "$WORK/out" "$WORK/err" "$WORK/k644.log" 2>/dev/null)
hasnt "모드 644 — 키 값이 출력·로그에 없다" "$leak" "$SENTINEL"
reset_reqs
set_mode '{"kind": "fixed"}'
CC_CMDS_CRED_STORE="$WORK/store-good" run_si file --corpus "$WORK/lex.json" --issue 1 --format json --log "$WORK/good.log"
check "유효 키 — Bearer 로 보낸다" "$(python3 -c 'import json,sys; print(json.loads(open(sys.argv[1]).readline())["auth"])' "$WORK/reqlog.jsonl")" "Bearer $SENTINEL"
leak=$(cat "$WORK/out" "$WORK/err" "$WORK/good.log")
hasnt "유효 키 — 키 값이 출력·로그에 없다" "$leak" "$SENTINEL"
check "유효 키 — 로그가 쌍마다 한 줄" "$(wc -l < "$WORK/good.log" | tr -d ' ')" "9"

# ---------------------------------------------------------------------------
# 7. Rejection: no retry
# ---------------------------------------------------------------------------
reset_reqs
set_mode '{"kind": "401"}'
CC_CMDS_CRED_STORE="$WORK/store-good" run_si file --corpus "$WORK/small.json" --issue 1 --format json
check "401 — 쌍마다 요청 1건" "$(reqs)" "2"
check "401 — lexical" "$(jf 'd["status"]')" "lexical"
check "401 — reason" "$(jf 'd["reason"]')" "http:401"
has "401 — 알림" "$(jf 'd["notice"]')" "(사유: 판정 요청 거부 HTTP 401)"

# ---------------------------------------------------------------------------
# 8. Retries and the deadline
# ---------------------------------------------------------------------------
reset_reqs
set_mode '{"kind": "503"}'
CC_CMDS_CRED_STORE="$WORK/store-good" run_si file --corpus "$WORK/small.json" --issue 1 --format json
check "503 — 쌍마다 3건(재시도 2)" "$(reqs)" "6"
check "503 — lexical" "$(jf 'd["status"]')" "lexical"
has "503 — 알림" "$(jf 'd["notice"]')" "(사유: 판정 응답 없음)"
# The stub holds the request for 1200 s, so a lookup that waits for the reply
# instead of its own deadline is caught by the shared wait ceiling, never by a
# short hang running out first. The cause is the `timeout` reason below.
set_mode '{"kind": "hang"}'
CC_CMDS_CRED_STORE="$WORK/store-good" run_si file --corpus "$WORK/small.json" --issue 1 --format json &
si_pid=$!
if wait_pid_gone "$si_pid"; then ok "무응답 — 기한 안에 끝난다"
else kill "$si_pid" 2>/dev/null; bad "무응답 — 기한 안에 끝난다" "공용 기다림의 상한 안에 끝나지 않았다"; fi
check "무응답 — timeout" "$(jf 'd["reason"]')" "timeout"
check "무응답 — 종료 코드 0 과 lexical" "$(jf 'd["status"]')" "lexical"

# ---------------------------------------------------------------------------
# 9. Partial failure
# ---------------------------------------------------------------------------
probs=$(python3 -c 'import json; print(json.dumps({"item-%d" % i: i / 100 for i in range(1, 22)}))')
set_mode "{\"kind\": \"fixed\", \"probs\": $probs, \"fail\": [\"item-3\", \"item-7\", \"item-11\", \"item-15\", \"item-19\"]}"
CC_CMDS_CRED_STORE="$WORK/store-good" run_si file --corpus "$WORK/twenty.json" --issue 1 --format json
check "5건 실패 — partial" "$(jf 'd["status"]')" "partial"
check "5건 실패 — 판정 앞(확률 순)·미판정 뒤(어휘 순)" "$(jf '[c["id"] for c in d["candidates"]]')" \
  "[21, 20, 18, 17, 16, 14, 13, 12, 10, 9, 8, 6, 5, 4, 2, 3, 7, 11, 15, 19]"
has "5건 실패 — 알림이 수를 적는다" "$(jf 'd["notice"]')" "후보 20건 중 5건은 의미 판정을 받지 못해"
fail18=$(python3 -c 'import json; print(json.dumps(["item-%d" % i for i in range(2, 22) if i not in (2, 4)]))')
set_mode "{\"kind\": \"fixed\", \"probs\": $probs, \"fail\": $fail18}"
CC_CMDS_CRED_STORE="$WORK/store-good" run_si file --corpus "$WORK/twenty.json" --issue 1 --format json
check "18건 실패 — lexical" "$(jf 'd["status"]')" "lexical"
check "18건 실패 — 어휘 순서 그대로" "$(jf '[c["id"] for c in d["candidates"]][:3]')" "[2, 3, 4]"
set_mode '{"kind": "fixed"}'
CC_CMDS_CRED_STORE="$WORK/store-good" run_si file --corpus "$WORK/small.json" --issue 1 --format json
check "후보 2건 둘 다 판정 — semantic" "$(jf 'd["status"]')" "semantic"
set_mode '{"kind": "fixed", "fail": ["잠금 파일 경로"]}'
CC_CMDS_CRED_STORE="$WORK/store-good" run_si file --corpus "$WORK/small.json" --issue 1 --format json
check "후보 2건 중 하나만 판정 — lexical" "$(jf 'd["status"]')" "lexical"
CC_CMDS_CRED_STORE="$WORK/store-good" run_si file --corpus "$WORK/alone.json" --issue 1 --format json
check "질의 하나뿐 — lexical" "$(jf 'd["status"]')" "lexical"
check "질의 하나뿐 — no-candidates" "$(jf 'd["reason"]')" "no-candidates"

# ---------------------------------------------------------------------------
# 10. Offline flags send nothing, even with a valid key
# ---------------------------------------------------------------------------
set_mode '{"kind": "fixed"}'
reset_reqs
CC_CMDS_CRED_STORE="$WORK/store-good" run_si file --corpus "$WORK/lex.json" --issue 1 --lexical-only --format json
check "--lexical-only — 요청 0건" "$(reqs)" "0"
check "--lexical-only — reason" "$(jf 'd["reason"]')" "requested"
printf '' > "$WORK/empty-replay.jsonl"
CC_CMDS_CRED_STORE="$WORK/store-good" run_si file --corpus "$WORK/lex.json" --issue 1 --replay-log "$WORK/empty-replay.jsonl" --format json
check "--replay-log — 요청 0건" "$(reqs)" "0"

# ---------------------------------------------------------------------------
# 11. Replay
# ---------------------------------------------------------------------------
# The hashes come from a logged live run; test 3 pins those bytes separately.
set_mode '{"kind": "fixed"}'
rm -f "$WORK/cap.log"
CC_CMDS_CRED_STORE="$WORK/store-good" run_si file --corpus "$WORK/small.json" --issue 1 --format json --log "$WORK/cap.log"
python3 - "$WORK" <<'PYEOF'
import json, os, sys
w = sys.argv[1]
recs = [json.loads(l) for l in open(os.path.join(w, "cap.log"))]
def rec(tag, sha, p):
    return json.dumps({"tag": tag, "req_sha": sha, "resp": {"model": "jev-1.13.0", "answers": {"same_place": {"type": "noul", "noul": p}}}})
sha = {r["tag"].split(":")[1]: r["req_sha"] for r in recs}
with open(os.path.join(w, "replay-full.jsonl"), "w") as f:
    f.write(rec("A:1:2", sha["2"], 0.1) + "\n")
    f.write(rec("A:1:3", sha["3"], 0.4) + "\n")
    f.write(rec("B:1:2", sha["2"], 0.9) + "\n")
    f.write(rec("B:1:3", sha["3"], 0.4) + "\n")
with open(os.path.join(w, "replay-miss.jsonl"), "w") as f:
    f.write(rec("B:1:2", sha["2"], 0.9) + "\n")
PYEOF
reset_reqs
run_si file --corpus "$WORK/small.json" --issue 1 --replay-log "$WORK/replay-full.jsonl" --replay-tag-prefix B: --format json
check "재생 — 해시가 다 맞으면 semantic" "$(jf 'd["status"]')" "semantic"
check "재생 — 접두 B: 가 고른 답" "$(jf '[c["p"] for c in d["candidates"] if c["id"] == 2][0]')" "0.9"
run_si file --corpus "$WORK/small.json" --issue 1 --replay-log "$WORK/replay-full.jsonl" --replay-tag-prefix A: --format json
check "재생 — 접두 A: 가 고른 답" "$(jf '[c["p"] for c in d["candidates"] if c["id"] == 2][0]')" "0.1"
run_si file --corpus "$WORK/small.json" --issue 1 --replay-log "$WORK/replay-miss.jsonl" --replay-tag-prefix B: --format json
check "재생 — 해시가 없는 쌍은 실패로 친다" "$(jf 'd["judged"]')" "1"
check "재생 — 요청 0건" "$(reqs)" "0"

# ---------------------------------------------------------------------------
# 12. Endpoint override is loopback only
# ---------------------------------------------------------------------------
CC_SIMILAR_JEV_URL='https://example.com' run_si file --corpus "$WORK/lex.json" --issue 1 --lexical-only
check "루프백이 아닌 판정 URL 재정의는 2" "$?" "2"
CC_SIMILAR_JEV_URL="http://localhost:$PORT" run_si file --corpus "$WORK/lex.json" --issue 1 --lexical-only
check "localhost 재정의는 받는다" "$?" "0"

# ---------------------------------------------------------------------------
# 13. gh adapter
# ---------------------------------------------------------------------------
: > "$WORK/gh.argv"
printf '%s\n' "$WORK/lex.json" > "$WORK/gh.list"
printf 'fail\n' > "$WORK/gh.view"
run_si github --issue 1 --lexical-only --format json
has "gh — 목록 인자" "$(head -1 "$WORK/gh.argv")" "issue list --state open --limit 3000 --json number,title,body,url"
gh_order=$(jf '[c["id"] for c in d["candidates"]]')
check "gh — source 는 url 에서 읽는다" "$(jf 'd["source"]')" "github:o/r"
run_si file --corpus "$WORK/lex.json" --issue 1 --lexical-only --format json
check "gh — file 어댑터와 순위가 같다" "$gh_order" "$(jf '[c["id"] for c in d["candidates"]]')"
printf 'fail\n' > "$WORK/gh.list"
run_si github --issue 1 --lexical-only --format json
rc=$?
check "gh 실패 — 종료 코드 0" "$rc" "0"
check "gh 실패 — unavailable" "$(jf 'd["status"]')" "unavailable"
check "gh 실패 — reason" "$(jf 'd["reason"]')" "corpus"
printf '%s\n' "$WORK/bulk.json" > "$WORK/gh.list"
run_si github --repo o/r --issue 1 --lexical-only --format json
has "gh — 한도에 닿으면 절단 알림" "$(jf 'd["notice"]')" "열린 항목이 3000건 이상이라 앞의 3000건만 대조했다."
printf '%s\n' "$WORK/lex.json" > "$WORK/gh.list"
printf '{"number": 77, "title": "lockf 잠금 충돌 재현", "body": "형제 세그먼트 lockf 75", "url": "https://github.com/o/r/issues/77"}\n' > "$WORK/view.json"
printf '%s\n' "$WORK/view.json" > "$WORK/gh.view"
: > "$WORK/gh.argv"
run_si github --issue 77 --lexical-only --format json
has "목록 밖 N — issue view 를 부른다" "$(cat "$WORK/gh.argv")" "issue view 77 --json number,title,body,url"
check "목록 밖 N — 그 항목이 질의가 된다" "$(jf 'd["candidates"][0]["id"]')" "2"
check "목록 밖 N — 코퍼스 전체가 후보다" "$(jf 'd["shortlist"]')" "10"
printf 'fail\n' > "$WORK/gh.view"
run_si github --issue 77 --lexical-only --format json
rc=$?
check "질의도 못 얻으면 — 종료 코드 0" "$rc" "0"
check "질의도 못 얻으면 — unavailable" "$(jf 'd["status"]')" "unavailable"
check "질의도 못 얻으면 — reason" "$(jf 'd["reason"]')" "query"
check "질의도 못 얻으면 — 같은 제목은 빈 목록" "$(jf 'd["same_title"]')" "[]"

# ---------------------------------------------------------------------------
# Exact titles over the whole corpus
# ---------------------------------------------------------------------------
# Twenty-one newer items carry every title word in their bodies, so they tie
# the same-title items at the top score and fill the lexical shortlist ahead
# of them. The same title is still found: once with extra and trailing
# whitespace, once decomposed (NFD), which the tokenizer scores zero.
python3 - "$WORK/sametitle.json" <<'PYEOF'
import json, sys, unicodedata
t = "베이스 분할 발행 점검"
items = [{"number": 100 - i, "title": "기타 작업 %d" % i, "body": t + " 관련 기록",
          "url": "https://github.com/o/r/issues/%d" % (100 - i)} for i in range(21)]
items.append({"number": 5, "title": " 베이스  분할\t발행 점검 ", "body": "", "url": "https://github.com/o/r/issues/5"})
items.append({"number": 4, "title": unicodedata.normalize("NFD", t), "body": "", "url": "https://github.com/o/r/issues/4"})
items.append({"number": 3, "title": t + " 후속", "body": "", "url": "https://github.com/o/r/issues/3"})
json.dump(items, open(sys.argv[1], "w"), ensure_ascii=False)
PYEOF
run_si file --corpus "$WORK/sametitle.json" --title '베이스 분할 발행 점검' --body-file /dev/null --lexical-only --format json
check "같은 제목 — 어휘 후보는 20건에서 잘린다" "$(jf 'd["shortlist"]')" "20"
check "같은 제목 — 절단 밖의 같은 제목 둘을 코퍼스 순서로 센다" "$(jf '[s["id"] for s in d["same_title"]]')" "[5, 4]"
check "같은 제목 — 둘 다 어휘 후보에는 없다" "$(jf 'sorted({5, 4} & {c["id"] for c in d["candidates"]})')" "[]"
check "같은 제목 — 참조를 함께 낸다" "$(jf 'd["same_title"][0]["url"]')" "https://github.com/o/r/issues/5"
run_si file --corpus "$WORK/sametitle.json" --issue 5 --lexical-only --format json
check "같은 제목 — 질의 자신은 빼고 센다" "$(jf '[s["id"] for s in d["same_title"]]')" "[4]"
run_si file --corpus "$WORK/sametitle.json" --title '없는 제목' --body-file /dev/null --lexical-only --format json
check "같은 제목 — 없으면 빈 목록" "$(jf 'd["same_title"]')" "[]"

# ---------------------------------------------------------------------------
# ClickUp fixtures
# ---------------------------------------------------------------------------
# Two workspaces; the query's space S1 sits in the SECOND one, so a lookup that
# took the first workspace on trust reads the wrong team. The space corpus is
# two pages. T2 has no `text_content`, so its body comes from `description`.
CU_SENTINEL='pk-cu-sentinel-81d2e4'
CU_BARE='pk-cu-bare-3c77a0'
mkdir -p "$WORK/store-cu" "$WORK/store-cu-644" "$WORK/store-cu-bare"
cp "$WORK/store-good/typesafe.env" "$WORK/store-cu/typesafe.env"
printf 'CLICKUP_API_TOKEN="%s"\n' "$CU_SENTINEL" > "$WORK/store-cu/clickup.env"
printf 'CLICKUP_API_TOKEN="%s"\n' "$CU_SENTINEL" > "$WORK/store-cu-644/clickup.env"
printf '%s\n' "$CU_BARE" > "$WORK/store-cu-bare/clickup.env"
chmod 600 "$WORK/store-cu/typesafe.env" "$WORK/store-cu/clickup.env" "$WORK/store-cu-bare/clickup.env"
chmod 644 "$WORK/store-cu-644/clickup.env"
python3 - "$WORK" <<'PYEOF'
import json, os, sys
w = sys.argv[1]
def t(i, name, lst, text="", desc=""):
    return {"id": i, "name": name, "text_content": text, "description": desc,
            "url": "https://app.clickup.com/t/" + i, "list": {"id": lst}, "space": {"id": "S1"}, "team_id": "200"}
def st(x, name, kind):
    return dict(x, status={"status": name, "type": kind})
# T2 and T3 are in progress, T1 and T5 are not started, T4 has no status object.
T1 = st(t("T1", "게이트 잠금 lockf 실패", "L1", text="lockf 75 잠금"), "to do", "open")
T2 = st(t("T2", "lockf 잠금 충돌", "L1", desc="lockf 75 재현"), "in progress", "custom")
T3 = st(t("T3", "잠금 파일 경로", "L2", text="lockf 경로"), "blocked", "custom")
T4 = t("T4", "README 생성기", "L2", text="yq 없음")
T5 = st(t("T5", "lockf 잠금 재시도", "L1", text="lockf 75"), "to do", "open")
page = "/team/200/task?space_ids[]=S1&page=%d&include_closed=false&subtasks=true"
# Space S2: five in-progress tickets overlapping the query X1 and one (X7)
# sharing nothing with it; the last three have a done type, a closed type and a
# type that is not a string, none of which is in progress.
def s2(i, name):
    return t(i, name, "L5", text="")
X = [st(s2("X1", "화면 필터 오류"), "to do", "open")]
X += [st(s2("X%d" % i, "필터 항목 %d" % i), "in\tprogress" if i == 2 else "review", "custom") for i in range(2, 7)]
X += [st(s2("X7", "무관한 티켓"), "review", "custom"), st(s2("X8", "필터 완료"), "done", "done"),
      st(s2("X9", "필터 닫힘"), "complete", "closed"), st(s2("X10", "필터 종류"), "review", 3)]
# Space S3: one in-progress ticket ahead of twenty open ones, one behind them,
# and a twenty-first open one. All overlap the query alike.
Y = [st(t("Y0", "공통 질의", "L6"), "to do", "open"), st(t("Y1", "공통 앞", "L6"), "review", "custom")]
Y += [st(t("O%d" % i, "공통 열린 %d" % i, "L6"), "to do", "open") for i in range(20)]
Y += [st(t("Y2", "공통 뒤", "L6"), "review", "custom"), st(t("O20", "공통 열린 20", "L6"), "to do", "open")]
for space, items in (("S2", X), ("S3", Y)):
    for x in items:
        x["space"] = {"id": space}
routes = {
    "/task/T1": T1,
    "/list/L1": {"id": "L1", "space": {"id": "S1"}},
    "/list/L9": {"id": "L9", "space": {"id": "S404"}},
    "/team": {"teams": [{"id": "100"}, {"id": "200"}]},
    "/team/100/space": {"spaces": [{"id": "S9"}]},
    "/team/200/space": {"spaces": [{"id": "S1"}]},
    page % 0: {"tasks": [T1, T2, T3], "last_page": False},
    page % 1: {"tasks": [T4, T5], "last_page": True},
    "/task/X1": X[0],
    page.replace("S1", "S2") % 0: {"tasks": X, "last_page": True},
    "/task/Y0": Y[0],
    page.replace("S1", "S3") % 0: {"tasks": Y, "last_page": True},
}
json.dump(routes, open(os.path.join(w, "cu.json"), "w"), ensure_ascii=False)
PYEOF
printf '{"create": 200}\n' > "$WORK/cu-mode.json"
printf '잠금 lockf 75 충돌 초안\n' > "$WORK/cu-draft.md"
CC_SIMILAR_CLICKUP_URL="http://127.0.0.1:$PORT/cu"; export CC_SIMILAR_CLICKUP_URL
cu_reqs() { if [ -f "$WORK/cu-reqlog.jsonl" ]; then wc -l < "$WORK/cu-reqlog.jsonl" | tr -d ' '; else echo 0; fi; }
cu_reset() { : > "$WORK/cu-reqlog.jsonl"; }
cu_log() { python3 -c 'import json,sys; print(eval(sys.argv[2], {"r": [json.loads(l) for l in open(sys.argv[1])]}))' "$WORK/cu-reqlog.jsonl" "$1"; }

# ---------------------------------------------------------------------------
# 15. ClickUp lookup
# ---------------------------------------------------------------------------
cu_reset
CC_CMDS_CRED_STORE="$WORK/store-cu" run_si clickup --task T1 --lexical-only --format json
rc=$?
check "ClickUp --task — 종료 코드 0" "$rc" "0"
check "ClickUp --task — lexical" "$(jf 'd["status"]')" "lexical"
check "ClickUp --task — source 는 스페이스" "$(jf 'd["source"]')" "clickup:space/S1"
check "ClickUp --task — 두 쪽을 last_page 까지 받는다" "$(jf 'd["corpus"]')" "5"
check "ClickUp --task — 질의 티켓과 진행 중 티켓은 후보에서 빠진다" "$(jf '[c["id"] for c in d["candidates"]]')" "['T5', 'T4']"
check "ClickUp --task — 같은 리스트 표지" \
  "$(jf 'sorted((c["id"], c["same_list"]) for c in d["candidates"])')" \
  "[('T4', False), ('T5', True)]"
check "ClickUp --task — 뺀 티켓이 어휘 순서로 상태와 함께 있다" "$(jf 'd["excluded"]')" \
  "[{'id': 'T2', 'title': 'lockf 잠금 충돌', 'url': 'https://app.clickup.com/t/T2', 'ticket_status': 'in progress', 'lexical': 1}, {'id': 'T3', 'title': '잠금 파일 경로', 'url': 'https://app.clickup.com/t/T3', 'ticket_status': 'blocked', 'lexical': 3}]"
check "ClickUp --task — 상태 객체가 없는 티켓은 표시 없이 후보에 남는다" \
  "$(jf '[(c["id"], c["ticket_status"], c["in_progress"]) for c in d["candidates"]]')" \
  "[('T5', 'to do', False), ('T4', None, False)]"
check "ClickUp --task — 요청 경로" "$(cu_log '[x["path"] for x in r]')" \
  "['/task/T1', '/team/200/task?space_ids[]=S1&page=0&include_closed=false&subtasks=true', '/team/200/task?space_ids[]=S1&page=1&include_closed=false&subtasks=true']"
check "ClickUp — 인증 헤더는 Bearer 없는 토큰 그대로다" "$(cu_log 'sorted({x["auth"] for x in r})')" "['$CU_SENTINEL']"
hasnt "ClickUp — 토큰 값이 출력에 없다" "$(cat "$WORK/out" "$WORK/err")" "$CU_SENTINEL"

CC_CMDS_CRED_STORE="$WORK/store-cu" run_si clickup --task T1 --lexical-only
has "ClickUp text — 같은 리스트 후보 줄 끝에 표지" "$(grep "$(printf '\tT5\t')" "$WORK/out")" "$(printf '\thttps://app.clickup.com/t/T5\t같은 리스트')"
hasnt "ClickUp text — 다른 리스트 후보에는 표지가 없다" "$(grep "$(printf '\tT4\t')" "$WORK/out" || true)" "같은 리스트"
hasnt "ClickUp text — 티켓 id 앞에 # 가 없다" "$(sed -n '2,$p' "$WORK/out")" "#T"
check "ClickUp text — 알림 다음 줄에 뺀 티켓을 적는다" "$(sed -n 3p "$WORK/out")" "excluded: 진행 중이라 뺌: T2(in progress), T3(blocked)"
check "ClickUp text — 뺀 줄은 하나뿐이고 후보 줄에는 진행 중 표시가 없다" "$(grep -c '진행 중' "$WORK/out")" "1"

CC_CMDS_CRED_STORE="$WORK/store-cu" run_si clickup --task X1 --lexical-only --format json
check "ClickUp --task — 겹치는 진행 중 티켓만 전부 뺀 목록에 있다" "$(jf '[e["id"] for e in d["excluded"]]')" "['X2', 'X3', 'X4', 'X5', 'X6']"
check "ClickUp --task — done·closed·문자열 아닌 종류는 후보에 남는다" "$(jf '[c["id"] for c in d["candidates"]]')" "['X8', 'X9', 'X10']"
CC_CMDS_CRED_STORE="$WORK/store-cu" run_si clickup --task X1 --lexical-only
check "ClickUp text — 뺀 티켓이 3건을 넘으면 나머지는 건수로 적는다" "$(grep '^excluded: ' "$WORK/out")" \
  "excluded: 진행 중이라 뺌: X2(in progress), X3(review), X4(review) 외 2건"
CC_CMDS_CRED_STORE="$WORK/store-cu" run_si clickup --task Y0 --lexical-only --format json
check "ClickUp --task — 진행 중 티켓을 빼고도 후보를 상한까지 채운다" "$(jf 'd["shortlist"]')" "20"
check "ClickUp --task — 후보가 찬 뒤의 진행 중 티켓은 뺀 목록에 없다" "$(jf '[e["id"] for e in d["excluded"]]')" "['Y1']"
check "ClickUp --task — 상한을 넘은 열린 티켓은 후보가 아니다" "$(jf '"O20" in [c["id"] for c in d["candidates"]]')" "False"

cu_reset
CC_CMDS_CRED_STORE="$WORK/store-cu" run_si clickup --task https://app.clickup.com/t/T1 --lexical-only --format json
check "ClickUp --task URL — 경로에서 id 를 꺼낸다" "$(cu_log 'r[0]["path"]')" "/task/T1"
check "ClickUp --task URL — 같은 코퍼스" "$(jf 'd["corpus"]')" "5"

cu_reset
CC_CMDS_CRED_STORE="$WORK/store-cu" run_si clickup --list L1 --title "잠금 충돌 초안" --body-file "$WORK/cu-draft.md" --lexical-only --format json
check "ClickUp --list — lexical" "$(jf 'd["status"]')" "lexical"
check "ClickUp --list — 초안은 코퍼스에 없으므로 전부 후보다" "$(jf 'd["shortlist"]')" "5"
has "ClickUp --list — 스페이스를 가진 둘째 팀으로 코퍼스를 받는다" "$(cu_log '[x["path"] for x in r]')" "/team/200/task?space_ids[]=S1&page=0"
hasnt "ClickUp --list — 첫 팀으로 코퍼스를 받지 않는다" "$(cu_log '[x["path"] for x in r]')" "/team/100/task"
check "ClickUp --list — 인자 리스트로 같은 리스트 표지" \
  "$(jf 'sorted(c["id"] for c in d["candidates"] if c["same_list"])')" "['T1', 'T2', 'T5']"
check "ClickUp --list — 진행 중 티켓이 표시와 함께 후보에 남는다" \
  "$(jf 'sorted((c["id"], c["ticket_status"], c["in_progress"]) for c in d["candidates"] if c["id"] != "T4")')" \
  "[('T1', 'to do', False), ('T2', 'in progress', True), ('T3', 'blocked', True), ('T5', 'to do', False)]"
check "ClickUp --list — 상태 객체가 없는 티켓은 표시가 없다" \
  "$(jf '[(c["ticket_status"], c["in_progress"]) for c in d["candidates"] if c["id"] == "T4"]')" "[(None, False)]"
check "ClickUp --list — 뺀 목록은 비어 있다" "$(jf 'd["excluded"]')" "[]"
CC_CMDS_CRED_STORE="$WORK/store-cu" run_si clickup --list L1 --title "잠금 충돌 초안" --body-file "$WORK/cu-draft.md" --lexical-only
check "ClickUp --list text — 진행 중 표시는 같은 리스트 표지 뒤 마지막 칸이다" \
  "$(grep "$(printf '\tT2\t')" "$WORK/out" | cut -f5-)" "$(printf 'https://app.clickup.com/t/T2\t같은 리스트\t진행 중(in progress)')"
hasnt "ClickUp --list text — 시작 전 티켓에는 표시가 없다" "$(grep "$(printf '\tT5\t')" "$WORK/out")" "진행 중"
hasnt "ClickUp --list text — 뺀 줄이 없다" "$(cat "$WORK/out")" "excluded:"
CC_CMDS_CRED_STORE="$WORK/store-cu" run_si clickup --list L1 --title "잠금 파일 경로" --body-file /dev/null --lexical-only
check "ClickUp --list text — 다른 리스트의 진행 중 티켓" \
  "$(grep "$(printf '\tT3\t')" "$WORK/out" | cut -f5-)" "$(printf 'https://app.clickup.com/t/T3\t진행 중(blocked)')"
CC_CMDS_CRED_STORE="$WORK/store-cu" run_si clickup --list L1 --title "잠금 파일 경로" --body-file /dev/null --lexical-only --format json
check "ClickUp --list — same_title 은 진행 중 티켓도 네 키로 센다" "$(jf 'd["same_title"]')" \
  "[{'id': 'T3', 'title': '잠금 파일 경로', 'url': 'https://app.clickup.com/t/T3', 'same_list': False}]"

CC_CMDS_CRED_STORE="$WORK/store-cu" run_si clickup --list L9 --title x --body-file "$WORK/cu-draft.md" --lexical-only --format json
rc=$?
check "ClickUp 스페이스를 가진 팀이 없으면 — 종료 코드 0" "$rc" "0"
check "ClickUp 스페이스를 가진 팀이 없으면 — unavailable" "$(jf 'd["status"]')" "unavailable"
check "ClickUp 스페이스를 가진 팀이 없으면 — reason" "$(jf 'd["reason"]')" "corpus"

cu_reset
run_si clickup --task T1 --lexical-only --format json
rc=$?
check "ClickUp 토큰 없음 — 종료 코드 0" "$rc" "0"
check "ClickUp 토큰 없음 — unavailable" "$(jf 'd["status"]')" "unavailable"
check "ClickUp 토큰 없음 — reason" "$(jf 'd["reason"]')" "tracker-key"
check "ClickUp 토큰 없음 — 뺀 목록은 비어 있다" "$(jf 'd["excluded"]')" "[]"
has "ClickUp 토큰 없음 — 알림이 규칙 위치를 적는다" "$(jf 'd["notice"]')" "~/.config/cc-cmds/clickup.env"
check "ClickUp 토큰 없음 — ClickUp 요청 0건" "$(cu_reqs)" "0"

CC_CMDS_CRED_STORE="$WORK/store-cu-644" run_si clickup --task T1 --lexical-only --format json
check "ClickUp 토큰 모드 644 — reason" "$(jf 'd["reason"]')" "tracker-key-invalid"
has "ClickUp 토큰 모드 644 — 알림이 chmod 600 을 가리킨다" "$(jf 'd["notice"]')" "chmod 600"
hasnt "ClickUp 토큰 모드 644 — 토큰 값이 출력에 없다" "$(cat "$WORK/out" "$WORK/err")" "$CU_SENTINEL"
check "ClickUp 토큰 모드 644 — ClickUp 요청 0건" "$(cu_reqs)" "0"

cu_reset
CC_CMDS_CRED_STORE="$WORK/store-cu-bare" run_si clickup --task T1 --lexical-only --format json
check "ClickUp = 없는 한 줄 토큰 파일을 받는다" "$(cu_log 'sorted({x["auth"] for x in r})')" "['$CU_BARE']"

reset_reqs
set_mode '{"kind": "fixed"}'
CC_CMDS_CRED_STORE="$WORK/store-cu" run_si clickup --task T1 --format json
check "ClickUp 판정 — 남은 후보마다 요청 1건, 진행 중 티켓은 보내지 않는다" "$(reqs)" "2"
check "ClickUp 판정 — semantic" "$(jf 'd["status"]')" "semantic"
check "ClickUp 판정 — 상태 키는 item_a/item_b 이고 일반화 문면이다" \
  "$(python3 -c 'import json,sys; b=json.loads(json.loads(open(sys.argv[1]).readline())["body"]); print(sorted(b["state"]), b["questions"]["same_place"]["instructions"].startswith("`item_a` and `item_b` are two open work items"))' "$WORK/reqlog.jsonl")" \
  "['item_a', 'item_b'] True"
reset_reqs
CC_CMDS_CRED_STORE="$WORK/store-cu" run_si clickup --task T1 --question measured --format json
check "ClickUp 판정 — --question measured 로 덮어쓴다" \
  "$(python3 -c 'import json,sys; b=json.loads(json.loads(open(sys.argv[1]).readline())["body"]); print(sorted(b["state"]))' "$WORK/reqlog.jsonl")" \
  "['issue_a', 'issue_b']"

CC_SIMILAR_CLICKUP_URL='https://example.com' CC_CMDS_CRED_STORE="$WORK/store-cu" run_si clickup --task T1 --lexical-only
check "루프백이 아닌 ClickUp 기점 재정의는 2" "$?" "2"
run_si clickup --task T1 --list L1 --lexical-only
check "ClickUp --task 와 --list 를 섞으면 2" "$?" "2"
run_si clickup --issue 1 --lexical-only
check "ClickUp 어댑터에 --issue 는 2" "$?" "2"

# ---------------------------------------------------------------------------
# 16. ClickUp ticket creation
# ---------------------------------------------------------------------------
run_create() { "$CREATE" "$@" > "$WORK/out" 2> "$WORK/err"; }
printf '## 문제\n잠금이 75 를 돌려준다.\n' > "$WORK/cu-desc.md"
cu_reset
printf '{"create": 200}\n' > "$WORK/cu-mode.json"
CC_CMDS_CRED_STORE="$WORK/store-cu" run_create --list L1 --name "새 티켓" --description-file "$WORK/cu-desc.md"
rc=$?
check "생성 — 종료 코드 0" "$rc" "0"
check "생성 — 출력은 id 와 url 한 줄" "$(cat "$WORK/out")" "$(printf 'NEW1\thttps://app.clickup.com/t/NEW1')"
check "생성 — POST 한 건이 리스트 경로로 간다" "$(cu_log '[(x["method"], x["path"]) for x in r]')" "[('POST', '/list/L1/task')]"
check "생성 — 본문은 name 과 markdown_description 뿐이다" \
  "$(python3 -c 'import json,sys; print(sorted(json.loads(json.loads(open(sys.argv[1]).readline())["body"])))' "$WORK/cu-reqlog.jsonl")" \
  "['markdown_description', 'name']"
check "생성 — 본문 값" \
  "$(python3 -c 'import json,sys; b=json.loads(json.loads(open(sys.argv[1]).readline())["body"]); print(b["name"], "assignees" in b, "status" in b, b["markdown_description"] == open(sys.argv[2]).read())' "$WORK/cu-reqlog.jsonl" "$WORK/cu-desc.md")" \
  "새 티켓 False False True"
check "생성 — 인증 헤더는 Bearer 없는 토큰 그대로다" "$(cu_log 'r[0]["auth"]')" "$CU_SENTINEL"
hasnt "생성 — 토큰 값이 출력에 없다" "$(cat "$WORK/out" "$WORK/err")" "$CU_SENTINEL"

cu_reset
CC_PIPELINE_MANIFEST="$WORK/manifest.md" CC_CMDS_CRED_STORE="$WORK/store-cu" \
  run_create --list L1 --name x --description-file "$WORK/cu-desc.md"
check "생성 — 무인 런 안에서는 5" "$?" "5"
check "생성 — 무인 런 거부는 요청 0건" "$(cu_reqs)" "0"

run_create --list L1 --name x --description-file "$WORK/cu-desc.md"
check "생성 — 토큰 없음은 3" "$?" "3"
check "생성 — 토큰 없음은 요청 0건" "$(cu_reqs)" "0"

printf '{"create": 500}\n' > "$WORK/cu-mode.json"
CC_CMDS_CRED_STORE="$WORK/store-cu" run_create --list L1 --name x --description-file "$WORK/cu-desc.md"
check "생성 — API 오류는 4" "$?" "4"
check "생성 — API 오류는 재시도하지 않는다" "$(cu_reqs)" "1"
hasnt "생성 — API 오류 문면에 토큰이 없다" "$(cat "$WORK/out" "$WORK/err")" "$CU_SENTINEL"
printf '{"create": 200}\n' > "$WORK/cu-mode.json"

cu_reset
CC_CMDS_CRED_STORE="$WORK/store-cu" run_create --list L1 --name x --description-file "$WORK/cu-desc.md" --descr "$WORK/cu-desc.md"
check "생성 — 접두 약어 --descr 는 2" "$?" "2"
check "생성 — 접두 약어 거부는 요청 0건" "$(cu_reqs)" "0"
CC_SIMILAR_CLICKUP_URL='https://example.com' CC_CMDS_CRED_STORE="$WORK/store-cu" \
  run_create --list L1 --name x --description-file "$WORK/cu-desc.md"
check "생성 — 루프백이 아닌 ClickUp 기점 재정의는 2" "$?" "2"

cu_reset
CC_CMDS_CRED_STORE="$WORK/store-cu" run_create --list L1 --name "필드 티켓" --description-file "$WORK/cu-desc.md" \
  --assignee 7 --assignee 9 --priority 2 --start-date 7000 --due-date 9000 --due-date-time
check "생성 필드 — 종료 코드 0" "$?" "0"
check "생성 필드 — 본문 키" \
  "$(python3 -c 'import json,sys; print(sorted(json.loads(json.loads(open(sys.argv[1]).readline())["body"])))' "$WORK/cu-reqlog.jsonl")" \
  "['assignees', 'due_date', 'due_date_time', 'markdown_description', 'name', 'priority', 'start_date']"
check "생성 필드 — 본문 값" \
  "$(python3 -c 'import json,sys; b=json.loads(json.loads(open(sys.argv[1]).readline())["body"]); print(b["assignees"], b["priority"], b["start_date"], b["due_date"], b["due_date_time"])' "$WORK/cu-reqlog.jsonl")" \
  "[7, 9] 2 7000 9000 True"
CC_CMDS_CRED_STORE="$WORK/store-cu" run_create --list L1 --name x --description-file "$WORK/cu-desc.md" --start-date-time
check "생성 필드 — 날짜 없는 시각 표지는 2" "$?" "2"
CC_CMDS_CRED_STORE="$WORK/store-cu" run_create --list L1 --name x --description-file "$WORK/cu-desc.md" --priority 5
check "생성 필드 — 범위 밖 우선순위는 2" "$?" "2"
CC_CMDS_CRED_STORE="$WORK/store-cu" run_create --list L1 --name x --description-file "$WORK/cu-desc.md" --due-date 2026-10-20
check "생성 필드 — 밀리초가 아닌 날짜는 2" "$?" "2"
CC_CMDS_CRED_STORE="$WORK/store-cu" run_create --list L1 --name x --description-file "$WORK/cu-desc.md" --status open
check "생성 필드 — 상태 옵션은 없다" "$?" "2"
check "생성 필드 — 거부는 요청 1건 뒤로 늘지 않는다" "$(cu_reqs)" "1"

# ---------------------------------------------------------------------------
# 17. ClickUp field mode
# ---------------------------------------------------------------------------
# One list of three tickets over two pages, and a ticket read beside it. The
# reads go into the routes the lookup above already uses.
python3 - "$WORK" <<'PYEOF'
import json, os, sys
w = sys.argv[1]
routes = json.load(open(os.path.join(w, "cu.json")))
def f(i, lst, **kw):
    x = {"id": i, "name": "티켓 " + i, "list": {"id": lst}, "parent": None, "assignees": [], "tags": [],
         "priority": None, "start_date": None, "due_date": None, "dependencies": []}
    x.update(kw)
    return x
F1 = f("F1", "L1", assignees=[{"id": 7}], tags=[{"name": "gate"}], priority={"id": "2"},
       due_date="9000", due_date_time=True,
       dependencies=[{"task_id": "F1", "depends_on": "F9"}, {"task_id": "F8", "depends_on": "F1"}])
F2 = f("F2", "L1", parent="F1", start_date="7000")
F3 = f("F3", "L1", priority={"id": "urgent"})
page = "/list/%s/task?subtasks=true&include_closed=false&page=%d"
routes[page % ("L1", 0)] = {"tasks": [F1, F2], "last_page": False}
routes[page % ("L1", 1)] = {"tasks": [F3], "last_page": True}
routes[page % ("L3", 0)] = {"tasks": [f("B%d" % i, "L3") for i in range(2000)], "last_page": False}
routes[page % ("L4", 0)] = {"tasks": [F3], "last_page": False}
routes["/task/F1"] = F1
# F1's dependency ends outside the list read: F9 closed in L1, F8 in L2.
routes["/task/F9"] = f("F9", "L1", due_date="8000", dependencies=[{"task_id": "F1", "depends_on": "F9"}])
routes["/task/F8"] = f("F8", "L2", dependencies=[{"task_id": "F8", "depends_on": "F7"}])
# Relations: R1 and R2 sit in L1, R3 in L2; R2 already waits on R1.
routes["/task/R1"] = f("R1", "L1")
routes["/task/R2"] = f("R2", "L1", dependencies=[{"task_id": "R2", "depends_on": "R1"}])
routes["/task/R3"] = f("R3", "L2")
json.dump(routes, open(os.path.join(w, "cu.json"), "w"), ensure_ascii=False)
PYEOF
fdoc() { python3 -c 'import json,sys; d=json.load(open(sys.argv[1])); print(eval(sys.argv[2], {"d": d}))' "$WORK/fields.json" "$1"; }

cu_reset; reset_reqs
CC_CMDS_CRED_STORE="$WORK/store-cu" run_si clickup --lexical-only --list-fields L1 --task-fields F1 --log "$WORK/fields.json"
check "필드 모드 — 종료 코드 0" "$?" "0"
check "필드 모드 — 요약 한 줄" "$(cat "$WORK/out")" "similar-items: fields list=L1 tasks=3 task_fields=3 partial=false"
check "필드 모드 — 첫 키는 kind 다" "$(python3 -c 'import json,sys; print(next(iter(json.load(open(sys.argv[1])))))' "$WORK/fields.json")" "kind"
check "필드 모드 — kind 값" "$(fdoc 'd["kind"]')" "fields"
check "필드 모드 — 두 쪽을 last_page 까지 받는다" "$(fdoc '[t["id"] for t in d["tasks"]]')" "['F1', 'F2', 'F3']"
check "필드 모드 — 요청 경로" "$(cu_log '[x["path"] for x in r]')" \
  "['/list/L1/task?subtasks=true&include_closed=false&page=0', '/list/L1/task?subtasks=true&include_closed=false&page=1', '/task/F1', '/task/F9', '/task/F8']"
check "필드 모드 — 목록 밖 의존 끝점을 한 번 단건으로 읽는다" \
  "$(fdoc '[(t["id"], t["list_id"]) for t in d["task_fields"]]')" "[('F1', 'L1'), ('F9', 'L1'), ('F8', 'L2')]"
check "필드 모드 — 담당자·태그·우선순위" "$(fdoc '(d["tasks"][0]["assignees"], d["tasks"][0]["tags"], d["tasks"][0]["priority"])')" "([7], ['gate'], 2)"
check "필드 모드 — 숫자 아닌 우선순위는 없음" "$(fdoc 'd["tasks"][2]["priority"]')" "None"
check "필드 모드 — 시각 표지는 키가 있을 때만" "$(fdoc '("due_date_time" in d["tasks"][0], "start_date_time" in d["tasks"][0], "due_date_time" in d["tasks"][1])')" "(True, False, False)"
check "필드 모드 — 상위·날짜" "$(fdoc '(d["tasks"][1]["parent"], d["tasks"][1]["start_date"], d["tasks"][1]["due_date"])')" "('F1', '7000', None)"
check "필드 모드 — 의존 쌍" "$(fdoc 'd["task_fields"][0]["dependencies"]')" \
  "[{'task_id': 'F1', 'depends_on': 'F9'}, {'task_id': 'F8', 'depends_on': 'F1'}]"
check "필드 모드 — 판정 요청 0건" "$(reqs)" "0"
check "필드 모드 — ClickUp 요청은 모두 GET" "$(cu_log 'sorted({x["method"] for x in r})')" "['GET']"
hasnt "필드 모드 — 토큰 값이 문서에 없다" "$(cat "$WORK/fields.json" "$WORK/out" "$WORK/err")" "$CU_SENTINEL"

CC_CMDS_CRED_STORE="$WORK/store-cu" run_si clickup --lexical-only --list-fields L3 --log "$WORK/fields.json"
check "필드 모드 상한 — 종료 코드 0" "$?" "0"
check "필드 모드 상한 — partial 과 limit" "$(fdoc '(d["partial"], d["reason"], len(d["tasks"]))')" "(True, 'limit', 2000)"
CC_CMDS_CRED_STORE="$WORK/store-cu" run_si clickup --lexical-only --list-fields L4 --log "$WORK/fields.json"
check "필드 모드 쪽 실패 — partial 과 page-failed" "$(fdoc '(d["partial"], d["reason"])')" "(True, 'page-failed')"
CC_CMDS_CRED_STORE="$WORK/store-cu" run_si clickup --lexical-only --list-fields L1 --task-fields NOPE --log "$WORK/fields.json"
check "필드 모드 티켓 실패 — partial 과 task-failed" "$(fdoc '(d["partial"], d["reason"])')" "(True, 'task-failed')"
cu_reset
run_si clickup --lexical-only --list-fields L1 --log "$WORK/fields.json"
check "필드 모드 토큰 없음 — 종료 코드 0" "$?" "0"
check "필드 모드 토큰 없음 — partial 과 사유" "$(fdoc '(d["partial"], d["reason"])')" "(True, 'tracker-key')"
check "필드 모드 토큰 없음 — 요청 0건" "$(cu_reqs)" "0"

rm -f "$WORK/fields.json"
run_si clickup --list-fields L1 --log "$WORK/fields.json"
check "필드 모드 — --lexical-only 없이는 2" "$?" "2"
run_si clickup --lexical-only --list-fields L1
check "필드 모드 — --log 없이는 2" "$?" "2"
run_si clickup --lexical-only --task-fields F1 --log "$WORK/fields.json"
check "필드 모드 — --list-fields 없이는 2" "$?" "2"
run_si clickup --lexical-only --list-fields L1 --task T1 --log "$WORK/fields.json"
check "필드 모드 — 조회 인자와 섞으면 2" "$?" "2"
check "필드 모드 — 인자 오류는 문서를 쓰지 않는다" "$([ -e "$WORK/fields.json" ] && echo 있음 || echo 없음)" "없음"

# ---------------------------------------------------------------------------
# 18. ClickUp relation
# ---------------------------------------------------------------------------
RELATE="$ORCH/clickup-relate.py"
run_relate() { "$RELATE" "$@" > "$WORK/out" 2> "$WORK/err"; }
printf '# m\n\n## 인가\n- `베이스 발행` | 트래커=clickup | 대상=L1 | 원 티켓=R1\n' > "$WORK/manifest-cu.md"

cu_reset
CC_PIPELINE_MANIFEST="$WORK/manifest-cu.md" CC_CMDS_CRED_STORE="$WORK/store-cu" run_relate --task R1 --depends-on R2
check "관계 — 동결 리스트 안의 쌍은 0" "$?" "0"
check "관계 — 두 티켓을 읽고 POST 한 건" "$(cu_log '[(x["method"], x["path"]) for x in r]')" \
  "[('GET', '/task/R1'), ('GET', '/task/R2'), ('POST', '/task/R1/dependency')]"
check "관계 — 본문은 depends_on 뿐이다" "$(python3 -c 'import json,sys; print(json.loads([json.loads(l) for l in open(sys.argv[1])][2]["body"]))' "$WORK/cu-reqlog.jsonl")" "{'depends_on': 'R2'}"
check "관계 — 출력" "$(cat "$WORK/out")" "$(printf 'R1\tR2')"

cu_reset
CC_PIPELINE_MANIFEST="$WORK/manifest-cu.md" CC_CMDS_CRED_STORE="$WORK/store-cu" run_relate --task R2 --depends-on R1
check "관계 — 이미 있는 간선은 0" "$?" "0"
check "관계 — 이미 있는 간선은 POST 하지 않는다" "$(cu_log '[x["method"] for x in r]')" "['GET', 'GET']"
check "관계 — 이미 있음 표지" "$(cat "$WORK/out")" "$(printf 'R2\tR1\t이미 있음')"

cu_reset
CC_PIPELINE_MANIFEST="$WORK/manifest-cu.md" CC_CMDS_CRED_STORE="$WORK/store-cu" run_relate --task R1 --depends-on R3
check "관계 — 동결 리스트 밖 티켓은 5" "$?" "5"
has "관계 — 거부가 리스트 밖 티켓을 적는다" "$(cat "$WORK/err")" "R3"
check "관계 — 거부는 POST 0건" "$(cu_log '[x["method"] for x in r]')" "['GET', 'GET']"

cu_reset
CC_PIPELINE_MANIFEST="$WORK/manifest-cu.md" CC_CMDS_CRED_STORE="$WORK/store-cu" run_relate --task R1 --depends-on NOPE
check "관계 — 읽기 실패는 4" "$?" "4"
check "관계 — 읽기 실패는 POST 0건" "$(cu_log 'sum(x["method"] == "POST" for x in r)')" "0"

cu_reset
CC_PIPELINE_MANIFEST="$WORK/manifest-cu.md" run_relate --task R1 --depends-on R2
check "관계 — 토큰 없음은 읽기 전에 3" "$?" "3"
check "관계 — 토큰 없음은 요청 0건" "$(cu_reqs)" "0"
CC_PIPELINE_MANIFEST="$WORK/manifest.md" CC_CMDS_CRED_STORE="$WORK/store-cu" run_relate --task R1 --depends-on R2
check "관계 — 발행 행 없는 무인 런은 5" "$?" "5"
check "관계 — 발행 행 없는 거부는 요청 0건" "$(cu_reqs)" "0"

if grep -q 'POST' "$SI"; then
  bad "조회 도구 파일에 POST 코드가 없다" "$SI"
else
  ok "조회 도구 파일에 POST 코드가 없다"
fi

# ---------------------------------------------------------------------------
# 14. The checkout stays clean
# ---------------------------------------------------------------------------
if [ -e "$ORCH/__pycache__" ]; then
  bad "조회 뒤에도 orchestrator/__pycache__ 가 없다" "$ORCH/__pycache__"
else
  ok "조회 뒤에도 orchestrator/__pycache__ 가 없다"
fi
if grep -Eq '^[[:space:]]*(import|from)[[:space:]]+cc_tracker' "$MEASURE"; then
  bad "하니스는 cc_tracker 를 import 하지 않는다" "$MEASURE"
else
  ok "하니스는 cc_tracker 를 import 하지 않는다"
fi
check "시험 전후 git status 가 같다" "$(cd "$repo_root" && git status --porcelain)" "$status_before"

printf '\n통과 %s · 실패 %s\n' "$passed" "$failed"
[ "$failed" -eq 0 ]
