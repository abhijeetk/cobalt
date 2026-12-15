# Proposal: reducing token usage of the Cobalt rebase agent

2026-12-15, Abhijeet Kandalkar

## Summary

The AI rebase agent (`cobalt/devinfra/rebase` on `staging`) uses 4-5 million tokens per run. This proposal suggests that most of that cost comes from how prompts are built and how often they are sent, not from the absence of an agent framework. Moving the same design to a framework would likely keep the same cost.

The proposed plan has three steps, each gated on measurement:

1. Make five low-cost changes to the current code and measure tokens on a past autoroll PR.
2. Prototype a headless coding agent (Gemini CLI or Claude Code) for the model layer only, and compare on the same PR.
3. Rewrite the model layer on Google ADK only if step 2 cannot meet the guard and audit needs.

In every step, the deterministic Python orchestrator (phases, build, diagnostic parsing, guards, commit-per-fix, report) would stay as it is.

## Current architecture

The agent is about 7k lines of Python, run by `.github/workflows/ai_rebase_resolver.yaml`. It has two layers.

**Orchestrator (runs on the CI runner).** `run_rebase_pipeline.py` runs four phases in order, each a `BaseResolver` subclass:

1. Conflict resolution (`conflicts.py`)
2. `gclient sync` (`gclient_sync.py`)
3. `gn gen --check` (`gn_gen.py`)
4. `autoninja` build loop (`autoninja.py`), up to 60 iterations

Each phase runs a command, parses diagnostics, asks the model for a patch, applies it through the guards in `repo_guards.py`, and repeats. `fix_commits.py` commits each fix and asks the model to write the commit message.

**Model layer (hosted on Vertex AI Agent Engine).** `reasoning_engine/engine.py` builds every prompt and calls the models: a workhorse model (`gemini-4-neon`) and an expert model (`gemini-4-carbon`). Domain knowledge lives in five skill files under `reasoning_engine/skills/`, about 135 KB in total. Tools are a text protocol: the model writes lines such as `TOOL_READ_FILE: <path> <range>`, at most 3 per reply, and the orchestrator runs them and sends the results back.

## Where the tokens go

Every model call is stateless and rebuilds a large prompt from scratch. Sizes below are estimated at about 4 characters per token.

| Call | Content resent on every call | Approx. prompt size |
| --- | --- | --- |
| Worker, compile mode (`heal_compiler_error`) | Skills `cobalt_rebase` + `compiler_healing` + `cobalt_rebase_patterns` (92 KB) in the system prompt | ~23K tokens before any code |
| Expert (`generate_expert_guidance`) | Same skills, plus session `git diff` (up to 200K chars), raw build log (30K chars), diagnostics (up to 40K chars), trajectory | ~50-90K tokens |
| Worker, conflict mode (`resolve_conflict`) | Skills `cobalt_rebase` + `conflict_resolution` (43 KB) | ~11K tokens before any code |

Five patterns in the orchestrator multiply these prompts:

1. **Expert pre-flight on every iteration.** `base_resolver.py` calls `_expert_preflight` each iteration, not only when stuck. Each pre-flight may take up to 3 rounds (`EXPERT_MAX_ROUNDS`), each resending the full expert prompt.
2. **Investigation rounds use the expert model.** `execute_investigation_tools` calls `resolve_diagnostic(use_expert=True)` on each of up to 12 rounds, resending the skills plus the last 6 tool results.
3. **Text tool protocol.** At most 3 `TOOL_` lines per reply means more round trips, and the protocol rules are repeated in every prompt.
4. **No caching.** The skills are a fixed prefix, the ideal case for Gemini context caching, but it is not used.
5. **One diagnostic per iteration, up to 60 iterations per phase.** Each starts with a fresh prompt.

A rough per-iteration estimate: 2 expert rounds at ~50K, plus ~4 tool rounds at ~25K, plus one worker call at ~25K, comes to about 225K tokens. Twenty iterations is about 4.5M, consistent with the observed 4-5M. A per-call breakdown from `token_usage.py` on a real run would confirm this.

## Step 1: low-cost fixes in the current code

These changes would keep the existing architecture and could each land as a small PR with a token measurement.

| Change | Where | Expected effect |
| --- | --- | --- |
| Call the expert only when stuck (`stuck_count >= 2`), with no pre-flight on every iteration | `base_resolver.py` `_run_resolution_loop` | Removes 1-3 expert calls (~50-90K each) from most iterations |
| Use the workhorse model for investigation rounds | `base_resolver.py` `execute_investigation_tools` | Tool rounds run on the cheaper model; the expert is used only for the patch when stuck |
| Send only the diff of files related to the current diagnostic | `get_working_diff` and its callers | Cuts the up-to-200K-char session diff in expert prompts |
| Split skills into a short index plus a `read_skill(topic)` tool | `engine.py`, `skills/` | System prompt drops from ~23K tokens to a few K; sections load on demand |
| Enable Gemini explicit context caching for the fixed prefix | `engine.py` | Lower cost and latency for whatever prefix remains |

This proposal estimates these changes could remove most of the current cost, but the actual saving should be measured on the same autoroll PR before and after.

## Step 2: headless coding agent prototype

This step would replace only the model layer with an existing coding agent run headless, such as Gemini CLI (`gemini -p`) or Claude Code (`claude -p`). These tools already provide native read, search and edit tools, prompt caching, history compaction and on-demand context loading, which is most of what `engine.py` and the investigation loops build by hand.

Proposed flow for each task:

1. The orchestrator picks one conflict file or one build diagnostic, as it does today.
2. It fills a prompt template (target file, problem, upstream CLs from `format_upstream_log`, previous attempts) and runs the agent once.
3. The agent edits files and ends with one `REBASE_RESULT` JSON line: status (`FIXED`, `NEEDS_HUMAN`, `CANNOT_FIX`), changed files, commit subject and body, upstream CLs. This would also replace the separate `judge_commit` model call.
4. The orchestrator runs its existing checks (`patch_target_rejection`, `exec_script_changes`, edit scope) on `git diff`, reverting anything that fails.
5. It rebuilds, and switches to the expert model only after 2 failed attempts on the same diagnostic.

The agent would not build, change git state, or commit. Skills would stay as files the agent reads section by section when a problem matches, rather than being sent on every call. A draft prompt template, [rebase_agent_prompt.md](rebase_agent_prompt.md), carries over the rules from `repo_guards.py` and `cobalt_rebase.md`.

The prototype would run on one past autoroll conflict PR and compare tokens and outcome against a recorded run of the current agent.

## Step 3: Google ADK rewrite of the model layer, if needed

If the step 2 prototype cannot meet the guard and audit needs, this proposal suggests rewriting the model layer on Google ADK. ADK fits the current stack: the agent already runs on Vertex AI Agent Engine (`REASONING_ENGINE_ID`) with Gemini models, and ADK agents deploy there directly.

Possible mapping from today's code:

- **Tools:** functions in `tools.py` become ADK `FunctionTool`s with native function calling, replacing the `TOOL_` text parsing and the 3-per-reply limit.
- **Guards:** `repo_guards.py` checks run in a `before_tool_callback` on edit and read tools, so the existing guard code is reused as it is.
- **Expert:** the expert becomes a sub-agent wrapped as an `AgentTool`, called by the worker when it is stuck rather than on a fixed schedule.
- **History:** one session per diagnostic replaces the hand-built `investigation_history` strings.
- **Caching:** recent ADK versions appear to offer context cache configuration; this needs checking against current docs.

The orchestrator and its phases, build runner, diagnostic parsing, `exec_script()` stop, commit-per-fix and report would stay unchanged.

## Options compared

| | Step 1: fix current code | Step 2: headless coding agent | Step 3: ADK rewrite | LangGraph or similar |
| --- | --- | --- | --- | --- |
| Effort | Small PRs | Prompt template plus a runner in the orchestrator | Rewrite of `engine.py` and the loops | Rewrite of `engine.py` and the loops |
| Token saving | Likely large, to be measured | Likely largest: caching, compaction and on-demand loading come built in | Depends on design; similar to step 1 plus native tools | Depends on design |
| Guards | Unchanged | Checked on `git diff` after each run, not before each tool call | `before_tool_callback` reuses `repo_guards.py` | Custom node logic |
| Audit trail and change records | Unchanged | Built from the `REBASE_RESULT` line and transcript | ADK events and session state | Custom |
| Fit with Vertex Agent Engine | Unchanged | Runs on the CI runner; the hosted engine is no longer needed | Native | Supported but not native |

LangGraph is listed for completeness. It offers no specific advantage here over ADK, which matches the current Vertex setup.

## Measurement and success criteria

Each step would be compared on the same fixed input: one past autoroll PR with known conflicts and build breaks, plus the human fix that landed for it.

| Metric | Source | Target |
| --- | --- | --- |
| Total tokens per run, by model and action | `token_usage.py` summary | To be set after a baseline breakdown |
| Conflicts resolved and build passing | Pipeline exit status, `*_rebase_summary.md` | No worse than the current agent |
| Fixes matching the human resolution | Diff against the landed human fix | No worse than the current agent |
| Guard rejections and `NEEDS HUMAN` stops | Change records in `change_history.json` | No guard bypassed |
| Wall-clock time per run | Workflow run duration | No worse than the current agent |

The first task would be a baseline: a per-action, per-tier token breakdown of one current run, to confirm where the tokens actually go.

## Risks and open questions

- **Fix quality may drop when the expert is consulted less.** The every-iteration pre-flight may be helping on hard breaks; the step 1 comparison should check resolution quality, not only tokens.
- **Guards in step 2 run after the fact.** A headless agent can write a file the guards forbid; the orchestrator would catch and revert it, but the attempt still costs a run. Agent sandbox or policy settings could reduce this.
- **Hosted engine.** Step 2 would make the Vertex AI Agent Engine deployment unnecessary. Is the hosted engine required for other reasons (credentials, quotas, auditing)?
- **Model choice for step 2.** Gemini CLI keeps the current Gemini models; Claude Code would use Claude on Vertex, which `engine.py` already supports as an expert option.
- **Baseline input.** Which past autoroll PR is the best fixed test case, with a landed human fix to compare against?
- **ADK caching.** Whether ADK's context caching works with Agent Engine deployment needs confirming before step 3 is planned.
