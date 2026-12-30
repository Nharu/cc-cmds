#!/usr/bin/env bash
# Check the committed tree once before push, and stamp it when it passes.
#
# WHAT IS CHECKED IS THE COMMIT, NOT THE WORKING TREE. `run` clones the
# repository's own object store into a temporary directory (scripts/test-tree.sh
# does the cloning and the tree building), checks a commit out detached there
# and runs the repository-wide local checks in that copy: `make lint`, `make
# readme` followed by a README freshness diff, and `make check-cheap`, then the
# sections and goals it was given. An uncommitted edit in the working tree is
# neither checked nor pushed, so it can neither rescue nor sink the result;
# `run` only warns about it.
#
# WHICH COMMIT. CI tests the merge of the head into the base branch, not the
# head. In an unattended run (CC_PIPELINE_RUN_ID set) `run` therefore tests that
# merge, with the base read from the FETCH_HEAD a fetch in this worktree wrote
# in the last ten minutes; CHECK_PUSH_BASE names the base instead. When that
# FETCH_HEAD cannot give the base — it aged in the host queue's wait, or is
# missing — `run` fetches the base once more after admission and reads it
# again. Otherwise it tests the head, as it always did, and records `합침=안함`.
#
# THE STAMP IS KEYED ON THE TREE, NOT THE COMMIT. A commit that only rewrites
# the message keeps the tree, and the same tree has already passed. Stamps live
# under the common git directory, so every worktree of the repository sees the
# same ones, and nothing is committed. A merged run deletes the stamp of its key
# before it starts, so a tree that passed on an older base and fails on the new
# one is left with none. A head run never replaces a merged stamp.
#
# A PASS IS REUSED ONLY WHEN ITS INPUTS ARE PROVEN THE SAME. check-cheap and
# every goal of the job pool run in a checkout of their own and leave a record
# of the tracked files they read (scripts/test-reuse.sh); a later run whose
# tree gives those files the same contents, under the same doubles and tools,
# within 24 hours, skips the item and says so. An item that called git on its
# checkout read the whole tree and is reused only on the same tree, input
# commit and base, unless its only git calls were location queries
# (`git rev-parse --show-toplevel` and its kin) and reads of objects named by
# full 40-digit ids: that pass is reused across a new HEAD and a new base while
# each of those ids is present or absent as it was. Sections do the same per lane:
# a lane that passed records the files it read and the digest of the cut it
# ran, and a later run skips the sections of every record whose files and cut
# are unchanged, then cuts and runs only the rest. `items` runs the goals,
# the sections and check-cheap only for those records, and leaves every stamp
# alone. A release commit on top of a recorded pass does not void it: when
# the only files that differ are CHANGELOG.md, grown by an entry inserted on
# top, and plugin.json, changed in its version line alone, the record's input
# commit is an ancestor of HEAD and the base is the same, the pass is reused
# and its reuse line ends in `릴리스 차이` (scripts/test-reuse.sh states the
# rule in full). A commit that adds top-level release note fragments
# (`changelog.d/<name>.md`), alone or beside those two files, stands in the
# same relation; a fragment changed or removed, or a path added under
# changelog.d/archive/ or outside changelog.d/, runs the item again.
#
# THE GOALS ARE THE NAMED ONES PLUS THE ONES THE CHANGE REACHES. Before the
# items are checked, `run` and `items` take the change — the head against its
# merge-base with the base; in head mode, with refs/remotes/origin/<base
# branch>, else refs/heads/<base branch> — and ask scripts/rest-readers.sh,
# in the tested tree, which REST goals read a changed file. The goals that run
# are CHECK_PUSH_GOALS in the order given, then each derived goal not named,
# in `print-rest-goals` order. A line `check-push: 유도 목표 — …` says what was
# derived and a line `check-push: 유도 근거 없는 변경 파일 …` lists the changed
# files no goal reads; the stamp keeps `유도목표=` and `유도없음=`. A change of
# CHANGELOG.md or plugins/cc-cmds/.claude-plugin/plugin.json that has the shape
# of a release commit (scripts/test-reuse.sh's per-path check,
# tr_release_path_in) is left out of what rest-readers.sh reads, whatever else
# the change holds: a line `check-push: 릴리스 차이로 유도에서 뺀 변경 파일 …`
# names those paths and the stamp keeps them in `유도릴리스=`; a path the check
# cannot judge stays in. The changed-file count still counts every path. With
# neither base ref in head mode nothing is derived and the line and the stamp
# say 판정불가. A derivation that cannot be computed (a git or make step
# failed) ends 1 before any item runs, with `check-push: 유도 실패 — <step>`
# and no stamp.
#
# WHERE A RUN RUNS. `make check-push` sets CC_CHECK_PUSH_ROUTE=1, and a run with
# it decides its place before it checks anything. It first offers the run to
# scripts/check-push-remote.sh, which runs the same command on the same commit
# on a remote host this host declares and copies the stamp back: any exit code
# but 75 is the run's own and ends it here. With 75 (no remote, or the remote
# could not take or finish the run), or without that script, the run goes
# through the host queue itself, `bash plugins/cc-cmds/hostq/hostq.sh run
# --kind <무인|대화형> --weight <CHECK_PUSH_JOBS> -- bash scripts/check-push.sh
# run`, since `.cc-hostq` leaves `make check-push` out of the queue so that a
# run the remote takes waits for nothing; without that engine it runs at once.
# A run without CC_CHECK_PUSH_ROUTE=1, and items and verify, run where they
# are called.
#
# THE MACOS SECTIONS OF A RUN THE REMOTE TOOK. The remote is a Linux host, so
# scripts/check-push-remote.sh sends it the other sections and hands the named
# ones of `make print-darwin-gate-sections` to four verbs here, beside the
# remote run, with the commit it sent: the head may move while the parts run,
# so none of them reads it again. mac leaves them to the pull request's CI
# when, on the merge into a fresh base, all of this holds: the merge does not
# conflict, notify-macos-required is a required check, scripts/ci-paths.sh matches the
# change to the notify-macos rows and the tested tree's list holds every one of
# them. gate-required and scripts/gate-select.sh are not asked, because that
# workflow runs its sections whatever the gate workflow picks. Whatever is not
# so, or cannot be decided, runs them here: `hostq.sh run --kind <무인|대화형>
# --weight <the smaller of the jobs and the sections> -- bash
# scripts/check-push.sh mac-run`, or mac-run at once without that engine.
# mac-run runs those sections alone, with the reuse records, two to four at
# once, on the merge into a fresh base in an unattended run and on the commit
# itself in any other; its time budget starts when the queue lets it in.
# A section that fails goes into the result file before its `실패 확정` line is
# said, so a part cut while the others still run leaves it. mac-failed records a
# failure mac-run found, as accept does for its macOS part, after the remote
# run's records are back. mac-cut puts the end of a part that neither passed nor
# named a failure into the commit's cause record, where the remote run's pass
# would otherwise be the last word. An unattended mac-run keeps its attempt in
# <result file>.cause: mac-cut takes it from there, and mac-failed reads there
# which sections failed under load. The result file holds `몫=` (CI or 로컬),
# `사유=`, `절=`, `실패절=`, `베이스=`, `트리=`, `합침=`, `대역=`, `부하실패=` (the
# sections that passed after failures under load alone) and `커밋=`.
#
# Usage:
#   bash scripts/check-push.sh run         check in a clean clone, stamp on pass
#   bash scripts/check-push.sh items       run the goals, the sections and
#                                          check-cheap the same way to record
#                                          their passes; no stamp
#   bash scripts/check-push.sh verify      0 when HEAD's tree carries a stamp
#   bash scripts/check-push.sh cause       say what HEAD's unattended attempts
#                                          ended for; always 0
#   bash scripts/check-push.sh request [<original command>…]
#                                          fill the spot request in
#                                          CC_SPOT_REQUEST
#   bash scripts/check-push.sh accept      check the spot result in
#                                          CC_SPOT_RESULT and stamp on pass
#   bash scripts/check-push.sh mac         leave the macOS sections to CI or run
#                                          mac-run through the host queue
#   bash scripts/check-push.sh mac-run     run the macOS sections alone; no stamp
#   bash scripts/check-push.sh mac-failed  record what mac-run failed on
#   bash scripts/check-push.sh mac-cut     record that the macOS part did not
#                                          come to a result
#   bash scripts/check-push.sh --self-test
#
#   CHECK_PUSH_BASE         base commit to merge with (interactive use; an
#                           unattended verify refuses the stamp it leaves)
#   CHECK_PUSH_BASE_BRANCH  branch whose FETCH_HEAD line is the base (default
#                           master)
#   CHECK_PUSH_SECTIONS     test-gate section ids to run, comma-separated;
#                           whitespace and newlines are read as commas
#   CHECK_PUSH_GOALS        REST goals to run (`make -s print-rest-goals`),
#                           separated the same way
#   CHECK_PUSH_JOBS         how many of the section lanes and goal jobs run at
#                           once (default 4; 1 runs the sections in one
#                           test-gate call and the goals in one make, in turn,
#                           and neither is recorded nor reused)
#   CHECK_PUSH_REUSE        0 turns the reuse of recorded passes off: run
#                           neither judges nor records and stamps 재사용=꺼짐,
#                           items refuses with 2 (default 1)
#   CC_TEST_SLOTS          host-wide test slots the runs of this host share
#                           (scripts/test-slots.sh): every step and job waits
#                           for as many as its weight before it starts; a
#                           positive whole number is that many, auto is
#                           max(4, CPUs), and 0 turns them off. Unset or
#                           empty, an unattended run (CC_PIPELINE_RUN_ID set)
#                           takes the default in scripts/test-slots.sh and any
#                           other run is off. The stamp's 자리대기= is the
#                           seconds waited
#   CC_TEST_SLOTS_DIR       the slot store (default: cc-cmds/test-slots under
#                           ${XDG_STATE_HOME:-$HOME/.local/state})
#   CHECK_PUSH_BUDGET_SECS  the time budget in seconds, counted from the start:
#                           past it no serial step and no job starts, the
#                           running jobs are stopped and the run ends 미완
#                           (5). 0 turns it off; unset or empty, an
#                           unattended run takes 6600 and any other run is
#                           off. With CHECK_PUSH_JOBS 1 it reaches only the
#                           serial bundle
#   CHECK_PUSH_FAIL_FAST    1 stops the job pool at its first failure, 0 runs
#                           every job to its end. Unset or empty, an
#                           unattended run is 1 and any other run 0; items
#                           is always 0. An unattended run with 1 cuts no
#                           running job at the first failure, with a budget
#                           or without one: the running ones end and keep
#                           their pass records, the sections and goals the
#                           caller named still start, and only the derived
#                           goals wait for the verdict on the failure. The
#                           budget still cuts them all
#   CC_CHECK_PUSH_STOP_GRACE  seconds a stopped job gets between TERM and
#                           KILL (default 60)
#   CHECK_PUSH_SATURATION_PERMILLE  the saturation threshold in permille of
#                           load1 per core (default 1500); not a positive
#                           whole number is a usage error
#   CC_CHECK_PUSH_MAKE      the make for lint, readme and check-cheap (default
#                           make); the self-test swaps in doubles through it,
#                           as it does through CC_TEST_TREE_GATE,
#                           CC_TEST_TREE_SHARD, CC_TEST_TREE_MAKE,
#                           CC_TEST_TREE_GH, CC_CHECK_PUSH_LOAD_SAMPLE
#                           ("<load1> <ncpu>", read instead of sysctl) and
#                           CC_CHECK_PUSH_REQUIRED_CONTEXTS (the required
#                           checks, comma-separated, 없음 for none, 판정불가
#                           for a failed read, read instead of gh)
#   CC_CHECK_PUSH_ROUTE     1 lets run choose its place (see WHERE A RUN RUNS);
#                           the Makefile target sets it
#   CC_CHECK_PUSH_SPOT      1 marks a run on a spot instance: it runs where it is
#                           called, holds its time budget to 4500 seconds,
#                           measures no saturation and leaves
#                           .cc-check-push-spot/{stamp,report} in the worktree.
#                           request writes it into the request; request and
#                           accept themselves drop it
#   CC_CHECK_PUSH_REMOTE_CMD  the remote runner (default
#                           scripts/check-push-remote.sh) and
#   CC_CHECK_PUSH_HOSTQ     the queue engine (default
#                           plugins/cc-cmds/hostq/hostq.sh); the self-test
#                           swaps in doubles through both. An unattended run
#                           (CC_PIPELINE_RUN_ID set) ignores both, and
#                           CC_CHECK_PUSH_REMOTE_SSH, and says so
#   CC_CHECK_PUSH_MAC_SECTIONS  the macOS sections of mac, mac-run, mac-failed
#                           and mac-cut,
#   CC_CHECK_PUSH_MAC_RESULT  the file they answer in, and
#   CC_CHECK_PUSH_MAC_COMMIT  the commit they are for; all three are set by
#                           scripts/check-push-remote.sh and leave the
#                           environment once read
#   CC_CHECK_PUSH_MAC_REMOTE  1 when the remote part ended and its attempt is
#                           in this repository's cause record; set by the same
#                           script for mac-failed, and it leaves the
#                           environment once read
#   CC_CHECK_PUSH_KEPT_SECTIONS  the sections scripts/check-push-remote.sh kept
#                           back from the run it sent: that run does not count
#                           one that failed under load alone before as an 앞선
#                           실패, since the other part answers for it. It leaves
#                           the environment once read
#   CC_CHECK_PUSH_KEEP      0 turns the output keep below off
#   CC_CHECK_PUSH_KEEP_DIR  the keep directory (default: cc-cmds/check-push-out
#                           under ${XDG_STATE_HOME:-$HOME/.local/state})
#   CC_CHECK_PUSH_KEEP_ACTIVE  set by the keeper on the child it starts, so a
#                           check-push started under it keeps nothing
#
# AN UNATTENDED RUN KEEPS ITS OUTPUT FOR 30 DAYS. When CC_PIPELINE_RUN_ID is set
# and the verb is run, items or verify, the script starts itself again as a
# child and copies the child's stdout and stderr, byte for byte, both to where
# they would have gone and to one file <start UTC YYYYmmddTHHMMSSZ>-<pid>.log of
# the keep directory: a head block (`# cc-check-push-out v1`, 시작=, 런=,
# 스테이지= with - for an empty CC_PIPELINE_STAGE_ID, 동사=, 워크트리=,
# `# 출력`), the output,
# and a tail block (`# 끝`, 끝=, 종료코드=). A file without `# 끝` is a run whose
# keeper died first. The keeper ends with the child's exit code and changes no
# check, stamp or exit code. Each keep first deletes the directory's *.log
# files older than 43200 minutes. A keep that cannot start prints one line
# `check-push: 출력 보존 실패 — <reason>` and the check runs unkept.
#
# A RUN CUT BY ITS BUDGET IS TAKEN UP AGAIN, NOT STARTED OVER. An unattended
# merged run with its base from FETCH_HEAD keeps a record per head commit
# under the common git directory (cc-cmds-check-push-resume/<commit>): the
# base it tested, when the first attempt started, the attempt count and how
# often the budget cut each goal. The next attempt on the same head within six
# hours keeps that base when it is an ancestor of the base just fetched, so
# the passes the cut run recorded are reused, and stamps `base출처=이어감`
# with the fetched base in `fetch베이스=`. A record that names a failure pins no
# other base than the one just fetched, so a fix that landed there is tested. A
# goal the budget cut twice is left to the pull request's rest-tests when the
# lint workflow runs them for a path this head changed, judged by scripts/ci-paths.sh against the `lint` rows of
# the tested commit's scripts/ci-paths.tsv (`CI몫=` in the stamp). A stamp removes the
# record; a failure leaves it, with the items that failed in `실패항목=`. A failed
# item goes in before its `실패 확정` line is said and leaves only when it is
# judged 무관, so a run killed in between leaves it too.
#
# A FAILURE THE BASE HAS TOO DOES NOT END AN UNATTENDED RUN. With
# CHECK_PUSH_JOBS above 1, run judges each failed step and item where it fails:
# scripts/test-tree.sh base-verdict --unrelated, a child with a clone of its
# own, runs it on the base and compares what failed, and what the base does not
# give as well it runs once more on the tested tree. A lint, readme or
# check-cheap failure, or a failed derived goal, is 무관 when the base gives the
# same failure and the pull request's CI runs the same check. Everything else is
# 미확인: an item the caller named, a stale README.md, a check CI does not run
# for this change, and whatever could not be judged. A pass of the second run
# is reported and excuses nothing. Each judged item gets one line
# `check-push: 무관 판정 — <item>: <무관|미확인> · 베이스 <cell> · 재실행 <cell>
# · CI <돈다|안 돈다 (<reason>)>`. After 무관 alone the run goes on, starts the
# goals that waited and passes with exit 0, `무관실패=` in the stamp and a
# `check-push: 무관 실패 — …` line here and in verify. A failed step that is
# 미확인 ends the serial steps, and then only the named items run, once, before
# the run ends 1.
#
# A PASS AFTER A FAILURE OF THE SAME COMMIT SAYS SO. The items an earlier
# attempt on this head failed, kept in the record's `실패항목=`, go into the
# stamp's `앞선실패=`, and the pass and verify name them in a
# `check-push: 앞선 실패 — …` line: running the same commit again until it passes
# clears nothing by itself. An unattended run leaves out the items all of whose
# failures in its run id were 부하. An item that failed with 코드 in any run id
# stays, read from the cause record; one that carries no sign of load — no 부하
# line covers it, or an attempt without a cause record failed on it — stays for
# good in the record's `확정실패=`.
#
# THE VERDICT FILE. With CC_PIPELINE_RUN_DIR and CC_PIPELINE_SEGMENT set, a run
# that judged a failure leaves push-check/<segment>.md in the run directory:
# `커밋=<40 hex>`, `판정=<무관통과|멈춤>` and each 무관 판정 line as a list item.
# A pass without a failure removes it, and an unfinished run leaves it alone. A
# write that fails is a warning and changes nothing.
#
# A DERIVED GOAL IS LEFT TO CI FROM THE FIRST ATTEMPT when the run is
# unattended, it is a run/ goal that came in by derivation and
# CHECK_PUSH_GOALS does not name it, and the lint workflow runs the REST goals
# for this head (the same judgement), unless the change holds it here: its
# entry script changed; the tested tree's scripts/check-push-ci.tsv has a line
# for it and one of that line's direct targets or the list itself changed; or
# it is a suite of `make print-darwin-narrow-suites`, which the macOS workflow
# also runs, and scripts/ci-paths.sh does not match the change to the
# notify-macos rows. Whatever of this cannot be decided runs the goal here.
# Each goal left gets a `check-push: CI 몫 — <goal> (유도로만 들어왔고 …)` line
# and joins `CI몫=` in the stamp; each goal one of those three holds gets
# `check-push: 로컬 유도 — <goal> (<reason>)`; and a run ends them with
# `check-push: 유도 <n>개 — 위임 <m>개 · 로컬 <k>개`. To run one here, name it
# in CHECK_PUSH_GOALS. items leaves no derived goal to CI; only the saturation
# rule below reaches items.
#
# A SATURATED HOST LEAVES NAMED ITEMS TO CI. An unattended run and items
# measure the host once, after the items are checked: one `sysctl -n
# vm.loadavg hw.ncpu` call, load1 x 1000 rounded and divided by the cores,
# floored, as the orchestrator's fleet sample does. At or above
# CHECK_PUSH_SATURATION_PERMILLE it is saturated; a sample that cannot be read
# is not. Saturated, the base branch's required checks are read once
# (`gh api repos/<owner>/<repo>/rules/branches/<CHECK_PUSH_BASE_BRANCH>`, the
# slug from origin's URL), and a failed read leaves nothing to CI. A section
# CHECK_PUSH_SECTIONS names is left to the gate workflow when gate-required is
# required, scripts/ci-paths.sh matches the change to the gate rows and
# scripts/gate-select.sh picks the whole suite or the section; a section of
# `make print-darwin-gate-sections` also needs notify-macos-required and a
# notify-macos match. A run/ goal CHECK_PUSH_GOALS names is left to rest-tests
# when lint-required is required and CI runs the REST goals for this head.
# Both scripts judge the pair CI judges, the base and the merge of the head
# into it; a merge that conflicts starts no CI run and leaves nothing to CI.
# An item a pass record lets skip its run is reused first; anything undecided
# runs here, and lint, readme and check-cheap always do. Each left item gets a
# `check-push: CI 몫(포화) — <item> (<reason>)` line and leaves no record. run
# stamps `포화=<permille>/<threshold>` (or 판정불가) and `CI몫절=`, and a left
# goal joins `CI몫=`; verify names both and passes. items stamps nothing, so
# a later run judges its left items again. `CI몫절=` also takes the macOS
# sections mac left to CI, saturated or not.
#
# A FAILURE OF A SATURATED HOST IS COUNTED APART FROM ONE OF THE CODE. An
# unattended run appends what it saw of the host's load to
# cc-cmds-check-push-cause/<commit> under the common git directory, one
# tab-separated line a write:
#   개시 <run id> <epoch>
#   시도 <attempt> <run id> <start epoch> <pid>
#   샘플 <attempt> <epoch> <시작|진행> <permille|-> <state> <phase>
#   실패 <attempt> <epoch> <item> <start epoch> <permille|-> <state> <phase>
#   항목 <attempt> <item> <부하|코드> <reason>
#   끝   <attempt> <epoch> <exit code|잘림> <통과|부하|코드> <reason>
# The attempt is <start epoch>-<pid>; the 샘플 and 실패 lines are
# tt_load_sample's (scripts/test-tree.sh). At its end a run gives each failed
# item that is not 무관 a cause: 코드 for a lint or readme step, for a failure
# whose run held no 포화 sample, and for one whose second run on the tested tree
# failed without a 포화 sample either; 부하 otherwise. One 코드 item makes the
# attempt 코드. An attempt cut without a failure is 부하 when half of the pool's
# samples or more are 포화 or 자리부족. An attempt that left no 끝 line is settled
# by the same rules by the next reader, once its pid is gone or 7200 seconds
# have passed. A record not written for 7 days goes. Every run first puts a 개시
# line into a record that is already there, so a run that ends before its
# attempt opens — no base, no clone, no tested tree, a refused call — reads as
# 마지막=없음 and not as the attempt before it; the counts stay.
#
# cause settles the record of HEAD and says, always with exit code 0, the count
# of this run id; a run that does not pass says the same lines last:
#   check-push: 원인 셈 — 커밋=<sha> · 마지막=<부하|코드|통과|도는 중|없음> · 코드=<n>/<max> · 부하=<n>/<max> · 포화 샘플=<m>/<n>
#   check-push: 원인 — <item>: <부하|코드> · <reason>
# 코드 counts the attempts that ended unfinished with that cause, 부하 every
# attempt with that one; the macOS part of a run the remote took is an attempt
# of its own, so one command can add two. The cause-finding command a failed
# merged run offers is left out when the cause is 부하. An item all of whose failures in this run id
# were 부하, that no run id failed with 코드 and that the attempt record's
# `확정실패=` does not name, is no 앞선 실패: it does not unpin the base, and
# once it passes it goes into the stamp's `부하실패=` and a
# `check-push: 부하 실패 뒤 통과 — …` line.
#
# A CHECK ON A SPOT INSTANCE. plugins/cc-cmds/hostq/spot.sh can send a check-push
# to an instance; request and accept are the two commands the repository's block
# of ${XDG_CONFIG_HOME:-$HOME/.config}/cc-cmds/spot-repos.conf names for it:
#   macos = *check-push.sh accept*
#   request = bash scripts/check-push.sh request
#   import = bash scripts/check-push.sh accept
#   env = CHECK_PUSH_*
# Without the env line request sends nothing: the front end drops a leading
# assignment it may not send, and a command short of one tests something else.
# request reads the CHECK_PUSH_ values from the environment, the leading
# assignments and the make command line, takes the base from FETCH_HEAD without
# fetching, works out what the check has to run, and writes it into the request.
# It sends no named base and no option it cannot read. The instance runs `run`
# with CC_CHECK_PUSH_SPOT=1 and leaves its stamp and a report, and accept checks
# both against what it works out again here. The items that only mean something
# on macOS (make print-darwin-gate-sections, make print-darwin-narrow-suites,
# plugins/cc-cmds/orchestrator/test-run.sh) run once more here before the stamp.
# A failure on the instance is recorded here as a run's own failure is.
#
# WHERE A STAMP WAS EARNED. `장소=` is 맥 for a stamp run wrote and 스팟 for one
# accept wrote; `기계=` is `uname -sm` of the machine the tests ran on; a 스팟
# stamp also has `실행id=`, `요청해시=`, `이미지=`, `도구=` (each 없음 otherwise)
# and `맥몫=`, the items run here. verify prints the place, refuses a 맥 stamp of
# another kind of machine and a 스팟 stamp short of one of those four, and takes
# a stamp without `장소=` and one the remote host sent back (`원격=있음`). A
# remote stamp whose macOS sections ran here has them in `맥몫=`, with the base,
# tree and merge outcome they ran on in `맥몫베이스=`, `맥몫트리=` and `맥몫합침=`.
#
# WHAT FAILED LAST STARTS FIRST. run and items keep the sections and goals that
# failed in cc-cmds-last-failed.tsv under this worktree's own git directory,
# and the next run's job pool starts those first (scripts/test-tree.sh).
#
# Exit codes: 0 passed / stamped (failures judged 무관 included), 1 a check
# failed or no stamp, 2 usage, a
# base that is not a commit, or an unattended run whose head changed
# plugins/cc-cmds/orchestrator/gate.sh against its merge-base with the base
# while CHECK_PUSH_SECTIONS is empty (refused before the clone, so the tree is
# left without a stamp), 4 no fresh base in FETCH_HEAD, 5 unfinished: the
# budget ran out before every item ended, and the `판정 — 미완` line names
# what ended and what is left (a failure wins over it). items ends the same
# way, except that it never refuses for gate.sh and ends 2 when
# CHECK_PUSH_REUSE is 0, or when CHECK_PUSH_GOALS or CHECK_PUSH_SECTIONS is
# given with CHECK_PUSH_JOBS 1. request ends 0 with the request filled, 3 with
# nothing a Linux instance can test, 4 with no fresh base and 2 for anything
# else it does not send; accept ends 0 stamped, 1 when a test failed on the
# instance or here, and 3 when the result shows neither. mac ends 0 when CI takes
# the sections and otherwise as mac-run does: 0 passed, 1 failed, 4 no fresh
# base, 5 unfinished; mac-failed always ends 1, and mac-cut 0 unless it could
# not write.

set -uo pipefail

# shellcheck source=scripts/test-tree.sh
. "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/test-tree.sh"
TT_PREFIX="check-push"
TT_SECVAR="CHECK_PUSH_SECTIONS"
TT_GOALVAR="CHECK_PUSH_GOALS"
CP_TMP_STAMP=""
CP_GATE_PATH="plugins/cc-cmds/orchestrator/gate.sh"
# The derivation runs this script's sibling, not the tested tree's copy, so a
# tree that lacks the script or carries an older one derives the same way.
CP_READERS="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/rest-readers.sh"
# The judge of the failures the base has too, and what it said in this run.
CP_TEST_TREE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/test-tree.sh"
CP_UR_LINES=""
CP_UR_STOP=""
CP_VERDICT=""
# Read once here: the children never see it, because tt_scrubbed drops every
# CHECK_PUSH_* variable.
CP_JOBS="${CHECK_PUSH_JOBS:-4}"
CP_REUSE="${CHECK_PUSH_REUSE:-1}"
CP_BUDGET="${CHECK_PUSH_BUDGET_SECS:-}"
CP_FAIL_FAST="${CHECK_PUSH_FAIL_FAST:-}"
CP_SAT_THR="${CHECK_PUSH_SATURATION_PERMILLE:-1500}"
CP_RESUME_DIR="cc-cmds-check-push-resume"
CP_CI_LIST="scripts/check-push-ci.tsv"
CP_LAST_FAILED="cc-cmds-last-failed.tsv"
# The names this script reads as CHECK_PUSH_<name>. Then a run on a spot
# instance: the directory of the worktree it leaves its stamp and its report in,
# and the seconds its time budget is held to, 300 under the 4800 the instance
# gives the command.
CP_NAMES="BASE BASE_BRANCH SECTIONS GOALS JOBS REUSE BUDGET_SECS FAIL_FAST SATURATION_PERMILLE"
CP_SPOT_DIR=".cc-check-push-spot"
CP_SPOT_BUDGET=4500
# The cause record: its directory, how many unfinished attempts with the cause
# 코드 and how many attempts with the cause 부하 one commit gets in a run, and
# the age in seconds past which an attempt without its 끝 line is over whatever
# its pid says. Then this run's own attempt: its record, its id (empty when it
# keeps none), the items judged 무관 so far and the cause it ended with.
CP_CAUSE_DIR="cc-cmds-check-push-cause"
CP_CAUSE_CODE_MAX=3
CP_CAUSE_LOAD_MAX=5
CP_CAUSE_OVER=7200
CP_CAUSE_F=""
CP_CAUSE_ID=""
CP_CAUSE_UR=""
CP_CAUSE=""

# What a run asks once and every goal's judgement reads: whether CI runs the
# REST goals (CP_LINT_RC, CP_LINT_WHY), whether it runs the macOS workflow
# (CP_MAC_RC) and the suites that workflow also runs (CP_NARROW_RC, CP_NARROW).
# An empty code means not asked yet. The functions that fill them are called
# in the run's own shell, never in a command substitution, which would lose
# the answer.
check_push_judge_reset() {
  CP_LINT_RC=""
  CP_LINT_WHY=""
  CP_LJOB_RC=""
  CP_LJOB_WHY=""
  CP_MAC_RC=""
  CP_NARROW_RC=""
  CP_NARROW=""
  CP_SJ_DONE=""
}
check_push_judge_reset

check_push_usage() {
  printf 'check-push: 사용법 — run / items / verify / cause / request [원래 명령] / accept / mac / mac-run / mac-failed / mac-cut / --self-test 중 하나\n' >&2
  exit 2
}

# The output keeper. An unattended run, items or verify (CC_PIPELINE_RUN_ID set,
# CC_CHECK_PUSH_KEEP not 0, CC_CHECK_PUSH_KEEP_ACTIVE empty) starts this script
# again as a child with CC_CHECK_PUSH_KEEP_ACTIVE=1, passes the child's stdout
# and stderr on unchanged and appends both to one file of the keep directory,
# between a head block and a tail block that carries the child's exit code,
# then ends with that code. Anything else returns at once. A keep that cannot
# start prints one `check-push: 출력 보존 실패 — <reason>` line and returns,
# so the check runs as it would without it.
check_push_keep_fail() {
  printf 'check-push: 출력 보존 실패 — %s\n' "$1" >&2
}

check_push_keep() {
  local verb="$1" dir stamp start iso file fd fo fe t1 t2 cpid rc r2
  [ -n "${CC_PIPELINE_RUN_ID:-}" ] || return 0
  [ "${CC_CHECK_PUSH_KEEP:-}" != "0" ] || return 0
  [ -z "${CC_CHECK_PUSH_KEEP_ACTIVE:-}" ] || return 0
  case "$verb" in run|items|verify) ;; *) return 0 ;; esac
  dir="${CC_CHECK_PUSH_KEEP_DIR:-${XDG_STATE_HOME:-$HOME/.local/state}/cc-cmds/check-push-out}"
  if ! mkdir -p "$dir" 2>/dev/null || [ ! -d "$dir" ]; then
    check_push_keep_fail "디렉터리를 만들 수 없음 $dir"
    return 0
  fi
  find "$dir" -maxdepth 1 -type f -name '*.log' -mmin +43200 -exec rm -f {} + 2>/dev/null
  stamp=$(date -u '+%Y%m%dT%H%M%SZ %Y-%m-%dT%H:%M:%SZ')
  start="${stamp%% *}"
  iso="${stamp#* }"
  file="$dir/$start-$$.log"
  fd=$(mktemp -d "${TMPDIR:-/tmp}/cc-check-push.keep.XXXXXX" 2>/dev/null) || fd=""
  fo="$fd/out"
  fe="$fd/err"
  if [ -z "$fd" ] || ! mkfifo "$fo" "$fe" 2>/dev/null; then
    [ -z "$fd" ] || rm -rf "$fd"
    check_push_keep_fail "임시 FIFO 를 만들 수 없음"
    return 0
  fi
  if ! printf '# cc-check-push-out v1\n시작=%s\n런=%s\n스테이지=%s\n동사=%s\n워크트리=%s\n# 출력\n' \
      "$iso" "$CC_PIPELINE_RUN_ID" "${CC_PIPELINE_STAGE_ID:-"-"}" "$verb" "$(pwd -P)" > "$file" 2>/dev/null; then
    rm -rf "$fd"
    check_push_keep_fail "파일을 쓸 수 없음 $file"
    return 0
  fi
  # Only the copiers ignore the signals, so a child that is still writing while
  # it cleans up after one is not killed by a broken pipe.
  ( trap '' INT TERM HUP; exec tee -a "$file" ) < "$fo" &
  t1=$!
  ( trap '' INT TERM HUP; exec tee -a "$file" ) < "$fe" >&2 &
  t2=$!
  # A handler, not an ignore, so the child does not inherit an ignored signal;
  # a signal to the group or the tree reaches the child itself.
  trap ':' INT TERM HUP
  CC_CHECK_PUSH_KEEP_ACTIVE=1 bash "$0" "$verb" > "$fo" 2> "$fe" <&0 &
  cpid=$!
  while :; do
    wait "$cpid"
    rc=$?
    if [ "$rc" -gt 128 ]; then
      if kill -0 "$cpid" 2>/dev/null; then continue; fi
      wait "$cpid" 2>/dev/null
      r2=$?
      [ "$r2" = 127 ] || rc="$r2"
    fi
    break
  done
  while kill -0 "$t1" 2>/dev/null || kill -0 "$t2" 2>/dev/null; do
    wait "$t1" "$t2" 2>/dev/null
  done
  rm -rf "$fd"
  [ -z "$(tail -c 1 "$file" 2>/dev/null)" ] || printf '\n' >> "$file"
  printf '# 끝\n끝=%s\n종료코드=%s\n' "$(date -u '+%Y-%m-%dT%H:%M:%SZ')" "$rc" >> "$file" 2>/dev/null
  exit "$rc"
}

# The common git directory as an absolute path, read from the current directory.
check_push_common_dir() {
  local d
  d=$(git rev-parse --git-common-dir 2>/dev/null) || return 1
  (cd "$d" && pwd)
}

# The field <name> of a stamp file, or nothing.
check_push_field() {
  local line
  while IFS= read -r line; do
    case "$line" in "$2="*) printf '%s' "${line#"$2="}"; return 0 ;; esac
  done < "$1"
  return 0
}

# Splits an item step into CP_FAILED_SECTIONS and CP_FAILED_GOALS, the way
# tt_failed_parts does for the repro command.
check_push_failed_parts() {
  tt_failed_parts "$1"
  CP_FAILED_SECTIONS="$TT_STEP_SECTIONS"
  CP_FAILED_GOALS="$TT_STEP_GOALS"
}

# The item step that names <sections> and <goals>, whichever are not empty.
check_push_items_step() {
  local s="${1:+절=$1}"
  printf '%s' "$s${2:+${s:+ }목표=$2}"
}

# The command that runs only the failed step on the head, in the worktree.
check_push_rerun_line() {
  local what=""
  case "$1" in
    절=*|목표=*)
      check_push_failed_parts "$1"
      [ -z "$CP_FAILED_SECTIONS" ] || what="bash scripts/test-gate.sh --sections $CP_FAILED_SECTIONS"
      [ -z "$CP_FAILED_GOALS" ] || what="${what:+$what && }make --no-print-directory $(printf '%s' "$CP_FAILED_GOALS" | tr ',' ' ')"
      ;;
    readme) what="make readme && git diff --exit-code -- README.md" ;;
    *) what="make $1" ;;
  esac
  printf 'check-push: head 만 다시 돌리기 (워크트리에서) — %s%s\n' "$what" "${2:+ $2}"
}

# The head rerun line after a merged failure. An item step keeps only what the
# head's own lists name: an id only the base has would send the head's
# test-gate into a full run.
check_push_merged_rerun_line() {
  local stage="$1" commit="$2" rc secs="" goals=""
  case "$stage" in
    절=*|목표=*)
      check_push_failed_parts "$stage"
      secs="$CP_FAILED_SECTIONS"
      goals="$CP_FAILED_GOALS"
      ;;
    *) check_push_rerun_line "$stage"; return 0 ;;
  esac
  if ! tt_checkout "$commit"; then
    printf 'check-push: head 만 다시 돌리기 — head 를 꺼낼 수 없어 항목 명령을 찍지 않는다\n'
    return 0
  fi
  tt_tree_filter "$secs" "$goals"
  rc=$?
  if [ "$rc" = 1 ]; then
    printf 'check-push: head 만 다시 돌리기 — head 트리에서 항목을 나열할 수 없어 항목 명령을 찍지 않는다\n'
    return 0
  fi
  if [ "$rc" = 6 ]; then
    printf 'check-push: head 만 다시 돌리기 — head 에 남는 항목이 없어 항목 명령을 찍지 않는다 (헤드에 없는 항목=%s)\n' "$(tt_or_none "$TT_DROPPED")"
    return 0
  fi
  check_push_rerun_line "$(check_push_items_step "$TT_KEEP_SECTIONS" "$TT_KEEP_GOALS")" "헤드에 없는 항목=$(tt_or_none "$TT_DROPPED")"
}

# 0 when <head> leaves gate.sh as it was at its merge-base with <base>; 1 when
# it changed it or when either git step fails.
check_push_gate_unchanged() {
  local mb changed
  mb=$(git merge-base "$1" "$2" 2>/dev/null) || return 1
  changed=$(git diff --name-only "$mb" "$2" -- "$CP_GATE_PATH" 2>/dev/null) || return 1
  [ -z "$changed" ]
}

# The derivation step. Writes the changed paths of <head> (against <base> in
# merge mode, against the base branch in head mode) to a file in TT_DIR, asks
# rest-readers.sh which goals of the tested tree read them, and sets
# CP_DERIVED (the derived goals comma-joined, or 판정불가), CP_UNREAD (the
# changed paths no goal reads, space-joined), CP_UNREAD_N, CP_CHANGED_N (every
# changed path), CP_RELEASE (the changed paths left out of the derivation as
# release-shaped, space-joined, in the order of the change) and CP_RELEASE_N.
# CP_CHANGED_LIST is every changed path, one per line, set only when the
# derivation ran to its end and empty otherwise. Returns 0, or 1
# with CP_DERIVE_STAGE naming the step that failed.
check_push_derive() {
  local mode="$1" base="$2" head="$3" br ref="" mb list input rel gdir p out err k v
  CP_DERIVED=""
  CP_UNREAD=""
  CP_UNREAD_N=0
  CP_CHANGED_N=0
  CP_CHANGED_LIST=""
  CP_RELEASE=""
  CP_RELEASE_N=0
  CP_DERIVE_STAGE=""
  CP_DERIVE_WHY=""
  if [ "$mode" = head ]; then
    br="${CHECK_PUSH_BASE_BRANCH:-master}"
    if git rev-parse --verify --quiet "refs/remotes/origin/$br^{commit}" > /dev/null; then
      ref="refs/remotes/origin/$br"
    elif git rev-parse --verify --quiet "refs/heads/$br^{commit}" > /dev/null; then
      ref="refs/heads/$br"
    else
      CP_DERIVED="판정불가"
      CP_DERIVE_WHY="베이스 브랜치 $br 의 refs/remotes/origin/$br 도 refs/heads/$br 도 없다"
      return 0
    fi
    base=$(git rev-parse --verify --quiet "$ref^{commit}") || { CP_DERIVE_STAGE="git rev-parse $ref"; return 1; }
  fi
  mb=$(git merge-base "$base" "$head" 2>/dev/null) || { CP_DERIVE_STAGE="git merge-base $base $head"; return 1; }
  list="$TT_DIR/derive-changed"
  out="$TT_DIR/derive-out"
  err="$TT_DIR/derive-err"
  git -c core.quotePath=false diff --name-only --no-renames "$mb" "$head" > "$list" 2>/dev/null || { CP_DERIVE_STAGE="git diff $mb $head"; return 1; }
  CP_CHANGED_N=$(grep -c . "$list")
  # A release-shaped change of a release path is not derivation input; with no
  # readable common git directory nothing is left out.
  input="$TT_DIR/derive-input"
  rel="$TT_DIR/derive-release"
  : > "$rel"
  if gdir=$(check_push_common_dir); then
    tr_release_paths "$gdir" "$mb" "$head" > "$rel"
  fi
  : > "$input"
  while IFS= read -r p; do
    if [ -n "$p" ] && grep -Fxq -- "$p" "$rel"; then
      CP_RELEASE="${CP_RELEASE:+$CP_RELEASE }$p"
      CP_RELEASE_N=$((CP_RELEASE_N + 1))
    else
      printf '%s\n' "$p" >> "$input"
    fi
  done < "$list"
  if ! tt_scrubbed bash "$CP_READERS" derive --tree "$TT_WORK" --changed "$input" --make "${CC_TEST_TREE_MAKE:-make}" > "$out" 2> "$err" < /dev/null; then
    CP_DERIVE_STAGE=$(sed -n 's/^rest-readers: 유도 실패 — //p' "$err" | tail -n 1)
    [ -n "$CP_DERIVE_STAGE" ] || CP_DERIVE_STAGE="rest-readers.sh"
    cat "$err" >&2
    return 1
  fi
  while IFS=$'\t' read -r k v; do
    case "$k" in
      유도) CP_DERIVED="${CP_DERIVED:+$CP_DERIVED,}$v" ;;
      근거없음) CP_UNREAD="${CP_UNREAD:+$CP_UNREAD }$v"; CP_UNREAD_N=$((CP_UNREAD_N + 1)) ;;
    esac
  done < "$out"
  CP_CHANGED_LIST=$(cat "$list")
  return 0
}

# <named> followed by every goal of <derived> it does not name, comma-joined.
check_push_union() {
  local all="$1" g
  for g in $(printf '%s' "$2" | tr ',' ' '); do
    case ",$all," in *",$g,"*) ;; *) all="${all:+$all,}$g" ;; esac
  done
  printf '%s' "$all"
}

# The comma list <list> without the items of <gone>.
check_push_minus() {
  local all="" g
  for g in $(printf '%s' "$1" | tr ',' ' '); do
    case ",$2," in *",$g,"*) ;; *) all="${all:+$all,}$g" ;; esac
  done
  printf '%s' "$all"
}

# The sections this run took from lane records, comma-joined; 없음 when none;
# 꺼짐 when a switch kept lanes from being judged at all (CHECK_PUSH_REUSE=0,
# or CHECK_PUSH_JOBS=1, which runs every section in one test-gate call).
check_push_reused_sections() {
  if [ "$CP_REUSE" = 0 ] || [ "${TT_JOBS:-1}" = 1 ]; then
    printf '꺼짐'
  else
    tt_or_none "$TT_REUSED_SECTIONS"
  fi
}

# Writes the resume record $1 — head $2, base $3, first start $4, attempt $5,
# cut goals $6, the items earlier attempts of this head failed on $7, and those
# of them a load failure can never excuse $8 — through a temporary file, and
# drops the records of the same directory older than 24 hours.
check_push_resume_write() {
  local f="$1" d tmp
  d="${f%/*}"
  mkdir -p "$d" || return 1
  find "$d" -type f -mmin +1440 -exec rm -f {} + 2>/dev/null
  tmp=$(mktemp "$d/.resume.XXXXXX") || return 1
  if ! printf 'v=1\ncommit=%s\nbase=%s\n처음=%s\n시도=%s\n잘린목표=%s\n실패항목=%s\n확정실패=%s\n' "$2" "$3" "$4" "$5" "$6" "$7" "${8:-}" > "$tmp" \
    || ! mv -f "$tmp" "$f"; then
    rm -f "$tmp"
    return 1
  fi
  return 0
}

# Puts the items $1 among the ones this attempt failed (pend) and writes the
# record again. With no item it only writes it. This and check_push_excused
# work on the variables of the check_push_run that called them, at times
# through the job pool. Only run keeps failures: items adds none. An attempt
# with no cause record of its own gives no sign of load, so its failures go
# into conf as well.
check_push_failed_note() {
  [ "$verb" = run ] || return 0
  pend=$(check_push_union "$pend" "${1:-}")
  [ -n "$CP_CAUSE_ID" ] || conf=$(check_push_union "$conf" "${1:-}")
  [ -n "$rs" ] || return 0
  check_push_resume_write "$rs" "$commit" "$base" "$rs_first" "$tries" "$cutl" "$(check_push_union "$prior" "$loadp,$pend")" "$conf" \
    || printf 'check-push: 경고 — 시도 기록 %s 에 실패한 항목을 적지 못했다\n' "$rs" >&2
  return 0
}

# Takes the items $1, just judged 무관, into ur and out of the failures this
# attempt and the ones before it left in the record.
check_push_excused() {
  ur=$(check_push_union "$ur" "$1")
  pend=$(check_push_minus "$pend" "$1")
  prior=$(check_push_minus "$prior" "$1")
  loadp=$(check_push_minus "$loadp" "$1")
  conf=$(check_push_minus "$conf" "$1")
  CP_CAUSE_UR="$ur"
  check_push_failed_note
}

# THE CAUSE OF ATTEMPT $2 in the cause record $1, which ended with $3 (an exit
# code, or 잘림): prints its 항목 lines and its 끝 line, dated $6. $4 says which
# failures count: `제외` all but the items of the comma list $5, `한정` only
# those items. A failure's span is the last sample before it started, the pool's
# samples until it was known and the one taken then, all of the same phase.
check_push_cause_judge() {
  CP_A_ID="$2" CP_A_END="$3" CP_A_HOW="$4" CP_A_LIST=",$5," CP_A_NOW="$6" LC_ALL=C awk -F '\t' '
    function hot(i,   k, before) {
      if (fs[i] == "포화") return 1
      before = 0
      for (k = 1; k <= ns; k++) {
        if (sp[k] != fp[i]) continue
        if (se[k] <= ft[i]) before = k
        else if (sk[k] == "진행" && se[k] <= fe[i] && ss[k] == "포화") return 1
      }
      return before && ss[before] == "포화"
    }
    BEGIN {
      id = ENVIRON["CP_A_ID"]; end = ENVIRON["CP_A_END"]; how = ENVIRON["CP_A_HOW"]
      list = ENVIRON["CP_A_LIST"]; now = ENVIRON["CP_A_NOW"]
    }
    $2 != id { next }
    $1 == "샘플" && $7 != "베이스" {
      ns++; se[ns] = $3 + 0; sk[ns] = $4; ss[ns] = $6; sp[ns] = $7
      if ($7 == "본실행" && $4 == "진행") { np++; if ($6 == "포화" || $6 == "자리부족") nh++ }
      if ($7 == "본실행" && $4 == "시작") last = $6
    }
    $1 == "실패" && $8 != "베이스" {
      nf++; fe[nf] = $3 + 0; fi[nf] = $4; ft[nf] = $5 + 0; fs[nf] = $7; fp[nf] = $8
      if ($8 == "본실행" && !($4 in seen)) { seen[$4] = 1; item[++ni] = $4 }
    }
    END {
      if (end == "0") { printf "끝\t%s\t%s\t0\t통과\t검사를 통과했다\n", id, now; exit }
      for (n = 1; n <= ni; n++) {
        it = item[n]
        named = index(list, "," it ",") > 0
        if (how == "한정" ? !named : named) continue
        cold = 0; again = 0; coldagain = 0
        for (i = 1; i <= nf; i++) {
          if (fi[i] != it) continue
          if (fp[i] == "본실행") { if (!hot(i)) cold = 1 }
          else { again = 1; if (!hot(i)) coldagain = 1 }
        }
        cause = "코드"
        if (it == "lint" || it == "readme") why = "이 단계의 실패는 부하로 보지 않는다"
        else if (cold) why = "실패한 실행 중 포화 샘플이 없다"
        else if (coldagain) why = "재실행도 실패했고 재실행 중 포화 샘플이 없다"
        else {
          cause = "부하"
          why = again ? "실패한 실행과 실패한 재실행이 모두 포화 중이었다" : "실패한 실행이 포화 중이었다"
        }
        printf "항목\t%s\t%s\t%s\t%s\n", id, it, cause, why
        counted++
        if (cause == "코드" && code == "") code = it
      }
      if (counted) {
        cause = code == "" ? "부하" : "코드"
        why = code == "" ? "실패한 항목이 모두 부하다" : "코드 원인 항목이 있다 — " code
      } else if (end != "5" && end != "잘림") {
        cause = "코드"; why = "항목 기록이 없는 실패다"
      } else if (np > 0) {
        cause = 2 * nh >= np ? "부하" : "코드"
        why = "끝나지 않았다 — 진행 샘플 " np "개 중 포화·자리부족 " nh + 0 "개"
      } else {
        cause = last == "포화" ? "부하" : "코드"
        why = "끝나지 않았다 — 진행 샘플이 없고 마지막 시작 샘플은 " (last == "" ? "없음" : last)
      }
      printf "끝\t%s\t%s\t%s\t%s\t%s\n", id, now, end, cause, why
    }' "$1" 2>/dev/null
}

# Judges attempt $2 of record $1 (the arguments of check_push_cause_judge but
# the date) and appends the lines, each with one write. Sets CP_CAUSE.
check_push_cause_end() {
  local out ln tab=$'\t'
  CP_CAUSE=""
  out=$(check_push_cause_judge "$1" "$2" "$3" "$4" "$5" "$(date +%s)")
  while IFS= read -r ln; do
    [ -n "$ln" ] || continue
    printf '%s\n' "$ln" >> "$1" 2>/dev/null
    case "$ln" in 끝*) ln="${ln%"$tab"*}"; CP_CAUSE="${ln##*"$tab"}" ;; esac
  done <<EOF
$out
EOF
}

# Settles the attempts of record $1 that left no 끝 line and run no more: their
# pid is gone, or they started over CP_CAUSE_OVER seconds ago. A failure judged
# 무관 left the resume record $2 of commit $3, so only the items that record
# still names count; without one they all do.
check_push_cause_settle() {
  local f="$1" id at pid how="제외" list="" now open
  [ -f "$f" ] || return 0
  open=$(LC_ALL=C awk -F '\t' '
    $1 == "시도" && !($2 in at) { at[$2] = $4; pid[$2] = $5; id[++n] = $2 }
    $1 == "끝" { over[$2] = 1 }
    END { for (i = 1; i <= n; i++) if (!(id[i] in over)) printf "%s\t%s\t%s\n", id[i], at[id[i]], pid[id[i]] }' "$f" 2>/dev/null)
  [ -n "$open" ] || return 0
  if [ -f "$2" ] && [ "$(check_push_field "$2" commit)" = "$3" ]; then
    how="한정"
    list=$(check_push_field "$2" 실패항목)
  fi
  now=$(date +%s)
  while IFS=$'\t' read -r id at pid; do
    [ -n "$id" ] || continue
    case "$at$pid" in ''|*[!0-9]*) at=0; pid=0 ;; esac
    if [ "$pid" != 0 ] && [ $((now - at)) -le "$CP_CAUSE_OVER" ] && kill -0 "$pid" 2>/dev/null; then continue; fi
    check_push_cause_end "$f" "$id" 잘림 "$how" "$list"
  done <<EOF
$open
EOF
  CP_CAUSE=""
}

# Names the cause record of HEAD for an unattended run started at $1, drops the
# records not written for 7 days and marks the run's start in the one there is.
# It runs before anything that can end the run, so what ends it before
# check_push_cause_begin is not read as the attempt before it.
check_push_cause_mark() {
  local commit gdir
  [ -n "${CC_PIPELINE_RUN_ID:-}" ] || return 0
  commit=$(git rev-parse --verify --quiet HEAD) && gdir=$(check_push_common_dir) || return 0
  CP_CAUSE_F="$gdir/$CP_CAUSE_DIR/$commit"
  [ ! -d "${CP_CAUSE_F%/*}" ] || find "${CP_CAUSE_F%/*}" -type f -mmin +10080 -exec rm -f {} + 2>/dev/null
  [ -f "$CP_CAUSE_F" ] || return 0
  printf '개시\t%s\t%s\n' "$CC_PIPELINE_RUN_ID" "$1" 2>/dev/null >> "$CP_CAUSE_F" \
    || printf 'check-push: 경고 — 원인 기록 %s 에 개시 줄을 쓰지 못했다. 이번 실행이 검사 전에 끝나면 cause 는 앞 시도의 원인을 답한다\n' "$CP_CAUSE_F" >&2
  return 0
}

# Opens this run's attempt, started at $1, in the record and gives tt_load_sample
# its two names. A record that cannot be written leaves the run without one.
check_push_cause_begin() {
  local id="$1-$$"
  [ -n "$CP_CAUSE_F" ] || return 0
  if ! mkdir -p "${CP_CAUSE_F%/*}" 2>/dev/null \
    || ! printf '시도\t%s\t%s\t%s\t%s\n' "$id" "$CC_PIPELINE_RUN_ID" "$1" "$$" 2>/dev/null >> "$CP_CAUSE_F"; then
    printf 'check-push: 경고 — 원인 기록 %s 를 쓰지 못했다. 이번 시도는 부하와 코드를 가르지 않는다\n' "$CP_CAUSE_F" >&2
    CP_CAUSE_F=""
    return 0
  fi
  CP_CAUSE_ID="$id"
  TT_LOAD_LOG="$CP_CAUSE_F"
  TT_LOAD_ATTEMPT="$id"
  export TT_LOAD_LOG TT_LOAD_ATTEMPT
}

# Ends this run's attempt with exit code $1, once; a signal's code is 잘림.
check_push_cause_close() {
  local end="$1"
  [ -n "$CP_CAUSE_ID" ] && [ -z "$CP_CAUSE" ] || return 0
  [ "$end" -lt 128 ] || end="잘림"
  check_push_cause_end "$CP_CAUSE_F" "$CP_CAUSE_ID" "$end" 제외 "$CP_CAUSE_UR"
}

# The count of run id $3 in the record $1 of commit $2, then the last attempt's
# causes. Reading none of it leaves 없음 and zeros; a 개시 line of this run id
# with no 시도 line of it after leaves 없음 and the counts.
check_push_cause_lines() {
  local f="$1"
  [ -n "$f" ] && [ -f "$f" ] || f=/dev/null
  CP_A_COMMIT="$2" CP_A_RUN="$3" LC_ALL=C awk -F '\t' -v cmax="$CP_CAUSE_CODE_MAX" -v lmax="$CP_CAUSE_LOAD_MAX" '
    BEGIN { run = ENVIRON["CP_A_RUN"] }
    $1 == "개시" { if ($2 == run) last = ""; next }
    $1 == "시도" && $3 == run { mine[$2] = 1; last = $2; next }
    !($2 in mine) { next }
    $1 == "끝" && !($2 in cause) {
      cause[$2] = $5; code[$2] = $4; why[$2] = $6
      if ($5 == "부하") nl++
      if ($5 == "코드" && $4 != "1") nc++
    }
    $1 == "샘플" && $4 == "진행" && $7 == "본실행" { np[$2]++; if ($6 == "포화") nh[$2]++ }
    $1 == "항목" && !(($2, $3) in seen) { seen[$2, $3] = 1; n[$2]++; line[$2, n[$2]] = $3 ": " $4 " · " $5 }
    END {
      state = last == "" ? "없음" : (last in cause) ? cause[last] : "도는 중"
      printf "check-push: 원인 셈 — 커밋=%s · 마지막=%s · 코드=%d/%d · 부하=%d/%d · 포화 샘플=%d/%d\n", \
        ENVIRON["CP_A_COMMIT"], state, nc, cmax, nl, lmax, nh[last], np[last]
      if (state != "부하" && state != "코드") exit
      for (i = 1; i <= n[last]; i++) printf "check-push: 원인 — %s\n", line[last, i]
      if (!n[last]) printf "check-push: 원인 — %s: %s · %s\n", (code[last] == "1" ? "실패" : "미완"), state, why[last]
    }' "$f"
}

# The items of the comma list $2 that failed in run id $3 with the cause 부하 and
# never with another in any run id, comma-joined, read from the record $1. A
# 코드 failure of an earlier run that resumed the same commit keeps its item.
check_push_cause_load_only() {
  [ -f "$1" ] || return 0
  CP_A_RUN="$3" CP_A_LIST="$2" LC_ALL=C awk -F '\t' '
    $1 == "시도" && !($2 in run) { run[$2] = $3; next }
    $1 == "항목" && ($2 in run) && !(($2, $3) in seen) {
      seen[$2, $3] = 1
      if ($4 != "부하") code[$3] = 1
      else if (run[$2] == ENVIRON["CP_A_RUN"]) load[$3] = 1
    }
    END {
      n = split(ENVIRON["CP_A_LIST"], it, ",")
      for (i = 1; i <= n; i++) if ((it[i] in load) && !(it[i] in code)) { printf "%s%s", sep, it[i]; sep = "," }
    }' "$1" 2>/dev/null
}

# The items of the comma list $2 that no attempt of the record $1, in any run
# id, failed with the cause 부하, comma-joined: nothing says load made them
# fail, so they are earlier failures from now on. Without a record, all of them.
check_push_cause_never_load() {
  local f="$1"
  [ -f "$f" ] || f=/dev/null
  CP_A_LIST="$2" LC_ALL=C awk -F '\t' '
    $1 == "시도" && !($2 in run) { run[$2] = 1; next }
    $1 == "항목" && ($2 in run) && $4 == "부하" { load[$3] = 1 }
    END {
      n = split(ENVIRON["CP_A_LIST"], it, ",")
      for (i = 1; i <= n; i++) if (it[i] != "" && !(it[i] in load)) { printf "%s%s", sep, it[i]; sep = "," }
    }' "$f" 2>/dev/null
}

# What ends a run: its attempt is closed, its clone and jobs go, and one that
# did not pass says its cause last. mac-run says none: its attempt is not in the
# commit's record yet, so there is no count to give.
check_push_exit() {
  local rc="$1"
  check_push_cause_close "$rc"
  tt_cleanup
  [ -z "$CP_TMP_STAMP" ] || rm -f "$CP_TMP_STAMP"
  if [ -n "$CP_CAUSE_ID" ] && [ "$rc" != 0 ] && [ "$CP_CAUSE_F" != "${CP_MP_OUT:-}.cause" ]; then
    check_push_cause_lines "$CP_CAUSE_F" "${CP_CAUSE_F##*/}" "$CC_PIPELINE_RUN_ID" >&2
  fi
}

# The cause command. It reads and settles only, and always ends 0.
check_push_cause() {
  local commit gdir f=""
  commit=$(git rev-parse --verify --quiet HEAD) || commit="없음"
  if [ -n "${CC_PIPELINE_RUN_ID:-}" ] && [ "$commit" != "없음" ] && gdir=$(check_push_common_dir); then
    f="$gdir/$CP_CAUSE_DIR/$commit"
    check_push_cause_settle "$f" "$gdir/$CP_RESUME_DIR/$commit" "$commit"
  fi
  check_push_cause_lines "$f" "$commit" "${CC_PIPELINE_RUN_ID:-}"
  return 0
}

# How often the cut-goal list $1 (`<goal>:<count>,…`) counts goal $2; 0 when
# it does not name it.
check_push_cut_count() {
  local rest="$1," it
  while [ -n "$rest" ]; do
    it="${rest%%,*}"
    rest="${rest#*,}"
    case "$it" in "$2":*) printf '%s' "${it##*:}"; return 0 ;; esac
  done
  printf '0'
}

# The cut-goal list $1 with the count of each goal of the comma list $2 one up.
check_push_cut_bump() {
  local list="$1" rest="$2," g n out it r
  while [ -n "$rest" ]; do
    g="${rest%%,*}"
    rest="${rest#*,}"
    [ -n "$g" ] || continue
    n=$(check_push_cut_count "$list" "$g")
    case "$n" in ''|*[!0-9]*) n=0 ;; esac
    out=""
    r="$list,"
    while [ -n "$r" ]; do
      it="${r%%,*}"
      r="${r#*,}"
      [ -n "$it" ] || continue
      case "$it" in "$g":*) continue ;; esac
      out="${out:+$out,}$it"
    done
    list="${out:+$out,}$g:$((n + 1))"
  done
  printf '%s' "$list"
}

# Runs script $1 of the tested tree with the rest of the arguments the way CI
# runs it: inside the clone, the only place that holds the merge commit
# tt_build made, and without the variables of this run's callers.
check_push_tree_script() {
  (cd "$TT_WORK" && unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE && tt_scrubbed bash "$@" < /dev/null)
}

# 0 when the pull request's CI runs the REST goals for this head: the tested
# tree's .github/workflows/lint.yml has jobs.rest-tests, and the tested tree's
# scripts/ci-paths.sh says a path changed from base $1 to the tested commit $2
# matches the `lint` patterns of scripts/ci-paths.tsv in that commit's tree.
# The tested commit is the merge of the head into the base (TT_COMMIT), so the
# pair is the `HEAD^1 HEAD` the lint workflow's `changes` job judges. A list
# the judge cannot read is not a match. Otherwise 1 with the reason in
# CP_CI_WHY. Judged once a run.
check_push_ci_covers() {
  if [ -z "$CP_LINT_RC" ]; then
    CP_LINT_RC=0
    check_push_ci_judge "$1" "$2" || CP_LINT_RC=1
    CP_LINT_WHY="$CP_CI_WHY"
  fi
  CP_CI_WHY="$CP_LINT_WHY"
  return "$CP_LINT_RC"
}

# The same for the lint-and-readme job, which runs `make lint` and the README
# check.
check_push_ci_lints() {
  if [ -z "$CP_LJOB_RC" ]; then
    CP_LJOB_RC=0
    check_push_ci_judge "$1" "$2" lint-and-readme || CP_LJOB_RC=1
    CP_LJOB_WHY="$CP_CI_WHY"
  fi
  CP_CI_WHY="$CP_LJOB_WHY"
  return "$CP_LJOB_RC"
}

# The judgement of check_push_ci_covers for job $3 of the lint workflow
# (default rest-tests), made anew at every call.
check_push_ci_judge() {
  local base="$1" commit="$2" job="${3:-rest-tests}" wf="$TT_WORK/.github/workflows/lint.yml" judge="$TT_WORK/scripts/ci-paths.sh" has rc=0
  CP_CI_WHY=""
  if [ ! -f "$wf" ]; then
    CP_CI_WHY="시험 트리에 .github/workflows/lint.yml 이 없다"
    return 1
  fi
  has=$(yq ".jobs | has(\"$job\")" "$wf" 2>/dev/null) || has=""
  if [ "$has" != true ]; then
    CP_CI_WHY="시험 트리의 lint.yml 에 jobs.$job 가 없다(또는 yq 로 읽지 못했다)"
    return 1
  fi
  if [ ! -f "$judge" ]; then
    CP_CI_WHY="시험 트리에 scripts/ci-paths.sh 가 없다"
    return 1
  fi
  check_push_tree_script scripts/ci-paths.sh match lint "$base" "$commit" > /dev/null 2>&1 || rc=$?
  case "$rc" in
    0) return 0 ;;
    1) CP_CI_WHY="시험 커밋의 scripts/ci-paths.tsv 의 lint 경로가 head 가 바꾼 경로에 맞지 않는다" ;;
    *) CP_CI_WHY="scripts/ci-paths.sh 가 lint 경로를 판정하지 못했다(종료 $rc)" ;;
  esac
  return 1
}

# What the tested tree's scripts/ci-paths.sh says of the notify-macos rows for
# the change from base $1 to the tested commit $2: 0 the macOS workflow runs,
# 1 it does not, anything else undecided, 2 for a tree without the judge.
# Judged once a run, into CP_MAC_RC.
check_push_mac_match() {
  if [ -z "$CP_MAC_RC" ]; then
    CP_MAC_RC=2
    if [ -f "$TT_WORK/scripts/ci-paths.sh" ]; then
      CP_MAC_RC=0
      check_push_tree_script scripts/ci-paths.sh match notify-macos "$1" "$2" > /dev/null 2>&1 || CP_MAC_RC=$?
    fi
  fi
  return "$CP_MAC_RC"
}

# The tested tree's print-darwin-narrow-suites, one path per line without the
# run/ prefix, asked once a run into CP_NARROW. 1 when the call fails or prints
# nothing.
check_push_narrow_suites() {
  if [ -z "$CP_NARROW_RC" ]; then
    CP_NARROW_RC=0
    CP_NARROW=$(tt_make -s --no-print-directory print-darwin-narrow-suites 2>/dev/null) || CP_NARROW_RC=1
    [ -n "$CP_NARROW" ] || CP_NARROW_RC=1
  fi
  return "$CP_NARROW_RC"
}

# 0 when goal $1 is left to CI from the first attempt: the run is unattended,
# it is a run/ goal that came in by derivation and is not in the named list $2,
# nothing of the change holds it here, and CI runs the REST goals for the
# tested commit $4 against base $3. Three things hold it, each with its reason
# in CP_DEFER_WHY, which is empty for every other answer: its entry script
# changed (엔트리 스크립트); its line of the tested tree's CP_CI_LIST names a
# direct target that changed, or it has a line and the list changed, or the
# list cannot be read (직접 대상); it is a suite the macOS workflow also runs
# and that workflow does not run for the change, or the suites cannot be read
# (macOS 확인). Anything else, an undecided step included, is 1.
check_push_ci_defers() {
  local g="$1" named="$2" list="$TT_WORK/$CP_CI_LIST" k v p t targets=() row=()
  CP_DEFER_WHY=""
  [ -n "${CC_PIPELINE_RUN_ID:-}" ] && [ -n "${CP_CHANGED_LIST:-}" ] || return 1
  case "$g" in run/?*) ;; *) return 1 ;; esac
  case ",$named," in *",$g,"*) return 1 ;; esac
  case ",$CP_DERIVED," in *",$g,"*) ;; *) return 1 ;; esac
  case "
$CP_CHANGED_LIST
" in *"
${g#run/}
"*) CP_DEFER_WHY="엔트리 스크립트"; return 1 ;; esac
  if [ ! -f "$list" ] || [ ! -r "$list" ]; then
    CP_DEFER_WHY="직접 대상"
    return 1
  fi
  # A goal with a line is held by the list's own change too; a goal without
  # one compares nothing.
  while IFS=$'\t' read -r k v || [ -n "$k" ]; do
    case "$k" in ''|'#'*) continue ;; esac
    [ "$k" = "$g" ] || continue
    IFS=' ' read -r -a row <<EOF
$v
EOF
    targets+=("$CP_CI_LIST" ${row[@]+"${row[@]}"})
  done < "$list"
  while IFS= read -r p; do
    for t in ${targets[@]+"${targets[@]}"}; do
      case "$t" in
        */) case "$p" in "$t"*) CP_DEFER_WHY="직접 대상"; return 1 ;; esac ;;
        *) if [ "$p" = "$t" ]; then CP_DEFER_WHY="직접 대상"; return 1; fi ;;
      esac
    done
  done <<EOF
$CP_CHANGED_LIST
EOF
  if ! check_push_narrow_suites; then
    CP_DEFER_WHY="macOS 확인"
    return 1
  fi
  case "
$CP_NARROW
" in *"
${g#run/}
"*) if ! check_push_mac_match "$3" "$4"; then CP_DEFER_WHY="macOS 확인"; return 1; fi ;; esac
  check_push_ci_covers "$3" "$4"
}

# THE HOST'S SATURATION, read once per run as the first load sample of its
# attempt (tt_load_sample, which reads and judges the load). A failed call,
# another shape or no core is undecided, which is not saturated. Sets
# CP_SAT (포화 / 아님 / 판정불가), CP_SAT_PERMILLE, CP_SAT_FIELD
# (`<permille>/<threshold>` or 판정불가) and, when undecided, CP_SAT_WHY.
check_push_saturation() {
  local thr="$1"
  CP_SAT="판정불가"
  CP_SAT_FIELD="판정불가"
  tt_load_sample 시작
  CP_SAT_PERMILLE="$TT_LOAD_PERMILLE"
  CP_SAT_WHY="$TT_LOAD_WHY"
  [ -n "$CP_SAT_PERMILLE" ] || return 0
  CP_SAT_FIELD="$CP_SAT_PERMILLE/$thr"
  if [ "$TT_LOAD_STATE" = "포화" ]; then CP_SAT="포화"; else CP_SAT="아님"; fi
  return 0
}

# The base branch's required status checks: CC_CHECK_PUSH_REQUIRED_CONTEXTS
# when set (comma-separated names, 없음 for none, 판정불가 for a failed read),
# else one `gh api repos/<owner>/<repo>/rules/branches/<branch>` read whose
# required_status_checks rules give the contexts, the slug from origin's URL.
# Sets CP_REQ (comma list) and CP_REQ_OK (1 read, 0 not), CP_SAT_WHY on 0.
check_push_required_contexts() {
  local branch="${CHECK_PUSH_BASE_BRANCH:-master}" url repo owner pre out
  CP_REQ=""
  CP_REQ_OK=0
  if [ -n "${CC_CHECK_PUSH_REQUIRED_CONTEXTS:-}" ]; then
    case "$CC_CHECK_PUSH_REQUIRED_CONTEXTS" in
      판정불가) CP_SAT_WHY="필수 체크를 읽지 못했다(대역)"; return 0 ;;
      없음) ;;
      *) CP_REQ="$CC_CHECK_PUSH_REQUIRED_CONTEXTS" ;;
    esac
    CP_REQ_OK=1
    return 0
  fi
  url=$(git remote get-url origin 2>/dev/null) || url=""
  url=$(tt_url_norm "$url")
  repo="${url##*[/:]}"
  pre="${url%[/:]*}"
  owner="${pre##*[/:]}"
  if [ -z "$url" ] || [ "$pre" = "$url" ] || [ "$owner" = "$pre" ] \
    || [[ ! "$owner/$repo" =~ ^[A-Za-z0-9._-]+/[A-Za-z0-9._-]+$ ]]; then
    CP_SAT_WHY="origin 의 URL 에서 <소유자>/<레포> 를 얻지 못해 필수 체크를 읽지 못했다"
    return 0
  fi
  if ! out=$(gh api "repos/$owner/$repo/rules/branches/$branch" \
    --jq '.[] | select(.type == "required_status_checks") | .parameters.required_status_checks[].context' 2>/dev/null); then
    CP_SAT_WHY="gh api 로 $branch 의 필수 체크를 읽지 못했다"
    return 0
  fi
  CP_REQ=$(printf '%s\n' "$out" | grep -v '^$' | paste -sd, -)
  CP_REQ_OK=1
  return 0
}

# 0 when check $1 is in CP_REQ.
check_push_required() {
  case ",$CP_REQ," in *",$1,"*) return 0 ;; esac
  return 1
}

# The inputs every delegation judgement shares, each read once from the tested
# tree: whether the change runs the gate and notify-macos workflows
# (scripts/ci-paths.sh match, exit 0 runs), the sections scripts/gate-select.sh
# picks (`전량`, the list, or 판정불가 on a nonzero exit) and the sections the
# macOS workflow runs (make print-darwin-gate-sections; 판정불가 when it fails).
# $2 is the tested commit, the merge of the head into base $1. gate-select
# diffs the two commits it is given, so the unmerged head would add what the
# base gained after the fork and pick sections CI does not.
check_push_sat_judge() {
  local base="$1" commit="$2" judge="$TT_WORK/scripts/ci-paths.sh" sel="$TT_WORK/scripts/gate-select.sh" out first rc
  CP_SJ_GATE=2
  CP_SJ_DONE=1
  check_push_mac_match "$base" "$commit" || :
  CP_SJ_MAC="$CP_MAC_RC"
  CP_SJ_SEL="판정불가"
  CP_SJ_IDS=""
  CP_SJ_DARWIN="판정불가"
  if [ -f "$judge" ]; then
    CP_SJ_GATE=0
    check_push_tree_script scripts/ci-paths.sh match gate "$base" "$commit" > /dev/null 2>&1 || CP_SJ_GATE=$?
  fi
  if [ -f "$sel" ]; then
    rc=0
    out=$(check_push_tree_script scripts/gate-select.sh --base "$base" --head "$commit" 2>/dev/null) || rc=$?
    first="${out%%$'\n'*}"
    if [ "$rc" = 0 ]; then
      case "$first" in
        전량$'\t'*) CP_SJ_SEL="전량" ;;
        절$'\t'*) CP_SJ_SEL="절"; CP_SJ_IDS="${first#*$'\t'}" ;;
      esac
    fi
  fi
  if out=$(tt_make -s --no-print-directory print-darwin-gate-sections 2>/dev/null); then
    out="${out%%$'\n'*}"
    out="${out//[[:space:]]/}"
    [ -z "$out" ] || CP_SJ_DARWIN="$out"
  fi
  return 0
}

# 0 when named section $1 is left to the pull request's gate workflow: the
# required checks were read and hold gate-required, the head's change runs the
# gate workflow, gate-select picks the whole suite or the section, and a
# section the macOS workflow runs also needs notify-macos-required and a
# change that runs that workflow. Otherwise 1 with the reason in CP_SAT_WHY.
check_push_sat_defers_section() {
  local s="$1"
  if [ "$CP_REQ_OK" != 1 ]; then CP_SAT_WHY="필수 체크를 읽지 못했다"; return 1; fi
  if [ "$CP_SJ_DARWIN" = "판정불가" ]; then CP_SAT_WHY="macOS 워크플로가 돌리는 절 목록을 읽지 못했다"; return 1; fi
  if ! check_push_required gate-required; then CP_SAT_WHY="gate-required 가 필수 체크가 아니다"; return 1; fi
  if [ "$CP_SJ_GATE" != 0 ]; then CP_SAT_WHY="이 변경이 gate 워크플로의 경로에 걸리지 않는다(또는 판정하지 못했다)"; return 1; fi
  case "$CP_SJ_SEL" in
    전량) ;;
    절)
      case ",$CP_SJ_IDS," in
        *",$s,"*) ;;
        *) CP_SAT_WHY="gate-select 가 이 절을 고르지 않는다"; return 1 ;;
      esac
      ;;
    *) CP_SAT_WHY="gate-select 가 판정하지 못했다"; return 1 ;;
  esac
  case ",$CP_SJ_DARWIN," in
    *",$s,"*)
      if ! check_push_required notify-macos-required; then CP_SAT_WHY="macOS 절인데 notify-macos-required 가 필수 체크가 아니다"; return 1; fi
      if [ "$CP_SJ_MAC" != 0 ]; then CP_SAT_WHY="macOS 절인데 이 변경이 notify-macos 워크플로의 경로에 걸리지 않는다(또는 판정하지 못했다)"; return 1; fi
      CP_SAT_WHY="gate-required·notify-macos-required 필수, 두 워크플로가 이 변경에 돈다"
      return 0
      ;;
  esac
  CP_SAT_WHY="gate-required 필수, gate 워크플로가 이 절을 돌린다"
  return 0
}

# 0 when named goal $1 is left to the pull request's rest-tests: it is a run/
# goal, the required checks were read and hold lint-required, and CI runs the
# REST goals for this head (check_push_ci_covers, judged once into
# CP_SJ_LINT). Every goal here is in the tested tree's REST goal list, because
# tt_check_items refuses any other. Otherwise 1 with the reason in CP_SAT_WHY.
check_push_sat_defers_goal() {
  case "$1" in run/?*) ;; *) CP_SAT_WHY="run/ 목표가 아니다"; return 1 ;; esac
  if [ "$CP_REQ_OK" != 1 ]; then CP_SAT_WHY="필수 체크를 읽지 못했다"; return 1; fi
  if ! check_push_required lint-required; then CP_SAT_WHY="lint-required 가 필수 체크가 아니다"; return 1; fi
  if [ "$CP_SJ_LINT" != 0 ]; then CP_SAT_WHY="$CP_SJ_LINT_WHY"; return 1; fi
  CP_SAT_WHY="lint-required 필수, rest-tests 가 이 변경에 돈다"
  return 0
}

# --- failures the base has too -----------------------------------------------
#
# An unattended run does not stop on a failure the base gives as well when the
# pull request's CI runs the same check again: such a failure is 무관, and it is
# said, stamped and left to CI. Everything else is 미확인 and fails the run.

# 0 when CI runs every section of the comma list $1 on the pull request, else 1
# with the reason in CP_CI_WHY. Whether the check is required is not asked: the
# merge waits for every check of the head it merges.
check_push_ur_ci_sections() {
  local s
  [ -n "$CP_SJ_DONE" ] || check_push_sat_judge "$2" "$3"
  if [ "$CP_SJ_GATE" != 0 ]; then
    CP_CI_WHY="이 변경이 gate 워크플로의 경로에 걸리지 않는다(또는 판정하지 못했다)"
    return 1
  fi
  case "$CP_SJ_SEL" in
    전량) return 0 ;;
    절) ;;
    *) CP_CI_WHY="gate-select 가 판정하지 못했다"; return 1 ;;
  esac
  for s in $(printf '%s' "$1" | tr ',' ' '); do
    case ",$CP_SJ_IDS," in
      *",$s,"*) ;;
      *) CP_CI_WHY="gate-select 가 절 $s 를 고르지 않는다"; return 1 ;;
    esac
  done
  return 0
}

# The same for one failed recipe command $1 of check-cheap: a test-gate call by
# its sections, a command of the lint recipe by the lint job, a script the REST
# goals run by rest-tests.
check_push_ur_ci_command() {
  local cmd="$1" s
  case "$cmd" in
    "bash scripts/test-gate.sh --sections "*)
      s="${cmd#"bash scripts/test-gate.sh --sections "}"
      case "$s" in
        *[!A-Za-z0-9,._-]*) ;;
        *) check_push_ur_ci_sections "$s" "$2" "$3"; return "$?" ;;
      esac
      ;;
  esac
  if awk '/^lint:/ { on = 1; next } on && !/^\t/ { exit } on { sub(/^\t[@-]*/, ""); print }' "$TT_WORK/Makefile" 2>/dev/null | grep -Fx -- "$cmd" > /dev/null; then
    check_push_ci_lints "$2" "$3"
    return "$?"
  fi
  case "$cmd" in
    "bash "*" "*) ;;
    "bash "?*)
      if tt_list_goals | grep -Fx -- "run/${cmd#bash }" > /dev/null; then
        check_push_ci_covers "$2" "$3"
        return "$?"
      fi
      ;;
  esac
  CP_CI_WHY="CI 가 같은 명령을 돌리는지 확인하지 못했다: $cmd"
  return 1
}

# Judges the failed serial steps $1, goals $2 and sections $3 of the tested tree
# against base $4 and head $5. $6 is the goals the caller named, $7 the epoch
# second to stop at (empty: none), and $8 `fresh` when step readme failed on a
# stale README.md, which no base can excuse. Prints one 무관 판정 line an item,
# appends it to CP_UR_LINES, and sets CP_UR_STOP to the items judged 미확인.
# The comparison is made by a child, test-tree.sh base-verdict --unrelated, in a
# clone of its own; a child that fails or leaves an item out excuses nothing.
check_push_unrelated() {
  local steps="$1" goals="$2" secs="$3" base="$4" head="$5" named="$6" dl="$7" fresh="${8:-}"
  local dir="$TT_DIR/unrelated-logs" i it g pid rc kind a b c d bcell rcell ok why verdict line ncmd
  CP_UR_STOP=""
  rm -rf "$dir"
  mkdir -p "$dir/logs"
  : > "$dir/out"
  if [ -n "$goals$secs" ]; then
    i=0
    while [ "$i" -lt "${#TT_PJ_KIND[@]}" ]; do
      if [ "${TT_PJ_BAD[$i]:-0}" = 1 ]; then
        for it in $(printf '%s' "${TT_PJ_FIDS[$i]}" | tr ',' ' '); do
          cp "$TT_POOL_DIR/job-$i/out" "$dir/logs/${it//\//_}" 2>/dev/null
        done
      fi
      i=$((i + 1))
    done
  fi
  if [ "$fresh" != fresh ] && { [ "$TT_OUTCOME" = 합침 ] || [ "$TT_OUTCOME" = 조상 ]; }; then
    printf 'check-push: 무관 판정을 시작한다 — 실패한 항목 %s 를 base %s 와 견준다\n' \
      "$(printf '%s' "$steps $goals $secs" | tr -s ' ' ',' | sed -e 's/^,//' -e 's/,$//')" "$base" >&2
    bash "$CP_TEST_TREE" base-verdict --unrelated --base "$base" --head "$head" --expect "$TT_TREE" \
      --jobs "$TT_JOBS" --steps "$steps" --goals "$goals" --sections "$secs" --head-logs "$dir/logs" --deadline "$dl" \
      > "$dir/out" 2> "$dir/err" < /dev/null &
    pid=$!
    TT_POOL_PIDS="$pid"
    wait "$pid"
    rc=$?
    TT_POOL_PIDS=""
    if [ "$rc" != 0 ]; then
      printf 'check-push: 무관 판정 실패 — 판정 명령이 종료 코드 %s 로 끝났다\n' "$rc" >&2
      tail -n 20 "$dir/err" >&2
      : > "$dir/out"
    fi
  fi
  for it in $(printf '%s' "$steps,$goals,$secs" | tr ',' ' '); do
    kind=goal
    case ",$steps," in *",$it,"*) kind=step ;; esac
    case ",$secs," in *",$it,"*) kind=section ;; esac
    bcell="판정 못 함"
    rcell="안 함"
    ok=1
    ncmd=0
    why=""
    case "$kind:$it" in
      step:check-cheap) ;;
      step:*) check_push_ci_lints "$base" "$TT_COMMIT" || { ok=0; why="$CP_CI_WHY"; } ;;
      goal:*) check_push_ci_covers "$base" "$TT_COMMIT" || { ok=0; why="$CP_CI_WHY"; } ;;
      section:*) check_push_ur_ci_sections "$it" "$base" "$TT_COMMIT" || { ok=0; why="$CP_CI_WHY"; } ;;
    esac
    while IFS=$'\t' read -r a b c d; do
      [ "$b" = "$it" ] || continue
      case "$a" in
        항목)
          bcell="$c"
          rcell="$d"
          ;;
        명령)
          [ "$it" = check-cheap ] || continue
          ncmd=$((ncmd + 1))
          [ "$ok" = 1 ] || continue
          check_push_ur_ci_command "$c" "$base" "$TT_COMMIT" < /dev/null || { ok=0; why="$CP_CI_WHY"; }
          ;;
      esac
    done < "$dir/out"
    if [ "$it" = check-cheap ] && [ "$ncmd" = 0 ]; then
      ok=0
      why="실패한 명령을 알 수 없다"
    fi
    verdict="미확인"
    if [ "$bcell" = "같은 실패" ] && [ "$ok" = 1 ]; then
      case "$kind" in
        step) verdict="무관" ;;
        goal) case ",$named," in *",$it,"*) ;; *) verdict="무관" ;; esac ;;
      esac
    fi
    line="check-push: 무관 판정 — $it: $verdict · 베이스 $bcell · 재실행 $rcell · CI "
    if [ "$ok" = 1 ]; then line="${line}돈다"; else line="${line}안 돈다 ($why)"; fi
    printf '%s\n' "$line" >&2
    CP_UR_LINES="${CP_UR_LINES}- ${line#check-push: }
"
    [ "$verdict" = "무관" ] || CP_UR_STOP="${CP_UR_STOP:+$CP_UR_STOP,}$it"
  done
  return 0
}

# The verdict file of the run's segment, push-check/<segment>.md in the run
# directory: the commit $1, the outcome $2 (무관통과 or 멈춤) and the judged
# lines, for whoever opens or comments on the pull request. With $2 empty the
# run failed nothing and the file goes. It never changes the run's result. The
# outcome stays in CP_VERDICT too, where a run with no run directory still says
# it.
check_push_verdict_file() {
  local d="${CC_PIPELINE_RUN_DIR:-}" s="${CC_PIPELINE_SEGMENT:-}" f tmp=""
  CP_VERDICT="$2"
  [ -n "$d" ] && [ -n "$s" ] || return 0
  case "$s" in */*|.*) return 0 ;; esac
  f="$d/push-check/$s.md"
  if [ -z "$2" ]; then
    rm -f "$f" 2>/dev/null || printf 'check-push: 경고 — 판정 파일 %s 를 지우지 못했다\n' "$f" >&2
    return 0
  fi
  if mkdir -p "$d/push-check" 2>/dev/null && tmp=$(mktemp "$d/push-check/.verdict.XXXXXX" 2>/dev/null) \
    && printf '커밋=%s\n판정=%s\n%s' "$1" "$2" "$CP_UR_LINES" > "$tmp" && mv -f "$tmp" "$f"; then
    return 0
  fi
  [ -z "$tmp" ] || rm -f "$tmp"
  printf 'check-push: 경고 — 판정 파일 %s 를 쓰지 못했다\n' "$f" >&2
  return 0
}

# The item list $1 with whitespace read as a separator: the value is cut at its
# commas, each piece loses its outer whitespace, and a run of whitespace inside
# a piece becomes one comma. A piece that holds nothing stays an empty item, so
# tt_items_syntax still refuses it; a value of whitespace alone is empty.
check_push_norm_items() {
  local rest="${1//[[:space:]]/ }" out="" sep="" piece p words
  case "$rest" in *[!\ ]*) ;; *) return 0 ;; esac
  rest="$rest,"
  while [ -n "$rest" ]; do
    IFS=' ' read -r -a words <<EOF
${rest%%,*}
EOF
    rest="${rest#*,}"
    piece=""
    for p in ${words[@]+"${words[@]}"}; do piece="${piece:+$piece,}$p"; done
    out="$out$sep$piece"
    sep=","
  done
  printf '%s' "$out"
}

# The form of the settings of a run: CP_JOBS, CP_BUDGET, CP_SAT_THR and
# CP_FAIL_FAST. 2 with what is wrong on stderr, otherwise the caller's budget
# (seconds, 0 for none) and ff are filled; the caller's verb is read for the
# default of ff.
check_push_settings() {
  case "$CP_JOBS" in
    ''|*[!0-9]*|0*)
      printf 'check-push: CHECK_PUSH_JOBS=%s 는 양의 정수가 아니다 — 비우면 4, 1 이면 직렬로 돈다\n' "$(printf %q "$CP_JOBS")" >&2
      return 2
      ;;
  esac
  case "$CP_BUDGET" in
    '') if [ -n "${CC_PIPELINE_RUN_ID:-}" ]; then budget=6600; else budget=0; fi ;;
    0) budget=0 ;;
    *[!0-9]*|0*)
      printf 'check-push: CHECK_PUSH_BUDGET_SECS=%s 는 0 이나 양의 정수가 아니다 — 비우면 무인 실행은 6600초, 그 밖은 끔, 0 은 끔\n' "$(printf %q "$CP_BUDGET")" >&2
      return 2
      ;;
    *) budget="$CP_BUDGET" ;;
  esac
  [ "${#budget}" -le 9 ] || budget=999999999
  case "$CP_SAT_THR" in
    ''|*[!0-9]*|0*)
      printf 'check-push: CHECK_PUSH_SATURATION_PERMILLE=%s 는 양의 정수가 아니다 — 비우면 1500\n' "$(printf %q "$CP_SAT_THR")" >&2
      return 2
      ;;
  esac
  [ "${#CP_SAT_THR}" -le 9 ] || CP_SAT_THR=999999999
  case "$CP_FAIL_FAST" in
    '') if [ -n "${CC_PIPELINE_RUN_ID:-}" ] && [ "$verb" = run ]; then ff=1; else ff=0; fi ;;
    0|1) ff="$CP_FAIL_FAST" ;;
    *)
      printf 'check-push: CHECK_PUSH_FAIL_FAST=%s 는 0 도 1 도 아니다 — 비우면 무인 run 은 1, 그 밖은 0\n' "$(printf %q "$CP_FAIL_FAST")" >&2
      return 2
      ;;
  esac
  return 0
}

# What failed last is this worktree's own, so TT_LAST_FAILED lives under this
# worktree's git directory and not the common one; without it the pool keeps no
# record.
check_push_last_failed_place() {
  if TT_LAST_FAILED=$(git rev-parse --absolute-git-dir 2>/dev/null) && [ -n "$TT_LAST_FAILED" ]; then
    TT_LAST_FAILED="$TT_LAST_FAILED/$CP_LAST_FAILED"
  else
    TT_LAST_FAILED=""
  fi
}

# What commit $3 failed on before, read from its attempt record $1 and its cause
# record $2 into the caller's prior, conf and loadp: it stays said, whatever
# base comes next. Those in 확정실패 — a 코드 failure, or one no load sign ever
# touched — stay earlier failures; the rest may still be excused by this run's
# load (loadp).
check_push_prior_read() {
  if [ "$(check_push_field "$1" commit)" = "$3" ]; then
    prior=$(check_push_field "$1" 실패항목)
    conf=$(check_push_field "$1" 확정실패)
  fi
  if [ -n "$prior" ] && [ -n "${CC_PIPELINE_RUN_ID:-}" ]; then
    loadp=$(check_push_cause_load_only "$2" "$(check_push_minus "$prior" "$conf")" "$CC_PIPELINE_RUN_ID")
    prior=$(check_push_minus "$prior" "$loadp")
  fi
  conf=$(check_push_union "$conf" "$(check_push_cause_never_load "$2" "$prior")")
}

# Splits the caller's loadp once the checks passed: an item of the list $1 that
# ran goes to lpass, one of the list $2 that was left to CI or to another part of
# the run is neither, and one no check covered goes back to prior.
check_push_load_passed() {
  local g
  for g in $(printf '%s' "$loadp" | tr ',' ' '); do
    case ",$1," in *",$g,"*) lpass="${lpass:+$lpass,}$g"; continue ;; esac
    case ",$2," in *",$g,"*) ;; *) prior=$(check_push_union "$prior" "$g") ;; esac
  done
}

# The base from this worktree's FETCH_HEAD, into TT_BASE and TT_FETCH. A wait in
# the host queue can outlast the ten minutes of the fetch made before it, so a
# base that cannot be read is fetched once more and read again; $1 says when
# that happens. The codes are tt_base_from_fetch_head's.
check_push_base_fresh() {
  local b="${CHECK_PUSH_BASE_BRANCH:-master}" rc
  tt_base_from_fetch_head "$b" quiet
  rc=$?
  [ "$rc" = 4 ] || return "$rc"
  printf 'check-push: 베이스를 쓸 수 없어 %s 다시 받는다 — %s\n' "$1" "$TT_FH_WHY" >&2
  tt_fetch_base "$b" || return "$?"
  tt_base_from_fetch_head "$b"
}

# Writes the stamp $1 with the lines $2 in one move. CP_TMP_STAMP names the
# temporary file while there is one, for the exit trap.
check_push_stamp_put() {
  mkdir -p "${1%/*}" || return 1
  CP_TMP_STAMP=$(mktemp "${1%/*}/.stamp.XXXXXX") || return 1
  printf '%s\n' "$2" > "$CP_TMP_STAMP" || return 1
  mv -f "$CP_TMP_STAMP" "$1" || return 1
  CP_TMP_STAMP=""
}

# Of the sections $1 and the goals $2, those only a macOS host runs in full, into
# CP_MAC_SECTIONS and CP_MAC_GOALS, asked of the tested tree: the sections of
# print-darwin-gate-sections, the suites of print-darwin-narrow-suites as run/
# goals, and test-run.sh, which the macOS workflow runs in parts. 1 with the
# reason in CP_MAC_WHY when either list cannot be read or is empty, because an
# unread list would pass for "nothing here needs a macOS host".
check_push_mac_items() {
  local list g
  CP_MAC_SECTIONS=""
  CP_MAC_GOALS=""
  CP_MAC_WHY=""
  list=$(tt_make -s --no-print-directory print-darwin-gate-sections 2>/dev/null) || list=""
  list="${list%%$'\n'*}"
  list="${list//[[:space:]]/}"
  if [ -z "$list" ]; then
    CP_MAC_WHY="시험할 트리의 print-darwin-gate-sections 를 읽지 못했다"
    return 1
  fi
  if ! check_push_narrow_suites; then
    CP_MAC_WHY="시험할 트리의 print-darwin-narrow-suites 를 읽지 못했다"
    return 1
  fi
  for g in $(printf '%s' "$1" | tr ',' ' '); do
    case ",$list," in *",$g,"*) CP_MAC_SECTIONS="${CP_MAC_SECTIONS:+$CP_MAC_SECTIONS,}$g" ;; esac
  done
  for g in $(printf '%s' "$2" | tr ',' ' '); do
    if [ "$g" = run/plugins/cc-cmds/orchestrator/test-run.sh ]; then
      CP_MAC_GOALS="${CP_MAC_GOALS:+$CP_MAC_GOALS,}$g"
      continue
    fi
    case "$g" in run/?*) ;; *) continue ;; esac
    case "
$CP_NARROW
" in *"
${g#run/}
"*) CP_MAC_GOALS="${CP_MAC_GOALS:+$CP_MAC_GOALS,}$g" ;; esac
  done
  return 0
}

# run (the default) checks and stamps; items runs check-cheap, the sections and
# the goals only so their passes are recorded, and touches no stamp.
check_push_run() {
  local verb="${1:-run}" make_bin commit tree gdir stamp_dir stamp mode src base="" fetch="없음" secs goals added="없음" doubles rc stage="" step old got how key steps it rec
  local start budget ff deadline="" sdone="" cutstep="" left="" prc=0 unfinished=0 now
  local rs="" rs_first="" tries="" cutl="" fbase="없음" ob of ot why ci="" g n keep rest named dn dm
  local satf="" cis="" satg="" cand_s cand_g reus
  local judge=0 ur="" urstop="" prior="" pend="" istage="" psecs pgoals pn pdone="" st
  local loadp="" lpass="" conf="" t0 body unnamed=0 kept
  start=$(date +%s)
  kept=$(check_push_norm_items "${CC_CHECK_PUSH_KEPT_SECTIONS:-}")
  unset CC_CHECK_PUSH_KEPT_SECTIONS
  [ "$verb" != run ] || check_push_cause_mark "$start"
  check_push_judge_reset
  CP_UR_LINES=""
  unset TT_LOAD_LOG TT_LOAD_ATTEMPT TT_LOAD_PHASE
  make_bin="${CC_CHECK_PUSH_MAKE:-make}"
  secs=$(check_push_norm_items "${CHECK_PUSH_SECTIONS:-}")
  goals=$(check_push_norm_items "${CHECK_PUSH_GOALS:-}")
  named="$goals"
  check_push_settings || return "$?"
  # items runs to record passes, so it runs every job to its end.
  [ "$verb" != items ] || ff=0
  # An instance is ended a little after this budget, whatever the caller asked;
  # it is held here because a make command line outranks the environment.
  if [ "${CC_CHECK_PUSH_SPOT:-}" = 1 ] && { [ "$budget" = 0 ] || [ "$budget" -gt "$CP_SPOT_BUDGET" ]; }; then
    budget="$CP_SPOT_BUDGET"
  fi
  [ "$budget" = 0 ] || deadline=$((start + budget))
  steps="lint readme check-cheap"
  if [ "$verb" = items ]; then
    if [ "$CP_REUSE" = 0 ]; then
      printf 'check-push: items 는 통과를 기록하려고 돈다 — CHECK_PUSH_REUSE=0 이면 기록하지 않으므로 돌지 않는다\n' >&2
      return 2
    fi
    if [ -n "$goals" ] && [ "$CP_JOBS" = 1 ]; then
      printf 'check-push: CHECK_PUSH_JOBS=1 의 목표는 한 make 로 돌아 기록되지 않는다 — items 는 CHECK_PUSH_JOBS 를 2 이상으로 둔다\n' >&2
      return 2
    fi
    if [ -n "$secs" ] && [ "$CP_JOBS" = 1 ]; then
      printf 'check-push: CHECK_PUSH_JOBS=1 의 절은 한 test-gate 호출로 돌아 기록되지 않는다 — items 는 CHECK_PUSH_JOBS 를 2 이상으로 둔다\n' >&2
      return 2
    fi
    steps="check-cheap"
  fi
  # More than the jobs there are is cut to that count by the pool itself.
  [ "${#CP_JOBS}" -le 4 ] || CP_JOBS=9999
  TT_JOBS="$CP_JOBS"
  case "${CC_CHECK_PUSH_PROGRESS_SECS:-}" in
    ''|*[!0-9]*|0*) TT_PROGRESS_SECS=60 ;;
    *) TT_PROGRESS_SECS="$CC_CHECK_PUSH_PROGRESS_SECS" ;;
  esac
  commit=$(git rev-parse --verify --quiet HEAD) || {
    printf 'check-push: HEAD 커밋을 읽지 못했다 — git 저장소 안에서 커밋 뒤에 돌린다\n' >&2
    return 1
  }
  tree=$(git rev-parse --verify --quiet 'HEAD^{tree}') || {
    printf 'check-push: HEAD 트리를 읽지 못했다\n' >&2
    return 1
  }
  gdir=$(check_push_common_dir) || {
    printf 'check-push: 공통 git 디렉터리를 읽지 못했다\n' >&2
    return 1
  }
  stamp_dir="$gdir/cc-cmds-check-push"
  stamp="$stamp_dir/$tree"
  # The lanes merge their times into this repository's record, not the clone's,
  # which is thrown away.
  TT_RECORD="$gdir/cc-cmds-gate-timing.tsv"
  check_push_last_failed_place
  if ! git diff --quiet HEAD -- 2>/dev/null; then
    printf 'check-push: 경고 — 작업 트리에 커밋되지 않은 추적 변경이 있다. 그 변경은 검사되지도 push 되지도 않는다\n' >&2
  fi

  if [ -n "${CHECK_PUSH_BASE:-}" ]; then
    mode="merge"
    src="지정"
  elif [ -n "${CC_PIPELINE_RUN_ID:-}" ]; then
    mode="merge"
    src="FETCH_HEAD"
  else
    mode="head"
    src="없음"
  fi

  if [ "$mode" = "merge" ]; then
    # Whatever this run ends in, an older base's pass no longer speaks for it.
    # items stamps nothing, so it leaves the stamp to run.
    [ "$verb" = items ] || rm -f "$stamp"
    if [ "$src" = "지정" ]; then
      base=$(git rev-parse --verify --quiet "${CHECK_PUSH_BASE}^{commit}") || {
        printf 'check-push: CHECK_PUSH_BASE=%s 는 커밋으로 풀리지 않는다\n' "$(printf %q "$CHECK_PUSH_BASE")" >&2
        return 2
      }
    else
      check_push_base_fresh "큐 입장 뒤" || return "$?"
      base="$TT_BASE"
      fetch="$TT_FETCH"
      fbase="$base"
    fi
  fi

  # THE ATTEMPT RECORD. Only an unattended merged run with its base from
  # FETCH_HEAD keeps one. A record of this head from the last six hours whose
  # base is here and is an ancestor of the base just fetched (or that base)
  # pins the tested base to it, so the passes an earlier attempt recorded
  # still hold; anything else starts the record over at attempt 1. So does a
  # record that names a failure, once the base moved: the base's fix of that
  # failure must reach the run. The goals the deadline cut stay counted then:
  # they are goals of this head, and it is still too slow for them here.
  #
  # The cause record is read beside it. What an attempt that died left open is
  # settled first, against the failures the attempt record still names; then an
  # item all of whose failures in this run id were 부하, that no run id failed
  # with 코드 and that 확정실패 does not name, is kept apart from the others, so
  # it unpins no base. items neither settles nor writes a cause.
  [ -z "$CP_CAUSE_F" ] || check_push_cause_settle "$CP_CAUSE_F" "$gdir/$CP_RESUME_DIR/$commit" "$commit"
  if [ "$src" = "FETCH_HEAD" ]; then
    rs="$gdir/$CP_RESUME_DIR/$commit"
    now=$(date +%s)
    rs_first="$now"
    tries=1
    if [ -f "$rs" ]; then
      check_push_prior_read "$rs" "$gdir/$CP_CAUSE_DIR/$commit" "$commit"
      ob=$(check_push_field "$rs" base)
      of=$(check_push_field "$rs" 처음)
      ot=$(check_push_field "$rs" 시도)
      why=""
      if [ "$(check_push_field "$rs" v)" != 1 ] || [ "$(check_push_field "$rs" commit)" != "$commit" ]; then
        why="기록의 형식이나 커밋이 맞지 않는다"
      else
        case "$of$ot" in
          ''|*[!0-9]*) why="기록의 처음·시도 값이 숫자가 아니다" ;;
          *)
            if [ "$of" -gt "$now" ] || [ $((now - of)) -gt 21600 ]; then
              why="기록의 처음이 21600초 안이 아니다"
            elif ! git cat-file -e "$ob^{commit}" 2>/dev/null; then
              why="기록의 베이스 $ob 가 이 저장소에 없다"
            elif ! git merge-base --is-ancestor "$ob" "$base" 2>/dev/null; then
              why="기록의 베이스 $ob 가 방금 fetch 한 베이스 $base 의 조상이 아니다"
            elif [ -n "$prior" ] && [ "$ob" != "$base" ]; then
              why="앞선 시도가 $prior 에서 실패했고 베이스가 $ob 에서 움직였다"
              cutl=$(check_push_field "$rs" 잘린목표)
            fi
            ;;
        esac
      fi
      if [ -z "$why" ]; then
        base="$ob"
        src="이어감"
        rs_first="$of"
        tries=$((ot + 1))
        cutl=$(check_push_field "$rs" 잘린목표)
        printf 'check-push: 이어감 — 시도 %s, 기록의 베이스 %s 를 쓴다 (방금 fetch 한 베이스 %s)\n' "$tries" "$base" "$fbase" >&2
      else
        printf 'check-push: 시도 기록을 잇지 않는다 — %s, 새 베이스로 시도 1 을 쓴다\n' "$why" >&2
      fi
    fi
  fi

  # AN UNATTENDED RUN THAT CHANGED gate.sh NAMES ITS SECTIONS. check-push does
  # not run the gate suite on its own, so a stage whose last check is this one
  # and names no section would push a gate.sh change no local step tested —
  # the refusal `make check` makes through check-gate-suite, carried over to
  # this path. Goals alone do not count: what covers gate.sh is test-gate's
  # sections. A base object that is not here is left to tt_build, which ends 4
  # with the fetch to run; a base that is here but whose comparison fails counts
  # as changed, because reading an undecided comparison as unchanged is the
  # very gap this closes. items is never a stage's last check, so it does not
  # refuse.
  if [ "$verb" = run ] && [ -n "${CC_PIPELINE_RUN_ID:-}" ] && [ -z "$secs" ] && [ -n "$base" ] \
    && git cat-file -e "$base^{commit}" 2>/dev/null \
    && ! check_push_gate_unchanged "$base" "$commit"; then
    printf 'check-push: 무인 런에서 %s 를 바꾼 커밋은 시험할 절을 지명해야 한다 — CHECK_PUSH_SECTIONS=<id,...> 로 바꾼 축의 test-gate 절을 지명해 다시 부른다 (CHECK_PUSH_GOALS 만으로는 gate.sh 변경을 덮지 못한다. base %s 대비 변경을 판정하지 못한 경우도 바뀐 것으로 본다)\n' \
      "$CP_GATE_PATH" "$base" >&2
    return 2
  fi

  if [ -n "$rs" ] && ! check_push_resume_write "$rs" "$commit" "$base" "$rs_first" "$tries" "$cutl" "$(check_push_union "$prior" "$loadp")" "$conf"; then
    printf 'check-push: 경고 — 시도 기록 %s 를 쓰지 못했다. 이번 시도는 이어 돌릴 수 없다\n' "$rs" >&2
    rs=""
  fi

  trap 'check_push_exit "$?"' EXIT
  # An interrupt goes through the EXIT trap too, so the pool's jobs are stopped.
  trap 'exit 130' INT
  trap 'exit 143' TERM
  tt_clone || return 1
  if [ "$mode" = "merge" ]; then
    tt_build "$base" "$commit"
    rc=$?
    if [ "$rc" = 4 ]; then
      printf 'check-push: 객체 없음 — %s 가 이 저장소에 없다. git fetch --no-tags --refmap= origin refs/heads/%s (게이트 --surface 읽기 --reach 협업) 뒤 다시 돌린다\n' "$TT_MISSING_OBJ" "${CHECK_PUSH_BASE_BRANCH:-master}" >&2
      return 4
    fi
    [ "$rc" = 0 ] || { printf 'check-push: 시험할 트리를 만들지 못했다\n' >&2; return 1; }
    tt_base_added_ids "$base" "$commit"
    added="$TT_ADDED"
  else
    tt_checkout "$commit" || { printf 'check-push: 커밋 %s 을 임시 복제본에 꺼내지 못했다\n' "$commit" >&2; return 1; }
    TT_OUTCOME="안함"
    TT_TREE="$tree"
    TT_COMMIT="$commit"
    TT_CONFLICTS=""
  fi
  doubles=$(tt_doubles)
  if [ "$CP_REUSE" != 0 ]; then
    TT_REUSE=1
    TT_REUSE_GDIR="$gdir"
    TT_REUSE_COMMIT="$commit"
    TT_REUSE_BASE="$base"
  fi

  printf 'check-push: 시험 트리 — 합침=%s base=%s base출처=%s head=%s tree=%s 절=%s 목표=%s 절+베이스=%s fetch=%s 대역=%s fetch베이스=%s 시도=%s\n' \
    "$TT_OUTCOME" "$(tt_or_none "$base")" "$src" "$commit" "$TT_TREE" "$(tt_or_none "$secs")" "$(tt_or_none "$goals")" "$added" "$fetch" "$doubles" \
    "$fbase" "$(tt_or_none "$tries")"
  if [ "$TT_OUTCOME" = "충돌" ]; then
    printf 'check-push: 합침=충돌 %s — 합친 트리는 시험하지 않았다, CI 런 없음\n' "$(tt_or_none "$TT_CONFLICTS")"
  fi

  # The derivation: an undecided one is never read as an empty one.
  if ! check_push_derive "$mode" "$base" "$commit"; then
    check_push_cause_begin "$start"
    printf 'check-push: 유도 실패 — %s\n' "$CP_DERIVE_STAGE" >&2
    printf 'check-push: 커밋 %s 검사 실패 — 도장을 찍지 않는다\n' "$commit" >&2
    return 1
  fi
  if [ "$CP_DERIVED" = "판정불가" ]; then
    printf 'check-push: 유도 판정불가 — %s\n' "$CP_DERIVE_WHY"
  else
    printf 'check-push: 유도 목표 — 변경 파일 %s개, 유도 %s개: %s\n' \
      "$CP_CHANGED_N" "$(printf '%s' "$CP_DERIVED" | tr ',' '\n' | grep -c .)" "$(tt_or_none "$CP_DERIVED")"
    if [ "$CP_UNREAD_N" -gt 0 ]; then
      printf 'check-push: 유도 근거 없는 변경 파일 %s개 — %s\n' "$CP_UNREAD_N" "$CP_UNREAD"
    fi
    if [ "$CP_RELEASE_N" -gt 0 ]; then
      printf 'check-push: 릴리스 차이로 유도에서 뺀 변경 파일 %s개 — %s\n' "$CP_RELEASE_N" "$CP_RELEASE"
    fi
    goals=$(check_push_union "$goals" "$CP_DERIVED")
  fi

  tt_check_items "$secs" "$goals"
  rc=$?
  if [ "$rc" != 0 ]; then
    # Exit 1 is a failed check, so it is an attempt; exit 2 checked nothing.
    [ "$rc" != 1 ] || check_push_cause_begin "$start"
    printf '%s\n' "$TT_HINT" >&2
    return "$rc"
  fi
  check_push_cause_begin "$start"

  # A SATURATED HOST LEAVES NAMED ITEMS TO THE PULL REQUEST'S CI. An unattended
  # run (run and items) measures the host once here; when it is saturated and
  # the base branch's required checks were read, a section CHECK_PUSH_SECTIONS
  # names and a goal CHECK_PUSH_GOALS names that CI runs for this head as a
  # required check do not run here (check_push_sat_defers_section,
  # check_push_sat_defers_goal). An item a pass record lets skip its run is
  # reused rather than left. A derived goal stays with the rule below. A merge
  # that conflicts has no commit for CI to judge or run, so it leaves nothing.
  # A spot instance has the host to itself, so it is not measured.
  if [ -n "${CC_PIPELINE_RUN_ID:-}" ] && [ "${CC_CHECK_PUSH_SPOT:-}" = 1 ]; then
    satf="판정불가"
  elif [ -n "${CC_PIPELINE_RUN_ID:-}" ]; then
    check_push_saturation "$CP_SAT_THR"
    satf="$CP_SAT_FIELD"
    if [ "$CP_SAT" = "판정불가" ]; then
      printf 'check-push: 포화 판정불가 — %s\n' "$CP_SAT_WHY" >&2
    else
      printf 'check-push: 포화 — %s (%s)\n' "$CP_SAT_FIELD" "$CP_SAT" >&2
    fi
    if [ "$CP_SAT" = "포화" ] && [ "$TT_OUTCOME" = "충돌" ]; then
      printf 'check-push: 포화 위임 없음 — 베이스와의 합침이 충돌해 PR 의 CI 가 돌지 않는다 · 지명 항목은 로컬에서 돈다\n' >&2
    elif [ "$CP_SAT" = "포화" ]; then
      cand_s="$TT_SECTIONS"
      cand_g=""
      rest="${TT_GOALS:+$TT_GOALS,}"
      while [ -n "$rest" ]; do
        g="${rest%%,*}"
        rest="${rest#*,}"
        case ",$named," in *",$g,"*) cand_g="${cand_g:+$cand_g,}$g" ;; esac
      done
      reus=""
      if [ "$TT_JOBS" -gt 1 ] && { [ -n "$cand_s" ] || [ -n "$cand_g" ]; }; then
        reus=$(tt_reusable_items "$cand_s" "$cand_g")
      fi
      if [ -n "$cand_s" ] || [ -n "$cand_g" ]; then
        check_push_required_contexts
        if [ "$CP_REQ_OK" != 1 ]; then
          printf 'check-push: 포화 위임 없음 — %s · 지명 항목은 로컬에서 돈다\n' "$CP_SAT_WHY" >&2
        else
          check_push_sat_judge "$base" "$TT_COMMIT"
          CP_SJ_LINT=1
          CP_SJ_LINT_WHY=""
          if [ -n "$cand_g" ]; then
            if check_push_ci_covers "$base" "$TT_COMMIT"; then CP_SJ_LINT=0; else CP_SJ_LINT_WHY="$CP_CI_WHY"; fi
          fi
          keep=""
          rest="${TT_SECTIONS:+$TT_SECTIONS,}"
          while [ -n "$rest" ]; do
            g="${rest%%,*}"
            rest="${rest#*,}"
            case "
$reus
" in *"
절 $g
"*) keep="${keep:+$keep,}$g"; continue ;; esac
            if check_push_sat_defers_section "$g"; then
              printf 'check-push: CI 몫(포화) — 절 %s (%s)\n' "$g" "$CP_SAT_WHY" >&2
              cis="${cis:+$cis,}$g"
              continue
            fi
            keep="${keep:+$keep,}$g"
          done
          TT_SECTIONS="$keep"
          keep=""
          rest="${TT_GOALS:+$TT_GOALS,}"
          while [ -n "$rest" ]; do
            g="${rest%%,*}"
            rest="${rest#*,}"
            case ",$cand_g," in *",$g,"*) ;; *) keep="${keep:+$keep,}$g"; continue ;; esac
            case "
$reus
" in *"
목표 $g
"*) keep="${keep:+$keep,}$g"; continue ;; esac
            if check_push_sat_defers_goal "$g"; then
              printf 'check-push: CI 몫(포화) — %s (%s)\n' "$g" "$CP_SAT_WHY" >&2
              ci="${ci:+$ci,}$g"
              satg="${satg:+$satg,}$g"
              continue
            fi
            keep="${keep:+$keep,}$g"
          done
          TT_GOALS="$keep"
        fi
      fi
    fi
  fi

  # A GOAL THE BUDGET CUT TWICE ON THIS HEAD IS LEFT TO CI when CI runs it for
  # this head, and so is a run/ goal that only the derivation brought in and
  # nothing of the change holds here (check_push_ci_defers). Every goal left in
  # TT_GOALS is in the tested tree's REST goal list, because tt_check_items
  # refuses any other. items does not leave one out: recording its pass is what
  # items is for.
  if [ "$verb" = run ] && [ -n "$TT_GOALS" ]; then
    keep=""
    rest="$TT_GOALS,"
    while [ -n "$rest" ]; do
      g="${rest%%,*}"
      rest="${rest#*,}"
      [ -n "$g" ] || continue
      n=0
      [ -z "$cutl" ] || n=$(check_push_cut_count "$cutl" "$g")
      case "$n" in ''|*[!0-9]*) n=0 ;; esac
      if [ "$n" -ge 2 ]; then
        if check_push_ci_covers "$base" "$TT_COMMIT"; then
          printf 'check-push: CI 몫 — %s (이 커밋의 시도에서 시간 예산에 두 번 잘림, PR 의 rest-tests 가 돌린다)\n' "$g" >&2
          ci="${ci:+$ci,}$g"
          continue
        fi
        printf 'check-push: CI 몫 아님 — %s (시간 예산에 %s번 잘렸지만 %s) · 로컬에서 다시 돈다\n' "$g" "$n" "$CP_CI_WHY" >&2
      fi
      if check_push_ci_defers "$g" "$named" "$base" "$TT_COMMIT"; then
        printf 'check-push: CI 몫 — %s (유도로만 들어왔고 직접 대상이 바뀌지 않음, PR 의 rest-tests 가 돌린다)\n' "$g" >&2
        ci="${ci:+$ci,}$g"
        continue
      fi
      [ -z "$CP_DEFER_WHY" ] || printf 'check-push: 로컬 유도 — %s (%s)\n' "$g" "$CP_DEFER_WHY" >&2
      keep="${keep:+$keep,}$g"
    done
    TT_GOALS="$keep"
  fi
  # The count over every derived goal, whichever rule left one to CI. It never
  # says `CI 몫`: the lines that do name one goal each, and readers count them.
  if [ "$verb" = run ] && [ "$CP_DERIVED" != "판정불가" ]; then
    dn=0
    dm=0
    for g in $(printf '%s' "$CP_DERIVED" | tr ',' ' '); do
      dn=$((dn + 1))
      case ",$ci," in *",$g,"*) dm=$((dm + 1)) ;; esac
    done
    printf 'check-push: 유도 %s개 — 위임 %s개 · 로컬 %s개\n' "$dn" "$dm" "$((dn - dm))" >&2
  fi

  # Each step of the serial bundle waits for as many host-wide test slots as
  # its weight and runs under a foreground job shell, which measures it and
  # sends an interrupt on to make as TERM. The slots go back when it ends. A
  # step that holds slots, or started without one at the wait cap, passes
  # CC_TEST_SLOT_HELD=1 on, so nothing under it asks for a slot again.
  # check-cheap is an item like a goal: a recorded pass whose inputs this tree
  # keeps is reused, and otherwise it runs in a checkout of its own, made
  # before it waits for its slots, and its pass is recorded.
  # Past the deadline no step starts: it and every item after it are left.
  # A pooled unattended run judges a failed step where it fails: one the base
  # fails as well and CI runs again does not end the bundle. Any other ends it,
  # and what follows is the items the caller named, once, so the run still says
  # how they stand.
  if [ "$verb" = run ] && [ -n "${CC_PIPELINE_RUN_ID:-}" ] && [ "$TT_JOBS" -gt 1 ]; then judge=1; fi
  tt_slots_init
  for step in $steps; do
    if [ -n "$deadline" ] && [ "$(date +%s)" -ge "$deadline" ]; then
      cutstep="$step"
      break
    fi
    it=""
    rec=0
    if [ "$step" = check-cheap ]; then
      if tt_item_reuse "make:check-cheap"; then
        sdone="${sdone:+$sdone,}$step"
        continue
      fi
      tt_item_prepare cc "make:check-cheap"
      it="$TT_IT_DIR"
      rec="$TT_IT_REC"
    fi
    ts_slot_wait "단계 $step" "make:$step"
    got="$TS_GOT"
    how="$TS_MODE"
    key=$(ts_job_key "make:$step")
    [ -z "${TT_LOAD_LOG:-}" ] || tt_load_sample 시작
    t0=$(date +%s)
    (
      cd "${it:-$TT_WORK}" || exit 2
      if [ -n "$it" ]; then
        PATH="$it.shim:$PATH"
        unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_OBJECT_DIRECTORY GIT_ALTERNATE_OBJECT_DIRECTORIES GIT_COMMON_DIR
      fi
      tt_unset_callers
      if [ "$how" = exec ]; then exec "$make_bin" "$step"; fi
      CC_TEST_SLOT_HELD=1
      export CC_TEST_SLOT_HELD
      ts_job_shell fg "$key" "$make_bin" "$step"
    )
    rc=$?
    ts_release "$got"
    [ "$step" != check-cheap ] || tt_item_done "$it" "$rc" "make:check-cheap" "$rec"
    if [ "$rc" != 0 ]; then
      check_push_failed_note "$step"
      [ -z "${TT_LOAD_LOG:-}" ] || tt_load_sample 실패 "$step" "$t0"
      printf 'check-push: 실패 확정 — 단계 %s rc=%s\n' "$step" "$rc" >&2
      if [ "$judge" = 1 ]; then
        # A generator that died may leave half a README.md to the items below.
        [ "$step" != readme ] || tt_git checkout --quiet -- README.md 2>/dev/null
        check_push_unrelated "$step" "" "" "$base" "$commit" "$named" "$deadline"
        if [ -z "$CP_UR_STOP" ]; then
          check_push_excused "$step"
          sdone="${sdone:+$sdone,}$step"
          continue
        fi
      fi
      urstop="$step"
      stage="$step"
      break
    fi
    if [ "$step" = readme ] && ! tt_git diff --exit-code -- README.md; then
      check_push_failed_note readme
      [ -z "${TT_LOAD_LOG:-}" ] || tt_load_sample 실패 readme "$t0"
      printf 'check-push: README.md 가 생성 결과와 다르다 (make readme 뒤 커밋한다)\n' >&2
      printf 'check-push: 실패 확정 — 단계 readme (README.md 신선도)\n' >&2
      if [ "$judge" = 1 ]; then
        tt_git checkout --quiet -- README.md 2>/dev/null
        check_push_unrelated readme "" "" "$base" "$commit" "$named" "$deadline" fresh
      fi
      urstop="readme"
      stage="readme"
      break
    fi
    sdone="${sdone:+$sdone,}$step"
  done

  # The job pool stops at the deadline and, with fail-fast, at its first
  # failure. An unattended run drains instead of stopping at that failure: the
  # running jobs end and keep their pass records, the items the caller named
  # still start, and only the derived goals wait; the deadline still cuts them
  # all. Once the pool ended, its failures are judged, and when the base has
  # every one of them and CI runs it again the goals that waited go into
  # another pool under the same deadline. Interactive fail-fast stops the
  # running jobs. The CHECK_PUSH_JOBS=1 path runs the sections in one test-gate
  # call and the goals in one make, with no record a later attempt could reuse
  # and no result by item, so none of this reaches it. After a failed step that
  # ended the bundle the pool holds the named items alone.
  psecs="$TT_SECTIONS"
  pgoals="$TT_GOALS"
  if [ -n "$stage" ] && [ "$judge" = 1 ]; then
    pgoals=""
    for g in $(printf '%s' "$TT_GOALS" | tr ',' ' '); do
      case ",$named," in *",$g,"*) pgoals="${pgoals:+$pgoals,}$g" ;; esac
    done
  fi
  if [ -z "$cutstep" ] && { [ -z "$stage" ] || { [ "$judge" = 1 ] && [ -n "$psecs$pgoals" ]; }; }; then
    TT_FAIL_FAST="$ff"
    if [ "$TT_JOBS" -gt 1 ]; then
      TT_DEADLINE="$deadline"
    else
      TT_DEADLINE=""
      if [ -n "$deadline" ] && { [ -n "$TT_SECTIONS" ] || [ -n "$TT_GOALS" ]; }; then
        printf 'check-push: 경고 — CHECK_PUSH_JOBS=1 의 직렬 경로는 통과 기록이 없어 시간 예산 %s초를 절·목표에 적용하지 않는다\n' "$budget" >&2
      fi
    fi
    if [ "$judge" = 1 ] && [ "$ff" = 1 ]; then TT_FAIL_DRAIN=1; else TT_FAIL_DRAIN=0; fi
    if [ "$judge" = 1 ]; then TT_NAMED="$named"; else unset TT_NAMED; fi
    TT_FAIL_HOOK=check_push_failed_note
    while :; do
      tt_run_items "$psecs" "$pgoals"
      prc=$?
      pdone="$pdone${TT_DONE_ITEMS:+${pdone:+,}$TT_DONE_ITEMS}"
      if [ -z "$TT_FAILED" ]; then
        if [ "$prc" = 5 ]; then
          unfinished=1
        elif [ "$prc" != 0 ]; then
          istage="$(check_push_items_step "$psecs" "$pgoals")"
        fi
        break
      fi
      # On a spot instance a pool that failed without naming an item ran none:
      # it is neither excused nor recorded as anyone's failure, so accept reads
      # it as no answer. Judging it would find nothing to stop at and pass.
      if [ "${CC_CHECK_PUSH_SPOT:-}" = 1 ] && [ "$TT_JOBS" -gt 1 ] && [ -z "$TT_FAILED_SECTIONS$TT_FAILED_GOALS" ]; then
        istage="$TT_FAILED"
        unnamed=1
        break
      fi
      if [ "$judge" = 0 ]; then
        istage="$TT_FAILED"
        break
      fi
      check_push_unrelated "" "$TT_FAILED_GOALS" "$TT_FAILED_SECTIONS" "$base" "$commit" "$named" "$deadline"
      if [ -n "$CP_UR_STOP" ]; then
        # What is 무관 stays excused beside what is not.
        check_push_excused "$(check_push_minus "$TT_FAILED_GOALS,$TT_FAILED_SECTIONS" "$CP_UR_STOP")"
        urstop=$(check_push_union "$urstop" "$CP_UR_STOP")
        istage="$TT_FAILED"
        break
      fi
      check_push_excused "$TT_FAILED_GOALS"
      [ -n "$TT_UNFINISHED_GOALS$TT_UNFINISHED_SECTIONS" ] || break
      if [ -n "$deadline" ] && [ "$(date +%s)" -ge "$deadline" ]; then
        unfinished=1
        break
      fi
      # Every failed goal has ended, so what is left is always fewer.
      pn=$(printf '%s' "$pgoals" | tr ',' '\n' | grep -c .)
      if [ -n "$TT_UNFINISHED_SECTIONS" ] || [ "$(printf '%s' "$TT_UNFINISHED_GOALS" | tr ',' '\n' | grep -c .)" -ge "$pn" ]; then
        istage="$TT_FAILED"
        break
      fi
      psecs=""
      pgoals="$TT_UNFINISHED_GOALS"
    done
    TT_FAIL_HOOK=""
    if [ "$judge" = 0 ] && [ -n "$istage" ] && [ "$unnamed" = 0 ]; then
      check_push_failed_parts "$istage"
      urstop=$(check_push_union "$CP_FAILED_SECTIONS" "$CP_FAILED_GOALS")
    fi
    if [ -n "$rs" ] && [ -n "${TT_CUT_GOALS:-}" ]; then
      cutl=$(check_push_cut_bump "$cutl" "$TT_CUT_GOALS")
      check_push_resume_write "$rs" "$commit" "$base" "$rs_first" "$tries" "$cutl" "$(check_push_union "$prior" "$loadp,$pend")" "$conf" \
        || printf 'check-push: 경고 — 시도 기록 %s 에 잘린 목표를 적지 못했다\n' "$rs" >&2
    fi
    if [ -z "$stage" ]; then
      stage="$istage"
      istage=""
    fi
  fi

  # UNFINISHED: the budget left items that did not end, and nothing failed.
  # What ended includes what was reused from a record; what is left is the
  # step the deadline kept from starting and everything after it, or the
  # pool's jobs that were stopped or never started.
  if [ -z "$stage" ] && { [ -n "$cutstep" ] || [ "$unfinished" = 1 ]; }; then
    if [ -n "$cutstep" ]; then
      left=""
      rest=0
      for step in $steps; do
        [ "$step" != "$cutstep" ] || rest=1
        [ "$rest" = 0 ] || left="${left:+$left,}$step"
      done
      [ -z "$TT_SECTIONS" ] || left="$left,$TT_SECTIONS"
      [ -z "$TT_GOALS" ] || left="$left,$TT_GOALS"
    else
      sdone="$sdone${pdone:+${sdone:+,}$pdone}"
      left="$TT_UNFINISHED_SECTIONS"
      [ -z "$TT_UNFINISHED_GOALS" ] || left="${left:+$left,}$TT_UNFINISHED_GOALS"
    fi
    if [ "$verb" = items ]; then
      printf 'check-push: items 미완(시간 예산 %s초) · 끝난 항목 %s · 남은 항목 %s · 시도 %s\n' \
        "$budget" "$(tt_or_none "$sdone")" "$(tt_or_none "$left")" "$(tt_or_none "$tries")" >&2
    else
      printf 'check-push: 판정 — 미완(시간 예산 %s초) · 끝난 항목 %s · 남은 항목 %s · 시도 %s\n' \
        "$budget" "$(tt_or_none "$sdone")" "$(tt_or_none "$left")" "$(tt_or_none "$tries")" >&2
    fi
    printf 'check-push: 같은 명령으로 다시 띄우면 끝난 항목은 기록으로 건너뛴다 (베이스 %s 유지)\n' "$(tt_or_none "$base")" >&2
    return 5
  fi

  if [ "$verb" = items ]; then
    if [ -n "$stage" ]; then
      printf 'check-push: items 실패 — 단계=%s, 실패한 항목은 기록하지 않았다. 도장은 건드리지 않는다\n' "$stage" >&2
      return 1
    fi
    printf 'check-push: items 통과 — 커밋 %s (시험 트리 %s) 의 통과를 기록했다 (재사용=%s 재사용절=%s). 도장은 건드리지 않는다\n' \
      "$commit" "$TT_TREE" "$(tt_or_none "$TT_REUSED")" "$(check_push_reused_sections)"
    if [ -n "$cis$satg" ]; then
      printf 'check-push: CI 몫(포화)으로 돌리지 않아 기록하지 않은 항목 — 절 %s · 목표 %s (뒤의 run 이 다시 판정한다)\n' \
        "$(tt_or_none "$cis")" "$(tt_or_none "$satg")"
    fi
    return 0
  fi

  # A failed step and the named items that failed after it are two stages.
  if [ -n "$stage" ]; then
    check_push_cause_close 1
    for st in "$stage" "$istage"; do
      [ -n "$st" ] || continue
      case "$TT_OUTCOME" in
        합침|조상)
          printf 'check-push: 합친 트리 실패 — base=%s 단계=%s\n' "$base" "$st" >&2
          check_push_merged_rerun_line "$st" "$commit" >&2
          # The cause line names only the failed step's items and runs them on
          # the base alone, in a pool as wide as this run's, so nothing this
          # tree already failed or passed is run again. After a failure the
          # load explains, a comparison with the base would call it a branch
          # defect, so the command is not offered.
          case "$CP_CAUSE/$st" in
            부하/*) ;;
            */절=*|*/목표=*)
              check_push_failed_parts "$st"
              printf 'check-push: 원인 판정 (게이트 --surface 트리밖쓰기 --reach 런로컬) — bash scripts/test-tree.sh base-verdict --base %s --head %s --expect %s%s%s --jobs %s\n' \
                "$base" "$commit" "$TT_TREE" "${CP_FAILED_SECTIONS:+ --sections $CP_FAILED_SECTIONS}" "${CP_FAILED_GOALS:+ --goals $CP_FAILED_GOALS}" "$TT_JOBS" >&2
              if [ "$TT_JOBS" = 1 ]; then
                printf 'check-push: CHECK_PUSH_JOBS=1 의 실패 단계는 목록 전체를 이름 댄다 — 원인 판정의 브랜치 결함 항목에는 이 트리에서 통과한 항목이 섞일 수 있다\n' >&2
              fi
              ;;
          esac
          ;;
        *)
          printf 'check-push: 실패 — 단계=%s\n' "$st" >&2
          check_push_rerun_line "$st" >&2
          ;;
      esac
    done
    case "$TT_OUTCOME" in 합침|조상) tt_base_status_line "check-push" "$base" >&2 ;; esac
    check_push_failed_note "$urstop"
    check_push_verdict_file "$commit" 멈춤
    printf 'check-push: 커밋 %s 검사 실패 — 도장을 찍지 않는다\n' "$commit" >&2
    return 1
  fi

  if [ "$mode" = "head" ] && [ -f "$stamp" ]; then
    old=$(check_push_field "$stamp" "합침")
    if [ -n "$old" ] && [ "$old" != "안함" ] && check_push_place_ok "$stamp"; then
      printf 'check-push: 통과 — 트리 %s 에는 합친 트리 도장(합침=%s)이 이미 있어 head 모드 도장으로 바꾸지 않는다\n' "$tree" "$old"
      return 0
    fi
  fi
  # The items that failed under load alone and passed now. One left to CI, or
  # kept back for the macOS part, did not run here, so it is neither; one no
  # check of this run covers stays an earlier failure.
  check_push_load_passed "$(printf '%s' "$steps" | tr ' ' ','),$TT_SECTIONS,$TT_GOALS" "$ci,$cis,$kept"
  body=$(
    printf 'v=2\n'
    printf 'commit=%s\n' "$commit"
    printf 'at=%s\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)"
    printf 'bash=%s\n' "$BASH_VERSION"
    printf '합침=%s\n' "$TT_OUTCOME"
    printf 'base=%s\n' "$(tt_or_none "$base")"
    printf 'base출처=%s\n' "$src"
    printf 'fetch=%s\n' "$fetch"
    printf 'tested_tree=%s\n' "$TT_TREE"
    printf 'sections=%s\n' "$(tt_or_none "$TT_SECTIONS")"
    printf 'goals=%s\n' "$(tt_or_none "$TT_GOALS")"
    printf '절+베이스=%s\n' "$added"
    printf '충돌경로=%s\n' "$(tt_or_none "$TT_CONFLICTS")"
    printf '대역=%s\n' "$doubles"
    printf '병렬=%s\n' "$TT_JOBS_USED"
    printf '자리대기=%s\n' "$TS_WAIT_TOTAL"
    if [ "$CP_REUSE" = 0 ]; then
      printf '재사용=꺼짐\n'
    else
      printf '재사용=%s\n' "$(tt_or_none "$TT_REUSED")"
    fi
    printf '재사용절=%s\n' "$(check_push_reused_sections)"
    if [ "$budget" = 0 ]; then printf '시간예산=꺼짐\n'; else printf '시간예산=%s\n' "$budget"; fi
    printf '시도=%s\n' "$(tt_or_none "$tries")"
    printf 'CI몫=%s\n' "$(tt_or_none "$ci")"
    printf 'fetch베이스=%s\n' "$fbase"
    printf '유도목표=%s\n' "$(tt_or_none "$CP_DERIVED")"
    printf '유도없음=%s\n' "$CP_UNREAD_N"
    printf '유도릴리스=%s\n' "$(tt_or_none "$(printf '%s' "$CP_RELEASE" | tr ' ' ',')")"
    if [ -n "${CC_PIPELINE_RUN_ID:-}" ]; then
      printf '포화=%s\n' "$satf"
      printf 'CI몫절=%s\n' "$(tt_or_none "$cis")"
    fi
    printf '무관실패=%s\n' "$(tt_or_none "$ur")"
    printf '앞선실패=%s\n' "$(tt_or_none "$prior")"
    [ -z "$lpass" ] || printf '부하실패=%s\n' "$lpass"
    printf '장소=맥\n기계=%s\n실행id=없음\n요청해시=없음\n이미지=없음\n도구=없음\n맥몫=없음\n' "$(uname -sm)"
  )
  check_push_stamp_put "$stamp" "$body" || return 1
  # The head passed: its attempts are over.
  [ -z "$rs" ] || rm -f "$rs"
  check_push_verdict_file "$commit" "${ur:+무관통과}"
  printf 'check-push: 통과 — 커밋 %s (트리 %s) 에 도장을 찍었다\n' "$commit" "$tree"
  check_push_excused_lines "$ur" "$prior" "$lpass"
}

# What a pass carries along, one line each when there is any: the failures the
# base has too ($1), the items earlier attempts of the same commit failed on
# ($2), which a pass alone does not clear, and those that failed on a saturated
# host only ($3), which it does.
check_push_excused_lines() {
  [ -z "$1" ] || [ "$1" = "없음" ] || printf 'check-push: 무관 실패 — %s (base 에서도 같은 실패이고 PR 의 CI 가 다시 돌린다)\n' "$1"
  [ -z "$2" ] || [ "$2" = "없음" ] || printf 'check-push: 앞선 실패 — %s (같은 커밋의 앞선 시도가 여기서 실패했다)\n' "$2"
  [ -z "$3" ] || printf 'check-push: 부하 실패 뒤 통과 — %s\n' "$3"
}

# 0 when this machine takes the place stamp $1 was tested at. A stamp a remote
# host sent back (원격=있음) and one from before the place was written are taken
# as they are; one of this kind of machine (장소=맥) must name the machine
# `uname -sm` answers here, and one a spot instance earned must carry what
# identifies that instance. Anything else is refused. 1 leaves the field that
# does not hold in CP_PLACE_WHY.
check_push_place_ok() {
  local place f v here
  CP_PLACE_WHY=""
  [ "$(check_push_field "$1" 원격)" != "있음" ] || return 0
  grep -q '^장소=' "$1" || return 0
  place=$(check_push_field "$1" 장소)
  case "$place" in
    맥)
      here=$(uname -sm)
      v=$(check_push_field "$1" 기계)
      [ "$v" != "$here" ] || return 0
      CP_PLACE_WHY="기계=${v:-(필드 없음)} 가 이 기계($here)가 아니다"
      ;;
    스팟)
      for f in 실행id 요청해시 이미지 도구; do
        v=$(check_push_field "$1" "$f")
        if [ -z "$v" ] || [ "$v" = "없음" ]; then
          CP_PLACE_WHY="스팟 도장에 $f 값이 없다"
          return 1
        fi
      done
      return 0
      ;;
    *) CP_PLACE_WHY="모르는 장소=$place" ;;
  esac
  return 1
}

# Where stamp $1 was tested, in one line.
check_push_place_line() {
  local place mach
  place=$(check_push_field "$1" 장소)
  mach=$(check_push_field "$1" 기계)
  if [ "$(check_push_field "$1" 원격)" = "있음" ]; then place="원격"; fi
  if [ "$place" = "원격" ]; then
    printf 'check-push: 장소 — 원격 · 기계 %s · 맥몫 %s\n' "$(tt_or_none "$mach")" "$(tt_or_none "$(check_push_field "$1" 맥몫)")"
  elif [ "$place" = "스팟" ]; then
    printf 'check-push: 장소 — 스팟 · 기계 %s · 실행id %s · 맥몫 %s\n' "$(tt_or_none "$mach")" \
      "$(tt_or_none "$(check_push_field "$1" 실행id)")" "$(tt_or_none "$(check_push_field "$1" 맥몫)")"
  else
    printf 'check-push: 장소 — %s · 기계 %s\n' "${place:-맥}" "$(tt_or_none "$mach")"
  fi
}

check_push_verify() {
  local tree gdir stamp v f
  tree=$(git rev-parse --verify --quiet 'HEAD^{tree}') || {
    printf 'check-push: HEAD 트리를 읽지 못했다\n' >&2
    return 1
  }
  gdir=$(check_push_common_dir) || {
    printf 'check-push: 공통 git 디렉터리를 읽지 못했다\n' >&2
    return 1
  }
  stamp="$gdir/cc-cmds-check-push/$tree"
  if [ ! -f "$stamp" ]; then
    printf 'check-push: 현재 HEAD 트리 %s 의 도장이 없다 — make check-push 를 먼저 돌린다\n' "$tree" >&2
    return 1
  fi
  v=$(check_push_field "$stamp" v)
  if [ "$v" != 2 ]; then
    if [ -n "${CC_PIPELINE_RUN_ID:-}" ]; then
      printf 'check-push: 무인 런은 v1 도장을 받지 않는다 — 트리 %s 는 합친 트리를 시험한 기록이 없다\n' "$tree" >&2
      return 1
    fi
    printf 'check-push: 도장 있음 — 트리 %s\n' "$tree"
    printf 'check-push: 기록 없음(v1 도장)\n'
    return 0
  fi
  printf 'check-push: 도장 있음 — 트리 %s\n' "$tree"
  printf 'check-push: 시험 트리 — 합침=%s base=%s base출처=%s head=%s tree=%s 절=%s 목표=%s 절+베이스=%s fetch=%s 대역=%s\n' \
    "$(check_push_field "$stamp" 합침)" "$(check_push_field "$stamp" base)" "$(check_push_field "$stamp" base출처)" \
    "$(check_push_field "$stamp" commit)" "$(check_push_field "$stamp" tested_tree)" "$(check_push_field "$stamp" sections)" \
    "$(check_push_field "$stamp" goals)" "$(check_push_field "$stamp" 절+베이스)" "$(check_push_field "$stamp" fetch)" \
    "$(check_push_field "$stamp" 대역)"
  check_push_place_line "$stamp"
  if ! check_push_place_ok "$stamp"; then
    printf 'check-push: 이 도장의 장소를 받지 않는다 — %s. 이 기계에서 bash scripts/check-push.sh run 을 다시 돌린다\n' "$CP_PLACE_WHY" >&2
    return 1
  fi
  # A goal left to CI is said, not refused: the pull request's rest-tests runs it.
  f=$(check_push_field "$stamp" CI몫)
  if [ -n "$f" ] && [ "$f" != "없음" ]; then
    printf 'check-push: CI 몫 — %s (로컬에서 돌리지 않았다)\n' "$f"
  fi
  # So is a section a saturated host left to the pull request's gate workflow.
  f=$(check_push_field "$stamp" CI몫절)
  if [ -n "$f" ] && [ "$f" != "없음" ]; then
    printf 'check-push: CI 몫 절 — %s (로컬에서 돌리지 않았다)\n' "$f"
  fi
  # All are said and refuse nothing; a stamp without the fields has none.
  check_push_excused_lines "$(check_push_field "$stamp" 무관실패)" "$(check_push_field "$stamp" 앞선실패)" "$(check_push_field "$stamp" 부하실패)"
  if [ -n "${CC_PIPELINE_RUN_ID:-}" ]; then
    f=$(check_push_field "$stamp" 합침)
    case "$f" in
      합침|조상|충돌) ;;
      *) printf 'check-push: 무인 런은 합친 트리를 시험하지 않은 도장(합침=%s)을 받지 않는다\n' "$f" >&2; return 1 ;;
    esac
    f=$(check_push_field "$stamp" base출처)
    if [ "$f" = "지정" ]; then
      printf 'check-push: 무인 런은 CHECK_PUSH_BASE 로 base 를 지정한 도장을 받지 않는다\n' >&2
      return 1
    fi
    f=$(check_push_field "$stamp" 대역)
    if [ "$f" != "없음" ]; then
      printf 'check-push: 무인 런은 대역으로 돈 도장(대역=%s)을 받지 않는다\n' "$f" >&2
      return 1
    fi
  fi
  return 0
}

# --- a run on a spot instance ------------------------------------------------

# The run of an instance (CC_CHECK_PUSH_SPOT=1): it leaves what accept reads in
# .cc-check-push-spot of the worktree, which it empties first. `stamp` is a copy
# of the stamp this run wrote, there after a pass only. `report` is there after
# every run a signal did not cut, the ones refused before a check included,
# because the exit code is taken here and not in the exit trap.
check_push_spot_run() {
  local top d="" rc commit tree gdir f items=""
  if top=$(git rev-parse --show-toplevel 2>/dev/null) && [ -n "$top" ]; then
    d="$top/$CP_SPOT_DIR"
    rm -rf "$d"
  fi
  CP_VERDICT=""
  check_push_run run
  rc=$?
  [ -n "$d" ] && mkdir -p "$d" || return "$rc"
  if commit=$(git rev-parse --verify --quiet HEAD) && tree=$(git rev-parse --verify --quiet 'HEAD^{tree}') \
    && gdir=$(check_push_common_dir); then
    f="$gdir/$CP_RESUME_DIR/$commit"
    if [ -f "$f" ]; then items=$(check_push_field "$f" 실패항목); fi
    [ "$rc" != 0 ] || cp "$gdir/cc-cmds-check-push/$tree" "$d/stamp"
  fi
  printf 'v=1\n종료코드=%s\n실패항목=%s\n판정=%s\n%send=v1\n' "$rc" "$items" "$CP_VERDICT" "$CP_UR_LINES" > "$d/report"
  return "$rc"
}

# --- request -----------------------------------------------------------------

# The item list $1 as a sorted set, comma-joined; 없음 is the empty one.
check_push_set() {
  [ "$1" != "없음" ] || return 0
  printf '%s\n' "$1" | tr ',' '\n' | grep . | LC_ALL=C sort -u | paste -sd, -
}

# Why nothing is sent.
check_push_request_no() {
  printf 'check-push: 스팟에 보내지 않는다 — %s\n' "$1" >&2
}

# 0 when `env =` globs of the block of repository $1 in the registration file
# let every CHECK_PUSH_ name through. The front end drops a leading assignment
# it may not send without saying so, so a command read back from the request
# is whole only then.
check_push_request_globs() {
  local f="${XDG_CONFIG_HOME:-$HOME/.config}/cc-cmds/spot-repos.conf" ln in=0 globs="" n g ok
  { [ -f "$f" ] && [ -r "$f" ]; } || return 1
  while IFS= read -r ln || [ -n "$ln" ]; do
    ln="${ln#"${ln%%[![:space:]]*}"}"
    ln="${ln%"${ln##*[![:space:]]}"}"
    case "$ln" in
      ''|'#'*) ;;
      '['*']') if [ "$ln" = "[$1]" ]; then in=1; else in=0; fi ;;
      env[[:space:]=]*)
        [ "$in" = 1 ] || continue
        g="${ln#*=}"
        globs="$globs${g#"${g%%[![:space:]]*}"}"$'\n'
        ;;
    esac
  done < "$f"
  for n in $CP_NAMES; do
    ok=0
    while IFS= read -r g; do
      [ -n "$g" ] || continue
      # shellcheck disable=SC2254
      case "CHECK_PUSH_$n" in $g) ok=1 ;; esac
    done <<EOF
$globs
EOF
    [ "$ok" = 1 ] || return 1
  done
  return 0
}

# Takes the word $1 (`CHECK_PUSH_<name>=<value>`) of the command into the
# caller's rq_<name>. 1 with the reason said for a name check-push does not read
# and for a value that would name the base.
check_push_request_word() {
  local n="${1%%=*}" v="${1#*=}"
  case " $CP_NAMES " in
    *" ${n#CHECK_PUSH_} "*) ;;
    *) check_push_request_no "명령에 적힌 $(printf %q "$n") 는 check-push 가 읽는 이름이 아니다"; return 1 ;;
  esac
  check_push_request_value "${n#CHECK_PUSH_}" "$v" || return 1
  printf -v "rq_${n#CHECK_PUSH_}" '%s' "$v"
}

# 0 when the value $2 of the name $1 can be written into a request.
check_push_request_value() {
  case "$2" in
    *'$'*) check_push_request_no "CHECK_PUSH_$1 의 값에 \$ 가 있어 그 값을 정할 수 없다"; return 1 ;;
  esac
  case "$1" in
    BASE) [ -z "$2" ] || { check_push_request_no "CHECK_PUSH_BASE 로 베이스를 지정한 실행은 보내지 않는다"; return 1; } ;;
    SECTIONS|GOALS) ;;
    *) case "$2" in *[[:cntrl:]]*) check_push_request_no "CHECK_PUSH_$1 의 값에 제어 문자가 있다"; return 1 ;; esac ;;
  esac
  return 0
}

# Fills the request the front end wrote in CC_SPOT_REQUEST with what this check
# is to test. The arguments are the original command, when the registration
# passes it on. 0 filled, 3 nothing a Linux instance can test, 4 no usable
# base, 2 anything else that is not sent; the request file and the stamps
# change only on 0. It never fetches: a stale base ends 4.
check_push_request() {
  local dir="${CC_SPOT_REQUEST:-}" f id repo commit tree gdir ln a n v i k rc form
  local rq_BASE="" rq_BASE_BRANCH="" rq_SECTIONS="" rq_GOALS="" rq_JOBS="" rq_REUSE="" rq_BUDGET_SECS="" rq_FAIL_FAST="" rq_SATURATION_PERMILLE=""
  local sent=() cmd=() nsent=0 lead slead branch base secs named goals verb=run budget ff share="없음" budout
  local head="" art="" env="" arg="" vals="" nl=$'\n' tab=$'\t' cr=$'\r'
  unset CC_CHECK_PUSH_SPOT
  f="$dir/request"
  if [ -z "$dir" ] || [ ! -f "$f" ] || [ ! -r "$f" ]; then
    check_push_request_no "CC_SPOT_REQUEST 의 요청 파일을 읽지 못했다"
    return 2
  fi
  id=$(check_push_field "$f" id)
  repo=$(check_push_field "$f" repo)
  commit=$(check_push_field "$f" commit)
  tree=$(check_push_field "$f" tree)
  if [ -z "$id" ] || [ -z "$repo" ] || ! tt_is_sha "$commit" || ! tt_is_sha "$tree"; then
    check_push_request_no "요청 파일의 id·repo·commit·tree 를 읽지 못했다"
    return 2
  fi

  # THE COMMAND. The request's own words are the command with the leading
  # assignments the front end may not send left out, and nothing else.
  while IFS= read -r ln; do
    case "$ln" in arg=*) ;; *) continue ;; esac
    a="${ln#arg=}"
    a=${a//[%]20/ }
    a=${a//[%]09/$tab}
    a=${a//[%]0A/$nl}
    a=${a//[%]0D/$cr}
    sent[nsent]=${a//[%]25/%}
    nsent=$((nsent + 1))
  done < "$f"
  if [ "$#" -gt 0 ]; then
    cmd=("$@")
    lead=0
    while [ "$lead" -lt "$#" ] && [[ "${cmd[$lead]}" =~ ^[A-Za-z_][A-Za-z0-9_]*= ]]; do lead=$((lead + 1)); done
    slead=$((nsent - ($# - lead)))
    rc=0
    [ "$slead" -ge 0 ] || rc=1
    i=0
    k=0
    while [ "$rc" = 0 ] && [ "$i" -lt "$slead" ]; do
      while [ "$k" -lt "$lead" ] && [ "${cmd[$k]}" != "${sent[$i]}" ]; do k=$((k + 1)); done
      [ "$k" -lt "$lead" ] || rc=1
      k=$((k + 1))
      i=$((i + 1))
    done
    k="$lead"
    while [ "$rc" = 0 ] && [ "$k" -lt "$#" ]; do
      [ "${cmd[$k]}" = "${sent[$((slead + k - lead))]}" ] || rc=1
      k=$((k + 1))
    done
    if [ "$rc" != 0 ]; then
      check_push_request_no "요청의 arg 줄이 받은 명령과 다르다"
      return 2
    fi
  else
    if ! check_push_request_globs "$repo"; then
      check_push_request_no "등록 파일의 $repo 블록에 CHECK_PUSH_ 이름을 모두 덮는 env 줄(env = CHECK_PUSH_*)이 없어, 명령에서 빠진 값이 있는지 알 수 없다"
      return 2
    fi
    cmd=(${sent[@]+"${sent[@]}"})
  fi

  # Precedence: the environment, over it the leading assignments, over them the
  # make command line, as the command itself would read them.
  for n in $CP_NAMES; do
    k="CHECK_PUSH_$n"
    v="${!k:-}"
    check_push_request_value "$n" "$v" || return 2
    printf -v "rq_$n" '%s' "$v"
  done
  i=0
  n="${#cmd[@]}"
  while [ "$i" -lt "$n" ] && [[ "${cmd[$i]}" =~ ^CHECK_PUSH_[A-Za-z0-9_]*= ]]; do
    check_push_request_word "${cmd[$i]}" || return 2
    i=$((i + 1))
  done
  form=""
  if [ $((n - i)) -ge 2 ] && [ "${cmd[$i]}" = make ] && [ "${cmd[$((i + 1))]}" = check-push ]; then
    form="make"
    i=$((i + 2))
    while [ "$i" -lt "$n" ] && [[ "${cmd[$i]}" =~ ^CHECK_PUSH_[A-Za-z0-9_]*= ]]; do
      check_push_request_word "${cmd[$i]}" || return 2
      i=$((i + 1))
    done
  elif [ $((n - i)) -ge 3 ] && [ "${cmd[$i]}" = bash ] && [ "${cmd[$((i + 1))]}" = scripts/check-push.sh ] && [ "${cmd[$((i + 2))]}" = run ]; then
    form="bash"
    i=$((i + 3))
  fi
  if [ -z "$form" ] || [ "$i" -lt "$n" ]; then
    check_push_request_no "명령의 모양을 읽지 못했다 — [CHECK_PUSH_이름=값…] make check-push [CHECK_PUSH_이름=값…] 이나 [CHECK_PUSH_이름=값…] bash scripts/check-push.sh run 만 보낸다"
    return 2
  fi
  secs=$(check_push_norm_items "$rq_SECTIONS")
  named=$(check_push_norm_items "$rq_GOALS")
  CP_JOBS="${rq_JOBS:-4}"
  CP_REUSE="${rq_REUSE:-1}"
  CP_BUDGET="$rq_BUDGET_SECS"
  CP_FAIL_FAST="$rq_FAIL_FAST"
  CP_SAT_THR="${rq_SATURATION_PERMILLE:-1500}"
  check_push_settings || return 2
  budout="$budget"
  if [ -z "$rq_BUDGET_SECS" ] || [ "$budout" = 0 ] || [ "$budout" -gt "$CP_SPOT_BUDGET" ]; then budout="$CP_SPOT_BUDGET"; fi

  branch="${rq_BASE_BRANCH:-master}"
  tt_base_from_fetch_head "$branch"
  rc=$?
  case "$rc" in 0) ;; 4) return 4 ;; *) return 2 ;; esac
  base="$TT_BASE"
  if ! git cat-file -e "$base^{commit}" 2>/dev/null; then
    check_push_request_no "베이스 $base 가 이 저장소에 없다"
    return 4
  fi
  if [ -z "$secs" ] && ! check_push_gate_unchanged "$base" "$commit"; then
    check_push_request_no "$CP_GATE_PATH 를 바꾼 커밋은 절을 지명해야 check-push 가 테스트한다"
    return 2
  fi
  gdir=$(check_push_common_dir) || { check_push_request_no "공통 git 디렉터리를 읽지 못했다"; return 2; }

  trap 'check_push_exit "$?"' EXIT
  trap 'exit 130' INT
  trap 'exit 143' TERM
  check_push_judge_reset
  check_push_spot_items "$base" "$commit" "$secs" "$named" || { check_push_request_no "$CP_SPOT_WHY"; return 2; }
  if [ "$CP_MAC_SECTIONS|$CP_MAC_GOALS" = "$TT_SECTIONS|$TT_GOALS" ]; then
    check_push_request_no "macOS 밖에서 테스트할 절도 목표도 없다"
    return 3
  fi
  [ -z "$CP_MAC_SECTIONS$CP_MAC_GOALS" ] || share="있음"

  # What the front end fixed stays byte for byte; its CHECK_PUSH_* and
  # CC_PIPELINE_* variables give way to the ones decided here.
  while IFS= read -r ln || [ -n "$ln" ]; do
    case "$ln" in
      base=*) head="${head}base=$base"$'\n' ;;
      base_branch=*) head="${head}base_branch=$branch"$'\n' ;;
      budget_secs=*) head="${head}budget_secs=4800"$'\n' ;;
      undecided_exit=*) if [ "$form" = bash ]; then head="${head}undecided_exit=5,4,2"$'\n'; else head="${head}undecided_exit=5,4"$'\n'; fi ;;
      mac_share=*) head="${head}mac_share=$share"$'\n' ;;
      "artifact=$CP_SPOT_DIR/stamp"|"artifact=$CP_SPOT_DIR/report") ;;
      artifact=*) art="$art$ln"$'\n' ;;
      env=CHECK_PUSH_*|env=CC_PIPELINE_*|env=CC_CHECK_PUSH_*) ;;
      env=*) env="$env$ln"$'\n' ;;
      arg=*) arg="$arg$ln"$'\n' ;;
      hook.*|end=*) ;;
      *) head="$head$ln"$'\n' ;;
    esac
  done < "$f"
  rq_SECTIONS="$secs"
  rq_GOALS="$named"
  rq_BUDGET_SECS="$budout"
  for n in $CP_NAMES; do
    k="rq_$n"
    [ "$n" != BASE ] && [ -n "${!k}" ] || continue
    vals="${vals}env=CHECK_PUSH_$n=${!k}"$'\n'
  done
  if ! CP_TMP_STAMP=$(mktemp "$dir/.request.XXXXXX") \
    || ! printf '%s%sartifact=%s/stamp\nartifact=%s/report\n%senv=CC_PIPELINE_RUN_ID=%s\nenv=CC_CHECK_PUSH_SPOT=1\n%s%shook.sections=%s\nhook.goals=%s\nhook.jobs=%s\nhook.reuse=%s\nhook.budget=%s\nhook.form=%s\nend=v1\n' \
      "$head" "$art" "$CP_SPOT_DIR" "$CP_SPOT_DIR" "$env" "${CC_PIPELINE_RUN_ID:-$id}" "$vals" "$arg" \
      "$(tt_or_none "$secs")" "$(tt_or_none "$named")" "$CP_JOBS" "$CP_REUSE" "$budout" "$form" > "$CP_TMP_STAMP" \
    || ! mv -f "$CP_TMP_STAMP" "$f"; then
    check_push_request_no "요청 파일을 쓰지 못했다"
    return 2
  fi
  CP_TMP_STAMP=""
  # From here a pass of the same tree has to come from this request.
  rm -f "$gdir/cc-cmds-check-push/$tree"
  printf 'check-push: 스팟에 보낸다 — 커밋=%s base=%s 절=%s 목표=%s 유도목표=%s macOS 항목=%s\n' "$commit" "$base" \
    "$(tt_or_none "$secs")" "$(tt_or_none "$named")" "$(tt_or_none "$CP_DERIVED")" \
    "$(tt_or_none "$(check_push_union "$CP_MAC_SECTIONS" "$CP_MAC_GOALS")")"
  return 0
}

# The tree a spot check of commit $2 on base $1 tests, built here in a clone, and
# the items it has: TT_SECTIONS and TT_GOALS hold the sections $3, the named
# goals $4 and the derived ones, CP_DERIVED the derived ones, CP_MAC_SECTIONS and
# CP_MAC_GOALS those only a macOS host runs in full. 1 with the reason in
# CP_SPOT_WHY.
check_push_spot_items() {
  CP_SPOT_WHY="임시 복제본에서 시험할 트리를 만들지 못했다"
  tt_clone || return 1
  tt_build "$1" "$2" || return 1
  if ! check_push_derive merge "$1" "$2"; then
    CP_SPOT_WHY="목표를 유도하지 못했다 — $CP_DERIVE_STAGE"
    return 1
  fi
  if [ "$CP_DERIVED" = "판정불가" ]; then
    CP_SPOT_WHY="유도 판정불가 — $CP_DERIVE_WHY"
    return 1
  fi
  if ! tt_check_items "$3" "$(check_push_union "$4" "$CP_DERIVED")"; then
    CP_SPOT_WHY="$TT_HINT"
    return 1
  fi
  if ! check_push_mac_items "$TT_SECTIONS" "$TT_GOALS"; then
    CP_SPOT_WHY="$CP_MAC_WHY"
    return 1
  fi
  return 0
}

# --- accept ------------------------------------------------------------------

check_push_sha256() {
  if command -v shasum > /dev/null 2>&1; then shasum -a 256 < "$1" | cut -d' ' -f1
  elif command -v sha256sum > /dev/null 2>&1; then sha256sum < "$1" | cut -d' ' -f1
  else openssl dgst -sha256 -r < "$1" | cut -d' ' -f1; fi
}

# Says that item $1 of a result does not hold, with what was wanted and what
# came, and is 1.
check_push_accept_no() {
  printf 'check-push: 스팟 결과를 받지 않는다 — %s: 바란 값 「%s」, 온 값 「%s」\n' "$1" "$2" "$3" >&2
  return 1
}

# 0 when the values $2 and $3 of item $1 are the same.
check_push_accept_same() {
  [ "$2" = "$3" ] || check_push_accept_no "$1" "$2" "$3"
}

# 0 when record file $1 is whole: its first line is v=1 and its last end=v1.
check_push_whole() {
  local first=""
  [ -f "$1" ] && [ -r "$1" ] || return 1
  IFS= read -r first < "$1"
  [ "$first" = "v=1" ] && [ "$(tail -n 1 "$1")" = "end=v1" ]
}

# Prints, as lines of the attempt $3, the 코드 items of the last attempt of run
# id $2 in the cause record $1. 0 when that attempt ended 1 with 코드, whether it
# named items or not; 1 otherwise, and nothing is printed.
check_push_cause_carry() {
  [ -f "$1" ] || return 1
  CP_A_RUN="$2" CP_A_ID="$3" LC_ALL=C awk -F '\t' '
    $1 == "개시" { if ($2 == ENVIRON["CP_A_RUN"]) { last = ""; code = 0 } next }
    $1 == "시도" { if ($3 == ENVIRON["CP_A_RUN"]) { last = $2; n = 0; code = 0 } next }
    last == "" || $2 != last { next }
    $1 == "항목" && $4 == "코드" { it[++n] = $3 "\t코드\t" $5 }
    $1 == "끝" { code = ($4 == "1" && $5 == "코드") }
    END {
      if (!code) exit 1
      for (i = 1; i <= n; i++) printf "항목\t%s\t%s\n", ENVIRON["CP_A_ID"], it[i]
    }' "$1" 2>/dev/null
}

# Leaves what failed on a spot instance or in the macOS part as a run on this
# host leaves its failures: $1 where it failed (스팟 or 맥몫), $2 the commit, $3
# its base, $4 the failed sections, $5 the failed goals, $6 the steps and $7
# those of them that load samples show failed on a saturated host. Those are 부하
# in the cause record; the others, and every one when there is no such record,
# are 확정실패 and, in an unattended run, 코드. With nothing but 부하 here, a 코드
# failure the same run's remote part just left stays the last word: its items
# are said again in this attempt, which is then 코드. CP_MP_REMOTE says that the
# last attempt in the record is that part's and not one of an earlier command.
check_push_accept_failed() {
  local commit="$2" load="${7:-}" gdir rs items hard more="" cause first="" tries=1 cutl="" prior="" conf="" now it id
  items=$(check_push_union "$6" "$(check_push_union "$4" "$5")")
  now=$(date +%s)
  first="$now"
  tt_last_failed_update 절 "" "$4"
  tt_last_failed_update 목표 "" "$5"
  gdir=$(check_push_common_dir) || gdir=""
  rs="$gdir/$CP_RESUME_DIR/$commit"
  if [ -n "$gdir" ]; then
    if [ -f "$rs" ] && [ "$(check_push_field "$rs" commit)" = "$commit" ]; then
      first=$(check_push_field "$rs" 처음)
      tries=$(check_push_field "$rs" 시도)
      cutl=$(check_push_field "$rs" 잘린목표)
      prior=$(check_push_field "$rs" 실패항목)
      conf=$(check_push_field "$rs" 확정실패)
    fi
    cause="코드"
    if [ -n "${CC_PIPELINE_RUN_ID:-}" ]; then
      CP_CAUSE_F="$gdir/$CP_CAUSE_DIR/$commit"
      if [ -n "$load" ] && [ -z "$(check_push_minus "$items" "$load")" ]; then
        cause="부하"
        if [ "${CP_MP_REMOTE:-}" = 1 ] && more=$(check_push_cause_carry "$CP_CAUSE_F" "$CC_PIPELINE_RUN_ID" "$now-$$"); then cause="코드"; fi
      fi
      check_push_cause_begin "$now"
    fi
    [ -n "$CP_CAUSE_ID" ] || load=""
    hard=$(check_push_minus "$items" "$load")
    check_push_resume_write "$rs" "$commit" "$3" "${first:-$now}" "${tries:-1}" "$cutl" \
      "$(check_push_union "$prior" "$items")" "$(check_push_union "$conf" "$hard")" \
      || printf 'check-push: 경고 — 시도 기록 %s 에 실패한 항목을 적지 못했다\n' "$rs" >&2
    if [ -n "$CP_CAUSE_ID" ]; then
      id="$CP_CAUSE_ID"
      for it in $(printf '%s' "$items" | tr ',' ' '); do
        case ",$load," in
          *",$it,"*) printf '항목\t%s\t%s\t부하\t%s에서 실패했고 그 실행이 포화 중이었다\n' "$id" "$it" "$1" ;;
          *) printf '항목\t%s\t%s\t코드\t%s에서 실패했다\n' "$id" "$it" "$1" ;;
        esac >> "$CP_CAUSE_F" 2>/dev/null
      done
      [ -z "$more" ] || printf '%s\n' "$more" >> "$CP_CAUSE_F" 2>/dev/null
      if [ "$cause" = "부하" ]; then it="실패한 항목이 모두 부하다"; else it="코드 원인 항목이 있다 — ${hard:-원격 몫}"; fi
      printf '끝\t%s\t%s\t1\t%s\t%s\n' "$id" "$(date +%s)" "$cause" "$it" >> "$CP_CAUSE_F" 2>/dev/null
      CP_CAUSE="$cause"
    fi
  fi
  check_push_verdict_file "$commit" 멈춤
  printf 'check-push: %s 실패 — 커밋 %s 항목 %s. 도장을 찍지 않는다\n' "$1" "$commit" "$items" >&2
}

# The jobs the macOS part runs at once for the asked-for count $1, into TT_JOBS.
# One at a time would run without a time limit and stop at the first failed
# section, and more than four would outweigh what the host queue counted the
# command as, so the count stays between the two.
check_push_mac_jobs() {
  TT_JOBS=4
  [ "${#1}" -le 4 ] || return 0
  case "$1" in ''|*[!0-9]*) return 0 ;; esac
  [ "$1" -ge 4 ] || TT_JOBS="$1"
  [ "$1" -ge 2 ] || TT_JOBS=2
}

# Runs the sections $1 and goals $2 of the macOS part in the clone the caller
# made, TT_JOBS at once, for commit $3 on base $4 (empty: none). $5 is 0 to
# leave pass records out, $6 the epoch second to stop at (empty: none), $7 the
# common git directory, $8 the failure hook (TT_FAIL_HOOK; empty: none). The exit
# code is the pool's. The pool keeps its record of what failed last in the clone
# until its end is known, because an undecided end records nothing.
check_push_mac_pool() {
  local real="$TT_LAST_FAILED" rf="$TT_DIR/last-failed.tsv" rc
  if [ "$5" != 0 ]; then
    TT_REUSE=1
    TT_REUSE_GDIR="$7"
    TT_REUSE_COMMIT="$3"
    TT_REUSE_BASE="$4"
  fi
  TT_RECORD="$7/cc-cmds-gate-timing.tsv"
  TT_PROGRESS_SECS=60
  TT_FAIL_FAST=0
  TT_FAIL_DRAIN=0
  TT_FAIL_HOOK="${8:-}"
  unset TT_NAMED
  TT_DEADLINE="$6"
  [ -z "$real" ] || [ ! -f "$real" ] || cp "$real" "$rf"
  TT_LAST_FAILED="$rf"
  tt_slots_init
  tt_run_items "$1" "$2"
  rc=$?
  TT_LAST_FAILED="$real"
  if [ "$rc" = 0 ] || [ -n "$TT_FAILED_SECTIONS$TT_FAILED_GOALS" ]; then
    [ -z "$real" ] || [ ! -f "$rf" ] || cp "$rf" "$real" 2>/dev/null
  fi
  return "$rc"
}

# --- the macOS part of a run the remote host took ------------------------------
#
# scripts/check-push-remote.sh calls these four beside the remote run, with the
# macOS sections in CC_CHECK_PUSH_MAC_SECTIONS, the file to answer in
# CC_CHECK_PUSH_MAC_RESULT and the commit the remote run is for in
# CC_CHECK_PUSH_MAC_COMMIT. The header says what each does and ends with.

# Takes the three variables into CP_MP_SECS, CP_MP_OUT and CP_MP_COMMIT, and
# CC_CHECK_PUSH_MAC_REMOTE into CP_MP_REMOTE, and all of them out of the
# environment, so no test sees them. Without one of the three, or with a commit
# this repository does not have, it is a usage error.
check_push_mac_take() {
  local c="${CC_CHECK_PUSH_MAC_COMMIT:-}"
  CP_MP_SECS=$(check_push_norm_items "${CC_CHECK_PUSH_MAC_SECTIONS:-}")
  CP_MP_OUT="${CC_CHECK_PUSH_MAC_RESULT:-}"
  CP_MP_REMOTE="${CC_CHECK_PUSH_MAC_REMOTE:-}"
  CP_MP_COMMIT=""
  [ -z "$c" ] || CP_MP_COMMIT=$(git rev-parse --verify --quiet "$c^{commit}")
  unset CC_CHECK_PUSH_MAC_SECTIONS CC_CHECK_PUSH_MAC_RESULT CC_CHECK_PUSH_MAC_COMMIT CC_CHECK_PUSH_MAC_REMOTE
  if [ -z "$CP_MP_SECS" ] || [ -z "$CP_MP_OUT" ] || [ -z "$CP_MP_COMMIT" ]; then
    printf 'check-push: 이 동사는 check-push-remote.sh 가 부른다 — CC_CHECK_PUSH_MAC_SECTIONS, CC_CHECK_PUSH_MAC_RESULT, CC_CHECK_PUSH_MAC_COMMIT(이 레포의 커밋)가 모두 있어야 한다\n' >&2
    exit 2
  fi
  unset TT_LOAD_LOG TT_LOAD_ATTEMPT TT_LOAD_PHASE
  check_push_judge_reset
  CP_UR_LINES=""
}

# The traps of a verb that holds a clone or a pool.
check_push_mac_traps() {
  trap 'check_push_exit "$?"' EXIT
  trap 'exit 130' INT
  trap 'exit 143' TERM
  trap 'exit 129' HUP
}

# Writes the result file in one move: 몫 $1, 사유 $2, 실패절 $3, 베이스 $4, 트리
# $5, 합침 $6, 대역 $7 and 부하실패 $8, with the commit the answer is for.
check_push_mac_put() {
  check_push_stamp_put "$CP_MP_OUT" "$(printf '몫=%s\n사유=%s\n절=%s\n실패절=%s\n베이스=%s\n트리=%s\n합침=%s\n대역=%s\n부하실패=%s\n커밋=%s' \
    "$1" "$2" "$CP_MP_SECS" "$3" "$4" "$5" "$6" "$7" "${8:-}" "$CP_MP_COMMIT")"
}

# The failure hook of mac-run's pool: names the failed sections $1 in the result
# file beside the ones before them, while the others still run, so a part that is
# cut from here on leaves them. Works on the variables of check_push_mac_run.
check_push_mac_failed_note() {
  fails=$(check_push_union "$fails" "$1")
  check_push_mac_put 로컬 "$why" "$fails" "$(tt_or_none "$base")" "$TT_TREE" "$TT_OUTCOME" "$(tt_doubles)" \
    || printf 'check-push: 경고 — 맥몫의 결과 %s 에 실패한 절을 적지 못했다\n' "$CP_MP_OUT" >&2
  return 0
}

# 0 when the pull request's macOS workflow runs every section of CP_MP_SECS for
# commit $1, judged on the merge of it into a fresh base; 1 with the reason in
# CP_MP_WHY, an undecided step included. gate-required and gate-select are not
# asked: the macOS workflow runs its sections whatever the gate workflow picks.
check_push_mac_judge() {
  local rc list s
  CP_MP_WHY=""
  check_push_base_fresh "macOS 몫 판정에 앞서" || { CP_MP_WHY="베이스를 얻지 못했다"; return 1; }
  tt_clone || { CP_MP_WHY="임시 복제에 실패했다"; return 1; }
  tt_build "$TT_BASE" "$1"
  rc=$?
  [ "$rc" = 0 ] || { CP_MP_WHY="베이스와 합친 트리를 만들지 못했다"; return 1; }
  if [ "$TT_OUTCOME" = "충돌" ]; then
    CP_MP_WHY="베이스와의 합침이 충돌해 PR 의 CI 가 돌지 않는다"
    return 1
  fi
  check_push_required_contexts
  if [ "$CP_REQ_OK" != 1 ]; then
    CP_MP_WHY="$CP_SAT_WHY"
    return 1
  fi
  if ! check_push_required notify-macos-required; then
    CP_MP_WHY="notify-macos-required 가 필수 체크가 아니다"
    return 1
  fi
  check_push_mac_match "$TT_BASE" "$TT_COMMIT"
  rc=$?
  case "$rc" in
    0) ;;
    1) CP_MP_WHY="이 변경이 notify-macos 워크플로의 경로에 걸리지 않는다"; return 1 ;;
    *) CP_MP_WHY="notify-macos 워크플로의 경로를 판정하지 못했다"; return 1 ;;
  esac
  list=$(tt_make -s --no-print-directory print-darwin-gate-sections 2>/dev/null) || list=""
  list="${list%%$'\n'*}"
  list="${list//[[:space:]]/}"
  if [ -z "$list" ]; then
    CP_MP_WHY="시험할 트리의 print-darwin-gate-sections 를 읽지 못했다"
    return 1
  fi
  for s in $(printf '%s' "$CP_MP_SECS" | tr ',' ' '); do
    case ",$list," in
      *",$s,"*) ;;
      *) CP_MP_WHY="시험할 트리의 macOS 절 목록에 절 $s 가 없다"; return 1 ;;
    esac
  done
  return 0
}

# mac: leaves the sections to CI, or becomes the queue engine that runs mac-run.
# It becomes it by exec, so a signal its caller sends reaches the engine, which
# drops its ticket or passes the signal on.
check_push_mac() {
  local why dir engine kind n
  check_push_mac_take
  check_push_mac_traps
  if check_push_mac_judge "$CP_MP_COMMIT"; then
    why="notify-macos-required 필수, notify-macos 워크플로가 이 변경에 돈다"
    check_push_mac_put CI "$why" "" "$TT_BASE" "$TT_TREE" "$TT_OUTCOME" "$(tt_doubles)" || return 1
    printf 'check-push: CI 몫(macOS) — %s (%s)\n' "$CP_MP_SECS" "$why"
    return 0
  fi
  check_push_mac_put 로컬 "$CP_MP_WHY" "" "" "" "" "" || return 1
  printf 'check-push: 맥몫 — %s 는 이 호스트에서 돈다 (%s)\n' "$CP_MP_SECS" "$CP_MP_WHY"
  dir=$(cd "$(dirname "$0")" && pwd) || return 1
  [ -z "${CC_PIPELINE_RUN_ID:-}" ] || unset CC_CHECK_PUSH_HOSTQ
  engine="${CC_CHECK_PUSH_HOSTQ:-${dir%/*}/plugins/cc-cmds/hostq/hostq.sh}"
  if [ -n "${CC_PIPELINE_RUN_ID:-}" ]; then kind="무인"; else kind="대화형"; fi
  check_push_mac_jobs "$CP_JOBS"
  n=$(printf '%s' "$CP_MP_SECS" | tr ',' '\n' | grep -c .)
  [ "$n" -le "$TT_JOBS" ] || n="$TT_JOBS"
  tt_cleanup
  trap - EXIT INT TERM HUP
  export CC_CHECK_PUSH_MAC_SECTIONS="$CP_MP_SECS" CC_CHECK_PUSH_MAC_RESULT="$CP_MP_OUT" CC_CHECK_PUSH_MAC_COMMIT="$CP_MP_COMMIT"
  [ -f "$engine" ] || exec bash "$0" mac-run
  exec bash "$engine" run --kind "$kind" --weight "$n" -- bash "$0" mac-run
}

# mac-run: the sections alone, on the merge into a fresh base in an unattended
# run and on the commit itself in any other, as the remote part's own run does.
# An unattended run keeps its attempt beside the result file, because the
# commit's cause record is replaced by the remote's while this runs. Its 개시
# line comes first, so an end before the attempt opens reads as one that checked
# nothing. A pass names in 부하실패 the sections this commit failed on under load
# alone before, read from this repository's records as accept reads them; what
# else it failed on is the remote run's to say, which has the same records.
check_push_mac_run() {
  local verb=mac-run budget ff start deadline="" commit gdir base="" why="" rc fails="" rf cf
  local prior="" conf="" loadp="" lpass=""
  start=$(date +%s)
  check_push_mac_take
  commit="$CP_MP_COMMIT"
  if [ -n "${CC_PIPELINE_RUN_ID:-}" ]; then
    CP_CAUSE_F="$CP_MP_OUT.cause"
    printf '개시\t%s\t%s\n' "$CC_PIPELINE_RUN_ID" "$start" 2>/dev/null > "$CP_CAUSE_F" || CP_CAUSE_F=""
  fi
  check_push_settings || return "$?"
  [ "$budget" = 0 ] || deadline=$((start + budget))
  gdir=$(check_push_common_dir) || return 1
  [ ! -f "$CP_MP_OUT" ] || why=$(check_push_field "$CP_MP_OUT" 사유)
  check_push_last_failed_place
  check_push_mac_traps
  if [ -n "${CC_PIPELINE_RUN_ID:-}" ]; then
    check_push_base_fresh "큐 입장 뒤" || return "$?"
    base="$TT_BASE"
    tt_clone || return 1
    tt_build "$base" "$commit"
    rc=$?
    [ "$rc" = 0 ] || { printf 'check-push: 맥몫의 시험할 트리를 만들지 못했다\n' >&2; [ "$rc" = 4 ] || rc=1; return "$rc"; }
  else
    tt_clone || return 1
    tt_checkout "$commit" || { printf 'check-push: 커밋 %s 을 임시 복제본에 꺼내지 못했다\n' "$commit" >&2; return 1; }
    TT_OUTCOME="안함"
    TT_TREE=$(tt_git rev-parse --verify --quiet "$commit^{tree}") || return 1
    TT_COMMIT="$commit"
  fi
  check_push_cause_begin "$start"
  if ! tt_check_items "$CP_MP_SECS" ""; then
    printf '%s\n' "$TT_HINT" >&2
    return 1
  fi
  check_push_mac_jobs "$CP_JOBS"
  printf 'check-push: 맥몫 — %s (합침=%s base=%s tree=%s, 동시 실행 %s, 시간 예산 %s초)\n' \
    "$TT_SECTIONS" "$TT_OUTCOME" "$(tt_or_none "$base")" "$TT_TREE" "$TT_JOBS" "$budget"
  check_push_mac_pool "$TT_SECTIONS" "" "$commit" "$base" "$CP_REUSE" "$deadline" "$gdir" check_push_mac_failed_note
  rc=$?
  if [ "$rc" = 0 ]; then
    rf="$gdir/$CP_RESUME_DIR/$commit"
    cf="$gdir/$CP_CAUSE_DIR/$commit"
    if [ -n "${CC_PIPELINE_RUN_ID:-}" ] && [ -f "$rf" ]; then
      check_push_cause_settle "$cf" "$rf" "$commit"
      check_push_prior_read "$rf" "$cf" "$commit"
      check_push_load_passed "$TT_SECTIONS" ""
    fi
    check_push_mac_put 로컬 "$why" "" "$(tt_or_none "$base")" "$TT_TREE" "$TT_OUTCOME" "$(tt_doubles)" "$lpass" || return 1
    printf 'check-push: 맥몫 통과 — %s\n' "$TT_SECTIONS"
    return 0
  fi
  if [ -n "$TT_FAILED_SECTIONS" ]; then
    check_push_mac_put 로컬 "$why" "$TT_FAILED_SECTIONS" "$(tt_or_none "$base")" "$TT_TREE" "$TT_OUTCOME" "$(tt_doubles)"
    return 1
  fi
  if [ "$rc" = 5 ]; then
    printf 'check-push: 판정 — 미완(시간 예산 %s초) · 끝난 항목 %s · 남은 항목 %s · 시도 없음\n' \
      "$budget" "$(tt_or_none "$TT_DONE_ITEMS")" "$(tt_or_none "$TT_UNFINISHED_SECTIONS")" >&2
    return 5
  fi
  printf 'check-push: 맥몫이 실패한 절의 이름 없이 종료 코드 %s 로 끝났다\n' "$rc" >&2
  return 1
}

# mac-failed: records the failure the result file names, as accept records the
# one of its macOS part. It comes after the remote run's own records were
# brought back, which would replace what it writes, and keeps the judged lines
# of the verdict file that run left for this commit. The samples mac-run kept
# beside the result file say which sections failed under load, whether mac-run
# has ended or not; a section without a sample of its failure is 코드.
check_push_mac_failed() {
  local commit f="" side id load="" vf="${CC_PIPELINE_RUN_DIR:-}/push-check/${CC_PIPELINE_SEGMENT:-}.md"
  check_push_mac_take
  commit="$CP_MP_COMMIT"
  [ ! -f "$CP_MP_OUT" ] || f=$(check_push_field "$CP_MP_OUT" 실패절)
  if [ -z "$f" ]; then
    printf 'check-push: 맥몫의 결과에 실패한 절의 이름이 없어 적지 않는다\n' >&2
    return 1
  fi
  if [ -n "${CC_PIPELINE_RUN_DIR:-}" ] && [ -f "$vf" ] && [ "$(check_push_field "$vf" 커밋)" = "$commit" ]; then
    CP_UR_LINES=$(grep '^- ' "$vf")
    [ -z "$CP_UR_LINES" ] || CP_UR_LINES="$CP_UR_LINES"$'\n'
  fi
  check_push_mac_traps
  check_push_last_failed_place
  side="$CP_MP_OUT.cause"
  if [ -n "${CC_PIPELINE_RUN_ID:-}" ] && [ -f "$side" ]; then
    id=$(LC_ALL=C awk -F '\t' '$1 == "시도" { id = $2 } END { print id }' "$side" 2>/dev/null)
    [ -z "$id" ] || load=$(check_push_cause_judge "$side" "$id" 1 한정 "$f" 0 \
      | LC_ALL=C awk -F '\t' '$1 == "항목" && $4 == "부하" { printf "%s%s", sep, $3; sep = "," }')
  fi
  check_push_accept_failed 맥몫 "$commit" "$(check_push_field "$CP_MP_OUT" 베이스)" "$f" "" "" "$load"
  return 1
}

# mac-cut: puts the attempt mac-run kept beside the result file into the
# commit's cause record and says the count. An attempt without its 끝 line is
# ended as 잘림 at once, although mac-run may still run: the caller is about to
# stop it. A part that never reached mac-run, or whose attempt passed and gave no
# result all the same, gets an attempt of its own cut now, so that a retry of it
# is counted too.
check_push_mac_cut() {
  local side gdir id end now
  check_push_mac_take
  [ -n "${CC_PIPELINE_RUN_ID:-}" ] || return 0
  gdir=$(check_push_common_dir) || return 1
  side="$CP_MP_OUT.cause"
  [ -f "$side" ] || side=/dev/null
  CP_CAUSE_F="$gdir/$CP_CAUSE_DIR/$CP_MP_COMMIT"
  mkdir -p "${CP_CAUSE_F%/*}" 2>/dev/null
  # <the attempt, 개시 when only the start is there, or 없음> <its cause, or 없음>
  end=$(LC_ALL=C awk -F '\t' '
    BEGIN { id = "없음"; end = "없음" }
    $1 == "개시" { id = "개시" }
    $1 == "시도" { id = $2 }
    $1 == "끝" && $2 == id { end = $5 }
    END { printf "%s %s", id, end }' "$side" 2>/dev/null)
  id="${end%% *}"
  end="${end##* }"
  if [ "$id" = "없음" ] || [ "$end" = "통과" ]; then
    now=$(date +%s)
    check_push_cause_begin "$now"
    [ -n "$CP_CAUSE_ID" ] || return 1
    tt_load_sample 시작
    check_push_cause_end "$CP_CAUSE_F" "$CP_CAUSE_ID" 잘림 제외 ""
  else
    if ! cat "$side" 2>/dev/null >> "$CP_CAUSE_F"; then
      printf 'check-push: 경고 — 원인 기록 %s 를 쓰지 못했다. 원인 셈이 끝나지 않은 맥몫을 세지 않는다\n' "$CP_CAUSE_F" >&2
      return 1
    fi
    [ "$id" = "개시" ] || [ "$end" != "없음" ] || check_push_cause_end "$CP_CAUSE_F" "$id" 잘림 제외 ""
  fi
  check_push_cause_lines "$CP_CAUSE_F" "$CP_MP_COMMIT" "$CC_PIPELINE_RUN_ID" >&2
  return 0
}

# Checks the result CC_SPOT_RESULT of the request CC_SPOT_REQUEST and, when every
# item holds, runs the macOS part here and stamps the requested commit's tree
# with 장소=스팟. 0 stamped; 1 a test failed, on the instance or here, and the
# failed items are named; 3 the result does not show either, so nothing is
# recorded. What the instance says is only what ran: the trees, the derived
# goals and the macOS items are worked out again here.
check_push_accept() {
  local rq="${CC_SPOT_REQUEST:-}/request" out="${CC_SPOT_RESULT:-}" rs rep st rsha commit tree gdir ex v g
  local secs named budget jobs reuse base derived goals ci msec mgoal mac rc rf
  local prior="" conf="" loadp="" lpass="" ur="" body="" ln fs="" fg="" fp="" tools="" image machine doubles
  unset CC_SPOT_REQUEST CC_SPOT_RESULT CC_HOSTQ_PART_OF CC_CHECK_PUSH_SPOT
  trap 'check_push_exit "$?"' EXIT
  trap 'exit 130' INT
  trap 'exit 143' TERM
  rs="$out/result"
  rep="$out/artifact/$CP_SPOT_DIR/report"
  st="$out/artifact/$CP_SPOT_DIR/stamp"
  check_push_judge_reset
  CP_UR_LINES=""

  check_push_whole "$rq" || { check_push_accept_no "요청 기록의 첫 줄과 끝 줄" "v=1 … end=v1" "$rq"; return 3; }
  check_push_whole "$rs" || { check_push_accept_no "결과 기록의 첫 줄과 끝 줄" "v=1 … end=v1" "$rs"; return 3; }
  v=$(check_push_field "$rq" id)
  [ -n "$v" ] || { check_push_accept_no id "요청의 id" ""; return 3; }
  check_push_accept_same id "$v" "$(check_push_field "$rs" id)" || return 3
  rsha=$(check_push_sha256 "$rq")
  [ -n "$rsha" ] || { check_push_accept_no request_sha256 "요청 파일의 sha256" ""; return 3; }
  check_push_accept_same request_sha256 "$rsha" "$(check_push_field "$rs" request_sha256)" || return 3
  commit=$(check_push_field "$rq" commit)
  check_push_accept_same commit "$commit" "$(check_push_field "$rs" commit)" || return 3
  tree=$(git rev-parse --verify --quiet "$commit^{tree}") || { check_push_accept_no tree "이 저장소의 커밋 $commit" "없음"; return 3; }
  check_push_accept_same "tree(결과)" "$tree" "$(check_push_field "$rs" tree)" || return 3
  check_push_accept_same "tree(요청)" "$tree" "$(check_push_field "$rq" tree)" || return 3
  gdir=$(check_push_common_dir) || { check_push_accept_no "공통 git 디렉터리" "읽을 수 있음" "읽지 못함"; return 3; }
  base=$(check_push_field "$rq" base)
  check_push_last_failed_place

  # THE EXIT CODE. Only a whole report that ends 1 and names what failed is a
  # test failure; make turns every refusal and timeout into its own 2, so the
  # report decides for both forms of the command.
  ex=$(check_push_field "$rs" exit)
  v=""
  if check_push_whole "$rep" && grep -q '^종료코드=' "$rep" && grep -q '^실패항목=' "$rep" && grep -q '^판정=' "$rep"; then
    v=$(check_push_field "$rep" 종료코드)
    CP_UR_LINES=$(awk 'on && $0 != "end=v1" { print } /^판정=/ { on = 1 }' "$rep")
    [ -z "$CP_UR_LINES" ] || CP_UR_LINES="$CP_UR_LINES"$'\n'
  fi
  if [ "$ex" != 0 ]; then
    [ "$v" = 1 ] || { check_push_accept_no "보고의 종료코드(원격 종료 코드 $ex)" "1" "${v:-(온전한 보고 없음)}"; return 3; }
    for g in $(check_push_field "$rep" 실패항목 | tr ',' ' '); do
      case "$g" in
        lint|readme|check-cheap) fp="${fp:+$fp,}$g" ;;
        run/*|run-*) fg="${fg:+$fg,}$g" ;;
        *) fs="${fs:+$fs,}$g" ;;
      esac
    done
    [ -n "$fp$fs$fg" ] || { check_push_accept_no "보고의 실패항목" "실패한 항목의 이름" ""; return 3; }
    check_push_accept_failed 스팟 "$commit" "$base" "$fs" "$fg" "$fp"
    return 1
  fi
  [ "$v" = 0 ] || { check_push_accept_no "보고의 종료코드(원격 종료 코드 0)" "0" "${v:-(온전한 보고 없음)}"; return 3; }

  [ -f "$st" ] || { check_push_accept_no "인스턴스의 도장" "있음" "없음"; return 3; }
  check_push_accept_same "도장의 v" 2 "$(check_push_field "$st" v)" || return 3
  check_push_accept_same "도장의 commit" "$commit" "$(check_push_field "$st" commit)" || return 3

  secs=$(check_push_set "$(check_push_field "$rq" hook.sections)")
  named=$(check_push_set "$(check_push_field "$rq" hook.goals)")
  jobs=$(check_push_field "$rq" hook.jobs)
  reuse=$(check_push_field "$rq" hook.reuse)
  budget=$(check_push_field "$rq" hook.budget)
  case "$jobs" in ''|*[!0-9]*) check_push_accept_no "요청의 hook.jobs" "숫자" "$jobs"; return 3 ;; esac
  case "$budget" in ''|*[!0-9]*) check_push_accept_no "요청의 hook.budget" "숫자" "$budget"; return 3 ;; esac
  check_push_spot_items "$base" "$commit" "$secs" "$named" || { check_push_accept_no "시험 트리와 항목" "다시 계산한 값" "$CP_SPOT_WHY"; return 3; }
  derived="$CP_DERIVED"
  check_push_accept_same "합침" "$TT_OUTCOME" "$(check_push_field "$st" 합침)" || return 3
  check_push_accept_same "tested_tree" "$TT_TREE" "$(check_push_field "$st" tested_tree)" || return 3
  check_push_accept_same "base" "$base" "$(check_push_field "$st" base)" || return 3
  check_push_accept_same "base출처" "FETCH_HEAD" "$(check_push_field "$st" base출처)" || return 3
  check_push_accept_same "sections" "$secs" "$(check_push_set "$(check_push_field "$st" sections)")" || return 3
  check_push_accept_same "CI몫절" "없음" "$(check_push_field "$st" CI몫절)" || return 3
  goals=$(check_push_set "$(check_push_field "$st" goals)")
  ci=$(check_push_set "$(check_push_field "$st" CI몫)")
  for g in $(printf '%s' "$named" | tr ',' ' '); do
    case ",$goals," in *",$g,"*) ;; *) check_push_accept_no "지명한 목표" "$g" "goals=$(tt_or_none "$goals")"; return 3 ;; esac
    case ",$ci," in *",$g,"*) check_push_accept_no "지명한 목표" "$g" "CI몫=$ci"; return 3 ;; esac
  done
  check_push_accept_same "유도목표" "$(check_push_set "$derived")" "$(check_push_set "$(check_push_field "$st" 유도목표)")" || return 3
  for g in $(printf '%s' "$derived" | tr ',' ' '); do
    case ",$goals,$ci," in *",$g,"*) ;; *) check_push_accept_no "유도 목표" "$g" "goals=$(tt_or_none "$goals") CI몫=$(tt_or_none "$ci")"; return 3 ;; esac
  done
  check_push_accept_same "대역" "없음" "$(check_push_field "$st" 대역)" || return 3
  image=$(check_push_field "$rs" image)
  machine=$(check_push_field "$rs" machine)
  tools=$(sed -n 's/^tools=//p' "$rs" | paste -sd, -)
  [ -n "$image" ] || { check_push_accept_no image "이미지 이름과 id" ""; return 3; }
  [ -n "$machine" ] || { check_push_accept_no machine "uname -sm 값" ""; return 3; }
  [ -n "$tools" ] || { check_push_accept_no tools "한 줄 이상" ""; return 3; }

  # THE MACOS PART, in the same clone.
  msec="$CP_MAC_SECTIONS"
  mgoal="$CP_MAC_GOALS"
  mac=$(check_push_union "$msec" "$mgoal")
  if [ -n "$mac" ]; then
    check_push_accept_same "mac_share(맥에서 돌릴 항목 $mac)" "있음" "$(check_push_field "$rq" mac_share)" || return 3
    check_push_mac_jobs "$jobs"
    printf 'check-push: 맥몫 — %s (동시 실행 %s, 시간 예산 %s초)\n' "$mac" "$TT_JOBS" "$budget"
    check_push_mac_pool "$msec" "$mgoal" "$commit" "$base" "$reuse" "$(($(date +%s) + budget))" "$gdir"
    rc=$?
    if [ "$rc" != 0 ] && [ -z "$TT_FAILED_SECTIONS$TT_FAILED_GOALS" ]; then
      check_push_accept_no "맥몫($mac)" "통과나 실패한 항목의 이름" "이름 없이 종료 코드 $rc"
      return 3
    fi
    if [ "$rc" != 0 ]; then
      CP_UR_LINES=""
      check_push_accept_failed 맥몫 "$commit" "$base" "$TT_FAILED_SECTIONS" "$TT_FAILED_GOALS" ""
      return 1
    fi
  fi

  # THE PASS. What ran is the instance's to say; what this host adds is what it
  # ran, where the stamp comes from and what the commit failed on here before.
  rf="$gdir/$CP_RESUME_DIR/$commit"
  if [ -f "$rf" ]; then
    [ -z "${CC_PIPELINE_RUN_ID:-}" ] || check_push_cause_settle "$gdir/$CP_CAUSE_DIR/$commit" "$rf" "$commit"
    check_push_prior_read "$rf" "$gdir/$CP_CAUSE_DIR/$commit" "$commit"
  fi
  ur=$(check_push_set "$(check_push_field "$st" 무관실패)")
  prior=$(check_push_minus "$prior" "$ur")
  loadp=$(check_push_minus "$loadp" "$ur")
  ci=$(check_push_minus "$ci" "$mac")
  check_push_load_passed "lint,readme,check-cheap,$secs,$goals,$mac" "$ci"
  doubles=$(tt_doubles)
  while IFS= read -r ln; do
    case "$ln" in
      CI몫=*) ln="CI몫=$(tt_or_none "$ci")" ;;
      대역=*) ln="대역=$doubles" ;;
      앞선실패=*) ln="앞선실패=$(tt_or_none "$prior")" ;;
      부하실패=*|장소=*|기계=*|실행id=*|요청해시=*|이미지=*|도구=*|맥몫=*|원격=*|'') continue ;;
    esac
    body="$body$ln"$'\n'
  done < "$st"
  [ -z "$lpass" ] || body="${body}부하실패=$lpass"$'\n'
  body="$body$(printf '장소=스팟\n기계=%s\n실행id=%s\n요청해시=%s\n이미지=%s\n도구=%s\n맥몫=%s' \
    "$machine" "$(check_push_field "$rq" id)" "$rsha" "$image" "$tools" "$(tt_or_none "$mac")")"
  check_push_stamp_put "$gdir/cc-cmds-check-push/$tree" "$body" || { check_push_accept_no "도장 쓰기" "성공" "실패"; return 3; }
  rm -f "$rf"
  check_push_verdict_file "$commit" "$(check_push_field "$rep" 판정)"
  printf 'check-push: 통과 — 스팟의 결과를 받아 커밋 %s (트리 %s) 에 도장을 찍었다\n' "$commit" "$tree"
  check_push_excused_lines "$ur" "$prior" "$lpass"
  return 0
}

# --- self-test ---------------------------------------------------------------

check_push_self_test() {
  local passed=0 failed=0 T self rc out W sa sb1 sm2 sm3 sh shx th thx tm tg stamp before stamp_keep
  ok()  { passed=$((passed + 1)); printf 'PASS: %s\n' "$1"; }
  bad() { failed=$((failed + 1)); printf 'FAIL: %s — %s\n' "$1" "${2:-}" >&2; }
  check() { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1" "got「$2」 want「$3」"; fi; }
  has() { case "$2" in *"$3"*) ok "$1" ;; *) bad "$1" "「$3」 없음: $2" ;; esac; }
  hasnt() { case "$2" in *"$3"*) bad "$1" "「$3」 있음: $2" ;; *) ok "$1" ;; esac; }
  self="$(cd "$(dirname "$0")" && pwd)/$(basename "$0")"
  tt_st_scrub
  # A case that wants a verdict file names a run directory of its own.
  unset CC_PIPELINE_RUN_DIR CC_PIPELINE_SEGMENT
  T=$(mktemp -d "${TMPDIR:-/tmp}/check-push-selftest.XXXXXX") || return 1
  T=$(cd "$T" && pwd)
  mkdir -p "$T/tmp" "$T/bin"
  TMPDIR="$T/tmp"
  export TMPDIR
  sgit() { git -c user.name=t -c user.email=t@example.invalid -c commit.gpgsign=false -c init.defaultBranch=master "$@"; }

  # Doubles. All of them append to one order log, so a case can read the order
  # of the bundle, the section run and the goal run.
  sed "s|@T@|$T|g" > "$T/bin/bundle" <<'EOF'
#!/usr/bin/env bash
printf 'bundle:%s|MAKEFLAGS=%s|MFLAGS=%s|MAKELEVEL=%s\n' "$1" "${MAKEFLAGS-unset}" "${MFLAGS-unset}" "${MAKELEVEL-unset}" >> "@T@/order.log"
[ ! -f base-only.txt ] || printf 'saw-base-only\n' >> "@T@/seen.log"
printf '%s:%s\n' "$1" "${CC_TEST_SLOT_HELD-unset}" >> "@T@/held.log"
if [ -f breaker.txt ] && [ "$1" = check-cheap ]; then exit 1; fi
[ ! -f "@T@/bundle-slow" ] || [ "$1" != lint ] || sleep 3
if [ "$1" = check-cheap ]; then
  printf 'cc cwd=%s git=%s\n' "$(pwd -P)" "$(command -v git)" >> "@T@/cwd.log"
  [ ! -f "@T@/reads-cc" ] || while IFS= read -r f; do cat "$f" > /dev/null; done < "@T@/reads-cc"
  [ ! -f "@T@/git-cc" ] || git status --short > /dev/null 2>&1
fi
printf 'BUNDLE %s\n' "$1"
EOF
  printf '#!/usr/bin/env bash\nexit 1\n' > "$T/bin/bundle-bad"
  # The gate double prints a total line as test-gate does, so a pool lane can
  # pass; flag files under $T make it slow, drop the total line, or name the
  # failed sections the way test-gate's rerun line does.
  sed "s|@T@|$T|g" > "$T/bin/gate" <<'EOF'
#!/usr/bin/env bash
printf 'gate:%s\n' "$*" >> "@T@/order.log"
ids=$(sed -n 's/^# --- section: \([^ |]*\) |.*$/\1/p' scripts/test-gate.sh)
case "$1" in
  --list) for id in $ids; do printf '%s # t\n' "$id"; done ;;
  --sections)
    # The cut digest: hex that depends only on the ids.
    if [ "${3:-}" = --cut-digest ]; then printf 'ab%s\n' "$(printf '%s' "$2" | cksum | cut -d' ' -f1)"; exit 0; fi
    printf 'env:TMPDIR=%s|OUT=%s|REC=%s\n' "${TMPDIR:-}" "${CC_GATE_TIMING_OUT:-}" "${CC_GATE_TIMING_RECORD:-}" >> "@T@/env.log"
    [ ! -f "@T@/gate-slow" ] || sleep 3
    # slow-<ids> holds the seconds a lane of exactly those ids sleeps; the
    # sleep's pid goes to slowpid-<ids>, so a case can see it was stopped.
    if [ -f "@T@/slow-$2" ]; then
      sleep "$(cat "@T@/slow-$2")" &
      printf '%s\n' "$!" > "@T@/slowpid-$2"
      wait "$!"
    fi
    rc=0; failed=""
    for id in $ids; do
      case ",$2," in *",$id,"*) bash "sections/$id.sh" || { rc=1; failed="${failed:+$failed,}$id"; } ;; esac
    done
    [ ! -f "@T@/gate-no-total" ] || exit 0
    if [ -n "$failed" ] && [ -f "@T@/gate-rerun-line" ]; then
      printf 'test-gate: 실패한 절만 다시 — bash scripts/test-gate.sh --sections %s\n' "$failed" >&2
    fi
    printf '\ntest-gate: 1 passed, %d failed\n' "$rc"
    exit "$rc" ;;
  --estimate) [ ! -f "@T@/estimate.txt" ] || cat "@T@/estimate.txt" ;;
  --record-add) { printf 'REC=%s\n' "${CC_GATE_TIMING_RECORD:-}"; cat "$2"; } >> "@T@/recadd.log" ;;
esac
EOF
  # A `-n` call is the derivation reading a goal's command lines: it prints
  # what n-<goal> holds, or fails when derive-n-fail is there, and runs nothing.
  sed "s|@T@|$T|g" > "$T/bin/make" <<'EOF'
#!/usr/bin/env bash
if [ "${1:-}" = -n ]; then
  [ ! -f "@T@/derive-n-fail" ] || exit 1
  for a in "$@"; do last="$a"; done
  [ ! -f "@T@/n-$last" ] || cat "@T@/n-$last"
  exit 0
fi
if [ "$*" = "-s --no-print-directory print-darwin-gate-sections" ]; then
  [ ! -f "@T@/darwin-fail" ] || exit 1
  if [ -f "@T@/darwin" ]; then cat "@T@/darwin"; else echo zz; fi
  exit 0
fi
if [ "$*" = "-s --no-print-directory print-darwin-narrow-suites" ]; then
  echo asked >> "@T@/narrow.log"
  [ ! -f "@T@/narrow-fail" ] || exit 1
  if [ -f "@T@/narrow" ]; then cat "@T@/narrow"; else echo scripts/none.sh; fi
  exit 0
fi
printf 'make:%s\n' "$*" >> "@T@/order.log"
if [ "$*" = "-s --no-print-directory print-rest-goals" ]; then cat goals.txt; exit 0; fi
printf 'menv:%s|REC=%s\n' "$*" "${CC_GATE_TIMING_RECORD-unset}" >> "@T@/env.log"
for a in "$@"; do last="$a"; done
[ ! -f "@T@/reads-$last" ] || while IFS= read -r f; do cat "$f" > /dev/null; done < "@T@/reads-$last"
[ ! -f "@T@/run-$last" ] || bash "@T@/run-$last"
[ ! -f "@T@/fail-$last" ] || exit 1
exit 0
EOF
  sed "s|@T@|$T|g" > "$T/bin/gh" <<'EOF'
#!/usr/bin/env bash
printf 'gh:%s\n' "$*" >> "@T@/gh.log"
exit 9
EOF
  # The lane-cut double puts every section in a lane of its own.
  sed "s|@T@|$T|g" > "$T/bin/shard" <<'EOF'
#!/usr/bin/env bash
printf 'shard:%s\n' "$*" >> "@T@/order.log"
only=""
while [ "$#" -gt 0 ]; do case "$1" in --only) only="${2-}"; shift 2 ;; *) shift ;; esac; done
k=0
for id in $(printf '%s' "$only" | tr ',' ' '); do k=$((k + 1)); printf '%s\t-\t%s\n' "$k" "$id"; done
EOF
  chmod +x "$T/bin/bundle" "$T/bin/bundle-bad" "$T/bin/gate" "$T/bin/make" "$T/bin/gh" "$T/bin/shard"
  export CC_CHECK_PUSH_MAKE="$T/bin/bundle" CC_TEST_TREE_GATE="$T/bin/gate" CC_TEST_TREE_MAKE="$T/bin/make" CC_TEST_TREE_GH="$T/bin/gh"
  # The host's own load never moves an unattended case: the sample is not
  # saturated unless a case says otherwise, so no case reads the real gh.
  export CC_CHECK_PUSH_LOAD_SAMPLE="0.00 8"
  # Every case but F41 checks a run that neither judges nor records, so reuse
  # is off unless a case turns it on.
  export CHECK_PUSH_REUSE=0
  # The unattended cases keep nothing unless F48 turns the keep on, and a keep
  # that slips through lands under $T, never in the real keep directory.
  export CC_CHECK_PUSH_KEEP=0 CC_CHECK_PUSH_KEEP_DIR="$T/keep-off"

  # History. master: A - B1, later moved to M2 (adds section s2 in front of s1)
  # with M3 (adds a file that breaks check-cheap) on branch m3. Branches from A:
  # h (the work), hx (conflicts with B1), and review-base/x at B1.
  W="$T/work"
  sgit init -q --bare "$T/origin.git"
  mkdir -p "$T/seed/scripts" "$T/seed/sections"
  (
    cd "$T/seed" || exit 1
    sgit init -q
    sgit remote add origin "$T/origin.git"
    printf '#!/usr/bin/env bash\n# fixture\n# --- section: s1 | group: g | covers: x | anchors: y ---\n# f1\n# f2\n# f3\n# f4\n# end\n' > scripts/test-gate.sh
    printf '[ ! -e rows.txt ]\n' > sections/s1.sh
    printf 'g1\ng2\n' > goals.txt
    printf 'readme\n' > README.md
    sgit add -A && sgit commit -q -m A
    sgit branch -q a
    sgit checkout -q -b h
    printf 'h\n' > h.txt
    sgit add -A && sgit commit -q -m H
    sgit checkout -q -b hx a
    printf 'other\n' > base-only.txt
    sgit add -A && sgit commit -q -m HX
    sgit checkout -q master
    printf 'base\n' > base-only.txt
    sgit add -A && sgit commit -q -m B1
    sgit branch -q review-base/x
    sgit push -q origin master h hx review-base/x
  ) > /dev/null 2>&1 || { bad "픽스처 준비" "git 실패"; rm -rf "$T"; return 1; }
  sgit clone -q -b h "$T/origin.git" "$W" > /dev/null 2>&1
  (
    cd "$T/seed" || exit 1
    printf '#!/usr/bin/env bash\n# fixture\n# --- section: s2 | group: g | covers: x | anchors: y ---\n# --- section: s1 | group: g | covers: x | anchors: y ---\n# f1\n# f2\n# f3\n# f4\n# end\n' > scripts/test-gate.sh
    printf 'printf "r\\n" >> rows.txt\n' > sections/s2.sh
    sgit add -A && sgit commit -q -m M2
    sgit checkout -q -b m3
    printf 'x\n' > breaker.txt
    sgit add -A && sgit commit -q -m M3
    sgit push -q origin master m3
  ) > /dev/null 2>&1 || { bad "픽스처 준비" "git 실패"; rm -rf "$T"; return 1; }
  (cd "$W" && sgit fetch -q origin refs/heads/m3:refs/remotes/origin/m3 refs/heads/hx:refs/heads/hx) > /dev/null 2>&1
  sa=$(cd "$T/seed" && git rev-parse a)
  sb1=$(cd "$T/seed" && git rev-parse review-base/x)
  sm2=$(cd "$T/seed" && git rev-parse master)
  sm3=$(cd "$T/seed" && git rev-parse m3)
  sh=$(cd "$W" && git rev-parse HEAD)
  shx=$(cd "$W" && git rev-parse hx)
  th=$(cd "$W" && git rev-parse 'HEAD^{tree}')
  thx=$(cd "$W" && git rev-parse 'hx^{tree}')
  tm=$(cd "$W" && git merge-tree --write-tree "$sm2" "$sh")
  stamp="$W/.git/cc-cmds-check-push/$th"

  cprun() { (cd "$W" && env "$@" bash "$self" run 2>&1); }
  cvrun() { (cd "$W" && env "$@" bash "$self" verify 2>&1); }
  stamp_count() { find "$W/.git/cc-cmds-check-push" -type f ! -name '.stamp.*' 2>/dev/null | wc -l | tr -d ' '; }
  fh_line() { printf '%s\t\tbranch '"'"'%s'"'"' of %s\n' "$1" "${2:-master}" "$T/origin.git" > "$W/.git/FETCH_HEAD"; }
  hand_stamp() {  # <합침> <base출처> <대역>
    mkdir -p "$W/.git/cc-cmds-check-push"
    printf 'v=2\ncommit=%s\nat=t\nbash=x\n합침=%s\nbase=%s\nbase출처=%s\nfetch=t\ntested_tree=%s\nsections=없음\ngoals=없음\n절+베이스=없음\n충돌경로=없음\n대역=%s\n' \
      "$sh" "$1" "$sm2" "$2" "$tm" "$3" > "$stamp"
  }

  # --- the five head-mode cases of v1, kept --------------------------------------
  out=$(cvrun); rc=$?
  check "(1) 도장이 없으면 verify 는 1" "$rc" "1"
  out=$(cprun CC_CHECK_PUSH_MAKE="$T/bin/bundle-bad"); rc=$?
  if [ "$rc" != "0" ] && [ "$(stamp_count)" = "0" ]; then ok "(2) 대역이 실패하면 run 은 0 아닌 값이고 도장이 없다"; else bad "(2) 대역이 실패하면 run 은 0 아닌 값이고 도장이 없다" "rc=$rc stamps=$(stamp_count)"; fi
  : > "$T/order.log"
  out=$(cprun); rc=$?
  if [ "$rc" = "0" ] && [ "$(stamp_count)" = "1" ]; then ok "(3) 통과하면 도장이 하나 생긴다"; else bad "(3) 통과하면 도장이 하나 생긴다" "rc=$rc stamps=$(stamp_count) $out"; fi
  out=$(cvrun); rc=$?
  check "(3) 도장 뒤 verify 는 0" "$rc" "0"
  # The line check-push-remote.sh adds to a stamp it brings back.
  printf '원격=있음\n' >> "$stamp"
  out=$(cvrun); rc=$?
  check "(3) 원격=있음 줄이 붙은 도장도 verify 는 0" "$rc" "0"
  check "(3) 임시 복제본에서 lint, readme, check-cheap 을 차례로 부른다" "$(sed -n 's/^bundle:\([^|]*\)|.*$/\1/p' "$T/order.log" | tr '\n' ' ')" "lint readme check-cheap "
  check "F13 무인 런이 아니면 합침=안함 이고 head 트리를 시험한다" "$(check_push_field "$stamp" 합침) $(check_push_field "$stamp" tested_tree) $(check_push_field "$stamp" base출처)" "안함 $th 없음"
  (cd "$W" && sgit commit -q --amend -m 'H, reworded')
  out=$(cvrun); rc=$?
  check "(4) 메시지만 고친 같은 트리 커밋은 verify 통과" "$rc" "0"
  sh=$(cd "$W" && git rev-parse HEAD)
  rm -f "$stamp"

  # --- F12 무인 런, 신선한 FETCH_HEAD, 움직인 base ---------------------------------
  (cd "$W" && sgit fetch -q --no-tags --refmap= origin refs/heads/master) > /dev/null 2>&1
  check "F12 픽스처: 추적 ref 는 그대로 B1 이다" "$(cd "$W" && git rev-parse refs/remotes/origin/master)" "$sb1"
  : > "$T/order.log"
  : > "$T/seen.log"
  : > "$T/held.log"
  out=$(cprun CC_PIPELINE_RUN_ID=t CC_TEST_SLOTS=auto); rc=$?
  check "F12 통과" "$rc" "0"
  hasnt "F12 신선한 FETCH_HEAD 는 다시 받지 않는다" "$out" "다시 받는다"
  check "F12 base 는 FETCH_HEAD 의 sha" "$(check_push_field "$stamp" base) $(check_push_field "$stamp" base출처)" "$sm2 FETCH_HEAD"
  check "F12 tested_tree 가 따로 만든 merge-tree 와 같다" "$(check_push_field "$stamp" tested_tree)" "$tm"
  has "F12 make 대역이 base 에만 있는 파일을 본다" "$(cat "$T/seen.log")" "saw-base-only"
  case "$out" in "check-push: 시험 트리 — 합침=합침 base=$sm2 base출처=FETCH_HEAD head=$sh tree=$tm 절=없음 목표=없음 절+베이스=s2 fetch=20"*"BUNDLE lint"*) ok "F12 기록 줄이 검사보다 먼저 나온다" ;; *) bad "F12 기록 줄이 검사보다 먼저 나온다" "$out" ;; esac
  has "F12 묶음 단계마다 자리를 잡는다" "$out" "check-push: 자리 잡음 단계 lint (0초 대기)"
  has "F12 마지막 묶음 단계도 자리를 잡는다" "$out" "check-push: 자리 잡음 단계 check-cheap (0초 대기)"
  out=$(sed -n 's/=.*$//p' "$stamp" | tr '\n' ' ')
  check "F12 도장 v2 필드" "$out" "v commit at bash 합침 base base출처 fetch tested_tree sections goals 절+베이스 충돌경로 대역 병렬 자리대기 재사용 재사용절 시간예산 시도 CI몫 fetch베이스 유도목표 유도없음 유도릴리스 포화 CI몫절 무관실패 앞선실패 장소 기계 실행id 요청해시 이미지 도구 맥몫 "
  check "F12 맥에서 돈 도장의 장소" "$(for f in 장소 기계 실행id 요청해시 이미지 도구 맥몫; do printf '%s|' "$(check_push_field "$stamp" "$f")"; done)" "맥|$(uname -sm)|없음|없음|없음|없음|없음|"
  check "F12 실패가 없던 도장의 무관실패·앞선실패" "$(check_push_field "$stamp" 무관실패) $(check_push_field "$stamp" 앞선실패)" "없음 없음"
  hasnt "F12 실패가 없으면 무관 실패 줄도 앞선 실패 줄도 없다" "$out" " 실패 — "
  check "F12 무인 도장의 포화·CI몫절" "$(check_push_field "$stamp" 포화) $(check_push_field "$stamp" CI몫절)" "0/1500 없음"
  check "F12 재사용을 끈 실행의 도장은 재사용=꺼짐" "$(check_push_field "$stamp" 재사용)" "꺼짐"
  check "F12 재사용을 끈 실행의 도장은 재사용절=꺼짐" "$(check_push_field "$stamp" 재사용절)" "꺼짐"
  check "F12 사적 저장소에서는 자리를 기다리지 않는다" "$(check_push_field "$stamp" 자리대기)" "0"
  check "F12 자리를 잡은 묶음 단계는 CC_TEST_SLOT_HELD=1 을 받는다" "$(tr '\n' ' ' < "$T/held.log")" "lint:1 readme:1 check-cheap:1 "
  before=$(cksum < "$stamp")

  # --- F39 CC_TEST_SLOTS=0 -------------------------------------------------------
  stamp_keep="$T/stamp.keep"
  cp "$stamp" "$stamp_keep"
  rm -f "$stamp"
  : > "$T/held.log"
  out=$(cprun CC_PIPELINE_RUN_ID=t CC_TEST_SLOTS=0); rc=$?
  check "F39 자리를 끄면 통과하고 자리대기=0" "$rc $(check_push_field "$stamp" 자리대기)" "0 0"
  hasnt "F39 자리를 끄면 자리 잡음 줄이 없다" "$out" "자리 잡음"
  check "F39 자리를 끄면 묶음 단계에 CC_TEST_SLOT_HELD 가 없다" "$(tr '\n' ' ' < "$T/held.log")" "lint:unset readme:unset check-cheap:unset "
  rm -f "$stamp"
  : > "$T/held.log"
  # The run is unattended and CC_TEST_SLOTS is unset, so it follows the default
  # constant of scripts/test-slots.sh: the expected outcome is derived from it.
  v=$(CC_PIPELINE_RUN_ID=t && unset CC_TEST_SLOTS && ts_set_count 2>/dev/null && printf '%s' "$TS_N")
  out=$(cprun CC_PIPELINE_RUN_ID=t CC_TEST_SLOTS_DIR="$T/dflt-slots"); rc=$?
  check "F39 CC_TEST_SLOTS 가 없는 기본 실행은 통과하고 자리대기=0" "$rc $(check_push_field "$stamp" 자리대기)" "0 0"
  if [ "${v:-0}" -gt 0 ]; then
    has "F39 무인 기본값이 켜졌으면 기본 실행도 자리를 잡는다" "$out" "자리 잡음 단계 lint"
    check "F39 무인 기본값이 켜졌으면 묶음 단계가 CC_TEST_SLOT_HELD=1 을 받는다" "$(tr '\n' ' ' < "$T/held.log")" "lint:1 readme:1 check-cheap:1 "
    check "F39 무인 기본값이 켜졌으면 준 저장소를 쓴다" "$([ -e "$T/dflt-slots" ] && echo 있음 || echo 없음)" "있음"
  else
    hasnt "F39 기본 실행은 자리 잡음 줄이 없다" "$out" "자리 잡음"
    check "F39 기본 실행은 묶음 단계에 CC_TEST_SLOT_HELD 가 없다" "$(tr '\n' ' ' < "$T/held.log")" "lint:unset readme:unset check-cheap:unset "
    check "F39 기본 실행은 준 저장소를 만들지 않는다" "$([ -e "$T/dflt-slots" ] && echo 있음 || echo 없음)" "없음"
  fi
  # A step started without a slot at the wait cap passes CC_TEST_SLOT_HELD=1
  # on too: the only slot is held by a live process that is not this run.
  rm -f "$stamp"
  : > "$T/held.log"
  rm -rf "$T/free-slots"
  mkdir -p "$T/free-slots/slot-1"
  printf 'pool %s %s\n' "$$" "$(ts_fp "$$")" > "$T/free-slots/slot-1/owner"
  out=$(cprun CC_PIPELINE_RUN_ID=t CC_TEST_SLOTS=1 CC_TEST_SLOTS_DIR="$T/free-slots" CC_TEST_SLOTS_WAIT_MAX=0); rc=$?
  check "F39 상한에 닿아 자리 없이 띄운 묶음 단계는 통과한다" "$rc" "0"
  has "F39 자리 없이 띄운 묶음 단계는 상한 경고를 남긴다" "$out" "상한 0초에 닿았다, 자리 없이 띄운다 — 단계 lint"
  check "F39 자리 없이 띄운 묶음 단계도 CC_TEST_SLOT_HELD=1 을 받는다" "$(tr '\n' ' ' < "$T/held.log")" "lint:1 readme:1 check-cheap:1 "
  rm -rf "$T/free-slots"
  mv -f "$stamp_keep" "$stamp"

  # --- F19 head 모드는 합친 도장을 바꾸지 않는다 ------------------------------------
  out=$(cprun); rc=$?
  check "F19 head 모드 실행이 같은 트리의 합친 도장을 그대로 둔다" "$rc $(cksum < "$stamp")" "0 $before"
  has "F19 그 사실을 안내한다" "$out" "head 모드 도장으로 바꾸지 않는다"

  # --- F14 합친 트리 실패 -------------------------------------------------------
  : > "$T/gh.log"
  out=$(cprun CC_PIPELINE_RUN_ID=t CHECK_PUSH_SECTIONS=s1,s2); rc=$?
  check "F14 종료 1, 도장 없음" "$rc $(stamp_count)" "1 0"
  case "$out" in
    *"check-push: 합친 트리 실패 — base=$sm2 단계=절=s2,s1"*"head 만 다시 돌리기 (워크트리에서) — bash scripts/test-gate.sh --sections s1 헤드에 없는 항목=s2"*"bash scripts/test-tree.sh base-verdict --base $sm2 --head $sh --expect $tm --sections s2,s1 --jobs 4"*"gh run list --repo Nharu/cc-cmds --commit $sm2 --json workflowName,conclusion,databaseId — 워크플로마다, 런 없음 또는 진행 중이면 그 워크플로의 베이스 상태는 모름이다 (초록이 아니다)"*)
      ok "F14 메시지 넷이 차례로 나온다" ;;
    *) bad "F14 메시지 넷이 차례로 나온다" "$out" ;;
  esac
  hasnt "F14 원인 판정 줄은 repro 가 아니다" "$out" "test-tree.sh repro"
  hasnt "F14 기본 병렬에는 목록 전체 주의 줄이 없다" "$out" "CHECK_PUSH_JOBS=1 의 실패 단계는"
  hasnt "F14 gh run list 에 --workflow 가 없다" "$out" "--workflow"
  check "F14 gh 대역은 불리지 않았다" "$(cat "$T/gh.log")" ""

  # --- F35 원인 판정 줄은 실패한 항목만 base-verdict 에 넘긴다 ---------------------
  # An ancestor base with two goals of which only g1 fails: the line names g1
  # alone, and nothing of the sections or the passing goal.
  : > "$T/fail-g1"
  out=$(cprun CHECK_PUSH_BASE="$sa" CHECK_PUSH_GOALS=g1,g2); rc=$?
  rm -f "$T/fail-g1"
  check "F35 조상 목표 실패: 종료 1, 도장 없음" "$rc $(stamp_count)" "1 0"
  has "F35 조상 목표 실패: 단계는 실패한 목표 하나" "$out" "check-push: 합친 트리 실패 — base=$sa 단계=목표=g1"
  has "F35 조상 목표 실패: 원인 판정 줄이 실패한 목표만 넘긴다" "$out" "bash scripts/test-tree.sh base-verdict --base $sa --head $sh --expect $th --goals g1 --jobs 4"
  hasnt "F35 조상 목표 실패: 통과한 목표는 넘기지 않는다" "$out" "--goals g1,g2"
  out=$(cprun CC_PIPELINE_RUN_ID=t CHECK_PUSH_JOBS=1 CHECK_PUSH_SECTIONS=s1,s2); rc=$?
  check "F35 직렬 실패: 종료 1" "$rc" "1"
  has "F35 직렬 실패: 원인 판정 줄이 --jobs 1 을 넘긴다" "$out" "bash scripts/test-tree.sh base-verdict --base $sm2 --head $sh --expect $tm --sections s2,s1 --jobs 1"
  has "F35 직렬 실패: 목록 전체 주의 줄이 원인 판정 줄 다음에 나온다" "$out" "--jobs 1
check-push: CHECK_PUSH_JOBS=1 의 실패 단계는 목록 전체를 이름 댄다 — 원인 판정의 브랜치 결함 항목에는 이 트리에서 통과한 항목이 섞일 수 있다"

  # --- F20 순서 ----------------------------------------------------------------
  : > "$T/order.log"
  out=$(cprun CC_PIPELINE_RUN_ID=t CHECK_PUSH_JOBS=1 CHECK_PUSH_SECTIONS=s1 CHECK_PUSH_GOALS=g2,g1); rc=$?
  check "F20 통과" "$rc" "0"
  check "F20 묶음, 이어 절 한 번, 이어 목표 make 한 번" "$(grep -v -e 'gate:--list' -e 'print-rest-goals' "$T/order.log" | sed 's/|.*$//' | tr '\n' ' ')" "bundle:lint bundle:readme bundle:check-cheap gate:--sections s1 make:--no-print-directory g2 g1 "
  check "F20 CHECK_PUSH_JOBS=1 의 도장은 병렬=1" "$(check_push_field "$stamp" 병렬)" "1"

  # --- F30 잡 풀: 호출 모양, 순서, 격리, 기록 ----------------------------------------
  # g1 has no estimate, so it counts as the heaviest and starts with the lane;
  # g2 is the lightest and waits for a free slot of the two.
  : > "$T/order.log"; : > "$T/env.log"; : > "$T/recadd.log"
  printf 'test-gate: 예상 — 요청한 절 1개, needs 로 함께 도는 절 0개\ns1\t5\t실측\n@head\t1\t실측\nmake:g2\t1\t실측\nmake:g1\t-\t없음\n' > "$T/estimate.txt"
  out=$(cprun CC_PIPELINE_RUN_ID=t CHECK_PUSH_JOBS=2 CHECK_PUSH_SECTIONS=s1 CHECK_PUSH_GOALS=g2,g1); rc=$?
  check "F30 통과하고 도장은 병렬=2" "$rc $(check_push_field "$stamp" 병렬)" "0 2"
  has "F30 대역 gate 면 레인 분할 불가를 알린다" "$out" "check-push: 레인 분할 불가 — 한 레인으로 돈다"
  check "F30 절은 한 레인으로 한 번, 목표는 목표마다 make 한 번" "$(grep -e '^gate:--sections' -e '^make:--no-print-directory' "$T/order.log" | sort | tr '\n' ' ')" "gate:--sections s1 make:--no-print-directory g1 make:--no-print-directory g2 "
  check "F30 가장 가벼운 g2 가 마지막에 시작한다" "$(grep -e '^gate:--sections' -e '^make:--no-print-directory' "$T/order.log" | tail -n 1)" "make:--no-print-directory g2"
  has "F30 예상은 시험 트리의 test-gate 에 절과 목표를 함께 묻는다" "$(cat "$T/order.log")" "gate:--estimate --sections s1 --goals g2,g1 --timing-table "
  check "F30 잡 출력은 풀에 넣은 순서대로 찍힌다" "$(printf '%s\n' "$out" | sed -n 's/^=== check-push: 잡 \(.*\) ===$/\1/p' | tr '\n' '|')" "레인 1(s1)|목표 g2|목표 g1|"
  check "F30 잡이 끝날 때마다 끝 줄" "$(printf '%s\n' "$out" | grep -c '^check-push: 끝 — .* rc=0 [0-9]*초$')" "3"
  case "$(cat "$T/env.log")" in
    *"env:TMPDIR=$T/tmp/cc-test-tree."*"/pool/job-0/tmp|OUT=$T/tmp/cc-test-tree."*"/pool/job-0/marks.tsv|REC=$W/.git/cc-cmds-gate-timing.tsv"*)
      ok "F30 레인은 자기 TMPDIR·표지 파일과 메인 레포의 기록 경로를 받는다" ;;
    *) bad "F30 레인은 자기 TMPDIR·표지 파일과 메인 레포의 기록 경로를 받는다" "$(cat "$T/env.log")" ;;
  esac
  check "F30 목표 잡은 기록을 끈다" "$(grep -c '^menv:--no-print-directory g[12]|REC=off$' "$T/env.log")" "2"
  check "F30 끝난 목표의 소요를 메인 레포 기록에 한 번 넘긴다" "$(grep -c '^REC=' "$T/recadd.log") $(grep '^REC=' "$T/recadd.log") $(grep '^make:' "$T/recadd.log" | cut -f1 | sort | tr '\n' ' ')" "1 REC=$W/.git/cc-cmds-gate-timing.tsv make:g1 make:g2 "

  # --- F31 절과 목표가 함께 실패한다 ------------------------------------------------
  # s2 leaves the row file s1 refuses, so the lane fails and names s1 alone in
  # its rerun line; g1's make fails too, and every job still runs to its end.
  : > "$T/order.log"
  : > "$T/gate-rerun-line"; : > "$T/fail-g1"
  out=$(cprun CC_PIPELINE_RUN_ID=t CHECK_PUSH_FAIL_FAST=0 CHECK_PUSH_JOBS=4 CHECK_PUSH_SECTIONS=s1,s2 CHECK_PUSH_GOALS=g1,g2); rc=$?
  rm -f "$T/gate-rerun-line" "$T/fail-g1"
  check "F31 종료 1, 도장 없음" "$rc $(stamp_count)" "1 0"
  has "F31 단계가 실패한 절과 목표를 함께 든다" "$out" "check-push: 합친 트리 실패 — base=$sm2 단계=절=s1 목표=g1"
  has "F31 다시 돌리기 줄이 절과 목표를 한 줄에 싣는다" "$out" "head 만 다시 돌리기 (워크트리에서) — bash scripts/test-gate.sh --sections s1 && make --no-print-directory g1 헤드에 없는 항목=없음"
  check "F31 한 잡이 실패해도 모든 잡이 끝까지 돈다" "$(printf '%s\n' "$out" | grep -c '^check-push: 끝 — ')" "3"
  has "F31 실패한 목표를 이름 댄다" "$out" "check-push: 목표 g1 가 종료 코드 1 로 끝났다"

  # --- F32 합계 줄 없는 레인 ---------------------------------------------------------
  : > "$T/gate-no-total"
  out=$(cprun CC_PIPELINE_RUN_ID=t CHECK_PUSH_JOBS=2 CHECK_PUSH_SECTIONS=s1); rc=$?
  rm -f "$T/gate-no-total"
  check "F32 종료 코드 0 이어도 합계 줄이 없는 레인은 실패다" "$rc $(stamp_count)" "1 0"
  has "F32 합계 줄이 없다고 알린다" "$out" "check-push: 레인 1(s1) 의 출력에 합계 줄(test-gate: <n> passed, <n> failed)이 없다"

  # --- F33 CHECK_PUSH_JOBS 검증 -------------------------------------------------------
  : > "$T/order.log"
  for v in abc 0 -1 2x 04; do
    out=$(cprun CC_PIPELINE_RUN_ID=t CHECK_PUSH_JOBS="$v"); rc=$?
    check "F33 CHECK_PUSH_JOBS=$v → 2" "$rc" "2"
  done
  has "F33 거부가 변수를 이름 댄다" "$out" "check-push: CHECK_PUSH_JOBS=04 는 양의 정수가 아니다"
  check "F33 거부는 검사 전에 끝난다" "$(grep -c '^bundle:' "$T/order.log")" "0"
  out=$(cprun CC_PIPELINE_RUN_ID=t CHECK_PUSH_JOBS= CHECK_PUSH_GOALS=g2,g1); rc=$?
  check "F33 빈 값은 기본 4 이고 잡 수 2 로 줄인다" "$rc $(check_push_field "$stamp" 병렬)" "0 2"

  # --- F34 진행 줄 -------------------------------------------------------------------
  : > "$T/gate-slow"
  out=$(cprun CC_PIPELINE_RUN_ID=t CHECK_PUSH_JOBS=2 CC_CHECK_PUSH_PROGRESS_SECS=1 CHECK_PUSH_SECTIONS=s1 CHECK_PUSH_GOALS=g1); rc=$?
  rm -f "$T/gate-slow"
  rc=$(printf '%s\n' "$out" | grep -c '^check-push: 진행 — 끝난 잡 [0-9]/2 · 가장 오래 도는 잡 레인 1(s1) [0-9]*초째(예상 [^)]*) · 전체 [0-9]*초$')
  if [ "$rc" -ge 1 ]; then ok "F34 도는 동안 진행 줄이 정해진 모양으로 찍힌다 (${rc}줄)"; else bad "F34 도는 동안 진행 줄이 정해진 모양으로 찍힌다" "$out"; fi
  rm -f "$T/estimate.txt"
  : > "$T/order.log"
  out=$(cprun CC_PIPELINE_RUN_ID=t CHECK_PUSH_SECTIONS=s9); rc=$?
  check "F20 모르는 항목은 lint 전에 실패한다" "$rc $(grep -c '^bundle:' "$T/order.log")" "1 0"
  has "F20 모르는 항목을 이름 댄다" "$out" "check-push: 모르는 절 s9"
  out=$(cprun CC_PIPELINE_RUN_ID=t CHECK_PUSH_GOALS=s1); rc=$?
  has "F20 절을 목표로 주면 CHECK_PUSH_SECTIONS 를 이름 댄다" "$rc $out" "CHECK_PUSH_SECTIONS 로 준다"

  # --- F16 FETCH_HEAD 없음·오래됨 -------------------------------------------------
  # origin is reachable, so the run fetches the base once more and passes;
  # with origin out of reach that fetch fails and the run ends 4 before cloning.
  rm -f "$W/.git/FETCH_HEAD"
  out=$(cprun CC_PIPELINE_RUN_ID=t); rc=$?
  check "F16 FETCH_HEAD 없음 → 다시 받아 통과, base 는 origin master" "$rc $(stamp_count) $(check_push_field "$stamp" base)" "0 1 $sm2"
  has "F16 FETCH_HEAD 없음의 다시 받는다 줄" "$out" "check-push: 베이스를 쓸 수 없어 큐 입장 뒤 다시 받는다 — FETCH_HEAD 없음"
  hasnt "F16 다시 받아 통과하면 fetch 안내 줄이 없다" "$out" "먼저 git fetch"
  fh_line "$sm2"
  touch -t 202001010000 "$W/.git/FETCH_HEAD"
  out=$(cprun CC_PIPELINE_RUN_ID=t); rc=$?
  check "F16 오래된 FETCH_HEAD → 다시 받아 통과" "$rc $(stamp_count) $(check_push_field "$stamp" base)" "0 1 $sm2"
  has "F16 오래됨의 다시 받는다 줄" "$out" "check-push: 베이스를 쓸 수 없어 큐 입장 뒤 다시 받는다 — FETCH_HEAD 가 10분보다 오래됨"
  touch -t 202001010000 "$W/.git/FETCH_HEAD"
  (cd "$W" && git remote set-url origin "$T/nowhere.git")
  out=$(cprun CC_PIPELINE_RUN_ID=t); rc=$?
  (cd "$W" && git remote set-url origin "$T/origin.git")
  check "F16 오래됨에 origin 이 닿지 않으면 4, 도장 없음" "$rc $(stamp_count)" "4 0"
  has "F16 다시 받지 못했다 줄" "$out" "check-push: 베이스 master 를 다시 받지 못했다 — git fetch 종료 "
  hasnt "F16 복제 전에 끝난다" "$out" "시험 트리 —"

  # --- F26 새 base 에서 실패한 트리에는 도장이 없다 ---------------------------------
  fh_line "$sb1"
  out=$(cprun CC_PIPELINE_RUN_ID=t); rc=$?
  check "F26 base B1 과 합쳐 통과해 도장을 받는다" "$rc $(stamp_count) $(check_push_field "$stamp" base)" "0 1 $sb1"
  fh_line "$sm3"
  out=$(cprun CC_PIPELINE_RUN_ID=t); rc=$?
  check "F26 새 base 와 합쳐 실패하면 1 이고 그 열쇠의 도장이 없다" "$rc $(stamp_count)" "1 0"
  out=$(cvrun CC_PIPELINE_RUN_ID=t); rc=$?
  check "F26 그 뒤 verify 1" "$rc" "1"
  fh_line "$sb1"
  out=$(cprun CC_PIPELINE_RUN_ID=t); rc=$?
  touch -t 202001010000 "$W/.git/FETCH_HEAD"
  out=$(cprun CC_PIPELINE_RUN_ID=t); rc=$?
  check "F26 도장을 둔 뒤 FETCH_HEAD 를 묵히면 다시 받은 origin master 로 도장을 새로 쓴다" "$rc $(stamp_count) $(check_push_field "$stamp" base)" "0 1 $sm2"
  has "F26 묵힌 FETCH_HEAD 는 다시 받는다" "$out" "다시 받는다 — FETCH_HEAD 가 10분보다 오래됨"

  # --- F21 다른 base 브랜치 ---------------------------------------------------------
  (cd "$W" && sgit fetch -q --no-tags --refmap= origin refs/heads/review-base/x) > /dev/null 2>&1
  out=$(cprun CC_PIPELINE_RUN_ID=t CHECK_PUSH_BASE_BRANCH=review-base/x); rc=$?
  check "F21 CHECK_PUSH_BASE_BRANCH 의 FETCH_HEAD 줄이 base 다" "$rc $(check_push_field "$stamp" base)" "0 $sb1"
  out=$(cprun CC_PIPELINE_RUN_ID=t CHECK_PUSH_BASE_BRANCH='a..b'); rc=$?
  check "F21 형식이 틀린 브랜치 이름 → 2" "$rc" "2"

  # --- F17 지정 base ----------------------------------------------------------------
  out=$(cprun CC_PIPELINE_RUN_ID=t CHECK_PUSH_BASE="$sa"); rc=$?
  check "F17 더 오래된 조상을 지정하면 도장 base출처=지정, 합침=조상" "$rc $(check_push_field "$stamp" base출처) $(check_push_field "$stamp" 합침)" "0 지정 조상"
  hand_stamp 조상 지정 없음
  out=$(cvrun CC_PIPELINE_RUN_ID=t); rc=$?
  check "F17 base출처=지정 도장에 무인 verify 1" "$rc" "1"
  out=$(cprun CC_PIPELINE_RUN_ID=t CHECK_PUSH_BASE=no-such-ref); rc=$?
  check "F17 커밋으로 풀리지 않는 CHECK_PUSH_BASE → 2, 도장 없음" "$rc $(stamp_count)" "2 0"

  # --- F18 / F27 verify ---------------------------------------------------------
  mkdir -p "$W/.git/cc-cmds-check-push"
  printf 'commit=%s\nat=t\n' "$sh" > "$stamp"
  out=$(cvrun CC_PIPELINE_RUN_ID=t); rc=$?
  check "F18 무인 런의 v1 → 1" "$rc" "1"
  out=$(cvrun); rc=$?
  check "F18 인터랙티브 v1 → 0" "$rc" "0"
  has "F18 인터랙티브 v1 은 기록 없음을 찍는다" "$out" "check-push: 기록 없음(v1 도장)"
  hand_stamp 안함 없음 없음
  out=$(cvrun CC_PIPELINE_RUN_ID=t); rc=$?
  check "F18 무인 런의 안함 → 1" "$rc" "1"
  out=$(cvrun); rc=$?
  check "F18 인터랙티브 안함 → 0" "$rc" "0"
  has "F18 v2 도장이면 기록 줄을 찍는다" "$out" "check-push: 시험 트리 — 합침=안함 base=$sm2 base출처=없음 head=$sh tree=$tm"
  hand_stamp 합침 FETCH_HEAD 없음
  out=$(cvrun CC_PIPELINE_RUN_ID=t); rc=$?
  check "F18 무인 런의 합침·FETCH_HEAD·대역=없음 → 0" "$rc" "0"
  printf '원격=있음\n' >> "$stamp"
  out=$(cvrun CC_PIPELINE_RUN_ID=t); rc=$?
  check "F18 원격=있음 줄이 붙은 도장도 무인 verify 는 0" "$rc" "0"
  hand_stamp 합침 FETCH_HEAD 없음

  # --- F53 도장의 장소 ---------------------------------------------------------------
  # Each row: the lines after a merged stamp's own, verify's exit code for a
  # person and for an unattended run alike, and what a refusal names.
  here53=$(uname -sm)
  spot53=$'장소=스팟\n기계=Linux x86_64\n실행id=i-1\n요청해시=ab\n이미지=img sha256:1\n도구=bash 5\n맥몫=run/x.sh'
  row53() {  # <name> <lines> <rc> <said>
    local r o who
    for who in 사람 무인; do
      hand_stamp 합침 FETCH_HEAD 없음
      [ -z "$2" ] || printf '%s\n' "$2" >> "$stamp"
      if [ "$who" = 무인 ]; then o=$(cvrun CC_PIPELINE_RUN_ID=t); else o=$(cvrun); fi
      r=$?
      check "F53 $1 — $who verify" "$r $([ -f "$stamp" ] && echo 남음)" "$3 남음"
      [ -z "$4" ] || has "F53 $1 — $who verify 의 말" "$o" "$4"
    done
  }
  row53 "장소가 없는 도장은 맥으로 읽는다" "" 0 "check-push: 장소 — 맥 · 기계 없음"
  row53 "이 기계의 맥 도장" "장소=맥"$'\n'"기계=$here53" 0 "check-push: 장소 — 맥 · 기계 $here53"
  row53 "다른 기계의 맥 도장" $'장소=맥\n기계=Plan9 mips' 1 "기계=Plan9 mips 가 이 기계($here53)가 아니다. 이 기계에서 bash scripts/check-push.sh run"
  row53 "기계가 없는 맥 도장" "장소=맥" 1 "기계=(필드 없음)"
  row53 "스팟 도장" "$spot53" 0 "check-push: 장소 — 스팟 · 기계 Linux x86_64 · 실행id i-1 · 맥몫 run/x.sh"
  for f53 in 실행id 요청해시 이미지 도구; do
    row53 "$f53 가 없는 스팟 도장" "$(printf '%s\n' "$spot53" | grep -v "^$f53=")" 1 "스팟 도장에 $f53 값이 없다"
    row53 "$f53 가 없음인 스팟 도장" "$(printf '%s\n' "$spot53" | grep -v "^$f53=")"$'\n'"$f53=없음" 1 "스팟 도장에 $f53 값이 없다"
  done
  row53 "모르는 장소" "장소=달" 1 "모르는 장소=달"
  row53 "빈 장소" "장소=" 1 "모르는 장소="
  row53 "원격이 돌려준 다른 기계의 도장" $'장소=맥\n기계=Linux x86_64\n원격=있음' 0 "check-push: 장소 — 원격 · 기계 Linux x86_64 · 맥몫 없음"
  row53 "맥몫이 있는 원격의 도장" $'장소=맥\n기계=Linux x86_64\n원격=있음\n맥몫=84\n맥몫베이스=b\n맥몫트리=t\n맥몫합침=합침' 0 "check-push: 장소 — 원격 · 기계 Linux x86_64 · 맥몫 84"
  hand_stamp 합침 지정 없음
  printf '%s\n' "$spot53" >> "$stamp"
  out=$(cvrun CC_PIPELINE_RUN_ID=t); rc=$?
  check "F53 베이스를 지정한 스팟 도장에 무인 verify 1" "$rc" "1"
  has "F53 그 거부는 베이스 지정을 말한다" "$out" "CHECK_PUSH_BASE 로 base 를 지정한"
  # A head-mode pass keeps a merged stamp only when verify would take its place.
  hand_stamp 합침 FETCH_HEAD 없음
  printf '%s\n' "$spot53" >> "$stamp"
  before53=$(cksum < "$stamp")
  out=$(cprun); rc=$?
  check "F53 head 모드 실행이 스팟의 합친 도장을 그대로 둔다" "$rc $(cksum < "$stamp")" "0 $before53"
  hand_stamp 합침 FETCH_HEAD 없음
  printf '장소=맥\n기계=Plan9 mips\n' >> "$stamp"
  out=$(cprun); rc=$?
  check "F53 head 모드 실행이 다른 기계의 합친 도장을 이번 도장으로 바꾼다" \
    "$rc $(check_push_field "$stamp" 합침) $(check_push_field "$stamp" 장소) $(check_push_field "$stamp" 기계)" "0 안함 맥 $here53"
  hand_stamp 합침 FETCH_HEAD 없음

  # --- F48 무인 실행의 출력 보존 -----------------------------------------------------
  # kp <name> <verb> <env>... runs the verb with stdout and stderr in files of
  # their own and prints its exit code; kon does it with the keep on in $K.
  kp() { local n="$1" v="$2"; shift 2; (cd "$W" && env "$@" bash "$self" "$v" > "$T/kp-$n.out" 2> "$T/kp-$n.err"); printf '%s' "$?"; }
  kon() { local n="$1" v="$2"; shift 2; kp "$n" "$v" CC_PIPELINE_RUN_ID=t CC_CHECK_PUSH_KEEP= CC_CHECK_PUSH_KEEP_ACTIVE= CC_CHECK_PUSH_KEEP_DIR="$K" "$@"; }
  kcount() { find "$1" -maxdepth 1 -type f -name '*.log' 2>/dev/null | wc -l | tr -d ' '; }
  ksame() { if cmp -s "$T/kp-$2.out" "$T/kp-$3.out" && cmp -s "$T/kp-$2.err" "$T/kp-$3.err"; then ok "$1"; else bad "$1" "$2 와 $3 의 출력이 다르다"; fi; }
  knew() { find "$K" -maxdepth 1 -type f -name '*.log' | sort > "$T/k-now"; comm -13 "$T/k-seen" "$T/k-now" | head -n 1; cp "$T/k-now" "$T/k-seen"; }
  K="$T/keep"
  : > "$T/k-seen"
  cp "$stamp" "$T/stamp.f48"
  rc=$(kp off0 verify CC_PIPELINE_RUN_ID=t)
  out=$(kon on0 verify CC_PIPELINE_STAGE_ID='A#9')
  check "F48 verify 0 — 보존 끔과 켬의 종료 코드" "$rc $out" "0 0"
  ksame "F48 verify 0 — 표준 출력과 표준 오류가 각각 같은 바이트다" off0 on0
  check "F48 verify 0 — 파일 하나" "$(kcount "$K")" "1"
  kf=$(knew)
  check "F48 파일 이름은 시작 시각과 pid" "$(basename "$kf" | grep -cE '^[0-9]{8}T[0-9]{6}Z-[0-9]+\.log$') $(basename "$kf" | cut -d- -f1)" "1 $(sed -n 's/^시작=//p' "$kf" | tr -d ':-')"
  check "F48 머리 줄" "$(sed -n '1p;3,5p;7p' "$kf" | tr '\n' '|')" "# cc-check-push-out v1|런=t|스테이지=A#9|동사=verify|# 출력|"
  check "F48 시작= 은 ISO UTC" "$(sed -n '2p' "$kf" | grep -cE '^시작=[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z$')" "1"
  check "F48 워크트리= 는 실행한 디렉터리" "$(sed -n '6p' "$kf")" "워크트리=$(cd "$W" && pwd -P)"
  check "F48 꼬리 줄" "$(tail -n 3 "$kf" | sed -n '1p;3p' | tr '\n' '|')" "# 끝|종료코드=0|"
  check "F48 끝= 은 ISO UTC" "$(tail -n 2 "$kf" | head -n 1 | grep -cE '^끝=[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z$')" "1"
  check "F48 마지막 줄이 종료코드" "$(tail -n 1 "$kf")" "종료코드=0"
  sed -n '/^# 출력$/,/^# 끝$/p' "$kf" | sed '1d;$d' | sort > "$T/k-body"
  cat "$T/kp-on0.out" "$T/kp-on0.err" | sort > "$T/k-want"
  if cmp -s "$T/k-body" "$T/k-want"; then ok "F48 # 출력 과 # 끝 사이가 자식의 출력 줄이다"; else bad "F48 # 출력 과 # 끝 사이가 자식의 출력 줄이다" "$(diff "$T/k-want" "$T/k-body" | head -n 5)"; fi
  rm -f "$stamp"
  rc=$(kp off1 verify CC_PIPELINE_RUN_ID=t)
  out=$(kon on1 verify)
  check "F48 verify 1 — 종료 코드" "$rc $out" "1 1"
  ksame "F48 verify 1 — 같은 바이트" off1 on1
  check "F48 verify 1 — 파일이 하나 는다" "$(kcount "$K")" "2"
  kf=$(knew)
  check "F48 빈 스테이지 id 는 -" "$(sed -n '4p' "$kf")" "스테이지=-"
  check "F48 verify 1 — 마지막 줄" "$(tail -n 1 "$kf")" "종료코드=1"
  cp "$T/stamp.f48" "$stamp"
  [ ! -f "$W/.git/FETCH_HEAD" ] || cp -p "$W/.git/FETCH_HEAD" "$T/fh.f48"
  rm -f "$W/.git/FETCH_HEAD"
  # A missing FETCH_HEAD is fetched again after admission, so origin is put
  # out of reach for this pair to keep the run ending 4 before cloning.
  (cd "$W" && git remote set-url origin "$T/nowhere.git")
  rc=$(kp off4 run CC_PIPELINE_RUN_ID=t)
  cp "$T/stamp.f48" "$stamp"
  # The failed fetch leaves an empty FETCH_HEAD behind; the second run has to
  # meet the same missing file for the two outputs to be compared.
  rm -f "$W/.git/FETCH_HEAD"
  out=$(kon on4 run)
  (cd "$W" && git remote set-url origin "$T/origin.git")
  check "F48 run 4 — 종료 코드" "$rc $out" "4 4"
  ksame "F48 run 4 — 같은 바이트" off4 on4
  check "F48 run 4 — 파일이 하나 는다" "$(kcount "$K")" "3"
  kf=$(knew)
  check "F48 run 4 — 동사와 마지막 줄" "$(sed -n '5p' "$kf") $(tail -n 1 "$kf")" "동사=run 종료코드=4"
  cp "$T/stamp.f48" "$stamp"
  [ ! -f "$T/fh.f48" ] || cp -p "$T/fh.f48" "$W/.git/FETCH_HEAD"
  out=$(kon x1 verify CC_PIPELINE_RUN_ID=)
  check "F48 꺼짐 — CC_PIPELINE_RUN_ID 가 비면 파일이 늘지 않는다" "$(kcount "$K")" "3"
  out=$(kon x2 verify CC_CHECK_PUSH_KEEP=0)
  check "F48 꺼짐 — CC_CHECK_PUSH_KEEP=0" "$(kcount "$K")" "3"
  out=$(kon x3 verify CC_CHECK_PUSH_KEEP_ACTIVE=1)
  check "F48 꺼짐 — CC_CHECK_PUSH_KEEP_ACTIVE=1" "$(kcount "$K")" "3"
  out=$(kon x4 bogus)
  check "F48 꺼짐 — 동사가 아닌 인자는 2 이고 파일이 늘지 않는다" "$out $(kcount "$K")" "2 3"
  mkdir -p "$T/keep-age"
  : > "$T/keep-age/old.log"
  : > "$T/keep-age/recent.log"
  : > "$T/keep-age/old.txt"
  touch -t 202001010000 "$T/keep-age/old.log" "$T/keep-age/old.txt"
  out=$(kon age verify CC_CHECK_PUSH_KEEP_DIR="$T/keep-age")
  check "F48 30일이 지난 *.log 만 지운다" "$([ -e "$T/keep-age/old.log" ] && echo 남음 || echo 지움) $([ -e "$T/keep-age/recent.log" ] && echo 남음 || echo 지움) $([ -e "$T/keep-age/old.txt" ] && echo 남음 || echo 지움)" "지움 남음 남음"
  : > "$T/keep-file"
  rc=$(kp offb verify CC_PIPELINE_RUN_ID=t)
  out=$(kon bad verify CC_CHECK_PUSH_KEEP_DIR="$T/keep-file/sub")
  check "F48 디렉터리를 만들 수 없어도 종료 코드는 그대로" "$out" "$rc"
  check "F48 디렉터리를 만들 수 없으면 표준 오류 첫 줄이 경고" "$(head -n 1 "$T/kp-bad.err" | grep -c '^check-push: 출력 보존 실패 — ')" "1"
  tail -n +2 "$T/kp-bad.err" > "$T/kp-bad2.err"
  if cmp -s "$T/kp-bad2.err" "$T/kp-offb.err"; then ok "F48 경고 뒤 표준 오류는 끈 실행과 같다"; else bad "F48 경고 뒤 표준 오류는 끈 실행과 같다" "$(diff "$T/kp-offb.err" "$T/kp-bad2.err" | head -n 5)"; fi
  if cmp -s "$T/kp-bad.out" "$T/kp-offb.out"; then ok "F48 경고가 나도 표준 출력은 끈 실행과 같다"; else bad "F48 경고가 나도 표준 출력은 끈 실행과 같다" "다름"; fi
  fh_line "$sm2"
  out=$(cprun CC_PIPELINE_RUN_ID=t CC_TEST_TREE_SHARD="$T/bin/shard"); rc=$?
  has "F27 기록 줄에 대역 이름들" "$out" "대역=CC_CHECK_PUSH_MAKE,CC_TEST_TREE_GATE,CC_TEST_TREE_SHARD,CC_TEST_TREE_MAKE,CC_TEST_TREE_GH,CC_CHECK_PUSH_LOAD_SAMPLE"
  check "F27 도장에 대역 이름들" "$(check_push_field "$stamp" 대역)" "CC_CHECK_PUSH_MAKE,CC_TEST_TREE_GATE,CC_TEST_TREE_SHARD,CC_TEST_TREE_MAKE,CC_TEST_TREE_GH,CC_CHECK_PUSH_LOAD_SAMPLE"
  out=$(cprun CC_PIPELINE_RUN_ID=t CC_CHECK_PUSH_REQUIRED_CONTEXTS=없음); rc=$?
  has "F27 필수 체크 대역도 대역 이름에 든다" "$out" "CC_TEST_TREE_GH,CC_CHECK_PUSH_LOAD_SAMPLE,CC_CHECK_PUSH_REQUIRED_CONTEXTS fetch베이스="
  out=$(cvrun CC_PIPELINE_RUN_ID=t); rc=$?
  check "F27 무인 verify 는 대역 도장에 1" "$rc" "1"
  out=$(cvrun); rc=$?
  check "F27 인터랙티브 verify 는 대역 도장에 0" "$rc" "0"
  sed 's/^대역=.*$/대역=없음/' "$stamp" > "$T/stamp.tmp" && mv -f "$T/stamp.tmp" "$stamp"
  out=$(cvrun CC_PIPELINE_RUN_ID=t); rc=$?
  check "F27 그 줄만 대역=없음 으로 바꾸면 무인 verify 0" "$rc" "0"
  out=$(cvrun); rc=$?
  check "F27 인터랙티브 verify 도 0" "$rc" "0"

  # --- F15 충돌 ------------------------------------------------------------------
  (cd "$W" && sgit checkout -q hx) > /dev/null 2>&1
  out=$(cprun CC_PIPELINE_RUN_ID=t); rc=$?
  check "F15 충돌이면 head 를 시험하고 통과한다" "$rc" "0"
  has "F15 head 만 시험했고 CI 런이 없다는 줄" "$out" "check-push: 합침=충돌 base-only.txt — 합친 트리는 시험하지 않았다, CI 런 없음"
  hasnt "F15 합침=합침 줄이 없다" "$out" "합침=합침"
  check "F15 도장 합침=충돌, 경로, 시험한 트리는 head" "$(check_push_field "$W/.git/cc-cmds-check-push/$thx" 합침) $(check_push_field "$W/.git/cc-cmds-check-push/$thx" 충돌경로) $(check_push_field "$W/.git/cc-cmds-check-push/$thx" tested_tree)" "충돌 base-only.txt $thx"
  sed 's/^대역=.*$/대역=없음/' "$W/.git/cc-cmds-check-push/$thx" > "$T/stamp.tmp" && mv -f "$T/stamp.tmp" "$W/.git/cc-cmds-check-push/$thx"
  out=$(cvrun CC_PIPELINE_RUN_ID=t); rc=$?
  check "F15 같은 필드에 대역=없음 인 v2 도장에 무인 verify 0" "$rc" "0"
  (cd "$W" && sgit checkout -q h) > /dev/null 2>&1

  # --- F29 무인 런에서 gate.sh 를 바꾼 head 는 절을 지명한다 -------------------------
  # The seed history has no gate.sh, so the head that changes it is one more
  # commit on top of h rather than an edit of the seed: the fixed shas the cases
  # above read stay where they are. The unattended cases above name no section
  # and still end as before, because their heads leave gate.sh absent.
  (
    cd "$W" || exit 1
    sgit checkout -q -b hg h && mkdir -p plugins/cc-cmds/orchestrator \
      && printf 'g\n' > plugins/cc-cmds/orchestrator/gate.sh && sgit add -A && sgit commit -q -m G
  ) > /dev/null 2>&1 || bad "F29 픽스처" "gate.sh 커밋 실패"
  tg=$(cd "$W" && git rev-parse 'HEAD^{tree}')
  fh_line "$sm2"
  : > "$T/order.log"
  out=$(cprun CC_PIPELINE_RUN_ID=t); rc=$?
  check "F29 무인, gate.sh 를 바꾼 head, 절 없음 → 2" "$rc" "2"
  has "F29 거부가 CHECK_PUSH_SECTIONS 로 절을 지명하라고 알린다" "$out" "CHECK_PUSH_SECTIONS=<id,...> 로 바꾼 축의 test-gate 절을 지명해 다시 부른다"
  hasnt "F29 거부는 복제 전에 끝난다" "$out" "시험 트리 —"
  check "F29 검사를 부르지 않았고 그 트리에 도장이 없다" "$(grep -c '^bundle:' "$T/order.log") $([ -f "$W/.git/cc-cmds-check-push/$tg" ] && echo 있음 || echo 없음)" "0 없음"
  out=$(cprun CC_PIPELINE_RUN_ID=t CHECK_PUSH_GOALS=g1); rc=$?
  check "F29 목표만 준 무인 실행도 → 2" "$rc" "2"
  out=$(cprun CC_PIPELINE_RUN_ID=t CHECK_PUSH_SECTIONS=s1); rc=$?
  hasnt "F29 절을 주면 거부 문면이 없다" "$out" "시험할 절을 지명해야 한다"
  has "F29 절을 주면 검사로 나아간다" "$out" "시험 트리 —"
  out=$(cprun); rc=$?
  hasnt "F29 대화형 실행은 거부하지 않는다" "$out" "시험할 절을 지명해야 한다"
  (cd "$W" && sgit checkout -q h) > /dev/null 2>&1
  fh_line "$sm2"
  out=$(cprun CC_PIPELINE_RUN_ID=t); rc=$?
  check "F29 gate.sh 를 바꾸지 않은 head 는 절 없이도 통과한다" "$rc" "0"
  hasnt "F29 그때 거부 문면이 없다" "$out" "시험할 절을 지명해야 한다"
  (cd "$W" && sgit checkout -q hg) > /dev/null 2>&1
  fh_line 0123456789abcdef0123456789abcdef01234567
  out=$(cprun CC_PIPELINE_RUN_ID=t); rc=$?
  check "F29 base 커밋 객체가 없으면 → 4" "$rc" "4"
  hasnt "F29 그때 거부 문면이 없다 (객체 없음 갈래를 가리지 않는다)" "$out" "시험할 절을 지명해야 한다"
  has "F29 그때 fetch 를 안내한다" "$out" "객체 없음 — 0123456789abcdef0123456789abcdef01234567"
  (cd "$W" && sgit checkout -q h) > /dev/null 2>&1

  # --- F41 통과 재사용 -------------------------------------------------------------
  # Through the doubles check-cheap reads h.txt and goal g1 reads goals.txt;
  # git-cc makes check-cheap run git, which counts as reading the whole tree.
  # Each case commits on branch hr, so the trees are new to the stamp cases
  # around it. A volume where reads do not move the access time records
  # nothing, so every case checks the same thing on both and only the
  # expected reuse differs.
  local items_dir v crec
  items_dir="$W/.git/cc-cmds-check-push-items"
  rm -rf "$items_dir"
  v=0
  if tr_canary "$T/probe"; then v=1; fi
  rm -rf "$T/probe" "$T/probe".*
  ve() { if [ "$v" = 1 ]; then printf '%s' "$1"; else printf '%s' "$2"; fi; }
  cur_tree() { (cd "$W" && git rev-parse 'HEAD^{tree}'); }
  cur_reuse() { check_push_field "$W/.git/cc-cmds-check-push/$(cur_tree)" 재사용; }
  cur_field() { check_push_field "$W/.git/cc-cmds-check-push/$(cur_tree)" "$1"; }
  rw() { (cd "$W" && printf '%b' "$2" > "$1" && sgit add -A && sgit commit -q -m r) > /dev/null 2>&1; }
  crr() { cprun "$@" CHECK_PUSH_REUSE=1 CHECK_PUSH_JOBS=2 CHECK_PUSH_GOALS=g1; }
  cirun() { (cd "$W" && env "$@" bash "$self" items 2>&1); }
  printf 'h.txt\n' > "$T/reads-cc"
  printf 'goals.txt\n' > "$T/reads-g1"
  (cd "$W" && sgit checkout -q -b hr h) > /dev/null 2>&1
  rw r.txt 'r\n'
  : > "$T/cwd.log"
  out=$(crr); rc=$?
  check "F41 첫 실행은 통과하고 재사용이 없다" "$rc $(cur_reuse)" "0 없음"
  check "F41 재사용을 켠 실행의 도장은 다시 쓴 절이 없으면 재사용절=없음" "$(cur_field 재사용절)" "없음"
  has "F41 check-cheap 은 자기 항목 체크아웃에서 돈다" "$(cat "$T/cwd.log")" "/items/cc git="
  has "F41 check-cheap 환경의 PATH 맨 앞에 git 감시 꼴" "$(cat "$T/cwd.log")" "/items/cc.shim/git"
  check "F41 통과한 두 항목의 기록" "$(ls "$items_dir" 2>/dev/null | tr '\n' ' ')" "$(ve 'make:check-cheap make:g1 ' '')"
  : > "$T/cwd.log"
  out=$(crr); rc=$?
  check "F41 같은 트리의 다음 실행은 두 항목을 재사용한다" "$rc $(cur_reuse)" "0 $(ve make:check-cheap,make:g1 없음)"
  check "F41 재사용한 check-cheap 은 돌지 않는다" "$(grep -c '^cc ' "$T/cwd.log")" "$(ve 0 1)"
  check "F41 재사용한 항목마다 재사용 줄" "$(printf '%s\n' "$out" | grep -c '^check-push: 재사용 make:.* ← ')" "$(ve 2 0)"
  rw sections/s1.sh '[ ! -e rows.txt ] # longer\n'
  out=$(crr); rc=$?
  check "F41 읽지 않은 파일의 내용과 크기만 바뀐 트리는 두 항목을 재사용한다" "$rc $(cur_reuse)" "0 $(ve make:check-cheap,make:g1 없음)"
  rw h.txt 'h2\n'
  : > "$T/cwd.log"
  out=$(crr); rc=$?
  check "F41 읽은 파일이 바뀌면 그 항목만 다시 돈다" "$rc $(cur_reuse) $(grep -c '^cc ' "$T/cwd.log")" "0 $(ve make:g1 없음) 1"
  rw new.txt 'n\n'
  out=$(crr); rc=$?
  check "F41 경로가 늘면 두 항목 모두 다시 돈다" "$rc $(cur_reuse)" "0 없음"
  rw sections/s1.sh ''
  out=$(crr); rc=$?
  check "F41 읽지 않은 파일이 비면 두 항목 모두 다시 돈다" "$rc $(cur_reuse)" "0 없음"
  out=$(crr -u CC_TEST_TREE_GH); rc=$?
  check "F41 대역이 다르면 다시 돈다" "$rc $(cur_reuse)" "0 없음"
  # One record per item and tree: the pass under the other doubles replaced it.
  out=$(crr); rc=$?
  check "F41 대역이 다른 통과가 그 트리의 기록을 바꿔 원래 대역의 실행도 다시 돈다" "$rc $(cur_reuse)" "0 없음"
  for crec in "$items_dir"/*/*; do
    [ -f "$crec" ] || continue
    awk -F'\t' 'BEGIN { OFS = "\t" } $1 == "시각" { $2 = 1000 } { print }' "$crec" > "$T/rec.tmp" && mv -f "$T/rec.tmp" "$crec"
  done
  out=$(crr); rc=$?
  check "F41 24시간보다 오래된 기록은 쓰지 않는다" "$rc $(cur_reuse)" "0 없음"
  : > "$T/git-cc"
  rw h.txt 'h3\n'
  out=$(crr); rc=$?
  check "F41 git 을 부른 check-cheap 은 트리 전체를 읽은 것으로 기록된다" "$rc $(awk -F'\t' '$1 == "트리전체" { print $2 }' "$items_dir/make:check-cheap/$(cur_tree)" 2>/dev/null)" "0 $(ve 예 '')"
  out=$(crr); rc=$?
  check "F41 트리 전체 기록은 같은 트리·커밋·base 에서 재사용한다" "$rc $(cur_reuse)" "0 $(ve make:check-cheap,make:g1 없음)"
  rw r.txt 'r2\n'
  out=$(crr); rc=$?
  check "F41 트리 전체 기록은 읽지 않은 파일만 바뀌어도 다시 돈다" "$rc $(cur_reuse)" "0 $(ve make:g1 없음)"
  rm -f "$T/git-cc"
  # Goal g1 runs the commands of $T/run-g1 in its item checkout, and each case
  # reads the 트리전체 field of the record that run leaves. The record of the
  # tree is removed first, so g1 runs again on the same tree.
  sgit init -q "$T/fx" > /dev/null 2>&1
  (cd "$T/fx" && printf 'f\n' > f && sgit add f && sgit commit -q -m f) > /dev/null 2>&1
  printf 'outside\n' > "$T/outside.txt"
  gw() {  # <case> <commands run by g1 in its checkout> <트리전체 expected>
    printf 'ck=$(pwd -P)\n%s\n' "$2" > "$T/run-g1"
    rm -rf "$items_dir/make:g1" "$T/fxc" "$T/cpo"
    out=$(crr); rc=$?
    rm -f "$T/run-g1"
    check "F41 $1" "$rc $(awk -F'\t' '$1 == "트리전체" { print $2 }' "$items_dir/make:g1/$(cur_tree)" 2>/dev/null)" "0 $(ve "$3" '')"
  }
  gw "-C 로 체크아웃을 향한 git 은 트리 전체" "cd \"$T/fx\" && git -C \"\$ck\" status > /dev/null 2>&1" 예
  gw "GIT_DIR 로 체크아웃을 향한 git 은 트리 전체" "cd \"$T/fx\" && GIT_DIR=\"\$ck/.git\" git status > /dev/null 2>&1" 예
  gw "체크아웃을 경로 인자로 받은 git 은 트리 전체" "cd \"$T\" && git clone -q \"\$ck\" \"$T/fxc\" > /dev/null 2>&1" 예
  gw "픽스처 저장소만 향한 git 은 트리 전체가 아니다" "git -C \"$T/fx\" status > /dev/null 2>&1" 아니오
  gw "작업 디렉터리만 체크아웃 안이고 밖을 밖으로 복제한 git 은 트리 전체가 아니다" "git clone -q \"$T/fx\" \"$T/fxc\" > /dev/null 2>&1" 아니오
  gw "작업 디렉터리에서 저장소를 찾은 git 은 .git 의 atime 으로 트리 전체" "git rev-parse HEAD > /dev/null 2>&1" 예
  tr_os_init
  if [ "$TR_OS" = bsd ]; then
    gw "체크아웃 파일을 이 OS 의 복제 선택지(-c)로 복사한 cp 는 트리 전체" "cp -c h.txt \"$T/cpo\"" 예
    gw "체크아웃 밖 파일만 복제 선택지(-c)로 복사한 cp 는 트리 전체가 아니다" "cp -c \"$T/outside.txt\" \"$T/cpo\"" 아니오
  else
    gw "체크아웃 파일을 이 OS 의 복제 선택지(--reflink=auto)로 복사한 cp 는 트리 전체" "cp --reflink=auto h.txt \"$T/cpo\"" 예
    gw "체크아웃 밖 파일만 복제 선택지(--reflink=auto)로 복사한 cp 는 트리 전체가 아니다" "cp --reflink=auto \"$T/outside.txt\" \"$T/cpo\"" 아니오
  fi
  gw "복제 선택지 없이 체크아웃 파일을 복사한 cp 는 트리 전체가 아니다" "cp h.txt \"$T/cpo\"" 아니오
  rm -rf "$T/fx" "$T/fxc" "$T/cpo" "$T/outside.txt"
  fh_line "$sm2"
  out=$(crr CC_PIPELINE_RUN_ID=t); rc=$?
  check "F41 합친 트리의 첫 실행은 head 트리의 기록을 쓰지 않는다" "$rc $(cur_reuse)" "0 없음"
  out=$(crr CC_PIPELINE_RUN_ID=t); rc=$?
  check "F41 같은 HEAD 와 base 의 합친 트리는 다음 실행이 재사용한다" "$rc $(cur_reuse) $(check_push_field "$W/.git/cc-cmds-check-push/$(cur_tree)" 합침)" "0 $(ve make:check-cheap,make:g1 없음) 합침"
  : > "$T/fail-g2"
  out=$(cprun CHECK_PUSH_REUSE=1 CHECK_PUSH_JOBS=2 CHECK_PUSH_GOALS=g1,g2); rc=$?
  rm -f "$T/fail-g2"
  check "F41 실패한 목표는 기록을 남기지 않는다" "$rc $([ -e "$items_dir/make:g2" ] && echo 있음 || echo 없음)" "1 없음"
  before=$(cksum < "$W/.git/cc-cmds-check-push/$(cur_tree)")
  rm -rf "$items_dir"
  : > "$T/order.log"
  out=$(cirun CC_PIPELINE_RUN_ID=t CHECK_PUSH_REUSE=1 CHECK_PUSH_JOBS=2 CHECK_PUSH_GOALS=g1 CHECK_PUSH_SECTIONS=s1); rc=$?
  check "F41 items 는 통과하고 합친 도장을 그대로 둔다" "$rc $(cksum < "$W/.git/cc-cmds-check-push/$(cur_tree)")" "0 $before"
  check "F41 items 는 묶음에서 check-cheap 을 부르고 절을 컷 다이제스트 뒤 레인으로 돌린다" "$(grep -e '^bundle:' -e '^gate:--sections' "$T/order.log" | sed 's/|.*$//' | tr '\n' ' ')" "bundle:check-cheap gate:--sections s1 --cut-digest gate:--sections s1 "
  has "F41 items 통과 줄은 다시 쓴 절이 없으면 재사용절=없음" "$out" "재사용절=없음). 도장은 건드리지 않는다"
  has "F41 items 통과 줄" "$out" "check-push: items 통과 — 커밋 "
  check "F41 items 의 통과 기록에 레인 기록이 더해진다" "$(ls "$items_dir" 2>/dev/null | tr '\n' ' ')|$(ls "$items_dir/lane" 2>/dev/null | wc -l | tr -d ' ')" "$(ve 'lane make:check-cheap make:g1 |1' '|0')"
  : > "$T/order.log"
  out=$(cirun CC_PIPELINE_RUN_ID=t CHECK_PUSH_REUSE=1 CHECK_PUSH_JOBS=2 CHECK_PUSH_GOALS=g1 CHECK_PUSH_SECTIONS=s1); rc=$?
  check "F41 다음 items 는 레인 기록으로 절을 다시 쓰고 돌리지 않는다" "$rc|$(grep -c '^gate:--sections s1$' "$T/order.log")" "0|$(ve 0 1)"
  has "F41 다음 items 의 통과 줄에 다시 쓴 절" "$out" "$(ve '재사용절=s1)' '재사용절=없음)')"
  has "F41 다시 쓴 절마다 재사용 절 줄" "$out" "$(ve 'check-push: 재사용 절 s1 ← ' 'check-push: items 통과')"
  out=$(cprun CC_PIPELINE_RUN_ID=t CHECK_PUSH_REUSE=1 CHECK_PUSH_JOBS=2 CHECK_PUSH_GOALS=g1 CHECK_PUSH_SECTIONS=s1); rc=$?
  check "F41 items 가 남긴 레인 기록을 run 이 다시 쓰고 도장에 재사용절=<ids>" "$rc $(cur_field 재사용절)" "0 $(ve s1 없음)"
  out=$(cirun CHECK_PUSH_REUSE=0); rc=$?
  check "F41 CHECK_PUSH_REUSE=0 의 items → 2" "$rc" "2"
  out=$(cirun CHECK_PUSH_REUSE=1 CHECK_PUSH_JOBS=1 CHECK_PUSH_GOALS=g1); rc=$?
  check "F41 CHECK_PUSH_JOBS=1 로 목표를 준 items → 2" "$rc" "2"
  out=$(cirun CHECK_PUSH_REUSE=1 CHECK_PUSH_JOBS=1 CHECK_PUSH_SECTIONS=s1); rc=$?
  check "F41 CHECK_PUSH_JOBS=1 로 절만 준 items → 2" "$rc|$(printf '%s' "$out" | grep -c '절은 한 test-gate 호출로 돌아 기록되지 않는다')" "2|1"
  out=$(cprun CC_PIPELINE_RUN_ID=t CHECK_PUSH_REUSE=0 CHECK_PUSH_JOBS=2 CHECK_PUSH_GOALS=g1); rc=$?
  check "F41 CHECK_PUSH_REUSE=0 은 기록이 있어도 재사용하지 않고 도장에 꺼짐" "$rc $(cur_reuse) $(cur_field 재사용절)" "0 꺼짐 꺼짐"
  # A release commit after items: g1 calls git in its checkout, so items
  # records it as a whole-tree record, and the release commit on top changes
  # only the version line and the top of CHANGELOG.md; the last run reuses g1
  # through the release relation. A release commit that also changes r.txt
  # runs g1 again.
  rel_commit() {  # <version> <CHANGELOG top block> [<file> <content>]
    (
      cd "$W" || exit 1
      mkdir -p plugins/cc-cmds/.claude-plugin
      printf '{\n  "name": "cc-cmds",\n  "version": "%s"\n}\n' "$1" > plugins/cc-cmds/.claude-plugin/plugin.json
      printf '# Changelog\n\n%b## [0.1.0] - 2026-01-01\n- a\n' "$2" > CHANGELOG.md
      [ -z "${3:-}" ] || printf '%b' "$4" > "$3"
      sgit add -A && sgit commit -q -m "release $1"
    ) > /dev/null 2>&1
  }
  rel_commit 0.1.0 ''
  printf 'git rev-parse HEAD > /dev/null 2>&1\n' > "$T/run-g1"
  rm -rf "$items_dir"
  fh_line "$sm2"
  out=$(cirun CC_PIPELINE_RUN_ID=t CHECK_PUSH_REUSE=1 CHECK_PUSH_JOBS=2 CHECK_PUSH_GOALS=g1); rc=$?
  check "F41 릴리스 앞 items 는 git 을 부른 g1 을 트리 전체로 기록한다" \
    "$rc $(cat "$items_dir"/make:g1/* 2>/dev/null | awk -F'\t' '$1 == "트리전체" { print $2; exit }')" "0 $(ve 예 '')"
  rel_commit 0.1.1 '## [0.1.1] - 2026-01-02\n- b\n\n'
  out=$(crr CC_PIPELINE_RUN_ID=t); rc=$?
  check "F41 릴리스 커밋 뒤 마지막 run 은 g1 을 다시 쓰고 도장 재사용= 에 넣는다" "$rc $(cur_reuse)" "0 $(ve make:check-cheap,make:g1 없음)"
  check "F41 릴리스 관계로 다시 쓴 항목만 재사용 줄 꼬리가 릴리스 차이" \
    "$(printf '%s\n' "$out" | grep -c '^check-push: 재사용 make:g1 ← .* (.*, 릴리스 차이)$') $(printf '%s\n' "$out" | grep -c '릴리스 차이')" "$(ve '1 1' '0 0')"
  rel_commit 0.1.2 '## [0.1.2] - 2026-01-03\n- c\n\n## [0.1.1] - 2026-01-02\n- b\n\n' r.txt 'r3\n'
  out=$(crr CC_PIPELINE_RUN_ID=t); rc=$?
  check "F41 릴리스 밖 파일도 바꾼 릴리스 커밋 뒤에는 g1 이 다시 돈다" "$rc $(cur_reuse)" "0 $(ve make:check-cheap 없음)"
  # A commit that adds a top-level release note fragment is in the release
  # relation, alone or beside the two release files; one that changes a
  # fragment already there runs g1 again.
  (cd "$W" && mkdir -p changelog.d) > /dev/null 2>&1
  rw changelog.d/seg-x.md '등급: patch\n\nx\n'
  out=$(crr CC_PIPELINE_RUN_ID=t); rc=$?
  check "F41 조각만 더한 커밋 뒤에는 g1 을 다시 쓴다" "$rc $(cur_reuse)" "0 $(ve make:check-cheap,make:g1 없음)"
  check "F41 조각만 더한 커밋 뒤 g1 의 재사용 줄 꼬리가 릴리스 차이" \
    "$(printf '%s\n' "$out" | grep -c '^check-push: 재사용 make:g1 ← .* (.*, 릴리스 차이)$')" "$(ve 1 0)"
  rel_commit 0.1.3 '## [0.1.3] - 2026-01-04\n- d\n\n## [0.1.2] - 2026-01-03\n- c\n\n## [0.1.1] - 2026-01-02\n- b\n\n' changelog.d/seg-y.md '등급: patch\n\ny\n'
  out=$(crr CC_PIPELINE_RUN_ID=t); rc=$?
  check "F41 조각과 두 릴리스 파일을 함께 바꾼 커밋 뒤에도 g1 을 다시 쓴다" "$rc $(cur_reuse)" "0 $(ve make:check-cheap,make:g1 없음)"
  # g1 is recorded again on a commit that already holds the fragment, so the
  # next commit changes that fragment rather than adds it.
  rw r.txt 'r4\n'
  out=$(crr CC_PIPELINE_RUN_ID=t)
  rw changelog.d/seg-x.md '등급: patch\n\nx2\n'
  out=$(crr CC_PIPELINE_RUN_ID=t); rc=$?
  check "F41 있던 조각을 고친 커밋 뒤에는 g1 이 다시 돈다" "$rc $(cur_reuse)" "0 $(ve make:check-cheap 없음)"
  # Location queries leave a `git읽기` record, reused across a new HEAD and a
  # merged base. Goal g1 and section s9 ask where the repository is; goal g2
  # and section s8, the control, read HEAD. The cases commit on branch hq; the
  # base cases merge branch qb into it with --no-ff and name qb in FETCH_HEAD,
  # so qb is an ancestor of HEAD. The git watch shim sorts a call with a
  # GIT_CONFIG_GLOBAL or GIT_CONFIG_NOSYSTEM in its environment as strict, so
  # these runs drop the two the self-test exports and keep the user's git
  # configuration out with a HOME of their own.
  reuse_has() { case ",$(cur_reuse)," in *",$1,"*) echo 예 ;; *) echo 아니오 ;; esac; }
  sec_has() { case ",$(cur_field 재사용절)," in *",$1,"*) echo 예 ;; *) echo 아니오 ;; esac; }
  whole_of() { awk -F'\t' '$1 == "트리전체" { print $2 }' "$items_dir/make:$1/$(cur_tree)" 2>/dev/null; }
  mkdir -p "$T/home/.config"
  cpq() { cprun -u GIT_CONFIG_GLOBAL -u GIT_CONFIG_NOSYSTEM HOME="$T/home" XDG_CONFIG_HOME="$T/home/.config" "$@"; }
  crq() { cpq "$@" CHECK_PUSH_REUSE=1 CHECK_PUSH_JOBS=2 CHECK_PUSH_GOALS=g1 CHECK_PUSH_SECTIONS=s9; }
  crc() { cpq "$@" CHECK_PUSH_REUSE=1 CHECK_PUSH_JOBS=2 CHECK_PUSH_GOALS=g2 CHECK_PUSH_SECTIONS=s8; }
  printf 'git rev-parse --show-toplevel > /dev/null\n' > "$T/run-g1"
  printf 'git rev-parse HEAD > /dev/null\n' > "$T/run-g2"
  printf 'goals.txt\n' > "$T/reads-g2"
  rm -rf "$items_dir"
  (
    cd "$W" || exit 1
    sgit checkout -q -b hq h
    printf '#!/usr/bin/env bash\n# fixture\n# --- section: s1 | group: g | covers: x | anchors: y ---\n# --- section: s8 | group: g | covers: x | anchors: y ---\n# --- section: s9 | group: g | covers: x | anchors: y ---\n# f1\n# end\n' > scripts/test-gate.sh
    printf 'git rev-parse HEAD > /dev/null\n' > sections/s8.sh
    printf 'git rev-parse --show-toplevel > /dev/null\n' > sections/s9.sh
    sgit add -A && sgit commit -q -m Q1
  ) > /dev/null 2>&1
  out=$(crq); rc=$?
  check "F41 git읽기: 위치 질의만 한 g1 은 git읽기로 기록된다" "$rc $(whole_of g1)" "0 $(ve git읽기 '')"
  out=$(crc); rc=$?
  check "F41 git읽기 대조군: rev-parse HEAD 를 부른 g2 는 트리 전체로 기록된다" "$rc $(whole_of g2)" "0 $(ve 예 '')"
  rw README.md 'readme 2\n'
  out=$(crq); rc=$?
  check "F41 git읽기: 읽지 않은 파일만 바꾼 다음 커밋에서 g1 과 레인 s9 를 재사용한다" "$rc $(reuse_has make:g1) $(sec_has s9)" "0 $(ve '예 예' '아니오 아니오')"
  out=$(crc); rc=$?
  check "F41 git읽기 대조군: g2 와 레인 s8 은 다음 커밋에서 다시 돈다" "$rc $(reuse_has make:g2) $(sec_has s8)" "0 아니오 아니오"
  rw goals.txt 'g2\ng1\n'
  out=$(crq); rc=$?
  check "F41 git읽기: g1 이 읽는 파일을 바꾼 커밋에서 g1 은 다시 돌고 레인 s9 는 재사용한다" "$rc $(reuse_has make:g1) $(sec_has s9)" "0 아니오 $(ve 예 아니오)"
  (cd "$W" && sgit branch -q qb hq && sgit checkout -q qb && printf 'readme 3\n' > README.md && sgit commit -q -am QB1 \
    && sgit checkout -q hq && sgit merge -q --no-ff --no-edit qb) > /dev/null 2>&1
  fh_line "$(cd "$W" && git rev-parse qb)"
  out=$(crq CC_PIPELINE_RUN_ID=t); rc=$?
  check "F41 git읽기: 읽지 않은 파일의 내용만 바꾼 베이스를 합친 뒤 g1 과 레인 s9 를 재사용한다" \
    "$rc $(cur_field 합침) $(reuse_has make:g1) $(sec_has s9)" "0 조상 $(ve '예 예' '아니오 아니오')"
  (cd "$W" && sgit checkout -q qb && printf 'q\n' > qnew.txt && sgit add -A && sgit commit -q -m QB2 \
    && sgit checkout -q hq && sgit merge -q --no-ff --no-edit qb) > /dev/null 2>&1
  fh_line "$(cd "$W" && git rev-parse qb)"
  out=$(crq CC_PIPELINE_RUN_ID=t); rc=$?
  check "F41 git읽기: 추적 경로를 하나 더한 베이스를 합친 뒤 g1 과 레인 s9 는 다시 돈다" \
    "$rc $(cur_field 합침) $(reuse_has make:g1) $(sec_has s9)" "0 조상 아니오 아니오"
  rm -f "$T/run-g2" "$T/reads-g2"
  rm -f "$T/run-g1"
  rm -f "$T/reads-cc" "$T/reads-g1"
  (cd "$W" && sgit checkout -q h) > /dev/null 2>&1

  # --- F43 유도: 바꾼 파일을 읽는 목표가 지명한 목표 뒤에 붙어 돈다 -------------------
  # Branch d adds a run/ goal whose entry script reads data/in.txt, so the
  # change derives it; h.txt, goals.txt and notes.txt are read by no goal.
  (
    cd "$W" || exit 1
    sgit checkout -q -b d h
    mkdir -p tools data
    printf 'g1\ng2\nrun/tools/r.sh\n' > goals.txt
    printf 'cat data/in.txt\n' > tools/r.sh
    printf 'in\n' > data/in.txt
    printf 'n\n' > notes.txt
    sgit add -A && sgit commit -q -m D
    sgit branch -q lb "$sa"
  ) > /dev/null 2>&1
  td=$(cd "$W" && git rev-parse 'HEAD^{tree}')
  dstamp="$W/.git/cc-cmds-check-push/$td"
  dgoals() { grep -e '^make:--no-print-directory' "$T/order.log" | tr '\n' ' '; }
  : > "$T/order.log"
  out=$(cprun CHECK_PUSH_BASE="$sa" CHECK_PUSH_JOBS=1 CHECK_PUSH_GOALS=g2); rc=$?
  check "F43 통과" "$rc" "0"
  has "F43 시험 트리 줄의 목표= 는 지명한 목표 그대로다" "$out" " 절=없음 목표=g2 "
  has "F43 유도 목표 줄" "$out" "check-push: 유도 목표 — 변경 파일 5개, 유도 1개: run/tools/r.sh"
  has "F43 유도 근거 없는 변경 파일 줄" "$out" "check-push: 유도 근거 없는 변경 파일 3개 — goals.txt h.txt notes.txt"
  check "F43 지명한 목표 뒤에 유도 목표가 붙어 돈다" "$(dgoals)" "make:--no-print-directory g2 run/tools/r.sh "
  check "F43 도장의 goals 는 합집합이고 유도목표·유도없음이 있다" \
    "$(check_push_field "$dstamp" goals) $(check_push_field "$dstamp" 유도목표) $(check_push_field "$dstamp" 유도없음)" "g2,run/tools/r.sh run/tools/r.sh 3"
  : > "$T/order.log"
  out=$(cprun CHECK_PUSH_BASE="$sa" CHECK_PUSH_JOBS=1 CHECK_PUSH_GOALS=run/tools/r.sh,g1); rc=$?
  check "F43 지명한 목표가 유도되면 지명 순서대로 한 번만 돈다" "$rc $(dgoals)" "0 make:--no-print-directory run/tools/r.sh g1 "
  # A goal other than run/ is entered through what `make -n` prints for it.
  printf 'bash tools/r.sh --self-test\n' > "$T/n-g1"
  : > "$T/order.log"
  out=$(cprun CHECK_PUSH_BASE="$sa" CHECK_PUSH_JOBS=1 CHECK_PUSH_GOALS=g2); rc=$?
  rm -f "$T/n-g1"
  check "F43 make -n 이 이름 댄 진입 파일로 유도한 목표는 print-rest-goals 순서로 붙는다" "$rc $(dgoals)" "0 make:--no-print-directory g2 g1 run/tools/r.sh "
  # Head mode: the base branch's remote-tracking ref, else the local branch.
  rm -f "$dstamp"
  : > "$T/order.log"
  out=$(cprun CHECK_PUSH_BASE_BRANCH=lb CHECK_PUSH_JOBS=1 CHECK_PUSH_GOALS=g2); rc=$?
  check "F43 head 모드는 원격 추적 ref 가 없으면 로컬 브랜치와의 merge-base 부터 본다" "$rc $(dgoals)" "0 make:--no-print-directory g2 run/tools/r.sh "
  rm -f "$dstamp"
  : > "$T/order.log"
  out=$(cprun CHECK_PUSH_BASE_BRANCH=nosuch CHECK_PUSH_JOBS=1 CHECK_PUSH_GOALS=g2); rc=$?
  check "F43 head 모드에 베이스 ref 가 없으면 지명한 목표만 돌고 통과한다" "$rc $(dgoals)" "0 make:--no-print-directory g2 "
  has "F43 판정불가 줄" "$out" "check-push: 유도 판정불가 — 베이스 브랜치 nosuch 의 refs/remotes/origin/nosuch 도 refs/heads/nosuch 도 없다"
  check "F43 판정불가 도장" "$(check_push_field "$dstamp" 유도목표) $(check_push_field "$dstamp" 유도없음)" "판정불가 0"
  # A derivation that cannot be computed ends 1 before any item, with no stamp.
  rm -f "$dstamp"
  : > "$T/derive-n-fail"
  : > "$T/order.log"
  out=$(cprun CHECK_PUSH_BASE="$sa" CHECK_PUSH_GOALS=g2); rc=$?
  rm -f "$T/derive-n-fail"
  check "F43 유도 실패는 종료 1, 도장 없음" "$rc $([ -f "$dstamp" ] && echo 있음 || echo 없음)" "1 없음"
  has "F43 유도 실패 줄이 단계를 이름 댄다" "$out" "check-push: 유도 실패 — make -n g1"
  check "F43 유도 실패면 항목을 하나도 돌리지 않는다" "$(grep -c -e '^bundle:' -e '^make:--no-print-directory' -e '^gate:--sections' "$T/order.log")" "0"
  # items derives too, and runs the derived goal with nothing named.
  : > "$T/order.log"
  out=$(cd "$W" && env CHECK_PUSH_REUSE=1 CHECK_PUSH_BASE="$sa" CHECK_PUSH_JOBS=2 bash "$self" items 2>&1); rc=$?
  check "F43 items 통과" "$rc" "0"
  has "F43 items 도 유도 목표 줄을 찍는다" "$out" "check-push: 유도 목표 — 변경 파일 5개, 유도 1개: run/tools/r.sh"
  has "F43 items 가 지명 없이 유도 목표를 돌린다" "$(grep -e '^make:' "$T/order.log" | grep -v print-rest-goals)" "run/tools/r.sh"
  (cd "$W" && sgit checkout -q h) > /dev/null 2>&1

  # --- F44 릴리스 차이는 유도 입력에서 빠진다 ------------------------------------------
  # Branch e carries CHANGELOG.md and plugin.json, a run/ goal whose entry
  # script only names those two paths and a run/ goal whose entry script reads
  # data/feat.txt. Each case commits on a new branch from e and runs with e as
  # the base.
  local se fa fb F44_BUMP rpjf="plugins/cc-cmds/.claude-plugin/plugin.json"
  rpj() { printf '{\n  "name": "%s",\n  "version": "%s",\n  "description": "d"\n}\n' "${2:-x}" "$1" > "$rpjf"; }
  rlog() { printf '# Changelog\n\nintro\n\n%b## [1.0.0] - 2026-01-01\n- %s\n' "$1" "${2:-a}" > CHANGELOG.md; }
  (
    cd "$W" || exit 1
    sgit checkout -q -b e h
    mkdir -p tools data plugins/cc-cmds/.claude-plugin
    printf 'g1\ng2\nrun/tools/rel.sh\nrun/tools/feat.sh\n' > goals.txt
    printf 'cat CHANGELOG.md plugins/cc-cmds/.claude-plugin/plugin.json\n' > tools/rel.sh
    printf 'cat data/feat.txt\n' > tools/feat.sh
    printf 'f\n' > data/feat.txt
    rpj 1.0.0 && rlog ''
    sgit add -A && sgit commit -q -m E
  ) > /dev/null 2>&1
  se=$(cd "$W" && git rev-parse HEAD)
  F44_BUMP="rpj 1.0.1 && rlog '## [1.0.1] - 2026-01-02\n- b\n\n'"
  # Commits the commands of $2 on branch $1 (made from e when it is new) and
  # runs check-push against e on it, with a fresh order log and no stamp of
  # that tree; prints the run's output and leaves its status in $T/f44-rc.
  f44_run() {
    (cd "$W" && { sgit checkout -q "$1" 2> /dev/null || sgit checkout -q -b "$1" "$se"; } && eval "$2" && sgit add -A && sgit commit -q -m "$1") > /dev/null 2>&1
    rm -f "$(f44_stamp)"
    : > "$T/order.log"
    cprun CHECK_PUSH_BASE="$se" CHECK_PUSH_JOBS=1
    printf '%s' "$?" > "$T/f44-rc"
  }
  f44_stamp() { printf '%s/.git/cc-cmds-check-push/%s' "$W" "$(cd "$W" && git rev-parse 'HEAD^{tree}')"; }
  f44_field() { check_push_field "$(f44_stamp)" "$1"; }
  out=$(f44_run er "$F44_BUMP")
  check "F44 C1 릴리스 커밋만 더한 head 는 통과" "$(cat "$T/f44-rc")" "0"
  has "F44 C1 유도 목표 줄은 변경 파일 2개, 유도 0개" "$out" "check-push: 유도 목표 — 변경 파일 2개, 유도 0개: 없음"
  has "F44 C1 릴리스 줄이 두 경로를 찍는다" "$out" "check-push: 릴리스 차이로 유도에서 뺀 변경 파일 2개 — CHANGELOG.md $rpjf"
  hasnt "F44 C1 유도 근거 없음 줄이 없다" "$out" "유도 근거 없는 변경 파일"
  check "F44 C1 두 파일을 담은 목표가 돌지 않는다" "$(dgoals)" ""
  check "F44 C1 도장의 유도목표·유도없음·유도릴리스" "$(f44_field 유도목표) $(f44_field 유도없음) $(f44_field 유도릴리스)" "없음 0 CHANGELOG.md,$rpjf"
  out=$(f44_run ef "printf 'f2\n' > data/feat.txt")
  fa="$(cat "$T/f44-rc") $(f44_field 유도목표)"
  out=$(f44_run ef "$F44_BUMP")
  fb="$(cat "$T/f44-rc") $(f44_field 유도목표)"
  check "F44 C2 기능 커밋 위에 릴리스 커밋을 더해도 유도목표가 같다" "$fb" "$fa"
  check "F44 C2 그 유도목표는 기능 파일을 읽는 목표 하나다" "$fa" "0 run/tools/feat.sh"
  out=$(f44_run ep "rpj 1.0.1 y && rlog '## [1.0.1] - 2026-01-02\n- b\n\n'")
  has "F44 plugin.json 의 다른 줄도 바꾸면 릴리스 줄은 CHANGELOG.md 만 찍는다" "$out" "check-push: 릴리스 차이로 유도에서 뺀 변경 파일 1개 — CHANGELOG.md"
  check "F44 plugin.json 의 다른 줄도 바꾸면 plugin.json 이 남아 두 파일을 담은 목표가 돈다" \
    "$(cat "$T/f44-rc") $(f44_field 유도목표) $(f44_field 유도릴리스) $(dgoals)" "0 run/tools/rel.sh CHANGELOG.md make:--no-print-directory run/tools/rel.sh "
  out=$(f44_run el "rpj 1.0.1 && rlog '' 'a fixed'")
  check "F44 CHANGELOG 기존 항목 본문을 고치면 CHANGELOG.md 는 빠지지 않는다" \
    "$(cat "$T/f44-rc") $(f44_field 유도목표) $(f44_field 유도릴리스)" "0 run/tools/rel.sh $rpjf"
  # items derives the same way on the head of C1.
  (cd "$W" && sgit checkout -q er) > /dev/null 2>&1
  : > "$T/order.log"
  out=$(cd "$W" && env CHECK_PUSH_REUSE=1 CHECK_PUSH_BASE="$se" CHECK_PUSH_JOBS=2 bash "$self" items 2>&1); rc=$?
  check "F44 items 통과" "$rc" "0"
  has "F44 items 도 릴리스 줄을 찍는다" "$out" "check-push: 릴리스 차이로 유도에서 뺀 변경 파일 2개 — CHANGELOG.md $rpjf"
  hasnt "F44 items 는 두 파일을 담은 목표를 돌리지 않는다" "$(grep -e '^make:' "$T/order.log" | grep -v print-rest-goals)" "run/tools/rel.sh"
  (cd "$W" && sgit checkout -q h) > /dev/null 2>&1

  # --- F42 시간 예산, 이어 돌리기, CI 몫, 조기 종료 ------------------------------------
  # Each section gets a lane of its own (the shard double) and reuse is on, so
  # a lane that ended before the budget ran out leaves its record. The cases
  # commit on branch hb, so their trees are new to everything above. M4 on
  # master descends from M2 and stands for the base a later fetch brings.
  local sm4 hb0 rsf p t0 el
  (
    cd "$T/seed" || exit 1
    sgit checkout -q master && printf 'm4\n' > m4.txt && sgit add -A && sgit commit -q -m M4 && sgit push -q origin master
  ) > /dev/null 2>&1 || bad "F42 픽스처" "M4 커밋 실패"
  sm4=$(cd "$T/seed" && git rev-parse master)
  (cd "$W" && sgit fetch -q --no-tags --refmap= origin refs/heads/master) > /dev/null 2>&1
  rm -rf "$items_dir"
  (cd "$W" && sgit checkout -q -b hb h) > /dev/null 2>&1
  rw b.txt 'b\n'
  hb0=$(cd "$W" && git rev-parse HEAD)
  rsf="$W/.git/cc-cmds-check-push-resume/$hb0"
  cb() { cprun CC_PIPELINE_RUN_ID=t CHECK_PUSH_REUSE=1 CHECK_PUSH_JOBS=2 CC_TEST_TREE_SHARD="$T/bin/shard" CC_CHECK_PUSH_STOP_GRACE=2 "$@"; }
  # 0 while the pid in file $1 still runs.
  pid_alive() { [ -f "$1" ] && kill -0 "$(cat "$1")" 2>/dev/null; }

  # Budget stop: s1 ends at once, s2 sleeps past the budget.
  fh_line "$sm2"
  printf '60\n' > "$T/slow-s2"
  rm -f "$T/slowpid-s2"
  out=$(cb CHECK_PUSH_SECTIONS=s1,s2 CHECK_PUSH_BUDGET_SECS=20); rc=$?
  rm -f "$T/slow-s2"
  check "F42 예산 멈춤: 종료 코드 5, 도장 없음" "$rc $([ -f "$W/.git/cc-cmds-check-push/$(cur_tree)" ] && echo 있음 || echo 없음)" "5 없음"
  has "F42 예산 멈춤: 미완 판정 줄이 끝난 항목과 남은 항목을 이름 댄다" "$out" "check-push: 판정 — 미완(시간 예산 20초) · 끝난 항목 lint,readme,check-cheap,s1 · 남은 항목 s2 · 시도 1"
  has "F42 예산 멈춤: 다시 띄우라는 줄이 베이스를 이름 댄다" "$out" "check-push: 같은 명령으로 다시 띄우면 끝난 항목은 기록으로 건너뛴다 (베이스 $sm2 유지)"
  has "F42 예산 멈춤: 풀이 마감을 까닭으로 멈춘다" "$out" "check-push: 멈춤 — 시간 예산 마감"
  check "F42 예산 멈춤: 시도 기록에 베이스와 시도 1" "$(check_push_field "$rsf" base) $(check_push_field "$rsf" 시도)" "$sm2 1"
  check "F42 예산 멈춤: 빠른 레인의 기록이 남는다" "$(ls "$items_dir/lane" 2>/dev/null | wc -l | tr -d ' ')" "$(ve 1 0)"
  if pid_alive "$T/slowpid-s2"; then bad "F42 예산 멈춤: 느린 레인의 프로세스가 남지 않는다" "$(cat "$T/slowpid-s2")"; else ok "F42 예산 멈춤: 느린 레인의 프로세스가 남지 않는다"; fi

  # Resume to the end: the next fetch moved the base on to M4, a descendant of
  # the recorded base, so the run keeps M2 and runs only what is left.
  fh_line "$sm4"
  : > "$T/order.log"
  out=$(cb CHECK_PUSH_SECTIONS=s1,s2 CHECK_PUSH_BUDGET_SECS=0); rc=$?
  check "F42 이어 끝내기: 통과" "$rc" "0"
  check "F42 이어 끝내기: 도장의 base·base출처·fetch베이스·시도" "$(cur_field base) $(cur_field base출처) $(cur_field fetch베이스) $(cur_field 시도)" "$sm2 이어감 $sm4 2"
  has "F42 이어 끝내기: 시험 트리 줄이 이어감과 fetch 한 베이스를 보인다" "$out" "base=$sm2 base출처=이어감 head=$hb0"
  has "F42 이어 끝내기: 시험 트리 줄 끝의 fetch베이스와 시도" "$out" "fetch베이스=$sm4 시도=2"
  has "F42 이어 끝내기: 빠른 레인은 기록으로 건너뛴다" "$out" "$(ve 'check-push: 재사용 절 s1 ← ' 'check-push: 통과')"
  check "F42 이어 끝내기: 게이트 대역은 느린 레인만 받는다" "$(grep -c '^gate:--sections s1$' "$T/order.log") $(grep -c '^gate:--sections s2$' "$T/order.log")" "$(ve '0 1' '1 1')"
  check "F42 이어 끝내기: 도장의 시간예산" "$(cur_field 시간예산)" "꺼짐"
  check "F42 이어 끝내기: 통과 뒤 시도 기록이 없다" "$([ -e "$rsf" ] && echo 있음 || echo 없음)" "없음"

  # Cut from outside, as the harness limit would: TERM once the fast lane
  # ended (and left its record), then the same command again. The commit
  # changes the file lane s1 runs, so its earlier record does not hold.
  rw sections/s1.sh '[ ! -e rows.txt ] # term\n'
  fh_line "$sm4"
  printf '60\n' > "$T/slow-s2"
  rm -f "$T/slowpid-s2"
  crec=$(ls "$items_dir/lane" 2>/dev/null | wc -l | tr -d ' ')
  (cd "$W" && exec env CC_PIPELINE_RUN_ID=t CHECK_PUSH_REUSE=1 CHECK_PUSH_JOBS=2 CC_TEST_TREE_SHARD="$T/bin/shard" CC_CHECK_PUSH_STOP_GRACE=2 \
    CHECK_PUSH_SECTIONS=s1,s2 bash "$self" run > "$T/term.out" 2>&1) &
  p=$!
  t0=0
  while [ "$t0" -lt 60 ]; do
    if [ "$v" = 1 ]; then
      [ "$(ls "$items_dir/lane" 2>/dev/null | wc -l | tr -d ' ')" -gt "$crec" ] && [ -f "$T/slowpid-s2" ] && break
    else
      grep -q '끝 — 레인 [0-9](s1) rc=0' "$T/term.out" 2>/dev/null && [ -f "$T/slowpid-s2" ] && break
    fi
    sleep 1
    t0=$((t0 + 1))
  done
  sleep 1
  kill -TERM "$p" 2>/dev/null
  wait "$p"
  rc=$?
  rm -f "$T/slow-s2"
  check "F42 밖에서 끊긴 실행: 종료 코드 143" "$rc" "143"
  if pid_alive "$T/slowpid-s2"; then bad "F42 밖에서 끊긴 실행: 잡 프로세스가 남지 않는다" "$(cat "$T/slowpid-s2")"; else ok "F42 밖에서 끊긴 실행: 잡 프로세스가 남지 않는다"; fi
  : > "$T/order.log"
  out=$(cb CHECK_PUSH_SECTIONS=s1,s2); rc=$?
  check "F42 밖에서 끊긴 뒤 같은 명령: 도장에 닿는다" "$rc $(cur_field 시도)" "0 2"
  check "F42 밖에서 끊긴 뒤 같은 명령: 빠른 레인은 다시 돌지 않는다" "$(grep -c '^gate:--sections s1$' "$T/order.log")" "$(ve 0 1)"

  # A goal the budget cut twice is left to CI when the tested tree's lint.yml
  # has rest-tests and the tested commit's list runs lint for a path this head
  # changed (h.txt, an exact pattern). The judge is the real one, committed
  # into the fixture the way the tested tree carries it.
  cp_judge42="$(cd "$(dirname "$self")" && pwd)/ci-paths.sh"
  (cd "$W" && mkdir -p .github/workflows scripts && cp "$cp_judge42" scripts/ci-paths.sh \
    && printf 'jobs:\n  rest-tests:\n    runs-on: x\n' > .github/workflows/lint.yml) \
    && rw scripts/ci-paths.tsv "경로\tlint\tscripts/**\n경로\tlint\th.txt\n"
  hb0=$(cd "$W" && git rev-parse HEAD)
  rsf="$W/.git/cc-cmds-check-push-resume/$hb0"
  printf 'sleep 60\n' > "$T/run-g2"
  fh_line "$sm4"
  out=$(cb CHECK_PUSH_GOALS=g2 CHECK_PUSH_BUDGET_SECS=20); rc=$?
  check "F42 목표 잘림 1: 종료 코드 5, 잘린목표 g2:1" "$rc $(check_push_field "$rsf" 잘린목표)" "5 g2:1"
  fh_line "$sm4"
  out=$(cb CHECK_PUSH_GOALS=g2 CHECK_PUSH_BUDGET_SECS=20); rc=$?
  check "F42 목표 잘림 2: 종료 코드 5, 잘린목표 g2:2, 시도 2" "$rc $(check_push_field "$rsf" 잘린목표) $(check_push_field "$rsf" 시도)" "5 g2:2 2"
  fh_line "$sm4"
  : > "$T/order.log"
  out=$(cb CHECK_PUSH_GOALS=g2); rc=$?
  check "F42 두 번 잘린 목표: 통과하고 도장 CI몫=g2" "$rc $(cur_field CI몫)" "0 g2"
  has "F42 두 번 잘린 목표: CI 몫 줄" "$out" "check-push: CI 몫 — g2 (이 커밋의 시도에서 시간 예산에 두 번 잘림, PR 의 rest-tests 가 돌린다)"
  check "F42 두 번 잘린 목표: 로컬에서 돌리지 않는다" "$(grep -c '^make:--no-print-directory g2$' "$T/order.log")" "0"
  out=$(cvrun); rc=$?
  check "F42 두 번 잘린 목표: verify 는 받는다" "$rc" "0"
  has "F42 두 번 잘린 목표: verify 가 CI 몫 줄을 찍는다" "$out" "check-push: CI 몫 — g2 (로컬에서 돌리지 않았다)"
  sed 's/^대역=.*$/대역=없음/' "$W/.git/cc-cmds-check-push/$(cur_tree)" > "$T/stamp.tmp" && mv -f "$T/stamp.tmp" "$W/.git/cc-cmds-check-push/$(cur_tree)"
  out=$(cvrun CC_PIPELINE_RUN_ID=t); rc=$?
  check "F42 두 번 잘린 목표: 대역=없음 이면 무인 verify 도 이어감 도장을 받는다" "$rc" "0"
  rm -f "$T/run-g2"

  # The same count where the list's lint paths miss every changed path: the
  # goal runs here again.
  rw scripts/ci-paths.tsv "경로\tlint\tdocs/**\n경로\tlint\tzzz.txt\n"
  hb0=$(cd "$W" && git rev-parse HEAD)
  rsf="$W/.git/cc-cmds-check-push-resume/$hb0"
  mkdir -p "${rsf%/*}"
  printf 'v=1\ncommit=%s\nbase=%s\n처음=%s\n시도=2\n잘린목표=g2:2\n' "$hb0" "$sm4" "$(date +%s)" > "$rsf"
  fh_line "$sm4"
  : > "$T/order.log"
  out=$(cb CHECK_PUSH_GOALS=g2); rc=$?
  check "F42 경로가 맞지 않으면: 통과하고 CI몫=없음" "$rc $(cur_field CI몫)" "0 없음"
  has "F42 경로가 맞지 않으면: 이유 한 줄" "$out" "check-push: CI 몫 아님 — g2 (시간 예산에 2번 잘렸지만 시험 커밋의 scripts/ci-paths.tsv 의 lint 경로가 head 가 바꾼 경로에 맞지 않는다) · 로컬에서 다시 돈다"
  check "F42 경로가 맞지 않으면: 로컬에서 돈다" "$(grep -c '^make:--no-print-directory g2$' "$T/order.log")" "1"

  # Base pinning refused: a record older than six hours, and a record whose
  # base is not an ancestor of the fetched base.
  printf 'v=1\ncommit=%s\nbase=%s\n처음=%s\n시도=1\n잘린목표=\n' "$hb0" "$sm2" "$(( $(date +%s) - 30000 ))" > "$rsf"
  fh_line "$sm4"
  out=$(cb CHECK_PUSH_GOALS=g1); rc=$?
  check "F42 오래된 기록: 새 베이스, base출처=FETCH_HEAD, 시도 1" "$rc $(cur_field base) $(cur_field base출처) $(cur_field 시도)" "0 $sm4 FETCH_HEAD 1"
  has "F42 오래된 기록: 잇지 않는 까닭" "$out" "check-push: 시도 기록을 잇지 않는다 — 기록의 처음이 21600초 안이 아니다"
  printf 'v=1\ncommit=%s\nbase=%s\n처음=%s\n시도=1\n잘린목표=\n' "$hb0" "$sm3" "$(date +%s)" > "$rsf"
  fh_line "$sm4"
  out=$(cb CHECK_PUSH_GOALS=g1); rc=$?
  check "F42 조상이 아닌 기록 베이스: 새 베이스, base출처=FETCH_HEAD, 시도 1" "$rc $(cur_field base) $(cur_field base출처) $(cur_field 시도)" "0 $sm4 FETCH_HEAD 1"
  has "F42 조상이 아닌 기록 베이스: 잇지 않는 까닭" "$out" "가 방금 fetch 한 베이스 $sm4 의 조상이 아니다"

  # An unattended run ends the items the caller named: g1 fails at once, g2
  # sleeps a few seconds and passes, and g3 waits behind the two jobs at a time
  # and still starts. The run ends 1 with both passes recorded and nothing
  # unfinished; the next attempt, with g1 fixed, reuses g2 and g3 and says that
  # g1 failed before. The commit changes goals.txt, which g1 reads, so no
  # earlier record of g1 holds, and g2 and g3 read b.txt so their passes leave
  # a record.
  rw goals.txt 'g1\ng2\ng3\n'
  printf 'b.txt\n' > "$T/reads-g2"
  printf 'b.txt\n' > "$T/reads-g3"
  : > "$T/fail-g1"
  printf 'sleep 3\n' > "$T/run-g2"
  fh_line "$sm4"
  out=$(cprun CC_PIPELINE_RUN_ID=t CHECK_PUSH_REUSE=1 CHECK_PUSH_JOBS=2 CC_CHECK_PUSH_STOP_GRACE=2 CHECK_PUSH_GOALS=g1,g2,g3); rc=$?
  check "F42 무인 조기 종료: 종료 코드 1" "$rc" "1"
  has "F42 무인 조기 종료: 도는 목표는 끝까지 돌아 끝 줄을 남긴다" "$out" "check-push: 끝 — 목표 g2 rc=0"
  has "F42 무인 조기 종료: 드레인 멈춤 줄" "$out" "check-push: 멈춤 — 실패 확정 · 유도 목표의 새 잡을 시작하지 않고 도는 잡 1개는 끝까지 돌려 기록한다"
  has "F42 무인 조기 종료: 기다리던 지명 목표도 시작해 끝낸다" "$out" "check-push: 끝 — 목표 g3 rc=0"
  hasnt "F42 무인 조기 종료: 끝나지 않은 항목이 없다" "$out" "끝나지 않은 항목"
  has "F42 무인 조기 종료: 실패한 항목만 단계에 든다" "$out" "check-push: 합친 트리 실패 — base=$sm4 단계=목표=g1"
  case "$out" in
    *"check-push: 실패 확정 — 목표 g1 rc=1"*"검사 실패 — 도장을 찍지 않는다"*) ok "F42 무인 조기 종료: 실패 확정 줄이 마지막 판정 줄보다 앞" ;;
    *) bad "F42 무인 조기 종료: 실패 확정 줄이 마지막 판정 줄보다 앞" "$out" ;;
  esac
  rm -f "$T/fail-g1"
  fh_line "$sm4"
  : > "$T/order.log"
  out=$(cprun CC_PIPELINE_RUN_ID=t CHECK_PUSH_REUSE=1 CHECK_PUSH_JOBS=2 CHECK_PUSH_GOALS=g1,g2,g3); rc=$?
  check "F42 무인 조기 종료 뒤 고친 시도: 통과하고 앞서 끝난 g2·g3 을 다시 돌리지 않는다" \
    "$rc $(grep -c '^make:--no-print-directory g2$' "$T/order.log") $(grep -c '^make:--no-print-directory g3$' "$T/order.log")" "0 $(ve '0 0' '1 1')"
  has "F42 무인 조기 종료 뒤 고친 시도: g2 의 재사용 줄" "$out" "$(ve 'check-push: 재사용 make:g2 ← ' 'check-push: 통과')"
  check "F42 무인 조기 종료 뒤 고친 시도: 도장이 앞선 실패를 남긴다" "$(cur_field 무관실패) $(cur_field 앞선실패)" "없음 g1"
  has "F42 무인 조기 종료 뒤 고친 시도: 앞선 실패 줄" "$out" "check-push: 앞선 실패 — g1 (같은 커밋의 앞선 시도가 여기서 실패했다)"
  out=$(cvrun); rc=$?
  check "F42 무인 조기 종료 뒤 고친 시도: verify 는 앞선 실패가 있는 도장을 받는다" "$rc" "0"
  has "F42 무인 조기 종료 뒤 고친 시도: verify 의 앞선 실패 줄" "$out" "check-push: 앞선 실패 — g1 ("
  # Killed after a failure was said and before it was judged: g1 fails at once
  # and TERM comes while g2 still runs. The record already names g1, so the
  # next pass of the commit says it failed before. The base had moved on by
  # then, and the attempt after a failure takes the base just fetched, where a
  # cut attempt without one keeps its own.
  rw goals.txt 'g1\ng2\ng3\n\n'
  hb0=$(cd "$W" && git rev-parse HEAD)
  rsf="$W/.git/cc-cmds-check-push-resume/$hb0"
  : > "$T/fail-g1"
  printf 'sleep 60\n' > "$T/run-g2"
  fh_line "$sm2"
  (cd "$W" && exec env CC_PIPELINE_RUN_ID=t CHECK_PUSH_JOBS=2 CC_CHECK_PUSH_STOP_GRACE=2 CHECK_PUSH_GOALS=g1,g2 \
    bash "$self" run > "$T/term.out" 2>&1) &
  p=$!
  t0=0
  while [ "$t0" -lt 60 ] && ! grep -q '실패 확정 — 목표 g1' "$T/term.out" 2>/dev/null; do
    sleep 1
    t0=$((t0 + 1))
  done
  kill -TERM "$p" 2>/dev/null
  wait "$p"
  rc=$?
  rm -f "$T/fail-g1" "$T/run-g2"
  check "F42 실패 확정 뒤에 끊긴 실행: 종료 코드 143, 판정 전에 기록한 실패항목" \
    "$rc $(grep -c '무관 판정' "$T/term.out") $(check_push_field "$rsf" 실패항목) $(check_push_field "$rsf" base)" "143 0 g1 $sm2"
  # What the deadline cut before is still counted on the new base.
  sed 's/^잘린목표=$/잘린목표=g2:2/' "$rsf" > "$T/rs-cut"
  cp "$T/rs-cut" "$rsf"
  fh_line "$sm4"
  out=$(cprun CC_PIPELINE_RUN_ID=t CHECK_PUSH_JOBS=2 CHECK_PUSH_GOALS=g1,g2); rc=$?
  check "F42 실패 확정 뒤에 끊긴 실행의 다음 통과: 앞선실패, 새로 받은 베이스" \
    "$rc $(cur_field 앞선실패) $(cur_field base) $(cur_field base출처)" "0 g1 $sm4 FETCH_HEAD"
  has "F42 앞선 시도가 실패했고 베이스가 움직이면: 잇지 않는 까닭" "$out" "check-push: 시도 기록을 잇지 않는다 — 앞선 시도가 g1 에서 실패했고 베이스가 $sm2 에서 움직였다"
  check "F42 앞선 시도가 실패했고 베이스가 움직여도: 두 번 잘린 목표의 수가 남는다" "$(printf '%s\n' "$out" | grep -cE 'CI 몫( 아님)? — g2 \(')" "1"
  # items keeps no failure: only run's own failures stand against its pass. g1
  # reads no file, so its pass above would be used again if its record stayed.
  rm -rf "$items_dir/make:g1"
  : > "$T/fail-g1"
  fh_line "$sm4"
  out=$(cirun CC_PIPELINE_RUN_ID=t CHECK_PUSH_REUSE=1 CHECK_PUSH_JOBS=2 CHECK_PUSH_GOALS=g1); rc=$?
  rm -f "$T/fail-g1"
  check "F42 items 의 실패는 실패항목에 들지 않는다" "$rc|$(check_push_field "$rsf" 실패항목)" "1|"
  # Interactive fail-fast named 1 stops the running job.
  : > "$T/fail-g1"
  printf 'sleep 30\n' > "$T/run-g2"
  p="대화형 CHECK_PUSH_FAIL_FAST=1"
  t0=$(date +%s)
  out=$(cprun CHECK_PUSH_FAIL_FAST=1 CHECK_PUSH_JOBS=2 CC_CHECK_PUSH_STOP_GRACE=2 CHECK_PUSH_GOALS=g1,g2,g3); rc=$?
  el=$(( $(date +%s) - t0 ))
  check "F42 $p: 종료 코드 1" "$rc" "1"
  if [ "$el" -lt 25 ]; then ok "F42 $p: 느린 목표를 기다리지 않는다"; else bad "F42 $p: 느린 목표를 기다리지 않는다" "${el}초"; fi
  has "F42 $p: 도는 잡을 끊는다" "$out" "check-push: 멈춤 — 실패 확정 · 새 잡을 시작하지 않고 도는 잡 1개를 끊는다"
  has "F42 $p: 끊긴 목표와 시작하지 않은 목표가 끝나지 않은 항목" "$out" "check-push: 끝나지 않은 항목 — g2,g3"
  # An unattended run with the budget off ends its running jobs all the same.
  printf 'sleep 3\n' > "$T/run-g2"
  p="무인 CHECK_PUSH_BUDGET_SECS=0"
  fh_line "$sm4"
  out=$(cprun CC_PIPELINE_RUN_ID=t CHECK_PUSH_BUDGET_SECS=0 CHECK_PUSH_JOBS=2 CC_CHECK_PUSH_STOP_GRACE=2 CHECK_PUSH_GOALS=g1,g2,g3); rc=$?
  check "F42 $p: 종료 코드 1" "$rc" "1"
  has "F42 $p: 도는 잡을 끊지 않는다" "$out" "check-push: 끝 — 목표 g2 rc=0"
  has "F42 $p: 기다리던 지명 목표도 끝낸다" "$out" "check-push: 끝 — 목표 g3 rc=0"
  hasnt "F42 $p: 끝나지 않은 항목이 없다" "$out" "끝나지 않은 항목"
  rm -f "$T/reads-g2" "$T/reads-g3"
  # Interactive runs every job to its end, and says the failure first.
  printf 'sleep 3\n' > "$T/run-g2"
  out=$(cprun CHECK_PUSH_JOBS=2 CHECK_PUSH_GOALS=g1,g2); rc=$?
  check "F42 대화형: 종료 코드 1" "$rc" "1"
  hasnt "F42 대화형: 끝나지 않은 항목이 없다" "$out" "끝나지 않은 항목"
  case "$out" in
    *"check-push: 실패 확정 — 목표 g1 rc=1"*"check-push: 끝 — 목표 g2 rc=0"*) ok "F42 대화형: 실패 확정 줄이 느린 목표의 끝 줄보다 앞" ;;
    *) bad "F42 대화형: 실패 확정 줄이 느린 목표의 끝 줄보다 앞" "$out" ;;
  esac
  rm -f "$T/fail-g1" "$T/run-g2"

  # A deadline that passes during the serial bundle leaves the next step and
  # every item after it.
  : > "$T/bundle-slow"
  rw b.txt 'b3\n'
  fh_line "$sm4"
  out=$(cb CHECK_PUSH_GOALS=g1 CHECK_PUSH_BUDGET_SECS=1); rc=$?
  rm -f "$T/bundle-slow"
  check "F42 직렬 묶음에서 마감: 종료 코드 5" "$rc" "5"
  has "F42 직렬 묶음에서 마감: 남은 항목이 뒤 단계와 목표를 든다" "$out" "check-cheap,g1 · 시도 1"

  # Usage: wrong values end 2 before any check runs.
  : > "$T/order.log"
  for p in abc -1 07 1.5; do
    out=$(cprun CHECK_PUSH_BUDGET_SECS="$p"); rc=$?
    check "F42 CHECK_PUSH_BUDGET_SECS=$p → 2" "$rc" "2"
  done
  has "F42 예산 거부가 변수를 이름 댄다" "$out" "check-push: CHECK_PUSH_BUDGET_SECS=1.5 는 0 이나 양의 정수가 아니다"
  for p in 2 yes; do
    out=$(cprun CHECK_PUSH_FAIL_FAST="$p"); rc=$?
    check "F42 CHECK_PUSH_FAIL_FAST=$p → 2" "$rc" "2"
  done
  check "F42 거부는 검사 전에 끝난다" "$(grep -c '^bundle:' "$T/order.log")" "0"
  (cd "$W" && sgit checkout -q h) > /dev/null 2>&1

  # --- F45 유도로만 든 목표는 처음부터 CI 몫 ---------------------------------------------
  # Branch v carries two run/ goals: r.sh, which the tree's list names with the
  # direct targets data/direct.txt and data/dir/, and u.sh, which it does not.
  # Both read data/in.txt. Each case commits on a new branch from v and runs
  # with v as the base.
  local sv R45=run/tools/r.sh U45=run/tools/u.sh L45="유도로만 들어왔고 직접 대상이 바뀌지 않음, PR 의 rest-tests 가 돌린다" W45 cp_judge45
  cp_judge45="$(cd "$(dirname "$self")" && pwd)/ci-paths.sh"
  (
    cd "$W" || exit 1
    sgit checkout -q -b v h
    mkdir -p tools data/dir scripts .github/workflows
    printf 'g1\ng2\nrun/tools/r.sh\nrun/tools/u.sh\n' > goals.txt
    printf 'cat data/in.txt data/direct.txt data/dir/a.txt data/dirx.txt\n' > tools/r.sh
    printf 'cat data/in.txt\n' > tools/u.sh
    printf 'in\n' > data/in.txt
    printf 'd\n' > data/direct.txt
    printf 'a\n' > data/dir/a.txt
    printf 'x\n' > data/dirx.txt
    printf '# c\n\nrun/tools/r.sh\tdata/direct.txt data/dir/\n' > scripts/check-push-ci.tsv
    printf 'jobs:\n  rest-tests:\n    runs-on: x\n' > .github/workflows/lint.yml
    cp "$cp_judge45" scripts/ci-paths.sh
    printf '경로\tlint\tdata/**\n경로\tlint\ttools/**\n' > scripts/ci-paths.tsv
    sgit add -A && sgit commit -q -m V
  ) > /dev/null 2>&1 || bad "F45 픽스처" "v 커밋 실패"
  sv=$(cd "$W" && git rev-parse v)
  W45=0
  # Commits the commands $1 on a new branch from v and leaves it checked out.
  v45_at() {
    W45=$((W45 + 1))
    (cd "$W" && sgit checkout -q -b "v$W45" v && eval "$1" && sgit add -A && sgit commit -q -m "v$W45") > /dev/null 2>&1
    fh_line "$sv"
    : > "$T/order.log"
  }
  v45() { cprun CC_PIPELINE_RUN_ID=t CHECK_PUSH_JOBS=1 "$@"; }
  V45_IN="printf 'in2\n' > data/in.txt"

  v45_at "$V45_IN"
  out=$(cprun CC_PIPELINE_RUN_ID=t CHECK_PUSH_JOBS=2); rc=$?
  check "F45 첫 시도에서 이연: 통과하고 도장 CI몫 은 목록에 있는 목표와 없는 목표다" "$rc $(cur_field CI몫) $(cur_field 시도)" "0 $R45,$U45 1"
  has "F45 이연 줄" "$out" "check-push: CI 몫 — $R45 ($L45)"
  has "F45 목록에 없는 유도 목표의 이연 줄" "$out" "check-push: CI 몫 — $U45 ($L45)"
  check "F45 이연 줄은 이연한 목표에만 나온다" "$(printf '%s\n' "$out" | grep -c 'CI 몫')" "2"
  check "F45 이연한 목표는 돌지 않는다" "$(dgoals)" ""
  check "F45 도장의 goals 에서 빠지고 유도목표에는 남는다" "$(cur_field goals) $(cur_field 유도목표)" "없음 $R45,$U45"
  out=$(cvrun)
  has "F45 verify 가 CI 몫 줄을 목표 이름만으로 찍는다" "$out" "check-push: CI 몫 — $R45,$U45 (로컬에서 돌리지 않았다)"
  fh_line "$sv"
  out=$(v45 CHECK_PUSH_JOBS=1 CHECK_PUSH_GOALS=g2); rc=$?
  check "F45 다른 목표를 지명해도 유도로만 든 목표는 이연한다" "$rc $(cur_field CI몫)" "0 $R45,$U45"

  v45_at "$V45_IN"
  hb0=$(cd "$W" && git rev-parse HEAD)
  rsf="$W/.git/cc-cmds-check-push-resume/$hb0"
  mkdir -p "${rsf%/*}"
  printf 'v=1\ncommit=%s\nbase=%s\n처음=%s\n시도=2\n잘린목표=g2:2\n' "$hb0" "$sv" "$(date +%s)" > "$rsf"
  out=$(v45 CHECK_PUSH_GOALS=g2); rc=$?
  check "F45 두 번 잘린 목표와 이연 목표가 함께: 통과하고 모두 CI몫" "$rc $(cur_field CI몫)" "0 g2,$R45,$U45"
  has "F45 함께: 두 번 잘린 목표의 줄" "$out" "check-push: CI 몫 — g2 (이 커밋의 시도에서 시간 예산에 두 번 잘림, PR 의 rest-tests 가 돌린다)"
  has "F45 함께: 이연 목표의 줄" "$out" "check-push: CI 몫 — $R45 ($L45)"
  check "F45 함께: 로컬에 남은 목표가 없다" "$(dgoals)" ""

  # Every case where r.sh runs here: it runs, and the goals left to CI are $2
  # (없음 when not given) with one line each.
  v45_local() {
    local ran=아니오 left="${2:-없음}" lines=0
    case "$(dgoals)" in *"$R45 "*) ran=예 ;; esac
    [ "$left" = 없음 ] || lines=$(printf '%s\n' "$left" | tr ',' '\n' | grep -c .)
    check "$1" "rc=$rc CI몫=$(cur_field CI몫) 돎=$ran 줄=$(printf '%s\n' "$out" | grep -c 'CI 몫')" "rc=0 CI몫=$left 돎=예 줄=$lines"
  }
  v45_at "$V45_IN"
  out=$(cprun CHECK_PUSH_BASE="$sv" CHECK_PUSH_JOBS=1); rc=$?
  v45_local "F45 무인 런이 아니면 로컬에서 돈다"
  v45_at "$V45_IN"
  out=$(v45 CHECK_PUSH_GOALS="$R45"); rc=$?
  v45_local "F45 지명하고 유도에도 든 목표는 로컬에서 돈다" "$U45"
  v45_at "printf 'h2\n' > h.txt; printf 'd2\n' > data/zz.txt"
  out=$(v45 CHECK_PUSH_GOALS="$R45"); rc=$?
  v45_local "F45 지명만 하고 유도에 들지 않은 목표도 로컬에서 돈다"
  v45_at "$V45_IN; printf 'd2\n' > data/direct.txt"
  out=$(v45); rc=$?
  v45_local "F45 직접 대상이 바뀌면 로컬에서 돈다" "$U45"
  v45_at "$V45_IN; printf 'a2\n' > data/dir/a.txt"
  out=$(v45); rc=$?
  v45_local "F45 접두 직접 대상 아래가 바뀌면 로컬에서 돈다" "$U45"
  v45_at "printf 'x2\n' > data/dirx.txt"
  out=$(v45); rc=$?
  check "F45 접두는 이름이 이어지는 다른 파일에 맞지 않는다" "$rc $(cur_field CI몫)" "0 $R45"
  v45_at "$V45_IN; printf '# e\n' >> tools/r.sh"
  out=$(v45); rc=$?
  v45_local "F45 진입 파일이 바뀌면 로컬에서 돈다" "$U45"
  v45_at "$V45_IN; printf '# more\n' >> scripts/check-push-ci.tsv"
  out=$(v45); rc=$?
  v45_local "F45 목록이 바뀌면 목록에 있는 목표는 로컬에서 돈다" "$U45"
  v45_at "$V45_IN; sgit rm -q scripts/check-push-ci.tsv"
  out=$(v45); rc=$?
  v45_local "F45 head 가 목록을 지우면 로컬에서 돈다"
  v45_at "$V45_IN; printf '경로\tlint\tdocs/x.md\n' > scripts/ci-paths.tsv"
  out=$(v45); rc=$?
  v45_local "F45 CI 가 돌리지 않는 커밋이면 로컬에서 돈다"
  # The base dropped the lint row after the fork. The head's own list still has
  # it, the merge CI judges does not.
  (cd "$W" && sgit checkout -q -b vl v && printf '경로\tlint\tdocs/x.md\n' > scripts/ci-paths.tsv && sgit commit -q -am VL) > /dev/null 2>&1
  v45_at "$V45_IN"
  fh_line "$(cd "$W" && git rev-parse vl)"
  out=$(v45); rc=$?
  v45_local "F45 포크 뒤 베이스가 lint 경로 행을 지웠으면 로컬에서 돈다"
  # The base carries no list at all, and one whose row has no direct target: the
  # row holds its goal only when the list itself changed.
  (cd "$W" && sgit checkout -q -b vn v && sgit rm -q scripts/check-push-ci.tsv && sgit commit -q -m VN \
    && sgit checkout -q -b vb v && printf 'run/tools/r.sh\n' > scripts/check-push-ci.tsv && sgit commit -q -am VB) > /dev/null 2>&1
  vp45_at() {  # <base branch> <branch> <commands>
    (cd "$W" && sgit checkout -q -b "$2" "$1" && eval "$3" && sgit commit -q -am "$2") > /dev/null 2>&1
    fh_line "$(cd "$W" && git rev-parse "$1")"
    : > "$T/order.log"
  }
  vp45_at vn vn-w "$V45_IN"
  out=$(v45); rc=$?
  v45_local "F45 목록이 없으면 로컬에서 돈다"
  vp45_at vb vb-w "$V45_IN"
  out=$(v45); rc=$?
  check "F45 줄에 직접 대상이 없고 목록이 그대로면 이연한다" "$rc $(cur_field CI몫) $(dgoals)" "0 $R45,$U45 "
  vp45_at vb vb-l "$V45_IN; printf '# more\n' >> scripts/check-push-ci.tsv"
  out=$(v45); rc=$?
  v45_local "F45 줄에 직접 대상이 없어도 목록이 바뀌면 로컬에서 돈다" "$U45"
  v45_at "$V45_IN"
  out=$(cd "$W" && env CC_PIPELINE_RUN_ID=t CHECK_PUSH_REUSE=1 CHECK_PUSH_JOBS=2 bash "$self" items 2>&1); rc=$?
  check "F45 items 는 이연하지 않는다" "$rc $(grep -c "^make:--no-print-directory $R45\$" "$T/order.log")" "0 1"
  hasnt "F45 items 는 CI 몫 줄을 내지 않는다" "$out" "CI 몫"
  # An undecided derivation leaves no change list, and without one nothing is
  # left to CI. The first answer shows the same call defers with the list.
  out=$(
    cd "$W" || exit 1
    TT_DIR="$T" TT_WORK="$W" CC_PIPELINE_RUN_ID=t CP_DERIVED="$R45" CP_CHANGED_LIST="data/in.txt"
    check_push_ci_defers "$R45" "" "$sv" HEAD && printf '이연 '
    CHECK_PUSH_BASE_BRANCH=nosuch
    check_push_derive head "" HEAD
    printf '%s[%s] ' "$CP_DERIVED" "$CP_CHANGED_LIST"
    CP_DERIVED="$R45"
    check_push_ci_defers "$R45" "" "$sv" HEAD || printf '로컬'
  )
  check "F45 유도가 판정불가면 변경 목록이 비고 로컬에서 돈다" "$out" "이연 판정불가[] 로컬"
  (cd "$W" && sgit checkout -q h) > /dev/null 2>&1

  # The list this repository carries: every goal is a REST goal, every direct
  # target is in the tree, and the two heaviest goals are on it.
  local root45 rg45 rows45=0 miss45="" k45 v45t t45
  root45=$(cd "$(dirname "$self")/.." && pwd)
  rg45=$(cd "$root45" && MAKEFLAGS='' MFLAGS='' MAKELEVEL='' make -s --no-print-directory print-rest-goals 2>/dev/null)
  while IFS=$'\t' read -r k45 v45t; do
    case "$k45" in ''|'#'*) continue ;; esac
    rows45=$((rows45 + 1))
    printf '%s\n' "$rg45" | grep -Fxq -- "$k45" || miss45="$miss45 목표:$k45"
    [ -n "$v45t" ] || miss45="$miss45 대상없음:$k45"
    for t45 in $v45t; do
      case "$t45" in
        */) [ -d "$root45/$t45" ] || miss45="$miss45 $t45" ;;
        *) [ -f "$root45/$t45" ] || miss45="$miss45 $t45" ;;
      esac
    done
  done < "$root45/$CP_CI_LIST"
  check "F45 이 저장소의 목록: 목표가 모두 REST 목표이고 직접 대상이 트리에 있다" "$([ "$rows45" -gt 0 ] && echo 있음)|$miss45" "있음|"
  local tr45="run/plugins/cc-cmds/orchestrator/test-run.sh" ss45="run/scripts/test-stage-supervisor.sh"
  check "F45 이 저장소의 목록: test-run.sh 와 test-stage-supervisor.sh 의 줄과 직접 대상" \
    "$(awk -F '\t' -v a="$tr45" -v b="$ss45" '($1 == a && $2 == "plugins/cc-cmds/orchestrator/run.sh plugins/cc-cmds/orchestrator/liveness.sh") || ($1 == b && $2 == "plugins/cc-cmds/orchestrator/stage-wrapper.sh plugins/cc-cmds/orchestrator/run.sh plugins/cc-cmds/orchestrator/liveness.sh") { n++ } END { print n + 0 }' "$root45/$CP_CI_LIST")" "2"
  # The judgement on this repository's list: a change to gate.sh alone leaves
  # both goals to CI, a change to run.sh runs them here. The rest of the input
  # is the F45 fixture's: the unattended mark, the derived list, lint.yml of
  # branch v, and the list of branch v1, whose lint paths match what v1
  # changed against v. The judge runs inside the tree, so the tree is a clone
  # that holds both commits.
  sgit clone -q --shared --no-checkout "$W" "$T/real45" > /dev/null 2>&1
  mkdir -p "$T/real45/scripts" "$T/real45/.github/workflows"
  cp "$root45/$CP_CI_LIST" "$T/real45/$CP_CI_LIST"
  cp "$root45/scripts/ci-paths.sh" "$T/real45/scripts/ci-paths.sh"
  (cd "$W" && git show v:.github/workflows/lint.yml) > "$T/real45/.github/workflows/lint.yml" 2>/dev/null
  out=$(
    cd "$W" || exit 1
    TT_WORK="$T/real45" CC_PIPELINE_RUN_ID=t CP_DERIVED="$tr45,$ss45"
    for g in "$tr45" "$ss45"; do
      for p in plugins/cc-cmds/orchestrator/gate.sh plugins/cc-cmds/orchestrator/run.sh; do
        CP_CHANGED_LIST="$p"
        if check_push_ci_defers "$g" "" "$sv" "$(git rev-parse v1)"; then printf 'CI '; else printf '로컬 '; fi
      done
    done
  )
  check "F45 이 저장소의 목록: 두 목표는 gate.sh 만 바꾼 변경에서 CI 몫, run.sh 를 바꾼 변경에서 로컬" "$out" "CI 로컬 CI 로컬 "

  # --- 유도 위임: 붙잡는 까닭이 없으면 CI 몫 --------------------------------------------
  # Branch x adds to branch v a third run/ goal, m.sh, which is the only suite
  # print-darwin-narrow-suites names and whose workflow runs for data/mac/. The
  # goal g1, which is not a run/ goal, is derived through tools/r.sh. Every
  # goal reads data/in.txt.
  local sx nx=0 M48=run/tools/m.sh
  (
    cd "$W" || exit 1
    sgit checkout -q -b x v
    mkdir -p data/mac
    printf 'g1\ng2\n%s\n%s\n%s\n' "$R45" "$U45" "$M48" > goals.txt
    printf 'cat data/in.txt data/mac/m.txt\n' > tools/m.sh
    printf 'm\n' > data/mac/m.txt
    printf '경로\tlint\tdata/**\n경로\tlint\ttools/**\n경로\tnotify-macos\tdata/mac/**\n' > scripts/ci-paths.tsv
    sgit add -A && sgit commit -q -m X
  ) > /dev/null 2>&1 || bad "유도 위임 픽스처" "x 커밋 실패"
  sx=$(cd "$W" && git rev-parse x)
  printf 'bash tools/r.sh --self-test\n' > "$T/n-g1"
  printf 'tools/m.sh\n' > "$T/narrow"
  x48_at() {  # <commands> — a new branch from x with them committed
    nx=$((nx + 1))
    (cd "$W" && sgit checkout -q -b "x$nx" x && eval "$1" && sgit add -A && sgit commit -q -m "x$nx") > /dev/null 2>&1
    fh_line "$sx"
    : > "$T/order.log"
    : > "$T/narrow.log"
  }
  # Where each goal went, joined with `/`: CI when the stamp left it to CI, 로컬
  # when it ran here, each with the reason its 로컬 유도 line gives.
  w48() {
    local g w s=""
    for g in "$@"; do
      w=없음
      case " $(dgoals)" in *" $g "*) w=로컬 ;; esac
      case ",$(cur_field CI몫)," in *",$g,"*) w="${w#없음}CI" ;; esac
      printf '%s%s[%s]' "$s" "$w" "$(printf '%s\n' "$out" | sed -n "s|^check-push: 로컬 유도 — $g (\(.*\))\$|\1|p")"
      s=/
    done
  }

  x48_at "$V45_IN"
  out=$(v45); rc=$?
  check "유도 위임 — 목록에 행이 없고 엔트리 스크립트가 그대로인 run/ 목표는 CI 몫" "$rc $(w48 "$U45")" "0 CI[]"
  check "유도 위임 — run/ 이 아닌 유도 목표는 로컬" "$(w48 g1)" "로컬[]"
  check "유도 위임 — macOS 스위트는 notify-macos 가 돌지 않으면 로컬" "$(w48 "$M48")" "로컬[macOS 확인]"
  has "유도 위임 — 요약 줄" "$out" "check-push: 유도 4개 — 위임 2개 · 로컬 2개"
  check "유도 위임 — 요약 줄과 로컬 줄은 CI 몫 줄로 세지 않는다" "$(printf '%s\n' "$out" | grep -c 'CI 몫')" "2"
  check "유도 위임 — 스위트 목록은 한 실행에 한 번 묻는다" "$(grep -c . "$T/narrow.log")" "1"

  : > "$T/order.log"
  out=$(v45 CHECK_PUSH_GOALS="$U45"); rc=$?
  check "유도 위임 — 지명한 유도 목표는 로컬" "$rc $(w48 "$U45" "$R45")" "0 로컬[]/CI[]"

  : > "$T/order.log"
  : > "$T/narrow-fail"
  out=$(v45); rc=$?
  rm -f "$T/narrow-fail"
  check "유도 위임 — 스위트 목록의 종료 코드가 0 이 아니면 모든 run/ 목표가 로컬" "$rc $(w48 "$R45" "$U45" "$M48")" "0 로컬[macOS 확인]/로컬[macOS 확인]/로컬[macOS 확인]"
  : > "$T/order.log"
  : > "$T/narrow"
  out=$(v45); rc=$?
  printf 'tools/m.sh\n' > "$T/narrow"
  check "유도 위임 — 스위트 목록이 비면 모든 run/ 목표가 로컬" "$rc $(w48 "$R45" "$U45" "$M48")" "0 로컬[macOS 확인]/로컬[macOS 확인]/로컬[macOS 확인]"

  : > "$T/order.log"
  out=$(cprun CHECK_PUSH_BASE="$sx" CHECK_PUSH_JOBS=1); rc=$?
  check "유도 위임 — 대화형 실행은 모든 유도 목표가 로컬" "$rc $(w48 g1 "$R45" "$U45" "$M48")" "0 로컬[]/로컬[]/로컬[]/로컬[]"
  has "유도 위임 — 대화형 실행의 요약 줄" "$out" "check-push: 유도 4개 — 위임 0개 · 로컬 4개"

  rm -rf "$items_dir"
  fh_line "$sx"
  : > "$T/order.log"
  out=$(cirun CC_PIPELINE_RUN_ID=t CHECK_PUSH_REUSE=1 CHECK_PUSH_JOBS=2); rc=$?
  check "유도 위임 — check-items 는 모든 유도 목표가 로컬" \
    "$rc $(grep -e '^make:--no-print-directory' "$T/order.log" | sort | tr '\n' ' ')$(printf '%s\n' "$out" | grep -c -e 'CI 몫' -e '로컬 유도' -e ' — 위임 ')" \
    "0 make:--no-print-directory g1 make:--no-print-directory $M48 make:--no-print-directory $R45 make:--no-print-directory $U45 0"

  x48_at "$V45_IN; printf '# e\n' >> tools/u.sh"
  out=$(v45); rc=$?
  check "유도 위임 — 엔트리 스크립트가 바뀐 목표는 로컬" "$rc $(w48 "$U45" "$R45")" "0 로컬[엔트리 스크립트]/CI[]"
  x48_at "$V45_IN; printf 'd2\n' > data/direct.txt"
  out=$(v45); rc=$?
  check "유도 위임 — 목록 행의 직접 대상이 바뀐 목표는 로컬" "$rc $(w48 "$R45" "$U45")" "0 로컬[직접 대상]/CI[]"
  x48_at "$V45_IN; printf '# more\n' >> scripts/check-push-ci.tsv"
  out=$(v45); rc=$?
  check "유도 위임 — 목록이 바뀌면 목록에 있는 목표는 로컬" "$rc $(w48 "$R45")" "0 로컬[직접 대상]"
  check "유도 위임 — 목록이 바뀌어도 목록에 없는 목표는 CI 몫" "$(w48 "$U45")" "CI[]"
  x48_at "$V45_IN; sgit rm -q scripts/check-push-ci.tsv"
  out=$(v45); rc=$?
  check "유도 위임 — 목록을 읽지 못하면 모든 run/ 목표가 로컬" "$rc $(w48 "$R45" "$U45" "$M48")" "0 로컬[직접 대상]/로컬[직접 대상]/로컬[직접 대상]"
  x48_at "$V45_IN; printf 'm2\n' > data/mac/m.txt"
  out=$(v45); rc=$?
  check "유도 위임 — macOS 스위트도 notify-macos 가 돌면 CI 몫" "$rc $(w48 "$M48")" "0 CI[]"
  x48_at "$V45_IN; printf '경로\tlint\tdocs/x.md\n경로\tnotify-macos\tdata/**\n' > scripts/ci-paths.tsv"
  out=$(v45); rc=$?
  check "유도 위임 — lint 가 돌지 않는 변경이면 모든 유도 목표가 로컬" "$rc $(w48 g1 "$R45" "$U45" "$M48")" "0 로컬[]/로컬[]/로컬[]/로컬[]"
  rm -f "$T/n-g1" "$T/narrow"
  (cd "$W" && sgit checkout -q h) > /dev/null 2>&1

  # --- 구분자: 공백과 줄바꿈도 쉼표로 읽는다 --------------------------------------------
  check "구분자 — 공백" "$(check_push_norm_items 'a b')" "a,b"
  check "구분자 — 쉼표와 공백" "$(check_push_norm_items 'a, b')" "a,b"
  check "구분자 — 줄바꿈" "$(check_push_norm_items $'a\nb')" "a,b"
  check "구분자 — 앞뒤 공백" "$(check_push_norm_items '  a  ')" "a"
  check "구분자 — 빈 항목은 남는다" "$(check_push_norm_items 'a,,b')" "a,,b"
  check "구분자 — 공백만 든 항목은 빈 항목이다" "$(check_push_norm_items 'a , ,b')" "a,,b"
  check "구분자 — 공백만 있는 값은 빈 값이다" "$(check_push_norm_items $' \t\r\n')" ""
  : > "$T/order.log"
  out=$(cprun CHECK_PUSH_JOBS=1 CHECK_PUSH_GOALS="g1 g2"); rc=$?
  check "구분자 — 실행: 공백으로 나눈 두 목표가 모두 돈다" "$rc $(dgoals)" "0 make:--no-print-directory g1 g2 "
  has "구분자 — 실행: 시험 트리 줄은 쉼표로 이은 목표를 찍는다" "$out" " 목표=g1,g2 "
  out=$(cprun CHECK_PUSH_JOBS=1 CHECK_PUSH_GOALS="g1, ,g2"); rc=$?
  check "구분자 — 실행: 빈 항목은 2" "$rc" "2"

  # --- F46 지난 실패 기록은 부른 워크트리의 것이다 ------------------------------------------
  local lf46="$W/.git/cc-cmds-last-failed.tsv" wt46="$T/wt46" lw46
  lf46n() { cut -f 2,3 "$1" 2>/dev/null | tr '\t\n' ': '; }
  (cd "$W" && sgit worktree add -q --detach "$wt46" h) > /dev/null 2>&1 || bad "F46 픽스처" "워크트리 실패"
  lw46=$(cd "$wt46" && git rev-parse --absolute-git-dir)/cc-cmds-last-failed.tsv
  rm -f "$lf46"
  : > "$T/fail-g1"
  out=$(cprun CHECK_PUSH_JOBS=1 CHECK_PUSH_GOALS=g1); rc=$?
  check "F46 CHECK_PUSH_JOBS=1 의 실패는 적지 않는다" "$rc $([ -e "$lf46" ] && echo 있음 || echo 없음)" "1 없음"
  out=$(cprun CHECK_PUSH_JOBS=2 CHECK_PUSH_GOALS=g1,g2); rc=$?
  check "F46 run 이 실패한 목표를 부른 워크트리의 git 디렉터리에 적는다" "$rc $(lf46n "$lf46")" "1 목표:g1 "
  rm -f "$T/fail-g1"
  : > "$T/fail-g2"
  out=$(cd "$wt46" && env CHECK_PUSH_JOBS=2 CHECK_PUSH_REUSE=1 CHECK_PUSH_GOALS=g1,g2 bash "$self" items 2>&1); rc=$?
  rm -f "$T/fail-g2"
  check "F46 items 도 적고, 다른 워크트리의 기록은 건드리지 않는다" "$rc $(lf46n "$lw46")|$(lf46n "$lf46")" "1 목표:g2 |목표:g1 "
  out=$(cprun CHECK_PUSH_JOBS=2 CHECK_PUSH_GOALS=g1,g2); rc=$?
  check "F46 통과하면 자기 기록만 지운다" "$rc $(lf46n "$lf46")|$(lf46n "$lw46")" "0 |목표:g2 "
  (cd "$W" && sgit worktree remove --force "$wt46") > /dev/null 2>&1

  # --- F47 포화 위임 ------------------------------------------------------------------
  # Branch s47 adds to the F45 fixture the gate and notify-macos rows of
  # scripts/ci-paths.tsv and a gate-select double that prints $T/sel47 (exit 2
  # without it), or 전량 when data/mech.txt differs between the two commits it
  # is given, which it diffs as the real one does; it writes the parents of its
  # --head to $T/sel47-parents. Each case commits a change on a new branch from
  # s47, which is the base, so data/zz.txt matches the lint and gate rows and
  # data/mac/ the notify-macos row. The sample 9.00 over 4 cores is 2250
  # permille.
  local s47 n47=0 all47="gate-required,lint-required,notify-macos-required" sat47="9.00 4"
  (
    cd "$W" || exit 1
    sgit checkout -q -b s47 v
    printf '경로\tlint\tdata/**\n경로\tlint\ttools/**\n경로\tgate\tdata/**\n경로\tnotify-macos\tdata/mac/**\n' > scripts/ci-paths.tsv
    sed "s|@T@|$T|g" > scripts/gate-select.sh <<'EOF'
#!/usr/bin/env bash
[ "$1 $3" = "--base --head" ] && [ -f "@T@/sel47" ] || exit 2
git log -1 --format=%P "$4" > "@T@/sel47-parents" || exit 2
d=$(git diff --name-only "$2" "$4") || exit 2
case "
$d
" in *"
data/mech.txt
"*) printf '전량\tdata/mech.txt\n' ;; *) cat "@T@/sel47" ;; esac
EOF
    sgit add -A && sgit commit -q -m S47
  ) > /dev/null 2>&1 || bad "F47 픽스처" "s47 커밋 실패"
  s47=$(cd "$W" && git rev-parse s47)
  printf '절\ts1\n' > "$T/sel47"
  rm -f "$T/darwin" "$T/darwin-fail"
  s47_at() {  # <commands> — a new branch from s47 with them committed
    n47=$((n47 + 1))
    (cd "$W" && sgit checkout -q -b "s47-$n47" s47 && eval "$1" && sgit add -A && sgit commit -q -m "s47-$n47") > /dev/null 2>&1
    fh_line "$s47"
    : > "$T/order.log"
  }
  r47() { cprun CC_PIPELINE_RUN_ID=t CHECK_PUSH_JOBS=1 CHECK_PUSH_SECTIONS=s1 CHECK_PUSH_GOALS=g1,run/tools/r.sh "$@"; }
  # Where each named item went: `<s1>/<r.sh>`, 로컬 when it ran here, CI when
  # the stamp left it to CI.
  w47() {
    local a=로컬 b=로컬
    grep -q '^gate:--sections s1$' "$T/order.log" || a=없음
    case ",$(cur_field CI몫절)," in *,s1,*) a=CI ;; esac
    grep -q '^make:--no-print-directory .*run/tools/r.sh' "$T/order.log" || b=없음
    case ",$(cur_field CI몫)," in *,run/tools/r.sh,*) b=CI ;; esac
    printf '%s/%s' "$a" "$b"
  }
  Z47="printf 'z\n' > data/zz.txt"

  s47_at "$Z47"
  out=$(r47 CC_CHECK_PUSH_LOAD_SAMPLE="$sat47" CC_CHECK_PUSH_REQUIRED_CONTEXTS="$all47"); rc=$?
  check "F47 포화·필수 체크·경로 걸림: 지명 절과 run/ 목표는 CI 몫, 그 밖은 로컬" "$rc $(w47) $(cur_field 포화) $(cur_field CI몫절) $(cur_field sections) $(cur_field goals)" "0 CI/CI 2250/1500 s1 없음 g1"
  has "F47 측정 줄" "$out" "check-push: 포화 — 2250/1500 (포화)"
  has "F47 절 위임 줄" "$out" "check-push: CI 몫(포화) — 절 s1 (gate-required 필수, gate 워크플로가 이 절을 돌린다)"
  has "F47 목표 위임 줄" "$out" "check-push: CI 몫(포화) — run/tools/r.sh (lint-required 필수, rest-tests 가 이 변경에 돈다)"
  check "F47 run/ 이 아닌 지명 목표는 로컬에서 돈다" "$(dgoals)" "make:--no-print-directory g1 "
  out=$(cvrun)
  has "F47 verify 가 맡긴 절을 찍는다" "$out" "check-push: CI 몫 절 — s1 (로컬에서 돌리지 않았다)"
  has "F47 verify 가 맡긴 목표를 찍는다" "$out" "check-push: CI 몫 — run/tools/r.sh (로컬에서 돌리지 않았다)"
  sed 's/^대역=.*$/대역=없음/' "$W/.git/cc-cmds-check-push/$(cur_tree)" > "$T/stamp.tmp" && mv -f "$T/stamp.tmp" "$W/.git/cc-cmds-check-push/$(cur_tree)"
  out=$(cvrun CC_PIPELINE_RUN_ID=t); rc=$?
  check "F47 맡긴 절이 있는 도장도 대역=없음 이면 무인 verify 0" "$rc" "0"

  s47_at "$Z47"
  out=$(r47 CC_CHECK_PUSH_LOAD_SAMPLE="1.2345 1" CC_CHECK_PUSH_REQUIRED_CONTEXTS="$all47"); rc=$?
  check "F47 포화 아님(소수 넷째 자리 반올림 1235): 둘 다 로컬" "$rc $(w47) $(cur_field 포화) $(cur_field CI몫절)" "0 로컬/로컬 1235/1500 없음"
  has "F47 포화 아님 줄" "$out" "check-push: 포화 — 1235/1500 (아님)"
  hasnt "F47 포화가 아니면 위임 줄이 없다" "$out" "CI 몫(포화)"
  out=$(r47 CC_CHECK_PUSH_LOAD_SAMPLE="1.5 1" CC_CHECK_PUSH_REQUIRED_CONTEXTS="$all47"); rc=$?
  check "F47 문턱과 같은 퍼밀은 포화" "$rc $(w47) $(cur_field 포화)" "0 CI/CI 1500/1500"
  for v in "x 4" "1.00 0" "1.00" "{ 1.00 }"; do
    out=$(r47 CC_CHECK_PUSH_LOAD_SAMPLE="$v" CC_CHECK_PUSH_REQUIRED_CONTEXTS="$all47"); rc=$?
    check "F47 읽지 못한 표본($v)은 포화=판정불가, 로컬" "$rc $(w47) $(cur_field 포화) $(printf '%s\n' "$out" | grep -c '^check-push: 포화 판정불가 — ')" "0 로컬/로컬 판정불가 1"
  done
  out=$(r47 CC_CHECK_PUSH_LOAD_SAMPLE="$sat47" CC_CHECK_PUSH_REQUIRED_CONTEXTS="$all47" CHECK_PUSH_SATURATION_PERMILLE=3000); rc=$?
  check "F47 문턱 조정값이 판정을 바꾼다" "$rc $(w47) $(cur_field 포화)" "0 로컬/로컬 2250/3000"
  for v in abc 0 -1 07; do
    out=$(r47 CC_CHECK_PUSH_LOAD_SAMPLE="$sat47" CHECK_PUSH_SATURATION_PERMILLE="$v"); rc=$?
    check "F47 잘못된 문턱($v) → 2" "$rc" "2"
  done
  out=$(r47 CC_CHECK_PUSH_LOAD_SAMPLE="$sat47" CC_CHECK_PUSH_REQUIRED_CONTEXTS=판정불가); rc=$?
  check "F47 필수 체크를 읽지 못하면 로컬" "$rc $(w47) $(cur_field 포화)" "0 로컬/로컬 2250/1500"
  has "F47 위임 없음 줄" "$out" "check-push: 포화 위임 없음 — 필수 체크를 읽지 못했다(대역)"
  out=$(r47 CC_CHECK_PUSH_LOAD_SAMPLE="$sat47" CC_CHECK_PUSH_REQUIRED_CONTEXTS=없음); rc=$?
  check "F47 필수 체크가 없으면 로컬" "$rc $(w47)" "0 로컬/로컬"
  out=$(r47 CC_CHECK_PUSH_LOAD_SAMPLE="$sat47" CC_CHECK_PUSH_REQUIRED_CONTEXTS=lint-required); rc=$?
  check "F47 gate-required 가 없으면 절만 로컬" "$rc $(w47)" "0 로컬/CI"
  out=$(r47 CC_CHECK_PUSH_LOAD_SAMPLE="$sat47" CC_CHECK_PUSH_REQUIRED_CONTEXTS=gate-required); rc=$?
  check "F47 lint-required 가 없으면 목표만 로컬" "$rc $(w47)" "0 CI/로컬"
  printf '절\ts9\n' > "$T/sel47"
  out=$(r47 CC_CHECK_PUSH_LOAD_SAMPLE="$sat47" CC_CHECK_PUSH_REQUIRED_CONTEXTS="$all47"); rc=$?
  check "F47 gate-select 가 고르지 않은 절은 로컬" "$rc $(w47)" "0 로컬/CI"
  printf '전량\t이유\n' > "$T/sel47"
  out=$(r47 CC_CHECK_PUSH_LOAD_SAMPLE="$sat47" CC_CHECK_PUSH_REQUIRED_CONTEXTS="$all47"); rc=$?
  check "F47 gate-select 가 전량이면 절을 맡긴다" "$rc $(w47)" "0 CI/CI"
  rm -f "$T/sel47"
  out=$(r47 CC_CHECK_PUSH_LOAD_SAMPLE="$sat47" CC_CHECK_PUSH_REQUIRED_CONTEXTS="$all47"); rc=$?
  check "F47 gate-select 가 판정하지 못하면 절은 로컬" "$rc $(w47)" "0 로컬/CI"
  printf '절\ts1\n' > "$T/sel47"
  printf 's1\n' > "$T/darwin"
  out=$(r47 CC_CHECK_PUSH_LOAD_SAMPLE="$sat47" CC_CHECK_PUSH_REQUIRED_CONTEXTS=gate-required,lint-required); rc=$?
  check "F47 macOS 절은 notify-macos-required 가 없으면 로컬" "$rc $(w47)" "0 로컬/CI"
  out=$(r47 CC_CHECK_PUSH_LOAD_SAMPLE="$sat47" CC_CHECK_PUSH_REQUIRED_CONTEXTS="$all47"); rc=$?
  check "F47 macOS 절은 notify-macos 경로에 걸리지 않으면 로컬" "$rc $(w47)" "0 로컬/CI"
  s47_at "mkdir -p data/mac && printf 'm\n' > data/mac/m.txt"
  out=$(r47 CC_CHECK_PUSH_LOAD_SAMPLE="$sat47" CC_CHECK_PUSH_REQUIRED_CONTEXTS="$all47"); rc=$?
  check "F47 macOS 절은 두 필수 체크와 두 경로가 걸리면 맡긴다" "$rc $(w47)" "0 CI/CI"
  rm -f "$T/darwin"
  : > "$T/darwin-fail"
  out=$(r47 CC_CHECK_PUSH_LOAD_SAMPLE="$sat47" CC_CHECK_PUSH_REQUIRED_CONTEXTS="$all47"); rc=$?
  check "F47 macOS 절 목록을 읽지 못하면 절은 로컬" "$rc $(w47)" "0 로컬/CI"
  rm -f "$T/darwin-fail"
  s47_at "printf 'h3\n' > h.txt"
  out=$(r47 CC_CHECK_PUSH_LOAD_SAMPLE="$sat47" CC_CHECK_PUSH_REQUIRED_CONTEXTS="$all47"); rc=$?
  check "F47 gate·lint 경로에 걸리지 않는 변경은 로컬" "$rc $(w47)" "0 로컬/로컬"

  # The base moved after the fork: the judges get the merge CI judges, not the
  # head. b47_at commits $2 on branch $1 from s47, then the case's head is made
  # and the fetched base is $1.
  b47_at() {  # <base branch> <base commands> <head commands>
    (cd "$W" && sgit checkout -q -b "$1" s47 && eval "$2" && sgit add -A && sgit commit -q -m "$1") > /dev/null 2>&1
    s47_at "$3"
    fh_line "$(cd "$W" && git rev-parse "$1")"
    rm -f "$T/sel47-parents"
  }
  printf '절\ts9\n' > "$T/sel47"
  b47_at b47-mech "printf 'm\n' > data/mech.txt" "$Z47"
  out=$(r47 CC_CHECK_PUSH_LOAD_SAMPLE="$sat47" CC_CHECK_PUSH_REQUIRED_CONTEXTS="$all47"); rc=$?
  check "F47 포크 뒤 베이스만 바꾼 선택 기계 장치 파일은 절을 CI 로 넘기지 않는다" "$rc $(cur_field 합침) $(w47)" "0 합침 로컬/CI"
  check "F47 gate-select 는 베이스와 head 를 합친 커밋을 받는다" "$(cat "$T/sel47-parents" 2>/dev/null)" "$(cd "$W" && git rev-parse b47-mech HEAD | tr '\n' ' ' | sed 's/ $//')"
  printf '절\ts1\n' > "$T/sel47"
  b47_at b47-lint "printf '경로\tlint\tdocs/x.md\n경로\tgate\tdata/**\n경로\tnotify-macos\tdata/mac/**\n' > scripts/ci-paths.tsv" "$Z47"
  out=$(r47 CC_CHECK_PUSH_LOAD_SAMPLE="$sat47" CC_CHECK_PUSH_REQUIRED_CONTEXTS="$all47"); rc=$?
  check "F47 포크 뒤 베이스가 lint 경로 행을 지웠으면 목표는 로컬" "$rc $(cur_field 합침) $(w47)" "0 합침 CI/로컬"
  b47_at b47-gate "printf '경로\tlint\tdata/**\n경로\tgate\tdocs/x.md\n경로\tnotify-macos\tdata/mac/**\n' > scripts/ci-paths.tsv" "$Z47"
  out=$(r47 CC_CHECK_PUSH_LOAD_SAMPLE="$sat47" CC_CHECK_PUSH_REQUIRED_CONTEXTS="$all47"); rc=$?
  check "F47 포크 뒤 베이스가 gate 경로 행을 지웠으면 절은 로컬" "$rc $(cur_field 합침) $(w47)" "0 합침 로컬/CI"
  printf 's1\n' > "$T/darwin"
  b47_at b47-mac "printf '경로\tlint\tdata/**\n경로\tgate\tdata/**\n경로\tnotify-macos\tdocs/x.md\n' > scripts/ci-paths.tsv" "mkdir -p data/mac && printf 'm\n' > data/mac/m.txt"
  out=$(r47 CC_CHECK_PUSH_LOAD_SAMPLE="$sat47" CC_CHECK_PUSH_REQUIRED_CONTEXTS="$all47"); rc=$?
  check "F47 포크 뒤 베이스가 notify-macos 경로 행을 지웠으면 macOS 절은 로컬" "$rc $(cur_field 합침) $(w47)" "0 합침 로컬/CI"
  rm -f "$T/darwin"
  b47_at b47-conflict "printf 'other\n' > data/zz.txt" "$Z47"
  out=$(r47 CC_CHECK_PUSH_LOAD_SAMPLE="$sat47" CC_CHECK_PUSH_REQUIRED_CONTEXTS="$all47"); rc=$?
  check "F47 합침이 충돌하면 CI 런이 없으므로 둘 다 로컬" "$rc $(cur_field 합침) $(w47) $(cur_field 포화)" "0 충돌 로컬/로컬 2250/1500"
  has "F47 충돌의 위임 없음 줄" "$out" "check-push: 포화 위임 없음 — 베이스와의 합침이 충돌해 PR 의 CI 가 돌지 않는다"

  # The interactive run measures nothing and its stamp keeps its fields.
  s47_at "$Z47"
  out=$(cprun CHECK_PUSH_JOBS=1 CHECK_PUSH_SECTIONS=s1 CHECK_PUSH_GOALS=g1,run/tools/r.sh CHECK_PUSH_BASE="$s47" \
    CC_CHECK_PUSH_LOAD_SAMPLE="$sat47" CC_CHECK_PUSH_REQUIRED_CONTEXTS="$all47"); rc=$?
  check "F47 대화형 실행은 맡기지 않고 도장에 포화·CI몫절이 없다" "$rc $(w47) $(grep -c -e '^포화=' -e '^CI몫절=' "$W/.git/cc-cmds-check-push/$(cur_tree)")" "0 로컬/로컬 0"
  hasnt "F47 대화형 실행은 포화 줄이 없다" "$out" "포화"

  # items: the left items print their lines and leave no record; a record a
  # pass left is reused before anything is left to CI.
  s47_at "$Z47"
  rm -rf "$items_dir"
  out=$(cirun CC_PIPELINE_RUN_ID=t CHECK_PUSH_REUSE=1 CHECK_PUSH_JOBS=2 CHECK_PUSH_SECTIONS=s1 CHECK_PUSH_GOALS=run/tools/r.sh \
    CC_CHECK_PUSH_LOAD_SAMPLE="$sat47" CC_CHECK_PUSH_REQUIRED_CONTEXTS="$all47"); rc=$?
  check "F47 items 는 맡긴 항목을 돌리지 않는다" "$rc $(grep -c '^gate:--sections s1$' "$T/order.log") $(grep -c 'run/tools/r.sh' "$T/order.log")" "0 0 0"
  has "F47 items 의 절 위임 줄" "$out" "check-push: CI 몫(포화) — 절 s1 ("
  has "F47 items 통과 줄 뒤에 기록하지 않은 항목" "$out" "check-push: CI 몫(포화)으로 돌리지 않아 기록하지 않은 항목 — 절 s1 · 목표 run/tools/r.sh"
  check "F47 items 는 맡긴 항목의 기록을 남기지 않는다" "$(ls "$items_dir" 2>/dev/null | grep -v -e '^make:check-cheap$' | tr '\n' ' ')" ""
  out=$(cirun CC_PIPELINE_RUN_ID=t CHECK_PUSH_REUSE=1 CHECK_PUSH_JOBS=2 CHECK_PUSH_SECTIONS=s1 CHECK_PUSH_GOALS=run/tools/r.sh); rc=$?
  check "F47 포화가 아닌 items 는 둘 다 돌린다" "$rc" "0"
  : > "$T/order.log"
  out=$(cprun CC_PIPELINE_RUN_ID=t CHECK_PUSH_REUSE=1 CHECK_PUSH_JOBS=2 CHECK_PUSH_SECTIONS=s1 CHECK_PUSH_GOALS=run/tools/r.sh \
    CC_CHECK_PUSH_LOAD_SAMPLE="$sat47" CC_CHECK_PUSH_REQUIRED_CONTEXTS="$all47"); rc=$?
  check "F47 재사용 기록이 있으면 위임보다 재사용이 먼저" "$rc $(cur_field CI몫절) $(cur_field CI몫) $(cur_field 재사용절)" \
    "0 $(ve '없음 없음 s1' 's1 run/tools/r.sh 없음')"

  # A head that changed gate.sh and names no section is refused before any
  # measurement, saturated or not.
  s47_at "mkdir -p plugins/cc-cmds/orchestrator && printf 'g\n' > plugins/cc-cmds/orchestrator/gate.sh"
  out=$(cprun CC_PIPELINE_RUN_ID=t CHECK_PUSH_JOBS=1 CC_CHECK_PUSH_LOAD_SAMPLE="$sat47" CC_CHECK_PUSH_REQUIRED_CONTEXTS="$all47"); rc=$?
  check "F47 gate.sh 를 바꾸고 절을 지명하지 않은 무인 실행은 포화여도 2" "$rc $(printf '%s\n' "$out" | grep -c '포화')" "2 0"

  # --- F51 베이스에도 있는 실패 -----------------------------------------------------
  # Branch u51 adds to the F47 fixture a Makefile whose steps run scripts of the
  # tree, with the real make, and goals a.sh, r.sh and b.sh that stay local when
  # data/direct.txt changes. Each script fails when its data/<x>-fail is there,
  # so a case puts the failure on the base, on the head or on both. Every head
  # forks from u51 before its base moved, so the tested tree is a merge.
  local u51 n51=0 A51=run/tools/a.sh B51=run/tools/b.sh f51="$T/run51/push-check/S.md" Z51="printf 'z\n' > data/zz.txt" D51="printf 'd2\n' > data/direct.txt"
  sed "s|@T@|$T|g" > "$T/bin/rmake" <<'EOF'
#!/usr/bin/env bash
printf 'step:%s\n' "$1" >> "@T@/order.log"
exec make --no-print-directory "$@"
EOF
  sed "s|@T@|$T|g" > "$T/bin/make51" <<'EOF'
#!/usr/bin/env bash
for a in "$@"; do last="$a"; done
case "${1:-}:$last" in
  --no-print-directory:run/tools/*)
    printf 'make:%s\n' "$*" >> "@T@/order.log"
    bash "${last#run/}"
    exit ;;
esac
exec "@T@/bin/make" "$@"
EOF
  chmod +x "$T/bin/rmake" "$T/bin/make51"
  (
    cd "$W" || exit 1
    sgit checkout -q -b u51 s47
    printf 'lint:\n\t@bash tools/lint.sh\nreadme:\n\t@bash tools/readme.sh\ncheck-cheap:\n\t@bash scripts/test-gate.sh --sections s1\n\t@bash tools/u.sh\n\t@bash tools/odd.sh x\n' > Makefile
    printf 'g1\ng2\nrun/tools/a.sh\nrun/tools/r.sh\nrun/tools/b.sh\nrun/tools/u.sh\n' > goals.txt
    f51_sh() { printf '[ ! -f data/%s-fail ] || { echo "FAIL: %s — $$"; exit 1; }\n' "$1" "$1"; }
    { f51_sh lint; printf 'printf "leak:%%s\\n" "${SKILLS_DIR-}${CC_PIPELINE_RUN_ID-}" >> "%s/leak51"\n' "$T"; } > tools/lint.sh
    printf '[ ! -f data/stale ] || echo stale >> README.md\n' > tools/readme.sh
    f51_sh gate >> scripts/test-gate.sh
    { printf 'cat data/in.txt\n'; f51_sh u; } > tools/u.sh
    f51_sh odd > tools/odd.sh
    { printf 'cat data/direct.txt\n'; f51_sh a; } > tools/a.sh
    printf 'cat data/direct.txt\nsleep 3\n' > tools/r.sh
    printf 'cat data/direct.txt\n' > tools/b.sh
    printf 'run/tools/a.sh\tdata/direct.txt\nrun/tools/r.sh\tdata/direct.txt\nrun/tools/b.sh\tdata/direct.txt\n' > scripts/check-push-ci.tsv
    printf 'jobs:\n  lint-and-readme:\n    runs-on: x\n  rest-tests:\n    runs-on: x\n' > .github/workflows/lint.yml
    sgit add -A && sgit commit -q -m U51
  ) > /dev/null 2>&1 || bad "F51 픽스처" "u51 커밋 실패"
  u51_at() {  # <base commands> <head commands>
    n51=$((n51 + 1))
    (
      cd "$W" || exit 1
      sgit checkout -q -b "b51-$n51" u51 && eval "$1" && sgit add -A && sgit commit -q --allow-empty -m "b51-$n51"
      sgit checkout -q -b "h51-$n51" u51 && eval "$2" && sgit add -A && sgit commit -q -m "h51-$n51"
    ) > /dev/null 2>&1
    fh_line "$(cd "$W" && git rev-parse "b51-$n51")"
    : > "$T/order.log"
  }
  r51() {
    cprun CC_PIPELINE_RUN_ID=t CC_PIPELINE_RUN_DIR="$T/run51" CC_PIPELINE_SEGMENT=S CHECK_PUSH_JOBS=2 CC_CHECK_PUSH_STOP_GRACE=2 \
      CC_TEST_TREE_SHARD="$T/bin/shard" CC_CHECK_PUSH_MAKE="$T/bin/rmake" CC_TEST_TREE_MAKE="$T/bin/make51" "$@"
  }
  # What a run left: its exit code, the stamp and the verdict file's 판정.
  e51() { printf '%s %s %s' "$rc" "$([ -f "$W/.git/cc-cmds-check-push/$(cur_tree)" ] && echo 도장 || echo 없음)" "$(sed -n 's/^판정=//p' "$f51" 2>/dev/null)"; }
  mkdir -p "$T/run51"
  printf '절\ts1\n' > "$T/sel47"

  # A serial step: the same failure passes and the bundle goes on.
  u51_at "echo x > data/lint-fail" "$Z51"
  out=$(r51 SKILLS_DIR=/nonexistent); rc=$?
  check "F51 베이스에도 있는 단계 실패: 통과, 도장, 무관통과" "$(e51)" "0 도장 무관통과"
  has "F51 단계 실패의 판정 줄" "$out" "check-push: 무관 판정 — lint: 무관 · 베이스 같은 실패 · 재실행 안 함 · CI 돈다"
  has "F51 통과 뒤 무관 실패 줄" "$out" "check-push: 무관 실패 — lint (base 에서도 같은 실패이고 PR 의 CI 가 다시 돌린다)"
  check "F51 도장의 무관실패·앞선실패" "$(cur_field 무관실패) $(cur_field 앞선실패) $(cur_field 합침)" "lint 없음 합침"
  has "F51 무관 단계 뒤에도 묶음이 이어진다" "$(tr '\n' ' ' < "$T/order.log")" "step:check-cheap "
  check "F51 판정 파일" "$(cat "$f51")" "커밋=$(cd "$W" && git rev-parse HEAD)
판정=무관통과
- 무관 판정 — lint: 무관 · 베이스 같은 실패 · 재실행 안 함 · CI 돈다"
  out=$(cvrun); rc=$?
  check "F51 verify 는 무관 실패가 있는 도장을 받는다" "$rc" "0"
  has "F51 verify 가 무관 실패 줄을 찍는다" "$out" "check-push: 무관 실패 — lint ("

  # A pass without a failure clears the verdict file, and the step sees neither
  # the caller's scan override nor the pipeline's variables.
  rm -f "$T/leak51"
  u51_at true "$Z51"
  out=$(r51 SKILLS_DIR=/nonexistent); rc=$?
  check "F51 실패 없는 통과는 판정 파일을 지운다" "$rc $([ -e "$f51" ] && echo 있음 || echo 없음)" "0 없음"
  hasnt "F51 실패가 없으면 판정하지 않는다" "$out" "무관 판정"
  check "F51 직렬 단계는 부른 쪽 변수를 물려받지 않는다" "$(cat "$T/leak51")" "leak:"

  # The failure is the head's own: the bundle ends there, and the items the
  # caller named run once before the run ends 1.
  u51_at true "echo x > data/lint-fail"
  out=$(r51 CHECK_PUSH_GOALS=g1); rc=$?
  check "F51 시험 트리에만 있는 단계 실패: 1, 도장 없음, 멈춤" "$(e51)" "1 없음 멈춤"
  has "F51 시험 트리에만 있는 실패의 판정 줄" "$out" "check-push: 무관 판정 — lint: 미확인 · 베이스 통과 · 재실행 실패 · CI 돈다"
  has "F51 멈춘 단계 뒤에 지명 목표는 돈다" "$out" "check-push: 끝 — 목표 g1 rc=0"
  hasnt "F51 멈춘 단계 뒤의 단계는 돌지 않는다" "$(tr '\n' ' ' < "$T/order.log")" "step:check-cheap"
  has "F51 멈춘 단계의 합친 트리 실패 줄" "$out" "단계=lint"
  check "F51 시도 기록의 실패항목" "$(check_push_field "$W/.git/cc-cmds-check-push-resume/$(cd "$W" && git rev-parse HEAD)" 실패항목)" "lint"

  # The same failure on both trees, where CI does not run the check.
  u51_at "echo x > data/lint-fail" "printf 'h3\n' > h.txt"
  out=$(r51); rc=$?
  check "F51 CI 가 돌리지 않는 변경: 1, 멈춤" "$(e51)" "1 없음 멈춤"
  has "F51 CI 가 돌리지 않는 변경의 판정 줄" "$out" "check-push: 무관 판정 — lint: 미확인 · 베이스 같은 실패 · 재실행 안 함 · CI 안 돈다 ("

  # check-cheap is judged by its failed commands.
  u51_at "echo x > data/u-fail" "$Z51"
  out=$(r51); rc=$?
  check "F51 check-cheap 의 REST 목표 명령: 통과" "$(e51) $(cur_field 무관실패)" "0 도장 무관통과 check-cheap"
  u51_at "echo x > data/gate-fail" "$Z51"
  out=$(r51); rc=$?
  check "F51 check-cheap 의 test-gate 명령: CI 가 고른 절이면 통과" "$(e51) $(cur_field 무관실패)" "0 도장 무관통과 check-cheap"
  printf '절\ts9\n' > "$T/sel47"
  u51_at "echo x > data/gate-fail" "$Z51"
  out=$(r51); rc=$?
  check "F51 check-cheap 의 test-gate 명령: CI 가 고르지 않은 절이면 1" "$(e51)" "1 없음 멈춤"
  has "F51 고르지 않은 절의 까닭" "$out" "CI 안 돈다 (gate-select 가 절 s1 를 고르지 않는다)"
  printf '절\ts1\n' > "$T/sel47"
  u51_at "echo x > data/odd-fail" "$Z51"
  out=$(r51); rc=$?
  check "F51 check-cheap 의 CI 가 모르는 명령: 1" "$(e51)" "1 없음 멈춤"
  has "F51 CI 가 모르는 명령의 까닭" "$out" "CI 안 돈다 (CI 가 같은 명령을 돌리는지 확인하지 못했다: bash tools/odd.sh x)"

  # A derived goal: the goals that waited run in another pool after the verdict.
  u51_at "echo x > data/a-fail" "$D51"
  out=$(r51); rc=$?
  check "F51 베이스에도 있는 유도 목표 실패: 통과" "$(e51) $(cur_field 무관실패)" "0 도장 무관통과 $A51"
  has "F51 유도 목표 실패의 판정 줄" "$out" "check-push: 무관 판정 — $A51: 무관 · 베이스 같은 실패 · 재실행 안 함 · CI 돈다"
  has "F51 판정 전에는 유도 목표를 새로 시작하지 않는다" "$out" "check-push: 멈춤 — 실패 확정 · 유도 목표의 새 잡을 시작하지 않고 도는 잡 1개는 끝까지 돌려 기록한다"
  has "F51 무관 판정 뒤 남은 유도 목표가 돈다" "$out" "check-push: 끝 — 목표 $B51 rc=0"
  # A failure judged 무관 leaves the record, the one an attempt before this
  # left included: the budget runs out on the goals after it, so the record
  # stays to be read.
  u51_at "echo x > data/lint-fail" "$D51"
  p="$W/.git/cc-cmds-check-push-resume/$(cd "$W" && git rev-parse HEAD)"
  mkdir -p "${p%/*}"
  printf 'v=1\ncommit=%s\nbase=%s\n처음=%s\n시도=1\n잘린목표=\n실패항목=lint,g9\n' \
    "${p##*/}" "$(cd "$W" && git rev-parse "b51-$n51")" "$(date +%s)" > "$p"
  printf '90\n' > "$T/slow-s1"
  out=$(r51 CHECK_PUSH_SECTIONS=s1 CHECK_PUSH_BUDGET_SECS=45); rc=$?
  rm -f "$T/slow-s1"
  has "F51 무관으로 본 단계 뒤에 예산이 끝난 실행의 판정 줄" "$out" "check-push: 무관 판정 — lint: 무관 ·"
  check "F51 무관으로 본 항목은 시도 기록에 남지 않는다" "$rc $(check_push_field "$p" 실패항목)" "5 g9"
  u51_at true "$D51; echo x > data/a-fail"
  out=$(r51); rc=$?
  check "F51 시험 트리에만 있는 유도 목표 실패: 1" "$(e51)" "1 없음 멈춤"
  has "F51 시험 트리에만 있는 유도 목표 실패의 판정 줄" "$out" "check-push: 무관 판정 — $A51: 미확인 · 베이스 통과 · 재실행 실패 · CI 돈다"
  has "F51 시작하지 않은 유도 목표가 끝나지 않은 항목" "$out" "check-push: 끝나지 않은 항목 — $B51"

  # What the caller named is never excused, and neither is a stale README.md.
  u51_at "echo x > data/a-fail" "$Z51"
  out=$(r51 CHECK_PUSH_GOALS="$A51"); rc=$?
  check "F51 지명한 목표의 실패: 1" "$(e51)" "1 없음 멈춤"
  has "F51 지명한 목표의 판정 줄" "$out" "check-push: 무관 판정 — $A51: 미확인 · 베이스 같은 실패 · 재실행 안 함 · CI 돈다"
  u51_at "echo x > rows.txt" "$Z51"
  out=$(r51 CHECK_PUSH_SECTIONS=s1); rc=$?
  check "F51 지명한 절의 실패: 1" "$(e51)" "1 없음 멈춤"
  has "F51 지명한 절의 판정 줄" "$out" "check-push: 무관 판정 — s1: 미확인 · 베이스 같은 실패 · 재실행 안 함 · CI 돈다"
  u51_at "echo x > data/stale" "$Z51"
  out=$(r51); rc=$?
  check "F51 README.md 신선도 실패: 1" "$(e51)" "1 없음 멈춤"
  has "F51 README.md 신선도의 판정 줄" "$out" "check-push: 무관 판정 — readme: 미확인 · 베이스 판정 못 함 · 재실행 안 함 · CI 돈다"

  # CHECK_PUSH_JOBS=1 judges nothing.
  u51_at "echo x > data/lint-fail" "$Z51"
  out=$(r51 CHECK_PUSH_JOBS=1); rc=$?
  check "F51 CHECK_PUSH_JOBS=1 은 판정하지 않는다" "$rc $(printf '%s\n' "$out" | grep -c '무관 판정')" "1 0"

  # A judge that dies excuses nothing. The copy of scripts/ carries a
  # test-tree.sh that is the library for check-push and fails as a command.
  mkdir -p "$T/cp51"
  for p in "$(dirname "$self")"/*; do [ ! -f "$p" ] || ln -s "$p" "$T/cp51/${p##*/}"; done
  rm -f "$T/cp51/test-tree.sh"
  printf 'if [ "${1:-}" = base-verdict ]; then echo boom >&2; exit 7; fi\n. "%s"\n' "$(dirname "$self")/test-tree.sh" > "$T/cp51/test-tree.sh"
  u51_at "echo x > data/lint-fail" "$Z51"
  out=$(self="$T/cp51/check-push.sh"; r51); rc=$?
  check "F51 판정 명령이 죽으면: 1" "$(e51)" "1 없음 멈춤"
  has "F51 판정 명령이 죽은 줄" "$out" "check-push: 무관 판정 실패 — 판정 명령이 종료 코드 7 로 끝났다"
  has "F51 판정 명령이 죽으면 미확인이다" "$out" "check-push: 무관 판정 — lint: 미확인 · 베이스 판정 못 함 · 재실행 안 함 · CI 돈다"

  # --- F52 실패의 원인: 부하와 코드 ----------------------------------------------------
  # The F51 fixture under a load double: 20 on 8 cores is saturated, 0.00 is not.
  # Goal g1 fails while $T/fail-g1 is there, on both runs of the tested tree.
  local cf52 rf52 sha52 now52 dead52 hot52='CC_CHECK_PUSH_LOAD_SAMPLE=20 8' no52='CC_CHECK_PUSH_REQUIRED_CONTEXTS=없음'
  c52() { (cd "$W" && env CC_PIPELINE_RUN_ID=t "$@" bash "$self" cause 2>&1); }
  at52() {
    sha52=$(cd "$W" && git rev-parse HEAD)
    cf52="$W/.git/cc-cmds-check-push-cause/$sha52"
    rf52="$W/.git/cc-cmds-check-push-resume/$sha52"
  }
  u51_at true "$Z51"
  at52
  : > "$T/fail-g1"
  out=$(r51 CHECK_PUSH_GOALS=g1 "$hot52" "$no52"); rc=$?
  check "F52 포화 중의 실패: 1" "$(e51)" "1 없음 멈춤"
  check "F52 통과하지 못한 실행은 원인 줄로 끝난다" "$(printf '%s\n' "$out" | tail -n 2 | sed 's/포화 샘플=.*/포화 샘플=/')" \
    "check-push: 원인 셈 — 커밋=$sha52 · 마지막=부하 · 코드=0/3 · 부하=1/5 · 포화 샘플=
check-push: 원인 — g1: 부하 · 실패한 실행과 실패한 재실행이 모두 포화 중이었다"
  hasnt "F52 원인이 부하면 원인 판정 명령을 권하지 않는다" "$out" "check-push: 원인 판정 ("
  check "F52 cause 는 같은 줄을 내고 0 으로 끝난다" "$(c52); $?" "$(printf '%s\n' "$out" | tail -n 2); 0"
  check "F52 부하 실패도 시도 기록에는 남는다" "$(check_push_field "$rf52" 실패항목)" "g1"
  has "F52 재실행의 실패 줄은 재실행 표지를 단다" "$(cut -f 1,4,7,8 "$cf52" | tr '\t' ' ')" "실패 g1 포화 재실행"
  check "F52 풀 밖 단계는 시작 직전에 잰다" "$([ "$(cut -f 1,4 "$cf52" | grep -c '시작$')" -ge 4 ] && echo 예)" "예"
  out=$(c52 CC_PIPELINE_RUN_ID=other)
  check "F52 다른 런의 시도는 세지 않는다" "$out" "check-push: 원인 셈 — 커밋=$sha52 · 마지막=없음 · 코드=0/3 · 부하=0/5 · 포화 샘플=0/0"
  # The base moved meanwhile: a failure of the load alone unpins nothing, and
  # the pass names it apart from the earlier failures.
  (cd "$W" && sgit checkout -q "b51-$n51" && sgit commit -q --allow-empty -m moved && git rev-parse HEAD > "$T/moved52" && sgit checkout -q "h51-$n51") > /dev/null 2>&1
  fh_line "$(cat "$T/moved52")"
  rm -f "$T/fail-g1"
  out=$(r51 CHECK_PUSH_GOALS=g1); rc=$?
  has "F52 부하 실패만 있으면 앞선 시도의 베이스를 잇는다" "$rc $out" "check-push: 이어감 — 시도 2"
  has "F52 부하 실패 뒤 통과 줄" "$out" "check-push: 부하 실패 뒤 통과 — g1"
  check "F52 도장의 부하실패·앞선실패" "$(cur_field 부하실패) $(cur_field 앞선실패)" "g1 없음"
  hasnt "F52 통과한 실행은 원인 셈을 내지 않는다" "$out" "원인 셈"
  has "F52 verify 도 부하 실패 뒤 통과를 말한다" "$(cvrun)" "check-push: 부하 실패 뒤 통과 — g1"
  has "F52 통과 뒤의 셈" "$(c52)" "마지막=통과 · 코드=0/3 · 부하=1/5"

  # The same item fails under load, then without it: 코드, and it stays an
  # earlier failure after a pass. An attempt that ended 1 is in no 코드 count.
  u51_at true "$Z51; echo 2 >> data/zz.txt"
  at52
  : > "$T/fail-g1"
  out=$(r51 CHECK_PUSH_GOALS=g1 CHECK_PUSH_JOBS=1 "$hot52" "$no52"); rc=$?
  has "F52 CHECK_PUSH_JOBS=1 의 목표 실패도 구간으로 판정한다" "$out" "check-push: 원인 — g1: 부하 · 실패한 실행이 포화 중이었다"
  out=$(r51 CHECK_PUSH_GOALS=g1); rc=$?
  has "F52 부하 없는 실패는 코드다" "$rc $out" "마지막=코드 · 코드=0/3 · 부하=1/5 · 포화 샘플=0/"
  has "F52 부하 없는 실패의 까닭" "$out" "check-push: 원인 — g1: 코드 · 실패한 실행 중 포화 샘플이 없다"
  has "F52 원인이 코드면 원인 판정 명령을 권한다" "$out" "check-push: 원인 판정 ("
  rm -f "$T/fail-g1"
  out=$(r51 CHECK_PUSH_GOALS=g1); rc=$?
  check "F52 코드 실패가 있던 항목은 앞선 실패다" "$rc $(cur_field 앞선실패) $(cur_field 부하실패)" "0 g1 "

  # A run that resumes the same commit under another run id: the 코드 failure
  # of the earlier run keeps the item an earlier failure, though every failure
  # of this run was 부하.
  u51_at true "$Z51; echo 3 >> data/zz.txt"
  at52
  : > "$T/fail-g1"
  out=$(r51 CHECK_PUSH_GOALS=g1); rc=$?
  out=$(r51 CHECK_PUSH_GOALS=g1 CC_PIPELINE_RUN_ID=t2 "$hot52" "$no52"); rc=$?
  has "F52 다음 런의 첫 실패는 부하다" "$out" "마지막=부하 · 코드=0/3 · 부하=1/5"
  rm -f "$T/fail-g1"
  out=$(r51 CHECK_PUSH_GOALS=g1 CC_PIPELINE_RUN_ID=t2); rc=$?
  check "F52 다른 런의 코드 실패가 있던 항목은 부하 뒤 통과여도 앞선 실패다" "$rc $(cur_field 앞선실패) $(cur_field 부하실패)" "0 g1 "
  # The same, when the earlier run's 코드 failure followed a 부하 one: a 부하
  # line covers the item, so 확정실패 does not name it, and only the 코드 line
  # of the other run id keeps it.
  u51_at true "$Z51; echo 5 >> data/zz.txt"
  at52
  : > "$T/fail-g1"
  out=$(r51 CHECK_PUSH_GOALS=g1 "$hot52" "$no52"); rc=$?
  out=$(r51 CHECK_PUSH_GOALS=g1); rc=$?
  out=$(r51 CHECK_PUSH_GOALS=g1 CC_PIPELINE_RUN_ID=t2 "$hot52" "$no52"); rc=$?
  check "F52 부하 줄이 있는 항목은 확정실패에 들지 않는다" "$(check_push_field "$rf52" 확정실패)" ""
  rm -f "$T/fail-g1"
  out=$(r51 CHECK_PUSH_GOALS=g1 CC_PIPELINE_RUN_ID=t2); rc=$?
  check "F52 부하 뒤 코드로 실패한 다른 런의 항목도 앞선 실패다" "$rc $(cur_field 앞선실패) $(cur_field 부하실패)" "0 g1 "
  # A failure of an attempt with no cause record carries no sign of load, so a
  # later 부하 failure of the same item does not excuse it.
  u51_at true "$Z51; echo 4 >> data/zz.txt"
  at52
  : > "$T/fail-g1"
  mkdir -p "$cf52"
  out=$(r51 CHECK_PUSH_GOALS=g1 "$hot52" "$no52"); rc=$?
  check "F52 원인 기록 없는 실패는 확정실패에 남는다" "$(check_push_field "$rf52" 확정실패)" "g1"
  rmdir "$cf52"
  out=$(r51 CHECK_PUSH_GOALS=g1 "$hot52" "$no52"); rc=$?
  rm -f "$T/fail-g1"
  out=$(r51 CHECK_PUSH_GOALS=g1); rc=$?
  check "F52 원인 기록 없는 실패가 있던 항목은 부하 뒤 통과여도 앞선 실패다" "$rc $(cur_field 앞선실패) $(cur_field 부하실패)" "0 g1 "
  # The same after a 부하 failure with a record: that 부하 line covers the item,
  # so only the attempt without a record puts it in 확정실패.
  u51_at true "$Z51; echo 6 >> data/zz.txt"
  at52
  : > "$T/fail-g1"
  out=$(r51 CHECK_PUSH_GOALS=g1 "$hot52" "$no52"); rc=$?
  mv "$cf52" "$cf52.keep"; mkdir -p "$cf52"
  out=$(r51 CHECK_PUSH_GOALS=g1); rc=$?
  rmdir "$cf52"; mv "$cf52.keep" "$cf52"
  out=$(r51 CHECK_PUSH_GOALS=g1 "$hot52" "$no52"); rc=$?
  rm -f "$T/fail-g1"
  out=$(r51 CHECK_PUSH_GOALS=g1); rc=$?
  check "F52 부하 뒤 원인 기록 없이 실패한 항목도 앞선 실패다" "$rc $(cur_field 앞선실패) $(cur_field 부하실패)" "0 g1 "

  # A run that ends before its attempt opens is not the attempt before it: cause
  # says 없음 and keeps the counts. Each case starts from the record the one
  # 부하 attempt left, so no case leans on another's 개시 line.
  u51_at true "$Z51; echo 7 >> data/zz.txt"
  at52
  rm -f "$W/.git/FETCH_HEAD"
  (cd "$W" && git remote set-url origin "$T/nowhere.git")
  out=$(r51 CHECK_PUSH_GOALS=g1); rc=$?
  check "F52 기록이 없으면 개시 줄이 기록을 만들지 않는다" "$rc $([ -e "$cf52" ] && echo 있음 || echo 없음)" "4 없음"
  (cd "$W" && git remote set-url origin "$T/origin.git")
  fh_line "$(cd "$W" && git rev-parse "b51-$n51")"
  : > "$T/fail-g1"
  out=$(r51 CHECK_PUSH_GOALS=g1 "$hot52" "$no52"); rc=$?
  has "F52 검사 전에 끝나는 실행의 앞 시도는 부하다" "$(c52)" "마지막=부하 · 코드=0/3 · 부하=1/5"
  cp "$cf52" "$T/keep52"
  rm -f "$W/.git/FETCH_HEAD"
  (cd "$W" && git remote set-url origin "$T/nowhere.git")
  out=$(r51 CHECK_PUSH_GOALS=g1 "$hot52" "$no52"); rc=$?
  (cd "$W" && git remote set-url origin "$T/origin.git")
  check "F52 베이스를 받지 못한 실행 뒤의 cause 는 앞 시도의 부하를 답하지 않는다" "$rc $(c52)" \
    "4 check-push: 원인 셈 — 커밋=$sha52 · 마지막=없음 · 코드=0/3 · 부하=1/5 · 포화 샘플=0/0"
  has "F52 다른 런의 개시 줄은 이 런의 마지막 시도를 지우지 않는다" \
    "$(cp "$T/keep52" "$cf52"; printf '개시\tother\t1\n' >> "$cf52"; c52)" "마지막=부하 · 코드=0/3 · 부하=1/5"
  cp "$T/keep52" "$cf52"
  fh_line "$(cd "$W" && git rev-parse "b51-$n51")"
  out=$(r51 CHECK_PUSH_GOALS=g1 "$hot52" "$no52" TMPDIR="$T/none52"); rc=$?
  has "F52 복제하지 못한 실행 뒤의 cause 도 없음이다" "$rc $(c52)" "1 check-push: 원인 셈 — 커밋=$sha52 · 마지막=없음 · 코드=0/3 · 부하=1/5"
  cp "$T/keep52" "$cf52"
  out=$(r51 CHECK_PUSH_GOALS=g1 CHECK_PUSH_JOBS=0); rc=$?
  has "F52 거부된 호출 뒤의 cause 도 없음이다" "$rc $(c52)" "2 check-push: 원인 셈 — 커밋=$sha52 · 마지막=없음 · 코드=0/3 · 부하=1/5"
  out=$(r51 CHECK_PUSH_GOALS=g1 "$hot52" "$no52"); rc=$?
  has "F52 그다음 시도는 다시 마지막이 된다" "$rc $out" "마지막=부하 · 코드=0/3 · 부하=2/5"
  rm -f "$T/fail-g1" "$T/keep52"

  # A lint failure is 코드 under any load; items and a run without a run id
  # leave no record.
  u51_at true "echo x > data/lint-fail"
  at52
  out=$(cd "$W" && env CC_PIPELINE_RUN_ID=t CHECK_PUSH_REUSE=1 CC_CHECK_PUSH_MAKE="$T/bin/rmake" CC_TEST_TREE_MAKE="$T/bin/make51" "$hot52" "$no52" bash "$self" items 2>&1)
  cprun CC_CHECK_PUSH_MAKE="$T/bin/rmake" CC_TEST_TREE_MAKE="$T/bin/make51" > /dev/null
  check "F52 items 와 대화형 실행은 원인 기록을 쓰지 않는다" "$([ -e "$cf52" ] && echo 있음 || echo 없음)" "없음"
  out=$(r51 "$hot52" "$no52"); rc=$?
  has "F52 lint 실패는 포화여도 코드다" "$out" "check-push: 원인 — lint: 코드 · 이 단계의 실패는 부하로 보지 않는다"

  # Settling what left no 끝 line, on records written by hand. rec52 starts one
  # attempt <id> <start epoch> <pid>; the sample lines follow.
  at52
  now52=$(date +%s)
  sh -c 'exit 0' & dead52=$!
  wait "$dead52"
  rec52() { printf '시도\t%s\tt\t%s\t%s\n' "$1" "$2" "$3" >> "$cf52"; }
  s52() { printf '샘플\t%s\t%s\t%s\t1\t%s\t%s\n' "$1" "$2" "$3" "$4" "${5:-본실행}" >> "$cf52"; }
  x52() { printf '실패\t%s\t%s\t%s\t%s\t1\t%s\t%s\n' "$1" "$2" "$3" "$4" "$5" "${6:-본실행}" >> "$cf52"; }
  rm -f "$cf52" "$rf52"
  rec52 1-1 "$now52" "$dead52"
  s52 1-1 10 진행 포화; s52 1-1 20 진행 자리부족; s52 1-1 30 진행 비포화; s52 1-1 40 진행 비포화; s52 1-1 50 진행 비포화 베이스
  check "F52 절반이 포화·자리부족인 잘린 시도는 부하다" "$(c52)" "check-push: 원인 셈 — 커밋=$sha52 · 마지막=부하 · 코드=0/3 · 부하=1/5 · 포화 샘플=1/4
check-push: 원인 — 미완: 부하 · 끝나지 않았다 — 진행 샘플 4개 중 포화·자리부족 2개"
  c52 > /dev/null
  check "F52 정산은 한 번만 적는다" "$(grep -c '^끝' "$cf52") $(grep '^끝' "$cf52" | cut -f 4)" "1 잘림"
  rec52 2-2 "$now52" "$dead52"
  s52 2-2 10 진행 포화; s52 2-2 20 진행 비포화; s52 2-2 30 진행 미상
  has "F52 절반이 안 되면 코드이고 코드 셈에 든다" "$(c52)" "마지막=코드 · 코드=1/3 · 부하=1/5 · 포화 샘플=1/3"
  rec52 3-3 "$now52" "$dead52"
  s52 3-3 10 시작 비포화; s52 3-3 20 시작 포화
  has "F52 진행 샘플이 없으면 마지막 시작 샘플이 정한다" "$(c52)" "마지막=부하 · 코드=1/3 · 부하=2/5 · 포화 샘플=0/0"
  rec52 4-4 "$now52" "$dead52"
  has "F52 샘플이 하나도 없으면 코드다" "$(c52)" "마지막=코드 · 코드=2/3 · 부하=2/5"
  rec52 5-5 "$now52" "$$"
  has "F52 살아 있는 시도는 정산하지 않는다" "$(c52)" "마지막=도는 중 · 코드=2/3 · 부하=2/5"
  rm -f "$cf52"
  rec52 6-6 "$((now52 - 7201))" "$$"
  has "F52 7200초가 넘은 시도는 pid 가 살아 있어도 정산한다" "$(c52)" "마지막=코드 · 코드=1/3"

  # One settled attempt for each row of the table: the sample just before the
  # job, a 진행 inside it, a cold second run, a hot base that says nothing.
  rm -f "$cf52"
  rec52 7-7 "$now52" "$dead52"
  s52 7-7 10 시작 포화; x52 7-7 12 g1 11 비포화
  s52 7-7 20 시작 비포화; s52 7-7 25 진행 포화; s52 7-7 30 진행 비포화; x52 7-7 31 g2 21 비포화
  s52 7-7 40 시작 포화; s52 7-7 41 진행 비포화; s52 7-7 41 시작 포화 베이스; x52 7-7 43 g3 42 비포화; x52 7-7 43 g3 42 포화 베이스
  s52 7-7 50 진행 자리부족; x52 7-7 52 g4 51 포화; s52 7-7 60 진행 비포화 재실행; x52 7-7 62 g4 61 비포화 재실행
  check "F52 항목의 원인은 그 잡의 구간이 정한다" "$(c52 | sed 1d)" "check-push: 원인 — g1: 부하 · 실패한 실행이 포화 중이었다
check-push: 원인 — g2: 부하 · 실패한 실행이 포화 중이었다
check-push: 원인 — g3: 코드 · 실패한 실행 중 포화 샘플이 없다
check-push: 원인 — g4: 코드 · 재실행도 실패했고 재실행 중 포화 샘플이 없다"
  # An item the resume record no longer names was 무관, so it does not count.
  rm -f "$cf52"
  check_push_resume_write "$rf52" "$sha52" "$sha52" "$now52" 1 "" g1
  rec52 8-8 "$now52" "$dead52"
  x52 8-8 12 g1 11 포화; x52 8-8 12 g2 11 비포화
  check "F52 정산은 무관으로 본 항목을 세지 않는다" "$(c52 | sed 1d)" "check-push: 원인 — g1: 부하 · 실패한 실행이 포화 중이었다"
  rec52 9-9 "$now52" "$dead52"
  out=$(c52 CC_PIPELINE_RUN_ID=)
  check "F52 런 id 가 없으면 기록을 읽지도 정산하지도 않는다" "$out $(grep -c '^끝' "$cf52")" \
    "check-push: 원인 셈 — 커밋=$sha52 · 마지막=없음 · 코드=0/3 · 부하=0/5 · 포화 샘플=0/0 1"
  rm -f "$cf52" "$rf52"
  (cd "$W" && sgit checkout -q h) > /dev/null 2>&1

  # --- (5) a commit that changes the tree has no stamp ------------------------------
  (cd "$W" && printf 'two\n' > h.txt && sgit commit -q -am second)
  out=$(cvrun); rc=$?
  check "(5) 트리를 바꾼 새 커밋은 verify 실패" "$rc" "1"

  # --- F52 자리 고르기 ------------------------------------------------------------------
  # Doubles: a remote runner that ends with the code in its file, and a queue
  # engine that records its arguments and runs what follows `--`.
  printf '#!/usr/bin/env bash\nprintf "remote\\n" >> "%s/route.log"\nexit "$(cat "%s/remote-rc")"\n' "$T" "$T" > "$T/bin/remote"
  printf '#!/usr/bin/env bash\nprintf "hostq %%s\\n" "$*" >> "%s/route.log"\nwhile [ "$#" -gt 0 ] && [ "$1" != "--" ]; do shift; done\nshift\nexec "$@"\n' "$T" > "$T/bin/hostq"
  chmod +x "$T/bin/remote" "$T/bin/hostq"
  r52() { : > "$T/route.log"; : > "$T/order.log"; (cd "$W" && env CC_CHECK_PUSH_REMOTE_CMD="$T/bin/remote" CC_CHECK_PUSH_HOSTQ="$T/bin/hostq" "$@" bash "$self" run 2>&1); }
  printf '0\n' > "$T/remote-rc"
  out=$(r52); rc=$?
  check "F52 CC_CHECK_PUSH_ROUTE 없이는 원격도 큐도 부르지 않는다" "$rc $(wc -l < "$T/route.log" | tr -d ' ') $(grep -c '^bundle:' "$T/order.log")" "0 0 3"
  out=$(r52 CC_CHECK_PUSH_ROUTE=1); rc=$?
  check "F52 원격이 0 으로 끝나면 여기서는 검사하지 않고 0" "$rc $(cat "$T/route.log") $(grep -c '^bundle:' "$T/order.log")" "0 remote 0"
  printf '1\n' > "$T/remote-rc"
  out=$(r52 CC_CHECK_PUSH_ROUTE=1); rc=$?
  check "F52 원격의 실패는 그 종료 코드로 끝난다" "$rc $(grep -c '^hostq' "$T/route.log") $(grep -c '^bundle:' "$T/order.log")" "1 0 0"
  printf '75\n' > "$T/remote-rc"
  out=$(r52 CC_CHECK_PUSH_ROUTE=1); rc=$?
  check "F52 원격이 75 면 큐를 지나 여기서 한 번 돈다" "$rc $(tr '\n' '|' < "$T/route.log") $(grep -c '^bundle:' "$T/order.log")" "0 remote|hostq run --kind 대화형 --weight 4 -- bash $self run| 3"
  # An unattended run takes the runner and the engine from their default places,
  # so its doubles stand there, beside a copy of scripts/.
  mkdir -p "$T/cp52/scripts" "$T/cp52/plugins/cc-cmds/hostq"
  for p in "$(dirname "$self")"/*; do [ ! -f "$p" ] || ln -s "$p" "$T/cp52/scripts/${p##*/}"; done
  rm -f "$T/cp52/scripts/check-push-remote.sh"
  cp "$T/bin/remote" "$T/cp52/scripts/check-push-remote.sh"
  cp "$T/bin/hostq" "$T/cp52/plugins/cc-cmds/hostq/hostq.sh"
  printf '#!/usr/bin/env bash\nprintf "env-double\\n" >> "%s/route.log"\nexit 0\n' "$T" > "$T/bin/env-double"
  u52() { : > "$T/route.log"; : > "$T/order.log"; (cd "$W" && env CC_CHECK_PUSH_ROUTE=1 CC_PIPELINE_RUN_ID=t CHECK_PUSH_BASE=HEAD CHECK_PUSH_JOBS=2 "$@" bash "$T/cp52/scripts/check-push.sh" run 2>&1); }
  w52="remote|hostq run --kind 무인 --weight 2 -- bash $T/cp52/scripts/check-push.sh run|"
  out=$(u52); rc=$?
  check "F52 무인 런은 무인 표로, 무게는 CHECK_PUSH_JOBS 로 선다" "$(tr '\n' '|' < "$T/route.log")" "$w52"
  hasnt "F52 대역 변수가 없으면 무시 줄이 없다" "$out" "무인 런은 대역 변수"
  out=$(u52 CC_CHECK_PUSH_REMOTE_CMD="$T/bin/env-double" CC_CHECK_PUSH_HOSTQ="$T/bin/env-double"); rc=$?
  check "F52 무인 런은 환경 변수의 대역을 부르지 않는다" "$(tr '\n' '|' < "$T/route.log")" "$w52"
  check "F52 무인 런이 대역 변수를 무시한 줄은 하나다" "$(printf '%s\n' "$out" | grep -c -x 'check-push: 무인 런은 대역 변수 CC_CHECK_PUSH_REMOTE_CMD,CC_CHECK_PUSH_HOSTQ 를 무시하고 실제 경로를 쓴다')" "1"
  out=$(r52 CC_CHECK_PUSH_ROUTE=1 CC_CHECK_PUSH_REMOTE_CMD="$T/bin/none" CC_CHECK_PUSH_HOSTQ="$T/bin/none"); rc=$?
  check "F52 원격 실행기도 큐 엔진도 없으면 바로 돈다" "$rc $(wc -l < "$T/route.log" | tr -d ' ') $(grep -c '^bundle:' "$T/order.log")" "0 0 3"

  # --- F56 원격이 받은 실행의 macOS 몫 ------------------------------------------------------
  # The head names data/mac/, which the notify-macos row of s47 matches, and has
  # the sections s1 and s3; s3 says whether the three variables reached it. The
  # base b56 moved on from s47, so the tested tree is a merge and not the head's.
  local res56="$T/res56" b56 h56 t56 m56t run56="$T/run56" rf56 cf56
  local S56="printf '#!/usr/bin/env bash\n# --- section: s1 | group: g | covers: x | anchors: y ---\n# --- section: s3 | group: g | covers: x | anchors: y ---\n' > scripts/test-gate.sh; printf 'env | grep -c CC_CHECK_PUSH_MAC_ > $T/leak56; [ ! -e data/s3-bad.txt ] && [ ! -e $T/fail-s3 ]\n' > sections/s3.sh"
  local M56="$S56; mkdir -p data/mac; printf 'm\n' > data/mac/m.txt"
  printf '#!/usr/bin/env bash\nprintf "hostq %%s\\n" "$*" >> "%s/route.log"\nexit 0\n' "$T" > "$T/bin/hostq-rec"
  chmod +x "$T/bin/hostq-rec"
  # <verb> <env...>: the verb with section s1 and the recording engine.
  m56() {
    local verb="$1"
    shift
    : > "$T/route.log"; : > "$T/order.log"; rm -f "$T/sel47-parents"
    (cd "$W" && env CC_CHECK_PUSH_MAC_SECTIONS=s1 CC_CHECK_PUSH_MAC_RESULT="$res56" CC_CHECK_PUSH_MAC_COMMIT="$(git rev-parse HEAD)" \
      CC_CHECK_PUSH_HOSTQ="$T/bin/hostq-rec" "$@" bash "$self" "$verb" 2>&1)
  }
  g56() { sed -n "s/^$1=//p" "$res56" 2>/dev/null; }
  lanes56() { grep '^gate:--sections' "$T/order.log" | grep -v -e '--cut-digest' | sort -u | tr '\n' '|'; }
  CTX56=CC_CHECK_PUSH_REQUIRED_CONTEXTS=notify-macos-required
  rm -f "$res56" "$T/leak56"
  printf 's1, s3\n' > "$T/darwin"
  b47_at b56 "printf 'b\n' > data/b56.txt" "$M56"
  b56=$(cd "$W" && git rev-parse b56)
  h56=$(cd "$W" && git rev-parse HEAD)
  t56=$(cd "$W" && git rev-parse 'HEAD^{tree}')
  m56t=$(cd "$W" && git merge-tree --write-tree "$b56" "$h56")

  for v in CC_PIPELINE_RUN_ID=t CC_PIPELINE_RUN_ID=; do
    rm -f "$res56"
    out=$(m56 mac "$v" "$CTX56"); rc=$?
    check "F56 네 조건이 모두 맞으면 CI 몫이고 아무것도 돌지 않는다 ($v)" \
      "$rc $(g56 몫) $(g56 절) $(g56 실패절) $(g56 베이스) $(g56 트리) $(g56 합침) $(g56 대역 | tr ',' '\n' | grep -c REQUIRED_CONTEXTS) $(wc -l < "$T/route.log" | tr -d ' ') $(lanes56)" \
      "0 CI s1  $b56 $m56t 합침 1 0 "
    has "F56 CI 몫 줄 ($v)" "$out" "check-push: CI 몫(macOS) — s1 (notify-macos-required 필수"
    check "F56 gate-select 를 부르지 않는다 ($v)" "$([ -e "$T/sel47-parents" ] && echo 부름 || echo 안부름)" "안부름"
  done
  # Each condition that is not so, or cannot be read, sends the sections here.
  here56() {  # <name> <reason> <env...>
    local name="$1" why="$2"
    shift 2
    rm -f "$res56"
    out=$(m56 mac "$@"); rc=$?
    check "F56 $name: 이 호스트에서 돈다" "$rc $(g56 몫) $(g56 트리) $(grep -c '^hostq run ' "$T/route.log")" "0 로컬  1"
    has "F56 $name: 사유" "$(g56 사유)" "$why"
  }
  here56 "필수 체크가 아님" "notify-macos-required 가 필수 체크가 아니다" CC_CHECK_PUSH_REQUIRED_CONTEXTS=gate-required,lint-required
  here56 "필수 체크를 못 읽음" "필수 체크를 읽지 못했다" CC_CHECK_PUSH_REQUIRED_CONTEXTS=판정불가
  here56 "필수 체크 조회 실패" "필수 체크를 읽지 못했다"
  : > "$T/darwin-fail"
  here56 "macOS 절 목록을 못 읽음" "print-darwin-gate-sections 를 읽지 못했다" "$CTX56"
  rm -f "$T/darwin-fail"
  here56 "목록에 없는 절" "macOS 절 목록에 절 s9 가 없다" "$CTX56" CC_CHECK_PUSH_MAC_SECTIONS=s1,s9
  rm -f "$W/.git/FETCH_HEAD"
  (cd "$W" && sgit config remote.origin.url "$T/no-origin.git")
  here56 "베이스를 못 얻음" "베이스를 얻지 못했다" "$CTX56"
  out=$(m56 mac-run CC_PIPELINE_RUN_ID=t); rc=$?
  check "F56 mac-run: 무인인데 베이스를 못 얻으면 4" "$rc $(lanes56)" "4 "
  (cd "$W" && sgit config remote.origin.url "$T/origin.git")
  out=$(m56 mac "$CTX56"); rc=$?
  has "F56 FETCH_HEAD 가 없으면 한 번 다시 받는다" "$out" "베이스를 쓸 수 없어 macOS 몫 판정에 앞서 다시 받는다"
  hasnt "F56 다시 받은 베이스로 판정이 이어진다" "$(g56 사유)" "베이스를 얻지 못했다"
  s47_at "$S56; $Z47"
  here56 "경로에 걸리지 않음" "notify-macos 워크플로의 경로에 걸리지 않는다" "$CTX56"
  s47_at "$M56; printf 'exit 2\n' > scripts/ci-paths.sh"
  here56 "경로 판정 실패" "notify-macos 워크플로의 경로를 판정하지 못했다" "$CTX56"
  b47_at b56-conflict "mkdir -p data/mac && printf 'other\n' > data/mac/m.txt" "$M56"
  here56 "베이스와 충돌" "합침이 충돌해" "$CTX56"

  # What the engine is called with: the smaller of the jobs, held to 2 to 4, and
  # the sections.
  q56() { out=$(m56 mac "$@"); sed 's/ -- .*//' "$T/route.log"; }
  check "F56 큐: 절 하나는 무게 1" "$(q56)" "hostq run --kind 대화형 --weight 1"
  check "F56 큐: 절 셋, 동시 실행 기본" "$(q56 CC_CHECK_PUSH_MAC_SECTIONS=s1,s3,s4)" "hostq run --kind 대화형 --weight 3"
  check "F56 큐: 절 셋, 동시 실행 1 은 2 로 돈다" "$(q56 CC_CHECK_PUSH_MAC_SECTIONS=s1,s3,s4 CHECK_PUSH_JOBS=1)" "hostq run --kind 대화형 --weight 2"
  check "F56 큐: 절 다섯, 동시 실행 9 는 4 로 돈다" "$(q56 CC_CHECK_PUSH_MAC_SECTIONS=s1,s3,s4,s5,s6 CHECK_PUSH_JOBS=9)" "hostq run --kind 대화형 --weight 4"
  has "F56 큐가 부르는 명령" "$(cat "$T/route.log")" " -- bash $self mac-run"
  : > "$T/route.log"
  out=$(cd "$W" && env CC_PIPELINE_RUN_ID=t CC_CHECK_PUSH_MAC_SECTIONS=s1 CC_CHECK_PUSH_MAC_RESULT="$res56" CC_CHECK_PUSH_MAC_COMMIT=HEAD CC_CHECK_PUSH_HOSTQ="$T/bin/env-double" bash "$T/cp52/scripts/check-push.sh" mac 2>&1)
  check "F56 무인 런은 엔진 대역을 무시하고 무인 표로 선다" "$(cat "$T/route.log")" "hostq run --kind 무인 --weight 1 -- bash $T/cp52/scripts/check-push.sh mac-run"

  # mac-run by itself, and through mac.
  (cd "$W" && sgit checkout -q "$h56") > /dev/null 2>&1
  fh_line "$b56"
  rm -f "$res56"
  out=$(m56 mac CC_CHECK_PUSH_HOSTQ="$T/bin/none"); rc=$?
  check "F56 엔진이 없으면 바로 돌고, 대화형은 HEAD 의 트리다" \
    "$rc $(g56 몫) $(g56 절) $(g56 실패절) $(g56 베이스) $(g56 트리) $(g56 합침) $(lanes56)$(grep -c '^bundle:' "$T/order.log")" \
    "0 로컬 s1  없음 $t56 안함 gate:--sections s1|0"
  has "F56 mac 이 적은 사유가 남는다" "$(g56 사유)" "필수 체크를 읽지 못했다"
  rm -f "$res56"
  out=$(m56 mac CC_CHECK_PUSH_HOSTQ="$T/bin/hostq" CC_CHECK_PUSH_MAC_SECTIONS=s3); rc=$?
  check "F56 큐를 지나 돌고, 세 변수가 절에 새지 않는다" "$rc $(g56 절) $(grep -c '^hostq' "$T/route.log") $(cat "$T/leak56" 2>/dev/null)" "0 s3 1 0"
  rm -f "$res56"
  out=$(m56 mac-run CC_PIPELINE_RUN_ID=t); rc=$?
  check "F56 mac-run: 무인은 베이스와 합친 트리다" "$rc $(g56 실패절) $(g56 베이스) $(g56 트리) $(g56 합침)" "0  $b56 $m56t 합침"
  rm -f "$res56"
  out=$(m56 mac-run CHECK_PUSH_REUSE=1) && out=$(m56 mac-run CHECK_PUSH_REUSE=1); rc=$?
  check "F56 mac-run: 기록된 통과를 다시 쓴다" "$rc $(g56 트리) $(lanes56)" "0 $t56 "
  rm -f "$res56"
  printf '30\n' > "$T/slow-s1"
  out=$(m56 mac-run CHECK_PUSH_BUDGET_SECS=2 CC_CHECK_PUSH_STOP_GRACE=1); rc=$?
  rm -f "$T/slow-s1"
  check "F56 mac-run: 예산이 다하면 5 이고 결과를 적지 않는다" "$rc $([ -e "$res56" ] && echo 있음 || echo 없음)" "5 없음"
  has "F56 mac-run: 미완 줄" "$out" "check-push: 판정 — 미완(시간 예산 2초) · 끝난 항목 없음 · 남은 항목 s1"
  s47_at "$M56; printf 'x\n' > data/s3-bad.txt"
  : > "$T/gate-rerun-line"
  out=$(m56 mac-run CC_CHECK_PUSH_MAC_SECTIONS=s1,s3); rc=$?
  rm -f "$T/gate-rerun-line"
  check "F56 mac-run: 실패한 절의 이름을 적고 1" "$rc $(g56 실패절) $(g56 트리)" "1 s3 $(cd "$W" && git rev-parse 'HEAD^{tree}')"
  check "F56 도장은 어느 동사도 찍지 않는다" "$([ -e "$W/.git/cc-cmds-check-push/$(cur_tree)" ] && echo 있음 || echo 없음)" "없음"

  # mac-failed writes the records a failure on this host leaves.
  h56=$(cd "$W" && git rev-parse HEAD)
  rf56="$W/.git/cc-cmds-check-push-resume/$h56"
  cf56="$W/.git/cc-cmds-check-push-cause/$h56"
  mkdir -p "$run56/push-check"
  printf '커밋=%s\n판정=무관통과\n- 무관 판정 — g1: 무관\n' "$h56" > "$run56/push-check/S.md"
  out=$(m56 mac-failed CC_PIPELINE_RUN_ID=t CC_PIPELINE_RUN_DIR="$run56" CC_PIPELINE_SEGMENT=S); rc=$?
  check "F56 mac-failed: 1 이고 시도 기록에 확정실패로 남는다" "$rc $(sed -n -e 's/^실패항목=//p' -e 's/^확정실패=//p' "$rf56" 2>/dev/null | tr '\n' ' ')" "1 s3 s3 "
  check "F56 mac-failed: 원인은 코드다" "$(grep -c "$(printf '\ts3\t코드\t맥몫에서 실패했다')" "$cf56" 2>/dev/null)" "1"
  check "F56 mac-failed: 판정 파일은 멈춤이 되고 무관 판정 줄을 지킨다" "$(tr '\n' '|' < "$run56/push-check/S.md")" "커밋=$h56|판정=멈춤|- 무관 판정 — g1: 무관|"
  check "F56 mac-failed: 원인 셈 줄이 마지막에 나온다" "$(printf '%s\n' "$out" | tail -n 1)" "check-push: 원인 — s3: 코드 · 맥몫에서 실패했다"
  rm -f "$rf56" "$cf56"
  printf '몫=로컬\n실패절=\n' > "$res56"
  out=$(m56 mac-failed CC_PIPELINE_RUN_ID=t); rc=$?
  check "F56 mac-failed: 실패한 절의 이름이 없으면 아무것도 적지 않는다" "$rc $([ -e "$rf56" ] || [ -e "$cf56" ] && echo 적음 || echo 없음)" "1 없음"
  for v in mac mac-run mac-failed mac-cut; do
    out=$(m56 "$v" CC_CHECK_PUSH_MAC_SECTIONS=); rc=$?
    n=$(m56 "$v" CC_CHECK_PUSH_MAC_RESULT= > /dev/null; echo $?)
    n="$n $(m56 "$v" CC_CHECK_PUSH_MAC_COMMIT= > /dev/null; echo $?) $(m56 "$v" CC_CHECK_PUSH_MAC_COMMIT=0000000000000000000000000000000000000000 > /dev/null; echo $?)"
    check "F56 $v: 세 변수 가운데 하나라도 없거나 없는 커밋이면 2" "$rc $n" "2 2 2 2"
  done

  # The head moved on after the commit the parts are for: every verb keeps to
  # the commit it was given.
  s47_at "$M56"
  h56=$(cd "$W" && git rev-parse HEAD)
  t56=$(cd "$W" && git rev-parse 'HEAD^{tree}')
  m56t=$(cd "$W" && git merge-tree --write-tree "$s47" "$h56")
  (cd "$W" && printf 'moved\n' > data/moved.txt && sgit add -A && sgit commit -q -m moved) > /dev/null 2>&1
  out=$(m56 mac "$CTX56" CC_CHECK_PUSH_MAC_COMMIT="$h56"); rc=$?
  check "F56 HEAD 가 옮겨 가도 mac 은 받은 커밋을 판정하고 결과에 적는다" "$rc $(g56 몫) $(g56 트리) $(g56 커밋)" "0 CI $m56t $h56"
  rm -f "$res56"
  out=$(m56 mac CC_CHECK_PUSH_MAC_COMMIT="$h56" CC_CHECK_PUSH_HOSTQ="$T/bin/none"); rc=$?
  check "F56 HEAD 가 옮겨 가도 mac 이 부른 mac-run 은 받은 커밋의 트리를 시험한다" "$rc $(g56 트리) $(g56 커밋)" "0 $t56 $h56"
  rf56="$W/.git/cc-cmds-check-push-resume/$h56"
  cf56="$W/.git/cc-cmds-check-push-cause/$h56"
  printf '몫=로컬\n실패절=s1\n커밋=%s\n' "$h56" > "$res56"
  out=$(m56 mac-failed CC_PIPELINE_RUN_ID=t CC_CHECK_PUSH_MAC_COMMIT="$h56"); rc=$?
  check "F56 HEAD 가 옮겨 가도 mac-failed 는 받은 커밋의 기록에 적는다" \
    "$rc $(sed -n 's/^실패항목=//p' "$rf56" 2>/dev/null) $(grep -c '^끝' "$cf56" 2>/dev/null) $([ -e "$W/.git/cc-cmds-check-push-cause/$(cd "$W" && git rev-parse HEAD)" ] && echo 옮긴쪽 || echo 없음)" "1 s1 1 없음"
  rm -f "$rf56" "$cf56"
  (cd "$W" && sgit checkout -q "$h56") > /dev/null 2>&1

  # Section s3 fails while s1 still runs, and TERM cuts the part there: the
  # result already names s3, and mac-failed records it by the load it failed
  # under. The part waits for s1 far longer than this waits for the name.
  local p56 n56 seen56 last56="s/^.* · \(마지막=.*\) · 포화 샘플=.*$/\1/p"
  cutfail56() {  # <load sample>
    rm -f "$res56" "$res56.cause" "$rf56" "$cf56" "$T/slowpid-s1"
    : > "$T/gate-rerun-line"; : > "$T/fail-s3"
    printf '90\n' > "$T/slow-s1"
    (cd "$W" && exec env CC_CHECK_PUSH_MAC_SECTIONS=s1,s3 CC_CHECK_PUSH_MAC_RESULT="$res56" CC_CHECK_PUSH_MAC_COMMIT="$h56" CC_PIPELINE_RUN_ID=t \
      CHECK_PUSH_REUSE=0 CC_TEST_TREE_SHARD="$T/bin/shard" CC_CHECK_PUSH_STOP_GRACE=1 CC_CHECK_PUSH_LOAD_SAMPLE="$1" bash "$self" mac-run > "$T/mac56.out" 2>&1) &
    p56=$!
    n56=0
    while [ "$n56" -lt 45 ]; do
      [ -n "$(g56 실패절)" ] && [ -f "$T/slowpid-s1" ] && grep -q '^실패' "$res56.cause" 2>/dev/null && break
      sleep 1
      n56=$((n56 + 1))
    done
    seen56="$(g56 실패절) $(pid_alive "$T/slowpid-s1" && echo 도는중)"
    kill -TERM "$p56" 2>/dev/null
    wait "$p56"; rc=$?
    rm -f "$T/slow-s1" "$T/gate-rerun-line" "$T/fail-s3"
  }
  # <env...>: mac-failed on what is there, then the two failure fields and the count.
  failed56() {
    local r
    m56 mac-failed CC_PIPELINE_RUN_ID=t CC_CHECK_PUSH_MAC_SECTIONS=s1,s3 "$@" > /dev/null; r=$?
    printf '%s 실패항목=%s 확정실패=%s %s' "$r" "$(check_push_field "$rf56" 실패항목)" "$(check_push_field "$rf56" 확정실패)" \
      "$(cd "$W" && env CC_PIPELINE_RUN_ID=t bash "$self" cause | sed -n "$last56")"
  }
  for v in "0.1 8:s3:마지막=코드 · 코드=0/3 · 부하=0/5" "20 8::마지막=부하 · 코드=0/3 · 부하=1/5"; do
    cutfail56 "${v%%:*}"
    n="${v#*:}"
    check "F56 다른 절이 도는 동안 끊긴 mac-run: 난 실패의 이름이 이미 있고 남는다 (${v%%:*})" "$rc $seen56 $(g56 실패절)" "143 s3 도는중 s3"
    check "F56 끊긴 mac-run 뒤 mac-failed: 실패한 때의 부하로 원인을 적는다 (${v%%:*})" "$(failed56)" "1 실패항목=s3 확정실패=${n%%:*} ${n#*:}"
  done
  cp "$rf56" "$T/rf56.load"; cp "$cf56" "$T/cf56.load"
  # The remote part of the same run failed on code: the macOS part's load does
  # not have the last word. Without word that the remote part ended, the same
  # attempt is an earlier command's and is left alone.
  for v in "1: 마지막=코드 · 코드=0/3 · 부하=0/5 s3:부하 g1:코드 " ": 마지막=부하 · 코드=0/3 · 부하=1/5 s3:부하 "; do
    rm -f "$rf56"
    printf '시도\t1-1\tt\t1\t1\n항목\t1-1\tg1\t코드\tx\n끝\t1-1\t2\t1\t코드\tx\n' > "$cf56"
    out=$(failed56 CC_CHECK_PUSH_MAC_REMOTE="${v%%:*}")
    check "F56 mac-failed: 앞에 코드로 끝난 시도가 있고 원격 몫의 끝은 ${v%%:*}" \
      "${out#* 확정실패=} $(awk -F '\t' '$1 == "항목" && $2 != "1-1" { printf "%s:%s ", $3, $4 }' "$cf56")" "${v#*:}"
  done
  # The commit passes afterwards: here the pass names the section, and the run
  # that was told it is kept back does not count it, while one that was not does.
  cp "$T/rf56.load" "$rf56"; cp "$T/cf56.load" "$cf56"
  out=$(m56 mac-run CC_PIPELINE_RUN_ID=t CHECK_PUSH_REUSE=0 CC_CHECK_PUSH_MAC_SECTIONS=s1,s3); rc=$?
  check "F56 mac-run: 부하로만 실패했던 절이 통과하면 부하실패로 적는다" "$rc $(g56 실패절) $(g56 부하실패)" "0  s3"
  for v in s3: :s3; do
    cp "$T/rf56.load" "$rf56"; cp "$T/cf56.load" "$cf56"
    out=$(cprun CC_PIPELINE_RUN_ID=t CHECK_PUSH_SECTIONS=s1 CC_CHECK_PUSH_KEPT_SECTIONS="${v%:*}"); rc=$?
    n="${v#*:}"
    check "F56 run: 부하로 실패했고 여기서 돌지 않은 절 — 남겨 둔 절 ${v%:*}${n:+없음}, 앞선실패 ${n:-없음}" \
      "$rc $(cur_field 앞선실패) $(cur_field 부하실패) $(printf '%s\n' "$out" | grep -c '앞선 실패 — ')" "0 ${n:-없음}  $([ -n "$n" ] && echo 1 || echo 0)"
  done
  rm -f "$rf56" "$cf56" "$res56" "$res56.cause"

  # mac-cut puts the end of an unfinished part after the remote run's pass.
  local pass56
  pass56=$(printf '시도\t1-1\tt\t1\t1\n끝\t1-1\t2\t0\t통과\t검사를 통과했다')
  # <verb's leftovers>: the count line of the commit after mac-cut, shortened.
  cut56() {
    mkdir -p "${cf56%/*}"
    printf '%s\n' "$pass56" > "$cf56"
    m56 mac-cut CC_PIPELINE_RUN_ID=t "$@" > /dev/null
    (cd "$W" && env CC_PIPELINE_RUN_ID=t bash "$self" cause) | sed -n 's/^.* · \(마지막=.*\) · 포화 샘플=.*$/\1/p'
  }
  for v in "0.1 8:코드=1/3 · 부하=0/5:코드" "20 8:코드=0/3 · 부하=1/5:부하"; do
    rm -f "$res56" "$res56.cause"
    printf '30\n' > "$T/slow-s1"
    out=$(m56 mac-run CC_PIPELINE_RUN_ID=t CHECK_PUSH_BUDGET_SECS=2 CC_CHECK_PUSH_STOP_GRACE=1 CC_CHECK_PUSH_LOAD_SAMPLE="${v%%:*}"); rc=$?
    rm -f "$T/slow-s1"
    n="${v#*:}"
    check "F56 예산이 다한 mac-run 뒤 mac-cut: 원인 셈이 그 시도를 센다 (${v##*:})" "$rc $(cut56)" "5 마지막=${v##*:} · ${n%:*}"
  done
  hasnt "F56 mac-run 은 원인 셈을 말하지 않는다" "$out" "원인 셈"
  # An attempt with no end line, whose pid still runs, is ended at once.
  printf '개시\tt\t5\n시도\t%s-%s\tt\t%s\t%s\n' "$(date +%s)" "$$" "$(date +%s)" "$$" > "$res56.cause"
  check "F56 mac-cut: 끝 줄이 없는 시도는 도는 중이어도 잘린 것으로 센다" "$(cut56) $(grep -c '^끝.*잘림' "$cf56")" "마지막=코드 · 코드=1/3 · 부하=0/5 1"
  printf '개시\tt\t5\n' > "$res56.cause"
  check "F56 mac-cut: 시도를 열기 전에 끝난 mac-run 은 세지 않고 마지막=없음 이다" "$(cut56)" "마지막=없음 · 코드=0/3 · 부하=0/5"
  rm -f "$res56.cause"
  check "F56 mac-cut: mac-run 에 닿지 못한 몫도 센다" "$(cut56 CC_CHECK_PUSH_LOAD_SAMPLE='0.1 8')" "마지막=코드 · 코드=1/3 · 부하=0/5"
  check "F56 mac-cut: 큐에서 기다리다 끊겼고 호스트가 포화면 부하다" "$(cut56 CC_CHECK_PUSH_LOAD_SAMPLE='20 8')" "마지막=부하 · 코드=0/3 · 부하=1/5"
  printf '%s\n' "$pass56" > "$res56.cause"
  check "F56 mac-cut: 통과로 끝났는데 결과가 없는 몫도 센다" "$(cut56 CC_CHECK_PUSH_LOAD_SAMPLE='0.1 8')" "마지막=코드 · 코드=1/3 · 부하=0/5"
  rm -f "$cf56"
  out=$(m56 mac-cut); rc=$?
  check "F56 mac-cut: 대화형은 아무것도 적지 않는다" "$rc $([ -e "$cf56" ] && echo 있음 || echo 없음)" "0 없음"
  rm -f "$T/darwin" "$res56" "$res56.cause"
  (cd "$W" && sgit checkout -q h) > /dev/null 2>&1

  # --- F54 스팟 인스턴스의 run, request, accept --------------------------------------------
  # Branch u54 has the sections s1, s2 and zz and the goals a.sh to e.sh and
  # m.sh; zz and m.sh are what only a macOS host runs in full. h54 changes what
  # d.sh, e.sh and m.sh read, and only d.sh's direct target, so the other two
  # are left to CI. b54 moved on from u54, so the tested tree is a merge. An
  # item fails where its flag file is and the tree is h54's: on the base it passes.
  local R54="$T/r54" I54="$T/i54" G54="$T/good54" B54="$T/bad54" id54=0123456789abcdef0123456789abcdef
  local b54 h54 t54 st54 rs54 none54 v54 want54 p54 i54n leak54 lf54 a inst54="" conf54="$T/xdg54/cc-cmds/spot-repos.conf" f54="$T/run54/push-check/S.md"
  local A54=run/tools/a.sh D54=run/tools/d.sh E54=run/tools/e.sh M54=run/tools/m.sh sp54=.cc-check-push-spot
  # The make double, with a goal list that takes a while, a clone whose pool
  # directory cannot be made and a goal a.sh that fails on h54's tree.
  sed "s|@T@|$T|g" > "$T/bin/make54" <<'EOF'
#!/usr/bin/env bash
if [ "$*" = "-s --no-print-directory print-rest-goals" ]; then
  [ ! -f "@T@/pool-file" ] || : > ../pool
  if [ -f "@T@/wait54" ]; then : > "@T@/waiting54"; sleep 2; fi
fi
"@T@/bin/make" "$@" || exit
case "$*" in
  -n*) ;;
  *run/tools/a.sh) [ ! -f "@T@/af54" ] || ! grep -q head data/in.txt || exit 1 ;;
esac
EOF
  chmod +x "$T/bin/make54"
  mkdir -p "$T/run-run/tools" "$T/run54" "${conf54%/*}"
  leak54="env | grep -cE '^(CC_SPOT_|CC_HOSTQ_PART_OF=|CC_CHECK_PUSH_SPOT=)' >> '$T/leak54'"
  (
    cd "$W" || exit 1
    sgit checkout -q -b u54 "$sa"
    mkdir -p tools data .github/workflows
    printf '#!/usr/bin/env bash\n# --- section: s1 | group: g | covers: x | anchors: y ---\n# --- section: s2 | group: g | covers: x | anchors: y ---\n# --- section: zz | group: g | covers: x | anchors: y ---\n' > scripts/test-gate.sh
    for s in s1 s2 zz; do printf '%s\n[ ! -f "%s/sf-%s" ] || ! grep -q head data/in.txt\n' "$leak54" "$T" "$s" > "sections/$s.sh"; done
    printf '%s\n' "$A54" run/tools/b.sh "$D54" "$E54" "$M54" > goals.txt
    printf 'true\n' > tools/a.sh
    printf 'true\n' > tools/b.sh
    printf 'cat data/in.txt data/direct.txt\n' > tools/d.sh
    printf 'cat data/in.txt\n' > tools/e.sh
    printf 'cat data/in.txt\n' > tools/m.sh
    printf 'in\n' > data/in.txt
    printf 'd\n' > data/direct.txt
    printf '%s\tdata/direct.txt\n' "$D54" > scripts/check-push-ci.tsv
    printf 'jobs:\n  rest-tests:\n    runs-on: x\n' > .github/workflows/lint.yml
    cp "$(dirname "$self")/ci-paths.sh" scripts/ci-paths.sh
    printf '경로\tlint\tdata/**\n경로\tlint\ttools/**\n경로\tnotify-macos\tdata/**\n' > scripts/ci-paths.tsv
    sgit add -A && sgit commit -q -m U54
    sgit checkout -q -b b54 && printf 'b\n' > data/base.txt && sgit add -A && sgit commit -q -m B54
    sgit checkout -q -b n54 u54 && printf 'n\n' > data/none.txt && sgit add -A && sgit commit -q -m N54
    sgit checkout -q -b g54 u54 && mkdir -p plugins/cc-cmds/orchestrator \
      && printf 'g\n' > plugins/cc-cmds/orchestrator/gate.sh && sgit add -A && sgit commit -q -m G54
    sgit checkout -q -b h54 u54 && printf 'head\n' > data/in.txt && printf 'd2\n' > data/direct.txt && sgit commit -q -am H54
  ) > /dev/null 2>&1 || bad "F54 픽스처" "커밋 실패"
  printf 'tools/m.sh\n' > "$T/narrow"
  b54=$(cd "$W" && git rev-parse b54)
  h54=$(cd "$W" && git rev-parse h54)
  t54=$(cur_tree)
  st54="$W/.git/cc-cmds-check-push/$t54"
  rs54="$W/.git/cc-cmds-check-push-resume/$h54"
  fh_line "$b54"
  v54=(CC_TEST_TREE_SHARD="$T/bin/shard" CC_TEST_TREE_MAKE="$T/bin/make54" CC_CHECK_PUSH_STOP_GRACE=2)
  # The request file as the front end leaves it for the command $@.
  front54() {
    rm -rf "$R54"
    mkdir -p "$R54/request" "$R54/result"
    {
      printf 'v=1\nid=%s\nrepo=acme/widget\ncreated=1\ncommit=%s\ntree=%s\nbase=없음\nbase_branch=없음\nimage=linux-1\nprepare=없음\nbudget_secs=없음\nundecided_exit=없음\nmac_share=없음\nartifact=out/x.txt\n' \
        "$id54" "$(cd "$W" && git rev-parse HEAD)" "$(cur_tree)"
      printf 'env=KEEP=1\nenv=CHECK_PUSH_JOBS=9\nenv=CC_PIPELINE_SEGMENT=zz\nenv=CC_CHECK_PUSH_MAKE=x\n'
      [ "$#" = 0 ] || printf 'arg=%s\n' "$@"
    } > "$R54/request/request"
    cp "$R54/request/request" "$R54/front"
  }
  # request on the file there now: <environment words> [the command's words].
  rq54() {
    local e="$1"
    shift
    # shellcheck disable=SC2086
    (cd "$W" && env "${v54[@]}" XDG_CONFIG_HOME="$T/xdg54" CC_SPOT_REQUEST="$R54/request" $e bash "$self" request ${1+"$@"} 2>&1)
  }
  q54() { local e="$1"; shift; front54 "$@"; rq54 "$e" "$@"; }
  qf54() { check_push_field "$R54/request/request" "$1"; }
  # What the request says apart from the command's own words and form.
  body54() { grep -vE '^(arg|hook\.form|undecided_exit)=' "$R54/request/request"; }
  same54() { if cmp -s "$R54/front" "$R54/request/request"; then echo 그대로; else echo 바뀜; fi; }

  # request: what it writes, and the three places a value can stand in.
  mkdir -p "${st54%/*}"
  : > "$st54"
  out=$(q54 "" CHECK_PUSH_SECTIONS=s1,s2,zz make check-push CHECK_PUSH_GOALS="$A54"); rc=$?
  check "F54 request 가 채운 요청" "$rc $(cat "$R54/request/request")" "0 v=1
id=$id54
repo=acme/widget
created=1
commit=$h54
tree=$t54
base=$b54
base_branch=master
image=linux-1
prepare=없음
budget_secs=4800
undecided_exit=5,4
mac_share=있음
artifact=out/x.txt
artifact=$sp54/stamp
artifact=$sp54/report
env=KEEP=1
env=CC_PIPELINE_RUN_ID=$id54
env=CC_CHECK_PUSH_SPOT=1
env=CHECK_PUSH_SECTIONS=s1,s2,zz
env=CHECK_PUSH_GOALS=$A54
env=CHECK_PUSH_REUSE=0
env=CHECK_PUSH_BUDGET_SECS=4500
arg=CHECK_PUSH_SECTIONS=s1,s2,zz
arg=make
arg=check-push
arg=CHECK_PUSH_GOALS=$A54
hook.sections=s1,s2,zz
hook.goals=$A54
hook.jobs=4
hook.reuse=0
hook.budget=4500
hook.form=make
end=v1"
  has "F54 보낸다는 줄이 유도 목표와 macOS 항목을 말한다" "$out" "유도목표=$D54,$E54,$M54 macOS 항목=zz,$M54"
  check "F54 요청을 채우면 그 트리의 예전 도장을 지운다" "$([ -e "$st54" ] && echo 있음 || echo 없음)" "없음"
  want54=$(body54)
  out=$(q54 "CHECK_PUSH_SECTIONS=s1,s2,zz CHECK_PUSH_GOALS=$A54" bash scripts/check-push.sh run); rc=$?
  check "F54 환경 변수로 준 값도 같은 요청이다" "$rc $(body54)" "0 $want54"
  check "F54 bash 꼴은 2 도 미결로 적는다" "$(qf54 undecided_exit) $(qf54 hook.form)" "5,4,2 bash"
  out=$(q54 "" CHECK_PUSH_SECTIONS=s1,s2,zz CHECK_PUSH_GOALS="$A54" make check-push); rc=$?
  check "F54 맨 앞 변수로 준 값도 같은 요청이다" "$rc $(body54)" "0 $want54"
  printf '[other/x]\nenv = CHECK_PUSH_*\n[acme/widget]\nenabled = 1\nenv = CHECK_PUSH_*\n' > "$conf54"
  front54 CHECK_PUSH_SECTIONS=s1,s2,zz make check-push CHECK_PUSH_GOALS="$A54"
  out=$(rq54 ""); rc=$?
  check "F54 인자 없이 불려도 arg 줄에서 같은 요청을 만든다" "$rc $(body54)" "0 $want54"
  : > "$st54"
  printf '[other/x]\nenv = CHECK_PUSH_*\n[acme/widget]\nenv = CHECK_PUSH_S*\nenv = CHECK_PUSH_GOALS\n' > "$conf54"
  front54 make check-push
  out=$(rq54 ""); rc=$?
  check "F54 등록의 env 가 이름을 다 덮지 않으면 인자 없이는 2" "$rc $(same54)" "2 그대로"
  has "F54 그때 등록에 있어야 할 줄을 말한다" "$out" "env = CHECK_PUSH_*"
  rm -f "$conf54"
  out=$(rq54 ""); rc=$?
  check "F54 등록을 읽지 못해도 2" "$rc $(same54)" "2 그대로"
  out=$(q54 "CHECK_PUSH_JOBS=1 CHECK_PUSH_FAIL_FAST=0 CHECK_PUSH_REUSE=1 CC_PIPELINE_RUN_ID=t" CHECK_PUSH_JOBS=2 CHECK_PUSH_FAIL_FAST=1 make check-push CHECK_PUSH_JOBS=3 CHECK_PUSH_BASE_BRANCH=master CHECK_PUSH_SATURATION_PERMILLE=900); rc=$?
  check "F54 make 명령줄이 맨 앞 변수를, 그것이 환경 변수를 이긴다" "$rc $(qf54 hook.jobs) $(sed -n 's/^env=//p' "$R54/request/request" | tr '\n' ' ')" \
    "0 3 KEEP=1 CC_PIPELINE_RUN_ID=t CC_CHECK_PUSH_SPOT=1 CHECK_PUSH_BASE_BRANCH=master CHECK_PUSH_JOBS=3 CHECK_PUSH_REUSE=1 CHECK_PUSH_BUDGET_SECS=4500 CHECK_PUSH_FAIL_FAST=1 CHECK_PUSH_SATURATION_PERMILLE=900 "
  # The front end leaves out a leading assignment it may not send; the command
  # it passes on still has it.
  front54 make check-push
  out=$(rq54 "" CHECK_PUSH_JOBS=3 make check-push); rc=$?
  check "F54 앞단이 뺀 맨 앞 변수는 인자에서 읽는다" "$rc $(qf54 hook.jobs)" "0 3"
  front54 make check-push
  : > "$st54"
  for a in "make check-push CHECK_PUSH_JOBS=3" "make check-items" "CHECK_PUSH_JOBS=3 make"; do
    # shellcheck disable=SC2086
    out=$(rq54 "" $a); rc=$?
    check "F54 arg 줄과 다른 인자(「${a}」)는 2" "$rc $(same54)" "2 그대로"
  done
  for a in "make check-push CHECK_PUSH_NOPE=1" "CHECK_PUSH_NOPE=1 make check-push" "make check-items" "make check-push lint" "make -j4 check-push" \
    "make check-push -k" "make check-push CHECK_PUSH_JOBS:=2" "make check-push CHECK_PUSH_JOBS+=2" "make check-push CHECK_PUSH_JOBS?=2" \
    "make check-push FOO=1" 'make check-push CHECK_PUSH_GOALS=$(X)' "make check-push CHECK_PUSH_JOBS=0" "make check-push CHECK_PUSH_BUDGET_SECS=x" \
    "make check-push CHECK_PUSH_SECTIONS=nope" "make check-push CHECK_PUSH_BASE=HEAD" "CHECK_PUSH_BASE=HEAD make check-push" \
    "bash scripts/check-push.sh run x" "bash scripts/check-push.sh items" "bash -x scripts/check-push.sh run" "make"; do
    # shellcheck disable=SC2086
    out=$(q54 "" $a); rc=$?
    check "F54 보내지 않는 명령(「${a}」)은 2" "$rc $(same54) $([ -e "$st54" ] && echo 도장)" "2 그대로 도장"
  done
  out=$(q54 "CHECK_PUSH_BASE=HEAD" make check-push); rc=$?
  check "F54 환경 변수의 CHECK_PUSH_BASE 도 2" "$rc $(same54)" "2 그대로"
  cp -p "$W/.git/FETCH_HEAD" "$T/fh54"
  touch -t 202001010000 "$W/.git/FETCH_HEAD"
  out=$(q54 "" make check-push); rc=$?
  check "F54 오래된 FETCH_HEAD 는 다시 받지 않고 4" "$rc $(same54) $(find "$W/.git/FETCH_HEAD" -mmin +10 | wc -l | tr -d ' ')" "4 그대로 1"
  check "F54 보내지 않으면 도장을 지우지 않는다" "$([ -e "$st54" ] && echo 있음 || echo 없음)" "있음"
  rm -f "$st54"
  fh_line "$b54"
  for a in 100:100 4500:4500 0:4500 9999:4500; do
    out=$(q54 "" make check-push CHECK_PUSH_BUDGET_SECS="${a%:*}"); rc=$?
    check "F54 시간 예산 ${a%:*} 은 ${a#*:} 으로 간다" "$rc $(qf54 hook.budget) $(sed -n 's/^env=CHECK_PUSH_BUDGET_SECS=//p' "$R54/request/request") $(qf54 budget_secs)" "0 ${a#*:} ${a#*:} 4800"
  done
  (cd "$W" && sgit checkout -q g54) > /dev/null 2>&1
  out=$(q54 "" make check-push); rc=$?
  check "F54 gate.sh 를 바꾼 커밋에 절이 없으면 2" "$rc $(same54)" "2 그대로"
  (cd "$W" && sgit checkout -q n54) > /dev/null 2>&1
  out=$(q54 "" make check-push CHECK_PUSH_SECTIONS=zz CHECK_PUSH_GOALS="$M54"); rc=$?
  check "F54 macOS 항목만 있으면 3" "$rc $(same54)" "3 그대로"
  : > "$T/darwin-fail"
  out=$(q54 "" make check-push CHECK_PUSH_SECTIONS=s1); rc=$?
  rm -f "$T/darwin-fail"
  check "F54 macOS 절 목록을 읽지 못하면 2" "$rc $(same54)" "2 그대로"
  out=$(q54 "" make check-push CHECK_PUSH_SECTIONS=s1); rc=$?
  check "F54 macOS 항목이 없으면 mac_share=없음" "$rc $(qf54 mac_share)" "0 없음"
  (cd "$W" && sgit checkout -q h54) > /dev/null 2>&1

  # Waits up to 60 seconds for file $1.
  w54() { local k=0; while [ ! -s "$1" ] && [ ! -e "$1.any" ] && [ "$k" -lt 300 ]; do [ ! -e "$1" ] || [ "${2:-}" != 빈 ] || return 0; sleep 0.2; k=$((k + 1)); done; }
  left54() { find "$T/tmp" -maxdepth 1 \( -name 'cc-test-tree.*' -o -name 'cc-check-push.*' \) | wc -l | tr -d ' '; }
  : > "$T/wait54"
  front54 make check-push
  (cd "$W" && exec env "${v54[@]}" CC_SPOT_REQUEST="$R54/request" bash "$self" request make check-push) > /dev/null 2>&1 &
  p54=$!
  w54 "$T/waiting54" 빈
  kill -TERM "$p54"
  wait "$p54"; rc=$?
  rm -f "$T/wait54" "$T/waiting54"
  check "F54 TERM 으로 끊긴 request 는 143 이고 요청도 임시 디렉터리도 그대로다" "$rc $(same54) $(left54)" "143 그대로 0"

  # The instance: a clone of its own that runs the request's variables.
  n54() {
    rm -rf "$I54"
    sgit clone -q "$W" "$I54" > /dev/null 2>&1
    (cd "$I54" && git remote set-url origin "$T/origin.git")
    printf '%s\t\tbranch '"'"'master'"'"' of %s\n' "$b54" "$T/origin.git" > "$I54/.git/FETCH_HEAD"
  }
  # It takes the place of its shell, so a signal sent to it reaches the run.
  i54() {
    local ln e=()
    while IFS= read -r ln; do case "$ln" in env=*) e[${#e[@]}]="${ln#env=}" ;; esac; done < "$R54/request/request"
    : > "$T/order.log"
    cd "$I54" && exec env "${v54[@]}" "${e[@]}" "$@" bash "${inst54:-$self}" run 2>&1
  }
  rep54() { sed -n 's/^종료코드=//p; s/^실패항목=//p' "$I54/$sp54/report" 2>/dev/null | tr '\n' '|'; [ -e "$I54/$sp54/report" ] || printf '보고 없음'; [ ! -e "$I54/$sp54/stamp" ] || printf ' 도장'; }
  ist54() { check_push_field "$I54/$sp54/stamp" "$1"; }
  # Writes the result record of exit code $1 over the files in place.
  seal54() {
    printf 'v=1\nid=%s\nrequest_sha256=%s\ncommit=%s\ntree=%s\nimage=linux-1 sha256:01\nmachine=Linux x86_64\ntools=bash=5.2\ntools=git=2.43\nstarted=1\nended=2\nexit=%s\noutput_sha256=0\nend=v1\n' \
      "$id54" "$(check_push_sha256 "$R54/request/request")" "$h54" "$t54" "$1" > "$R54/result/result"
  }
  # Collects what the instance left. Its stamp names no doubles, as a real one.
  got54() {
    rm -rf "$R54/result"
    mkdir -p "$R54/result/artifact"
    cp -R "$I54/$sp54" "$R54/result/artifact/$sp54"
    if [ -f "$I54/$sp54/stamp" ]; then sed 's/^대역=.*$/대역=없음/; s/^무관실패=.*$/무관실패=lint/' "$I54/$sp54/stamp" > "$R54/result/artifact/$sp54/stamp"; fi
    seal54 "$1"
  }
  out=$(q54 "" CHECK_PUSH_SECTIONS=s1,s2,zz make check-push CHECK_PUSH_GOALS="$A54"); rc=$?
  n54
  mkdir -p "$I54/$sp54"
  : > "$I54/$sp54/old"
  : > "$T/route.log"
  : > "$T/leak54"
  inst54="$T/cp52/scripts/check-push.sh"
  out=$(i54 CC_CHECK_PUSH_ROUTE=1 CHECK_PUSH_BUDGET_SECS=0 CC_CHECK_PUSH_LOAD_SAMPLE="20 8" CC_PIPELINE_RUN_DIR="$T/run54i" CC_PIPELINE_SEGMENT=S); rc=$?
  inst54=""
  check "F54 인스턴스의 run: 통과, 보고와 도장, 예전 파일은 지운다" "$rc $(rep54) $([ -e "$I54/$sp54/old" ] && echo 남음)" "0 0|| 도장 "
  check "F54 인스턴스는 CC_CHECK_PUSH_ROUTE=1 이어도 원격도 큐도 부르지 않는다" "$(wc -l < "$T/route.log" | tr -d ' ')" "0"
  has "F54 인스턴스는 시간 예산을 끌 수 없다" "$(ist54 시간예산)" "4500"
  check "F54 인스턴스는 포화를 재지 않고 모든 절을 돌린다" "$(ist54 포화) $(ist54 CI몫절) $(ist54 sections) $(grep -cE '^gate:--sections (s1|s2|zz)$' "$T/order.log")" "판정불가 없음 s1,s2,zz 3"
  check "F54 인스턴스의 도장: 장소, 유도 목표, CI 에 맡긴 목표" "$(ist54 장소) $(ist54 유도목표) $(ist54 goals) $(ist54 CI몫)" "맥 $D54,$E54,$M54 $A54,$D54 $E54,$M54"
  got54 0
  cp -R "$R54" "$G54"

  # Failures of the instance, by name.
  : > "$T/sf-zz"
  : > "$T/af54"
  n54
  out=$(i54 CC_PIPELINE_RUN_DIR="$T/run54f" CC_PIPELINE_SEGMENT=S); rc=$?
  check "F54 인스턴스의 절·목표 실패는 보고에 이름이 있다" "$rc $(rep54)" "1 1|zz,$A54|"
  got54 1
  cp -R "$R54" "$B54"
  n54
  out=$(i54 CHECK_PUSH_JOBS=1 CHECK_PUSH_BUDGET_SECS=9999); rc=$?
  # One test-gate call runs the whole list, so the list is what failed.
  check "F54 동시 실행 수 1 의 절 실패 이름은 돌린 절 전부다" "$rc $(rep54)" "1 1|s1,s2,zz|"
  rm -f "$T/sf-zz" "$T/af54"
  n54
  out=$(i54 CC_CHECK_PUSH_MAKE="$T/bin/bundle-bad"); rc=$?
  check "F54 인스턴스의 단계 실패 이름" "$rc $(rep54)" "1 1|lint|"
  got54 1
  cp -R "$R54" "$T/step54"
  n54
  out=$(i54 TMPDIR="$T/none54"); rc=$?
  check "F54 임시 복제에 실패하면 종료코드=1 과 빈 실패항목" "$rc $(rep54)" "1 1||"
  : > "$I54/.git/cc-cmds-check-push"
  out=$(i54); rc=$?
  check "F54 도장을 쓰지 못하면 종료코드=1 과 빈 실패항목" "$rc $(rep54)" "1 1||"
  n54
  : > "$T/pool-file"
  out=$(i54); rc=$?
  rm -f "$T/pool-file"
  check "F54 작업 풀 디렉터리를 만들지 못하면 도장 없이 빈 실패항목" "$rc $(rep54)" "1 1||"
  out=$(i54 CHECK_PUSH_JOBS=0); rc=$?
  check "F54 일찍 거절한 실행도 보고를 남긴다" "$rc $(rep54)" "2 2||"
  printf 'echo "$$" > "%s/pid54"\nexec sleep 60\n' "$T" > "$T/run-$A54"
  rm -f "$T/pid54"
  i54 > /dev/null 2>&1 &
  p54=$!
  w54 "$T/pid54"
  kill -TERM "$p54"
  wait "$p54"; rc=$?
  check "F54 신호로 끊긴 인스턴스는 보고를 남기지 않는다" "$rc $(rep54)" "143 보고 없음"
  rm -f "$T/run-$A54" "$T/pid54"

  # accept, on copies of the good result with one thing changed. It takes the
  # place of its shell too.
  a54() {
    : > "$T/order.log"
    cd "$W" && exec env "${v54[@]}" CC_PIPELINE_RUN_ID=t CC_PIPELINE_RUN_DIR="$T/run54" CC_PIPELINE_SEGMENT=S \
      CC_SPOT_REQUEST="$R54/request" CC_SPOT_RESULT="$R54/result" CC_HOSTQ_PART_OF=x CC_CHECK_PUSH_SPOT=1 "$@" bash "$self" accept 2>&1
  }
  lf54="$W/.git/cc-cmds-last-failed.tsv"
  # The stamp, the records of failures and the verdict file, as one word each.
  marks54() {
    if [ -e "$st54" ]; then printf '도장 '; else printf '없음 '; fi
    cat "$lf54" "$rs54" "$W/.git/cc-cmds-check-push-cause/$h54" "$f54" 2>/dev/null | cksum
  }
  ed54() { sed "$2" "$R54/$1" > "$T/ed54" && mv -f "$T/ed54" "$R54/$1"; }
  use54() { rm -rf "$R54"; cp -R "$1" "$R54"; }
  # Expects 3, the item $2 and nothing recorded.
  no54() {
    out=$(a54); rc=$?
    case "$out" in *"받지 않는다 — $2"*) i54n=이름 ;; *) i54n="$out" ;; esac
    check "F54 accept — $1: 3, 항목 이름, 도장도 기록도 없다" "$rc $i54n $(marks54)" "3 이름 $none54"
  }
  m54() {  # <case> <item> <file> <sed script> [the request is sealed again]
    use54 "$G54"
    ed54 "$3" "$4"
    [ -z "${5:-}" ] || seal54 0
    no54 "$1" "$2"
  }
  rm -f "$st54" "$rs54" "$W/.git/cc-cmds-check-push-cause/$h54" "$f54"
  printf '%s\t절\ts2\n' "$(date +%s)" > "$lf54"
  none54=$(marks54)
  m54 "요청의 첫 줄" "요청 기록" request/request '1s/.*/v=2/'
  m54 "요청의 끝 줄" "요청 기록" request/request '/^end=/d'
  m54 "결과의 첫 줄" "결과 기록" result/result '1s/.*/v=2/'
  m54 "결과의 끝 줄" "결과 기록" result/result '/^end=/d'
  m54 "결과의 id" "id:" result/result 's/^id=.*/id=ff/'
  m54 "결과의 요청 해시" "request_sha256" result/result 's/^request_sha256=.*/request_sha256=00/'
  m54 "보낸 뒤 바뀐 요청" "request_sha256" request/request 's/^prepare=.*/prepare=x/'
  m54 "결과의 커밋" "commit:" result/result "s/^commit=.*/commit=$b54/"
  m54 "결과의 트리" "tree(결과)" result/result "s/^tree=.*/tree=$th/"
  m54 "요청의 트리" "tree(요청)" request/request "s/^tree=.*/tree=$th/" 다시
  m54 "요청의 동시 실행 수" "요청의 hook.jobs" request/request 's/^hook.jobs=.*/hook.jobs=x/' 다시
  m54 "요청의 예산" "요청의 hook.budget" request/request 's/^hook.budget=.*/hook.budget=/' 다시
  m54 "도장의 v" "도장의 v" "result/artifact/$sp54/stamp" 's/^v=.*/v=1/'
  m54 "도장의 커밋" "도장의 commit" "result/artifact/$sp54/stamp" "s/^commit=.*/commit=$b54/"
  m54 "합침" "합침" "result/artifact/$sp54/stamp" 's/^합침=.*/합침=충돌/'
  m54 "시험한 트리" "tested_tree" "result/artifact/$sp54/stamp" "s/^tested_tree=.*/tested_tree=$t54/"
  m54 "베이스" "base:" "result/artifact/$sp54/stamp" "s/^base=.*/base=$h54/"
  m54 "베이스 출처" "base출처" "result/artifact/$sp54/stamp" 's/^base출처=.*/base출처=지정/'
  m54 "돌지 않은 절" "sections" "result/artifact/$sp54/stamp" 's/^sections=.*/sections=s1,zz/'
  m54 "CI 에 맡긴 절" "CI몫절" "result/artifact/$sp54/stamp" 's/^CI몫절=.*/CI몫절=s1/'
  m54 "돌지 않은 지명 목표" "지명한 목표" "result/artifact/$sp54/stamp" "s|^goals=.*|goals=$D54|"
  m54 "CI 에 맡긴 지명 목표" "지명한 목표" "result/artifact/$sp54/stamp" "s|^CI몫=.*|CI몫=$A54,$E54,$M54|"
  m54 "다른 유도 목표" "유도목표" "result/artifact/$sp54/stamp" "s|^유도목표=.*|유도목표=$D54,$E54|"
  m54 "빠진 유도 목표" "유도 목표" "result/artifact/$sp54/stamp" "s|^goals=.*|goals=$A54|"
  m54 "대역" "대역" "result/artifact/$sp54/stamp" 's/^대역=.*/대역=CC_TEST_TREE_MAKE/'
  m54 "이미지" "image" result/result 's/^image=.*/image=/'
  m54 "기계" "machine" result/result 's/^machine=.*/machine=/'
  m54 "도구" "tools" result/result '/^tools=/d'
  m54 "맥에서 돌릴 항목이 없다는 요청" "mac_share" request/request 's/^mac_share=.*/mac_share=없음/' 다시
  use54 "$G54"
  rm -f "$R54/result/artifact/$sp54/stamp"
  no54 "도장이 없다" "인스턴스의 도장"
  for a in "0:없음" "0:1" "1:없음" "1:잘림" "1:0" "1:143" "1:빈" "2:없음" "2:잘림" "2:0" "2:143" "2:빈" "2:5" "2:4" "2:2"; do
    use54 "$B54"
    seal54 "${a%:*}"
    case "${a#*:}" in
      없음) rm -f "$R54/result/artifact/$sp54/report" ;;
      잘림) ed54 "result/artifact/$sp54/report" '/^end=v1$/d' ;;
      빈) ed54 "result/artifact/$sp54/report" 's/^실패항목=.*/실패항목=/' ;;
      *) ed54 "result/artifact/$sp54/report" "s/^종료코드=.*/종료코드=${a#*:}/" ;;
    esac
    no54 "종료 코드 ${a%:*} 에 보고 ${a#*:}" "보고의"
  done

  # A test failure on the instance: 1 for both forms, and the records a run on
  # this host would leave.
  local want54v="$T/run54f/push-check/S.md"
  use54 "$B54"
  out=$(a54); rc=$?
  has "F54 스팟의 실패는 1 이고 항목을 말한다" "$rc $out" "1 check-push: 스팟 실패 — 커밋 $h54 항목 zz,$A54."
  check "F54 스팟의 실패는 지난 실패와 시도 기록에 남고 도장은 없다" \
    "$(lf46n "$lf54")|$(check_push_field "$rs54" 실패항목)|$(check_push_field "$rs54" 확정실패)|$(check_push_field "$rs54" 시도)|$(check_push_field "$rs54" base)|$([ -e "$st54" ] && echo 있음)" \
    "절:s2 절:zz 목표:$A54 |zz,$A54|zz,$A54|1|$b54|"
  has "F54 스팟의 실패는 원인 기록에서 코드다" "$(cut -f 1,3-6 "$W/.git/cc-cmds-check-push-cause/$h54" 2>/dev/null | tr '\t' ' ')" "항목 zz 코드 스팟에서 실패했다"
  check "F54 실패의 판정 파일은 실패한 실행이 쓴 것과 같다" "$(cat "$f54")" "$(cat "$want54v")"
  # The next runs start with what failed there.
  printf '%s\t절\tzz\n%s\t목표\t%s\n' "$(date +%s)" "$(date +%s)" "$A54" > "$lf54"
  cp "$lf54" "$T/lf54"
  first54() { grep -E '^(gate:--sections (s1|s2|zz)$|make:--no-print-directory run/)' "$T/order.log" | head -n 2 | LC_ALL=C sort | tr '\n' '|'; }
  : > "$T/order.log"
  out=$(cprun "${v54[@]}" CC_PIPELINE_RUN_ID=t CHECK_PUSH_JOBS=2 CHECK_PUSH_SECTIONS=s1,s2,zz CHECK_PUSH_GOALS="$A54"); rc=$?
  check "F54 다음 무인 실행은 스팟에서 실패한 것부터 돈다" "$rc $(first54)" "0 gate:--sections zz|make:--no-print-directory $A54|"
  has "F54 그 실행은 시도 2 로 이어간다" "$out" "이어감 — 시도 2"
  check "F54 그 도장의 앞선실패" "$(cur_field 앞선실패)" "zz,$A54"
  cp "$T/lf54" "$lf54"
  : > "$T/order.log"
  out=$(cprun "${v54[@]}" CHECK_PUSH_JOBS=2 CHECK_PUSH_SECTIONS=s1,s2,zz CHECK_PUSH_GOALS="$A54"); rc=$?
  check "F54 다음 사람의 실행도 스팟에서 실패한 것부터 돈다" "$rc $(first54)" "0 gate:--sections zz|make:--no-print-directory $A54|"
  rm -f "$st54" "$rs54"
  printf '%s\t절\ts2\n' "$(date +%s)" > "$lf54"
  use54 "$T/step54"
  seal54 2
  out=$(a54); rc=$?
  check "F54 make 꼴(종료 코드 2)의 단계 실패: 1, 지난 실패는 그대로, 시도 기록에 단계 이름" "$rc $(lf46n "$lf54")|$(check_push_field "$rs54" 실패항목)" "1 절:s2 |lint"

  # The macOS part.
  : > "$T/leak54"
  use54 "$B54"
  out=$(a54); rc=$?
  use54 "$G54"
  (cd "$W" && sgit checkout -q n54) > /dev/null 2>&1
  printf '%s\n' "$leak54" > "$T/run-$M54"
  out=$(a54); rc=$?
  (cd "$W" && sgit checkout -q h54) > /dev/null 2>&1
  check "F54 accept: 통과하고, HEAD 가 옮겨 갔어도 요청한 커밋에 도장을 찍는다" "$rc $(cur_field commit) $(cur_field v)" "0 $h54 2"
  check "F54 맥에서는 macOS 항목만 돌고 새 환경 변수를 보지 못한다" "$(grep -E '^(gate:--sections [a-z0-9]*$|make:--no-print-directory run/|bundle:)' "$T/order.log" | LC_ALL=C sort | tr '\n' '|') $(LC_ALL=C sort -u "$T/leak54" | tr '\n' ' ')" \
    "gate:--sections zz|make:--no-print-directory $M54| 0 "
  check "F54 스팟 도장의 장소 필드" "$(for f in 장소 기계 실행id 요청해시 이미지 도구 맥몫; do printf '%s|' "$(cur_field "$f")"; done)" \
    "스팟|Linux x86_64|$id54|$(check_push_sha256 "$R54/request/request")|linux-1 sha256:01|bash=5.2,git=2.43|zz,$M54|"
  check "F54 스팟 도장의 실행 필드는 인스턴스의 것이고 CI몫 에서 맥몫을 뺀다" "$(cur_field tested_tree) $(cur_field sections) $(cur_field goals) $(cur_field CI몫) $(cur_field 무관실패)" \
    "$(check_push_field "$R54/result/artifact/$sp54/stamp" tested_tree) s1,s2,zz $A54,$D54 $E54 lint"
  check "F54 스팟 도장의 앞선실패, 통과하면 시도 기록은 없다" "$(cur_field 앞선실패) $([ -e "$rs54" ] && echo 있음 || echo 없음)" "zz,$A54 없음"
  check "F54 통과하면 통과한 실행처럼 판정 파일을 지운다" "$(for f in "$f54" "$T/run54i/push-check/S.md"; do [ -e "$f" ] && echo 있음 || echo 없음; done | tr '\n' ' ')" "없음 없음 "
  has "F54 verify 가 스팟 도장을 받는다" "$(cvrun; echo "rc=$?")" "rc=0"
  rm -f "$st54" "$rs54" "$T/run-$M54"

  : > "$T/sf-zz"
  use54 "$G54"
  ed54 request/request 's/^hook.jobs=.*/hook.jobs=1/'
  seal54 0
  out=$(a54); rc=$?
  has "F54 맥몫의 실패는 1 이다" "$rc $out" "맥몫 실패 — 커밋 $h54 항목 zz."
  check "F54 동시 실행 수 1 의 요청도 절이 실패한 뒤 목표까지 돈다" "$rc $(grep -c "^make:--no-print-directory $M54" "$T/order.log") $(check_push_field "$rs54" 실패항목) $([ -e "$st54" ] && echo 있음 || echo 없음)" "1 1 zz 없음"
  rm -f "$T/sf-zz" "$rs54" "$W/.git/cc-cmds-check-push-cause/$h54" "$f54"
  printf '%s\t절\ts2\n' "$(date +%s)" > "$lf54"
  none54=$(marks54)
  printf 'exec sleep 60\n' > "$T/run-$M54"
  for a in 1 4; do
    use54 "$G54"
    ed54 request/request "s/^hook.jobs=.*/hook.jobs=$a/; s/^hook.budget=.*/hook.budget=2/"
    seal54 0
    no54 "동시 실행 수 $a 의 맥몫이 시간 안에 끝나지 않음" "맥몫("
  done
  : > "$T/pool-file"
  use54 "$G54"
  no54 "맥몫의 작업 풀 디렉터리를 만들지 못함" "맥몫("
  rm -f "$T/pool-file"
  printf 'echo "$$" > "%s/pid54"\nexec sleep 60\n' "$T" > "$T/run-$M54"
  a54 > /dev/null 2>&1 &
  p54=$!
  w54 "$T/pid54"
  kill -TERM "$p54"
  wait "$p54"; rc=$?
  check "F54 TERM 으로 끊긴 accept 는 143 이고 맥몫의 프로세스도 임시 디렉터리도 남지 않는다" \
    "$rc $(tt_pid_alive "$(cat "$T/pid54")" && echo 삶 || echo 끝) $(left54) $(marks54)" "143 끝 0 $none54"
  rm -f "$T/run-$M54" "$T/pid54" "$lf54" "$T/narrow"
  (cd "$W" && sgit checkout -q h) > /dev/null 2>&1

  # --- F55 앞단부터 도장까지 ---------------------------------------------------------------
  # The real front end, classifier and queue engine, the real make and no double
  # variable: `env -i` starts each case, with HOME and every state directory
  # under $T. The executor double clones what the request names and runs the
  # request's words with the request's variables and nothing else. A test
  # writes its name and the HOME it ran under, so the log tells the hosts apart.
  local E55="$T/e55" n55 t55 id55 s
  mkdir -p "$E55/bin" "$E55/home" "$E55/config/cc-cmds" "$E55/acme" "$E55/seed/scripts" "$E55/seed/tools" "$E55/seed/data"
  for p in "$(dirname "$self")"/../plugins/cc-cmds/hostq/*; do [ ! -f "$p" ] || cp "$p" "$E55/bin/"; done
  sed "s|@E@|$E55|g" > "$E55/bin/spot-exec.sh" <<'EOF'
#!/usr/bin/env bash
[ "$1" != ready ] || exit 0
shift
while [ "$#" -gt 0 ]; do
  case "$1" in --request) rq="$2/request" ;; --result) rs="$2" ;; --verdict) vf="$2" ;; esac
  shift 2
done
val() { sed -n "s/^$1=//p" "$rq"; }
sha() { if command -v shasum > /dev/null 2>&1; then shasum -a 256 "$1"; else sha256sum "$1"; fi | cut -d' ' -f1; }
D="@E@/inst"
rm -rf "$D"
mkdir -p "$D/home"
git clone -q --bare . "$D/origin.git" || exit 1
(cd "$D/origin.git" && git update-ref "refs/heads/$(val base_branch)" "$(val base)") || exit 1
git clone -q --no-checkout "$D/origin.git" "$D/work" || exit 1
words=()
while IFS= read -r ln; do case "$ln" in env=*) words[${#words[@]}]="${ln#env=}" ;; esac; done < "$rq"
while IFS= read -r ln; do case "$ln" in arg=*) words[${#words[@]}]="${ln#arg=}" ;; esac; done < "$rq"
(
  cd "$D/work" && git checkout -q --detach "$(val commit)" && git fetch -q --no-tags --refmap= origin "refs/heads/$(val base_branch)" || exit 9
  exec env -i PATH="$PATH" HOME="$D/home" TMPDIR="$TMPDIR" GIT_CONFIG_NOSYSTEM=1 "${words[@]}"
) > "$rs/output" 2>&1 < /dev/null
code=$?
{
  printf 'v=1\nid=%s\nrequest_sha256=%s\ncommit=%s\ntree=%s\nimage=%s sha256:01\nmachine=Linux x86_64\ntools=bash=5.2\nstarted=1\nended=2\nexit=%s\noutput_sha256=%s\n' \
    "$(val id)" "$(sha "$rq")" "$(val commit)" "$(val tree)" "$(val image)" "$code" "$(sha "$rs/output")"
  val artifact | while IFS= read -r p; do
    [ -f "$D/work/$p" ] || continue
    mkdir -p "$rs/artifact/${p%/*}"
    cp "$D/work/$p" "$rs/artifact/$p"
    printf 'artifact=%s %s\n' "$p" "$(sha "$rs/artifact/$p")"
  done
  printf 'end=v1\n'
} > "$rs/result"
cp "$rs/output" "@E@/output"
printf 'v=1\n결과=돌았음\n종료코드=%s\n사유=-\n실행id=%s\n시작=1\n비용=-\n' "$code" "$(val id)" > "$vf"
EOF
  chmod +x "$E55/bin/"*.sh
  {
    printf '[acme/widget]\nenabled = 1\nimage = linux-1\nenv = CHECK_PUSH_*\nmacos = *check-push.sh accept*\n'
    printf 'commit = %s\n' "make check-push" "make check-push *" "bash scripts/check-push.sh run" "bash scripts/check-push.sh run *"
    printf 'request = bash scripts/check-push.sh request\nimport = bash scripts/check-push.sh accept\n'
  } > "$E55/config/cc-cmds/spot-repos.conf"
  chmod 600 "$E55/config/cc-cmds/spot-repos.conf"
  (
    cd "$E55/seed" || exit 1
    sgit init -q
    for s in check-push test-tree test-slots test-reuse rest-readers; do cp "$(dirname "$self")/$s.sh" scripts/ || exit 1; done
    sed "s|@E@|$E55|g" > scripts/test-gate.sh <<'EOF'
#!/usr/bin/env bash
# --- section: s1 | group: g | covers: x | anchors: y ---
# --- section: zz | group: g | covers: x | anchors: y ---
case "$1" in
  --list) printf 's1 # t\nzz # t\n' ;;
  --sections)
    if [ "${3:-}" = --cut-digest ]; then printf 'ab12\n'; exit 0; fi
    for s in $(printf '%s' "$2" | tr ',' ' '); do printf '%s %s\n' "$s" "$HOME" >> "@E@/ran.log"; done
    printf '\ntest-gate: 1 passed, 0 failed\n' ;;
esac
EOF
    for s in a m; do printf 'cat data/%s.txt\nprintf "%s %%s\\n" "$HOME" >> "%s/ran.log"\n' "$s" "$s" "$E55" > "tools/$s.sh"; printf '1\n' > "data/$s.txt"; done
    {
      printf 'lint readme check-cheap:\n\t@printf "%%s %%s\\n" "$@" "$$HOME" >> "%s/ran.log"\n' "$E55"
      printf 'check-push:\n\tCC_CHECK_PUSH_ROUTE=1 bash scripts/check-push.sh run\n'
      printf "print-rest-goals:\\n\\t@printf '%%s\\\\n' run/tools/a.sh run/tools/m.sh\\n"
      printf 'print-darwin-gate-sections:\n\t@echo zz\nprint-darwin-narrow-suites:\n\t@echo tools/m.sh\n'
      printf 'run/%%:\n\tbash $*\n'
    } > Makefile
    printf 'readme\n' > README.md
    sgit add -A && sgit commit -q -m base
    sgit checkout -q -b h && printf '2\n' > data/a.txt && sgit commit -q -am head
    sgit checkout -q master && printf 'x\n' > data/x.txt && sgit add -A && sgit commit -q -m moved
    sgit clone -q --bare . "$E55/acme/widget.git"
    sgit clone -q -b h "$E55/acme/widget.git" "$E55/mac"
  ) > /dev/null 2>&1 || bad "F55 픽스처" "git 실패"
  t55=$(cd "$E55/mac" && git rev-parse 'HEAD^{tree}')
  n55="$E55/mac/.git/cc-cmds-check-push/$t55"
  r55() {  # <id> <environment words> <command...>
    local e="$2"
    id55="$1"
    shift 2
    : > "$E55/ran.log"
    rm -f "$n55" "$E55/verdict"
    (
      cd "$E55/mac" && sgit fetch -q --no-tags --refmap= origin refs/heads/master
      # shellcheck disable=SC2086
      exec env -i PATH="$PATH" HOME="$E55/home" TMPDIR="$T/tmp" GIT_CONFIG_NOSYSTEM=1 XDG_CONFIG_HOME="$E55/config" XDG_STATE_HOME="$E55/state" XDG_DATA_HOME="$E55/data" \
        $e bash "$E55/bin/spot.sh" run --top "$E55/mac" --id "$id55" --verdict "$E55/verdict" -- "$@"
    ) > "$E55/log" 2>&1
  }
  ran55() { LC_ALL=C sort "$E55/ran.log" | sed "s|$E55/inst/home|스팟|; s|$E55/home|맥|" | tr '\n' '|'; }
  vd55() { sed -n '/^결과=/p; /^종료코드=/p' "$E55/verdict" 2>/dev/null | tr '\n' ' '; }
  sf55() { check_push_field "$n55" "$1"; }

  r55 11111111111111111111111111111111 "" CHECK_PUSH_SECTIONS=s1 make check-push CHECK_PUSH_JOBS=2; rc=$?
  check "F55 make 꼴: 앞단부터 도장까지 통과한다" "$rc $(vd55)$(sf55 장소) $(sf55 맥몫) $(sf55 실행id)" "0 결과=돌았음 종료코드=0 스팟 없음 $id55"
  [ "$rc" = 0 ] || sed 's/^/  | /' "$E55/log" "$E55/output" >&2
  check "F55 make 꼴: 테스트는 인스턴스에서 한 번씩만 돈다" "$(ran55)" "a 스팟|check-cheap 스팟|lint 스팟|readme 스팟|s1 스팟|"
  check "F55 make 꼴: macOS 항목이 없으면 큐를 거치지 않는다" "$([ -d "$E55/state/cc-cmds/host-queue" ] && echo 있음 || echo 없음)" "없음"
  out=$(cd "$E55/mac" && env -i PATH="$PATH" HOME="$E55/home" TMPDIR="$T/tmp" CC_CHECK_PUSH_KEEP=0 CC_PIPELINE_RUN_ID=t bash scripts/check-push.sh verify 2>&1); rc=$?
  check "F55 무인 verify 가 그 도장을 받는다" "$rc $(sf55 대역)" "0 없음"
  r55 22222222222222222222222222222222 "CHECK_PUSH_SECTIONS=s1,zz CHECK_PUSH_GOALS=run/tools/m.sh" bash scripts/check-push.sh run; rc=$?
  check "F55 bash 꼴, 환경 변수로만 준 값: 통과하고 맥몫이 도장에 있다" "$rc $(vd55)$(sf55 장소) $(sf55 맥몫) $(sf55 실행id)" "0 결과=돌았음 종료코드=0 스팟 zz,run/tools/m.sh $id55"
  [ "$rc" = 0 ] || sed 's/^/  | /' "$E55/log" "$E55/output" >&2
  check "F55 bash 꼴: macOS 항목만 맥에서 한 번 더 돈다" "$(ran55)" "a 스팟|check-cheap 스팟|lint 스팟|m 맥|m 스팟|readme 스팟|s1 스팟|zz 맥|zz 스팟|"
  check "F55 bash 꼴: macOS 항목은 큐를 거친다" "$([ -d "$E55/state/cc-cmds/host-queue" ] && echo 있음 || echo 없음)" "있음"

  # --- F28 임시 디렉터리 ---------------------------------------------------------------
  out=$(find "$T/tmp" -maxdepth 1 \( -name 'cc-test-tree.*' -o -name 'cc-check-push.*' \) | wc -l | tr -d ' ')
  check "F28 run(통과, 실패, 종료 4) 뒤 TMPDIR 에 cc-test-tree.* 와 cc-check-push.* 가 없다" "$out" "0"
  out=$(find "$W/.git/cc-cmds-check-push" -name '.stamp.*' | wc -l | tr -d ' ')
  check "F28 도장 임시 파일이 남지 않는다" "$out" "0"

  rm -rf "$T"
  printf 'check-push self-test: %d passed, %d failed\n' "$passed" "$failed"
  # A floor on the count, so a refactor that silently skips cases cannot pass.
  if [ "$passed" -lt 811 ]; then
    printf 'check-push self-test: 통과 수 %d 가 하한 811 에 못 미칩니다\n' "$passed" >&2
    return 1
  fi
  [ "$failed" = "0" ]
}

# --- routing -----------------------------------------------------------------

# Chooses where a run with CC_CHECK_PUSH_ROUTE=1 runs. Returns when it runs in
# this process; otherwise it ends the process with the routed run's exit code.
check_push_route() {
  local dir remote engine kind rc v ignored=""
  # A spot instance is already the place: it calls neither the remote host nor
  # a queue.
  if [ "${CC_CHECK_PUSH_SPOT:-}" = 1 ]; then
    unset CC_CHECK_PUSH_ROUTE
    return 0
  fi
  [ "${CC_CHECK_PUSH_ROUTE:-}" = 1 ] || return 0
  # The routed run and everything it starts run where they are called.
  unset CC_CHECK_PUSH_ROUTE
  # An unattended run's stamp is what lets its commit be pushed, so a double left
  # in its environment must not decide where, or whether, the commit is tested.
  if [ -n "${CC_PIPELINE_RUN_ID:-}" ]; then
    for v in CC_CHECK_PUSH_REMOTE_CMD CC_CHECK_PUSH_HOSTQ CC_CHECK_PUSH_REMOTE_SSH; do
      [ -z "${!v:-}" ] || ignored="${ignored:+$ignored,}$v"
    done
    [ -z "$ignored" ] || printf 'check-push: 무인 런은 대역 변수 %s 를 무시하고 실제 경로를 쓴다\n' "$ignored" >&2
    unset CC_CHECK_PUSH_REMOTE_CMD CC_CHECK_PUSH_HOSTQ CC_CHECK_PUSH_REMOTE_SSH
  fi
  dir=$(cd "$(dirname "$0")" && pwd) || return 0
  remote="${CC_CHECK_PUSH_REMOTE_CMD:-$dir/check-push-remote.sh}"
  if [ -f "$remote" ]; then
    bash "$remote" < /dev/null
    rc=$?
    [ "$rc" = 75 ] || exit "$rc"
  fi
  engine="${CC_CHECK_PUSH_HOSTQ:-${dir%/*}/plugins/cc-cmds/hostq/hostq.sh}"
  [ -f "$engine" ] || return 0
  if [ -n "${CC_PIPELINE_RUN_ID:-}" ]; then kind="무인"; else kind="대화형"; fi
  case "$CP_JOBS" in
    ''|*[!0-9]*) exec bash "$engine" run --kind "$kind" -- bash "$0" run ;;
    *)           exec bash "$engine" run --kind "$kind" --weight "$CP_JOBS" -- bash "$0" run ;;
  esac
}

# --- main --------------------------------------------------------------------

[ "$#" -eq 1 ] || [ "${1:-}" = request ] || check_push_usage
check_push_keep "$1"
case "$1" in
  run)
    check_push_route
    if [ "${CC_CHECK_PUSH_SPOT:-}" = 1 ]; then check_push_spot_run; else check_push_run run; fi
    ;;
  items)       check_push_run items ;;
  verify)     check_push_verify ;;
  request)     shift; check_push_request "$@" ;;
  accept)      check_push_accept ;;
  mac)         check_push_mac ;;
  mac-run)     check_push_mac_run ;;
  mac-failed)  check_push_mac_failed ;;
  mac-cut)     check_push_mac_cut ;;
  cause)      check_push_cause ;;
  --self-test) check_push_self_test ;;
  *)           check_push_usage ;;
esac
