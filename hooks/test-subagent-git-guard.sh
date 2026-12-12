#!/usr/bin/env bash
# Tests for subagent-git-guard.sh. Builds a throwaway repo with a main checkout and a linked
# worktree, then feeds the hook PreToolUse payloads. Run: bash hooks/test-subagent-git-guard.sh
set -uo pipefail
HOOK="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/subagent-git-guard.sh"
T=$(mktemp -d "${TMPDIR:-/tmp}/sgg-test.XXXXXX")
trap 'rm -rf "$T"' EXIT
MAIN="$T/main"; WT="$T/wt"; PLAIN="$T/plain"
git init -q -b main "$MAIN" && git -C "$MAIN" -c user.email=t@t -c user.name=t commit -q --allow-empty -m init
git -C "$MAIN" worktree add -q "$WT" -b side
mkdir -p "$PLAIN"

pass=0; fail=0
run() { # expect(deny|allow) agent(yes|no) cwd command
  local expect=$1 agent=$2 dir=$3 c=$4 payload out got
  if [ "$agent" = yes ]; then
    payload=$(jq -n --arg c "$c" --arg d "$dir" '{agent_id:"a1",agent_type:"general-purpose",cwd:$d,tool_name:"Bash",tool_input:{command:$c}}')
  else
    payload=$(jq -n --arg c "$c" --arg d "$dir" '{cwd:$d,tool_name:"Bash",tool_input:{command:$c}}')
  fi
  out=$(printf '%s' "$payload" | bash "$HOOK")
  if printf '%s' "$out" | grep -q '"deny"'; then got=deny; else got=allow; fi
  if [ "$got" = "$expect" ]; then pass=$((pass + 1)); else fail=$((fail + 1)); echo "FAIL: expected $expect, got $got | agent=$agent cwd=${dir#$T/} | $c"; fi
}

# Subagent in the main checkout: mutating git is denied.
run deny yes "$MAIN" 'git merge pr/1062'
run deny yes "$MAIN" 'git reset --hard HEAD~1'
run deny yes "$MAIN" 'git checkout -b x'
run deny yes "$MAIN" 'git pull --ff-only'
run deny yes "$MAIN" 'git stash'
run deny yes "$MAIN" 'git -c user.name=x commit -m y'
run deny yes "$MAIN" 'npm test && git commit -am wip'
run deny yes "$MAIN" 'bash -c "git rebase main"'
run deny yes "$MAIN" 'FOO=1 git switch main'
# The 2026-12-12 incident shape, and any cd before an untargeted mutating git.
run deny yes "$MAIN" "git worktree add $WT ; cd $WT ; git merge pr/1062"
run deny yes "$WT" "cd $WT && git merge x"
run deny yes "$WT" "(cd $WT; git commit -m x)"
# -C pointing at the main checkout, from anywhere.
run deny yes "$WT" "git -C $MAIN merge x"
run deny yes "$PLAIN" "git -C $MAIN reset --keep HEAD"
# Not resolvable.
run deny yes "$PLAIN" 'git commit -m x'
run deny yes "$WT" 'git --git-dir=/x/.git commit -m y'

# Subagent: allowed.
run allow yes "$WT" 'git commit -m x'
run allow yes "$WT" 'git merge origin/main'
run allow yes "$MAIN" "git -C $WT merge x"
run allow yes "$MAIN" 'git status -sb && git log --oneline -3 && git diff HEAD~1'
run allow yes "$MAIN" 'git fetch origin && git show origin/main:README.md'
run allow yes "$MAIN" 'git stash list'
run allow yes "$MAIN" "git worktree add $T/new -b n"
run allow yes "$MAIN" 'grep "git merge" notes.md'
run allow yes "$MAIN" 'echo done'
run allow yes "$MAIN" "cd $WT && git status"

# Main session: always passes through.
run allow no "$MAIN" 'git merge pr/1062'
run allow no "$MAIN" 'git checkout main && git pull origin main && git checkout -b feature/x'
run allow no "$MAIN" "cd $MAIN && git reset --hard"

echo "passed $pass, failed $fail"
[ "$fail" -eq 0 ]
