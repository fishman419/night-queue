#!/usr/bin/env bash
set -euo pipefail

# Installer for the night-queue Agent Skill
# Compatible with macOS (Bash 3.2+) and Linux.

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
REPO_DIR="$(dirname "$SCRIPT_PATH")"
SKILL_NAME="night-queue"
SKILL_SRC="${REPO_DIR}/skills/${SKILL_NAME}"

MODE="symlink"
FORCE=0
CUSTOM_DIR=""
TARGETS=""

usage() {
  cat <<'EOF'
Usage: install.sh [TARGET] [OPTIONS]

Install the night-queue skill into one or more agent skills directories.

Targets:
  agents          ~/.agents/skills/night-queue
  codex           ~/.codex/skills/night-queue
  claude          ~/.claude/skills/night-queue
  gemini          ~/.gemini/skills/night-queue
  all             All four directories above

Options:
  --dir <path>    Install into a custom skills directory (e.g. <repo>/.agents/skills)
  --copy          Copy files instead of creating a symlink (default: symlink)
  --force         Overwrite an existing non-symlink directory at the destination
  -h, --help      Show this help message and exit

Examples:
  ./install.sh all
  ./install.sh codex --copy
  ./install.sh --dir /path/to/repo/.agents/skills
EOF
}

die() {
  printf 'Error: %s\n' "$*" >&2
  exit 1
}

install_to_base_dir() {
  local base_dir="$1"
  local dest="${base_dir}/${SKILL_NAME}"

  mkdir -p "$base_dir"

  if [ -L "$dest" ]; then
    rm -f "$dest"
  elif [ -e "$dest" ]; then
    if [ "$FORCE" -eq 1 ]; then
      rm -rf "$dest"
    else
      die "Destination already exists and is not a symlink: ${dest} (re-run with --force to replace)"
    fi
  fi

  if [ "$MODE" = "copy" ]; then
    cp -R "$SKILL_SRC" "$dest"
    chmod +x "${dest}/scripts/run.sh"
    printf 'Copied:    %s -> %s\n' "$SKILL_SRC" "$dest"
  else
    ln -s "$SKILL_SRC" "$dest"
    printf 'Symlinked: %s -> %s\n' "$dest" "$SKILL_SRC"
  fi
}

parse_args() {
  if [ "$#" -eq 0 ]; then
    usage
    exit 0
  fi

  while [ "$#" -gt 0 ]; do
    case "$1" in
      agents|codex|claude|gemini|all)
        TARGETS="${TARGETS} $1"
        shift
        ;;
      --dir)
        [ "$#" -ge 2 ] || die "--dir requires a path"
        CUSTOM_DIR="$2"
        shift 2
        ;;
      --copy)
        MODE="copy"
        shift
        ;;
      --force)
        FORCE=1
        shift
        ;;
      -h|--help)
        usage
        exit 0
        ;;
      *)
        die "Unknown argument: $1 (use --help for usage)"
        ;;
    esac
  done
}

main() {
  parse_args "$@"

  [ -d "$SKILL_SRC" ] || die "Skill source directory not found: ${SKILL_SRC}"

  if [ -z "$TARGETS" ] && [ -z "$CUSTOM_DIR" ]; then
    die "Specify at least one target (agents, codex, claude, gemini, all) or --dir <path>"
  fi

  for t in $TARGETS; do
    case "$t" in
      agents) install_to_base_dir "${HOME}/.agents/skills" ;;
      codex)  install_to_base_dir "${HOME}/.codex/skills" ;;
      claude) install_to_base_dir "${HOME}/.claude/skills" ;;
      gemini) install_to_base_dir "${HOME}/.gemini/skills" ;;
      all)
        install_to_base_dir "${HOME}/.agents/skills"
        install_to_base_dir "${HOME}/.codex/skills"
        install_to_base_dir "${HOME}/.claude/skills"
        install_to_base_dir "${HOME}/.gemini/skills"
        ;;
    esac
  done

  if [ -n "$CUSTOM_DIR" ]; then
    install_to_base_dir "${CUSTOM_DIR%/}"
  fi
}

main "$@"
