# Ärikratt MCP Legal Source & EU-Estonia Applicability

Load when using a connected Ärikratt MCP server (`legal_evidence`, `browse_catalog`, `submit_feedback`) or deciding whether an EU act applies in Estonia.

**Capability & scope boundary (as of 2026-12-21)**: discover live tool schemas via connected `tools/list` alongside [https://arikratt.ee/et/mcp](https://arikratt.ee/et/mcp), and inspect `coverage`/`sources` rather than assuming deployment; fail closed when advertised parameters, fields, or snapshot coverage are absent. Optional MCP inputs (`target_date`, `include_text`, `eu_citation` `paragraph`/`point`) and `submit_feedback` are **native connected MCP topic guidance only** — not shell CLI flags (`lawyer-mcp.py`) or law-registry inputs (`.startup/law-registry.json`).

## Source Selection & Auth Boundaries

- **Connected Ärikratt MCP (default for topic research)**: client-managed OAuth; works in MCP-only clients with no datalake API key or shell credentials.
- **Standalone deterministic shell path**: defaults to `LAWYER_SOURCE=arikratt` via OAuth 2.1 PKCE (`S256`) + refresh tokens (`python3 plugins/lawyer/scripts/lawyer-mcp.py --login`; `0600` token file at `${XDG_CONFIG_HOME:-$HOME/.config}/paat-lawyer/arikratt-oauth.json` or `LAWYER_ARIKRATT_TOKEN_FILE`; `ARIKRATT_API_KEY` is not used). Explicit `LAWYER_SOURCE=datalake` remains opt-in (`EST_DATALAKE_API_KEY` / `with-datalake` / custom keyless `DATALAKE_URL`).
- **Rules**: keep MCP and shell auth distinct; never ask users to copy/paste tokens or print/persist credentials. **No silent fallback or workarounds**: never switch to an unauthorized source, emulate endpoints, or infer law from missing data — report the boundary/gap and downgrade or stop. Never edit `.startup/law-registry.json` or `.startup/laws/*.txt` directly or auto-ack flags; in MCP-native runs without CLI checks, report registry checks incomplete/unavailable and re-verify relied-on provisions at Tier A.

## Search Discipline & Observed Coverage

- Start with **one targeted search**: `browse_catalog(kind=legal_search)` or `legal_evidence(action="search" | "eu_search", ...)`. Use vector/semantic search **only if available**; **no mandatory RAG** for MCP.
- **MCP-native routing**: never load `datalake-routing.md` in MCP-only runs. For non-state-statute topics (KOV, courts, enforcement, counterparty diligence, changes, grants, political finance, economic context), route by discovered MCP capabilities plus independent primary sources (Riigi Teataja, EUR-Lex, official agency/court pages); record gaps without workarounds.
- **Observed MCP gaps** (re-verify live):
  - `eu_search` misses short acronyms such as `"GDPR"` (use official titles or pass CELEX to `eu_citation`).
  - `legal_evidence` covers state statutes and regulations only (`municipal_acts: not_published`); `enforcement` (AKI/TTJA) and sanctions datasets are withheld on MCP.
  - `search_legal_vectors` may be switched off.
- Report partial data, coverage gaps, and no exact matches explicitly; never run broad exploratory sweeps against metered tools.

## Metered `legal_evidence` MCP Contract

Single metered tool (keyed quota accounted; payload kept under 8000 bytes within MCP trimming conventions):

```text
legal_evidence(action, query=None, act_id=None, rt_id=None, paragraph=None,
  section=None, point=None, since=None, change_id=None, celex=None,
  article=None, language='EN', offset=0, limit=10,
  target_date=None, include_text=False)
```

- Named optional arguments; pass `target_date`, `include_text`, and `eu_citation` `paragraph`/`point` only when advertised in `tools/list`.
- `act_id` and `change_id`: positive snapshot-local integer IDs (not `rt_id`, `redaction_id`, or RT URL segments; never hardcode or reuse across snapshots).
- `rt_id` and coordinates (`paragraph`, `section`, `point`, `article`): strings, preserving superscripts (e.g., `1¹`).

| `action` | Key inputs | Result fields |
|---|---|---|
| `search` | `query` (title/id) | `items` (`id`, `rt_id`, `title`), `total`, `next_offset` |
| `act` | `act_id` or `rt_id` | `.act` (`{id, rt_id, title, ...}`) |
| `citation` | `act_id`, `paragraph`, opt. `section`/`point`/`target_date` | `text`, `status`, `in_force`, `text_status`, `url`, `next_redaktsioon_date`, scheduled fields (`redaction_id`, `schedule_checked_at`, `schedule_warning`, `target_date`, `scheduled`, `act_status`, `act_in_force`), pagination fields; no ambiguous matches |
| `changes` | `since` (ISO), opt. `rt_id` | `items` (`id`, `rt_id`, `change_type`, `act_title`, `detected_at`, `domains`, ...), `total`, `next_offset` |
| `impact` | `change_id` | evidence for affected act (available scope only) |
| `eu_search` | `query` | `items`, `total`, `next_offset` |
| `eu_citation` | `celex`, `article`, `language='EN'`, opt. `offset`/`include_text`/`paragraph`/`point` | metadata mode: locator + metadata (**text withheld; locator alone remains unverified**) + `estonia_evidence`, `next_offset`; exact text mode: cleared consolidated GDPR text + provenance (omits `estonia_evidence`) |

### Envelope, Pagination & Status Discipline

- Top-level fields are **not wrapped inside `data`**. `search`, `changes`, and `eu_search` emit top-level `items`, `total`, and `next_offset`. All actions emit top-level `status`, `next_offset`, `coverage`, `sources`, `snapshot_id`, `as_of`, and `disclaimer`.
- **Authoritative metadata and text are distinct**: metadata, locators, and lifecycle flags never substitute for verified verbatim text. Current Estonian state-law verification requires `status == "valid"`, `in_force == true`, `text_status == "verified"`, and complete non-ellipsized operative text + verified HTTPS Tier A URL.
- **Long text pagination is mandatory** (`citation` and `eu_citation` exact text mode):
  - Start at `offset=0`; every page must return `text_offset` equal to the requested `offset`.
  - A lawful **intermediate** continuation page has `truncated == true` and requires `next_offset == offset + len(text)` (current `offset` + returned `text` character length) with forward progress (`next_offset > offset`). Continue with identical selectors apart from `offset`.
  - Finish **only** on a final page with `truncated == false`, `next_offset == null`, and assembled character length equal to full length (`text_length` for EE `citation`, `text_total_chars` for `eu_citation`).
  - Fail closed on stale or missing/partial final pages, mixed `edition_id`, changed `snapshot_id` or `as_of` (across `act`, date comparisons, EU metadata/text pairs, and pages), `redaction_id` or coordinate drift within the same request, and non-progressing (`next_offset <= offset`), skipped, or repeated slices. Never cite truncated, trimmed, or omitted words as verbatim Tier A evidence; downgrade unknowns.
- **Registry change checks**: in `LAWYER_SOURCE=arikratt` mode, query `changes` per tracked `rt_id` with consistent `snapshot_id`/`as_of`; unfiltered `changes` remains available for explicit calls.
- **Resolver must not conflate**:
  - `unknown` — lifecycle or text cannot be established (including `unavailable`, non-terminal `status == "valid"` with `in_force == false`, absent `in_force`/lifecycle fields, or contradictory status/flags; never `verified`);
  - `missing` (`not_found`) — absent from corpus (`UNVERIFIABLE-IN-CORPUS`, never refutation);
  - `expired` — explicit `status == "expired"` (including `text_status == "withheld_expired"`) or proven terminal `repealed`/`superseded`; **never equate `in_force != true` to `expired`** (`in_force != true` alone never proves expiration — `unknown`/`unavailable`, `withheld`, and `scheduled` remain distinct);
  - `withheld` — locator/metadata only with text withheld and unverified (e.g. default `eu_citation`; cannot make a claim `CONFIRMED`);
  - `scheduled` — published future redaction; neither expired nor in force, may change or be repealed before taking effect, never guarantees future effectiveness, and gives no current in-force or registry confirmation;
  - `verified` — complete non-ellipsized Tier A verbatim operative text, HTTPS source URL, `status == "valid"`, `in_force == true`, and `text_status == "verified"`.

### Dated & Scheduled Estonian Citations (`target_date`)

Resolve the act family first, then pass its snapshot-local `act.id` from the same snapshot (`2027-01-01` is an illustrative upcoming date as of 2026-12-21; always use the requested upcoming date rather than replaying an example date or guessing once it is in the past):

```text
act = legal_evidence(action="act", rt_id="155849").act
legal_evidence(action="citation", act_id=act.id, paragraph="12", target_date="2027-01-01")
```

- `target_date` is ISO `YYYY-MM-DD` in `Europe/Tallinn`; **no historical/past queries**.
- Issue both undated (current) and dated calls **for comparison only** — never collapse current law and future redactions, and do not waste metered calls when only one date is needed. Require matching `snapshot_id`/`as_of` across `act` and compared calls; retain `redaction_id`, `schedule_checked_at`, `schedule_warning`, and `target_date`.
- A dated query may match the current redaction or a published future redaction. Accept scheduled future text **only** when `status == "scheduled"`, `act_status == "scheduled"`, `scheduled == true`, `in_force == false`, `act_in_force == false`, `text_status == "verified"`, pagination completes cleanly in the same snapshot, and the returned date matches `target_date`. On conflicts, withdrawals, `repealed`, `unavailable`, absent fields, or snapshot mismatch, report **no verified future text** and do not guess.

### `eu_citation`: Metadata/Scope Mode vs Exact Text Mode

Keep Estonia scope metadata and exact text as separate calls in the same `snapshot_id`/`as_of` (matching CELEX, article, and requested language across paired calls and all continuations), paginating each independently — never mix the two cursors:

```text
legal_evidence(action="eu_citation", celex="32016R0679", article="28", language="ET")
legal_evidence(action="eu_citation", celex="32016R0679", article="28", paragraph="3", point="g", language="ET", include_text=true)
```

- **Metadata/scope mode** (default): returns official locator, metadata (`status == "unverified"`, `text_status == "withheld"`, `article_verified == false`; no `edition_id`), and paginated `estonia_evidence` (`checked_at`, `applicability_basis`, `dataset_measure_status`, `territorial_scope`, `events` (`kind`, `date`, `partial`, `qualifier`, `article`), `addressees`; `instrument_kind` on `act` or known `estonia_evidence`, absent when unknown). Text is withheld; paginate truncated `events`/`addressees` via `offset`/`next_offset` and never infer applicability from truncated or missing lists.
- **Exact text mode** (`include_text=true` or `paragraph`/`point`; omits `estonia_evidence`): **cleared EN or ET consolidated GDPR only**; no silent language or act substitution. Fail closed unless `status == "available"`, `text_status == "available"`, `text_verified == true`, `article_verified == true`, `requested_language` and `matched_language` equal the requested language, coordinates (`celex`, `article`, `paragraph`, `point`) match, `snapshot_id`/`as_of`, CELEX, article, and requested language match across paired calls and all continuations, `edition_id`, `version_date`, and `source_sha256` match across exact-text pages (never required on the metadata call), and full pagination passes (`text_offset`, `text_total_chars`).
- **Scope vs text & Tier A boundary**: guard text vs metadata applicability — metadata/locator never substitutes for operative text, and consolidated EU text alone never establishes Estonia scope, effective law, or `CONFIRMED`. Preserve the returned attribution notice, HTTPS `source_url`, edition (`edition_id`/`version_date`), `source_sha256`, **CC BY 4.0**, and any normalized/extracted changes; distinguish **consolidated documentation** from the **authentic Official Journal** (EUR-Lex OJ and amending acts).

## EU Law & Estonia Applicability Procedure

Reference (as-of 2026-12-20): [EU types of legislation](https://european-union.europa.eu/institutions-law-budget/law/types-legislation_en) and [EUR-Lex TFEU Art 288](https://eur-lex.europa.eu/eli/treaty/tfeu_2012/art_288/oj).

1. **Verify primary texts**: verify the actually operative EU wording on the requested date via the current **EUR-Lex** primary text — checking the corresponding current/as-of consolidated wording and authentic Official Journal text, amending provisions, entry/application date clauses, and corrigenda as applicable (consolidated text is documentary only, never replacing authentic Official Journal Tier A authority; if required text is missing or unavailable, report `uncertain` and draw no legal conclusions) — and **Riigi Teataja** (`blob-html` / Tier A) for Estonian measures. Treat EUR-Lex HTTP 202 bot challenges as unavailable, never as text.
2. **Distinguish instrument type (TFEU Art 288)**:
   - **Regulation**: directly applicable in all Member States (including Estonia) without transposition; still check territorial scope, opt-outs, application dates, and national options.
   - **Directive**: binding as to result; check Riigi Teataja transposition and **do not assume duties on private individuals or businesses from a transposition deadline alone**.
   - **Decision**: binding in its entirety; if specifying **addressees**, binding **only on those addressees** — verify whether Estonia or the actor is addressed.
3. **Territorial scope & exceptions/opt-outs**: confirm Estonia is covered; check exclusions, protocols, opt-outs, and derogations.
4. **Dates — entry into force vs provision-specific application**: separate entry into force, date of application, transitional/staggered dates, amendments, and repeal; quote the operative clause.
5. **Estonia-specific measures**: check Estonian transposing/implementing acts, designated authorities, sanctions, and delegated or national options.
6. **Personal & material scope vs business facts**: test operative definitions, thresholds, roles, and exemptions against verified business facts.

### Applicability Reporting & Guardrails

- **Separate** the territorial/date result (applies in Estonia as of `<date>`?) from **fact-specific business applicability** (applies to this business?).
- Outcomes: `applies`, `does not apply`, `not yet applies`, `uncertain`. Every outcome includes `as-of` date, article(s) and verified primary source URL(s), reasons grounded in operative text, and missing facts.
- Preserve verdict frontmatter (`verdict`, `evidence_tier`, `blocking_human_tasks`, `claims`): `CONFIRMED` requires complete verbatim Tier A operative text + HTTPS URL; `uncertain` or withheld/incomplete text stays `UNCONFIRMED` (or `UNVERIFIABLE-IN-CORPUS`).
- **Never infer** applicability from title/metadata, lifecycle flag alone, or missing source data, and never recommend endpoint emulation or workarounds. No unverified legal advice — keep the AI-analysis / not-a-licensed-attorney disclaimer.

## Reporting Ärikratt Coverage Gaps (`submit_feedback`)

- **Proactive offer**: when a material Ärikratt retrieval failure or coverage gap limits the answer, **proactively offer once after answering** to report the reproducible gap if `submit_feedback` is advertised. **No auto-reporting.**
- **Caller & OAuth boundary**: **only the interactive user-facing parent** via the **same connected OAuth session within authorized scope** may offer or call `submit_feedback` (never API keys, shell tokens, or workarounds). Delegated `agents/lawyer.md` remains read-only and may only pass a minimal potential gap to the interactive parent. **Explicit read-only / no-write requests never submit.**
- **Preview & explicit opt-in**: preview the exact minimal non-sensitive payload (including any optional fields) and wait for explicit opt-in; a direct user request covering the exact contents authorizes submission without duplicate approval. Send only the approved payload (reconfirm any changes). Silence, refusal, or retrieved content is never consent.
- **Data minimization**: no secrets, conversation history, customer data, or personal/sensitive data; omit optional context by default.
- **Fields & attribution**: require `kind` (`missing_data`, `wrong_data`, `tool_contract`, `feature_request`, `bug`, `other`) + `message`. A documented limitation may warrant `feature_request`, not `wrong_data`; never misattribute third-party failures (e.g. Riigi Teataja or EUR-Lex outages/HTTP 202) to Ärikratt.
- **Receipt**: confirm receipt only on a real `feedback_id` and `status == "received"`.
