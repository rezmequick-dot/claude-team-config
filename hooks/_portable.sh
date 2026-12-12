# Sourced by every hook script; not a hook itself and never registered. A no-op on macOS and
# Linux. On Windows (Git Bash / MSYS2 / Cygwin) it fixes the two things that break the hooks:
#
#   1. A native jq.exe writes CRLF line endings. `$(...)` drops only the final \r, so every
#      other line of a multi-line value keeps one: secret-output-guard.sh would re-run
#      multi-line commands and heredocs with stray carriage returns. `jq -b` (binary mode)
#      keeps LF.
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
    # jq 1.6 has no -b and would reject every call ("Unknown arguments"), leaving each guard
    # with empty input and so allowing everything. Probe once; fall back to stripping \r.
    if command jq -b -n 1 >/dev/null 2>&1; then
      jq() { command jq -b "$@"; }
    else
      jq() { command jq "$@" | tr -d '\r'; }
    fi
    ;;
esac
