---
name: closing-tribunal-loop
description: "PR-only close-out after tribunal-loop: triage findings, fix or file follow-ups, revalidate the changed diff, and document every round as a PR comment."
---

# Closing the Tribunal Loop

`tribunal-loop` is one review round; **closing the loop is iterative and PR-only**. Every code change changes the diff, so re-run until the arbiter returns **zero `critical` and zero `high` findings** on the latest diff (medium/low go to YAGNI triage) **and** CI is proven green on `LOCAL_HEAD`. Every round is documented as a PR comment — session chat is not the audit trail. Be token-frugal: read only cited files and exit early only if the latest diff already has a posted closing comment, green CI, and verified merge evidence (`scripts/ensure-merge-evidence.sh`). Applicability & mistakes: `references/loop-playbook.md`.

## PR prerequisite (hard)

This skill **requires an open GitHub PR** for the current branch (no local-only close-out). Before `git push` or enforcing `state == OPEN`, check `gh pr view` and prior PR comments for a recorded **Path B**. If a prior comment already recorded Path B (even on an already-closed stalled PR), finish that recorded restructure without pushing or opening a new round. Otherwise run `git push`, refresh `gh pr view --json number,url,headRefOid,baseRefName,headRefName,state`, and require `state == OPEN` and `LOCAL_HEAD` (`git rev-parse HEAD`) == `PR_HEAD` (`headRefOid`). Stop and push/open a PR if they diverge. The round comment's **HEAD** must be this full sha (`references/loop-playbook.md`).

## Frozen Delivery Contract

Before triage, freeze the original task outcome, acceptance checks, preserved invariants, and exclusions using only explicit user, issue, PR, or plan text. Never invent missing acceptance criteria, invariants, or exclusions. Findings may prove the diff violates that contract; they do not redefine the task. Expand the PR only for a verified defect caused/exposed by the diff required by the frozen acceptance checks or removing a material regression. Do not expand investigation for adjacent concerns beyond evidence already present — file a follow-up only with sufficient evidence, else record or drop it in **the round PR comment**.

## The Loop

Flow: Resolve open PR → `tribunal-loop` on PR HEAD → valid quorum? (no → retry same `HEAD` without posting a round marker, max 2) → Per-finding triage → Select Path A or Path B (R5+ when a blocking finding exists) → Post round PR comment → Recorded outcome? (no blocking finding → `required-checks.sh on LOCAL_HEAD` → `ok=true` or recorded `ci="none"` → `scripts/ensure-merge-evidence.sh` → **DONE**, else refuse to merge; R1–R4 or R5–R6 Path A → fix + push + repeat; Path B (R5–R6 ineligible, R7+, or clean-reval) → Execute Path B restructure). Default panel: 3 legs from `scripts/review-panel.tsv` (`TRIBUNAL_MIN_OK_LEGS` floor default 2).

### Round number (resume-safe)

Never hardcode round 1 on a PR with prior comments. Before each round, derive `PRIOR_MAX` from existing `<!-- tribunal-round:N -->` markers across all PR comments and `RESTRUCTURE_COUNT` from `<!-- tribunal-restructure:K -->` in the PR body (`references/loop-playbook.md`), and set `ROUND=$((PRIOR_MAX + 1))`. Reject duplicate `(round, HEAD)` posts. Round counts are **cumulative on the PR**, not per session. Every post-Round-5 review round must use its real sequential marker (`<!-- tribunal-round:6 -->`, `<!-- tribunal-round:7 -->`, …) and full tribunal quorum — never rename a round (e.g. "final exact-head check", "rebind round") or downgrade to a single-model review to evade counting. Persist the collection path and manifest/proof digests across CI waits (make PR-body edits before collection or after `ensure-merge-evidence.sh`). Resuming after a clean round whose `HEAD` is unchanged and CI was pending re-runs `required-checks.sh` only — do **not** re-invoke `tribunal-loop` unless `HEAD` changed or the retained proof no longer verifies (lost collection or base/body drift — in which case re-run full-quorum revalidation against the current base with the next numbered round and fresh proof). Once `required-checks.sh` settles on that unchanged `HEAD`, update the `CI:` line in place on that existing numbered comment (preserving the round marker and verdict), then run `scripts/ensure-merge-evidence.sh` before declaring **DONE**. On resume at `PRIOR_MAX >= 5`:
- Recorded **Path B** (even if the stalled PR is already closed): finish the recorded restructure with no further patch or review round.
- Recorded **Path A** on the current `PR_HEAD`: finish and push that recorded fix before starting `ROUND`; on a new pushed `HEAD`, run `ROUND` (capped at R7).
- Clean round `>= 5` whose `HEAD` changed from a CI fix or base merge, or whose retained proof no longer verifies (lost collection or base/body drift): run full-quorum revalidation `ROUND` (exempt from the R7 cap); any new blocking finding goes straight to **Path B**.
- Blocked round `>= 5` with no recorded path (or `PRIOR_MAX >= 7` with any blocking finding remaining): run **Path A/B** eligibility now (R5–R6 only) or go straight to **Path B** (R7+). Backfill `Recovery path:` by fetching that matching round comment's `.id` and full `.body`, then `gh api -X PATCH repos/${OWNER_REPO}/issues/comments/<comment_id>` preserving full original body (including `<!-- tribunal-round:N -->`, `HEAD`, dispositions, and `CI:`) and only inserting or updating `Recovery path:`, rather than posting a duplicate round comment.

### Round lifecycle (order is mandatory)

Before each re-collection, carry earlier entries in `$PRIOR_REJECTIONS` (initially `[]`), and save rejected/dropped conflicts or triage outcomes as `{title,file,reason}` in `$ROUND_REJECTIONS`:
```bash
jq -s '.[2] + [.[1].provider_assessment[].false_positives[] | select(length > 0) | {title:.,file:"",reason:.}] + .[0] | reduce .[] as $r ([]; if index($r) then . else . + [$r] end)' "$PRIOR_REJECTIONS" "$PREVIOUS_ARBITRATION" "$ROUND_REJECTIONS" > "$NEXT_REJECTIONS"
```
Resolve original titles/files from retained provider findings where possible (leave unknown files empty), pass `--prior-rejections "$NEXT_REJECTIONS"` to `collect`, and retain it for the next round. Accepted conflicts must never enter it.

After each `tribunal-loop` (including the final close):
0. **Check quorum first (before triage or numbered posting):** If `< min_ok_legs` succeeded, do **not** triage, do **not** update `--prior-rejections`, and do **not** post `<!-- tribunal-round:N -->`. Log an unnumbered `<!-- tribunal-quorum-failure -->` note containing that exact `HEAD` so `PRIOR_MAX` never advances. **Max 2 retries per `HEAD`** (3 total attempts). Before invoking `tribunal-loop` on resume, if `>= 3` unnumbered `<!-- tribunal-quorum-failure -->` notes already match the current `HEAD`, escalate immediately instead of launching a 4th attempt. After logging the current failure note, retry `tribunal-loop` on the **same `HEAD`** while the count of `<!-- tribunal-quorum-failure -->` notes for that `HEAD` is `<= 2`, without pushing or consuming Path A/B or the restructure cap; once the count reaches `3` (3rd failure on the same `HEAD`), escalate with the missing-evidence unblock condition. Count failure notes for a `HEAD` **after** the latest `<!-- tribunal-quorum-reset -->` note matching that `HEAD` (posted only once the recorded missing-evidence blocker is verified resolved, so resolving a provider outage unblocks the same `HEAD` cleanly while preserving the automatic 3-attempt cap).
1. **Triage** findings (verify; decide fix-in-PR / follow-up / reject; file follow-ups and record rejects).
2. **Post and verify** the round PR comment for `(ROUND, LOCAL_HEAD)` **before** applying code fixes for that verdict (use `will-fix` for uncommitted fixes; never reverse to fix-before-comment). Use `references/round-comment.md` (`<!-- tribunal-round:N -->`, `gh pr comment --body-file`), including `CI:`, `Scope blockers remaining:`, and (at R5+) `Recovery path:` inside this **original** numbered comment.
3. If any blocking finding (verified `critical`/`high` or `must-remove-before-merge` scope finding) remains: route through the round gate before any edit — **clean-round revalidation** or **R7+**: run **Path B** without pushing another patch; **R1–R4**: apply fixes + tests, **push**, re-check `LOCAL_HEAD == PR_HEAD`, run next round; **R5–R6**: follow **Path A** (fix, push, run next round) only if recorded in Step 2, else run **Path B** without pushing another patch.
4. If zero blocking findings (with valid quorum): run CI-proven green on `LOCAL_HEAD` below; stop at **DONE — ready to merge / hand off** only when it passes and `scripts/ensure-merge-evidence.sh` accepts that sealed `LOCAL_HEAD` (keep a cleared PR open while pending CI finishes).

### CI-proven green (refuse-to-merge)

Before declaring **DONE**, evaluate CI on `LOCAL_HEAD` (do not rely on `gh pr checks` alone — the script queries REST check-runs for the exact sha):
```bash
OWNER_REPO="$(gh repo view --json nameWithOwner -q .nameWithOwner)"
PLUGIN_ROOT="${TRIBUNAL_PLUGIN_ROOT:-${CLAUDE_PLUGIN_ROOT:-${CODEX_PLUGIN_ROOT:-${PLUGIN_ROOT:-${GROK_PLUGIN_ROOT:-${MUSE_PLUGIN_ROOT:-}}}}}}"
[ -f "${PLUGIN_ROOT}/scripts/required-checks.sh" ] || { echo "Set PLUGIN_ROOT to tribunal-review dir" >&2; exit 1; }
CI_EC=0; PR_BASE="$(printf '%s' "$PR_JSON" | jq -er .baseRefName)"
CI_JSON="$(bash "${PLUGIN_ROOT}/scripts/required-checks.sh" --repo "$OWNER_REPO" --sha "$LOCAL_HEAD" --base "$PR_BASE")" || CI_EC=$?
```
Repos using external CI check apps that post later must configure required checks (`ci="none"` cannot see unposted checks).
- Exit 0 (`ok=true`), or exit 1 only when `ok=false`, `ci="none"`, and `reason="no CI configured"`: record the **CI:** line (copy **no CI configured** verbatim and include full `CI_JSON` when `ci="none"`), then run `scripts/ensure-merge-evidence.sh` on `LOCAL_HEAD` with the verified collection and manifest/proof digests before **DONE — ready to merge / hand off**. It never posts `OTT-REVIEW` for blocking verdicts, missing quorum/proof, pending/failed CI, or a changed head.
- Any other non-zero exit or `ok=false` (missing/pending/failed checks or unreadable requirements): **refuse to merge**; record full `CI_JSON` and **CI:** summary in the round PR comment and stop.

## Per-Finding Triage

Triage the arbiter's deduplicated findings (`T-001`, …) against actual code (or a 30s repro; never trust consensus alone) and record one outcome per finding in the round PR comment:

| Outcome | When |
|---|---|
| **Fix in this PR** | Verified bug caused/exposed by this diff, required by frozen acceptance checks or removing a material regression |
| **File follow-up issue** | Verified, actionable bug that is pre-existing or out of PR scope (`references/follow-up-issue.md`, cross-link PR ↔ issue) |
| **Reject** | Verified false positive |

Before filing a product-code follow-up, run `work-item-triage`'s proposed-item check when installed (else comment on a covering open issue, or skip when filing is not the smallest adequate response); the round comment records the covering-issue link or the skip reason as the outcome. Note: tribunal/review-machinery follow-ups bypass that gate (biased toward filing; still dedupe). Use the smallest causal fix consistent with the existing architecture; validate the reproduced finding and original acceptance checks only. Use one commit per finding (or related cluster) tagged `tribunal T-001` in the message body.

## Stop Condition

Closes on **zero `critical` and zero `high`** on the latest diff (with valid quorum and zero `must-remove-before-merge` scope findings), the CI gate above passing for `LOCAL_HEAD` (green or recorded `ci="none"`), **and** `scripts/ensure-merge-evidence.sh` succeeding on that sealed `LOCAL_HEAD`. **Never open another round for `medium`/`low` findings** once the arbiter establishes zero critical and zero high with valid quorum and no scope blocker — even if an individual provider returned `NEEDS_WORK` on medium/low findings; close immediately and YAGNI-triage them in the closing round PR comment. Refuse to merge when required checks are missing, pending, or failed. A `high` is cleared when fixed, re-rated below high by the arbiter (failed 3b-0), or descoped (mechanism removed + follow-up or covering issue linked). Always post a final round comment on close (even round 1) with the **CI:** line.

- **YAGNI triage (leftover medium/low at close):** File a follow-up only if reachable/real and worth acting on; otherwise drop it in the **closing round PR comment** (never silent; optional PR-body mirror `Tribunal: N low findings dropped (YAGNI) — <reason>`).
- **Retry:** While any blocking finding remains in R1–R4 (or R5–R6 under Path A; never YAGNI-drop them).
- **Round 3 — checkpoint:** Post PR comment + progress note to caller; do not stop.
- **Round 5 — autonomous recovery gate (do NOT stop and wait for the owner):** Post the Round 5 PR comment recording the chosen path, then take Path A or Path B autonomously (`references/loop-playbook.md`):
  - **Path A — Bounded recovery (Rounds 6–7, max 2 extra rounds):** Eligible at Round 5 and re-checked after Round 6 only when standing **blocking findings** (`critical`/`high` or `must-remove-before-merge` scope findings) are non-empty, discrete, and shrinking (not a repeating finding class), the diff is bounded and single-concern, and no reviewer truncated or refused the diff.
  - **Path B — Autonomous restructure (trigger at Round 5/6 whenever Path A does not hold, or at Round 7+ if any blocking finding remains):** Never grind into Round 8+ and **never push another patch onto the stalled PR**. Choose the option **before** closing the stalled PR, then finish autonomously via one of: (1) **Split** a multi-topic or oversized PR into smaller, single-concern PRs (close stalled PR with summary, open linked splits); (2) **Simplify / replace** the contested mechanism on a fresh, smaller PR (drop the accumulating guard/parser/wrapper stack for a smaller causal fix, fixed allowlist, or structured contract; close stalled PR); or (3) **Verify-already-solved / descope** — if `origin/<default>` already prevents the target harm, close with proof and no replacement; otherwise close the stalled PR and open a smaller linked core PR with only the non-converging sub-mechanism descoped to a follow-up issue.
  - **No bypass PRs & bounded restructures:** Never close a PR and open a replacement with the same unsplit diff or same contested design just to reset `PRIOR_MAX`. Every replacement PR must link the closed PR, state concretely what was split/removed/architecturally changed, and include `<!-- tribunal-restructure:K -->` in its **PR body** (incremented from the closed PR's PR-body marker; default `0` → `1`). If `K >= 2` and blocking findings still cannot converge, escalate with the concrete blocker and unblock condition.
  - **Escalate only on human-only gates or exhausted restructures:** Stop and escalate to the owner only when blocked by a legal, financial, credential, or irreversible product-direction decision with no safe autonomous subset, or after `<!-- tribunal-restructure:2 -->` fails to converge — never merely because the round counter reached 5.

## Step-back workflow (anti-spiral)

- **Rounds 1–2:** Address findings directly.
- **Round 3+ while gate open:** Enter step-back mode — stop adding guards; if findings share a *class* (design problem), choose one and record it in the round PR comment. Treat repeating same-class findings (e.g. heuristic/regex parsers where each patch spawns a sibling edge case) and oversized/multi-topic diffs (or any provider truncating/refusing the diff) as design signals: collapse or descope the class now, or take Path B at Round 5 instead of burning Rounds 6–7:
  - **Simplify** within original acceptance criteria and existing architecture so the class disappears (broader redesign → descope or escalate).
  - **Descope** — remove contested mechanism + file follow-up or link covering issue.
  - **Confirm-unreachable** — arbiter down-rates under 3b-0 / `reachability.md`.
- **Falsifiable output:** Must produce (a) collapsed class with no-net-increase in defensive mechanisms (added ≤ removed), (b) descope + linked follow-up or covering issue, or (c) arbiter ruling the class fails 3b-0. Stay in step-back on later stalled rounds.

## Related

`tribunal-loop` | `scripts/required-checks.sh` | `scripts/ensure-merge-evidence.sh` | `references/loop-playbook.md` | `references/round-comment.md` | `references/follow-up-issue.md` | `superpowers:receiving-code-review`
