#!/usr/bin/env bash
#
# PreToolUse/Bash — keep subagents from changing history in a repo's main checkout.
#
# WHY
#   On 2026-12-12 a review subagent asked to "use a scratch worktree" ran
#   `git worktree add <dir> ; cd <dir> ; git merge pr/N`. The worktree add failed, the `;` chain
#   carried on, and the merge ran in the real main checkout of the application repo. The agent
#   undid it itself; nothing caught it. A subagent never needs to move HEAD or the index of a main
#   checkout: the main session owns branches, pulls and merges there (/feature-dev, /pr-merged),
#   and a subagent that needs its own checkout is started with isolation: "worktree".
#
# BEHAVIOUR
#   Acts only when the hook input carries `agent_id`, which Claude Code sets for calls made by a
#   subagent and omits for the main session (verified 2026-12-12). Main-session calls pass through.
#
#   For each simple command that runs git with a history- or index-changing subcommand
#   (merge rebase reset commit cherry-pick revert pull checkout switch stash am clean restore;
#   `stash list|show` are read-only and allowed), it works out the repo the command acts on and
#   denies the call when that repo is a MAIN checkout (git-dir == git-common-dir). Linked
#   worktrees, including the ones isolation: "worktree" creates, are allowed.
#
#   The repo is taken from `git -C <path>` when given, otherwise from the call's cwd. A `cd`
#   anywhere earlier in the same command makes the target unknowable without running the shell
#   (a `cd` that fails leaves the old directory, which is how the 2026-12-12 merge happened), so a
#   mutating git there is denied with a request to use `git -C <path>` instead. So is a target
#   that does not resolve to a repo, and `--git-dir` / `--work-tree`.
#
# KNOWN GAPS
#   - A command assembled at run time (`$CMD`, `eval "$x"`) cannot be seen.
#   - Plumbing (update-ref, read-tree, symbolic-ref) and aliases are not inspected.
#   - It does not stop file edits in a main checkout; the Write/Edit tools are a separate surface.
set -uo pipefail
. "$(dirname "${BASH_SOURCE[0]}")/_portable.sh" 2>/dev/null ||
  case "${OSTYPE:-}" in msys* | cygwin*) echo "$0: _portable.sh missing; jq output may carry CRLF" >&2 ;; esac
type -P jq >/dev/null 2>&1 || { printf '%s\n' '{"hookSpecificOutput":{"hookEventName":"PreToolUse","permissionDecision":"deny","permissionDecisionReason":"Blocked by subagent-git-guard: jq is not installed or not on PATH, so this guard cannot inspect the call and is failing closed. Ask the user to install jq, then retry."}}'; exit 0; }

input=$(cat)
agent=$(printf '%s' "$input" | jq -r '.agent_id // empty')
[ -n "$agent" ] || exit 0
cmd=$(printf '%s' "$input" | jq -r '.tool_input.command // empty')
[[ "$cmd" == *git* ]] || exit 0
cwd=$(printf '%s' "$input" | jq -r '.cwd // empty')
[ -n "$cwd" ] || cwd=$PWD

deny() {
  jq -n --arg r "Blocked by subagent-git-guard: $1 Subagents must not change history or the index in a repo's main checkout; the main session owns branches, pulls and merges there. If you need a checkout of your own, you should have been started with isolation: \"worktree\": run git in that worktree, without cd, or with git -C <worktree>. If this command was a mistake that already touched a main checkout, say so first in your report." \
    '{hookSpecificOutput:{hookEventName:"PreToolUse",permissionDecision:"deny",permissionDecisionReason:$r}}'
  exit 0
}

# Is <dir> inside a repo's main checkout? 0 = main, 1 = linked worktree, 2 = not a repo / unknown.
checkout_kind() {
  local d=$1 gd cd
  [ -d "$d" ] || return 2
  gd=$(git -C "$d" rev-parse --path-format=absolute --git-dir 2>/dev/null) || return 2
  cd=$(git -C "$d" rev-parse --path-format=absolute --git-common-dir 2>/dev/null) || return 2
  [ "$gd" = "$cd" ] && return 0 || return 1
}

expand_path() {
  local p=$1
  p=${p#\"}; p=${p%\"}; p=${p#\'}; p=${p%\'}
  case "$p" in "~") p=$HOME ;; "~/"*) p="$HOME/${p#\~/}" ;; esac
  case "$p" in /*) ;; *) p="$cwd/$p" ;; esac
  printf '%s' "$p"
}

saw_cd=0
# Split on shell separators. Quotes are kept, so `bash -c "cd x; git merge"` still yields its
# inner commands, while `grep "git merge" f` stays one segment whose command word is grep.
segments=$(printf '%s' "$cmd" | tr ';&|(){}`\n' '\n\n\n\n\n\n\n\n\n')
while IFS= read -r seg; do
  [ -n "${seg// /}" ] || continue
  read -r -a w <<<"$seg" || true
  n=${#w[@]}
  i=0
  while [ "$i" -lt "$n" ]; do
    word=${w[$i]#\"}; word=${word#\'}
    case "$word" in
      [A-Za-z_]*=* | sudo | env | command | exec | time | nohup | nice | then | do | else | if | '!' | bash | sh | zsh | -c | -lc | eval) i=$((i + 1)) ;;
      -*) i=$((i + 1)) ;;
      *) break ;;
    esac
  done
  [ "$i" -lt "$n" ] || continue
  base=${w[$i]#\"}; base=${base#\'}; base=${base##*/}
  case "$base" in
    cd | pushd) saw_cd=1; continue ;;
    git) ;;
    *) continue ;;
  esac
  i=$((i + 1))
  target="" opaque=0
  # Global options before the subcommand.
  while [ "$i" -lt "$n" ]; do
    case "${w[$i]}" in
      -C) target=$(expand_path "${w[$((i + 1))]:-}"); i=$((i + 2)) ;;
      -c) i=$((i + 2)) ;;
      --git-dir* | --work-tree*) opaque=1; [[ "${w[$i]}" == *=* ]] && i=$((i + 1)) || i=$((i + 2)) ;;
      -*) i=$((i + 1)) ;;
      *) break ;;
    esac
  done
  [ "$i" -lt "$n" ] || continue
  sub=${w[$i]%\"}; sub=${sub%\'}
  case "$sub" in
    merge | rebase | reset | commit | cherry-pick | revert | pull | checkout | switch | am | clean | restore) ;;
    stash)
      next=${w[$((i + 1))]:-}
      case "$next" in list | show) continue ;; esac ;;
    *) continue ;;
  esac
  [ "$opaque" -eq 0 ] || deny "\`git $sub\` with --git-dir/--work-tree cannot be checked."
  if [ -z "$target" ]; then
    [ "$saw_cd" -eq 0 ] || deny "\`git $sub\` follows a cd in the same command, so its repo cannot be known in advance (a cd that fails leaves you in the old directory). Run it as git -C <path> $sub, or as a separate command."
    target=$cwd
  fi
  checkout_kind "$target"
  case $? in
    0) deny "\`git $sub\` would run in the main checkout at $target." ;;
    1) : ;;
    *) deny "\`git $sub\` targets $target, which is not a git repo that this guard can resolve." ;;
  esac
done <<<"$segments"
exit 0
