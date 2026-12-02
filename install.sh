#!/bin/sh
set -eu

# Installer for the night-queue Agent Skill
# POSIX sh compatible (macOS, Linux, dash, ash, bash, zsh).

resolve_script_path() {
  _rsp_src="$1"
  while [ -L "$_rsp_src" ]; do
    _rsp_dir="$(cd -P "$(dirname "$_rsp_src")" && pwd)"
    _rsp_src="$(readlink "$_rsp_src")"
    case "$_rsp_src" in
      /*) ;;
      *) _rsp_src="${_rsp_dir}/${_rsp_src}" ;;
    esac
  done
  _rsp_dir="$(cd -P "$(dirname "$_rsp_src")" && pwd)"
  printf '%s/%s\n' "$_rsp_dir" "$(basename "$_rsp_src")"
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
  opencode        ~/.config/opencode/skills/night-queue
  all             All five directories above

Options:
  --dir <path>    Install into a custom skills directory (e.g. <repo>/.agents/skills)
  --copy          Copy files instead of creating a symlink (default: symlink)
  --force         Overwrite an existing non-symlink directory at the destination
  -h, --help      Show this help message and exit

Examples:
  ./install.sh all
  ./install.sh opencode
  ./install.sh codex --copy
  ./install.sh --dir /path/to/repo/.agents/skills
EOF
}

die() {
  printf 'Error: %s\n' "$*" >&2
  exit 1
}

strip_trailing_slash() {
  _sts_path="$1"
  while [ "$_sts_path" != "/" ] && [ "${_sts_path%/}" != "$_sts_path" ]; do
    _sts_path="${_sts_path%/}"
  done
  printf '%s\n' "$_sts_path"
}

install_to_base_dir() {
  _itbd_base_dir="$1"
  _itbd_dest="${_itbd_base_dir}/${SKILL_NAME}"
  if [ "$_itbd_base_dir" = "/" ]; then
    _itbd_dest="/${SKILL_NAME}"
  fi

  mkdir -p "$_itbd_base_dir"

  if [ -L "$_itbd_dest" ]; then
    rm -f "$_itbd_dest"
  elif [ -e "$_itbd_dest" ]; then
    if [ "$FORCE" -eq 1 ]; then
      rm -rf "$_itbd_dest"
    else
      die "Destination already exists and is not a symlink: ${_itbd_dest} (re-run with --force to replace)"
    fi
  fi

  if [ "$MODE" = "copy" ]; then
    cp -R "$SKILL_SRC" "$_itbd_dest"
    printf 'Copied:    %s -> %s\n' "$SKILL_SRC" "$_itbd_dest"
  else
    ln -s "$SKILL_SRC" "$_itbd_dest"
    printf 'Symlinked: %s -> %s\n' "$_itbd_dest" "$SKILL_SRC"
  fi
}

parse_args() {
  if [ "$#" -eq 0 ]; then
    usage
    exit 0
  fi

  while [ "$#" -gt 0 ]; do
    case "$1" in
      agents|codex|claude|gemini|opencode|all)
        TARGETS="${TARGETS} $1"
        shift
        ;;
      --dir)
        [ "$#" -ge 2 ] || die "--dir requires a path"
        [ -n "$2" ] || die "--dir cannot be empty"
        CUSTOM_DIR="$(strip_trailing_slash "$2")"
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
    die "Specify at least one target (agents, codex, claude, gemini, opencode, all) or --dir <path>"
  fi

  for _t in $TARGETS; do
    case "$_t" in
      agents)   install_to_base_dir "${HOME}/.agents/skills" ;;
      codex)    install_to_base_dir "${HOME}/.codex/skills" ;;
      claude)   install_to_base_dir "${HOME}/.claude/skills" ;;
      gemini)   install_to_base_dir "${HOME}/.gemini/skills" ;;
      opencode) install_to_base_dir "${HOME}/.config/opencode/skills" ;;
      all)
        install_to_base_dir "${HOME}/.agents/skills"
        install_to_base_dir "${HOME}/.codex/skills"
        install_to_base_dir "${HOME}/.claude/skills"
        install_to_base_dir "${HOME}/.gemini/skills"
        install_to_base_dir "${HOME}/.config/opencode/skills"
        ;;
    esac
  done

  if [ -n "$CUSTOM_DIR" ]; then
    install_to_base_dir "$CUSTOM_DIR"
  fi
}

main "$@"
