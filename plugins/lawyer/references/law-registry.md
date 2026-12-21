# Law Registry Reference

Per-project registry of Estonian legal paragraphs the product depends on.

## Files

- `.startup/law-registry.json` — metadata index (one entry per registered slug)
- `.startup/laws/<slug>.txt` — normalised paragraph text, one file per slug

The index is always read in full; snapshots are read per-slug only when needed (fix-plan rendering, ack).

The registry is schema **version 2**. Entries may omit the optional
`paragraph_qualifier` / `section_qualifier` / `point_qualifier` fields (legacy
entries); before each fetch, missing qualifiers are recovered from `citation`
(e.g. `lõige 1¹`), not defaulted to `""`. Parts that otherwise disagree with
`citation`, or an unparseable `citation`, block ack/check until the slug is
re-registered.

## Index schema (v2)

```json
{
  "version": 2,
  "last_feed_check_at": "2026-04-23T10:00:00Z",
  "entries": {
    "consent-credit-info": {
      "act_id": 30087,
      "rt_id": "1045568",
      "redaktsioon_id": "106032026010",
      "redaktsioon_date": "2026-03-01",
      "next_redaktsioon_date": null,
      "status": "valid",
      "expected_effective_date": null,
      "act_title": "Isikuandmete kaitse seadus",
      "act_type": "seadus",
      "citation": "§ 10 lõige 1",
      "citation_parts": {
        "paragraph": "10",
        "paragraph_qualifier": "",
        "section": "1",
        "section_qualifier": "",
        "point": "",
        "point_qualifier": ""
      },
      "rt_url": "https://www.riigiteataja.ee/akt/106032026010",
      "registered_at": "2026-04-01T09:00:00Z",
      "verified_at": "2026-04-20T14:00:00Z",
      "registered_by": "lawyer",
      "purpose": "Lawful basis for processing credit-default disclosures",
      "needs_review": false,
      "change_detected_at": null,
      "change": null,
      "gh_issue_url": null
    }
  }
}
```

### Field semantics

| Field | Type | Purpose |
|---|---|---|
| `act_id` | int | The `/laws/search` `.id`. What `/laws/{act_id}/*` expects as a path param. **Not** `rt_id`, **not** an RT URL segment. |
| `rt_id` | string | The terviktekst identifier (short digit string like `"1045568"`). Stable across non-breaking amendments. Used for **feed matching** — `ChangeEvent.rt_id` is the same ID. |
| `redaktsioon_id` | string \| null | Trailing numeric segment of the citation URL (e.g. `"106032026010"`). Per-redaction RT identifier. Useful for cheap equality at ack time. |
| `redaktsioon_date` | string \| null | `redaktsioon_date` from `/citation` — the validFrom of the served redaction (e.g. `"2026-03-01"`), or null. Stored at register and refreshed at ack. |
| `next_redaktsioon_date` | string \| null | `next_redaktsioon_date` from `/citation` — start date of the earliest published redaction after the served one (e.g. `"2026-11-01"`), or null if none is published. Stored at register and refreshed at ack (kept when the API omits the key). |
| `status` | string \| null | `status` from `/citation` — `"valid"` \| `"superseded"` \| `"repealed"`, or null if the datalake didn't return it. Set at register (must be `"valid"` unless `--force`), refreshed at ack, and updated to the detected status when the lifecycle re-check flags the entry. |
| `expected_effective_date` | string \| null | `redaktsioon_date` at register time when the served redaction was future-dated. Absent (`null`) for already-effective acts. Re-baselined to the newly announced date when the watch flags a postponement; cleared once the date passes and Riigi Teataja agrees. See "Future-effective watch" below. |
| `act_title` | string | Human-readable act title. |
| `act_type` | string | `"seadus"`, `"määrus"`, etc. |
| `citation` | string | Compound reference as a human writes it: `"§ 10 lõige 1 punkt 3"`. For display. |
| `citation_parts.paragraph` | string | Integer-as-string paragraph number (base). |
| `citation_parts.paragraph_qualifier` | string | ASCII digit string for the superscript (e.g. `"1"` for `¹` in `§ 14¹`), or empty. |
| `citation_parts.section` | string | Integer-as-string `lõige` number (base), or empty. |
| `citation_parts.section_qualifier` | string | ASCII digit string for the `lõige` superscript (e.g. `"1"` for the `¹` in `lõige 1¹`), or empty. |
| `citation_parts.point` | string | Integer-as-string `punkt` number (base), or empty. |
| `citation_parts.point_qualifier` | string | ASCII digit string for the `punkt` superscript (e.g. `"1"` for the `¹` in `punkt 7¹`), or empty. |
| `rt_url` | string | Citation URL returned by the datalake — points at the current redaktsioon. |
| `needs_review` | bool | Feed reported a change that the code hasn't yet absorbed. Cleared by `/lawyer ack <slug>`. |
| `change_detected_at` | ISO-8601 \| null | Detection timestamp (mirrors the feed event's `detected_at`). |
| `change` | object \| null | `{feed_event_id(int), type(str), summary(str), effective_date(str\|null)}`, the newest change. Change-detection flags also record `served_redaktsioon_id` (the served id when proven at flag time, else null) and, when `/citation` returned the key, `served_next_redaktsioon_date`. A re-flag moves older changes to `previous` (array). Cleared by ack. |
| `gh_issue_url` | string \| null | Set after interactive confirmation or explicit `/lawyer issue`. Preserved through ack as a historical pointer. |

## State machine

| needs_review | gh_issue_url | Meaning | /lawyer behaviour |
|---|---|---|---|
| `false` | any | Clean | Runs topic as normal |
| `true` | `null` | Detected, not yet confirmed | Interactive topic prompts; non-interactive topic warns once and continues; explicit `issue` creates tracking |
| `true` | `<url>` | Issue open, PR pending | Runs topic with reminder |

Transitions:
- clean → `(true, null)` by feed detection (matches `ChangeEvent.rt_id` against `entry.rt_id`)
- `(true, null)` → `(true, <url>)` by interactive confirmation or explicit `/lawyer issue <slug>`
- `(true, <url>)` → clean by `/lawyer ack <slug>` inside the PR branch that ships the code fix

## Source markers

Markers live inside comments adjacent to the code or content they govern. Examples:

```ts
// LAW: consent-credit-info
if (!user.hasConsented) throw new ConsentRequiredError();
```

```python
# LAW: data-subject-rights, data-breach-notification
def handle_subject_access_request(user_id): ...
```

```html
<!-- LAW: consumer-14-day-withdrawal -->
<p>Teil on 14 päeva jooksul õigus lepingust taganeda ...</p>
```

```jsx
{/* LAW: cookie-consent */}
<CookieBanner />
```

Multiple slugs on one marker are comma-separated.

## Scan regex

```
(?://|#|/\*|<!--|\{/\*)\s*LAW:\s*([a-z0-9-]+(?:\s*,\s*[a-z0-9-]+)*)
```

The comment-opener prefix rejects prose false positives ("the LAW: is clear that ...").

## Scan command (ripgrep preferred, grep fallback)

Implemented in `scripts/lawyer-marker-scan.sh`. It walks the whole project
(via `git ls-files` inside a git repo, including initialized submodules, or
a plain `find` otherwise), so markers under nested source roots in monorepos
(e.g. `frontend/src/`, `backend/app/`) are found alongside root-level ones.
Dependency and generated trees (`node_modules/`, `vendor/`, `.venv/`, `dist/`,
`build/`, `.git/`), hidden (dot-prefixed) directories, and the lawyer's own
output (`docs/legal/`) are excluded at any depth.

## Datalake API templates

Source `${CLAUDE_PLUGIN_ROOT}/scripts/lawyer-common.sh` first so `DATALAKE_URL`
and `lawyer_dl_curl` are defined (`lawyer_dl_curl` passes `X-API-Key` over an
anonymous pipe on FD 3 via `curl -q --header @/dev/fd/3`, never in process args
or colliding with stdin, and uses `with-datalake` on
`PATH` automatically for the exact hosted default when `EST_DATALAKE_API_KEY` is
unset).

**Look up an act's integer `act_id` from its Estonian name** (required before `register`):

```bash
lawyer_dl_curl --max-time 30 -s \
  "$DATALAKE_URL/api/v1/laws/search?q=isikuandmete+kaitse&limit=5" \
  | jq '.items[] | {id, rt_id, title}'
```

**Resolve `rt_id` + title from a known `act_id`** (used during `register`):

```bash
lawyer_dl_curl --max-time 30 -s \
  "$DATALAKE_URL/api/v1/laws/${ACT_ID}/graph" \
  | jq '.act | {id, title, rt_id, act_type, status}'
```

**Fetch paragraph text for a registered act** (parsed parts, not compound string):

```bash
lawyer_dl_curl --max-time 30 -s \
  "$DATALAKE_URL/api/v1/laws/${ACT_ID}/citation?paragraph=${PARAGRAPH}&section=${SECTION}&point=${POINT}"
```

When a qualifier is set, the param value is the base digit followed by the unicode superscript digit, URL-encoded (e.g. `section=1¹` → `section=1%C2%B9`). The command body builds this via an inline Python helper; do not concatenate by hand.

Response: `{act_id, act_title, paragraph, section, point, text, url, status, in_force, redaktsioon_date, next_redaktsioon_date}`. The trailing segment of `url` (after `/akt/`) is the per-redaction RT identifier — store as `redaktsioon_id`. `status` (`"valid"`|`"superseded"`|`"repealed"`), `in_force` (== `status == "valid"`), and `redaktsioon_date` (validFrom of the served redaction, may be null) are additive lifecycle signals.

> **WARNING: 200 ≠ in force.** A repealed/superseded/never-in-force act still returns
> **200 + text** (so callers don't 404) but carries `in_force: false`. Every
> `/citation` consumer in the command body guards on these:
> - **`register`** requires `status == "valid"` and `in_force == true`; `--force` permits explicit non-valid lifecycle evidence with `verified_at: null`, never failed requests or missing lifecycle fields, and stores `status` + `redaktsioon_date` in the entry.
> - **Change detection** re-fetches `/citation` per not-yet-flagged entry (feed-independent; flagged entries too on a saturated window), compares normalized served text against snapshots on every run (flagging `text_change` differences), flags explicit non-valid redactions (`lifecycle`), and uses direct verification to prove the window when the change feed is saturated (advancing `last_feed_check_at` if all entries are proven, including re-verified flagged entries). Reports unknown citation results, missing/unreadable snapshots, or unproven change-feed coverage as incomplete coverage with a stderr WARNING and non-zero exit — continue and treat every warned slug as flagged for this run.
> - **`ack` / `ack-all`** require a successful request with `status == "valid"` and `in_force == true` before updating snapshots or verification timestamps and clearing flags; unknown or non-valid results preserve the entry and snapshot and return non-zero (including partially failed batches).

## Future-effective watch

`/changes/feed` and the `/citation` lifecycle re-check both cover *this project's current* corpus state — neither can see a postponement of an act that has not yet entered into force, because there is no "change" for the feed to emit and `/citation` still serves the same not-yet-effective redaction either way. This is the datalake blind spot the watch closes.

`register` stores `expected_effective_date` (see field table above) when the served redaction is future-dated. `check` then polls Riigi Teataja directly — not the datalake — for every entry carrying a non-null `expected_effective_date` that isn't already flagged:

```bash
curl --max-time 30 -s "$RT_PUBLIC_API/akt/${rt_id}/blob-html"
```

(`RT_PUBLIC_API` defaults to `https://www.riigiteataja.ee/public-api/api/v1`; override for tests.) The response is server-rendered HTML — the `Jõustumise kp:` header is extracted defensively (tags stripped before the regex match) and its `dd.mm.yyyy` value normalised to ISO. If it differs from `expected_effective_date`, the entry is flagged `needs_review=true` with `change.type` derived from the comparison (ISO date strings compare correctly lexicographically) — the new date later than the old one means `"postponement"`, earlier means `"acceleration"` — and `expected_effective_date` is re-baselined to the newly announced date — the same change is flagged once, and after `/lawyer ack` the watch keeps tracking the new date rather than re-flagging. If it matches and the date has passed, `expected_effective_date` is cleared (the act is now ordinary in-force law, covered by the regular feed + lifecycle checks going forward). A curl failure or an unparseable header skips that entry silently — the watch is best-effort and never fails the `check` run.

**Poll changes feed since last check** (one call per run, no per-domain loop):

```bash
lawyer_dl_curl --max-time 30 -s \
  "$DATALAKE_URL/api/v1/changes/feed?since=${SINCE}&limit=500"
```

Response: `{items:[ChangeEvent], total}` where each event has `{id, change_type, act_title, rt_id, act_type, issuer, detected_at, effective_date, description, domains[]}`. Filter client-side: `select(.rt_id == registered_rt_id)`. `total` is part of that shape and is not a continuation cursor.

Proven coverage is HTTP 2xx, a JSON object, `items` an array, `partial` not true, and `warnings` absent or empty. The call documents `since`, `limit`, and `domain` only — no offset or next-page parameter, and neither item order nor whether `since` is inclusive — so `items | length >= limit` (`limit=500`) is unproven by the feed alone. When saturation is the only feed issue, direct `/citation` verification of all registered entries can prove the window instead: direct verification proves cited text equality, act redaction identity, and the earliest published next redaction when the API returns `next_redaktsioon_date` (a later one published behind an unchanged earliest date is not provable). A flagged entry is re-fetched too; it counts as proven only when the served redaction id equals its recorded `change.served_redaktsioon_id` and the served next date equals the recorded one. A different id or next date re-flags it (`redaction_change` or `future_amendment`, older change kept in `previous`); no recorded id (legacy, feed, or unprovable flag) is an unprovable act redaction; a now non-valid act is re-flagged `lifecycle`. If all entries are fully proven (`LC_INCOMPLETE=0`), `last_feed_check_at` advances to the request-issue time (printing a stdout NOTE when advance notice is not fully proven: the API omits `next_redaktsioon_date`, or a proven entry has an unchanged published next redaction). A legacy entry whose stored `redaktsioon_id` is empty or equals `rt_id` adopts the served redaction-unique id as its baseline, on any run, when the cited text equals the snapshot and the stored `redaktsioon_date` equals the served one; only `redaktsioon_id` is written. Residual: two distinct redactions sharing one start date (a same-start republication or correction) look identical by date and would be adopted unseen; closing that needs a datalake change (e.g. exposing archived redaction ids), so adoption is not a full proof. An unprovable act redaction (stored or served redaction id not redaction-unique, and not adoptable) prints a stderr WARNING naming the slug and exits non-zero, but still advances the cursor: the feed cannot page, so holding it reads nothing more and would stall every later run. Otherwise, unproven coverage (incomplete direct verification, malformed or schema-invalid body, non-2xx, or transport failure) keeps `last_feed_check_at`, prints a stderr WARNING, and exits non-zero, the same incomplete-coverage exit as an unknown citation lifecycle. A usable `items` array may still flag the entries it contains. A proven response advances `last_feed_check_at` to the time the request was issued, not the time processing finished.

**Augment the fix-plan with the datalake's impact analysis** (optional):

```bash
lawyer_dl_curl --max-time 30 -s \
  "$DATALAKE_URL/api/v1/changes/${CHANGE_ID}/impact"
```

## Text normalisation

All snapshot text is trimmed of leading/trailing whitespace and NFC-normalised before comparison or storage:

```bash
python3 -c 'import sys, unicodedata; print(unicodedata.normalize("NFC", sys.stdin.read().strip()))'
```

## Citation parsing

`lawyer_parse_citation` in `scripts/lawyer-common.sh` parses a single Estonian compound citation into `paragraph`/`section`/`point` (base ASCII digits) plus `*_qualifier` fields for any trailing Unicode superscript digits (`⁰`–`⁹`, stored as ASCII digits — e.g. `§ 3¹ lg 1 p 2¹` → `3|1|1||2|1`). Dropping a qualifier or point silently targets a different clause (`lg 1` vs `lg 1¹`, or the whole section instead of `p 2`).

Accepted syntax (anchored full-string match, case-insensitive, single line, horizontal ASCII or Unicode spaces including NBSP `U+00A0` and NNBSP `U+202F`):

- Optional act prefix: a single alphabetic act name or acronym (2+ letters, no digits, punctuation, `§`, or selector words) followed by horizontal space (e.g. `VÕS § 12 lg 1 punkt 3`)
- Paragraph (required): `§ <N>[<sup...>]` (space after `§` optional)
- Section (optional): `lg`, `lg.`, or singular `lõige` / `lõike` / `lõiget` / `lõikes` / … (ASCII `loige`/`loike` fallback) + `<N>[<sup...>]`
- Point (optional, with or without section): `p`, `p.`, or singular `punkt` / `punkti` / `punktis` / … + `<N>[<sup...>]`
- A horizontal space is required before each selector keyword; compact numeric suffixes directly after a keyword (`lg1`, `lõige1`, `punkt3`, `p2`, `lg.1`, `p.2`) are accepted while merged tokens without a pre-keyword boundary (`lg1p2`, `12lg1`) are rejected.

Fail-closed rules: missing coordinates (`§ 3¹ lg 1 p`), ranges (`p 2-4`, `p 2–4`), compound lists (`p 2, 3`, `p 2 ja 3`, plural `lõiked`/`punktid`/`pp`), unsupported selectors (`alapunkt`/`ap`, `lause`), unsafe prefixes (`p 1 § 2`, `see VÕS § 12`, `VÕS: § 12`), line breaks, out-of-order/duplicate selectors, or malformed tokens return `|||||` and are rejected without reinterpreting as a parent clause. Legacy registry entries whose stored `citation_parts` omit a required base coordinate (such as `point` dropped by an older parser) fail closed on `check`/`ack`/`ack-all` until re-registered.

When piping the six fields into bash variables, **emit them pipe-separated** (`"|".join([...])`) and read with `IFS='|' read -r ...` — tab/space won't work because bash treats both as IFS-whitespace and collapses consecutive empty qualifier fields.

## gh issue template

Issue title: `Seadusemuudatus: <citation> — <slug>`
Labels: `legal-review,seadusemuudatus`
Body: the "Mida tuleb teha" section for that slug from `docs/legal/õiguslik-muudatused-YYYY-MM-DD.md`, plus a trailing block titled "Registri värskendus PR-s" listing:
- File to overwrite: `.startup/laws/<slug>.txt` (content will be fetched fresh at ack time)
- Index fields to update: `needs_review=false`, `change=null`, `change_detected_at=null`, `verified_at=<now>`, `redaktsioon_id=<trailing segment of the new citation URL>`, `next_redaktsioon_date=<next_redaktsioon_date from citation response or null>`
- Helper to run inside the fix branch: `/lawyer ack <slug>`

## Common failure modes

- **Marker for unknown slug** — registry entry missing. Non-blocking warning.
- **Entry with no markers** — slug registered but nothing in code references it. Non-blocking warning; candidate for `unregister`.
- **Snapshot file missing for a registered slug** — index↔snapshot drift. Non-blocking warning at detection time; ack will recreate on next run.
- **Orphan snapshot file** — `.txt` file under `.startup/laws/` with no matching index entry. Non-blocking warning; can be removed manually.
- **Feed event's rt_id doesn't match any entry** — normal; the feed covers the whole legal corpus, most events are irrelevant to a given project.
- **Entry rt_id mismatches feed even for the right act** — possible if the terviktekst ID drifted (rare, happens on structural republications). Resolve by re-running `/lawyer register` with the same slug — it refreshes rt_id from `/laws/{act_id}/graph`.
- **Act no longer in force (`status != "valid"`)** — the lifecycle re-check flags the entry (`needs_review=true`, `change.type="lifecycle"`) even with no feed event. A repeal/supersession has no "new text to adopt" — the fix is to remove or replace the dependency in code, then `/lawyer unregister <slug>`. `ack` refuses such an entry by design; do not `--force`-register a replacement for a repealed paragraph without confirming the new act is actually valid.
- **Citation text changed (`change.type="text_change"`)** — direct `/citation` text comparison detected differences between served text and the local snapshot (`.startup/laws/<slug>.txt`). Fix path: review the new text, update dependent code, and run `/lawyer ack <slug>` to refresh the snapshot and clear the flag.
- **Act redaction changed (`change.type="redaction_change"`)** — direct `/citation` comparison detected that the act's redaction ID changed while the cited text stayed the same. Fix path: review the act's change, update dependent code if needed, and run `/lawyer ack <slug>`.
- **Future amendment published (`change.type="future_amendment"`)** — a new future redaction date was published for the act, or a previously published one that has not taken effect was withdrawn. Fix path: review the act's change, update dependent code if needed, and run `/lawyer ack <slug>`.
