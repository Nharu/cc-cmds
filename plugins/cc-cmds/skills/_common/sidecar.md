# Sidecar File Contract (Shared SOT)

Single source of truth for **out-of-document sidecar files** — the `docs/<kind>/{slug}.md` artifacts a skill writes *beside* a design document rather than into it. `## 1` owns the mechanics every sidecar shares regardless of payload (slug derivation, the provenance guard, atomic write, lifetime, versioning). `## 2` owns the block schema of the **re-convergence sidecar**, the artifact that carries an `implement`-time refutation across a session boundary to a `design` re-convergence.

**Why a sidecar rather than an in-document section.** A sidecar leaves the document's enumerated one-writer-per-section surface unchanged, and it sits beside the document so it inherits exactly the document's own **retention class**.

**What this file owns vs. what each SKILL.md owns.** This file is *contracts-only*: paths, grammars, schemas, predicates, and write mechanics. It deliberately excludes *workflow prose* — when a writer decides to write, what it reports to the user, and how a reader routes what it finds all live in the owning SKILL.md. A skill that writes or reads a sidecar Reads this file; it never re-authors the grammar.

**Consumption matrix.** `implement` Reads `## 1` + `## 2` at a verification failure branch, conditionally (writer of the re-convergence sidecar) — **not yet landed**. `design` Reads `## 1` + `## 2` at its re-convergence sidecar check (reader) — **not yet landed**. `design-audit` Reads `## 1` at Step 1, unconditionally, as both writer and reader of `<kind>=design-audit` (the audit report keyed to the document it audits) — **landed**; it is the first landed consumer, so `## 1` is live contract rather than anticipated contract from that point on. Its payload schema is not in this file: an audit report is a single-writer artifact whose block grammar the owning SKILL.md carries, and `## 1` alone is what it needs. `implement` also Reads `## 1` + `## 3` when it records a deviation from the design document (writer of the design-drift sidecar) — **landed**; and `review` Reads `## 1` + `## 3` when a design document is supplied to it, to ground a `design-conformance` finding (reader, never a writer) — **landed**. `implement`'s temporary visual-fidelity gate carries a **partial** copy of the `## 1` mechanics inline — §1.1 slug, §1.2 guard, §1.3 in its same-directory / whole-file core only, §1.6 out-of-tree artifacts; **§1.4 lifetime and §1.5 version-and-migration have no counterpart there** — and is **deliberately not retargeted** to cite this file (that section carries its own removal checklist); the two copies diverge and the divergence is accepted as-is. **This file is the newer and stronger of the two — a new sidecar is modelled on this file, never on the `implement` copy.** `design` Reads `## 1` at leg dispatch as the **writer** of `<kind>=design-brief` (`cc-design-brief v1`; `writer=design; reader=design-discuss-unattended`), and `design-discuss-unattended` Reads `## 1` at its Step 1 as its **reader** — **landed**; the payload schema (eight blocks, the five delivery-shape fields, the terminator) is carried by the two owning SKILL.md files, and `## 1` alone is what the brief needs. `visual` and `visual-unattended` Read `## 1` as the **writers** of three kinds — `<kind>=visual` (`cc-visual v1`, one per design document), `<kind>=visual-system` (`cc-visual-system v1`, one per repository) and `<kind>=visual-direction` (`cc-visual-direction v1`, one per design document whose direction was chosen among candidates) — and `visual-publish-unattended` Reads `## 1` as a further **writer** of `<kind>=visual` (the publish, sync and regeneration pins of a run's `S2P` step, and the re-pinned `**런타임**` of other documents after an approval) and of `<kind>=visual-direction` (the candidates' canvas and the person's choice); `implement`, `implement-unattended`, the autopilot kickoff and the orchestrator read the first two, and the orchestrator reads the third; the headers, the payload fields of all three and the rules of their proof pair are owned by `plugins/cc-cmds/skills/visual/references/sidecar.md`, which every one of those readers reads.

---

## 1. Generic sidecar mechanics

### 1.1 Path and slug derivation

A sidecar lives at `<base>/docs/<kind>/{slug}.md`, where `<kind>` names the mechanism (`design-reconverge`, `design-brief`, …) and `{slug}` identifies the design document the sidecar belongs to.

**Creating `<base>/docs/<kind>/` is the writer's duty.** It is a new directory per mechanism and nothing else creates it, so without it the first write of every new `<kind>` fails before it can reach any disposition this contract defines — the `mkdir -p` of §1.3 is what makes that first write reachable at all. **This is the only directory a skill creates inside the owning repo's tree**, and creating it is not a licence against §1.4: a skill that may create this directory still never deletes it or anything in it.

**Deriving `{slug}`.** `{slug}` is the **document key** defined below, with the `.md` extension stripped and every path separator `/` replaced by `-`. So `docs/a/login.md` yields `docs-a-login`. One rule covers both derivation branches without splitting on them, because the key is defined on both.

**Resolving `<base>` and the relative path — keyed on the document's own location, never on the cwd.** Run `git rev-parse --show-toplevel` **from the design document's own directory**. If the document sits under the returned root, the relative path is taken against that root, and `<base>` is the repository's **main worktree root** — `dirname "$(git rev-parse --path-format=absolute --git-common-dir)"`, run from the same directory. If it does not — or if no repo root can be resolved at all — fall back to the document's absolute path with only the leading `/` removed, and `<base>` is the document's own directory. Keying on the document rather than the cwd makes the derivation deterministic even when the cwd is inside a repo but the document is outside it.

**The two derivations of the first branch are separate.** The relative path — and therefore the document key below — keeps `--show-toplevel`, while `<base>` uses `--git-common-dir`, so every linked worktree of one repository resolves to **one** sidecar location instead of N: state that must have a single writer cannot fan out with the worktrees.

**The document key.** For either branch this yields a single string: the repo-root-relative path when a root resolves and contains the document, otherwise the absolute path with only the leading `/` removed. That string is the **document key**. `owner-doc=` carries the document key verbatim, and both guards of §1.2 compare document keys — **never the folded slug, never a basename, never a suffix of either**. The key is defined on both branches, so the guard is a total function over every document this contract can address.

**The slug is deterministic but NOT injective.** Because `/` folds to `-`, a literal `-` in one path can collide with a directory boundary in another: `docs/visual-drift.md` and `docs/visual/drift.md` both yield `docs-visual-drift`. **Collisions are not prevented by the slug — they are caught by the provenance guard of §1.2**, which compares the full document key rather than the folded slug and therefore catches *every* collision regardless of how rare they are.

**No pointer is needed.** A reader re-derives the slug from the same rule and finds the file. Nothing in the design document references the sidecar.

### 1.2 Header grammar and the `owner-doc=` provenance guard

Line 1 is a human-readable H1. Line 2 is the machine header, a single HTML comment:

```
<!-- cc-<kind> v<N>; writer=<skill>; reader=<skill>; owner-doc=<document key>[; origin-worktree=<absolute worktree root>]; NOT a design doc; mechanism-local, never staged by a skill -->
```

`writer=` and `reader=` name the roles rather than a single `owner=`, because a sidecar whose writer and reader are different skills has two distinct byte surfaces (see §2.6).

Both fields are required unconditionally; where writer and reader are the same skill the two names are simply equal. **Neither field is ever matched by a predicate** — header field 2 is advisory provenance for a human reader.

**The guard is symmetric — a read guard and a write guard with the same predicate.**

- **Read guard.** Before applying anything a sidecar says, compare its `owner-doc=` against the current design document's **document key** (§1.1). On a mismatch the file belongs to a different document (a slug collision): **do not apply its content**, and proceed **as if no sidecar existed for this document**, so the owning mechanism re-runs. Never silent-skip. This is deliberately not the `unprocessed(sidecar)` predicate of §2.7.
- **Write guard.** If the target file already exists, proceed only when **both** hold: its `owner-doc=` matches the current document key, **and** its `cc-<kind> v<N>` token is strictly equal to the writer's own (§1.5). On an `owner-doc=` mismatch, on an **absent** `owner-doc=`, or on a version token that is not strictly equal, do not write: preserve the existing file, report the cause on the user-facing surface, and let the caller's own failure path take over. Never delete, never rewrite.

**Absence is treated as mismatch.** A missing `owner-doc=` does not prove ownership, so it fails closed in both directions. This is what makes the non-injective slug safe.

**A kind whose subject is not a document proves ownership with a different pair.** The guard above is stated in terms of the document key because every kind defined here is *about* a document. A kind that is about a **run** has no document to key on — a run may start from a pull request, a branch, or a bare intent — and applying this guard unchanged would classify every such file as a forgery. Such a kind therefore declares its own proof pair in its payload schema and carries it in the same machine header, and the guard reads that pair instead. Two properties are **not** relaxed:

- **The proof is still fail-closed.** A missing or mismatched proof field takes the same disposition as a missing `owner-doc=`: do not apply, do not write, surface it. What changes is *which* fields constitute the proof, never whether one is required. `origin-worktree=`'s fail-open tie-break stays a tie-break.
- **`owner-doc=` remains required wherever a document exists.** A run that does happen to carry a design document still records it, so a reader looking for that document's runs can find them; the field simply stops being the *proof*. Where there is no document the field is written as the explicit absence marker rather than omitted, so "no document" and "field forgotten" stay distinguishable.

Three such kinds exist today. The run manifest and the approval sidecar (`cc-pipeline-approval v1`, keyed on `owner-run=` plus the existence of that run's authorization record) are about a run, and `_common/pipeline-sidecar.md` fixes both pairs. The visual-system link file (`cc-visual-system v1`) is about a **repository**: it carries `owner-doc=(없음)` and proves ownership with `owner-repo=<main worktree root>`. Its comparison rule (both sides resolved to real paths and compared byte for byte) and its absence rule (fail-closed) are owned by `plugins/cc-cmds/skills/visual/references/sidecar.md`.

**`origin-worktree=` — optional, and its absence rule is deliberately the opposite of `owner-doc=`'s.** Two linked worktrees holding a document at the same repo-relative path derive the same `<base>` and the same document key, so the guard above cannot separate them. The optional field carries `git rev-parse --show-toplevel` run from the document's own directory.

- **Writers** emit it whenever that value is available.
- **Readers** use it only as a tie-break *after* `owner-doc=` has already matched: if both the file and the current document carry a value and the two differ, the file belongs to a same-key document in another worktree — take the `owner-doc=` mismatch disposition of the read guard (do not apply its content; proceed as if no sidecar existed) or of the write guard (preserve the file, report, do not write).
- **Absence fails open.** If either side lacks the field, the pair is treated as matching: it only discriminates between files that have *already* proven ownership, and closing on absence would brick every sidecar written before the field existed.

**A file the guard blocks is recoverable, and the recovery is the user's.** Surfacing names the state as *recoverable* and names the step — restore or correct the `owner-doc=` header by hand, or move the file aside — and **no skill performs either; this contract defines no write form for it.** The read guard's `as if no sidecar existed` disposition never licenses passing over the file without telling the user.

**What the guard is not.** It establishes **cross-document** provenance. It is not a mutual-exclusion primitive and gives no protection between two writers of the *same* document — that hazard belongs to the compare-and-swap of §1.3, and the guard's own verdict is carried to the commit point by the same mechanism.

### 1.3 Atomic write

Write the whole intended file content to a temp file **in the same directory as the target**, then rename. Every write is a compare-and-swap: the bytes the content was built from must still be the file's bytes at the moment of the rename. The comparison and the rename are two processes, so the window is **narrowed to a single process spawn, not eliminated** — an accepted residual. The snippet below is markdown prose that `lint-bash-portability.sh` never scans, so its portability and conformance are **manually disciplined**.

```
# $SNAP — a copy of the bytes this attempt read. Bare mktemp, so it lands
# out of tree. It does not exist if the target was absent.
# $SC_TERM — the file terminator the payload schema fixes (§2.5 for the
# re-convergence sidecar). The writer assigns it explicitly on every path:
# to that sentinel, or to the empty string where a schema fixes none. It is
# deliberately not named TERM, which is the terminal-type environment
# variable and is non-empty in every bash.
# $EDIT — this attempt's own model-composed text, whatever the payload
# schema's write form contributes. Composed once, before the loop, and
# reused unchanged across attempts.
for attempt in 1 2 3; do
  mkdir -p "$(dirname "$TARGET")" || exit 1
  SNAP=$(mktemp) || exit 1; cp "$TARGET" "$SNAP" 2>/dev/null || rm -f "$SNAP"
  # Truncation check — the INCOMING bytes (§2.5). Two qualifiers, and neither
  # implies the other: the comparison is over the last NON-EMPTY line, and it
  # is fence-aware. Fail closed, never retry — a fresh read cannot repair a
  # truncated file, and recovery is reserved to the user.
  [ ! -e "$SNAP" ] || [ -z "${SC_TERM:-}" ] \
    || { [ "$(grep -v '^[[:space:]]*$' "$SNAP" | tail -n1)" = "$SC_TERM" ] \
         && tokenize_no_open_fence "$SNAP"; } \
    || { rm -f "$SNAP"; exit 1; }
  T=$(mktemp "$(dirname "$TARGET")/.$(basename "$TARGET").XXXXXX") \
    || { rm -f "$SNAP"; exit 1; }
  # Build the whole file into "$T" as a transform OF "$SNAP", here, on this
  # attempt. This comment is a requirement, NOT the enforcement — the gate
  # below is what refuses a build that ignored "$SNAP".
  build_write_form "$EDIT" "$SNAP" > "$T" || { rm -f "$T" "$SNAP"; exit 1; }
  # Completeness check — the OUTGOING bytes. The SAME predicate as the
  # truncation check above, both qualifiers, on the other operand; only the
  # disposition differs. It is deliberately TOLERANT of trailing blank lines,
  # and must stay so: the gate's zero-removed conjunct forbids a build from
  # stripping a blank it inherited, so a strict form here would leave an
  # intact file with no realization able to write to it at all.
  [ -s "$T" ] || { rm -f "$T" "$SNAP"; exit 1; }
  [ -z "${SC_TERM:-}" ] \
    || { [ "$(grep -v '^[[:space:]]*$' "$T" | tail -n1)" = "$SC_TERM" ] \
         && tokenize_no_open_fence "$T"; } \
    || { rm -f "$T" "$SNAP"; exit 1; }
  # Write-form gate (§2.6) — THE ENFORCEMENT POINT of this loop, evaluated
  # against THIS attempt's "$SNAP". It is bound to the same write form as
  # build_write_form above; the two are a matched pair and the constraints of
  # the two forms are not interchangeable. Where the form forbids removals,
  # that conjunct is what refuses a build that re-emitted bytes composed
  # against a stale read and would otherwise clobber a committed competitor.
  gate_write_form "$SNAP" "$T" || { rm -f "$T" "$SNAP"; exit 1; }
  if { [ -e "$SNAP" ] && [ -e "$TARGET" ] && cmp -s "$SNAP" "$TARGET"; } \
     || { [ ! -e "$SNAP" ] && [ ! -e "$TARGET" ]; }; then
    mv "$T" "$TARGET" || { rm -f "$T" "$SNAP"; continue; }   # rename refused
    rm -f "$SNAP"; exit 0     # committed at the mv; cleanup cannot revoke it
  fi
  rm -f "$T" "$SNAP"          # CAS lost — fresh read on the next attempt
done
exit 1                        # nothing was written
```

- **Three bodies are delegated, and the delegation is part of the contract.** The loop calls `build_write_form`, `gate_write_form`, and `tokenize_no_open_fence` and defines none of them: §1 owns the **wiring** — each body's operands, its verdict, and where it sits in the sequence — while the payload schema owns the **predicate**. `build_write_form` takes this attempt's own text and `$SNAP` and writes the whole intended file to stdout. `gate_write_form` takes `$SNAP` and `$T` and returns zero only if the write form's own byte-enumerated constraint (§2.6) holds between them. `tokenize_no_open_fence` takes one file and returns non-zero if the payload schema's fence grammar leaves a fence open at end of file — trivially zero for a schema with no fences, which is why §1 cannot inline it. **`build_write_form` and `gate_write_form` are a matched pair**: both are bound to the one write form this attempt is performing, and the two forms' constraints are not interchangeable — an append gated by a close constraint, or the reverse, rejects a legitimate write. **A body that cannot fail is not an implementation of it**: a `gate_write_form` that always returns zero restores the clobber this loop exists to prevent, silently. **This bullet is the whole of the enforcement, and it is prose**, so a reviewer of an implementation checks these three bodies first.
- **The pre-write bytes.** These are the bytes the target holds at the compare-and-swap — equivalently, the bytes this attempt built its content from, since the swap commits only when the two are identical. **Absence is one of the states this term ranges over**: a snapshot taken of a file that did not exist matches only a target that still does not exist. Other sections cite this term rather than restating it.
- **What the swap buys.** It re-runs no check. It makes every verdict already reached on those bytes — the provenance guard and the version token of §1.2 and §1.5, and any further read-time precondition a payload schema adds — **still true as of a comparison performed immediately before the commit point**. A check-then-act guard becomes check-then-verify-then-act without the guard being restated, and any precondition added to the read path later inherits this for free **provided it is a function of these bytes alone**. A precondition over any *other* file is not carried, and needs either its own re-evaluation at the commit point or an explicit statement that it is not carried. Two already exist: the document key the guard of §1.2 compares against is derived from the design document's own location (§1.1), so it can flip while the sidecar's bytes do not move; and the reader's derivation in §2.8 runs two greps and an empty-range check over the design document, from which the close write that follows inherits nothing.
- **On a failed comparison**, discard this attempt's temp and restart the whole read-modify-write from a fresh read: a new read, a fresh re-derivation of anything keyed on the bytes, and a fresh build. Content built against the stale bytes is never reused. **At most 3 attempts**; on exhaustion do not write — preserve the existing file, report the cause on the user-facing surface, and let the caller's own failure path take over, exactly as a guard mismatch does (§1.2).
- **The exit status is the whole of the caller's interface.** `0` means the swap committed; any non-zero status means **nothing was written** and the existing file is intact. The disposition above is therefore not scoped to a failed comparison: an attempt that could not be prepared or committed at all — a failed `mkdir`, a failed `mktemp`, a temp that failed its completeness check, a `rename(2)` that genuinely failed — ends at the same place and takes the same disposition. Every failure path of this contract has exactly one destination. A snapshot that could **not be taken** is never encoded as absence: a failed `mktemp` is a failure to prepare an attempt, not an observation that the target was missing. The `[ -e "$TARGET" ]` conjunct is kept because it separates *the target is gone* from *the bytes differ*. **The single exception to the one-destination rule is the post-`mv` read-back below**: it runs after this status has already been returned, so it is outside the retry budget and reports to the caller instead.
- **A restart re-derives byte-keyed material only — and the close set is an intersection whose two conjuncts are treated differently.** State it as a set: **close set = (the *human* conjunct — the blocks the user routed at this cycle's prompt, fixed at that routing decision and never recomputed) ∩ (the *byte* conjunct — the blocks the fresh bytes still show as `상태: 대기`, re-evaluated on every restart)**. A block that appeared after the routing decision, or that another reader closed inside the window, is excluded. This is the reader-side **complement** of §2.1: §2.1 fixes what a restart must re-derive, this fixes what it must not.
- **`$SNAP` is the operand of every read-path predicate.** The provenance guard (§1.2), the version token (§1.5), and every payload-schema derivation over the file's own bytes (§2.1's `max(회차)`, §2.5's tokenizer, §2.5's **truncation check**) are evaluated against `$SNAP`, **not** against `$TARGET`. The **truncation check** reads the *incoming* bytes `$SNAP`; the **completeness check** reads the *outgoing* bytes `$T`. Both compare against the same `$SC_TERM` over the last **non-empty** line, fence-aware (§2.5); the truncation check fails closed and does not retry. A verdict reached on `$TARGET` in a separate read is not carried by the swap, and a tool-call boundary **always** separates the read that fed a guard from the `cp`, so every such guard is re-evaluated against `$SNAP` before the content is built.
- **Same directory is mandatory for `$T`.** A temp under `${TMPDIR:-/tmp}` may sit on another filesystem, where `rename(2)` is not atomic and `mv` degrades to copy-then-unlink. **`$SNAP` carries the opposite requirement and belongs out of tree**: it is never renamed onto the target, so it needs no filesystem affinity, and keeping it out of the tree keeps it out of `git status` and therefore out
  of any boundary gate a caller runs.
- **Where `docs/` is tracked.** `$T` and the sidecar are visible to `git status` and therefore to the
  two-command boundary gate of `_common/verification.md` §6. A caller must not place a sidecar write
  inside a gate window; the reader's **close** write, when it lands, must be placed outside
  `design`'s team-discussion gate window.
- **Plain `mv`, never `mv -n`.** With `mv -n` every write after the first would be skipped, so an accumulating sidecar would keep exactly its first block forever.
- **What `rename(2)` guarantees, and what it does not.** It is atomic with respect to concurrent readers: a reader sees either the old file or the new one, never a torn one, and a process that dies before the rename leaves the target untouched. It is **not** a durability barrier — this contract issues no `fsync`, so a host-level crash may lose a completed write. Do not carry the atomicity claim into contexts that need durability.
- **No lock.** After the `mv`, read the file back and confirm **that this attempt's own effect on the file is present and the terminator is intact** — never that the file equals what this attempt wrote, and never as a claim of authorship; it is a self-check against a degraded rename, not a concurrency check. **The success predicate is containment, not equality**, and it is written per write form. For **append**: that the last line is the terminator of §2.5 and that a `## 회차 <N>` heading carrying this attempt's own `<N>` is present as a tokenizer-recognised heading. For **close**: that every block this attempt closed now reads `상태: 처리됨` with its `처리 기록` line at field position 2. A file that *also* carries content this attempt did not write is a successful commit followed by a legitimate successor, not a failure; restarting would commit a **second copy of the same finding**. On a genuine mismatch, report the cause on the user-facing surface and let the caller open a fresh read-modify-write cycle; §1.3's 3-attempt budget does not reach it. It does **not** detect a concurrent writer. A lock is declined because **a compare-and-swap is unilaterally effective and a lock is not**, and nothing here reaps an abandoned lock directory; a lock layered *on top* of the swap is harmless.
- **Orphan temps.** A `$T` left behind by an interrupted attempt is harmless: a dotfile missed by §1.1 and a `*.md` glob, and an orphan from an earlier session sits in the §6 gate's baseline. The `rm -f` above targets **this attempt's own temp by name** — never a glob sweep of the directory, which would delete a concurrent writer's live temp. **`$SNAP` is disposed of on every path** — on the committing path and on every restart — because nothing else reaps it.

### 1.4 Lifetime — never delete, never truncate, never `git add`

- A skill **never deletes** a sidecar and never removes a block from one. State transitions happen in place; cleanup is the user's, by hand.
- A skill **never truncates** an existing file to write a shorter one. Whole-file atomic write means *read, extend in memory, write the whole thing back* — not overwrite-from-empty.
- A skill **never `git add`s** a sidecar. A sidecar is mechanism-local state, not a project artifact. Where the owning repo ignores `docs/` this holds automatically; where it tracks `docs/` this rule is the **only** thing keeping the sidecar out of the index — and the user's own `git add -A` is outside any skill's control, so the rule is a discipline, not a guarantee.

### 1.5 Version token and migration

The header carries `cc-<kind> v<N>`. A reader matches it by **strict equality** against the version it understands. On a mismatch: skip the file, report it, and **do not delete or rewrite it**.

**No automatic in-place migration**, because a botched migration may have no `git` undo at all. Migration, if it is ever needed, is a deliberate user-driven step, never a side effect of a reader noticing an old version.

### 1.6 Artifacts stay out of tree; the sidecar carries the recipe

Binary or bulky products of the mechanism (screenshots, captures, extracted corpora) go to an out-of-tree scratch directory such as `mktemp -d "${TMPDIR:-/tmp}/cc-<kind>-{slug}.XXXXXX"`, and the sidecar does **not** cite those paths — they are session-local and will not exist later. What the sidecar records instead is the **reproducible recipe** — in whatever form the payload schema of the owning `<kind>` fixes (for the re-convergence sidecar, §2.5 fixes the fence and the info string; the observation caps there govern `관측 결과` alone and never the recipe) — plus durable pointers (a prototype path, a document anchor). The duty is to leave behind what regenerates the artifact, not the artifact.

**The two visual kinds keep extracts in tree.** `visual` and `visual-system` place **extracts of a canonical artifact** — the screen copies `docs/visual/{slug}.<id>.html`, the shared canvas runtime `docs/visual/support.js`, and the token files under `docs/visual-system/` — as **headerless** files inside their own kind directory, because an implementation reads them as build input after the session that made them is gone. An extract carries no header, so its ownership is not proven by the file: it is proven by the link file that pins it — a sidecar's `**대상 경로**` and `**런타임**`, or `system.md` — and the write guard of §1.2 is taken on that link file. An extract is replaced whole only by the attended publish and sync, by unattended generation and by the unattended publish stage, always as the same-directory temp file → rename of §1.3, so the replacement neither empties nor truncates a file in the sense of §1.4.

**`visual-direction` keeps candidate files in tree.** The third visual kind places, under `docs/visual-direction/`, the files a person compares before any screen is made: each candidate's screen `{slug}.<round>-<letter>.html`, its `.tokens.css` and `.tokens.md` drafts when the design system is new, and, for the attended skill only, the direction answer `{slug}.input.md`. They are **headerless** too; the candidate record `docs/visual-direction/{slug}.md` proves their ownership, and the write guard of §1.2 is taken on that record. They are written only by `visual`, `visual-unattended` and `visual-publish-unattended`, always as the same-directory temp file → rename of §1.3, and a file of an earlier round is never deleted.

**`visual-system`'s link file has a fixed name.** It is `docs/visual-system/system.md`, not the `{slug}.md` of §1.1: its subject is the repository, not a design document, so there is no document key to fold into a slug.

---

## 2. The re-convergence sidecar — `docs/design-reconverge/{slug}.md`

Carries a refuted or undecidable verification claim from an `implement` failure branch to a later `design` re-convergence, across a session boundary. Header:

```
# 설계 재수렴 요청 — {slug}
<!-- cc-design-reconverge v1; writer=implement; reader=design; owner-doc=<document key>; NOT a design doc; mechanism-local, never staged by a skill -->
```

### 2.1 Cycle blocks

Re-convergence can recur on the same design document, so blocks **accumulate in one file** — one file per design document, never one per cycle. Each block is `## 회차 <N>`, where `N` is `max(existing) + 1` **re-derived from `$SNAP`, the snapshot §1.3 takes on this attempt** — never from memory, and never from an earlier read whose bytes a competing writer may already have superseded. `$SNAP` is the operand §1.3 fixes for every read-path derivation over this file, writer-side and reader-side alike, so no derivation here points at a different read from any other. Where `$SNAP` is absent — the creation write, whose snapshot is of a file that did not exist (§1.3) — the maximum is taken over the empty set and `N` is 1, which is the `## 회차 1` block §2.6 requires of that write. `max(existing)` is taken over the headings the fence-aware tokenizer of §2.5 recognises: a `## 회차` line inside an open fence is payload, not a heading, and never enters the maximum.

Re-derivation guarantees only that this writer's counter is fresh with respect to *its own* read — not uniqueness across concurrent writers (§1.3 narrows that hazard) — and it is redone from the new bytes on every retry.

A block carries its own `상태`, so the file-level "is there work here" predicate is a disjunction over blocks (§2.7), not a file-level flag.

### 2.2 Field schema — 19 fields, fixed order

| # | Field | Required | Mutability |
| --- | --- | --- | --- |
| 1 | `상태` | always | seeded `대기` by **append**; changed by **design only**, once |
| 2 | `처리 기록` | iff `처리됨` | **design only**, inserted once |
| 3 | `사용자 라우팅` | always | **implement only**, emitted at append, never rewritten |
| 4 | `관측 일시` | always | frozen |
| 5 | `정지 지점` | always | frozen |
| 6 | `대상 항목` — `§구현 시 검증 항목 R<n> — <title>` | always | frozen |
| 7 | `검증 등급` | always | frozen |
| 8 | `분류` | always | frozen |
| 9 | `트리 위생` | always | frozen |
| 10 | `주장` | always | frozen |
| 11 | `기대 결과` | always | frozen |
| 12 | `관측 요지` | always | frozen |
| 13 | `관측 결과` — fenced when it carries a payload | always | frozen |
| 14 | `관측 절단` — value grammar in §2.4 | iff **field 13's** payload was truncated | frozen |
| 15 | `실행된 레시피` — fenced when it carries a payload; the recipe **exactly as executed**, never truncated (§2.5), with the one session-local-path departure noted below the table | always | frozen |
| 16 | `치환 맵` — `없음` when the drift ladder's re-derivation rung did not fire | always | frozen |
| 17 | `실패 시 영향` | always | frozen |
| 18 | `완료 작업` | iff `정지 지점` is `구현 중(<phase>)` | frozen |
| 19 | `블록된 작업` | iff `정지 지점` is `구현 중(<phase>)` | frozen |

Field lines use the same CANON rendering as the verification contract (`_common/verification.md`): bold key, no leading bullet, one ASCII space after the colon. The one exception is the key line of a payload-bearing field (§2.5).

**Every document-sourced field is re-read from the design document at write time and copied verbatim** (`주장`, `기대 결과`, `실패 시 영향`, `분류`, and the `R<n>` heading text rendered into the `대상 항목` anchor form of the field table above). Never restated from context.

**Field 15 carries the one departure from what was actually run.** Where the recipe as run embeds a session-local path, `실행된 레시피` carries that path in the parametric form the verification contract's recipe rule already mandates, never the expanded one. It is placed adjacent to the verbatim rule **so that no reader meets the two duties apart**.

The recipe is deliberately **not** in the verbatim list. Field 15 carries the form actually executed, and every difference from the document's `검증 레시피` is accounted for by field 16.

**No reconstruction, and a closed set of unavailability tokens.** Five fields admit the unavailability token `미확인` (§2.4), on three different grounds. `관측 요지`, `관측 결과`, and `실행된 레시피` admit it because the observation itself may be unavailable. `치환 맵` admits `없음` (the rung did not fire — a positive observation) and `미확인`, the latter only when `실행된 레시피` is `미확인`, since an unobserved recipe cannot warrant the positive claim. `트리 위생` keeps its own `미확인` with the reader-side note of §2.4. **An unavailable observation bounds the verdict**: a block whose `관측 결과` is `미확인` may not carry `검증 등급: 반증됨(실패)` — a refutation is a claim *about an observation that was made*, so an unobserved failure is `검증불가(드리프트)`. This is load-bearing because §2.9 injects *every* block in a group as evidence strength. **For every other required field there is no token: an absent value makes the block malformed**, and a malformed block is surfaced rather than consumed. One reused literal keeps the reader's unavailability branch a single equality test. A field carrying `미확인` takes the ordinary CANON rendering with no fence (§2.5).

**Session handles are never recorded** — no agent identifiers, scratch directories, transcript paths, nonces, generation counters, ledger fragments, or session-local `${TMPDIR}` paths. A sidecar transports findings, not handles. The concrete exposure is `실행된 레시피`, whose recipe may embed a session-local path.

### 2.3 Frozen-tail invariant

> **Fields 1–2 are the block's mutable region. Field 1 is seeded `대기` by the writer's append and is thereafter the reader's alone to change; field 2 is the reader's outright. Fields 3–19 are emitted by the writer in that same append and are frozen from that instant — never touched by any writer again, and never by the reader.**

The invariant is what makes the verbatim copies of §2.2 safe from divergence: a reader can say *everything below the mutable region was true at `관측 일시`, and nothing in it claims to be true now.*

The reader obtains `상태` and `사용자 라우팅` — the two fields the predicates of §2.7 key on — from the fence-aware tokenizer of §2.5, keyed on **field name within the block**, never on a line offset from the heading: field 2 is conditional, blank-line placement is not fixed, and an offset idiom is blind to fences.

### 2.4 Closed vocabularies

| Field | Values |
| --- | --- |
| `상태` | `대기` \| `처리됨` |
| `사용자 라우팅` | `설계 재수렴` \| `위험 수용하고 계속` \| `중단` \| `미응답` |
| `정지 지점` | `구현 전` \| `구현 중(<phase>)` |
| `검증 등급` | `반증됨(실패)` \| `검증불가(드리프트)` |
| `트리 위생` | the five forms of the table below — one of them parameterised |
| `관측 절단` | `줄 수(<N>줄)` \| `줄 길이(<K>줄 절단)` \| `줄 수(<N>줄)·줄 길이(<K>줄 절단)` — `<N>` is the line count **before** truncation, `<K>` the number of lines the clamp cut |
| unavailability token | `미확인` — admitted **only** by `관측 요지`, `관측 결과`, `실행된 레시피`, `치환 맵`, `트리 위생` |

**`상태` has exactly two values.** There is deliberately no in-progress value, so a reader never has to reconcile a half-transitioned block. It admits no unavailability token for the same reason. `사용자 라우팅`, `정지 지점`, `검증 등급`, `관측 일시`, `대상 항목`, and the document-sourced fields likewise admit none: for those, absence is malformedness (§2.2).

**`사용자 라우팅` values are frozen to the writer's own prompt labels.** Transport fidelity is the point; translating a value inserts precisely the layer where a byte slips. A reader that needs to disambiguate does so on **its own** option labels, never by rewriting the transported value.

`미응답` is the one exception to that freeze, because it is not a prompt label: it records the **observation that no answer was given** — a prompt dismissed, or a non-interactive run — where the writer nonetheless chose to persist the finding. It is a positive observation, not an unavailability token, which is why `사용자 라우팅` admits no `미확인`.

**`트리 위생` records what actually held at observation time, and maps 1:1 onto the tree-hygiene note the reader writes.**

| `트리 위생` value | What the reader writes |
| --- | --- |
| `워크트리 격리 확인` | `워크트리 격리 확인` — no validity note |
| `진입 시 clean · 진입 대비 무변경 확인` | `tracked-source 무변경 확인` — no validity note, and it is **true** |
| `진입 시 dirty(<N>건) · 진입 대비 무변경 확인` | validity note: (i) sidecar path + `관측 일시`, (ii) this predicate verbatim |
| `구현 중 — 진입 기준선 없음` | validity note: (i) + (ii) no entry baseline exists at this branch |
| `미확인` | validity note: (i) + (ii) unknown |

The second row is the load-bearing one: an implementation-time observation does **not** automatically weaken the tree-hygiene claim. If the entry baseline was empty and the boundary gate passed, the clean note is a true statement. The field carries that distinction, so the reader renders the note with zero judgment.

**`정지 지점` is keyed on which failure branch fired**, not on the emitter's `검증 시점` plan. The third `검증 시점` value never appears here: a `구현 후` residual executes no recipe, so no block is ever written for it.

### 2.5 Verbatim observation payloads

`관측 결과` and `실행된 레시피` are fenced **whenever they carry a payload**, with a bare-colon key line above the fence. When any of `관측 요지`, `관측 결과`, `실행된 레시피` carries `미확인` (§2.2) it takes the ordinary CANON rendering — `**관측 결과**: 미확인` — and there is no fence.

- **The bare-colon key line is the sole exception to §2.2's CANON rendering.** Its exact form is `**<key>**:` — bold key, one colon, nothing after it, no trailing space. It is therefore **not** matched by the verification contract's sanctioned detection idiom `^(- )?(\*\*<key>\*\*|<key>): <value>$`, whose `<value>` arm cannot be empty. A payload-bearing field is located positionally by the tokenizer — a bare-colon key line whose next line opens a fence — never by that value-bearing grammar. The same field in its `미확인` rendering *is* matched by the grammar, because it then has a value.

- **Variable-length fence**: `N = max(3, longest backtick run in the payload + 1)`, so payload backticks cannot terminate the fence early. Mandatory `text` info string.
- **Caps — `관측 결과` only**: 80 lines, plus a 2000-character clamp on any single line. When either fires, declare `관측 절단` with the value grammar of §2.4, naming which cap fired: `<N>` is the payload's line count **before** truncation, and `<K>` is **how many lines** the clamp cut, since the clamp is per-line and may fire on more than one. This is *payload* truncation, a normal outcome recorded in field 14; it is unrelated to the *file* truncation check below.
- **`실행된 레시피` is never truncated, and the caps above do not reach it.** Field 15's contract is the recipe *exactly as executed*, and recipe size is bounded upstream by the self-containment rule of `_common/verification.md` §9. A recipe that nonetheless exceeds the observation cap is evidence that the upstream rule was broken: report that, and still emit the recipe whole. Field 14 speaks about field 13 alone.
- **Reduction is the recipe's job, not the model's — and this rule governs `관측 결과` alone.** (`실행된 레시피` is exempt from the caps above and is never reduced: a recipe has no aggregation step of its own, and `관측 요지` cannot stand in for a recipe.) The payload carries the values the recipe's own `기대 결과` is a predicate over, exactly as produced, together with the counts and inputs the recipe's own procedure names. When the raw corpus exceeds the cap, reduce it **by the recipe's own aggregation step**. An aggregation the recipe does not specify is a reconstruction, and reconstruction is forbidden. **When the recipe specifies no aggregation step**, elide the payload positionally to the cap, declare `관측 절단`, and let `관측 요지` carry the verdict-bearing numbers. Positional elision and the character clamp are the only two exceptions to the reconstruction ban: both remove content and neither synthesises any.
- **Fence-aware tokenizing is a normative rule for every consumer of these bytes, reader and writer alike**: inside an open fence, no line is a heading or a field line. This makes block forgery from payload content inert. Every derivation in this contract runs on this tokenizer — block boundaries, field lines, `max(회차)` (§2.1), the reader predicates (§2.7), the grouping key (§2.9), **the diff gates of §2.6**, and the terminator check below.
- **File terminator.** The last **non-empty** line of the file is the fixed sentinel `<!-- cc-design-reconverge: end -->`, emitted by every write form, the creation write included. Trailing blank lines and trailing newlines are stripped before comparing, so a stray blank at the end does not read as a truncation. A file whose last non-empty line is not that sentinel **outside an open fence** is truncated: fail closed, surface it, and do not write to it. **Both qualifiers are load-bearing and neither implies the other.** This is the **truncation check**, which reads the incoming bytes; §1.3's completeness check reads the outgoing ones. **Both take this same predicate and differ only in operand and disposition** — the truncation check fails closed and never retries, while the completeness check discards the temp and reports. A stricter outgoing predicate would be unwritable, since §2.6 permits no removal of an inherited blank. **Where the pre-write bytes already carry the sentinel** it never appears in the diff gates of §2.6, and the creation write is exempt from the table constraint; where the pre-write bytes do not carry it, re-emitting it puts a terminator line on the added side, which §2.6 disposes of. Every write form emits the sentinel. The tokenizer's own open-fence-at-EOF signal is kept as a cheap second check, never as the primary one; a fence-parity check is not used, because a fenced recipe flips parity on an intact file.

**Recovering a file whose terminator is gone.** **Recovery is a deliberate user-driven step, never a side effect of a skill noticing the truncation.** The step is to restore the sentinel as the file's last line, or to move the file aside by hand; no skill performs either, and this contract defines no write form for it. Surfacing names the state as *recoverable* and names that step. An empty file is the same state and takes the same route; it is not the absent pre-write state of §1.3, so the creation exception of §2.6 does not reach it.

`관측 요지` (field 12) exists because a positional elision cannot promise that the verdict-bearing numbers survive truncation. It is one line: the measured value(s) that decide the verdict, plus the threshold they are measured against.

### 2.6 Write forms and their diff gates

Two byte-enumerated forms, partitioned by owner. "Pre-write bytes" means whatever §1.3 defines it to mean at the commit point; this section cites that definition and does not restate it.

| Form | Owner | Constraint on `diff -U0` between the pre-write bytes and the bytes being written |
| --- | --- | --- |
| **append** — emit one complete new `## 회차 <N>` block: every applicable field, including `상태: 대기` and the settled `사용자 라우팅` value | writer | **0 removed lines**; exactly one new tokenizer-recognised `## 회차` heading, and it is the **last** `## 회차` heading in the written file; every added line lies **at or after** that heading and **before the next tokenizer-recognised `## 회차` heading or the terminator, whichever comes first** — the sole exception being one added blank line **immediately preceding** that heading, the block separator |
| **close** — flip `상태` and insert one `처리 기록` line | reader | removed lines confined to `상태` lines of the blocks being closed; added lines are those plus **exactly one** `처리 기록` per closed block, each at field position 2 immediately after its block's `상태` line; **every block outside that set unchanged** |

- **Each owner evaluates its own form's constraint before the `mv`**, against the pre-write bytes and the temp it is about to commit. **The comparison is over the two files' line sequences, in which a final line carrying no terminating newline is the same line as one that does.** Nothing else evaluates it — there is no third party and no post-hoc audit. A violation is a construction fault, not a conflict: discard the temp, do not write, and report the cause on the user-facing surface, the same disposition every other failure branch of this contract takes (§1.2, §1.3). A reader does not re-verify a block's shape against these constraints at read time; it applies the malformedness rules of §2.2 to what it finds.
- **append** is the writer's only write form. After that single atomic write the writer never touches any block again, including its own. **Carrying the pre-write bytes forward strips through the file's last non-empty line**, matching the truncation check of §2.5, so no old sentinel stays mid-file. Nothing but the terminator is stripped.
- **On creation** — the absent pre-write state of §1.3 — the append emits, in this order: the H1 of §2, the machine header of §2, one complete `## 회차 1` block, and the terminator. Nothing else. This is the only place the contract assigns emission of the file header to a writer; the table constraint above governs every later append, where the file already exists.
- **The added side is bound by position, not by count — and the bound is the block, not the file.** A count-only gate passes a forged field line spliced into an existing block's frozen tail (§2.3). `at or after` is deliberate — the heading is itself an added line. **The upper bound is the next block boundary, not the terminator**: a file-wide bound is *more* permissive the earlier the new block is placed. `or the terminator, whichever comes first` keeps the last block bounded. **The new heading is additionally required to be the file's last**, which makes file order agree with the `회차` numbering §2.9 reads. **One blank line is outside the lower bound, and nothing else is**: the separator blank immediately before the new heading carries no schema content. A blank added anywhere else is bound exactly as a non-blank line is. **Blank** means `^[[:space:]]*$`. **An added terminator line is itself a construction fault**: it reaches the added side only where the pre-write bytes lacked it, which is the truncated state §2.5 fails closed on, so the gate discards the temp and reports rather than erase the evidence of the truncation.
- **`처리 기록` is exactly one per closed block, not at most one.** `at most one` admits zero, and a `처리됨` block with no `처리 기록` is malformed under §2.2. **`exactly one` excludes two just as firmly**, and duplication is a property of the file, not of the diff, so no diff constraint can see it. Therefore **a block already carrying a `처리 기록` line is not a member of any close set**, and writing a second one into it is a construction fault under the rule above. The gate is the backstop; the close set is the mechanism.
- `sed -i ''` is forbidden, and the rule is **manually disciplined** because `lint-bash-portability.sh` scans only `*.sh` files. An in-place edit has neither a temp nor a rename, so it bypasses both §1.4's whole-file discipline and §1.3's compare-and-swap. Build the whole file and `mv` it (§1.3).

### 2.7 Reader predicates

- `unprocessed(sidecar)` — holds iff at least one block has `상태: 대기`.
- `surfaceable(block)` — a **further** filter on `사용자 라우팅`, applied only to un-processed blocks. It exists so that a block can be un-processed and still never be shown to the user. **This file fixes the predicate's name and its domain, and does not yet fix its mapping**: which of `사용자 라우팅`'s four values are surfaceable is written down nowhere — not here, and not in any consumer. That omission is **recorded as a debt, not delegated**; `미응답` is the value most likely to be read in opposite directions. **The debt is bounded so that its worst outcome is a repeated prompt and never a lost finding**: until the mapping is fixed, a reader does not close a block it did not surface — a block the filter removed is left `상태: 대기`, so `unprocessed` stays true and it returns at the next re-convergence. **The divergence is disclosed on both sides, on the surface the user can see.** A reader implemented before the mapping is fixed states the mapping it applied, on the same user-facing surface where it raises or declines to raise blocks. A writer that emits a value in the belief it will be raised says so on its own failure surface at write time, because the user is the only party positioned to notice that the two do not agree.

The two are not interchangeable: `surfaceable` decides *whether to ask*; the closing rule (§2.6 **close**, driven by the owning SKILL.md's routing policy) decides *whether it comes back*. A block that is filtered but never closed returns forever.

### 2.8 Read-time derivation of the design document's state

**A sidecar never asserts the current state of the design document.** The reader determines it directly, with **two greps plus an empty-range check** over the targeted `### R<n>` range (from `^### R<n>\.` to the next `^### ` or `^## `):

1. **Is the item flipped?** Match the verification contract's detection grammar with the key `검증 등급` and the value pinned to the terminal-token set. A hit means the document carries the flip; no hit means it is still at the save-time residual token.
2. **How many note lines?** Count lines matching the same grammar with the key `구현 시 검증 기록`. `0` means nothing to remove; `1` is the normal flipped state; **`≥2` is a compounded duplicate**, which no other check in the system detects.
3. **Empty range** (no such heading at all) means the item was migrated or removed by an earlier re-convergence — route to the already-resolved disposition, not to the reset path.

Grep 1 derives the state; grep 2 counts the notes and is the only duplicate detector in the system. Both are needed because **their disagreement is itself a malformedness signal**: a grep-1 hit with a grep-2 count of `0` is precisely the verification contract's malformed R-item — a terminal token with no adjacent `구현 시 검증 기록` line. Surface it and route to neither the flipped nor the un-flipped path; do **not** read that `0` as "nothing to remove".

Field 7 `검증 등급` is not in tension with the opening sentence. It records the verdict `implement` **reached at `관측 일시`**, which may never have been written to the document — finding out is what grep 1 is for. That record is bounded by the unavailable-observation rule of §2.2: where the observation could not be recorded, field 7 carries `검증불가(드리프트)` even where the writer's own reading was a refutation. Where the stored token and grep 1 disagree, **grep 1 wins**: the block's verdict is evidence of what was observed, never of what the document says.

### 2.9 Read-time grouping

Group blocks by `대상 항목` **verbatim** — the whole composite anchor, unparsed. **The order is fixed: filter, then group, then charter.** `surfaceable` (§2.7) is applied to the un-processed blocks first, and only blocks that survive it are grouped; a group with no surviving block is not raised at all. Run the empty-range check of §2.8 on a group **before** taking its charter, so a migrated or renumbered item is disposed of without judgment. Then take the charter from the **newest** of that group's surviving blocks — never from a block the filter removed. **Evidence strength is drawn from a deliberately wider set**: every block in the file carrying the same `대상 항목`, processed ones included, so a history like *drift first, refutation later* stays whole. A processed block contributes as history and is never re-raised. A file where `unprocessed` (§2.7) holds but no group survives the filter is a normal state, not a defect. ***Newest* is the greatest `회차 <N>`** — never `관측 일시`, whose value grammar this contract never fixes. Ties break on file order and the later heading wins. Keying on the item alone keeps *drift first, refutation later* as one group with one owner.

**Do not rewrite a block's `대상 항목` anchor** after the underlying item is migrated or renumbered. The anchor is a historical reference, and the frozen-tail invariant covers it; anchor-repair duties apply to the design document, never to the sidecar.

The key is therefore **nominal and deliberately unstable**, and the three mutation branches take three different dispositions, not one. **The number is vacated** — the item was deleted, or renumbering left `R<n>` unoccupied: the empty-range check fires and the old group is disposed of without judgment. **The number is re-occupied by a different item**: the check does not fire, and the old group charters against a range that now belongs to someone else. **The item is retitled without renumbering**: the check does not fire either, and a *live* item is left with two groups that know nothing about each other. The last two branches are **residuals that are accepted, not disposed of**; only the first is actually routed. Do not derive a key by parsing `R<n>` out of the anchor: it would silently **merge** two different items' histories across a renumbering. This contract does not require a title comparison — the retitle branch is undetected by choice, not by impossibility.

### 2.10 The field-warrant test

> **A sidecar field is warranted iff the fact it carries — as that fact held at `관측 일시` — cannot be recovered from disk at read time.**

Tree state at observation time is unrecoverable — the tree keeps changing — so it is a field. The design document's **current** state is one grep away (§2.8), so it is **not** a field. What the document said at `관측 일시` is a different fact and is not recoverable at all, which is what warrants the verbatim copies of §2.2 (`주장`, `기대 결과`, `실패 시 영향`, `분류`, the `R<n>` heading); §2.3 already fixes their semantics — true at `관측 일시`, claiming nothing about now. The observation payload, the substitution map, and the recipe **as actually run** are unrecoverable, so they are fields. The recipe's text as the document carries it is **not** a field: it is current, recoverable, and in any case determined by field 15 together with field 16. Apply the test to any newly proposed field rather than re-litigating a rejected one: **a stored snapshot of another mutating file presented as that file's current state** is the shape this test exists to exclude.

---

## 3. The design-drift sidecar — `docs/design-drift/{slug}.md`

Records where an implementation **knowingly diverged** from the design document it was built from, so an independent reviewer can see the divergence instead of having to rediscover it. Header:

```
# 설계 이탈 기록 — {slug}
<!-- cc-design-drift v1; writer=implement; reader=review; owner-doc=<document key>; NOT a design doc; mechanism-local, never staged by a skill -->
```

**Why this is not `## 2` with different fields.** This one has **one writer and a read-only reader**: `review` consumes the file to ground a `design-conformance` finding and never writes to it, so there is no `상태` field, no disposition, and no close form.

**Self-scoring is not what this creates.** A block is evidence, not a verdict; the one approval field records a **user's** approval, which the writer transports rather than issues.

### 3.1 Deviation blocks

Deviations accumulate over the life of an implementation, so blocks **accumulate in one file** — one file per design document. Each block is `## 이탈 <N>`, where `N` is `max(existing) + 1` re-derived from `$SNAP`, the snapshot §1.3 takes on this attempt, under the same rules and the same fence-aware tokenizer §2.1 uses. On the creation write the maximum is over the empty set and `N` is 1.

### 3.2 Field schema — 8 fields, fixed order

| # | Field | Required | Notes |
| --- | --- | --- | --- |
| 1 | `관측 일시` | always | ISO date; the reference point for every other field in the block |
| 2 | `티어` | always | which binding tier the deviated-from material sat in, **at `관측 일시`** |
| 3 | `대상 섹션` | always | the design document section identity that determined field 2 — a section heading, plus the decision or issue identifier where the section has them |
| 4 | `설계 진술` | always | what the design said, **verbatim**, re-read from the document at write time and copied — never restated from context |
| 5 | `구현 결과` | always | what was built instead |
| 6 | `사유` | always | why the divergence was taken |
| 7 | `승인` | always | see the closed vocabulary below |
| 8 | `영향 범위` | always | the repo paths the divergence lands in, so a reviewer can scope its blast radius without inferring it |

Field lines use the CANON rendering of `_common/verification.md`: bold key, no leading bullet, one ASCII space after the colon. A payload-bearing field is fenced per §2.5, whose fence and truncation rules apply here unchanged.

**Every block is frozen from the instant it is appended.** No field has a mutable region and no reader writes to this file, so §2.3's frozen-tail invariant applies to the whole block rather than to a tail of it.

### 3.3 Closed vocabularies

| Field | Values |
| --- | --- |
| `티어` | `구속` \| `참고` |
| `승인` | `사용자 승인` \| `불요(참고 티어)` |

`승인` has exactly two values because the tier already decides which is admissible: a `구속`-tier deviation is only ever taken under explicit user approval, and a `참고`-tier deviation never needs one. A `구속`-tier block carrying `불요(참고 티어)` is therefore **malformed**, not merely unusual — it asserts a binding-tier divergence that nobody approved, which is the one combination this schema exists to make unwritable.

### 3.4 Write form and its diff gate

One write form: **append**. The writer emits a whole new `## 이탈 <N>` block with all 8 fields, through the compare-and-swap of §1.3. Its diff gate is the §2.6 append gate applied to this schema — **0 removed lines**, and every added line inside the new block. A write that removes or edits a line of an existing block fails the gate: `## 3` has no rewrite form, and `sed -i ''` is forbidden here for the same reason §2.6 forbids it.

### 3.5 Reader predicate

`review` reads the file only after the §1.2 read guard passes. A block is **groundable** iff it is well-formed under §3.2 and §3.3; a malformed block is surfaced to the user rather than consumed, never silently skipped. There is no unprocessed/processed distinction — the reader takes no disposition, so every groundable block is available on every read, and a reviewer that has already seen one is not a state this file tracks.

## 4. A base-owned file beside the visual extracts

§1.6 proves an extract's ownership by the link file that pins it. **One headerless file in that directory is not an extract and no link file pins it:** `docs/visual/support.history`, the base-shared history of the `support.js` hashes a replacement overwrote, one sha256 per line. It is append-only — a writer re-reads it just before the §1.3 rename and writes the union of those lines and its own — and only the two writes that overwrite `support.js` with different bytes write it: the attended `덮고 재고정` and the unattended publish stage's `승인` branch. Its owner is the base, not a sidecar, so it is outside §1.6's link-file ownership rule rather than an extract without an owner.
