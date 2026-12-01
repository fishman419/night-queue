#!/usr/bin/env bash
set -euo pipefail

# Night Queue outer unattended runner
# Compatible with macOS (Bash 3.2+) and Linux.

# --- Symlink-safe path resolution ---
resolve_script_path() {
  local src="$1"
  while [ -L "$src" ]; do
    local dir
    dir="$(cd -P "$(dirname "$src")" && pwd)"
    src="$(readlink "$src")"
    case "$src" in
      /*) ;;
      *) src="${dir}/${src}" ;;
    esac
  done
  local dir
  dir="$(cd -P "$(dirname "$src")" && pwd)"
  printf '%s/%s\n' "$dir" "$(basename "$src")"
}

SCRIPT_PATH="$(resolve_script_path "$0")"
SCRIPT_DIR="$(dirname "$SCRIPT_PATH")"
SKILL_ROOT="$(cd -P "${SCRIPT_DIR}/.." && pwd)"
PROMPT_TEMPLATE="${SKILL_ROOT}/templates/prompt.md"

# --- Defaults ---
AGENT="codex"
CUSTOM_CMD=""
MAX_ITERS=30
TASK_TIMEOUT=1200
VERIFY_TIMEOUT=300
MAX_CONSECUTIVE_BLOCKED=3
CODEX_SANDBOX="workspace-write"
STATE_DIR=".night-queue"

# --- Runtime state ---
REPO_ROOT=""
TASKS_FILE=""
PROGRESS_FILE=""
REPORT_FILE=""
LOG_DIR=""
BRANCH_NAME=""
BASE_BRANCH=""
QUEUE_NAME=""
TIMEOUT_BIN=""
STOP_REASON="interrupted"
ITERS_RUN=0
CONSECUTIVE_BLOCKED=0
STARTED_AT=""
REPORT_WRITTEN=0

usage() {
  cat <<'EOF'
Usage: run.sh [OPTIONS]

Run an unattended overnight task queue from inside a git repository containing
.night-queue/tasks.json.

Options:
  --agent <name>                   Agent preset: codex | claude | gemini | amp | opencode
                                   (default: codex)
  --cmd <command>                  Custom shell command overriding --agent. Receives the
                                   rendered prompt on stdin and via $PROMPT_FILE /
                                   $LAST_MSG_FILE environment variables.
  --max-iters <N>                  Maximum agent iterations to execute (default: 30)
  --task-timeout <seconds>         Timeout per agent attempt in seconds (default: 1200)
  --verify-timeout <seconds>       Timeout per verifyCommand in seconds (default: 300)
  --max-consecutive-blocked <N>    Circuit breaker threshold for consecutive blocked
                                   tasks (default: 3)
  --sandbox <mode>                 Codex sandbox mode: workspace-write | danger-full-access
                                   (default: workspace-write)
  --state-dir <dir>                Queue state directory relative to repo root
                                   (default: .night-queue)
  -h, --help                       Show this help message and exit

Examples:
  # Smoke-test a single iteration with Codex
  run.sh --agent codex --max-iters 1

  # Overnight run with Claude Code
  nohup run.sh --agent claude --max-iters 30 > .night-queue/runner.log 2>&1 &

  # Custom CLI agent command
  run.sh --cmd 'my-agent --file "$PROMPT_FILE" --out "$LAST_MSG_FILE"'
EOF
}

log_info() {
  printf '[%s] [INFO] %s\n' "$(date -u '+%Y-%m-%dT%H:%M:%SZ')" "$*"
}

log_warn() {
  printf '[%s] [WARN] %s\n' "$(date -u '+%Y-%m-%dT%H:%M:%SZ')" "$*" >&2
}

log_err() {
  printf '[%s] [ERROR] %s\n' "$(date -u '+%Y-%m-%dT%H:%M:%SZ')" "$*" >&2
}

die() {
  log_err "$@"
  exit 1
}

is_positive_int() {
  case "$1" in
    ''|*[!0-9]*) return 1 ;;
    0) return 1 ;;
    *) return 0 ;;
  esac
}

detect_timeout_bin() {
  if command -v timeout >/dev/null 2>&1; then
    TIMEOUT_BIN="timeout"
  elif command -v gtimeout >/dev/null 2>&1; then
    TIMEOUT_BIN="gtimeout"
  else
    TIMEOUT_BIN=""
    log_warn "Neither 'timeout' nor 'gtimeout' found; falling back to perl/python3 alarm wrapper if available."
  fi
}

# Run a command with a wall-clock timeout.
# Returns 124 on timeout; otherwise returns the command's exit status.
run_with_timeout() {
  local secs="$1"
  shift
  if [ -n "$TIMEOUT_BIN" ]; then
    local rc=0
    "$TIMEOUT_BIN" -k 15 "$secs" "$@" || rc=$?
    if [ "$rc" -eq 124 ] || [ "$rc" -eq 137 ]; then
      return 124
    fi
    return "$rc"
  elif command -v python3 >/dev/null 2>&1; then
    local rc=0
    python3 -c '
import subprocess, sys
secs = int(sys.argv[1])
cmd = sys.argv[2:]
try:
    p = subprocess.run(cmd, timeout=secs)
    sys.exit(p.returncode)
except subprocess.TimeoutExpired:
    sys.exit(124)
' "$secs" "$@" || rc=$?
    return "$rc"
  elif command -v perl >/dev/null 2>&1; then
    local rc=0
    perl -e '
my $secs = shift @ARGV;
my $pid = fork();
die "fork failed: $!" unless defined $pid;
if ($pid == 0) {
  exec @ARGV or exit 127;
}
local $SIG{ALRM} = sub {
  kill "TERM", $pid;
  sleep 2;
  kill "KILL", $pid;
  exit 124;
};
alarm $secs;
waitpid($pid, 0);
alarm 0;
if ($? == -1) { exit 127; }
if ($? & 127) { exit 128 + ($? & 127); }
exit ($? >> 8);
' "$secs" "$@" || rc=$?
    return "$rc"
  else
    "$@"
  fi
}

parse_args() {
  while [ "$#" -gt 0 ]; do
    case "$1" in
      --agent)
        [ "$#" -ge 2 ] || die "--agent requires a value"
        AGENT="$2"
        shift 2
        ;;
      --cmd)
        [ "$#" -ge 2 ] || die "--cmd requires a value"
        CUSTOM_CMD="$2"
        shift 2
        ;;
      --max-iters)
        [ "$#" -ge 2 ] || die "--max-iters requires a value"
        is_positive_int "$2" || die "--max-iters must be a positive integer"
        MAX_ITERS="$2"
        shift 2
        ;;
      --task-timeout)
        [ "$#" -ge 2 ] || die "--task-timeout requires a value"
        is_positive_int "$2" || die "--task-timeout must be a positive integer"
        TASK_TIMEOUT="$2"
        shift 2
        ;;
      --verify-timeout)
        [ "$#" -ge 2 ] || die "--verify-timeout requires a value"
        is_positive_int "$2" || die "--verify-timeout must be a positive integer"
        VERIFY_TIMEOUT="$2"
        shift 2
        ;;
      --max-consecutive-blocked)
        [ "$#" -ge 2 ] || die "--max-consecutive-blocked requires a value"
        is_positive_int "$2" || die "--max-consecutive-blocked must be a positive integer"
        MAX_CONSECUTIVE_BLOCKED="$2"
        shift 2
        ;;
      --sandbox)
        [ "$#" -ge 2 ] || die "--sandbox requires a value"
        case "$2" in
          workspace-write|danger-full-access) CODEX_SANDBOX="$2" ;;
          *) die "Invalid --sandbox '$2'. Expected: workspace-write | danger-full-access" ;;
        esac
        shift 2
        ;;
      --state-dir)
        [ "$#" -ge 2 ] || die "--state-dir requires a value"
        STATE_DIR="${2%/}"
        [ -n "$STATE_DIR" ] || die "--state-dir cannot be empty"
        shift 2
        ;;
      -h|--help)
        usage
        exit 0
        ;;
      *)
        die "Unknown option: $1 (use --help for usage)"
        ;;
    esac
  done

  if [ -z "$CUSTOM_CMD" ]; then
    case "$AGENT" in
      codex|claude|gemini|amp|opencode) ;;
      *) die "Unsupported --agent '$AGENT'. Expected: codex | claude | gemini | amp | opencode" ;;
    esac
  fi
}

ensure_git_exclude() {
  local git_dir exclude_file entry
  git_dir="$(git rev-parse --git-dir)"
  exclude_file="${git_dir}/info/exclude"
  entry="${STATE_DIR}/"
  mkdir -p "$(dirname "$exclude_file")"
  touch "$exclude_file"
  if ! grep -Fxq "$entry" "$exclude_file"; then
    printf '\n# night-queue state directory\n%s\n' "$entry" >> "$exclude_file"
    log_info "Added '${entry}' to ${exclude_file}"
  fi
}

ensure_progress_file() {
  if [ ! -f "$PROGRESS_FILE" ]; then
    cat > "$PROGRESS_FILE" <<'EOF'
# Night Queue Progress

## Codebase Patterns
- (Add reusable build/test commands, repo conventions, and pitfalls discovered during runs.)

## Run Log
EOF
  fi
}

preflight() {
  command -v git >/dev/null 2>&1 || die "Required dependency 'git' not found in PATH"
  command -v jq >/dev/null 2>&1 || die "Required dependency 'jq' not found in PATH"
  [ -f "$PROMPT_TEMPLATE" ] || die "Prompt template not found at ${PROMPT_TEMPLATE}"

  if [ -z "$CUSTOM_CMD" ]; then
    command -v "$AGENT" >/dev/null 2>&1 || die "Agent binary '${AGENT}' not found in PATH"
  fi

  REPO_ROOT="$(git rev-parse --show-toplevel 2>/dev/null)" || die "Not inside a git repository"
  cd "$REPO_ROOT"

  TASKS_FILE="${STATE_DIR}/tasks.json"
  PROGRESS_FILE="${STATE_DIR}/progress.txt"
  REPORT_FILE="${STATE_DIR}/report.md"
  LOG_DIR="${STATE_DIR}/logs"

  [ -f "$TASKS_FILE" ] || die "Queue file not found: ${REPO_ROOT}/${TASKS_FILE}"
  jq -e '.tasks | type == "array"' "$TASKS_FILE" >/dev/null 2>&1 || die "Invalid tasks.json: missing .tasks array"

  QUEUE_NAME="$(jq -r '.queueName // "Unnamed Queue"' "$TASKS_FILE")"
  BRANCH_NAME="$(jq -r '.branchName // ""' "$TASKS_FILE")"
  BASE_BRANCH="$(jq -r '.baseBranch // ""' "$TASKS_FILE")"
  [ -n "$BRANCH_NAME" ] || die "Invalid tasks.json: missing .branchName"

  mkdir -p "$LOG_DIR"
  ensure_git_exclude
  ensure_progress_file

  # Check clean working tree (excluding state dir)
  if [ -n "$(git status --porcelain -- ":(exclude)${STATE_DIR}")" ]; then
    die "Working tree is not clean. Commit or stash changes before running night-queue."
  fi

  # Checkout or create target branch
  local current_branch
  current_branch="$(git rev-parse --abbrev-ref HEAD)"
  if [ "$current_branch" != "$BRANCH_NAME" ]; then
    if git show-ref --verify --quiet "refs/heads/${BRANCH_NAME}"; then
      log_info "Checking out existing branch '${BRANCH_NAME}'"
      git checkout "$BRANCH_NAME"
    else
      if [ -n "$BASE_BRANCH" ] && git show-ref --verify --quiet "refs/heads/${BASE_BRANCH}"; then
        log_info "Creating branch '${BRANCH_NAME}' from '${BASE_BRANCH}'"
        git checkout -b "$BRANCH_NAME" "$BASE_BRANCH"
      else
        log_info "Creating branch '${BRANCH_NAME}' from current HEAD (${current_branch})"
        git checkout -b "$BRANCH_NAME"
      fi
    fi
  else
    log_info "Already on target branch '${BRANCH_NAME}'"
  fi

  if [ -n "$(git status --porcelain -- ":(exclude)${STATE_DIR}")" ]; then
    die "Working tree is not clean after branch checkout."
  fi

  detect_timeout_bin
}

pick_next_task_id() {
  jq -r '
    (.tasks | map(select(.status == "done") | .id)) as $done |
    [ .tasks[]
      | select(.status == "pending")
      | select(((.dependsOn // []) | all(. as $d | $done | index($d) != null)))
    ]
    | sort_by((.priority // 999999), .id)
    | .[0].id // ""
  ' "$TASKS_FILE"
}

render_prompt() {
  local task_id="$1"
  local prompt_file="$2"
  local task_json progress_tail

  task_json="$(jq --arg id "$task_id" '.tasks[] | select(.id == $id)' "$TASKS_FILE")"
  progress_tail="$(tail -n 80 "$PROGRESS_FILE" 2>/dev/null || true)"

  {
    cat "$PROMPT_TEMPLATE"
    printf '\n## Assigned Task (JSON)\n\n```json\n%s\n```\n' "$task_json"
    printf '\n## Recent Progress (%s)\n\n```markdown\n%s\n```\n' "$PROGRESS_FILE" "$progress_tail"
  } > "$prompt_file"
}

run_agent_attempt() {
  local prompt_file="$1"
  local last_msg="$2"
  local agent_log="$3"
  local rc=0

  if [ -n "$CUSTOM_CMD" ]; then
    run_with_timeout "$TASK_TIMEOUT" env \
      PROMPT_FILE="$prompt_file" \
      LAST_MSG_FILE="$last_msg" \
      bash -c "$CUSTOM_CMD < \"\$PROMPT_FILE\"" \
      >"$agent_log" 2>&1 || rc=$?
    return "$rc"
  fi

  case "$AGENT" in
    codex)
      run_with_timeout "$TASK_TIMEOUT" env \
        PROMPT_FILE="$prompt_file" \
        LAST_MSG_FILE="$last_msg" \
        CODEX_SANDBOX="$CODEX_SANDBOX" \
        bash -c 'codex -a never -s "$CODEX_SANDBOX" exec --ephemeral -o "$LAST_MSG_FILE" - < "$PROMPT_FILE"' \
        >"$agent_log" 2>&1 || rc=$?
      ;;
    claude)
      run_with_timeout "$TASK_TIMEOUT" env \
        PROMPT_FILE="$prompt_file" \
        bash -c 'claude -p --dangerously-skip-permissions < "$PROMPT_FILE"' \
        >"$agent_log" 2>&1 || rc=$?
      ;;
    gemini)
      run_with_timeout "$TASK_TIMEOUT" env \
        PROMPT_FILE="$prompt_file" \
        bash -c 'gemini --yolo -p "" < "$PROMPT_FILE"' \
        >"$agent_log" 2>&1 || rc=$?
      ;;
    amp)
      run_with_timeout "$TASK_TIMEOUT" env \
        PROMPT_FILE="$prompt_file" \
        bash -c 'amp --dangerously-allow-all < "$PROMPT_FILE"' \
        >"$agent_log" 2>&1 || rc=$?
      ;;
    opencode)
      run_with_timeout "$TASK_TIMEOUT" env \
        PROMPT_FILE="$prompt_file" \
        bash -c 'opencode run "$(cat "$PROMPT_FILE")"' \
        >"$agent_log" 2>&1 || rc=$?
      ;;
    *)
      die "Unhandled agent preset: ${AGENT}"
      ;;
  esac
  return "$rc"
}

run_verify_commands() {
  local task_id="$1"
  local verify_log="$2"
  local cmd_count=0
  local cmd=""
  local rc=0

  : > "$verify_log"

  while IFS= read -r cmd; do
    [ -n "$cmd" ] || continue
    cmd_count=$((cmd_count + 1))
    printf '=== [%d] Running: %s ===\n' "$cmd_count" "$cmd" >> "$verify_log"
    rc=0
    run_with_timeout "$VERIFY_TIMEOUT" bash -c "$cmd" >>"$verify_log" 2>&1 || rc=$?
    if [ "$rc" -eq 124 ]; then
      printf '=== [%d] TIMED OUT after %ss ===\n' "$cmd_count" "$VERIFY_TIMEOUT" >> "$verify_log"
      return 124
    elif [ "$rc" -ne 0 ]; then
      printf '=== [%d] FAILED with exit code %s ===\n' "$cmd_count" "$rc" >> "$verify_log"
      return "$rc"
    fi
    printf '=== [%d] PASSED ===\n' "$cmd_count" >> "$verify_log"
  done < <(jq -r --arg id "$task_id" '.tasks[] | select(.id == $id) | (.verifyCommands // [])[]' "$TASKS_FILE")

  if [ "$cmd_count" -eq 0 ]; then
    printf 'No verifyCommands defined for task %s\n' "$task_id" >> "$verify_log"
    return 2
  fi
  return 0
}

update_task_success() {
  local task_id="$1"
  local attempts="$2"
  local sha="$3"
  local tmp_file="${TASKS_FILE}.tmp"

  jq --arg id "$task_id" --argjson attempts "$attempts" --arg sha "$sha" '
    .tasks |= map(
      if .id == $id then
        .status = "done" |
        .attempts = $attempts |
        .commit = $sha |
        .notes = ""
      else . end
    )
  ' "$TASKS_FILE" > "$tmp_file"
  mv "$tmp_file" "$TASKS_FILE"
}

update_task_failure() {
  local task_id="$1"
  local attempts="$2"
  local new_status="$3"
  local note="$4"
  local tmp_file="${TASKS_FILE}.tmp"

  jq --arg id "$task_id" --argjson attempts "$attempts" --arg status "$new_status" --arg note "$note" '
    .tasks |= map(
      if .id == $id then
        .status = $status |
        .attempts = $attempts |
        .notes = $note
      else . end
    )
  ' "$TASKS_FILE" > "$tmp_file"
  mv "$tmp_file" "$TASKS_FILE"
}

append_failure_progress() {
  local task_id="$1"
  local attempt="$2"
  local reason="$3"
  local log_file="$4"
  local ts
  ts="$(date -u '+%Y-%m-%dT%H:%M:%SZ')"

  {
    printf '\n### [%s] %s (attempt %s) — FAILED\n' "$ts" "$task_id" "$attempt"
    printf -- '- Reason: %s\n' "$reason"
    if [ -f "$log_file" ] && [ -s "$log_file" ]; then
      printf -- '- Log tail (%s):\n```text\n' "$log_file"
      tail -n 20 "$log_file"
      printf '```\n'
    fi
  } >> "$PROGRESS_FILE"
}

rollback_working_tree() {
  local base_commit="$1"
  git reset --hard "$base_commit" >/dev/null
  git clean -fd -e "${STATE_DIR}/" >/dev/null
}

generate_report() {
  [ "$REPORT_WRITTEN" -eq 0 ] || return 0
  [ -n "${TASKS_FILE:-}" ] && [ -f "$TASKS_FILE" ] || return 0
  REPORT_WRITTEN=1

  local ended_at total_count done_count blocked_count pending_count runner_desc
  ended_at="$(date -u '+%Y-%m-%dT%H:%M:%SZ')"
  total_count="$(jq '.tasks | length' "$TASKS_FILE")"
  done_count="$(jq '[.tasks[] | select(.status == "done")] | length' "$TASKS_FILE")"
  blocked_count="$(jq '[.tasks[] | select(.status == "blocked")] | length' "$TASKS_FILE")"
  pending_count="$(jq '[.tasks[] | select(.status == "pending")] | length' "$TASKS_FILE")"

  if [ -n "$CUSTOM_CMD" ]; then
    runner_desc="custom (\`${CUSTOM_CMD}\`)"
  else
    runner_desc="${AGENT}"
  fi

  {
    printf '# Night Queue Report — %s\n\n' "$QUEUE_NAME"
    printf -- '- **Branch:** `%s`\n' "$BRANCH_NAME"
    printf -- '- **Agent:** %s\n' "$runner_desc"
    printf -- '- **Started:** %s\n' "$STARTED_AT"
    printf -- '- **Ended:** %s\n' "$ended_at"
    printf -- '- **Iterations Run:** %s / %s\n' "$ITERS_RUN" "$MAX_ITERS"
    printf -- '- **Stop Reason:** `%s`\n\n' "$STOP_REASON"
    printf '## Summary\n\n'
    printf '| Total | Done | Blocked | Pending |\n'
    printf '| ---: | ---: | ---: | ---: |\n'
    printf '| %s | %s | %s | %s |\n\n' "$total_count" "$done_count" "$blocked_count" "$pending_count"
    printf '## Task Status\n\n'
    printf '| ID | Priority | Title | Status | Attempts | Commit | Notes |\n'
    printf '| :--- | ---: | :--- | :--- | ---: | :--- | :--- |\n'
    jq -r '
      .tasks[] |
      [
        .id,
        ((.priority // "") | tostring),
        ((.title // "") | gsub("\\|"; "\\\\|") | gsub("\n"; " ")),
        (.status // "pending"),
        (((.attempts // 0) | tostring) + "/" + ((.maxAttempts // 2) | tostring)),
        (if .commit then ("`" + .commit + "`") else "-" end),
        ((.notes // "") | gsub("\\|"; "\\\\|") | gsub("\n"; " "))
      ] | "| " + join(" | ") + " |"
    ' "$TASKS_FILE"
  } > "$REPORT_FILE"

  log_info "Report written to ${REPORT_FILE} (stop_reason=${STOP_REASON}, done=${done_count}/${total_count}, blocked=${blocked_count}, pending=${pending_count})"
}

on_exit() {
  generate_report
}

on_signal() {
  STOP_REASON="interrupted_by_signal"
  log_warn "Received termination signal; writing report and exiting."
  exit 130
}

main() {
  parse_args "$@"
  STARTED_AT="$(date -u '+%Y-%m-%dT%H:%M:%SZ')"
  preflight

  trap on_exit EXIT
  trap on_signal INT TERM

  log_info "Starting night-queue '${QUEUE_NAME}' on branch '${BRANCH_NAME}' (agent=${CUSTOM_CMD:-$AGENT}, max_iters=${MAX_ITERS})"

  while [ "$ITERS_RUN" -lt "$MAX_ITERS" ]; do
    local task_id
    task_id="$(pick_next_task_id)"

    if [ -z "$task_id" ]; then
      local remaining_pending remaining_blocked
      remaining_pending="$(jq '[.tasks[] | select(.status == "pending")] | length' "$TASKS_FILE")"
      remaining_blocked="$(jq '[.tasks[] | select(.status == "blocked")] | length' "$TASKS_FILE")"
      if [ "$remaining_pending" -eq 0 ] && [ "$remaining_blocked" -eq 0 ]; then
        STOP_REASON="all_tasks_done"
      elif [ "$remaining_pending" -eq 0 ]; then
        STOP_REASON="completed_with_blocked"
      else
        STOP_REASON="no_runnable_tasks"
      fi
      log_info "No runnable tasks remaining (stop_reason=${STOP_REASON})"
      break
    fi

    ITERS_RUN=$((ITERS_RUN + 1))

    local task_title current_attempts task_max_attempts default_max_attempts next_attempt base_commit
    task_title="$(jq -r --arg id "$task_id" '.tasks[] | select(.id == $id) | .title' "$TASKS_FILE")"
    current_attempts="$(jq -r --arg id "$task_id" '.tasks[] | select(.id == $id) | (.attempts // 0)' "$TASKS_FILE")"
    default_max_attempts="$(jq -r '.defaults.maxAttempts // 2' "$TASKS_FILE")"
    task_max_attempts="$(jq -r --arg id "$task_id" --argjson def "$default_max_attempts" '.tasks[] | select(.id == $id) | (.maxAttempts // $def)' "$TASKS_FILE")"
    next_attempt=$((current_attempts + 1))
    base_commit="$(git rev-parse HEAD)"

    local prefix prompt_file last_msg agent_log verify_log
    prefix="${LOG_DIR}/${task_id}-attempt-${next_attempt}"
    prompt_file="${prefix}.prompt.md"
    last_msg="${prefix}.last_msg.txt"
    agent_log="${prefix}.agent.log"
    verify_log="${prefix}.verify.log"

    log_info "[Iter ${ITERS_RUN}/${MAX_ITERS}] Starting ${task_id} (attempt ${next_attempt}/${task_max_attempts}): ${task_title}"
    render_prompt "$task_id" "$prompt_file"

    local failed=0
    local fail_reason=""
    local fail_log="$agent_log"

    local agent_rc=0
    run_agent_attempt "$prompt_file" "$last_msg" "$agent_log" || agent_rc=$?
    if [ "$agent_rc" -eq 124 ]; then
      failed=1
      fail_reason="Agent timed out after ${TASK_TIMEOUT}s"
    elif [ "$agent_rc" -ne 0 ]; then
      failed=1
      fail_reason="Agent exited with code ${agent_rc}"
    fi

    if [ "$failed" -eq 0 ]; then
      if [ -z "$(git status --porcelain -- ":(exclude)${STATE_DIR}")" ]; then
        failed=1
        fail_reason="No code changes detected in working tree"
      fi
    fi

    if [ "$failed" -eq 0 ]; then
      local verify_rc=0
      run_verify_commands "$task_id" "$verify_log" || verify_rc=$?
      if [ "$verify_rc" -eq 124 ]; then
        failed=1
        fail_reason="Verification timed out after ${VERIFY_TIMEOUT}s"
        fail_log="$verify_log"
      elif [ "$verify_rc" -eq 2 ]; then
        failed=1
        fail_reason="No verifyCommands defined for task"
        fail_log="$verify_log"
      elif [ "$verify_rc" -ne 0 ]; then
        failed=1
        fail_reason="Verification failed with exit code ${verify_rc}"
        fail_log="$verify_log"
      fi
    fi

    if [ "$failed" -eq 0 ]; then
      git add -A
      git reset -q HEAD -- "$STATE_DIR" 2>/dev/null || true
      if git diff --cached --quiet; then
        failed=1
        fail_reason="No stageable code changes after excluding ${STATE_DIR}"
      else
        local commit_msg short_sha
        commit_msg="feat(${task_id}): ${task_title}"
        if git commit -m "$commit_msg" >/dev/null; then
          short_sha="$(git rev-parse --short HEAD)"
          update_task_success "$task_id" "$next_attempt" "$short_sha"
          CONSECUTIVE_BLOCKED=0
          log_info "Task ${task_id} succeeded -> commit ${short_sha}"
        else
          failed=1
          fail_reason="git commit failed"
        fi
      fi
    fi

    if [ "$failed" -ne 0 ]; then
      log_warn "Task ${task_id} attempt ${next_attempt} failed: ${fail_reason}"
      rollback_working_tree "$base_commit"
      append_failure_progress "$task_id" "$next_attempt" "$fail_reason" "$fail_log"

      if [ "$next_attempt" -ge "$task_max_attempts" ]; then
        update_task_failure "$task_id" "$next_attempt" "blocked" "$fail_reason"
        CONSECUTIVE_BLOCKED=$((CONSECUTIVE_BLOCKED + 1))
        log_warn "Task ${task_id} marked blocked (consecutive blocked: ${CONSECUTIVE_BLOCKED}/${MAX_CONSECUTIVE_BLOCKED})"
        if [ "$CONSECUTIVE_BLOCKED" -ge "$MAX_CONSECUTIVE_BLOCKED" ]; then
          STOP_REASON="circuit_breaker_triggered"
          log_err "Circuit breaker triggered after ${CONSECUTIVE_BLOCKED} consecutive blocked tasks."
          break
        fi
      else
        update_task_failure "$task_id" "$next_attempt" "pending" "$fail_reason"
      fi
    fi
  done

  if [ "$ITERS_RUN" -ge "$MAX_ITERS" ] && [ "$STOP_REASON" = "interrupted" ]; then
    STOP_REASON="max_iters_reached"
  fi

  generate_report
}

main "$@"
