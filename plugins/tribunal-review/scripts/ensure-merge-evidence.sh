#!/usr/bin/env bash
# Ensure gh-merge-guard can see an approved tribunal round (fail-closed).
#
# Usage:
#   ensure-merge-evidence.sh --repo owner/name --pr N --head <40-hex> --collection ABS_DIR \
#     --expected-manifest-sha256 <64-hex> --expected-proof-sha256 <64-hex>
#
# gh-merge-guard rejects a <!-- tribunal-round:N --> comment that quotes a provider
# NEEDS_WORK. Only when existing evidence is insufficient, and the sealed proof and CI
# both pass, this posts a separate "OTT-REVIEW <head>: APPROVE" comment (no round
# marker) and verifies it by read-back. Exit 0 = evidence present or posted,
# 1 = refused, 2 = bad args.
set -euo pipefail
umask 077
export LC_ALL=C NO_COLOR=1 CLICOLOR_FORCE=0 GH_FORCE_TTY= GH_PROMPT_DISABLED=1 GH_PAGER=cat PAGER=cat
unset BASH_ENV ENV CDPATH GLOBIGNORE GH_REPO GITHUB_REPOSITORY
for command_name in gh jq git sha256sum mktemp rm cat dirname basename tr pwd env bash printf; do
  unset -f "$command_name" 2>/dev/null || true
done
unset command_name

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"

die() { printf 'ensure-merge-evidence: %s\n' "$*" >&2; exit 1; }
usage() {
  printf 'usage: ensure-merge-evidence.sh --repo owner/name --pr N --head <40-hex> --collection ABS_DIR --expected-manifest-sha256 <64-hex> --expected-proof-sha256 <64-hex>\n' >&2
  exit 2
}

REPO='' PR='' HEAD_OID='' COLLECTION='' EXPECTED_MANIFEST='' EXPECTED_PROOF=''
while [ "$#" -gt 0 ]; do
  [ "$#" -ge 2 ] && [ -n "$2" ] || usage
  case "$1" in
    --repo) [ -z "$REPO" ] || usage; REPO="$2" ;;
    --pr) [ -z "$PR" ] || usage; PR="$2" ;;
    --head) [ -z "$HEAD_OID" ] || usage; HEAD_OID="$2" ;;
    --collection) [ -z "$COLLECTION" ] || usage; COLLECTION="$2" ;;
    --expected-manifest-sha256) [ -z "$EXPECTED_MANIFEST" ] || usage; EXPECTED_MANIFEST="$2" ;;
    --expected-proof-sha256) [ -z "$EXPECTED_PROOF" ] || usage; EXPECTED_PROOF="$2" ;;
    *) usage ;;
  esac
  shift 2
done

[[ "$REPO" =~ ^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$ && "$REPO" != *..* ]] || usage
[[ "$PR" =~ ^[1-9][0-9]*$ ]] || usage
[[ "$HEAD_OID" =~ ^[0-9a-f]{40}$ ]] || usage
[[ "$COLLECTION" == /* ]] && [ -d "$COLLECTION" ] && [ ! -L "$COLLECTION" ] || usage
[[ "$EXPECTED_MANIFEST" =~ ^[0-9a-f]{64}$ && "$EXPECTED_PROOF" =~ ^[0-9a-f]{64}$ ]] || usage

for tool in gh jq sha256sum; do
  command -v "$tool" >/dev/null 2>&1 || die "$tool is required"
done

WORK=''
POSTED_ID=''
POSTED_URL=''
cleanup() {
  local rc=$?
  if [ -n "$POSTED_ID" ]; then
    if ! GH_HOST="$HOST" gh api -X DELETE "repos/${CANONICAL_REPO}/issues/comments/${POSTED_ID}" >/dev/null 2>&1; then
      printf 'ensure-merge-evidence: WARNING: failed to retract OTT-REVIEW %s: APPROVE (comment id %s%s) after post-write failure; comment may still be live\n' \
        "$HEAD_OID" "$POSTED_ID" "${POSTED_URL:+ $POSTED_URL}" >&2
    fi
  fi
  [ -z "$WORK" ] || rm -rf -- "$WORK"
  return "$rc"
}
trap cleanup EXIT
trap 'exit 1' HUP INT TERM
WORK="$(mktemp -d)"

# Step 1: sealed proof and live PR/worktree binding.
verify_sealed_proof() {
  "$SCRIPT_DIR/collect-review-evidence.sh" verify-proof --collection "$COLLECTION" \
    --expected-manifest-sha256 "$EXPECTED_MANIFEST" --expected-proof-sha256 "$EXPECTED_PROOF" >/dev/null \
    || die "sealed proof verification failed"
}
verify_sealed_proof

MANIFEST="$COLLECTION/manifest.json"
PROOF="$COLLECTION/proof.json"
ARBITRATION="$COLLECTION/arbitration.json"
jq -ne --arg repo "$REPO" --argjson pr "$PR" --arg head "$HEAD_OID" \
  --slurpfile m "$MANIFEST" --slurpfile p "$PROOF" --slurpfile a "$ARBITRATION" '
  $m[0] as $m | $p[0] as $p | $a[0] as $a
  | ($m.repository.name_with_owner | ascii_downcase) == ($repo | ascii_downcase)
    and $p.pull_request.number == $pr and $m.pull_request.number == $pr
    and $p.pull_request.head_oid == $head and $m.pull_request.head_oid == $head
    and $p.arbitration.decision == "APPROVE" and $a.tribunal_verdict.decision == "APPROVE"
    and $p.arbitration.critical_count == 0 and $p.arbitration.high_count == 0
    and ([$a.scope_findings[] | select(.disposition == "must-remove-before-merge")] | length) == 0
    and ([$m.providers[] | select(.status == "ok")] | length)
        >= ([($m.panel_policy.min_ok_legs // 2), 2] | max)
' >/dev/null || die "proof does not approve this repository, PR, and head with quorum"

HOST="$(jq -er .repository.host "$MANIFEST")"
CANONICAL_REPO="$(jq -er .repository.name_with_owner "$MANIFEST")"
BASE_REF="$(jq -er .pull_request.base_ref "$MANIFEST")"
CONFIDENCE="$(jq -er .arbitration.confidence "$PROOF")"

# Provider text is untrusted: keep it on one line and unable to form a marker.
provider_summary=''
while IFS=$'\t' read -r name status; do
  case "$name" in codex|gemini|deepseek|qwen|grok|muse|claude|vibe) ;; *) die "unknown provider in manifest" ;; esac
  if [ "$status" = ok ]; then
    entry="$(jq -er --arg name "$name" '
      def clean: tostring | gsub("[^A-Za-z0-9._:/ -]"; "");
      "\($name) (\(.model // "unknown" | clean)): ok (\(.summary.verdict // "unknown" | clean))"
    ' "$COLLECTION/providers/$name.json")"
  else
    entry="$name: failed"
  fi
  provider_summary="${provider_summary:+$provider_summary; }$entry"
done < <(jq -r '.providers[] | select(.status != "disabled") | [.provider, .status] | @tsv' "$MANIFEST")

# Step 2: CI must be cleared on the exact head.
ci_ec=0
GH_HOST="$HOST" "$SCRIPT_DIR/required-checks.sh" --repo "$CANONICAL_REPO" --sha "$HEAD_OID" \
  --base "$BASE_REF" > "$WORK/ci.json" || ci_ec=$?
if [ "$ci_ec" -eq 0 ] && jq -se --arg head "$HEAD_OID" \
  'length == 1 and (.[0] | .sha == $head and .ok == true)' "$WORK/ci.json" >/dev/null; then
  ci_status=green
  ci_summary="$(jq -r '[.checks[] | "\(.name)=\(if .conclusion == "" then .status else .conclusion end)"
    | gsub("[<>`\r\n]"; " ")] | join(", ")' "$WORK/ci.json")"
elif [ "$ci_ec" -eq 1 ] && jq -se --arg head "$HEAD_OID" \
  'length == 1 and (.[0] | .sha == $head and .ok == false and .ci == "none" and .reason == "no CI configured")' \
  "$WORK/ci.json" >/dev/null; then
  ci_status=none
  ci_summary="no CI configured"
else
  die "CI is not cleared on $HEAD_OID (required-checks exit $ci_ec)"
fi

# Step 3: same pagination as gh-merge-guard (100 per page, at most 10 pages).
fetch_comments() {
  local page
  comments_complete=false
  : > "$WORK/pages.json"
  for page in 1 2 3 4 5 6 7 8 9 10; do
    GH_HOST="$HOST" gh api "repos/${CANONICAL_REPO}/issues/${PR}/comments?per_page=100&page=${page}" \
      > "$WORK/page.json" || die "cannot fetch PR comments"
    jq -se 'length == 1 and (.[0] | type == "array" and all(.[]; type == "object"))' \
      "$WORK/page.json" >/dev/null || die "invalid PR comments response"
    cat "$WORK/page.json" >> "$WORK/pages.json"
    if jq -e 'length < 100' "$WORK/page.json" >/dev/null; then
      comments_complete=true
      break
    fi
  done
  jq -s 'add' "$WORK/pages.json" > "$WORK/comments.json"
}

# Step 4: evaluate the audit trail and the evidence gh-merge-guard would accept.
# \A and \z, not ^ and $: jq anchors are multiline.
evaluate_comments() {
  local exclude_id="${1:-0}"
  jq -c --arg head "$HEAD_OID" --argjson exclude_id "$exclude_id" '
    def trusted: (.author_association // "") | IN("OWNER", "MEMBER", "COLLABORATOR");
    def body: .body | if type == "string" then . else "" end;
    def has_head: body | test("(?<![0-9a-fA-F])" + $head + "(?![0-9a-fA-F])");
    def declared_head: body | test("(?m)^(?:-[[:space:]]*)?(?:\\*\\*)?HEAD:(?:\\*\\*)?[[:space:]]+`?" + $head + "`?[[:space:]]*$");
    def start_round:
      body | (try (capture("\\A(?:OTT-REVIEW [^:\\s]+: (?:APPROVE|NEEDS_WORK)\\r?\\n)?<!-- tribunal-round:(?<r>[0-9]+) -->").r | tonumber) catch null);
    def round_entries($want_trusted):
      [ .[]
        | select((trusted == $want_trusted) and declared_head)
        | (start_round) as $r
        | select($r != null)
        | {round: $r, id: (.id // 0), body: body}
      ];
    (round_entries(true) | sort_by(.round, .id) | last) as $latest_round
    | {
      comment_count: length,
      round: ($latest_round.round // null),
      latest_round_body: ($latest_round.body // ""),
      untrusted_round: ((round_entries(false) | length) > 0),
      newest_ott: (
        [ reverse[]
          | . as $c
          | (if (.body | type) == "string" then .body else "" end) as $body
          | select($body | test("\\AOTT-REVIEW " + $head + ": (APPROVE|NEEDS_WORK)(?:\\r?\\n|\\z)"))
          | {
              verdict: ($body | capture("\\AOTT-REVIEW " + $head + ": (?<verdict>APPROVE|NEEDS_WORK)(?:\\r?\\n|\\z)").verdict),
              trusted: ($c | trusted)
            }
        ] | if length == 0 then null else .[0] end
      ),
      newest_trusted_ott: (
        [ reverse[]
          | select(trusted and ((.id // 0) != $exclude_id))
          | (if (.body | type) == "string" then .body else "" end) as $body
          | select($body | test("\\AOTT-REVIEW " + $head + ": (APPROVE|NEEDS_WORK)(?:\\r?\\n|\\z)"))
          | {
              verdict: ($body | capture("\\AOTT-REVIEW " + $head + ": (?<verdict>APPROVE|NEEDS_WORK)(?:\\r?\\n|\\z)").verdict)
            }
        ] | if length == 0 then null else .[0] end
      ),
      has_clean_tribunal: any(.[]; trusted and has_head
        and (body | contains("<!-- tribunal-round:") and test("\\bAPPROVE\\b") and (test("\\bNEEDS_WORK\\b") | not)))
    }' "$WORK/comments.json"
}

latest_round_approved() {
  jq -e '
    .latest_round_body as $b
    | ($b | test("(?m)^(?:-[[:space:]]*)?(?:\\*\\*)?Decision:(?:\\*\\*)?[[:space:]]+APPROVE[[:space:]]*$"))
      and ($b | test("(?m)^(?:-[[:space:]]*)?(?:\\*\\*)?Critical/high remaining:(?:\\*\\*)?[[:space:]]+[1-9][0-9]*\\b") | not)
      and ($b | test("(?m)^(?:-[[:space:]]*)?(?:\\*\\*)?Scope blockers remaining:(?:\\*\\*)?[[:space:]]+[1-9][0-9]*\\b") | not)
      and ($b | test("(?m)^##[[:space:]]+Tribunal round [0-9]+[[:space:]]+[—–-][[:space:]]+(?:NEEDS_WORK|BLOCK)\\b") | not)
  ' <<< "$state" >/dev/null
}

ott_approved() {
  [ "$comments_complete" = true ] \
    && jq -e '.newest_ott != null and .newest_ott.verdict == "APPROVE" and .newest_ott.trusted == true' \
      <<< "$state" >/dev/null
}

result() {
  jq -nc --arg status "$1" --arg action "$2" --arg evidence "$3" --arg repo "$CANONICAL_REPO" \
    --argjson pr "$PR" --arg head "$HEAD_OID" --argjson round "$round_num" --arg ci_status "$ci_status" \
    --arg manifest "$EXPECTED_MANIFEST" --arg proof "$EXPECTED_PROOF" \
    '{status:$status,action:$action,evidence:$evidence,repo:$repo,pr:$pr,head:$head,round:$round,
      ci_status:$ci_status,manifest_sha256:$manifest,proof_sha256:$proof}'
}

fetch_comments
[ "$comments_complete" = true ] \
  || die "PR exceeds gh-merge-guard's 1000-comment cap; refusing to evaluate truncated comment history"
state="$(evaluate_comments)"
round_num="$(jq -r '.round // empty' <<< "$state")"
if [ -z "$round_num" ]; then
  if jq -e '.untrusted_round' <<< "$state" >/dev/null; then
    die "found <!-- tribunal-round:N --> for $HEAD_OID only from untrusted author_association (expected OWNER, MEMBER, or COLLABORATOR)"
  fi
  die "no trusted <!-- tribunal-round:N --> comment for $HEAD_OID; post the numbered round comment first (never replace that audit trail)"
fi
latest_round_approved \
  || die "latest trusted <!-- tribunal-round:$round_num --> comment for $HEAD_OID does not record bare '- **Decision:** APPROVE' with zero blockers"

# Never override a newest trusted OTT-REVIEW NEEDS_WORK with an older sealed proof,
# even if an untrusted comment appears after it.
no_trusted_needs_work() {
  ! jq -e '.newest_trusted_ott != null and .newest_trusted_ott.verdict == "NEEDS_WORK"' <<< "$state" >/dev/null
}
no_trusted_needs_work \
  || die "refusing to override newest trusted OTT-REVIEW $HEAD_OID: NEEDS_WORK"

if ott_approved; then
  verify_sealed_proof
  result present none ott-review
  exit 0
fi
if jq -e '.has_clean_tribunal' <<< "$state" >/dev/null; then
  verify_sealed_proof
  result present none tribunal-round
  exit 0
fi
comment_count="$(jq -r '.comment_count' <<< "$state")"
[ "$comment_count" -lt 999 ] \
  || die "PR has $comment_count comments; posting would hit gh-merge-guard's 1000-comment cap and fail read-back"

# Step 5: re-verify full sealed binding (base/body/head/state), post via API for authoritative id, and read back.
verify_sealed_proof
printf '%s\n' \
  "OTT-REVIEW ${HEAD_OID}: APPROVE" \
  "" \
  "- **PR:** #${PR}" \
  "- **HEAD:** \`${HEAD_OID}\`" \
  "- **Round:** ${round_num}" \
  "- **Decision:** APPROVE" \
  "- **Confidence:** ${CONFIDENCE}" \
  "- **Critical/high remaining:** 0" \
  "- **Scope blockers remaining:** 0" \
  "- **Providers:** ${provider_summary}" \
  "- **CI:** ${ci_summary}" \
  "- **Proof:** \`tribunal-proof/v1\` manifest=\`${EXPECTED_MANIFEST}\` proof=\`${EXPECTED_PROOF}\`" \
  > "$WORK/body.md"
grep -q '<!-- tribunal-round:' "$WORK/body.md" && die "refusing to post a tribunal-round marker inside OTT-REVIEW"
GH_HOST="$HOST" gh api -X POST "repos/${CANONICAL_REPO}/issues/${PR}/comments" \
  -F "body=@${WORK}/body.md" > "$WORK/post.json" \
  || die "failed to post OTT-REVIEW comment"
POSTED_ID="$(jq -r '.id // empty' "$WORK/post.json")"
POSTED_URL="$(jq -r '.html_url // empty' "$WORK/post.json")"
[[ "$POSTED_ID" =~ ^[1-9][0-9]*$ ]] \
  || die "comment POST did not return a numeric id; an OTT-REVIEW $HEAD_OID: APPROVE comment may still be live on PR #$PR"

fetch_comments
[ "$comments_complete" = true ] \
  || die "read-back exceeded gh-merge-guard's 1000-comment cap"
state="$(evaluate_comments "$POSTED_ID")"
round_num_after="$(jq -r '.round // empty' <<< "$state")"
[ -n "$round_num_after" ] && latest_round_approved \
  || die "read-back saw a conflicting round comment for $HEAD_OID after posting"
no_trusted_needs_work \
  || die "read-back saw a trusted OTT-REVIEW $HEAD_OID: NEEDS_WORK after posting"
verify_sealed_proof
ott_approved \
  || die "read-back did not find trusted OTT-REVIEW $HEAD_OID: APPROVE (posting gh identity must have OWNER, MEMBER, or COLLABORATOR association)"
POSTED_ID=''
result posted posted ott-review
