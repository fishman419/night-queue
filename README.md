# night-queue

An agent-agnostic skill and unattended runner inspired by `snarktank/ralph`, built for sequential overnight execution of a task list across Codex CLI, Claude Code, Gemini CLI, Amp, OpenCode, or any custom CLI agent.

Each task runs inside a **fresh, stateless agent iteration**, is verified independently by the outer runner using deterministic shell commands, and is either committed cleanly or rolled back without polluting subsequent tasks.

## Prerequisites

- `git`
- `jq`
- `bash` 3.2+ (works out of the box on macOS and Linux; auto-detects `timeout` or `gtimeout`)
- At least one supported CLI coding agent (`codex`, `claude`, `gemini`, `amp`, `opencode`, or a custom command via `--cmd`)

## Installation

Install the skill via symlink (default) or `--copy`:

```bash
# Symlink into all standard agent skill directories (~/.agents, ~/.codex, ~/.claude, ~/.gemini)
./install.sh all

# Install for a single agent
./install.sh codex
./install.sh claude
./install.sh gemini
./install.sh agents

# Copy instead of symlink
./install.sh all --copy

# Install into a project-local skills directory
./install.sh --dir /path/to/repo/.agents/skills
```

## 4-Step Overnight Workflow

### 1. Plan the Queue
Open your target git repository in any agent that supports Agent Skills and invoke the `night-queue` skill with your checklist, GitHub issues, or notes. The skill produces:
- `.night-queue/tasks.json` — single-context tasks with explicit `dependsOn` DAG edges and runnable `verifyCommands`
- `.night-queue/progress.txt` — shared `Codebase Patterns` and `Run Log`

### 2. Smoke-Test One Iteration
Ensure your working tree is clean (`git status`), then verify agent auth, sandbox settings, and `verifyCommands` with a single iteration:

```bash
~/.agents/skills/night-queue/scripts/run.sh --agent codex --max-iters 1
```

Confirm the first task passes verification and creates a clean `feat(<id>): <title>` commit on the `night/YYYY-MM-DD-<slug>` branch.

### 3. Launch the Overnight Run
Run unattended in the background with `nohup` (or inside `tmux`/`screen`):

```bash
nohup ~/.agents/skills/night-queue/scripts/run.sh \
  --agent codex \
  --max-iters 30 \
  --task-timeout 1200 \
  --verify-timeout 300 \
  > .night-queue/runner.log 2>&1 &
```

### 4. Review the Morning Report
In the morning, inspect the generated summary and git history:

```bash
cat .night-queue/report.md
git log --oneline -n 20
```

Detailed per-attempt prompts, agent output, and verification logs are preserved in `.night-queue/logs/`.

## Agent Presets & Custom `--cmd`

| Preset (`--agent`) | Underlying Invocation | Notes |
| :--- | :--- | :--- |
| `codex` (default) | `codex -a never -s "$CODEX_SANDBOX" exec --ephemeral -o "$last_msg" - < "$prompt_file"` | Sandbox controlled by `--sandbox workspace-write\|danger-full-access` |
| `claude` | `claude -p --dangerously-skip-permissions < "$prompt_file"` | Non-interactive print mode |
| `gemini` | `gemini --yolo -p "" < "$prompt_file"` | Auto-approved headless prompt |
| `amp` | `amp --dangerously-allow-all < "$prompt_file"` | Unattended mode |
| `opencode` | `opencode run "$(cat "$prompt_file")"` | Single-shot execution |
| Custom (`--cmd`) | `bash -c "$CUSTOM_CMD < \"$PROMPT_FILE\""` | Overrides `--agent`; receives prompt via `stdin`, `$PROMPT_FILE`, and `$LAST_MSG_FILE` |

### Custom `--cmd` Example

```bash
~/.agents/skills/night-queue/scripts/run.sh \
  --cmd 'my-agent-cli --prompt-file "$PROMPT_FILE" --output "$LAST_MSG_FILE"' \
  --max-iters 10
```

## Safety Guarantees

- **Isolated branch & clean preflight**: Verifies a clean working tree, adds `.night-queue/` to `.git/info/exclude`, and works exclusively on `branchName`.
- **Independent verification**: Never trusts agent self-reports; the outer runner executes every command in `verifyCommands` with `--verify-timeout` and confirms real code changes exist before committing.
- **Clean rollback on failure**: Resets failed or timed-out attempts with `git reset --hard "$BASE_COMMIT"` and `git clean -fd -e ".night-queue/"`, appends failure context to `progress.txt`, and retries up to `maxAttempts`.
- **Circuit breaker**: Marks repeatedly failing tasks `blocked`, skips to independent runnable tasks, and halts if `--max-consecutive-blocked` (default `3`) is reached.
- **Guaranteed morning report**: Writes `.night-queue/report.md` on normal exit, circuit breaker, or signal interruption.
