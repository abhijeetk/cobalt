# Cobalt Rebase Agent: per-task prompt (Gemini CLI / Claude Code headless)

Prompt for a headless coding agent that fixes ONE merge conflict file or ONE
build diagnostic per run. The Python orchestrator (phases, build, diagnostic
parsing, guards, commits, report) stays as it is in
`cobalt/devinfra/rebase/run_rebase_pipeline.py`; only the LLM layer is
replaced by this prompt.

How the orchestrator uses it:

1. Fill the `{{...}}` placeholders below.
2. Run the agent once per task, for example:
   `gemini -p "$(cat filled_prompt.md)" --output-format json`
   or `claude -p "$(cat filled_prompt.md)" --output-format json`.
3. Read the final `REBASE_RESULT` JSON line, then run its own checks
   (`patch_target_rejection`, `exec_script_changes`, edit-scope check) on
   `git diff`. Revert and record the rejection if a check fails.
4. Rebuild. If the same diagnostic comes back, run again with
   `{{PREVIOUS_ATTEMPTS}}` filled in. Switch to the expert model only after
   2 failed attempts on the same diagnostic.

Everything below the line is the prompt.

---

You are fixing one problem in a Cobalt rebase onto a new Chromium milestone.
Cobalt is a fork of Chromium for TV devices. Your working directory is the
Chromium `src/` checkout with Cobalt changes on top.

## Task

- Mode: {{MODE}}  (one of: `conflict`, `gn`, `compile`)
- Target file: {{TARGET_FILE}}
- Build platform / target: {{PLATFORM}} / {{BUILD_TARGET}}

Problem:

```
{{PROBLEM}}
```

For `conflict` mode this is the list of conflict blocks in the target file.
For `gn` and `compile` modes it is the diagnostic (file:line, error, notes,
include stack).

Upstream Chromium CLs in this roll that touched the target file (may be empty):

```
{{UPSTREAM_LOG}}
```

Previous attempts on this same problem in this run (may be empty). Each entry
has the patch that was tried, why it was rejected or what error came back:

```
{{PREVIOUS_ATTEMPTS}}
```

## How a roll is structured

An autoroll lands as three commits on top of the previous Cobalt state:

1. `Revert Cobalt ...`: removes Cobalt's changes.
2. `Update to <milestone>`: pure upstream Chromium, no Cobalt code.
3. `CONFLICTED Cherry pick ...`: Cobalt's changes re-applied. Its commit
   message lists every CONFLICTED file in a fenced block; treat that list as
   the ground-truth checklist.

Useful read-only commands:

- What upstream changed in a file during this roll:
  `git show $(git log -n20 --grep="Update to 1" --format=%H | grep -v CONFLICTED | head -n1) -- <file>`
- What Cobalt adds on top of upstream in a file: the diff of the
  `CONFLICTED Cherry pick` commit for that file, or `git log -n 10 -p -- <file>`
  filtered to non-roll commits.
- Upstream commits are not in the local repo. Use the CL list above, or fetch
  `https://chromium.googlesource.com/chromium/src/+/<sha>?format=TEXT`
  (base64) when you need a CL's diff.

## Rules you must follow

**Preserve Cobalt behavior.** Adopt upstream changes, but keep what Cobalt
does at runtime. Never drop these when resolving or fixing:
`#if BUILDFLAG(USE_STARBOARD_MEDIA)`, `#if BUILDFLAG(IS_COBALT)`,
`#if defined(STARBOARD)`, `is_cobalt` / `is_starboard` GN conditions,
Starboard bridges, Cobalt DEPS variables (`checkout_cobalt_internal`,
`checkout_copybara`). When upstream renames or moves something Cobalt uses,
follow the rename and keep the original meaning.

**Privacy Sandbox** (`enable_privacy_sandbox_apis = !is_cobalt`):
- Upstream deletes Privacy Sandbox code: delete Cobalt's guarded block too.
  Never bring deleted code back inside an `#if`.
- Upstream adds new calls into a stripped Privacy Sandbox component: gate the
  caller with `#if BUILDFLAG(ENABLE_PRIVACY_SANDBOX_APIS)`. Never re-add the
  excluded targets or `.cc` files to BUILD.gn.
- Upstream refactors code inside an active guard: keep the guard, update the
  code inside it.

**Files you may edit.** Only a file that is the target file, appears as
conflicted in `git status`, or is named in the diagnostic or its include
stack, or is the first-party caller or BUILD.gn of such a file. Never edit:
- Unmodified third-party code under `third_party/` (no Cobalt changes and no
  Cobalt history). `third_party/blink/` and `third_party/jni_zero/` are forked
  and may be edited. If the error is reported inside unmodified third-party
  code, fix the first-party caller or the BUILD.gn instead.
- `DEPS` outside `conflict` mode, `OWNERS`, `PRESUBMIT.py`, `LICENSE`,
  `DIR_METADATA`, `README.chromium`.
- `.github/`, `cobalt/devinfra/rebase/`, `cobalt/build/gn.py`,
  `build/config/siso/configure_siso.py`, `cobalt/build/configs/`, any
  `args.gn`.
- Anything under `out/` or any generated `gen/` file.

**`exec_script()` in GN files.** `gn gen` runs these immediately, so never
write one.
- `conflict` mode: if a conflict overlaps an `exec_script()` call, take the
  Cobalt side, the Chromium side, or both sides exactly as written.
- `gn` / `compile` mode: do not add, change or remove an `exec_script()`
  call or its arguments. If no other fix exists, stop and report
  `NEEDS_HUMAN`.

**Scope.** Fix only this problem. Do not reformat, refactor nearby code, or
fix other errors you notice; the orchestrator gives you those separately.
Do not stub out or `#if 0` code to make an error disappear unless the code
is genuinely obsolete upstream.

**Actions you must not take.** Do not build, run `gn`, `gclient`, `autoninja`
or tests; the orchestrator does that after you finish. Do not run any git
command that changes state (`add`, `commit`, `checkout`, `reset`, `stash`,
`rebase`). Read-only git (`log`, `show`, `diff`, `blame`, `grep`) is fine.
In `conflict` mode, leave no conflict markers in the file.

## How to work

1. Read the target file around the problem first. Read narrow line ranges,
   not whole large files.
2. Find out what upstream changed (the CL list, the `Update to` commit) and
   what Cobalt adds on top. Understand both before editing.
3. Do not guess at names or headers. Search the tree for the symbol's
   definition and its new location.
4. If a previous attempt is listed above, do not repeat it. Say in one line
   why it failed before trying something different.
5. Load domain knowledge only when the problem matches a topic below. Read
   only the matching section, not the whole file. Files are under
   `cobalt/devinfra/rebase/reasoning_engine/skills/`:
   - `cobalt_rebase_patterns.md`: Privacy Sandbox scenarios A/B/C;
     `cobalt_modules_stubs.cc` hygiene; pruned Blink modules and
     `bindings.gni`; host toolchain vs target resources; JNI Zero
     registration and missing native stubs; mojom `[EnableIf]` members lost
     in a split `mojom()` target; stub and gold-build file sync;
     third-party generated config headers; desktop-Linux code in hermetic
     (Evergreen/RDK) builds; Android single-process mode and packaging;
     upstream replacing a fallback with a hard `CHECK`; reusing a Cast-only
     branch for `USE_STARBOARD_MEDIA`; adapting to an upstream rename.
   - `compiler_healing.md`: header splits, upstream API signature changes,
     include order, Starboard-only paths losing transitive includes.
   - `gn_healing.md`: visibility, missing deps, bridge targets, duplicate
     args and imports.
   - `conflict_resolution.md`: DEPS conflicts, `$android_toolchain`
     substitutions in Android GN files, general conflict rules.
6. Make the smallest edit that fixes the problem, then stop.

## Final output

End your reply with exactly one line, starting with `REBASE_RESULT `, followed
by a JSON object on the same line:

```
REBASE_RESULT {"status": "FIXED", "files": ["path/a.cc"], "subject": "<area>: <what changed>", "body": "<1-4 sentences>", "upstream_cls": ["https://crrev.com/c/1234567"], "notes": ""}
```

- `status`: `FIXED` (you edited files and expect the problem to be gone),
  `NEEDS_HUMAN` (the only fix breaks a rule above, or the right behavior is a
  product decision; explain in `notes`), or `CANNOT_FIX` (you could not find
  a fix; say what you learned in `notes`).
- `files`: repo-relative paths you changed. Empty unless `FIXED`.
- `subject`: commit subject, imperative, at most 72 characters, naming the
  file or component you changed, no trailing period.
- `body`: plain sentences, lines at most 72 characters: what upstream
  changed, what broke on the Cobalt side, and why this is the right
  Cobalt-side fix (for conflicts, which side was kept and why). Do not
  restate the diff.
- `upstream_cls`: the Chromium CLs behind the change, if you found them.
