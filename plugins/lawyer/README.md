# lawyer

On-demand Estonian/EU legal risk analysis for SaaS projects. Queries the
est-saas-datalake once, verifies decisive claims against primary sources
(Riigi Teataja, EUR-Lex), and writes one concise Estonian decision brief to
`docs/legal/õiguslik-*.md`. Not a licensed attorney — risk levels and
mitigations, never a definitive legal opinion.

A law registry tracks the provisions your code depends on and flags them when
the law changes.

## Usage

```
/lawyer <topic>
/lawyer register <slug> <act_id> "<citation>" "<purpose>" [--force]
/lawyer unregister|ack|issue <slug>
/lawyer ack-all|status|check
```

In Codex, invoke the `lawyer` skill with the same arguments.

- **Topic run**: preflight → `check` → topic-scoped analysis → brief with
  verdict frontmatter (`verdict`, `evidence_tier`, `blocking_human_tasks`,
  `claims`) validated by `scripts/legal-verdict-gate.sh --validate`.
- **Evidence tiers**: `CONFIRMED` needs a complete verbatim Tier A sentence and
  HTTPS source URL. Datalake absence is `UNVERIFIABLE-IN-CORPUS`, never a
  refutation.
- **Law registry**: `.startup/law-registry.json` + `.startup/laws/<slug>.txt`;
  source files mark dependencies with `LAW: <slug>` comments. `check` polls the
  datalake change feed and re-checks in-force status; `ack` runs inside the PR
  that ships the code fix. See `references/law-registry.md`.
- The `lawyer` agent (Claude Code) runs the same skill as a one-shot consultant
  other workflows can dispatch.

saas-startup-team keeps its own copy of `legal-verdict-gate.sh` to gate merges
on hedged `docs/legal/*.md` verdicts; the two copies must stay byte-identical
(`tests/skill-contract.tests.sh` checks this in a repo checkout).

## Dependencies

- `bash` 4+, `curl`, `jq`, `python3`, `awk`, `sed`, `git`
- `gh` (authenticated) — only for `/lawyer issue` and interactive backlog review
- **Legal source (`LAWYER_SOURCE`)** — both backends are supported and maintained:
  - `LAWYER_SOURCE=datalake` (default): queries `DATALAKE_URL` (default `https://datalake.r-53.com`). Export `EST_DATALAKE_API_KEY` (takes precedence for any `DATALAKE_URL`), or provide `with-datalake COMMAND [ARG...]` on `PATH` (used automatically when `EST_DATALAKE_API_KEY` is unset and `DATALAKE_URL` is the exact hosted default; never forwarded to custom URLs, lookalikes, or redirects). Keyless reads work for custom deployments that do not require auth.
  - `LAWYER_SOURCE=arikratt`: routes `/lawyer` shell scripts (`preflight`, `register`, `check`, `ack`, `fixplan`) through the stdlib CLI `python3 plugins/lawyer/scripts/lawyer-mcp.py ACTION [name=value ...] | --self-test` against Ärikratt MCP (`legal_evidence`) using `ARIKRATT_API_KEY` (never printed, no silent fallback to datalake).
  - **Native MCP-only topic mode**: when an Ärikratt MCP server (`legal_evidence`) is configured directly in the agent runtime, `/lawyer <topic>` can call `legal_evidence` natively without shell scripts; the CLI above provides the same allowlisted reads for registry and shell workflows.

## Installation

- **Install for you** (user scope) — available in all your projects:
  `/plugin install lawyer@paat-plugins`
- **Install for all collaborators on this repository** (project scope) — commit `.claude/settings.json` with the plugin enabled.
- **Install for you, in this repo only** (local scope) — enable it in `.claude/settings.local.json`.

Codex: `codex plugin marketplace add paat/claude-plugins`, then install
`lawyer` from the `paat-plugins` marketplace.

## Tests

```bash
bash plugins/lawyer/tests/run-tests.sh                                  # offline suite (hermetic)
bash plugins/lawyer/tests/test-integration.sh                           # live datalake smoke test
LAWYER_SOURCE=arikratt bash plugins/lawyer/tests/test-integration.sh    # live Ärikratt MCP smoke test
```
