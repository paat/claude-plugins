# Strict model and effort router

Use only this catalog. Names stay within the requested generations; the Haiku alias deliberately
tracks the latest Haiku 5.5 release instead of pinning an earlier dated snapshot.

| Provider | Model | Start here for | Supported effort in this plugin |
|---|---|---|---|
| Claude Code | `claude-haiku-5-5` | Fast, high-volume triage, file maps, simple checks | `n/a`; plugin policy runs Haiku without `--effort` |
| Claude Code | `claude-haiku-4-5` | Prior-generation Haiku compatibility route | `n/a` |
| Claude Code | `claude-sonnet-5-6` | Current Sonnet: ordinary coding, tool use, browser/visual work, cost-aware agents | `low`–`max` |
| Claude Code | `claude-sonnet-5-5` | Prior-generation Sonnet compatibility route | `low`–`max` |
| Claude Code | `claude-sonnet-5` | Directly pinnable only; not in the pool (weak public evidence) | `low`–`max` |
| Claude Code | `claude-opus-5-6` | Current Opus: complex agentic coding, hard review, large refactors, vision-heavy work | `low`–`max` |
| Claude Code | `claude-opus-5-5` | Prior-generation Opus compatibility route | `low`–`max` |
| Claude Code | `claude-opus-5` | Prior-generation Opus compatibility route | `low`–`max` |
| Claude Code | `claude-fable-5-2` | Current Fable: highest-capability, long-running or unusually hard coding and knowledge work | `low`–`max` |
| Claude Code | `claude-fable-5-1` | Prior-generation Fable compatibility route | `low`–`max` |
| Claude Code | `claude-fable-5` | Prior-generation Fable compatibility route | `low`–`max` |
| Codex | `gpt-6-luna` | Fast mechanical edits, extraction, classification, narrow checks | `low`–`max` |
| Codex | `gpt-6.2-sol` | Current Sol: balanced everyday implementation and bounded investigation. Added 2026-11-18; the first Sol row in `pool-tiers.tsv` (public evidence, 2026-11-20) | `low`–`max` |
| Codex | `gpt-6.1-sol` | Prior-generation Sol; fallback behind `gpt-6.2-sol` in `pool-tiers.tsv` | `low`–`max` |
| Codex | `gpt-6-sol` | Directly pinnable only (runner accepts it); not in the pool | `low`–`max` |
| Codex | `gpt-6.3-astra` | Hard technical implementation, debugging, adversarial review, security. Released 2026-12-11; first Astra row in `pool-tiers.tsv` (public evidence, 2026-12-12) | `low`–`max`; `ultra` and `persistent` only as below |
| Codex | `gpt-6.2-astra` | Prior-generation Astra; fallback behind `gpt-6.3-astra` in `pool-tiers.tsv` | `low`–`max`; `ultra` only as below |
| Codex | `gpt-6-astra` | Older Astra compatibility route; directly pinnable only, not in the pool | `low`–`max`; `ultra` only as below |
| Codex | `gpt-5.6-luna` | Prior-generation Luna; T1 fallback in `pool-tiers.tsv` | `low`–`max` |
| Codex | `gpt-6.1-terra`, `gpt-5.6-terra` | Directly pinnable only (runner accepts them); not in the pool: weak coding evidence, see `evidence-2026-10.md` | `low`–`max` |
| Grok Build | `grok-4.7` | Default Grok route: fast bounded agentic implementation, independent reproduction, extra review lens | `low`, `medium`, `high`, `xhigh` |
| Grok Build | `grok-4.6` | Prior-generation Grok compatibility route | `low`, `medium`, `high`, `xhigh` |
| Grok Build | `grok-4.5` | Older Grok compatibility route | `low`, `medium`, `high` |
| Muse Code | `muse-ember-1.1` | Default for bounded implementation, reproduction, web research, and review. T1 worker at `low`, T2 worker at `medium`; released 2026-12-08, replaced `muse-spark-1.3` on 2026-12-12 | `minimal`–`max` |
| Muse Code | `muse-wonder-full-1.0` | Complex-coding pin. T3 worker at `high`. Plain `muse-wonder-1.0` is not routed | `minimal`–`max` |
| Muse Code | `muse-spark-1.3` | Prior-generation Muse; directly pinnable only (runner accepts `muse-*`), not in the pool | `minimal`–`max` |
| Muse Code | `default` | Explicit opt-in: passes no `--model`; the installed CLI selects its model | `minimal`–`max` |
| Local Qwen | `default` | Runs whatever model the local endpoint serves (a pinned id must be served). Free bounded mechanical edits with a named test, and a cheap second review lens — only when the local endpoint answers | `n/a` (the wrapper pins `medium`) |
| agy (Antigravity) | `gemini-4-neon` | First Gemini T3 candidate: Google places it between Carbon and Hydrogen for multi-file debugging and refactoring (released 2026-11-18; source `agy models` 2026-11-22, which also lists `xhigh`; the wrapper passes `low`–`high`). Review remains advisory | `low`, `medium`, `high` |
| agy (Antigravity) | `gemini-helium` | Default agy model (released 2026-12-18 as successor to `gemini-4-hydrogen`; source `agy models` 2026-12-18, which also lists `xhigh`; the wrapper passes `low`–`high`). T2 `medium` worker, and T3 `high` behind Neon; review remains advisory | `low`, `medium`, `high` |
| agy (Antigravity) | `gemini-4-hydrogen` | Prior-generation agy worker (superseded by `gemini-helium` on 2026-12-18); T2 `medium` and T3 `high` fallback behind Helium; review remains advisory | `low`, `medium`, `high` |
| agy (Antigravity) | `gemini-4-carbon` | Available T3 candidate behind Hydrogen, not preferred. Gemini flagship, orchestrator-eligible (owner 2026-11-18 flagship rule), not the default agy model (owner correction 2026-11-19), source `agy models` 2026-11-20 (`gemini-4-carbon-low`/`medium`/`high`; no xhigh). Review remains advisory | `low`, `medium`, `high` |
| agy (Antigravity) | `claude-sonnet-5-5` | Prior-generation (`5-5`) overflow when the Claude plan window is spent; small pool; advisory in review | `low`, `medium`, `high` |
| agy (Antigravity) | `claude-opus-5-5` | Prior-generation (`5-5`) overflow when the Claude plan window is spent; small pool; eligible in review (paat/ai-overlord#474, 2026-11-18) | `low`, `medium`, `high` |
| Mistral Vibe | `mistral-5-flash` | Worker-only, lowest preference: T2 `high`, T3 `high` (no `medium` level; live vibe catalog 2026-12-18; preview released 2026-12-17). Zero-spend gate and billing rules below apply. Not an orchestrator; `default` omits `--model` unless `active_model` resolved via catalog cache. Review is advisory | `default`, `low`, `high`, `max` |
| Mistral Vibe | `mistral-5-nano` | Worker-only, lowest preference in T1 (`low`; live vibe catalog 2026-12-18; preview released 2026-12-17). Compact cost/latency-sensitive MoE; same zero-spend gate. Review is advisory | `default`, `low`, `high`, `max` |
| Mistral Vibe | `mistral-large-4` | Prior-generation Vibe fallback behind `mistral-5-flash`: T2 `medium`, T3 `high`. Added 2026-11-19; alias in the `vibe` 3.1.3 catalog (paat/ai-overlord#474). Vibe rows run only with a zero-priced model in `~/.vibe/config.toml`; otherwise `run-vibe.sh` exits 77 before launch. `--max-price 0` is only a backstop (vibe 3.1.4 admits the first priced call). Prices may be set to 0 only when the account behind the key cannot be billed at all (free, or a plan with pay-as-you-go overage turned off), never for a pay-as-you-go key or a plan with pay-as-you-go overage enabled (because vibe meters spend from local prices, zeroing them prevents `--max-price 0` from stopping overage). Not an orchestrator; `default` omits `--model` unless `active_model` resolved via catalog cache. Review is advisory | `default`, `low`, `medium`, `high` (`default` passes no `--thinking`) |

Use `task-fit.md` to select model and effort from the task's acceptance criteria. A newer
flagship does not retire cheaper tiers. Explicit model requests still take precedence.
Only catalogued models are allowed; unavailable models do not authorize an unlisted fallback.

## Complexity tiers

Complexity picks the tier. `scripts/pool-tiers.tsv` lists each tier's workers in order, and
`scripts/pool.sh pick|run --tier <T>` drops the ones that cannot take the task now (not allowed,
CLI not installed, an advisory engine on a review, or a plan window near its limit) and tries the
rest in order. T1 and T2 fall back to the higher tiers' workers; T3 and T4 never fall to a weaker
tier — park until the reset `pool.sh` prints. `--prefer` accepts a provider or exact model,
within each tier; it does not bypass any filter. Direct model/effort pins still require
restriction, availability and usage checks.

| Task evidence | Tier | Pool flags |
|---|---|---|
| Exact rename, fixture, file map, focused check | T1 | |
| Well-specified everyday change with known tests | T2 | |
| Bounded independent implementation or reproduction | T2 | `--prefer grok` or `--prefer muse` |
| Cross-module backend/data/API work or hard root cause | T3 | |
| Large refactor, long tool loop, complex system design | T3 | task-fit model preference |
| Ambiguous product intent, UX, copy, or visual replication | T3 | task-fit model preference; require actual visual/browser tools |
| Security, payments, destructive migration, subtle concurrency | T4 | review: T4 `--mode review --deny <worker provider>` |
| Technical adversarial review | the item's tier, at least T2 | `--mode review --deny <worker provider>` |
| Mechanical verification after a model-authored change | T1 | run the deterministic check directly when no judgment is needed |
| Days-long or unusually hard work where marginal capability matters | outside the pool | pin Fable 5.2 `high` or `xhigh` |

Pass the item's tier to its close-out tribunal as `TRIBUNAL_RISK=<T>`; it sets reviewer effort.

Task evidence outranks the table. A clear, localized payment copy edit stays T1 or T2 because the
change is local; a subtle idempotency change is T4. Escalate a tier after a failed gate with new
evidence, not because the product matters.

## Effort meanings

- `low`: localized, explicit, reversible, and gated by a deterministic check.
- `medium`: several known files or ordinary agentic work with clear contracts.
- `high`: real ambiguity, cross-module reasoning, hard debugging, visual judgment, or broad review.
- `xhigh`: long-horizon or high-impact correctness with competing explanations to reconcile.
- `max`: exceptional quality-first work after a representative `xhigh` run leaves a measurable gap.
- `ultra`: GPT-6 Astra CLI orchestration with internal subagents. Use only when explicit or when a
  bounded, high-impact task has genuinely independent workstreams. Cap fan-out, name one gate, and
  prohibit recursive review/fix loops.
- `persistent`: `gpt-6.3-astra` long-running autonomous mode (Codex CLI 0.177.3 `models_cache.json`, 2026-12-12). Use only when explicit or for bounded multi-stage work with automated verification checks and a deliberate timeout; consumes substantially more tokens than fixed efforts.
- `n/a`: the selected model does not support the provider's current effort parameter. Do not pass
  an effort flag.

Grok 4.7 and Grok 4.6 accept `low`, `medium`, `high`, and `xhigh`. Grok 4.5 does not accept
`xhigh`, `max`, or `ultra`. Claude models do not accept `ultra` or `persistent`. Never map an unsupported effort
silently; select a supported level or return an incompatibility.

## Restrictions and fallbacks

- `Codex only`: choose Luna, Sol, or Astra by task complexity; Astra Ultra is not the default.
- `Claude only`: choose Haiku 5.5, Sonnet 5.6, Opus 5.6, or Fable 5.2; use `n/a` for Haiku.
- `Grok only`: use Grok 4.7 by default (or Grok 4.6 or Grok 4.5 when explicitly pinned) and scale
  only across that model's supported efforts.
- `Muse only`: use `muse-ember-1.1` for ordinary bounded work and pin `muse-wonder-full-1.0` for complex coding; `default` passes no `--model`. Scale across `minimal`–`max`.
- `No Claude`: route between GPT-6, Grok 4.7, and Muse; any independence check must use
  another of them.
- A pinned allowed model wins over defaults. A pinned unsupported effort produces a blocker unless
  the user also authorized automatic effort adjustment.
- `Vibe only` or `Mistral only`: `pool.sh --allow vibe` (`mistral-5-nano` T1 `low`, `mistral-5-flash` T2/T3 `high`, `mistral-large-4` fallback T2 `medium`/T3 `high`; worker only).
  Vibe rows run only with a zero-priced model in `~/.vibe/config.toml`. Prices may be set to 0 only when the account behind the key cannot be billed at all (free, or a plan with pay-as-you-go overage turned off), never for a pay-as-you-go key or a plan with pay-as-you-go overage enabled (because vibe meters spend from local prices, zeroing them prevents `--max-price 0` from stopping overage). A direct pin calls `scripts/run-vibe.sh`. Any independence check must use another provider.
- Local Qwen (`qwen`) and agy are providers like any other: an allow/deny list that excludes them
  removes them from the pool, and a provider-only restriction (`Codex only`, `Claude only`,
  `Grok only`, `Muse only`) excludes them too. Pass restrictions to `pool.sh` as `--allow`/`--deny` lists of
  providers or models. `--deny claude` also removes agy's `claude-*` rows; `--allow claude` admits
  them only if `agy` or the model is listed too.

## Availability

Every runner exits `75` when its worker cannot take the task now: a transient provider error or
plan limit, or — for `scripts/run-qwen-local.sh` — the one GPU slot busy, the server down, a
pinned model not served (or several served and none pinned), or no wrapper. Local Qwen is never queued. `pool.sh run` moves to the next
worker on `75`, `77`, or `127` (a provider/model that already exited `75` is not retried later in the run); if that leg changed the repository it exits `55` instead (salvage
or reset first). Its own `75` means nobody in the tier chain was available. Local Qwen,
agy, and Vibe reviews remain advisory except agy `claude-opus-5-5` (paat/ai-overlord#474, 2026-11-18). Local implementation stays bounded and mechanical; agy
Helium is the default agy model and a T2 `medium` worker (with Hydrogen as fallback); Neon, Helium, Hydrogen, and Carbon (behind Hydrogen, not preferred) are T3 implementation candidates, in that order. agy `claude-sonnet-5-5` (T2) and `claude-opus-5-5` (T3) overflow rows stay on `5-5` while `agy models` still serves `5-5` (checked 2026-12-21), following the Claude plan/API rows: a tight usage window enables API overflow;
a plan leg returning `75` with `failure=limit` enables matching API overflow; transient
failures fall through to agy. `agy -p=/usage` on agy 1.5.26 (2026-12-08) reports two quota groups, "Gemini Models" (`gemini-5h`, `gemini-weekly`) and "Claude and GPT models" (`3p-5h`, `3p-weekly`), and no Argon bucket. `usage.sh` binds the Gemini group to every agy `gemini-*` row (Helium, Neon, Hydrogen, Carbon) and the Claude/GPT group to agy `claude-*` rows; binding every Gemini row follows from the group label, since `/usage` does not list members. None of agy's routes is
a T4 route. For reviewer independence an `agy/claude-*` worker counts as Claude: its reviewer must
be another vendor.

For `claude-api` eligibility, authentication, identity, and credit policy, see [README routing policy](../../../README.md#routing-policy).

## Evidence basis

Task/effort recommendations and transport limits are in `task-fit.md`. The dated primary
sources, availability checks and calibration caveats are in `evidence-2026-10.md` (checked
2026-10-28). Act on public evidence when a change is more likely better than worse: two independent sources
agreeing, or one harness-and-effort-matched benchmark with a clear margin. Local outcome and
leg-check records override it when they exist and contradict it. Cite the evidence. Do not compare different harnesses or assume an upstream default is plugin policy.
