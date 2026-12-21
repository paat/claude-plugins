# Datalake API reference

Load this file only for endpoint work. Base: `$DATALAKE_URL/api/v1/` (default
`https://datalake.r-53.com`). Source `${CLAUDE_PLUGIN_ROOT}/scripts/lawyer-common.sh`
and use `lawyer_dl_curl --max-time 30 ...`: it sends `X-API-Key` over an
anonymous pipe on FD 3 (`curl -q --header @/dev/fd/3`, never in process args or
colliding with stdin) using `EST_DATALAKE_API_KEY` when
set, or automatically via an optional `with-datalake` executable on `PATH` for
the exact hosted default `https://datalake.r-53.com` only (never forwarded to
custom URLs, lookalikes, or redirects). Custom keyless `DATALAKE_URL` instances
work with no key. Never print, log, or persist credentials.

Routing (when/what/stop) lives in `datalake-routing.md`. This file owns paths,
params, and force/coverage fields only.

## Legal authority

- `POST /rag/query` body
  `{"question":"...","context_filter":{"municipality":"<exact name>"}}` —
  cited RAG. Respect `coverage_status`/`coverage_note`. Omit municipality for
  state default; with it, KOV only (exact name).
- `GET /laws/search` — query params: required `q`; optional `status` (use
  `valid`), `municipality` (exact KOV name; without it state-only), `act_type`,
  `date_from`, `date_to`, `limit`, `offset`. Use result `.id` as `{act_id}`, not
  `rt_id` or an RT URL segment.
- `GET /laws/{act_id}/citation` — optional `paragraph`, `section`, `point` (and
  qualifiers via shared builder). Require `status == "valid"` and
  `in_force == true`. Returns `url` (trailing id is redaction-unique when the datalake has the act's `global_id`, and otherwise is the act's `rt_id` [not redaction-unique]; a missing or non-RT `url`, e.g. EUR-Lex, gives no redaction id) and `next_redaktsioon_date` (start date of the earliest published redaction after the served one, or null).
- `GET /laws/rt/{rtAktId}/source` — optional `format=html|text|json` (pick one).
- `GET /laws/{act_id}/graph`
- `GET /laws/{act_id}/citing-decisions`
- `POST /compliance/checklist` body
  `{"business_type":"...","emtak_code":"..."}` — `business_type` required.

Superscript qualifiers are load-bearing: `§ 14 lõige 1¹` is not lõige 1.

```bash
source "${CLAUDE_PLUGIN_ROOT}/scripts/lawyer-common.sh"
# KOV search — encode the exact municipality name
lawyer_dl_curl --max-time 30 -s -G \
  --data-urlencode "q=reklaam" \
  --data-urlencode "status=valid" \
  --data-urlencode "municipality=Tallinn" \
  "$DATALAKE_URL/api/v1/laws/search"
url=$(lawyer_cite_url <act_id> <paragraph> <paragraph_qualifier> \
  <section> <section_qualifier> <point> <point_qualifier>)
lawyer_dl_curl --max-time 30 -s "$url"
```

Qualifier args use ordinary digits (`1` for `¹`); the helper reattaches and
URL-encodes the superscript.

## EU

Direct `eur-lex.europa.eu` page fetches can return HTTP 202 with an empty body (bot challenge); use the datalake `/eurlex` endpoints and treat such a response as unavailable, never as source text.

- `GET /eurlex/search` — required `q`; optional `doc_type`, `in_force`, `limit`,
  `offset`
- `GET /eurlex/{celex}` — metadata and `estonia_evidence`
- `GET /eurlex/{celex}/citation?article=N&language=EN` — optional `paragraph`,
  `point`. Require `in_force == true`; preserve the returned HTTPS `source_url`;
  also returns `estonia_evidence` where available. Metadata is not article text.
- `GET /eurlex/transpositions` — query `celex`
- `GET /eurlex/changes`, `GET /eurlex/upcoming`

`estonia_evidence` shares the core fields in [`arikratt-legal.md`](arikratt-legal.md).
Always use the active backend's precomputed evidence for EU scope; if absent or
`checked_at` is missing, explicitly report unknown/unchecked — never reconstruct
from title, `in_force` alone, or absence of links, and never switch backends.
Distinguish date events (including directive deadlines); Tier A full text is still required.

## Courts

- `GET /court/search` — required `q`; optional `court_code`, `proceeding_type`,
  `date_from`, `date_to`, `include_full_text` (bool), `limit`, `offset`
- `GET /court/ecli/{ecli}`
- `GET /court/case/{case_number}`
- `GET /court/decision/{decision_id}/citations`

## Change monitoring

- `GET /changes/feed` — optional `since` (ISO), `limit`, `domain` where domain
  is exactly one of `law` or `distress` (omit to mix). Label mixed events by
  `event_key` prefix `law:` / `distress:`. Respect `partial` and `warnings`.
  No offset, cursor, or next-page parameter is documented, and neither item
  order nor whether `since` is inclusive is documented; a page that fills
  `limit` is not proven-complete by the feed alone, but direct `/citation`
  text verification can prove the window for registered entries.
- `GET /changes/{change_id}/impact`

## Company diligence

Full paths under `/companies/`:

- `GET /companies/search` — query `q` and pagination as provided by API
- `GET /companies/{registry_code}`
- `GET /companies/{registry_code}/profile/full` — aggregate compliance profile
- `GET /companies/{registry_code}/board`
- `GET /companies/{registry_code}/tax`
- `GET /companies/{registry_code}/financials`
- `GET /companies/{registry_code}/obligations`
- `GET /companies/{registry_code}/graph`
- `GET /companies/{registry_code}/licenses`
- `GET /companies/{registry_code}/impacts`
- `GET /companies/{registry_code}/distress` — 0–100 score with component
  evidence; not a credit rating, insolvency finding, or bankruptcy prediction.
  Check `available_weight` and component freshness.
- `GET /distress/screen` — optional `emtak`, `county`, `min_score`, `limit`,
  `offset`; HTTP 503 if snapshot missing/stale

## Enforcement

- `GET /enforcement/search` — optional `q`, `agency` one of `AKI`, `TTJA`,
  `KONKURENTSIAMET`, `registry_code`, `adverse`, `limit`, `offset`
- `GET /enforcement/stats`
- Confirmed eight-digit registry-code links only for attribution. TTJA coverage
  may be incomplete until authorized export — record as coverage gap.

## Grants / state aid

- `GET /grants/search` — optional `q`, `measure`, `emtak`, `date_from`, `limit`,
  `offset`
- `GET /grants/company/{registry_code}`
- `GET /grants/calls` — optional `status` one of `open`, `upcoming`, `closed`;
  `provider` one of `eis`, `kik`, `pria`
- `GET /grants/stats` — optional `emtak`
- Exact registry-code linkage; fail-closed until RTK+RAR snapshots ready; keep
  official `source_url`.

## Party finance

- `GET /party-finance/donations` — optional `donor`, `company_registry_code`,
  `year`, `confidence` one of `confirmed`, `possible`, `low`, plus pagination.
  Prefer `confidence=confirmed`. Not PEP proof or misconduct evidence.
- `GET /party-finance/campaign-expenses`

## Licences, tax debt, announcements, sanctions

- `GET /licenses/search` — optional `q`/`query`, `license_number`,
  `registry_code`, `license_type`/`type`, `status`, `emtak_code`, `domain`,
  `activity`, `include_inactive`, pagination
- `GET /licenses/company/{registry_code}` (alias path also under companies)
- `GET /tax-debt/company/{registry_code}`
- `GET /announcements/company/{registry_code}` — optional `category`
- Sanctions use `/v1` (outside `/api/v1`) and require a pro or admin API key:
  - `GET /v1/sanctions/official/screen?name=...` — required `name` (URL-encode).
  - `GET /v1/sanctions/official/company/{registry_code}` — read-only lookup
    (`POST` on this company path persists; never use `POST` for lookup).
  - Former OpenSanctions routes are retired (410 after auth); never retry or
    fall back to them.
  - 401/403/503 (denied/unavailable) means unavailable, never clearance; zero
    matches never establish clearance. Check response `sources`, `coverage_note`
    (no direct UN list; conditional EE/LV national feeds exclude natural-person
    screening), company notices, and per-match `binding_in_ee` where relevant.

## Economic context

- `GET /statistics/search` — required `q`; optional `source` one of
  `statistics_estonia` or `eestipank`, `category`, pagination
- `GET /statistics/table/{table_code}`
- `GET /statistics/indicator/{table_code}/{indicator_code}`
- `GET /labor/wages` — optional `emtak`, `region` (native grains only)
- `GET /vacancies/search`, `GET /vacancies/stats` — monthly aggregates, not job
  ads; may 503 until NC use acknowledged (CC BY-NC)
- `GET /transactions/stats` — area aggregates; disclose `source_cutoff` when
  present
