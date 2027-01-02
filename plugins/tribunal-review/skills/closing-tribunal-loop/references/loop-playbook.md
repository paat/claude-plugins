# Closing Tribunal Loop — Playbook & Common Mistakes

Reference guide for `closing-tribunal-loop` when checking applicability, PR/round shell setup, and failure modes.

## When to Use / Don't Use

**Use when:**
- Just ran `tribunal-loop` on a branch with an **open PR** and the verdict is `NEEDS_WORK` or `BLOCK`.
- Made a code change in response to a tribunal finding (any change → re-run required).
- About to mark the PR ready / merge / hand off, without re-running tribunal since the last commit.
- Resuming an unfinished **Path B** on a closed stalled PR. Finish that restructure. Do not skip it and do not open a new PR first.
- Re-running `required-checks.sh` on a clean round with pending CI and an unchanged `HEAD`, then `scripts/ensure-merge-evidence.sh` once those checks pass. This is a valid use. Do not skip it and do not open a new PR first.

**Don't use when:**
- There is no open PR for the current branch, except the two resumes above (unfinished Path B on a closed stalled PR, or `required-checks.sh` on a clean round with pending CI). Otherwise open one first.
- Verdict is `APPROVE` with zero critical/high on the current diff **and** the closing round comment is already posted.
- Reading findings only (no code change planned) and not documenting a round.
- Documentation-only change or tribunal is not being run.

## Loop Diagram

```dot
digraph close_tribunal {
    "Resolve open PR" [shape=box];
    "tribunal-loop on PR HEAD" [shape=doublecircle];
    "Valid quorum?" [shape=diamond];
    "Per-finding triage" [shape=box];
    "Select Path A or Path B (R5+)" [shape=diamond];
    "Post round PR comment" [shape=box];
    "Recorded outcome?" [shape=diamond];
    "Apply fixes + tests" [shape=box];
    "Push to PR branch" [shape=box];
    "Execute Path B restructure" [shape=box];
    "Closed with proof (no replacement)" [shape=doublecircle];
    "Escalate blocker" [shape=doublecircle];
    "required-checks.sh on LOCAL_HEAD" [shape=diamond];
    "ensure-merge-evidence.sh" [shape=box];
    "DONE — ready to merge / hand off" [shape=doublecircle];
    "Refuse merge; record CI JSON" [shape=box];

    "Resolve open PR" -> "tribunal-loop on PR HEAD";
    "tribunal-loop on PR HEAD" -> "Valid quorum?";
    "Valid quorum?" -> "tribunal-loop on PR HEAD" [label="no (same HEAD retry, max 2; no round marker)"];
    "Valid quorum?" -> "Escalate blocker" [label="quorum retries exhausted"];
    "Valid quorum?" -> "Per-finding triage" [label="yes"];
    "Per-finding triage" -> "Select Path A or Path B (R5+)" [label="R5+ blocking finding"];
    "Per-finding triage" -> "Post round PR comment" [label="no R5+ blocking finding"];
    "Select Path A or Path B (R5+)" -> "Post round PR comment";
    "Post round PR comment" -> "Recorded outcome?";
    "Recorded outcome?" -> "required-checks.sh on LOCAL_HEAD" [label="no blocking finding"];
    "Recorded outcome?" -> "Apply fixes + tests" [label="R1-R4 or R5-R6 Path A"];
    "Recorded outcome?" -> "Execute Path B restructure" [label="Path B (R5-R6 ineligible, R7+, or clean-reval)"];
    "Apply fixes + tests" -> "Push to PR branch";
    "Push to PR branch" -> "tribunal-loop on PR HEAD";
    "Execute Path B restructure" -> "Closed with proof (no replacement)" [label="already solved on default"];
    "Execute Path B restructure" -> "Resolve open PR" [label="split / simplify / descope (K+1 <= 2)"];
    "Execute Path B restructure" -> "Escalate blocker" [label="K >= 2 or human-only gate"];
    "required-checks.sh on LOCAL_HEAD" -> "ensure-merge-evidence.sh" [label="ok=true or recorded ci=none"];
    "ensure-merge-evidence.sh" -> "DONE — ready to merge / hand off" [label="evidence posted or already present"];
    "required-checks.sh on LOCAL_HEAD" -> "Refuse merge; record CI JSON" [label="all other failures"];
}
```

## PR & Round Shell Helpers

```bash
PR_JSON="$(gh pr view --json number,url,headRefOid,baseRefName,headRefName,state)" || { echo "Failed to fetch PR" >&2; exit 1; }
PR_NUMBER="$(printf '%s' "$PR_JSON" | jq -er .number)"
PR_URL="$(printf '%s' "$PR_JSON" | jq -er .url)"
PR_STATE="$(printf '%s' "$PR_JSON" | jq -er .state)"
OWNER_REPO="$(printf '%s' "$PR_URL" | sed -E 's#^https://[^/]+/([^/]+/[^/]+)/pull/[0-9]+.*#\1#')"
[ -n "$OWNER_REPO" ] && [ "$OWNER_REPO" != "$PR_URL" ] || { echo "Failed to resolve PR repo from URL" >&2; exit 1; }
PR_BODY="$(gh pr view "$PR_URL" --json body -q .body)" || { echo "Failed to fetch PR body" >&2; exit 1; }
RESTRUCTURE_COUNT="$({ grep -oE '<!-- tribunal-restructure:[0-9]+ -->' <<< "$PR_BODY" || true; } \
  | { grep -oE '[0-9]+' || true; } | sort -n | tail -1)"
RESTRUCTURE_COUNT="${RESTRUCTURE_COUNT:-0}"
# Filter to trusted repo authors (extend allowlist if posting via a bot identity).
COMMENTS_PAGES="$(gh api --paginate --slurp "repos/${OWNER_REPO}/issues/${PR_NUMBER}/comments")" \
  || { echo "Failed to fetch PR comments" >&2; exit 1; }
LATEST_ROUND_BODY="$(jq -r '
  [.[][]
    | select((.author_association // "") | IN("OWNER","MEMBER","COLLABORATOR"))
    | select((.body // "") | test("<!-- tribunal-round:[0-9]+ -->"))
    | . + {round: ((.body | [match("<!-- tribunal-round:([0-9]+) -->"; "g").captures[0].string | tonumber]) | max)}
  ] | sort_by(.round, .id) | last | .body // ""
' <<< "$COMMENTS_PAGES")"
# Recorded Path B (even on an already-closed stalled PR): finish that restructure before git push; do not open a new round.
RESUME_ACTION="review"
if grep -Eq '^[[:space:]]*(-[[:space:]]*)?(\*\*)?Recovery path:(\*\*)?[[:space:]]+Path B([[:space:]]|$|—|-)' <<< "$LATEST_ROUND_BODY"; then
  RESUME_ACTION="path-b"
  echo "Recorded Path B (RESTRUCTURE_COUNT=${RESTRUCTURE_COUNT}) — finish restructure without git push or a new round" >&2
fi
if [ "$RESUME_ACTION" = "review" ]; then
  # This git push / ROUND path applies only when a review round or fix push is needed. On resume after a clean round whose HEAD is unchanged and CI was pending, run required-checks.sh only and skip git push and tribunal-loop unless the retained proof no longer verifies. Once those checks pass, run scripts/ensure-merge-evidence.sh before DONE — ready to merge / hand off.
  [ "$PR_STATE" = "OPEN" ] || { echo "PR #${PR_NUMBER} is ${PR_STATE} (expected OPEN)" >&2; exit 1; }
  git push
  PR_JSON="$(gh pr view "$PR_URL" --json number,url,headRefOid,baseRefName,headRefName,state)" || { echo "Failed to fetch PR" >&2; exit 1; }
  PR_STATE="$(printf '%s' "$PR_JSON" | jq -er .state)"
  PR_HEAD="$(printf '%s' "$PR_JSON" | jq -er .headRefOid)"
  LOCAL_HEAD="$(git rev-parse HEAD)"
  [ "$PR_STATE" = "OPEN" ] && [ "$LOCAL_HEAD" = "$PR_HEAD" ] || { echo "PR state/HEAD mismatch" >&2; exit 1; }
  COMMENTS_PAGES="$(gh api --paginate --slurp "repos/${OWNER_REPO}/issues/${PR_NUMBER}/comments")" \
    || { echo "Failed to fetch PR comments" >&2; exit 1; }
  PRIOR_MAX="$(jq -r '[.[][] | select((.author_association // "") | IN("OWNER","MEMBER","COLLABORATOR")) | (.body // "") | match("<!-- tribunal-round:([0-9]+) -->"; "g").captures[0].string | tonumber] | max // 0' <<< "$COMMENTS_PAGES")"
  ROUND=$((PRIOR_MAX + 1))
fi
```

## Round 5+ Recovery Decision Matrix

Do **not** stop and wait for the owner just because `ROUND == 5`. A **blocking finding** is any verified `critical`/`high` finding or `must-remove-before-merge` scope finding. Path A eligibility is defined once in `SKILL.md` (`Stop Condition`): standing blocking findings are discrete and shrinking, the diff is bounded and single-concern, and no reviewer truncated or refused the diff.

| Signal | Action |
|---|---|
| Quorum failed (`< min_ok_legs`) | Retry `tribunal-loop` on the **same `HEAD`** (max 2 retries per HEAD; 3 total attempts). Each failure is an unnumbered `<!-- tribunal-quorum-failure -->` note containing that exact `HEAD`. Count those notes for a `HEAD` after the latest `<!-- tribunal-quorum-reset -->` matching that `HEAD` (posted only once the recorded missing-evidence blocker is verified resolved, so a resolved provider outage unblocks the same `HEAD` and keeps the 3-attempt cap). After logging, retry while that count for the `HEAD` is `<= 2`; once the count reaches `3`, escalate with the missing-evidence unblock condition. Never push or trigger Path B |
| Zero blocking findings with valid quorum (even if a provider returned `NEEDS_WORK` on `medium`/`low`) | **Close immediately** — when `HEAD` is unchanged and CI was pending, re-run `required-checks.sh` only (do not re-invoke `tribunal-loop` unless `HEAD` changed or the retained proof no longer verifies — lost collection or base/body drift triggers a full-quorum revalidation in the next numbered round), then `scripts/ensure-merge-evidence.sh` once checks pass, keep PR open if CI is pending, YAGNI-triage medium/low in the closing PR comment, never open another round |
| Round 5 or 6 with blocking findings meeting **Path A** in `SKILL.md` | **Path A** — record `Path A` and current `HEAD` in the round comment, then fix/push/run next round (on resume with unchanged `HEAD`, finish the fix before consuming another round) |
| Round 5 or 6 with blocking findings failing **Path A** | **Path B — Autonomous restructure** (choose option before closing the PR; never push another patch onto the stalled diff) |
| Round 7+ finished with blocking findings still remaining (`PRIOR_MAX >= 7`) | **Path B — Autonomous restructure** (never grind into Round 8+; if Round 7 cleared all blockers, wait for CI instead) |
| Clean round `>= 5` whose `HEAD` later changes from a CI fix or base merge | Full-quorum revalidation round (exempt from R7 cap); any new blocking finding goes straight to **Path B** |
| Human-only gate (legal, financial, credential, irreversible product direction) with no safe autonomous subset, or `<!-- tribunal-restructure:2 -->` still non-converging | **Escalate** with concrete blocker and unblock condition |

**Path B options (choose BEFORE closing the stalled PR):**
1. **Split** a multi-topic or oversized PR into smaller, single-concern PRs (then close stalled PR with summary).
2. **Simplify / replace** the contested mechanism on a fresh, smaller PR (drop accumulated guards/parsers/wrappers in favor of a smaller causal fix, fixed allowlist, or structured contract; then close stalled PR).
3. **Verify-already-solved / descope** — if `origin/<default>` already prevents the target harm, close with proof and no replacement; otherwise close the stalled PR and open a smaller linked core PR with only the non-converging sub-mechanism descoped to a follow-up issue.

**Anti-bypass & restructure cap:** Every replacement PR must link the closed PR, state concretely what was split, removed, or architecturally changed, and include `<!-- tribunal-restructure:K -->` in its **PR body** (incremented from `RESTRUCTURE_COUNT`, starting at `1`). Never reopen the same unsplit diff or contested design just to reset `PRIOR_MAX`. After `K >= 2` without convergence, escalate instead of restructuring again.

## Common Mistakes

- **No open PR** — chat-only close-out is not this skill.
- **Reviewing unpushed HEAD** — local `HEAD` ≠ PR `headRefOid`; push and re-check first, unless a prior comment already recorded Path B (finish that restructure before `git push`).
- **Resetting round count on resume** — always derive `ROUND` from existing markers.
- **Skipping the round PR comment** — no `<!-- tribunal-round:N -->` means no audit trail.
- **Fix-before-comment** — post the verdict/dispositions before applying fixes so a failed fix/push never leaves a verdict undocumented.
- **Stopping after round 1** — fixes create a new diff; re-run required.
- **Bundling out-of-scope fixes** — file a separate issue/PR.
- **One-line follow-up issues** — use `references/follow-up-issue.md`.
- **Stale verdict** — only the arbiter result on current HEAD counts, after its round comment is posted.
- **Merging without CI-proven green** — never skip `scripts/required-checks.sh` on `LOCAL_HEAD`; only the recorded `ci="none"` exception permits a non-zero exit.
- **Hand-off while the round comment quotes `NEEDS_WORK`** — after `required-checks.sh` passes, run `scripts/ensure-merge-evidence.sh` so `gh-merge-guard` can see a separate approval.
- **Looping on `medium`/`low` findings** — valid quorum with zero `critical`/`high` and zero `must-remove-before-merge` scope findings closes the loop; never run another round because one provider emitted `NEEDS_WORK` on mediums.
- **Grinding a PR into Round 8+** — past Round 7, close and split/simplify/descope autonomously rather than layering patches onto a non-converging diff.
- **Round-counter evasion** — never rename Round 6 as an unnumbered or single-model check, and never open a replacement PR with the same unsplit diff/design to reset `PRIOR_MAX`.
