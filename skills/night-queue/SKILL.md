---
name: night-queue
description: Plan and convert a task list, checklist, or set of issues into an unattended overnight execution queue (.night-queue/tasks.json) with dependency ordering and deterministic verification commands.
---

# Night Queue Planner

Convert the user's task list, checklist, issues, or implementation notes into a structured, dependency-ordered execution queue at `.night-queue/tasks.json` in the target repository root, ready for unattended overnight execution by `scripts/run.sh`.

## Planning Rules

### 1. Single-Context Sizing (10–20 Minutes per Task)
Each task is executed by a **fresh, stateless agent iteration** with no conversational memory from prior tasks.
- Split large features, refactors, or epics into small, self-contained tasks that each touch a tight set of files (typically 1–4 files) and can be implemented and verified in 10–20 minutes.
- Never bundle unrelated changes (e.g., schema migration + API endpoint + UI page + end-to-end tests) into one task. Break them into sequential tasks linked by `dependsOn`.
- Include concrete file paths, module names, function signatures, and edge cases in `description` so a fresh agent does not waste context hunting through the repository.

### 2. Explicit Dependency DAG
- Order tasks from foundational changes (data models, schemas, shared utilities, interfaces) to core logic, consumers, and tests.
- Express every dependency explicitly via `dependsOn` using exact task `id` values.
- Validate the graph before writing `.night-queue/tasks.json`:
  - Every ID in `dependsOn` must exist in `tasks`.
  - No self-dependencies (`T-002` cannot depend on `T-002`).
  - No cycles (the graph must be a strict DAG).
- Assign integer `priority` values (lower number = higher priority, e.g., `1`, `2`, `3`) to break ties when multiple tasks are runnable.

### 3. Deterministic Verification (`verifyCommands`)
- Every task **must** include at least one non-empty, runnable shell command in `verifyCommands`.
- Exit code `0` means pass; any non-zero exit code means fail and triggers rollback.
- If the user did not specify verification commands, inspect the repository's build/test configuration (`package.json`, `Makefile`, `pyproject.toml`, `Cargo.toml`, `go.mod`, `CMakeLists.txt`, `.github/workflows/*`, etc.) and derive fast, deterministic commands (targeted unit tests, typechecks, linters, or build checks).
- Never use interactive commands, watch-mode commands (e.g., `vitest` without `--run`), or commands that require manual confirmation.

### 4. Archiving Previous Queues
Before writing `.night-queue/tasks.json`, check whether `.night-queue/tasks.json` already exists in the repository root:
- **If it exists with a different `branchName`**:
  1. Derive `<old-branch-slug>` from the previous `branchName` (strip any leading `night/` and leading `YYYY-MM-DD-` if present, then replace `/` with `-`).
  2. Create `.night-queue/archive/YYYY-MM-DD-<old-branch-slug>/` using today's date (`YYYY-MM-DD`).
  3. Move existing `.night-queue/tasks.json`, `.night-queue/progress.txt`, and `.night-queue/report.md` (whichever exist) into that archive directory.
  4. Initialize a fresh `.night-queue/progress.txt`.
- **If it exists with the same `branchName`**:
  - Preserve existing `done` tasks and their `commit` SHAs unless the user explicitly asks to reset the queue.

## Output Files

### `.night-queue/tasks.json` Schema
Write valid JSON to `<repo-root>/.night-queue/tasks.json` following this exact structure:

```json
{
  "queueName": "Add OAuth2 device flow",
  "branchName": "night/2026-12-01-oauth2-device-flow",
  "baseBranch": "main",
  "createdAt": "2026-12-01T03:00:00Z",
  "defaults": {
    "maxAttempts": 2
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

#### Field Reference
- Top-level:
  - `queueName` (string): Short human-readable name for the batch.
  - `branchName` (string): Target git branch, formatted as `night/YYYY-MM-DD-<slug>`.
  - `baseBranch` (string): Base git branch to branch from (usually the current branch, e.g., `main`).
  - `createdAt` (string): ISO-8601 UTC timestamp.
  - `defaults.maxAttempts` (integer): Default retry limit per task (default `2`).
  - `tasks` (array): Ordered list of task objects.
- Per-task:
  - `id` (string): Unique identifier (`T-001`, `T-002`, ...).
  - `priority` (integer): Execution priority (`1` is highest).
  - `title` (string): Concise imperative title (used verbatim in `feat(<id>): <title>` commit messages).
  - `description` (string): Specific implementation instructions, target files, and constraints.
  - `dependsOn` (string[]): Task IDs that must be `done` before this task can start.
  - `acceptanceCriteria` (string[]): Concrete, verifiable conditions for completion.
  - `verifyCommands` (string[]): Non-empty list of shell commands run independently by the outer runner.
  - `status` (string): `"pending"` | `"done"` | `"blocked"` (always initialize to `"pending"`).
  - `attempts` (integer): Attempt counter (always initialize to `0`).
  - `maxAttempts` (integer): Max attempts for this task (defaults to `defaults.maxAttempts`).
  - `commit` (string | null): Short commit SHA recorded by the runner (initialize to `null`).
  - `notes` (string): Failure notes or runner remarks (initialize to `""`).

### `.night-queue/progress.txt` Initialization
If `.night-queue/progress.txt` does not exist (or was just archived), create it with:

```markdown
# Night Queue Progress

## Codebase Patterns
- (Add reusable build/test commands, repo conventions, and pitfalls discovered during runs.)

## Run Log
```

Seed `## Codebase Patterns` with 2–5 verified observations you noticed while inspecting the repository (e.g., package manager, test runner flags, formatter rules, environment requirements).

## Pre-Flight Checklist (Present to User After Planning)
After writing `.night-queue/tasks.json` and `.night-queue/progress.txt`, summarize the planned queue (branch name, task count, dependency order) and remind the user to:
1. Ensure the git working tree is clean on `baseBranch` (`git status`).
2. Review `.night-queue/tasks.json` to confirm task sizing, dependencies, and `verifyCommands`.
3. Run a **1-iteration smoke test** before going to sleep:
   ```bash
   /path/to/night-queue/scripts/run.sh --agent codex --max-iters 1
   ```
4. Once the smoke test commits cleanly, launch the unattended overnight run (e.g., with `nohup` or inside `tmux`) and review `.night-queue/report.md` in the morning.
