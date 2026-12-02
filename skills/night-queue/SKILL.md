---
name: night-queue
description: Use when the user provides a task list, checklist, backlog, or set of issues to plan and execute autonomously across multiple isolated tasks with dependency ordering and verification.
---

# Night Queue

## Overview

You are the **Orchestrator** for a two-phase autonomous task queue driven natively by you and fresh per-task subagents — **no external runner scripts and no `jq` required**:

- **Phase 1 (Plan & Confirm):** Break the user's backlog into `.night-queue/tasks.json` and `.night-queue/progress.txt`, then **stop and wait for explicit user approval**.
- **Phase 2 (Execute via Subagents):** After confirmation, automatically loop over runnable tasks, dispatch a fresh stateless subagent per attempt, independently verify `verifyCommands`, commit on pass or roll back on fail, and write `.night-queue/report.md`.

Use your native file tools to read and write all `.night-queue/*` files. Use shell commands only for standard `git` operations and each task's `verifyCommands`.

## Entry & Resume Detection

- **Resume existing queue:** If the user asks to run or resume an existing `.night-queue/tasks.json` that has remaining `pending` tasks, skip Phase 1 and enter **Phase 2** (still verify branch & clean working tree in Preflight).
- **New or updated queue:** Otherwise, execute **Phase 1** first.

---

## Phase 1: Plan & Confirm

### 1. Single-Context Sizing (10–20 Minutes per Task)
Each attempt runs in a **fresh, stateless subagent** with no conversational memory from prior tasks:
- Split large features or epics into self-contained tasks touching a tight set of files (typically 1–4 files).
- Never bundle unrelated layers (e.g., schema + API + UI + e2e) into one task; split them into sequential tasks linked by `dependsOn`.
- Put concrete file paths, symbols, signatures, and edge cases in `description` so the worker does not waste context hunting.

### 2. Explicit Dependency DAG
- Order tasks from foundational changes (models, schemas, shared utilities) to consumers and tests.
- Express every dependency via `dependsOn` using exact task `id` values.
- Validate before writing `.night-queue/tasks.json`:
  - Every ID in `dependsOn` exists in `tasks`.
  - No self-dependencies (`T-002` cannot depend on `T-002`).
  - No cycles (strict DAG).
- Assign integer `priority` values (lower number = higher priority, e.g. `1`, `2`, `3`) to break ties among runnable tasks.

### 3. Deterministic Verification (`verifyCommands`)
- Every task **must** define at least one non-empty, runnable shell command in `verifyCommands`.
- Exit code `0` means pass; any non-zero exit code triggers rollback.
- If the user did not specify verification commands, inspect repo config (`package.json`, `Makefile`, `pyproject.toml`, `Cargo.toml`, `go.mod`, `.github/workflows/*`, etc.) and pick fast, deterministic checks (targeted tests, typechecks, linters, builds).
- Never use interactive commands, watch modes (e.g., `vitest` without `--run`), or commands needing manual input.

### 4. Archiving Previous Queues
Before writing `.night-queue/tasks.json`, check if `.night-queue/tasks.json` already exists:
- **Different `branchName`:**
  1. Derive `<old-branch-slug>` from the old `branchName` (strip leading `night/` and leading `YYYY-MM-DD-` if present, then replace `/` with `-`).
  2. Create `.night-queue/archive/YYYY-MM-DD-<old-branch-slug>/` using today's UTC date.
  3. Move existing `.night-queue/tasks.json`, `.night-queue/progress.txt`, and `.night-queue/report.md` (whichever exist) into that archive directory.
  4. Initialize a fresh `.night-queue/progress.txt`.
- **Same `branchName`:**
  - Preserve existing `done` tasks and their `commit` SHAs unless the user explicitly asks to reset the queue.

### 5. Output Files

#### `.night-queue/tasks.json`
Write valid JSON to `<repo-root>/.night-queue/tasks.json`:

```json
{
  "queueName": "Add OAuth2 device flow",
  "branchName": "night/2026-12-01-oauth2-device-flow",
  "baseBranch": "main",
  "createdAt": "2026-12-01T03:00:00Z",
  "defaults": {
    "maxAttempts": 2,
    "maxIterations": 30,
    "maxConsecutiveBlocked": 3
  },
  "tasks": [
    {
      "id": "T-001",
      "priority": 1,
      "title": "Add device flow token types and config schema",
      "description": "Define DeviceCodeResponse and DeviceTokenConfig in src/auth/types.ts and validate device flow settings in src/config/schema.ts.",
      "dependsOn": [],
      "acceptanceCriteria": [
        "DeviceCodeResponse and DeviceTokenConfig interfaces are exported from src/auth/types.ts",
        "Invalid device flow config values fail schema validation with descriptive errors"
      ],
      "verifyCommands": [
        "npm run typecheck",
        "npm test -- src/config/schema.test.ts"
      ],
      "status": "pending",
      "attempts": 0,
      "maxAttempts": 2,
      "commit": null,
      "notes": ""
    },
    {
      "id": "T-002",
      "priority": 2,
      "title": "Implement device authorization polling client",
      "description": "Implement requestDeviceCode() and pollDeviceToken() in src/auth/deviceFlow.ts honoring slow_down and authorization_pending intervals.",
      "dependsOn": ["T-001"],
      "acceptanceCriteria": [
        "Handles authorization_pending, slow_down, expired_token, and access_denied",
        "Unit tests cover polling backoff and error paths"
      ],
      "verifyCommands": [
        "npm run typecheck",
        "npm test -- src/auth/deviceFlow.test.ts"
      ],
      "status": "pending",
      "attempts": 0,
      "maxAttempts": 2,
      "commit": null,
      "notes": ""
    }
  ]
}
```

**Field Reference:**
- Top-level: `queueName`, `branchName` (`night/YYYY-MM-DD-<slug>`), `baseBranch`, `createdAt` (ISO-8601 UTC), `defaults` (`maxAttempts`: `2`, `maxIterations`: `30`, `maxConsecutiveBlocked`: `3`), `tasks`.
- Per-task: `id` (`T-001`, ...), `priority` (int, `1` highest), `title` (used in `feat(<id>): <title>`), `description`, `dependsOn` (`string[]`), `acceptanceCriteria` (`string[]`), `verifyCommands` (non-empty `string[]`), `status` (`"pending"` | `"done"` | `"blocked"`), `attempts` (`0`), `maxAttempts` (defaults to `defaults.maxAttempts`), `commit` (`null` until done), `notes` (`""`).

#### `.night-queue/progress.txt`
If missing (or just archived), create `.night-queue/progress.txt` and seed `## Codebase Patterns` with 2–5 verified observations (package manager, test flags, formatter rules, env notes):

```markdown
# Night Queue Progress

## Codebase Patterns
- (Add reusable build/test commands, repo conventions, and pitfalls discovered during runs.)

## Run Log
```

### 6. Mandatory Confirmation Gate
After writing `.night-queue/tasks.json` and `.night-queue/progress.txt`:
1. Present a concise summary: `queueName`, `branchName`, `baseBranch`, and a table of tasks (`ID`, `Priority`, `Depends On`, `Title`, `verifyCommands`).
2. Remind the user to ensure the working tree is clean on `baseBranch`.
3. **STOP and ask for explicit approval** to start executing the queue (unless the user explicitly said to plan and run immediately without asking). Do **not** switch branches or dispatch any subagent before confirmation.

---

## Phase 2: Orchestrator Execution Loop (Subagent-Driven)

Once confirmed, execute the queue autonomously without further user prompts unless blocked in Preflight.

### 1. Preflight
1. Ensure `.night-queue/` is excluded from git status/commits: locate the git directory (`git rev-parse --git-dir`) and ensure `.night-queue/` appears on its own line in `<git-dir>/info/exclude` (read and append using native file tools).
2. Check working tree cleanliness: run `git status --porcelain -- ":(exclude).night-queue"`. If non-empty, **stop immediately** and ask the user to commit or stash changes — never discard user work.
3. Checkout `branchName` if it exists; otherwise create it from `baseBranch` (`git checkout -b <branchName> <baseBranch>`, falling back to current `HEAD` if `baseBranch` does not exist).
4. Record `startedAt` (ISO-8601 UTC), `iterations = 0`, `consecutiveBlocked = 0`, and `stopReason = "interrupted"`.

### 2. Main Loop
Repeat while `iterations < defaults.maxIterations`:

1. **Pick Next Task:**
   - Read `.night-queue/tasks.json` natively.
   - Filter tasks where `status == "pending"` and every ID in `dependsOn` has `status == "done"`.
   - Sort by `priority` ascending, then `id` ascending, and pick the first task.
   - If none are runnable:
     - All tasks `"done"` → `stopReason = "all_tasks_done"`
     - Zero `"pending"` and >=1 `"blocked"` → `stopReason = "completed_with_blocked"`
     - Remaining `"pending"` tasks have unsatisfied/blocked dependencies → `stopReason = "no_runnable_tasks"`
     - Exit loop and proceed to **Phase 3**.

2. **Prepare Attempt:**
   - Increment `iterations`.
   - Record `base_commit` via `git rev-parse HEAD`.
   - Compute `next_attempt = task.attempts + 1` and `task_max_attempts = task.maxAttempts ?? defaults.maxAttempts`.
   - Read `.night-queue/progress.txt` and extract:
     - The **entire** `## Codebase Patterns` section (so conventions never scroll out of context).
     - The last ~40 lines of `## Run Log`.
   - Assemble the subagent prompt by combining:
     1. Contents of `templates/prompt.md` (located alongside this `SKILL.md`)
     2. `## Assigned Task (JSON)` containing the single selected task object
     3. `## Codebase Patterns`
     4. `## Recent Run Log`
     5. `## Target Context` (`Repository Root: <path>`, `Active Branch: <branchName>`)

3. **Dispatch Fresh Subagent (Tool-Agnostic):**
   - Call your host runtime's native subagent tool (e.g., `task`, `Agent`, `invoke_subagent`, or equivalent) to launch a **brand-new, stateless worker subagent** with file-write and shell-execution capabilities.
   - **Never** reuse a previous task's or previous attempt's subagent session.
   - **No-Subagent Fallback:** If the current runtime has no subagent tool at all, stop, explain that subagent execution is unavailable, and ask whether to execute the remaining tasks sequentially in the current session or abort — never look for or run external CLI wrapper scripts.

4. **Independent Verification (Orchestrator-Owned):**
   Never trust the subagent's self-reported verification alone.
   - Check current branch (`git rev-parse --abbrev-ref HEAD`). If it is no longer `branchName`, mark the attempt failed and switch back (`git checkout <branchName>`) before rolling back.
   - Check whether code changes were produced:
     - Run `git status --porcelain -- ":(exclude).night-queue"` and `git rev-parse HEAD`.
     - If working tree is clean **and** `HEAD == base_commit` → fail with reason `"No code changes detected"`.
     - If the worker accidentally ran `git commit` (`HEAD != base_commit`), do **not** discard valid work prematurely — still run all `verifyCommands`; if they fail, rollback resets `HEAD` back to `base_commit`.
   - Run every command in `task.verifyCommands` sequentially from the repository root. Every command must exit `0`.
   - On failure, retain only the failing command and the last ~20 lines of output so orchestrator context stays small.

5. **Commit or Rollback + Update State:**
   - **On PASS:**
     - Check `git status --porcelain -- ":(exclude).night-queue"`. If uncommitted changes exist, stage them (`git add -A` followed by `git reset -q HEAD -- .night-queue` if needed) and commit with `git commit -m "feat(<id>): <title>"`.
     - Capture `short_sha` via `git rev-parse --short HEAD`.
     - Update `.night-queue/tasks.json` natively: set `status = "done"`, `attempts = next_attempt`, `commit = short_sha`, `notes = ""`.
     - Append 3–6 concise lines to `.night-queue/progress.txt` under `## Run Log` (task ID, commit SHA, key changes, verification pass, learnings from worker summary), and merge any genuinely reusable conventions into `## Codebase Patterns`.
     - Set `consecutiveBlocked = 0`.
   - **On FAIL:**
     - Ensure current branch is `branchName`, then roll back cleanly:
       ```text
       git reset --hard <base_commit>
       git clean -fd -e .night-queue/
       ```
     - Append a concise failure entry (UTC timestamp, task ID, attempt number, failure reason, <=20-line error tail) under `## Run Log` in `.night-queue/progress.txt`.
     - If `next_attempt >= task_max_attempts`:
       - Update task in `.night-queue/tasks.json`: `status = "blocked"`, `attempts = next_attempt`, `notes = <reason>`.
       - Increment `consecutiveBlocked`. If `consecutiveBlocked >= defaults.maxConsecutiveBlocked`, set `stopReason = "circuit_breaker_triggered"` and exit loop.
     - Else:
       - Update task in `.night-queue/tasks.json`: keep `status = "pending"`, `attempts = next_attempt`, `notes = <reason>` so the next iteration retries with failure context.

If the loop ends because `iterations >= defaults.maxIterations` and `stopReason` was not already set, set `stopReason = "max_iterations_reached"`.

---

## Phase 3: Final Report

Whenever Phase 2 ends (for any reason), write `.night-queue/report.md` using native file tools:

```markdown
# Night Queue Report — <queueName>

- **Branch:** `<branchName>`
- **Started:** <startedAt>
- **Ended:** <endedAt>
- **Iterations Run:** <iterations> / <maxIterations>
- **Stop Reason:** `<stopReason>`

## Summary

| Total | Done | Blocked | Pending |
| ---: | ---: | ---: | ---: |
| <total> | <done> | <blocked> | <pending> |

## Task Status

| ID | Priority | Title | Status | Attempts | Commit | Notes |
| :--- | ---: | :--- | :--- | ---: | :--- | :--- |
| T-001 | 1 | ... | done | 1/2 | `abc1234` | |
```

Escape any `|` in `title` or `notes` as `\|` and replace newlines with spaces. After writing `.night-queue/report.md`, present a concise summary to the user pointing to `.night-queue/report.md` and `git log --oneline`.

---

## Orchestrator Guardrails

| Rule | Why |
| :--- | :--- |
| Always pause after Phase 1 for user confirmation | Prevents running unintended branches, task splits, or verify commands |
| Spawn a fresh subagent per task attempt | Prevents cross-task context pollution and stale assumptions |
| Never trust worker test claims without re-running `verifyCommands` | Guarantees independent deterministic verification before committing |
| Keep `.night-queue/*` writes and `git commit`/`reset` orchestrator-only | Eliminates concurrent state corruption and rogue branch edits |
| Keep orchestrator context lean (no full diffs or long logs) | Allows executing long multi-task queues without hitting context limits |
