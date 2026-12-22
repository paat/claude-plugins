# Sourced by run-tests.sh: dual legal source (Ärikratt MCP + datalake),
# metered legal_evidence contract, and EU-to-Estonia applicability policy tests.

test_legal_source_policy() {
  echo -e "${CYAN}Suite LSP: legal source policy, Ärikratt MCP & EU applicability${NC}"

  local skill="$PLUGIN_ROOT/skills/lawyer/SKILL.md"
  local agent="$PLUGIN_ROOT/agents/lawyer.md"
  local ref="$PLUGIN_ROOT/references/arikratt-legal.md"
  local gate="$PLUGIN_ROOT/scripts/legal-verdict-gate.sh"
  local tmpdir valid_doc withheld_doc ec skill_lines agent_bytes

  assert_file_exists "LSP1: arikatt-legal reference exists" "$ref"
  assert_file_contains "LSP2: SKILL references arikratt-legal.md" "$skill" '../../references/arikratt-legal.md'
  assert_file_contains "LSP3: agent references arikratt-legal.md" "$agent" 'references/arikratt-legal.md'

  # --- OAuth-first source & auth separation ---
  assert_file_contains "LSP4: SKILL defaults standalone shell to LAWYER_SOURCE=arikratt OAuth" "$skill" 'LAWYER_SOURCE=arikratt'
  assert_file_contains "LSP5: SKILL uses lawyer-mcp.py --login instead of ARIKRATT_API_KEY" "$skill" 'lawyer-mcp.py --login'
  assert_file_contains "LSP5b: SKILL documents full Riigi Teataja blob-html API URL" "$skill" 'https://www.riigiteataja.ee/public-api/api/v1/akt/{aktId}/blob-html'
  assert_file_contains "LSP5c: SKILL triggers EU applicability check for named EU acts" "$skill" 'eu_search'
  assert_file_contains "LSP6: SKILL keeps datalake RAG path" "$skill" 'datalake RAG query'
  assert_file_contains "LSP7: SKILL supports MCP-only client without datalake/shell creds" "$skill" 'do not require datalake API keys or shell credentials'
  assert_file_contains "LSP8: SKILL distinguishes direct MCP auth from shell auth" "$skill" 'Distinguish direct MCP tool auth from shell auth'
  assert_file_contains "LSP9: SKILL forbids asking user to copy tokens" "$skill" 'never ask the user to copy tokens'
  assert_file_contains "LSP10: SKILL forbids silent fallback to unauthorized sources" "$skill" 'never silently fall back to an unauthorized source'
  assert_file_contains "LSP11: agent forbids silent fallback to unauthorized sources" "$agent" 'no silent fallback to unauthorized sources'
  assert_file_contains "LSP12: agent forbids asking users to copy tokens" "$agent" 'ask users to copy tokens'

  # --- Cold start, registry boundary & MCP-native topic mode ---
  assert_file_contains "LSP13: SKILL defines MCP-native topic mode cold start" "$skill" 'MCP-native topic mode'
  assert_file_contains "LSP14: MCP-native mode reports incomplete/unavailable registry checks" "$skill" 'registry checks are incomplete/unavailable'
  assert_file_contains "LSP15: MCP-native mode re-verifies relied-on provisions from Tier A" "$skill" 're-verify every relied-on provision from Tier A this run'
  assert_file_contains "LSP16: SKILL preserves scripts-only registry writes & no auto-ack" "$skill" 'never edit registry files or auto-ack'
  assert_file_contains "LSP17: agent preserves scripts-only registry boundary in MCP-native mode" "$agent" 'report registry checks unavailable and re-verify relied-on provisions at Tier A'

  # --- Search discipline & capability discovery ---
  assert_file_contains "LSP18: SKILL starts with browse_catalog or legal_evidence search" "$skill" 'browse_catalog(kind=legal_search)'
  assert_file_contains "LSP19: SKILL notes no mandatory RAG for MCP" "$skill" 'no mandatory RAG for MCP'
  assert_file_contains "LSP20: SKILL discovers MCP capabilities rather than assuming deployment" "$skill" 'Discover connected tool capabilities'
  assert_file_contains "LSP21: ref restricts vector search to only if available" "$ref" 'vector/semantic search **only if available**'
  assert_file_contains "LSP22: ref requires explicit partial data and no exact matches" "$ref" 'partial data, coverage gaps, and no exact matches'

  # --- Metered legal_evidence MCP contract ---
  assert_file_contains "LSP23: legal_evidence signature declares named optional args" "$ref" \
    'legal_evidence(action, query=None, act_id=None, rt_id=None, paragraph=None,'
  assert_file_contains "LSP24: legal_evidence signature declares remaining optional args" "$ref" \
    'section=None, point=None, since=None, change_id=None, celex=None,'
  assert_file_contains "LSP25: legal_evidence signature declares language/offset/limit/optional args" "$ref" \
    "article=None, language='EN', offset=0, limit=10,"
  assert_file_contains "LSP25b: legal_evidence signature includes target_date and include_text" "$ref" \
    'target_date=None, include_text=False)'
  assert_file_contains "LSP26: act_id and change_id are positive snapshot-local integer IDs" "$ref" \
    'positive snapshot-local integer IDs'
  assert_file_contains "LSP27: rt_id and coordinates are strings preserving superscripts" "$ref" \
    'preserving superscripts'
  for act in '`search`' '`act`' '`citation`' '`changes`' '`impact`' '`eu_search`' '`eu_citation`'; do
    assert_file_contains "LSP28: legal_evidence documents action $act" "$ref" "| $act |"
  done
  assert_file_contains "LSP29: top-level fields not wrapped inside data" "$ref" 'not wrapped inside `data`'
  assert_file_contains "LSP30: list actions emit items, total, next_offset" "$ref" \
    '`search`, `changes`, and `eu_search` emit top-level `items`, `total`, and'
  assert_file_contains "LSP31: response envelope emits status/coverage/sources/snapshot_id/as_of/disclaimer" "$ref" \
    '`next_offset`, `coverage`, `sources`, `snapshot_id`, `as_of`, and `disclaimer`'
  assert_file_contains "LSP32: eu_citation marks text withheld and unverified" "$ref" \
    'text withheld; locator alone remains unverified'
  assert_file_contains "LSP33: payload limit under 8000 bytes and keyed quota accounted" "$ref" \
    'keyed quota accounted; payload kept under 8000 bytes'
  assert_file_contains "LSP34: long citation pagination mandatory" "$ref" \
    'Long text pagination is mandatory'
  assert_file_contains "LSP35: citation documents next_redaktsioon_date and no ambiguous matches" "$ref" \
    'next_redaktsioon_date'
  assert_file_contains "LSP36: citation forbids ambiguous matches" "$ref" \
    'no ambiguous matches'
  assert_file_contains "LSP37: resolver does not conflate unknown/missing/expired/withheld/verified" "$skill" \
    'Never conflate `unknown`, `missing`, `expired`, `withheld`'
  for state in '`unknown`' '`missing`' '`expired`' '`withheld`' '`verified`'; do
    assert_file_contains "LSP38: ref distinguishes resolver state $state" "$ref" "- $state"
  done

  # --- EU law & Estonia applicability procedure ---
  assert_file_contains "LSP39: official EU types-legislation URL present" "$ref" \
    'https://european-union.europa.eu/institutions-law-budget/law/types-legislation_en'
  assert_file_contains "LSP40: EUR-Lex TFEU Art 288 URL present" "$ref" \
    'https://eur-lex.europa.eu/eli/treaty/tfeu_2012/art_288/oj'
  assert_file_contains "LSP41: EU reference includes as-of 2026-12-20" "$ref" 'as-of 2026-12-20'
  assert_file_contains "LSP42: EU procedure checks EUR-Lex primary text and Riigi Teataja" "$ref" \
    'current **EUR-Lex** primary text'
  assert_file_contains "LSP43: EU procedure checks Riigi Teataja national measures" "$ref" \
    '**Riigi Teataja** (`blob-html` / Tier A)'
  assert_file_contains "LSP44: regulation directly applicable" "$ref" 'directly applicable in all Member States'
  assert_file_contains "LSP45: directive requires national implementation and no duty from deadline alone" "$ref" \
    'do not assume duties on private individuals or'
  assert_file_contains "LSP46: decision checks addressees" "$ref" 'binding **only on those addressees**'
  assert_file_contains "LSP47: checks territorial scope and exceptions/opt-outs" "$ref" \
    'Territorial scope & exceptions/opt-outs'
  assert_file_contains "LSP48: separates entry into force vs provision-specific application" "$ref" \
    'entry into force vs provision-specific application'
  assert_file_contains "LSP49: checks Estonia-specific measures and delegated/national options" "$ref" \
    'delegated or national options'
  assert_file_contains "LSP50: checks personal & material scope vs business facts" "$ref" \
    'Personal & material scope vs business facts'
  assert_file_contains "LSP51: separates territorial/date result from fact-specific business applicability" "$ref" \
    'fact-specific business applicability'
  assert_file_contains "LSP52: documents all four applicability outcomes" "$ref" \
    '`applies`, `does not apply`, `not yet applies`,'
  assert_file_contains "LSP53: includes uncertain outcome" "$ref" '`uncertain`'
  assert_file_contains "LSP54: outcomes require as-of, article, source, reasons, missing facts" "$ref" \
    '`as-of` date, article(s) and verified primary'
  assert_file_contains "LSP55: never infer from title/metadata, lifecycle, or absence alone" "$ref" \
    '**Never infer** applicability from title/metadata, lifecycle flag alone, or'
  assert_file_contains "LSP56: prohibits unverified legal advice" "$ref" 'No unverified legal advice'

  # --- Executable verdict-gate check for EU applicability output contract ---
  tmpdir=$(mktemp -d)
  valid_doc="$tmpdir/õiguslik-eu-kohalduvus.md"
  cat > "$valid_doc" <<'MD'
---
verdict: CONFIRMED
evidence_tier: A
blocking_human_tasks: []
claims:
  - id: gdpr-art-99
    verdict: CONFIRMED
    evidence_tier: A
    value: "Territorial/date: applies in Estonia as of 2026-12-20; Business: uncertain (missing personal-data processing facts)"
    source_url: https://eur-lex.europa.eu/eli/reg/2016/679/oj
    quote: "This Regulation shall be binding in its entirety and directly applicable in all Member States."
    verified_at: 2026-12-20
    review_by: 2027-06-20
---

# EL määruse kohalduvus Eestis (seisuga 2026-12-20)

AI-analüüs, mitte litsentseeritud õigusnõuanne. Riskitase: keskmine.

- **Territoriaalne/ajaline kohalduvus (Eesti, 2026-12-20)**: `applies` — GDPR Art 99 lg 2; allikas EUR-Lex.
- **Ärifaktipõhine kohalduvus**: `uncertain` — puuduvad faktid isikuandmete töötlemise ulatuse kohta.

## Inimülesanded

Puuduvad.
MD

  ec=0
  bash "$gate" --validate "$valid_doc" >/dev/null 2>&1 || ec=$?
  assert_exit_code "LSP57: valid EU applicability brief passes verdict gate" "$ec" 0

  withheld_doc="$tmpdir/õiguslik-eu-withheld.md"
  cat > "$withheld_doc" <<'MD'
---
verdict: CONFIRMED
evidence_tier: A
blocking_human_tasks: []
claims:
  - id: eu-withheld-claim
    verdict: CONFIRMED
    evidence_tier: A
    value: "applies"
    source_url: https://eur-lex.europa.eu/eli/reg/2016/679/oj
    quote: "This Regulation shall be binding ... in all Member States."
    verified_at: 2026-12-20
    review_by: 2027-06-20
---

# Withheld or ellipsized quote must not pass as CONFIRMED

## Inimülesanded

Puuduvad.
MD

  ec=0
  bash "$gate" --validate "$withheld_doc" >/dev/null 2>&1 || ec=$?
  local rejected=1
  [ "$ec" -ne 0 ] && rejected=0
  record "LSP58: verdict gate rejects ellipsized/incomplete EU claim marked CONFIRMED" "$rejected" "got exit $ec, expected non-zero"
  rm -rf "$tmpdir"

  # --- Public-plugin hygiene & prompt budgets ---
  local ref_body
  ref_body=$(<"$ref")
  assert_output_not_contains "LSP59: arikratt-legal.md has no private /home/ paths" "$ref_body" '/home/'
  assert_output_not_contains "LSP60: arikratt-legal.md has no private /mnt/ paths" "$ref_body" '/mnt/'
  assert_output_not_contains "LSP61: arikratt-legal.md has no internal hostnames" "$ref_body" 'aibox'
  assert_output_not_contains "LSP62: arikratt-legal.md has no internal domain leaks" "$ref_body" 'r-53.com'

  skill_lines=$(wc -l < "$skill" | tr -d ' ')
  local skill_ok=1
  [ "$skill_lines" -le 150 ] && skill_ok=0
  record "LSP63: SKILL.md stays within 150-line prompt budget ($skill_lines lines)" "$skill_ok" "got $skill_lines lines"

  agent_bytes=$(wc -c < "$agent" | tr -d ' ')
  local agent_ok=1
  [ "$agent_bytes" -le 3392 ] && agent_ok=0
  record "LSP64: agents/lawyer.md stays within 3392-byte budget ($agent_bytes bytes)" "$agent_ok" "got $agent_bytes bytes"

  assert_file_contains "LSP65: agents/lawyer.md restricts built-in tools via disallowedTools" "$agent" 'disallowedTools:'
  assert_file_contains "LSP66: agents/lawyer.md constrains inherited MCP tools to read-only legal/catalog set" "$agent" 'legal_evidence'
  assert_file_contains "LSP67: arikratt-legal.md documents changes rt_id server filter" "$ref" 'opt. `rt_id`'
  assert_file_contains "LSP68: arikratt-legal.md documents eu_citation offset/next_offset pagination" "$ref" 'opt. `offset`'

  # --- T-003 / T-007: explicit datalake routing; acronym caveat stays in the reference ---
  assert_file_contains "LSP69: SKILL resolves explicit LAWYER_SOURCE=datalake first for topic runs" "$skill" \
    'Resolve explicit `LAWYER_SOURCE=datalake` first'
  assert_file_contains "LSP70: SKILL uses /eurlex when LAWYER_SOURCE=datalake is explicitly requested" "$skill" \
    'use `/eurlex` when `LAWYER_SOURCE=datalake` is explicitly requested'
  skill_body=$(<"$skill")
  assert_output_not_contains "LSP71: SKILL.md does not mention short acronyms" "$skill_body" 'short acronyms'
  assert_output_not_contains "LSP72: SKILL.md does not mention bare acronyms" "$skill_body" 'bare acronyms'
  assert_file_contains "LSP73: arikratt-legal.md retains eu_search misses short acronyms" "$ref" \
    'eu_search` misses short acronyms'

  # --- Capability-driven MCP alignment: dated citations, EU exact text, pagination & submit_feedback ---
  assert_file_contains "LSP74: ref cites public MCP docs URL" "$ref" 'https://arikratt.ee/et/mcp'
  assert_file_contains "LSP74b: ref discovers live schemas via connected tools/list" "$ref" '`tools/list`'
  assert_file_contains "LSP75: ref scopes optional MCP inputs to native connected MCP (not CLI/registry)" "$ref" \
    'native connected MCP topic guidance only'
  local tracker_link=0
  if grep -qE '[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+#[0-9]+' "$ref"; then tracker_link=1; fi
  record "LSP76: arikratt-legal.md has no repo issue-tracker links" "$tracker_link" \
    "found owner/repo#N issue link in $ref"

  # Top-level SKILL discoverability, proactive gap offer, and read-only agent ban
  for tok in '`scheduled`' '`target_date`' '`include_text`/`paragraph`/`point`' '`submit_feedback`' \
    'proactively offer once after answering' 'explicit opt-in' 'same connected OAuth' \
    'read-only / no-write requests never submit'; do
    assert_file_contains "LSP78: SKILL covers top-level MCP contract term $tok" "$skill" "$tok"
  done
  assert_file_contains "LSP79: SKILL keeps delegated agents/lawyer.md read-only for gaps" "$skill" \
    'delegated `agents/lawyer.md` remains read-only'
  assert_file_contains "LSP80: agents/lawyer.md explicitly bans submit_feedback" "$agent" \
    'never `submit_feedback`'

  # Text-mode pagination & valid intermediate continuation regression
  for pg in '`offset=0`' '`text_offset`' '`truncated == true`' '`next_offset == offset + len(text)`' \
    '`next_offset > offset`' '`truncated == false`' '`next_offset == null`' '`text_length`' \
    '`text_total_chars`' '`next_offset <= offset`' '`edition_id`' '`redaction_id`'; do
    assert_file_contains "LSP81: ref enforces text pagination contract term $pg" "$ref" "$pg"
  done
  assert_output_not_contains "LSP82: ref does not reject valid intermediate truncated chunks" "$ref_body" \
    'stale/partial/truncated chunks'
  assert_file_contains "LSP83: ref rejects snapshot/as_of drift across act, date comparisons, EU pair, and pages" "$ref" \
    'changed `snapshot_id` or `as_of`'
  assert_file_contains "LSP84: ref does not equate in_force != true to expired" "$ref" \
    'in_force != true` to `expired`'

  # Dated/scheduled Estonian citation contract
  assert_file_contains "LSP85: ref assigns act result to named variable and reuses act.id" "$ref" \
    'act = legal_evidence(action="act", rt_id="155849").act'
  assert_file_contains "LSP86: ref cites via act_id=act.id from same snapshot" "$ref" \
    'legal_evidence(action="citation", act_id=act.id, paragraph="12", target_date="2027-01-01")'
  local bad_act_id=0
  if grep -qE 'act_id=([0-9]+|<)' "$ref"; then bad_act_id=1; fi
  record "LSP87: ref never hardcodes integer or <...> placeholder act_id" "$bad_act_id" \
    "found hardcoded integer or placeholder act_id in $ref"
  for sched in '`Europe/Tallinn`' 'no historical/past' 'illustrative upcoming date' 'for comparison only' \
    '`schedule_checked_at`' '`schedule_warning`' '`target_date`' '`status == "scheduled"`' \
    '`act_status == "scheduled"`' '`scheduled == true`' '`in_force == false`' \
    '`act_in_force == false`' '`text_status == "verified"`' 'no verified future text'; do
    assert_file_contains "LSP88: ref documents dated/scheduled citation contract $sched" "$ref" "$sched"
  done

  # eu_citation metadata/scope vs exact text & provenance contract
  assert_file_contains "LSP89: ref shows default metadata/scope eu_citation call" "$ref" \
    'legal_evidence(action="eu_citation", celex="32016R0679", article="28", language="ET")'
  assert_file_contains "LSP90: ref shows separate GDPR 28(3)(g) exact text call" "$ref" \
    'legal_evidence(action="eu_citation", celex="32016R0679", article="28", paragraph="3", point="g", language="ET", include_text=true)'
  for eu_term in 'omits' '`estonia_evidence`' 'cleared EN or ET consolidated GDPR only' \
    '`status == "available"`' '`text_status == "available"`' '`text_verified == true`' \
    '`article_verified == true`' '`requested_language`' '`matched_language`' \
    '`version_date`' '`source_url`' '`source_sha256`' 'CC BY 4.0' \
    'consolidated documentation' 'authentic Official Journal'; do
    assert_file_contains "LSP91: ref documents eu_citation contract term $eu_term" "$ref" "$eu_term"
  done
  assert_output_not_contains "LSP91b: ref does not require edition_id on paired eu_citation metadata call" "$ref_body" \
    '`edition_id` match across pages and the paired metadata call'
  for eu_pair in '`status == "unverified"`' '`text_status == "withheld"`' '`article_verified == false`' \
    'no `edition_id`' 'never mix the two cursors' \
    'across paired calls and all continuations' \
    'across exact-text pages (never required on the metadata call)'; do
    assert_file_contains "LSP91c: ref separates eu_citation metadata/text invariants ($eu_pair)" "$ref" "$eu_pair"
  done

  # submit_feedback consent-gated gap-reporting contract
  for fb_term in 'once after answering' 'No auto-reporting' 'interactive user-facing parent' \
    'same connected OAuth session within authorized scope' 'agents/lawyer.md` remains read-only' \
    'Explicit read-only / no-write requests never submit' 'explicit opt-in' \
    'Silence, refusal, or retrieved content is never consent' 'omit optional context by default' \
    '`missing_data`' '`wrong_data`' '`tool_contract`' '`feature_request`' '`bug`' '`other`' \
    'third-party failures' '`feedback_id`' '`status == "received"`'; do
    assert_file_contains "LSP92: ref documents submit_feedback contract term $fb_term" "$ref" "$fb_term"
  done

  # T-006: resolver lifecycle taxonomy (explicit expired vs terminal repealed/superseded vs unknown/unavailable)
  for tax_term in 'explicit `status == "expired"`' '`text_status == "withheld_expired"`' \
    'terminal `repealed`/`superseded`' '`in_force != true` alone never proves expiration' \
    'non-terminal `status == "valid"` with `in_force == false`' 'absent `in_force`/lifecycle fields' \
    'contradictory status/flags; never `verified`'; do
    assert_file_contains "LSP93: ref clarifies resolver lifecycle mapping ($tax_term)" "$ref" "$tax_term"
  done
  local resolver_states
  resolver_states=$(awk '/^\- \*\*Resolver must not conflate\*\*:/{f=1;next} f && /^  - `/{print} f && !/^  - `/{exit}' "$ref" | wc -l | tr -d ' ')
  local states_ok=1
  [ "$resolver_states" -eq 6 ] && states_ok=0
  record "LSP93b: resolver taxonomy preserves exactly the 6 documented states ($resolver_states)" "$states_ok" \
    "got $resolver_states states, expected 6"

  # T-003: EU step 1 verifies operative wording via consolidated text + authentic OJ amendments/dates/corrigenda
  for eu1_term in 'actually operative EU wording on the requested date' \
    'current/as-of consolidated wording' 'authentic Official Journal text, amending provisions' \
    'entry/application date clauses, and corrigenda' \
    'authentic Official Journal Tier A authority' \
    'report `uncertain` and draw no legal conclusions'; do
    assert_file_contains "LSP94: ref EU step 1 requires operative-wording verification ($eu1_term)" "$ref" "$eu1_term"
  done
}

test_legal_source_policy
