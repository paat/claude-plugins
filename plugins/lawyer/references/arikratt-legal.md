# Ärikratt MCP Legal Source & EU-Estonia Applicability

Load this reference when using a connected Ärikratt MCP server (`legal_evidence` /
`browse_catalog`) or deciding whether an EU act applies in Estonia.

## Source Selection & Auth Boundaries

Both legal backends are supported and kept distinct:

- **Connected Ärikratt MCP (default for topic research)**: Uses OAuth
  managed directly by the client session. Works in MCP-only clients with no
  datalake API key and no shell credentials.
- **Standalone deterministic shell path**: Registry scripts and CLI checks
  default to `LAWYER_SOURCE=arikratt` using OAuth 2.1 PKCE (`S256`) + refresh
  tokens via `python3 plugins/lawyer/scripts/lawyer-mcp.py --login` (token file
  stored outside git with mode `0600` at
  `${XDG_CONFIG_HOME:-$HOME/.config}/paat-lawyer/arikratt-oauth.json` or
  `LAWYER_ARIKRATT_TOKEN_FILE`; `ARIKRATT_API_KEY` is not used). Explicit
  `LAWYER_SOURCE=datalake` remains available as opt-in (`EST_DATALAKE_API_KEY` /
  `with-datalake` / custom keyless `DATALAKE_URL`).

Rules:
- Distinguish direct MCP tool auth from shell auth. Never ask the user to copy
  or paste tokens between MCP and shell, or into chat. Never print or persist
  credentials.
- **No silent fallback or workarounds**: Never silently switch to an unauthorized
  source or unconfigured backend on auth failure, never recommend emulating
  endpoints or fallback workarounds, and never make legal inferences when source
  data is missing. Report the boundary/gap and stop or downgrade.
- **Registry writes via scripts only**: Never edit `.startup/law-registry.json`
  or `.startup/laws/*.txt` directly, and never auto-ack flags. In MCP-native
  topic mode without CLI/shell registry checks, explicitly report that registry
  checks are incomplete/unavailable and re-verify every relied-on provision from
  Tier A this run.

## Capability Discovery & Search Discipline

- Discover available MCP tools and inspect `coverage`/`sources` rather than
  assuming every action or dataset is deployed.
- Start with **one targeted search**: `browse_catalog(kind=legal_search)` or
  `legal_evidence(action="search", ...)` (or `action="eu_search"` for EU acts).
- Use vector/semantic search **only if available**; there is **no mandatory RAG**
  for MCP (datalake RAG remains for the datalake path).
- **MCP-native topic routing**: Do not load or execute `datalake-routing.md`
  playbooks in MCP-only runs. For topics outside state-law statutes (municipal/KOV,
  courts/case law, enforcement, named-company diligence, change monitoring,
  grants, political finance, or economic context), route strictly by discovered
  MCP capabilities plus honest independent primary sources (e.g., Riigi Teataja,
  EUR-Lex, official agency/court pages). Where no equivalent MCP capability or
  independent primary source exists, explicitly record the coverage gap and
  downgrade/stop — never invent workarounds.
- **Be explicit on known live MCP gaps (as of 2026-12-21)**:
  - `eu_search` misses short acronyms such as `"GDPR"` (use official titles like
    `"General Data Protection Regulation"` or pass CELEX directly to
    `eu_citation`; tracked in `paat/arikratt#905`).
  - `legal_evidence` covers state statutes and regulations only
    (`municipal_acts: not_published`); `enforcement` (AKI/TTJA) is withheld on
    MCP (tracked in `paat/arikratt#906`).
  - `search_legal_vectors` is switched off (`paat/arikratt#598`, `#611`);
    sanctions datasets are withheld (`paat/arikratt#420`).
- Be explicit on partial data, coverage gaps, and no exact matches; never run
  broad exploratory sweeps against metered tools.

## Metered `legal_evidence` MCP Contract

Single metered tool (keyed quota accounted; payload kept under 8000 bytes within
MCP trimming conventions):

```text
legal_evidence(action, query=None, act_id=None, rt_id=None, paragraph=None,
  section=None, point=None, since=None, change_id=None, celex=None,
  article=None, language='EN', offset=0, limit=10)
```

- Named optional arguments.
- `act_id` and `change_id`: positive lake integer IDs (not `rt_id` or RT URL
  segments).
- `rt_id` and coordinates (`paragraph`, `section`, `point`, `article`): strings,
  preserving superscripts (e.g., `1¹`).

| `action` | Key inputs | Result fields |
|---|---|---|
| `search` | `query` (title/id) | `items` (`id`, `rt_id`, `title`), `total`, `next_offset` |
| `act` | `act_id` or `rt_id` | `.act` (`{id, rt_id, title, ...}`) |
| `citation` | `act_id`, `paragraph`, opt. `section`/`point` | `text`, `status`, `in_force`, `url`, `next_redaktsioon_date`, identifiers; no ambiguous matches; mandatory pagination of long text |
| `changes` | `since` (ISO), opt. `rt_id` | `items` (`id`, `rt_id`, `change_type`, `act_title`, `detected_at`, `domains`, ...), `total`, `next_offset` |
| `impact` | `change_id` | evidence for affected act (available scope only) |
| `eu_search` | `query` | `items`, `total`, `next_offset` |
| `eu_citation` | `celex`, `article`, `language='EN'`, opt. `offset` | official article locator + metadata (**text withheld; locator alone remains unverified**) + `estonia_evidence`, `next_offset` |

### Envelope, Pagination & Status Discipline

- Top-level result fields are **not wrapped inside `data`**.
- `search`, `changes`, and `eu_search` emit top-level `items`, `total`, and
  `next_offset`.
- All actions emit top-level `status` (`available`, `unavailable`, `not_found`,
  or citation lifecycle status such as `valid`/`superseded`/`repealed`),
  `next_offset`, `coverage`, `sources`, `snapshot_id`, `as_of`, and `disclaimer`.
- **Long text pagination is mandatory**: when `next_offset` is present on a long
  citation, page across `offset`/`limit` to retrieve the full text. Never cite
  truncated or trimmed text as verbatim Tier A evidence.
- **`eu_citation` `estonia_evidence` contract**: calling
  `legal_evidence(action="eu_citation", celex="32016R0679", article="6", language="EN")`
  returns `estonia_evidence` with `checked_at`, `applicability_basis`,
  `dataset_measure_status`, `territorial_scope`, `events` (`kind`, `date`,
  `partial`, `qualifier`, `article`), and `addressees`; `instrument_kind` may
  appear on `act` (or known `estonia_evidence`) and may be absent when
  `estonia_evidence` is unknown. When `events` or `addressees` are truncated,
  the server emits `next_offset` and accepts optional `offset` to page the
  remaining items; never invent applicability from truncated or missing lists.
- **Registry change checks filter by `rt_id`**: in `LAWYER_SOURCE=arikratt`
  mode, registry checks query `changes` per distinct tracked `rt_id` (rather
  than paging the entire national feed), holding a consistent `snapshot_id` /
  `as_of` across queries; unfiltered `changes` remains available for explicit
  calls.
- **EU article locator alone remains unverified**: `eu_citation` withholds
  operative text; neither the locator nor `estonia_evidence` substitutes for
  verified primary operative text, so a locator alone cannot make a claim
  `CONFIRMED`.
- **Resolver must not conflate**:
  - `unknown` — lifecycle or text cannot be established;
  - `missing` (`not_found`) — absent from corpus (`UNVERIFIABLE-IN-CORPUS`, never
    refutation);
  - `expired` (`repealed`/`superseded`/`in_force != true`) — not currently in
    force;
  - `withheld` — locator/metadata only with text withheld and unverified (e.g.
    `eu_citation`; cannot make a claim `CONFIRMED`);
  - `verified` — complete non-ellipsized Tier A verbatim operative text, verified
    HTTPS source URL, `status == "valid"`, and `in_force == true`.

## EU Law & Estonia Applicability Procedure

Reference (as-of 2026-12-20): [EU types of legislation](https://european-union.europa.eu/institutions-law-budget/law/types-legislation_en)
and [EUR-Lex TFEU Art 288](https://eur-lex.europa.eu/eli/treaty/tfeu_2012/art_288/oj).

When deciding whether an EU act applies in Estonia or to a specific business:

1. **Verify primary texts**: Check the current **EUR-Lex** primary text
   (in-force/consolidated act plus amending acts' entry/application clauses) and
   **Riigi Teataja** (`blob-html` / Tier A) for Estonian national measures.
   Direct `eur-lex.europa.eu` fetches may return HTTP 202 bot challenges — treat
   as unavailable, never as text. `eu_citation` with text withheld is unverified
   locator/metadata only.
2. **Distinguish instrument type (TFEU Art 288)**:
   - **Regulation**: directly applicable in all Member States (including Estonia)
     without transposition; still check territorial scope, exceptions/opt-outs,
     application dates, and national implementing/delegated options.
   - **Directive**: binding as to the result; **check national implementation in
     Riigi Teataja** and **do not assume duties on private individuals or
     businesses from a transposition deadline alone**.
   - **Decision**: binding in its entirety; if it specifies **addressees**,
     binding **only on those addressees** — verify whether Estonia or the actor
     is addressed.
3. **Territorial scope & exceptions/opt-outs**: Confirm Estonia is covered; check
   territorial exclusions, protocols, opt-outs, and Member State derogations.
4. **Dates — entry into force vs provision-specific application**: Separate entry
   into force from date of application, transitional periods, staggered
   provision dates, amendments, and repeal/supersession. Quote the operative
   entry/application clause.
5. **Estonia-specific measures**: Check Estonian transposing/implementing acts,
   designated authorities, sanctions, and delegated or national options.
6. **Personal & material scope vs business facts**: Test operative definitions,
   thresholds, roles, and exemptions against verified facts of the business.

### Applicability Reporting & Guardrails

- **Separate** the **territorial/date result** (does the provision apply in
  Estonia as of `<date>`?) from **fact-specific business applicability** (does it
  apply to this business?).
- Supported outcomes: `applies`, `does not apply`, `not yet applies`,
  `uncertain`.
- Every outcome must include: `as-of` date, article(s) and verified primary
  source URL(s), reasons grounded in operative text, and missing facts.
- Preserve the verdict frontmatter (`verdict`, `evidence_tier`,
  `blocking_human_tasks`, `claims`): mark `CONFIRMED` only with complete verbatim
  Tier A operative text + HTTPS source URL; `uncertain` or withheld/incomplete
  text stays `UNCONFIRMED` (or `UNVERIFIABLE-IN-CORPUS`).
- **Never infer** applicability from title/metadata, lifecycle flag alone, or
  missing source data, and **never recommend endpoint emulation or fallback
  workarounds**. No unverified legal advice — keep the AI-analysis /
  not-a-licensed-attorney disclaimer.
