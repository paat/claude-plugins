# Tribunal round PR comment template

Post one comment per `tribunal-loop` result after triage dispositions for that
round are decided. Use the stable HTML marker so rounds are greppable.

```markdown
<!-- tribunal-round:N -->
## Tribunal round N — <APPROVE|NEEDS_WORK|BLOCK>

- **PR:** #<number>
- **HEAD:** `<full sha>`
- **CI:** <name=conclusion (or status if conclusion is empty, including missing), … from `scripts/required-checks.sh` JSON for this HEAD; include ok; for ci="none", copy "no CI configured" verbatim and include the full JSON>
- **Decision:** <APPROVE|NEEDS_WORK|BLOCK> (no trailing text)
- **Confidence:** …
- **Critical/high remaining:** <count>
- **Scope blockers remaining:** <count>
- **Recovery path:** <n/a | Path A | Path B — option> (required inside this comment at R5+)
- **Providers:** <provider name>: <status and result per tribunal-loop Step 2>; … (one line)

### Findings

| ID | Sev | Consensus | Disposition | Title |
|----|-----|-----------|-------------|-------|
| T-001 | high | CONSENSUS | fix-in-PR / follow-up #M / reject / open | … |

### Dispositions

Post this comment **before** applying code fixes for the round. Use:

- **Will-fix in this PR:** T-00x — planned commit message tag `tribunal T-00x`
- **Follow-up filed:** T-00y → #M
- **Rejected:** T-00z — <one-line verification reason>
- **Still open (blocking):** T-00… — next action

After fixes land, the **next** round’s HEAD and findings trail show the outcome.
Do not delay this comment until after the fix/push.

### YAGNI / medium-low (close round only)

- Dropped: … — <reason>
- Filed: … → #M

### Notes

- Step-back / checkpoint / Round 5 recovery-gate (Path A or Path B) notes when applicable
- Arbiter rationale (1–3 sentences)
```

## How to post

Write the body to a file, then post and verify (never inline multi-line
`--body "..."`):

```bash
ROUND_FILE="$(mktemp)"
# write markdown into $ROUND_FILE (Write tool — not shell-quoted prose)
gh pr comment "$PR_NUMBER" --body-file "$ROUND_FILE"
# Read back: confirm `<!-- tribunal-round:N -->` and HEAD sha are present.
# Unverified post = not done.
rm -f "$ROUND_FILE"
```

Round 3 checkpoint and Round 5/6 recovery-gate decisions (`Recovery path: Path A`
or `Path B — option` plus full `HEAD`) must be recorded inside the **original**
numbered comment (`<!-- tribunal-round:N -->`), never deferred to a follow-up.
Failed-quorum retries use an unnumbered `<!-- tribunal-quorum-failure -->` note
containing that exact `HEAD` so `PRIOR_MAX` never advances (max 2 retries per `HEAD`, 3 total attempts; count notes for that `HEAD` after the latest `<!-- tribunal-quorum-reset -->` matching it — posted only once the recorded missing-evidence blocker is verified resolved — and escalate at 3; do not launch a 4th attempt).
Legacy blocked R5+ comments missing `Recovery path:` are backfilled in place: fetch that comment's `.id` and full `.body`, then `gh api -X PATCH repos/${OWNER_REPO}/issues/comments/<comment_id>` preserving full original body (round marker, `HEAD`, dispositions, and `CI:`) and only inserting or updating `Recovery path:`.
Once pending CI settles on an unchanged `HEAD`, update the `CI:` line in place on that existing numbered comment before **DONE** (preserve the round marker and verdict).

## Merge-guard compatibility

Keep each provider verdict, including `NEEDS_WORK` on medium/low findings, in the numbered `<!-- tribunal-round:N -->` comment. When zero critical, high, and scope blockers remain, finalize the arbitration as `APPROVE` (keeping `NEEDS_WORK` for blocking rounds). `gh-merge-guard` disqualifies any such comment that contains `NEEDS_WORK`. Persist the collection directory and manifest/proof digests across CI waits. After `scripts/required-checks.sh` passes (`ok=true` or recorded `ci="none"`), and on resume once pending CI settles, run `scripts/ensure-merge-evidence.sh --repo OWNER/NAME --pr N --head SHA --collection DIR --expected-manifest-sha256 SHA256 --expected-proof-sha256 SHA256`. It verifies the sealed proof and CI first, refuses to override a newer trusted `OTT-REVIEW <HEAD>: NEEDS_WORK` or a later blocking round comment, then checks existing PR comments: it skips posting on a clean round or a repeated call and posts a separate `OTT-REVIEW <HEAD>: APPROVE` record (no round marker) only when the guard still needs one, re-verifying the live binding and read-back. The posting `gh` identity must have `OWNER`, `MEMBER`, or `COLLABORATOR` association.
