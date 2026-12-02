# night-queue

An agent-agnostic, pure-skill autonomous task queue inspired by `snarktank/ralph` — **zero external runner scripts, zero `jq` dependency, and native Subagent execution** across OpenCode (and forks), Claude Code, Codex, Gemini CLI, Antigravity, Cursor, and other Agent Skills runtimes.

Each task is implemented inside a **fresh, stateless subagent**, independently verified by the orchestrator agent using deterministic `verifyCommands`, and cleanly committed or rolled back without polluting subsequent tasks.

## Prerequisites

- `git`
- Any coding agent that supports Agent Skills and Subagents (e.g., OpenCode / OpenCode forks, Claude Code, Codex, Gemini CLI, Antigravity, Cursor)

## Installation

Install the skill via symlink (default) or `--copy`:

```bash
# Symlink into all standard agent skill directories
# (~/.agents, ~/.codex, ~/.claude, ~/.gemini, ~/.config/opencode)
./install.sh all

# Install for a single agent
./install.sh opencode
./install.sh agents
./install.sh codex
./install.sh claude
./install.sh gemini

# Copy instead of symlink
./install.sh all --copy

# Install into a project-local skills directory
./install.sh --dir /path/to/repo/.agents/skills
```

## 3-Step Autonomous Workflow

### 1. Plan & Review
Open your target git repository in your coding agent and invoke the `night-queue` skill with your task list, checklist, GitHub issues, or implementation notes.

The orchestrator inspects the codebase, builds a dependency-ordered DAG, and writes:
- `.night-queue/tasks.json` — single-context tasks with explicit `dependsOn` edges, `verifyCommands`, and execution defaults (`maxAttempts`, `maxIterations`, `maxConsecutiveBlocked`)
- `.night-queue/progress.txt` — shared `Codebase Patterns` and `Run Log`

It then presents a summary table of the planned tasks and **pauses for your confirmation** before touching git branches or running any subagent.

### 2. Approve & Auto-Execute via Subagents
Once you confirm the plan (ensure your working tree is clean on `baseBranch`), the orchestrator automatically executes the queue loop:
1. Checks out or creates `branchName` and ensures `.night-queue/` is listed in `.git/info/exclude`.
2. Picks the highest-priority runnable `pending` task whose `dependsOn` are all `done`.
3. Dispatches a **fresh, stateless subagent** using `templates/prompt.md`, passing only the single task JSON, `Codebase Patterns`, and recent `Run Log`.
4. Independently re-runs every command in `verifyCommands` and checks git changes (including handling cases where a worker accidentally committed early).
5. Commits passing tasks as `feat(<id>): <title>`, or rolls back failed attempts, logs failure context, retries up to `maxAttempts`, and trips the circuit breaker after consecutive blocked tasks.

### 3. Review the Report & Commits
When the queue finishes (or stops on a limit/circuit breaker), review the generated report and git history:

```bash
cat .night-queue/report.md
git log --oneline -n 20
```

## Runtime Compatibility

- **Pure Skill + Prompt Template:** No Bash runner script, no `jq`, and no `timeout`/`gtimeout` binaries required — all queue state is managed natively by the orchestrator agent, and all verification uses standard `git` + project commands.
- **Tool-Agnostic Subagent Contract:** Works with any runtime's native subagent mechanism (`task`, `Agent`, `invoke_subagent`, etc.) without hardcoding CLI flags.
- **Resumable:** If a session stops mid-queue, ask the agent to resume `night-queue` in the same repo; it skips planning and continues remaining `pending` tasks from `.night-queue/tasks.json`.

## Safety Guarantees

- **Mandatory Approval Gate:** Never creates branches or dispatches execution subagents until you approve the generated plan.
- **Orchestrator-Owned State:** Subagent workers are forbidden from editing `.night-queue/*` or running `git commit`/`git reset`, preventing concurrent state corruption.
- **Independent Verification:** Never trusts worker self-reports; the orchestrator re-runs every `verifyCommands` entry before committing.
- **Clean Rollback & Rogue-Commit Resilience:** Validates branch state and rolls back failed attempts with `git reset --hard <base_commit>` and `git clean -fd -e .night-queue/` (safely reverting even accidental worker commits).
- **Circuit Breaker & Guaranteed Report:** Marks repeatedly failing tasks `blocked`, skips to independent runnable tasks, halts at `maxConsecutiveBlocked`, and always writes `.night-queue/report.md`.
