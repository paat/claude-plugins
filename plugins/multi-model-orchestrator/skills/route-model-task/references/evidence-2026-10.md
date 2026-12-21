# Model routing evidence — checked 2026-10-28

This note records candidate-selection evidence, not a measured leaderboard. No controlled
comparison of this plugin's exact model versions, tools and task distribution was performed.
The operational policy is in `task-fit.md`; refresh sources when a model, runner or repeated
local result changes a routing decision, not on every dispatch.

## Primary guidance and its limits

| Source | What it supports | What it does not establish |
|---|---|---|
| [OpenAI model selection](https://developers.openai.com/api/docs/guides/model-selection) | Luna/low for small edits; Sol 6.1/medium for technical work, xhigh for demanding visual systems and conflicting evidence; Astra/medium for broad projects. Compare effort on identical inputs. | A universal OpenAI advantage over other providers, or that every frontend task requires xhigh. |
| [Codex models](https://developers.openai.com/codex/models) and [model discovery](https://learn.chatgpt.com/docs/app-server#list-models-modellist) | Available models, defaults and efforts depend on client/account; max/ultra are exceptional. | API settings, app defaults and wrapper policy being interchangeable. |
| [Claude model selection](https://platform.claude.com/docs/en/about-claude/models/choosing-a-model) and [effort](https://platform.claude.com/docs/en/build-with-claude/effort) | Sonnet 5.5 medium for specified agentic coding, high for harder work; Opus 5.5 starts at medium. Re-evaluate effort when generations change. | Claude being inherently best at architecture, copy or UX; inheriting Opus 5 effort settings without evaluation. |
| [Grok reasoning](https://docs.x.ai/developers/model-capabilities/text/reasoning) | Low for simple calls, medium for analysis, high for difficult reasoning; xhigh available from 4.6. | Equal effort labels meaning equal compute across vendors. The wrapper rejects unsupported efforts rather than accepting upstream downgrades. |
| [Grok 4.7 guide](https://docs.x.ai/developers/grok-4-7) | Coding/agent capability; Fast is the same model with faster serving. | Faster serving implying better reasoning; authorization to add premium Fast to the catalog. |
| [agy effort](https://antigravity.google/docs/cli/commands/effort) and [Argon engineering examples](https://antigravity.google/blog/gemini-4-argon-in-google-antigravity) | Low/medium/high task guidance; vendor debugging, migration and engineering reports support trying Argon for complex code. | Controlled superiority over peers, a visual-design winner, or permission to remove the wrapper's advisory-review restriction. |
| [Meta workload selection](https://dev.meta.ai/docs/models) and [Wonder/Full](https://dev.meta.ai/resources/blog/build-with-muse-wonder) | Spark for economical short workloads; Wonder family/Full for sustained complex coding. Full has distinct subscription access. | Plain Wonder at max being Full; benchmark ranks measured at max transferring to high. Existing Spark/Full pins remain authoritative. |
| [Meta reasoning](https://dev.meta.ai/docs/reasoning) and [Muse Code configuration](https://dev.meta.ai/docs/muse-code/configuration#reasoning-effort) | Effort trades reasoning budget against latency/output budget; CLI and API contributor settings differ. | A CLI alias/default identifying a stable model, or a universal effort optimum. |

## Availability and harness evidence

- Live `agy models` listed Argon low/medium/high and Flash on 2026-10-28; a minimal Argon-low
  request succeeded. This proves access in the checked environment, not coding quality or
  availability for every account. Recheck availability at dispatch; preserve failure handling.
- [Carbon's announcement](https://blog.google/innovation-and-ai/models-and-research/gemini-models/introducing-gemini-4-carbon/)
  describes restricted initial access. It was absent from the checked agy list; no executable
  Carbon route is inferred from the announcement.
- Current agy review receives a diff outside the repository; local review is advisory. Neither
  can become the required executing review by selecting a stronger model or higher effort.
- The local `default` route serves whichever model the endpoint exposes. Record that actual
  identity; historical provider/plugin names do not establish its current task capabilities.

## Calibrating preferences

[SWE-bench](https://www.swebench.com/) separates model-only comparisons using a fixed agent from
full agent submissions. [Terminal-Bench 2.1](https://www.tbench.ai/news/terminal-bench-2-1)
documents task/test corrections that change results. The primary preprint
[Harness Effects](https://arxiv.org/abs/2609.32459) studies model/task-dependent harness effects;
it does not benchmark this plugin's exact hosted-model catalog. These sources justify
controlling harness and benchmark version, not copying their rankings into this router.

The [xAI effort-evaluation example](https://docs.x.ai/cookbook/examples/reasoning-effort-evals)
shows why more reasoning need not improve a short classification workload. Its small sample
does not rank coding models. For local calibration, reuse the existing task ledger: freeze
inputs, repository state, tools and acceptance tests; compare repeated completion and total
time/cost including repairs, then vary effort on the same model. Unknown cost stays unknown.
Keep provider/infra failures separate. Change a default when public evidence makes it more likely
better than worse (see the 2026-11-20 block); contradicting local records override it. No new training service, mandatory benchmark run or extra telemetry is
required by this policy.

## Public evidence behind the 2026-11-20 pool table (as of 2026-11-20)

Public shortlisting sources applied under the owner's rule (2026-11-20): act when a change is more
likely better than worse; local outcome and leg-check records override when they contradict it.
Bug Hunt Bench is one bug-finding task, not a coding-quality ranking; it counts here only where a
second source agrees or the margin is clear.

- [Bug Hunt Bench](https://github.com/phuryn/bug-hunt-bench) `results/runs.csv` (fixes out of 105,
  same harness per vendor): GPT-6.2 Sol medium 45.7, high 49.7 vs GPT-6.1 Sol medium 28-29, high
  36.5-38; GPT-6.2 Astra high 59.6 vs GPT-6 Astra high 35; GPT-6.1 Terra medium 7.3, high 9.7;
  GPT-6 Sol medium 14; Sonnet 5 high 9 vs Sonnet 5.5 medium 18-23; Gemini 4 Hydrogen medium 24.7
  at about one fifth of Sonnet 5.5 medium's list cost, Gemini 3.8 Flash high 18-20; Muse Spark 1.3
  medium 9-13; Mistral Large 4 high 15.
- Terminal-Bench 4.x leaderboard (max-effort rows): Sonnet 5 12.4% vs Sonnet 5.5 61.8%; GPT-6 Sol
  49.4% vs GPT-6.1 Sol 58.2%; GPT-5.6 Terra 21.5%; Muse Spark 1.3 (xhigh) 14.6%.
- Terra: OpenAI's models page positions GPT-6.1 Terra for "visual reasoning, precise computer use,
  and clear, natural writing", not coding; openai/codex#61538 and #60133 report it ending coding
  turns early.
- Hydrogen: Google's Antigravity models page positions it for "fast, everyday coding and
  maintenance tasks".

Result: 6.2 Sol/Astra lead the Codex rows with 6.1 Sol and 6 Astra behind them as fallbacks;
`gpt-6-sol`, both Sonnet 5 rows and both Terra rows left the pool (still pinnable); Hydrogen
`medium` enters T2 ahead of Flash `high`; Muse Spark moves to the end of T2 before Vibe.

## Gemini 4 Neon enters T3 (as of 2026-11-22)

- Google's [launch post](https://blog.google/innovation-and-ai/models-and-research/gemini-models/introducing-gemini-4-neon/)
  (2026-11-18): Neon sits between Carbon ("hardest, long-horizon projects") and Hydrogen ("fast
  everyday execution"), "handles multi-file debugging and refactoring across repositories", four
  thinking levels with `high` the default, and "a 32% lower cost per task than Carbon". Reported
  scores: Terminal-Bench 4.1 65.2%, Artificial Analysis Coding Agent Index 58.6 (first), SWE-sweep
  12.8% on mini-SWE and 39.0% inside Antigravity. The post publishes no Neon-vs-Argon or
  Neon-vs-Hydrogen number, and its comparison tables are images that were not read.
- The [Antigravity post](https://antigravity.google/blog/gemini-4-neon-in-google-antigravity/)
  (2026-11-18): paid Pro and Ultra plans get Neon in the CLI; it states no rate limit or quota pool.
- Live `agy models` on 2026-11-22 listed `gemini-4-neon-low`/`medium`/`high`/`xhigh`; a minimal
  Neon-low request succeeded. `agy /usage` returned only the Gemini and Claude/GPT pools that day.

Result: Neon `high` enters T3 ahead of Argon, as the newer model Google positions above Hydrogen
for complex coding. This is vendor positioning, not a measured ranking; local records override it.
Argon, Hydrogen and Carbon keep their relative order. No T2 or T4 row: Hydrogen stays the T2
Gemini worker and agy has no T4 route.

## GPT-6.3 Astra leads Astra rows (as of 2026-12-12)

- OpenAI released **GPT-6.3 Astra** (`gpt-6.3-astra`) on 2026-12-11 at the same API token pricing as GPT-6.2 Astra ($8 input / $0.40 cached / $40 output per M <=272K) with 3x ChatGPT/Codex usage limits, native audio/video, and `persistent` reasoning mode. Reported scores: Terminal-Bench 4.1 67.3%, Terminal-Bench-Science 0.1 78.9% (max) / up to 83% (persistent), Artificial Analysis Intelligence Index v5.0.2 64.0.
- [Bug Hunt Bench](https://github.com/phuryn/bug-hunt-bench) `results/runs.csv` (fixes out of 105, Codex CLI `0.177.1` vs `0.166.0`): `gpt-6.3-astra` matches or exceeds `gpt-6.2-astra` across all five standard efforts while running faster — low 50.3 (17.2m) vs 46.3 (17.7m), medium 52.0 (21.0m) vs 50.3 (30.2m), high 59.7 (39.0m) vs 59.6 (48.5m), xhigh 63.3 (45.5m) vs 60.2 (84.0m), max 64.7 (54.3m) vs 62.7 (121.7m).
- Live Codex CLI `0.177.3` `models_cache.json` (checked 2026-12-12) lists `gpt-6.3-astra` at `priority: 1`, `default_reasoning_level: medium`, `context_window: 272000`, `supported_reasoning_levels: low, medium, high, xhigh, max, ultra, persistent`. Minimal `codex exec -m gpt-6.3-astra` probes succeeded at both `low` and `persistent`. `gpt-6.2-astra` (`priority: 3`) and `gpt-6-astra` (`priority: 7`) remain listed without `persistent`.

Result: `gpt-6.3-astra` leads Codex T3 (`high`) and T4 (`xhigh`) in `pool-tiers.tsv`, `gpt-6.2-astra` moves to the T3/T4 fallback slots, and `gpt-6-astra` moves out of the pool into `model-catalog.tsv` (`compat`, directly pinnable while still listed). `run-codex.sh` adds `persistent` guarded to `gpt-6.3-astra` only.

## Muse Ember 1.1 replaces Muse Spark 1.3 (as of 2026-12-12)

- Meta released **Muse Ember 1.1** (`muse-ember-1.1`) on 2026-12-08 (1M context / 128K output in CLI catalog; API list pricing $0.07 input / $0.002 cached / $0.35 output per M tokens, no long-context surcharge).
- Terminal-Bench 4.1 (`4-1-0`, Muse Code harness, `xhigh`, 330 trials): `Muse Ember 1.1` 47.27% ± 3.6% (#28, $33.55) vs `Muse Spark 1.3` 14.85% ± 3.0% (#59), `Muse Ember 1.0` 30.61% (#45), `Grok 4.7` 38.79% (#37), and plain `Muse Wonder 1.0` 46.97% ± 3.8% (#29, $2,452).
- [Bug Hunt Bench](https://github.com/phuryn/bug-hunt-bench) `results/runs.csv` (fixes out of 105, Muse Code 1.4.28 / Meta API, 2026-12-09): Ember 1.1 beats Spark 1.3 at every effort while running ~2x faster and ~30x cheaper — `minimal` 22.0 (n=3, 18.2m, $0.16), `low` 23.3 (n=3, 18.1m, $0.24) vs Spark 9.7 (36.4m, $5.61) and `gpt-6-luna` `low` 4.7, `medium` 26.3 (n=3, 27.6m, $0.31) vs Spark 13.0 (58.3m, $9.24), `high` 34.2 (n=5, 37.4m, $0.42) vs Spark 18.7 (75.7m, $12.93), `xhigh` 34.0 / `max` 34.8. `Muse Wonder Full 1.0` remains ahead at the top end (`xhigh` 41.5, `max` 42.0).
- LMArena (2026-12-10): Agent overall Wonder Full #16 (0.098) > Ember 1.1 #27 (0.025) > Spark 1.3 #30 (0.012); Webdev-HTML Ember 1.1 #17 (1701) vs Spark 1.3 #28 (1649).
- Live `Muse Code 1.4.28` (`muse exec --list-models` and `~/.local/share/muse/model-catalog/`, checked 2026-12-12) lists `muse-ember-1.1` with efforts `minimal..max` and `measured_tuning_cell: true`; minimal `muse exec --model muse-ember-1.1 --reasoning-effort low` probe succeeded.

Result: `muse-ember-1.1` enters T1 (`low`, ahead of `gpt-6-luna`), replaces `muse-spark-1.3` in T2 (`medium`, ahead of prior-generation `gpt-6.1-sol` and `vibe`), and becomes the default in `run-muse.sh` and `run-muse-review.sh`; `muse-wonder-full-1.0` stays in T3/T4; `muse-spark-1.3` remains directly pinnable via `muse-*`.

## Gemini 4 Neon vs Hydrogen live comparison (as of 2026-12-13)

Environment: `agy 1.5.30`, tested 2026-12-13 on an isolated seeded-bug bash/python diff (`cleanup.sh`, `runner.py`; 2 seeded defects + 1 benign refactor) and an isolated multi-file Python implementation task (`parser.py`, `validator.py`, `cli.py`, 2 failing `unittest` cases). `gemini-4-argon` was retired on 2026-12-01 (#782), making `gemini-4-hydrogen` Neon's T3 Gemini peer.

`tribunal-review/scripts/run-gemini-review.sh` (`TRIBUNAL_BASE_REF=HEAD~1`):

- `gemini-4-neon-high`: `rc=0`, `47.09s`, `verdict=BLOCK`, `files_examined=["cleanup.sh","runner.py"]`, `2` findings (`critical` unguarded/unquoted `rm -rf $target/*`, `high` swallowed `TimeoutExpired` returning `0`), `0` false positives.
- `gemini-4-hydrogen-high`: `rc=0`, `21.89s`, `verdict=BLOCK`, `files_examined=["cleanup.sh","runner.py"]`, `2` findings (both seeded defects), `0` false positives.

`multi-model-orchestrator/scripts/run-agy.sh --mode review --effort high --base HEAD~1`:

- Before the review tool-deny fix: both `gemini-4-neon` (`5.72s`) and `gemini-4-hydrogen` (`4.86s`) failed with `rc=5` (`denied_actions: Bash`, empty response) because `agy` attempted `run_command` (`ls -la`) in `request-review` mode.
- With the inline-diff instruction and `--settings` tool-deny policy (`agy 1.5.30`, `high`): `gemini-4-neon-high` succeeded in `40.41s` (`NEEDS_WORK`, caught both seeded defects plus symlink traversal and skipped dotfiles); `gemini-4-hydrogen-high` succeeded in `28.16s` (`NEEDS_WORK`, caught both seeded defects plus skipped dotfiles).
- Verified post-fix `run-agy.sh --mode review --effort high --base HEAD~1` live run on `acf0f80c`: `gemini-4-neon` `43.00s` `rc=0` `NEEDS_WORK`; `gemini-4-hydrogen` `17.93s` `rc=0` `NEEDS_WORK`.

`multi-model-orchestrator/scripts/run-agy.sh --mode implement --effort high`:

- `gemini-4-neon`: `rc=0`, `22.52s`, `3 files changed (+5/-2)`, `unittest` `2/2 OK` (`test_app.py` untouched).
- `gemini-4-hydrogen`: `rc=0`, `17.92s`, `3 files changed (+5/-2)`, `unittest` `2/2 OK` (`test_app.py` untouched); produced a byte-for-byte identical diff to Neon.

Routing conclusion: on these bounded fixtures on `agy 1.5.30`, once `run-agy.sh --mode review` denies file/shell tools, both models succeeded, matched on seeded-defect recall (with Neon also flagging symlink traversal in the direct-settings probe), and produced identical implementation diffs while `gemini-4-hydrogen` ran ~1.3x–2.4x faster; keep `pool-tiers.tsv` T3 `gemini-4-neon` ahead of `gemini-4-hydrogen` pending broader cross-module T3 data.

## Gemini Helium succeeds Gemini 4 Hydrogen (as of 2026-12-18)

- Google released **Gemini Helium** (`gemini-helium`) on 2026-12-18 as the direct successor to Gemini 4 Hydrogen at the same list pricing ($1.50 input / $7.50 output / $0.075 cached read per M tokens on OpenRouter; 1M context).
- Public evidence: Artificial Analysis Intelligence Index v5.1 ~55 at `xhigh` vs Hydrogen ~50; SWE-sweep 9.1% (mini-SWE) and 18.9% (Antigravity CLI parallel subagents) vs Hydrogen 5.3% / 13.5%; Terminal-Bench 4.1 60.0% vs Hydrogen 59.7%; Google reports >40% fewer output tokens, 50% fewer unrequested actions, 54% fewer repeated file reads, and 40% fewer reverts/cancellations than Hydrogen. `gemini-4-neon` stays Google's heavier T3 model (Terminal-Bench 4.1 65.2%, SWE-sweep 12.8% / 39.0%, $3/$15).
- Live `agy 1.6.0` (`agy models`, checked 2026-12-18) lists `gemini-helium-low`, `gemini-helium-medium`, `gemini-helium-high`, and `gemini-helium-xhigh` alongside `gemini-4-neon-*`, `gemini-4-hydrogen-*`, and `gemini-4-carbon-*`; a minimal `agy --model gemini-helium-low` probe succeeded in 1.1s (`status: SUCCESS`).

Result: `gemini-helium` replaces `gemini-4-hydrogen` as the `run-agy.sh` default, T2 `medium` worker, and T1/T2 Gemini tribunal leg (`gemini-helium-low`/`medium`), and enters T3 `high` behind `gemini-4-neon`; `gemini-4-hydrogen` moves behind `gemini-helium` as prior-generation fallback in T2 and T3.

## Mistral 5 Flash and Nano lead Mistral Vibe rows (as of 2026-12-18)

- Mistral AI released preview open-weight MoE **Mistral 5 Flash** (`mistral-5-0-flash` / `mistral-5-flash`, 422B total / 24B active) and **Mistral 5 Nano** (`mistral-5-0-nano` / `mistral-5-nano`, 95B total / 6.7B active) on 2026-12-17 with 1M context and text+image support. OpenRouter lists `mistralai/mistral-5-flash` at $0.084/$0.24 ($0.01 cached) and `mistralai/mistral-5-nano` at $0.042/$0.12 ($0.005 cached) vs `mistralai/mistral-large-4-0` $0.70/$2.10 (Mistral API list pricing $0.21/$0.60 Flash, $0.105/$0.30 Nano).
- Public evidence (Artificial Analysis, 2026-12-17/18): Artificial Analysis Intelligence Index ~40.4 (Flash) and ~36 (Nano) vs ~26 (Large 4); Terminal-Bench 4.1 ~44.4% (~47% Vibe) for Flash and ~32.8% for Nano vs 27.88% (Terminal-Bench 4.0) for Large 4.
- Live Mistral Vibe model catalog (`https://api.mistral.ai/v1/model-catalog?surface=vibe-code`, checked 2026-12-18) lists `mistral-5-0-flash` (aliases `mistral-5-flash`, `mistral-flash-5-0`) and `mistral-5-0-nano` (aliases `mistral-5-nano`, `mistral-nano-5-0`), both with `parameters.reasoning: ["low", "high", "max"]` (no `medium`, `off`, or `xhigh`). `mistral-large-4-0` (alias `mistral-large-4`, `reasoning: ["low", "medium", "high"]`) remains `vibe` 3.2.7's built-in `DEFAULT_ACTIVE_MODEL_CONFIG` when `active_model` is unset.

Result: `mistral-5-nano` (`low`) enters T1 at the end behind `gpt-5.6-luna`; `mistral-5-flash` (`high`, since Mistral 5 has no `medium`) leads Vibe in T2/T3 ahead of `mistral-large-4` fallback and becomes the `tribunal-review` Vibe default (`low` at T1, `high` at T2–T4). `run-vibe.sh` and `run-vibe-review.sh` reject unsupported Mistral 5 efforts (`medium` in both; `off`/`xhigh` in `run-vibe.sh`). All Vibe rows remain gated by `~/.vibe/config.toml` zero-spend verification.

## Claude Opus 5.6 and Sonnet 5.6 lead Claude rows (as of 2026-12-21)

- Anthropic released **Claude Opus 5.6** (`claude-opus-5-6`, $4/$20 per MTok, 1M context, 128K max output) and **Claude Sonnet 5.6** (`claude-sonnet-5-6`, $2/$10 per MTok, 1M context, 128K max output) on 2026-12-21 at the same API token pricing as 5.5, with adaptive effort (`low`, `medium`, `high`, `xhigh`, `max`) — [release announcement](https://www.anthropic.com/claude-opus-5-6-and-sonnet-5-6), [models overview](https://platform.claude.com/docs/en/models/overview).
- Reported coding benchmarks: FrontierCode 2.0 ~57.6% (Opus 5.6) and ~52.1% (Sonnet 5.6, ahead of Opus 5.5 at 47.3%); Terminal-Bench 4.1 ~73.0% (Opus 5.6).
- Live `claude 2.1.353` probes (checked 2026-12-21) succeeded (`is_error: false`) with matching `modelUsage` for `claude-opus-5-6` (`high` and `xhigh`) and `claude-sonnet-5-6` (`medium`). Bare aliases `opus` and `sonnet` still resolved to `claude-opus-5-5` and `claude-sonnet-5-5`, and explicit 5.6 calls emit `[claude-code:unrecognized_model]` on stderr while succeeding cleanly.
- Live `agy 1.6.1` (`agy models`, checked 2026-12-21) still lists only `claude-opus-5-5-{low,medium,high}` and `claude-sonnet-5-5-{low,medium,high}` (no 5.6 entries yet).

Result: `claude-sonnet-5-6` leads Claude T2 (`claude`, `claude-api`) and tribunal T1/T2; `claude-opus-5-6` leads Claude T3 (`claude`, `claude-api`), T4 (`claude` only — T4 excludes `claude-api`), tribunal T3/T4, and the `run-claude.sh` / `run-opus.sh` default and `MMO_OPUS_MODEL=opus` mapping. `claude-opus-5-5` and `claude-sonnet-5-5` move to `model-catalog.tsv` (`compat`, directly pinnable). `agy` overflow rows remain on `claude-sonnet-5-5` (T2) and `claude-opus-5-5` (T3) until `agy models` lists 5.6.
