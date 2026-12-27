# Closing Tribunal Loop — Playbook & Common Mistakes

Reference guide for `closing-tribunal-loop` when checking applicability, PR/round shell setup, and failure modes.

## When to Use / Don't Use

**Use when:**
- Just ran `tribunal-loop` on a branch with an **open PR** and the verdict is `NEEDS_WORK` or `BLOCK`.
- Made a code change in response to a tribunal finding (any change → re-run required).
- About to mark the PR ready / merge / hand off, without re-running tribunal since the last commit.

**Don't use when:**
- There is no open PR for the current branch (open one first).
- Verdict is `APPROVE` with zero critical/high on the current diff **and** the closing round comment is already posted.
- Reading findings only (no code change planned) and not documenting a round.
- Documentation-only change or tribunal is not being run.

## Loop Diagram

```dot
digraph close_tribunal {
    "Resolve open PR" [shape=box];
    "tribunal-loop on PR HEAD" [shape=doublecircle];
    "Post round PR comment" [shape=box];
    "Zero critical & high?" [shape=diamond];
    "Round 5+?" [shape=diamond];
    "Path A: R6-R7 bounded?" [shape=diamond];
    "Path B: Close PR & restructure" [shape=box];
    "Per-finding triage" [shape=box];
    "Apply fixes + tests" [shape=box];
    "Push to PR branch" [shape=box];
    "required-checks.sh on LOCAL_HEAD" [shape=diamond];
    "DONE — ready to merge / hand off" [shape=doublecircle];
    "Refuse merge; record CI JSON" [shape=box];

    "Resolve open PR" -> "tribunal-loop on PR HEAD";
    "tribunal-loop on PR HEAD" -> "Post round PR comment";
    "Post round PR comment" -> "Zero critical & high?";
    "Zero critical & high?" -> "required-checks.sh on LOCAL_HEAD" [label="yes (ignore medium/low)"];
    "Zero critical & high?" -> "Round 5+?" [label="no"];
    "Round 5+?" -> "Per-finding triage" [label="no (R1-R4)"];
    "Round 5+?" -> "Path A: R6-R7 bounded?" [label="R5-R6"];
    "Round 5+?" -> "Path B: Close PR & restructure" [label="R7+ (unconditional)"];
    "Path A: R6-R7 bounded?" -> "Per-finding triage" [label="yes: discrete, shrinking, bounded diff"];
    "Path A: R6-R7 bounded?" -> "Path B: Close PR & restructure" [label="no: same class / oversized / truncated"];
    "Path B: Close PR & restructure" -> "Resolve open PR" [label="split / simplify / descope PR"];
    "required-checks.sh on LOCAL_HEAD" -> "DONE — ready to merge / hand off" [label="ok=true or recorded ci=none"];
    "required-checks.sh on LOCAL_HEAD" -> "Refuse merge; record CI JSON" [label="all other failures"];
    "Per-finding triage" -> "Apply fixes + tests";
    "Apply fixes + tests" -> "Push to PR branch";
    "Push to PR branch" -> "tribunal-loop on PR HEAD";
}
```

## PR & Round Shell Helpers

```bash
git push
PR_JSON="$(gh pr view --json number,url,headRefOid,baseRefName,headRefName,state)"
PR_NUMBER="$(printf '%s' "$PR_JSON" | jq -r .number)"
PR_URL="$(printf '%s' "$PR_JSON" | jq -r .url)"
PR_HEAD="$(printf '%s' "$PR_JSON" | jq -r .headRefOid)"
LOCAL_HEAD="$(git rev-parse HEAD)"

PRIOR_MAX="$(gh api "repos/$(gh repo view --json nameWithOwner -q .nameWithOwner)/issues/${PR_NUMBER}/comments" \
  --paginate -q '.[].body' | grep -oE '<!-- tribunal-round:[0-9]+ -->' \
  | grep -oE '[0-9]+' | sort -n | tail -1)"
PRIOR_MAX="${PRIOR_MAX:-0}"
ROUND=$((PRIOR_MAX + 1))
```

## Round 5+ Recovery Decision Matrix

Do **not** stop and wait for the owner just because `ROUND == 5`. First confirm whether any `critical`/`high` finding actually remains:

| Signal | Action |
|---|---|
| `critical == 0` and `high == 0` (even if a provider returned `NEEDS_WORK` on `medium`/`low`) | **Close immediately** — run `required-checks.sh`, YAGNI-triage medium/low in the closing PR comment, never open another round |
| Round 5, 1–3 discrete shrinking `critical`/`high` findings, single-concern bounded diff, no truncated/refused legs | **Path A — Bounded recovery (R6, at most R7)** using real sequential markers and full tribunal quorum |
| Round 5, repeating finding class (e.g. heuristic/regex edge cases), multi-topic/oversized diff, or any truncated/refused leg | **Path B — Autonomous restructure** (close PR, then split / simplify / verify-already-solved / descope) |
| Round 7 finished with `critical`/`high` still open (`PRIOR_MAX >= 7`) | **Path B — Autonomous restructure unconditionally** (never grind into Round 8+) |
| Blocked on a human-only gate (legal, financial, credential, irreversible product direction) with no safe autonomous subset | **Escalate** with standing blocker and unblock condition |

**Path B actions:**
1. **Split** a multi-topic or oversized PR into smaller, single-concern PRs so each closes cleanly on its own.
2. **Simplify / replace** the contested mechanism on a fresh, smaller PR (drop accumulated guards/parsers/wrappers in favor of a smaller causal fix, fixed allowlist, or structured contract).
3. **Verify-already-solved / descope** — check if `origin/<default>` already prevents the target harm (close with proof, no replacement), or land the clean core PR and link only the non-converging sub-mechanism to a follow-up issue.

**Anti-bypass rule:** Every replacement PR must link the closed PR and state concretely what was split, removed, or architecturally changed — never reopen the same unsplit diff or contested design just to reset `PRIOR_MAX`.

## Common Mistakes

- **No open PR** — chat-only close-out is not this skill.
- **Reviewing unpushed HEAD** — local `HEAD` ≠ PR `headRefOid`; push and re-check first.
- **Resetting round count on resume** — always derive `ROUND` from existing markers.
- **Skipping the round PR comment** — no `<!-- tribunal-round:N -->` means no audit trail.
- **Fix-before-comment** — post the verdict/dispositions before applying fixes so a failed fix/push never leaves a verdict undocumented.
- **Stopping after round 1** — fixes create a new diff; re-run required.
- **Bundling out-of-scope fixes** — file a separate issue/PR.
- **One-line follow-up issues** — use `references/follow-up-issue.md`.
- **Stale verdict** — only the arbiter result on current HEAD counts, after its round comment is posted.
- **Merging without CI-proven green** — never skip `scripts/required-checks.sh` on `LOCAL_HEAD`; only the recorded `ci="none"` exception permits a non-zero exit.
- **Looping on `medium`/`low` findings** — zero `critical` and zero `high` closes the loop; never run another round because one provider emitted `NEEDS_WORK` on mediums.
- **Grinding a PR into Round 8+** — past Round 7, close and split/simplify/descope autonomously rather than layering patches onto a non-converging diff.
- **Round-counter evasion** — never rename Round 6 as an unnumbered or single-model check, and never open a replacement PR with the same unsplit diff/design to reset `PRIOR_MAX`.
