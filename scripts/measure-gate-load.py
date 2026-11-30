"""Clock and CPU helper for scripts/measure-gate-load.sh.

The entry script is bash and has to run under the system bash 3.2, which has
no `EPOCHREALTIME` and no floating point. Every time and every CPU figure is
therefore taken here, with the monotonic clock and the rusage `wait4` returns,
and every ratio and median is computed here too. Run it as
`/usr/bin/python3 -I scripts/measure-gate-load.py <mode> ...`.

Modes:

  run <record> -- <argv...>
      Start the command, wait for it with `os.wait4`, and append one line
      `run wall_ms=<f> cpu_ms=<f> rc=<n>` to <record>. The CPU is the
      user+system time of the whole process tree the command reaped. Exits
      with the command's own status.

  wrap <record> <name> -- <argv...>
      The same for one external command called from inside the gate: append
      `wrap name=<n> start=<f> end=<f> cpu_ms=<f> rc=<n>` (start and end on the
      system-wide monotonic clock, in milliseconds) and exit with the
      command's status.

  mark <record>
      Append `mark t=<f>` (the same clock, in milliseconds). The wrapping
      hook writes it where the top gate process calls `exit`, the point at
      which the exit hook reads `times`.

  burn <seconds>
      A CPU loop that ends itself after <seconds> through `signal.alarm`, so a
      load process outlives its parent by at most that long.

  host
      Print `load1=<f>` and `ncpu=<n>`.

  hooksum <record>
      Read what the exit hook wrote (a `hook` line followed by the two lines of
      bash `times`) and print `hook_records=<n>`, `self_cpu_ms=<f>` and
      `child_cpu_ms=<f>` for the first record.

  wrapsum <record>
      Print `ext_count=<n>`, `ext_cpu_ms=<f>` and `ext_union_ms=<f>`: how many
      external commands ran, their summed CPU, and the length of the union of
      their wall-clock intervals — counting only commands started before the
      record's first `mark`, so the gate's EXIT trap is left out as it is left
      out of the child CPU — and `marks=<n>`, how many marks the record holds.

  report <rounds> <condition>
      Print the per-condition keys from the round lines `measure-gate-load.sh`
      wrote: medians of every share and of the per-round ratios.

  prtable <rounds> <meta>
      Print the Korean markdown table for a pull request body.
"""

import os
import re
import signal
import sys
import time


def _ms(seconds):
    return seconds * 1000.0


def _exit_status(status):
    if os.WIFEXITED(status):
        return os.WEXITSTATUS(status)
    if os.WIFSIGNALED(status):
        return 128 + os.WTERMSIG(status)
    return 1


def _spawn(argv):
    pid = os.fork()
    if pid == 0:
        try:
            os.execvp(argv[0], argv)
        except OSError as exc:
            sys.stderr.write("measure-gate-load.py: %s: %s\n" % (argv[0], exc))
            os._exit(127)
    return pid


def _wait(pid):
    while True:
        try:
            _, status, usage = os.wait4(pid, 0)
            return status, usage
        except InterruptedError:
            continue


def _append(path, line):
    with open(path, "a") as fh:
        fh.write(line + "\n")


def _split_argv(args):
    if "--" not in args:
        sys.stderr.write("measure-gate-load.py: missing -- before the command\n")
        sys.exit(2)
    i = args.index("--")
    head, argv = args[:i], args[i + 1:]
    if not argv:
        sys.stderr.write("measure-gate-load.py: empty command\n")
        sys.exit(2)
    return head, argv


def _now():
    # The system-wide monotonic clock: `time.monotonic()` on this host counts
    # from each process's own start, and a mark and a wrap record come from
    # different processes, so only a shared origin makes them comparable.
    return time.clock_gettime(time.CLOCK_MONOTONIC)


def mode_run(args):
    head, argv = _split_argv(args)
    record = head[0]
    t0 = _now()
    pid = _spawn(argv)
    status, usage = _wait(pid)
    t1 = _now()
    rc = _exit_status(status)
    _append(record, "run wall_ms=%.3f cpu_ms=%.3f rc=%d"
            % (_ms(t1 - t0), _ms(usage.ru_utime + usage.ru_stime), rc))
    return rc


def mode_wrap(args):
    head, argv = _split_argv(args)
    record, name = head[0], head[1]
    t0 = _now()
    pid = _spawn(argv)
    status, usage = _wait(pid)
    t1 = _now()
    rc = _exit_status(status)
    _append(record, "wrap name=%s start=%.3f end=%.3f cpu_ms=%.3f rc=%d"
            % (name, _ms(t0), _ms(t1), _ms(usage.ru_utime + usage.ru_stime), rc))
    return rc


def mode_mark(args):
    _append(args[0], "mark t=%.3f" % _ms(_now()))
    return 0


def mode_burn(args):
    secs = int(args[0])
    if secs <= 0:
        return 0
    # Ending on the alarm is the normal end, so it leaves with 0 rather than as
    # killed by a signal the caller's shell would report.
    signal.signal(signal.SIGALRM, lambda _s, _f: os._exit(0))
    signal.alarm(secs)
    x = 0
    while True:
        x = (x * 1103515245 + 12345) & 0x7FFFFFFF


def mode_host(_args):
    print("load1=%.2f" % os.getloadavg()[0])
    print("ncpu=%d" % os.cpu_count())
    return 0


_TIMES = re.compile(r"^(\d+)m([0-9.]+)s\s+(\d+)m([0-9.]+)s\s*$")


def _times_ms(line):
    m = _TIMES.match(line.strip())
    if not m:
        return None
    u = int(m.group(1)) * 60 + float(m.group(2))
    s = int(m.group(3)) * 60 + float(m.group(4))
    return _ms(u + s)


def mode_hooksum(args):
    try:
        with open(args[0]) as fh:
            lines = [ln.rstrip("\n") for ln in fh]
    except OSError:
        lines = []
    records = []
    i = 0
    while i < len(lines):
        if lines[i] == "hook" and i + 2 < len(lines):
            a, b = _times_ms(lines[i + 1]), _times_ms(lines[i + 2])
            if a is not None and b is not None:
                records.append((a, b))
            i += 3
        else:
            i += 1
    print("hook_records=%d" % len(records))
    if records:
        print("self_cpu_ms=%.3f" % records[0][0])
        print("child_cpu_ms=%.3f" % records[0][1])
    return 0


def mode_wrapsum(args):
    recs, marks = [], []
    try:
        with open(args[0]) as fh:
            for ln in fh:
                f = dict(kv.split("=", 1) for kv in ln.split()[1:] if "=" in kv)
                try:
                    if ln.startswith("mark "):
                        marks.append(float(f["t"]))
                    elif ln.startswith("wrap "):
                        recs.append((float(f["start"]), float(f["end"]), float(f["cpu_ms"])))
                except (KeyError, ValueError):
                    continue
    except OSError:
        pass
    cut = marks[0] if marks else None
    spans, cpu, count = [], 0.0, 0
    for s, e, c in recs:
        if cut is not None and s >= cut:
            continue
        spans.append((s, e))
        cpu += c
        count += 1
    union, end = 0.0, None
    for s, e in sorted(spans):
        if end is None or s > end:
            union += e - s
            end = e
        elif e > end:
            union += e - end
            end = e
    print("ext_count=%d" % count)
    print("ext_cpu_ms=%.3f" % cpu)
    print("ext_union_ms=%.3f" % union)
    print("marks=%d" % len(marks))
    return 0


def _median(values):
    v = sorted(values)
    if not v:
        return 0.0
    n = len(v)
    return v[n // 2] if n % 2 else (v[n // 2 - 1] + v[n // 2]) / 2.0


def _read_rounds(path, condition=None):
    rows = []
    with open(path) as fh:
        for ln in fh:
            parts = ln.split()
            if not parts or parts[0] != "round":
                continue
            f = {}
            for kv in parts[1:]:
                if "=" in kv:
                    k, v = kv.split("=", 1)
                    f[k] = v
            if condition is not None and f.get("cond") != condition:
                continue
            rows.append(f)
    return rows


def _ratio(a, b):
    return a / b if b > 0 else 0.0


def _derive(f):
    """The shares of one round. Every name below is a column of the table."""
    g = {k: float(v) for k, v in f.items() if k not in ("cond",)}
    d = {
        "load1": g.get("load1", 0.0),
        "boot_wall": g["B_w"], "boot_cpu": g["B_c"],
        "load_wall": g["L_w"], "load_cpu": g["L_c"],
        "exec_wall": g["E_w"], "exec_cpu": g["E_c"],
        "child_cpu": g["E_child"] - g["L_child"],
        # The execution path's external commands: the wrapped exec run less
        # the wrapped load-only run, as the child CPU is EH less LH.
        "ext_cpu": g["X"] - g.get("XL", 0.0),
        "ext_wall": g["U"] - g.get("UL", 0.0),
        "ext_count": g["N"] - g.get("NL", 0.0),
    }
    d["sub_cpu"] = d["child_cpu"] - d["ext_cpu"]
    d["rest_wall"] = d["exec_wall"] - d["load_wall"] - d["ext_wall"]
    d["rest_cpu"] = d["exec_cpu"] - d["load_cpu"] - d["child_cpu"]
    d["r_load_wall"] = _ratio(d["load_wall"], d["exec_wall"])
    d["r_load_cpu"] = _ratio(d["load_cpu"], d["exec_cpu"])
    d["r_child_wall"] = _ratio(d["ext_wall"], d["exec_wall"])
    d["r_child_cpu"] = _ratio(d["child_cpu"], d["exec_cpu"])
    d["r_ext_cpu"] = _ratio(d["ext_cpu"], d["exec_cpu"])
    d["r_rest_wall"] = _ratio(d["rest_wall"], d["exec_wall"])
    d["r_rest_cpu"] = _ratio(d["rest_cpu"], d["exec_cpu"])
    return d


_KEYS = ["boot_wall", "boot_cpu", "load_wall", "load_cpu", "exec_wall",
         "exec_cpu", "child_cpu", "ext_cpu", "sub_cpu", "ext_wall",
         "rest_wall", "rest_cpu", "r_load_wall", "r_load_cpu", "r_child_wall",
         "r_child_cpu", "r_ext_cpu", "r_rest_wall", "r_rest_cpu"]


def _summary(rows):
    ds = [_derive(f) for f in rows]
    s = {k: _median([d[k] for d in ds]) for k in _KEYS}
    s["rounds"] = len(ds)
    s["ext_count_min"] = min(d["ext_count"] for d in ds) if ds else 0
    s["ext_within"] = sum(1 for d in ds if d["ext_cpu"] <= d["child_cpu"])
    # The time comparison stands only while every round's external figures
    # stay inside what they are a part of: their CPU inside the child CPU and
    # their interval union inside the whole exec. One round outside either and
    # the bigger side is judged on CPU alone.
    s["wall_over"] = sum(1 for d in ds if d["ext_wall"] > d["exec_wall"])
    s["outside"] = sum(1 for d in ds
                       if d["ext_cpu"] > d["child_cpu"] or d["ext_wall"] > d["exec_wall"])
    s["wall_valid"] = bool(ds) and s["outside"] == 0
    s["load1_min"] = min(d["load1"] for d in ds) if ds else 0.0
    s["load1_max"] = max(d["load1"] for d in ds) if ds else 0.0
    s["bigger_cpu"] = "load" if s["r_load_cpu"] >= s["r_child_cpu"] else "child"
    if s["wall_valid"]:
        s["bigger_wall"] = "load" if s["r_load_wall"] >= s["r_child_wall"] else "child"
    else:
        s["bigger_wall"] = "invalid"
    s["per_round"] = ds
    return s


def mode_report(args):
    path, cond = args[0], args[1]
    rows = _read_rounds(path, cond)
    if not rows:
        print("%s_rounds=0" % cond)
        return 0
    s = _summary(rows)
    print("%s_rounds=%d" % (cond, s["rounds"]))
    for k in _KEYS:
        if k.startswith("r_"):
            print("%s_ratio_%s=%.3f" % (cond, k[2:], s[k]))
        else:
            print("%s_%s_ms=%.1f" % (cond, k, s[k]))
    print("%s_ext_count_min=%d" % (cond, s["ext_count_min"]))
    print("%s_ext_within_child_rounds=%d/%d" % (cond, s["ext_within"], s["rounds"]))
    print("%s_ext_wall_over_exec_rounds=%d/%d" % (cond, s["wall_over"], s["rounds"]))
    print("%s_wall_valid=%d" % (cond, 1 if s["wall_valid"] else 0))
    print("%s_load1_min=%.2f" % (cond, s["load1_min"]))
    print("%s_load1_max=%.2f" % (cond, s["load1_max"]))
    print("%s_bigger_cpu=%s" % (cond, s["bigger_cpu"]))
    print("%s_bigger_wall=%s" % (cond, s["bigger_wall"]))
    for i, d in enumerate(s["per_round"], 1):
        print("%s_r%d_load1=%.2f" % (cond, i, d["load1"]))
        print("%s_r%d_ext_count=%d" % (cond, i, d["ext_count"]))
        print("%s_r%d_ext_cpu_ms=%.1f" % (cond, i, d["ext_cpu"]))
        print("%s_r%d_child_cpu_ms=%.1f" % (cond, i, d["child_cpu"]))
    return 0


def mode_overall(args):
    """Plain keys over every round of every condition in the file."""
    rows = _read_rounds(args[0])
    if not rows:
        return 0
    s = _summary(rows)
    print("ext_count=%d" % s["ext_count_min"])
    print("ext_cpu_ms=%.1f" % s["ext_cpu"])
    print("child_cpu_ms=%.1f" % s["child_cpu"])
    print("ext_within_child_rounds=%d/%d" % (s["ext_within"], s["rounds"]))
    print("ext_wall_over_exec_rounds=%d/%d" % (s["wall_over"], s["rounds"]))
    return 0


def _pct(x):
    return "%d%%" % int(round(x * 100))


def _sec(ms):
    return "%.2f초" % (ms / 1000.0)


_SIDE = {"load": "적재 몫", "child": "자식 프로세스 몫"}


def _read_meta(path):
    meta = {}
    with open(path) as fh:
        for ln in fh:
            ln = ln.rstrip("\n")
            if "=" in ln:
                k, v = ln.split("=", 1)
                meta[k] = v
    return meta


def _bigger_sentence(s):
    c, w = s["bigger_cpu"], s["bigger_wall"]
    if w == "invalid":
        return ("%s이 더 크다 (CPU 로만 판정 — 외부 명령 CPU 가 자식 CPU 를 넘거나 외부 명령 구간이 "
                "exec 전체를 넘은 라운드가 %d/%d 라 시간 비교는 버렸다)"
                % (_SIDE[c], s["outside"], s["rounds"]))
    if c == w:
        return "%s이 더 크다 (CPU·시간 모두)" % _SIDE[c]
    return "CPU 로는 %s, 시간으로는 %s이 더 크다" % (_SIDE[c], _SIDE[w])


def mode_prtable(args):
    rounds_path, meta_path = args[0], args[1]
    meta = _read_meta(meta_path)
    out = []
    out.append("### gate exec 한 번의 적재 몫과 자식 프로세스 몫")
    out.append("")
    caller = meta.get("caller", "?")
    caller_text = {"stage": "스테이지 (다이제스트 경로 확인됨)",
                   "unverified": "스테이지 표지로 호출 (다이제스트 경로 미확인)"}.get(caller, caller)
    out.append("측정 대상: `plugins/cc-cmds/orchestrator/gate.sh` (%s줄, 커밋 %s) · bash %s · "
               "합성 원장 %s행 · 행위 `%s` · 호출자 %s, 세그먼트 %s"
               % (meta.get("target_lines", "?"), meta.get("target_commit", "?"),
                  meta.get("bash_version", "?"), meta.get("rows", "?"),
                  meta.get("action", "?"), caller_text, meta.get("stage_segment", "?")))
    out.append("")
    out.append("| 조건 | load1 | 라운드 | exec 전체 (시간 / CPU) | 적재 몫 (시간 / CPU) | "
               "자식 몫 (외부 명령 구간 / 자식 CPU 전체) | 그중 외부 명령 CPU · 개수 | "
               "나머지 (시간 / CPU) | 빈 bash 기동 (내역) | 큰 쪽 |")
    out.append("| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |")
    conds = []
    for c in meta.get("conditions", "").split(","):
        if c:
            conds.append(c)
    label = {"idle": "한가", "loaded": "고부하", "any": "그대로"}
    for c in conds:
        state = meta.get("%s_state" % c, "")
        rows = _read_rounds(rounds_path, c)
        if c == "idle" and (state == "unavailable" or not rows):
            out.append("| 한가 | 최저 %s | 0 | 한가 조건을 얻지 못함 | — | — | — | — | — | — |"
                       % meta.get("idle_load1_min", "?"))
            continue
        if not rows:
            out.append("| %s | — | 0 | 측정하지 못함 | — | — | — | — | — | — |" % label.get(c, c))
            continue
        s = _summary(rows)
        load1 = ("%.1f" % s["load1_min"] if s["load1_min"] == s["load1_max"]
                 else "%.1f–%.1f" % (s["load1_min"], s["load1_max"]))
        name = label.get(c, c)
        if c == "idle" and state == "disturbed":
            name = "한가 (측정 중 부하 상승: disturbed)"
        child_wall_pct = _pct(s["r_child_wall"]) if s["wall_valid"] else "시간 무효"
        rest_wall_pct = _pct(s["r_rest_wall"]) if s["wall_valid"] else "시간 무효"
        out.append(
            "| %s | %s | %d | %s / %s | %s / %s (%s / %s) | %s / %s (%s / %s) | "
            "%s · %d개 | %s / %s (%s / %s) | %s / %s | %s |"
            % (name, load1, s["rounds"],
               _sec(s["exec_wall"]), _sec(s["exec_cpu"]),
               _sec(s["load_wall"]), _sec(s["load_cpu"]),
               _pct(s["r_load_wall"]), _pct(s["r_load_cpu"]),
               _sec(s["ext_wall"]), _sec(s["child_cpu"]),
               child_wall_pct, _pct(s["r_child_cpu"]),
               _sec(s["ext_cpu"]), int(s["ext_count_min"]),
               _sec(s["rest_wall"]), _sec(s["rest_cpu"]),
               rest_wall_pct, _pct(s["r_rest_cpu"]),
               _sec(s["boot_wall"]), _sec(s["boot_cpu"]),
               _bigger_sentence(s)))
    out.append("")
    out.append("결론")
    out.append("")
    for c in conds:
        rows = _read_rounds(rounds_path, c)
        state = meta.get("%s_state" % c, "")
        if c == "idle" and (state == "unavailable" or not rows):
            out.append("- 한가: 한가 조건을 얻지 못했다 (관측한 load1 최저 %s, 코어 수 %s). "
                       "사람이 나중에 같은 계측기로 잰다: "
                       "`bash scripts/measure-gate-load.sh --condition idle --idle-wait 1800 --pr-section`"
                       % (meta.get("idle_load1_min", "?"), meta.get("ncpu", "?")))
            continue
        if not rows:
            continue
        s = _summary(rows)
        out.append("- %s: 적재 비율 시간 %s · CPU %s, 자식 프로세스 비율 시간 %s · CPU %s — %s."
                   % (label.get(c, c), _pct(s["r_load_wall"]), _pct(s["r_load_cpu"]),
                      _pct(s["r_child_wall"]) if s["wall_valid"] else "무효",
                      _pct(s["r_child_cpu"]), _bigger_sentence(s)))
    out.append("")
    out.append("읽는 법")
    out.append("")
    out.append("- 비율은 라운드마다 낸 값의 중앙값이다. 두 비율의 합은 1 이 아니며, 나머지(bash 가 "
               "실행 경로를 해석·실행하는 몫과 종료 꼬리)가 따로 있다.")
    out.append("- 열이 덮는 구간: exec 전체와 나머지는 프로세스 시작부터 끝까지, 적재 몫은 시작부터 "
               "`gate_main` 직전의 소스 전용 이음매까지다. 자식 CPU·외부 명령 CPU·구간·개수는 넷 모두 "
               "그 뒤부터 최상위 gate 프로세스가 `exit` 를 부르는 시점까지의 실행 경로만 덮는다 — "
               "적재 단계의 몫은 적재만 돈 실행의 값을 빼서 덜고, exec 의 EXIT 트랩(다이제스트 발행 등)이 "
               "띄운 자식은 넷 모두에서 빠져 나머지에 든다.")
    out.append("- 외부 명령 CPU 가 자식 CPU 를 넘거나 외부 명령 구간이 exec 전체를 넘은 라운드가 하나라도 "
               "있으면 시간 비율 칸을 「시간 무효」로 적고 큰 쪽은 CPU 로만 가린다.")
    out.append("- 자식 CPU 는 서브셸을 포함한 자식 전체다. 외부 명령 CPU 와 개수는 셸 함수 감싸기로 "
               "센 하한이다 — 절대 경로 호출과 `command <이름>` 은 세지 않는다 "
               "(gate.sh 와 소싱 파일의 절대 경로 호출 줄 %s개)." % meta.get("abs_path_calls", "?"))
    out.append("- 자식 몫의 시간은 외부 명령 구간의 합집합이다. 서브셸이 기다린 시간은 따로 잴 수 "
               "없어 미측정이다. 그 구간은 감싸기를 건 별도 실행에서 재므로 감싸기 비용만큼 "
               "부풀며, 그래서 나머지 시간이 음수로 나올 수 있다.")
    out.append("- 고부하는 합성 CPU 부하(스스로 끝나는 CPU 루프)이며, 실제 동시 런 부하"
               "(디스크·프로세스 생성 경합)와 같지 않다.")
    if meta.get("loaded_state") == "short":
        out.append("- 고부하 램프 끝 load1 이 %s 로 목표 100 에 미치지 못했다. 고부하 행의 값은 "
                   "그 load1 수준의 값이다." % meta.get("loaded_load1_ramp_end", "?"))
    print("\n".join(out))
    return 0


MODES = {
    "run": mode_run, "wrap": mode_wrap, "mark": mode_mark, "burn": mode_burn, "host": mode_host,
    "hooksum": mode_hooksum, "wrapsum": mode_wrapsum, "report": mode_report,
    "overall": mode_overall, "prtable": mode_prtable,
}


def main(argv):
    if len(argv) < 2 or argv[1] not in MODES:
        sys.stderr.write("usage: measure-gate-load.py {%s} ...\n" % "|".join(sorted(MODES)))
        return 2
    return MODES[argv[1]](argv[2:]) or 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
