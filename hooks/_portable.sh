# Sourced by every hook script; not a hook itself and never registered. A no-op on macOS and
# Linux. On Windows (Git Bash / MSYS2 / Cygwin) it fixes the two things that break the hooks:
#
#   1. A native jq.exe writes CRLF line endings. `cmd=$(jq -r ...)` then carries a trailing
#      \r, and secret-output-guard.sh would re-run every Bash command with a stray carriage
#      return (`ls\r: command not found`). `jq -b` (binary mode) keeps LF.
#   2. A jq installed with winget is only on PATH for processes started after the install,
#      and Claude Code's hook processes inherit the app's environment from launch. Look in
#      the winget locations before giving up, so the hooks work without restarting the app.
case "${OSTYPE:-}" in
  msys* | cygwin*)
    if ! command -v jq >/dev/null 2>&1 && [ -n "${LOCALAPPDATA:-}" ]; then
      __winget=$(cygpath -u "$LOCALAPPDATA")/Microsoft/WinGet
      for __d in "$__winget"/Links "$__winget"/Packages/jqlang.jq_*; do
        if [ -x "$__d/jq.exe" ]; then PATH="$__d:$PATH"; break; fi
      done
      unset __winget __d
    fi
    jq() { command jq -b "$@"; }
    ;;
esac
