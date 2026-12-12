#!/usr/bin/env bash
#
# PreToolUse/Bash — force a Stakeholder prompt for every `nightshift decide` batch.
#
# WHY
#   The loop drops every agent-signed comment as a decision, because ADO and GitHub attribute
#   agent writes to the Stakeholder and the signature is the only thing that tells them apart.
#   `nightshift decide --batch <file>` is the sanctioned way to relay a decision made in a
#   session: the daemon posts it with provenance and then treats it as the Stakeholder's own
#   words. That makes the command the one place an agent could invent an approval, so a human
#   must read and approve each batch. This hook is that gate.
#
# BEHAVIOUR
#   Returns permissionDecision "ask" with a reason that says this is a Stakeholder decision
#   batch and, when the batch file is readable, prints every action in full so the prompt
#   itself carries what is being approved. Anything that is not a `nightshift decide`
#   invocation passes through untouched (no output, exit 0).
#
#   Recognised: `nightshift decide`, a path to the binary, `npx|bunx|pnpm dlx|yarn dlx|
#   npm exec nightshift decide`, `node <path containing nightshift> ... decide`, env-var and
#   sudo/env/time prefixes, and any of these after `&&`, `||`, `;`, `|`, a newline, inside
#   `$(...)` or backticks, or inside `bash -c` / `sh -c` / `eval`.
#   Not recognised (by design): the text appearing inside a quoted string, such as
#   `grep "nightshift decide" notes.md` or `echo 'nightshift decide'`.
#
# SCOPE AND KNOWN GAPS
#   - Not skipped for NIGHTSHIFT_AGENT_SESSION: a loop stage run must never relay a decision,
#     and with nobody to answer the prompt an "ask" is denied in a `-p` run.
#   - "ask" is documented to prompt in auto mode. Under bypassPermissions the docs do not say a
#     hook "ask" prompts; they say an explicit `ask` PERMISSION RULE does. Register the rule in
#     hooks/README.md alongside this hook so the gate holds in every mode.
#   - The batch is read at prompt time. A file edited between approval and execution is not
#     detected; the daemon-side validation and the 0600 inbox are the backstop there.
#   - A command line assembled at run time (`$CMD`, `eval "$x"` with a variable) cannot be seen.
set -uo pipefail
# Windows (Git Bash) jq fixes; a no-op elsewhere.
. "$(dirname "${BASH_SOURCE[0]}")/_portable.sh" 2>/dev/null ||
  case "${OSTYPE:-}" in msys* | cygwin*) echo "$0: _portable.sh missing; jq output may carry CRLF" >&2 ;; esac
# Fail closed without jq: with no jq the payload reads as empty and the gate would allow the call.
type -P jq >/dev/null 2>&1 || { printf '%s\n' '{"hookSpecificOutput":{"hookEventName":"PreToolUse","permissionDecision":"deny","permissionDecisionReason":"Blocked by nightshift-decide-gate: jq is not installed or not on PATH, so this gate cannot inspect the call and is failing closed. Ask the user to install jq themselves (macOS: brew install jq; Windows: winget install jqlang.jq), then retry."}}'; exit 0; }

input=$(cat)
cmd=$(printf '%s' "$input" | jq -r '.tool_input.command // empty')
[ -n "$cmd" ] || exit 0
# Cheap exit for the overwhelming majority of Bash calls.
[[ "$cmd" == *decide* ]] || exit 0

SP='[[:space:]]'

# Does one simple command (already split on separators, quotes blanked) run `nightshift decide`?
is_decide_segment() {
  local -a w=()
  read -r -a w <<<"$1"
  local i=0 n=${#w[@]} base
  # Skip leading assignments and transparent prefixes.
  while [ "$i" -lt "$n" ]; do
    case "${w[$i]}" in
      [A-Za-z_]*=* | sudo | env | command | exec | time | nohup | nice | then | do | else | if | '!') i=$((i + 1)) ;;
      -*) # options of the prefix just skipped (sudo -E, env -i, nice -n ...)
        i=$((i + 1)) ;;
      *) break ;;
    esac
  done
  [ "$i" -lt "$n" ] || return 1
  base="${w[$i]##*/}"
  i=$((i + 1))
  case "$base" in
    nightshift | nightshift.js | nightshift.mjs | nightshift.cjs)
      : ;;
    npx | bunx | pnpx | pnpm | yarn | npm | bun | node | tsx | ts-node | deno)
      # Runner: find the nightshift entry point among the words, then require `decide` after it.
      local found=0 j
      for ((j = i; j < n; j++)); do
        if [ "$found" -eq 0 ]; then
          case "${w[$j]}" in
            *nightshift*) found=1 ;;
          esac
        fi
      done
      [ "$found" -eq 1 ] || return 1
      # Drop everything up to and including the nightshift word.
      while [ "$i" -lt "$n" ]; do
        case "${w[$i]}" in
          *nightshift*) i=$((i + 1)); break ;;
        esac
        i=$((i + 1))
      done
      ;;
    *) return 1 ;;
  esac
  # Global flags may sit between the binary and the subcommand.
  while [ "$i" -lt "$n" ] && [[ "${w[$i]}" == -* ]]; do i=$((i + 1)); done
  [ "$i" -lt "$n" ] && [ "${w[$i]}" = "decide" ]
}

matched=0

# 1. Wrappers that run a string as shell: scan the whole string. Over-matching only costs a prompt.
if [[ "$cmd" =~ (^|[\;\&\|\(\`]|$SP)(bash|sh|zsh|dash|eval)($SP+-[A-Za-z]+)*$SP+[^\;\&\|]*nightshift[^\;\&\|\"\']*$SP+decide($SP|[\"\'\;\&\|\)]|$) ]]; then
  matched=1
# 2. Command substitution inside double quotes survives quote-blanking below, so look for it first.
elif [[ "$cmd" =~ (\$\(|\`)$SP*[^\)\`]*nightshift[^\)\`]*$SP+decide($SP|[\)\`]|$) ]]; then
  matched=1
fi

if [ "$matched" -eq 0 ]; then
  # Blank quoted strings so a mention of the command inside text does not count, then split into
  # simple commands. Perl picks whichever quote opens first; without perl keep the raw text and
  # accept over-matching.
  if type -P perl >/dev/null 2>&1; then
    blanked=$(printf '%s' "$cmd" | perl -0pe 's/"(?:\\.|[^"\\])*"|\x27[^\x27]*\x27/""/g')
  else
    blanked="$cmd"
  fi
  segments=$(printf '%s' "$blanked" | tr ';&|(){}`\n' '\n\n\n\n\n\n\n\n\n')
  while IFS= read -r seg; do
    [ -n "${seg// /}" ] || continue
    if is_decide_segment "$seg"; then matched=1; break; fi
  done <<<"$segments"
fi

[ "$matched" -eq 1 ] || exit 0

# Pull the --batch path out of the original command so the prompt can show the batch itself.
batch=""
if [[ "$cmd" =~ --batch[=[:space:]]+\"([^\"]+)\" ]] || [[ "$cmd" =~ --batch[=[:space:]]+\'([^\']+)\' ]] \
  || [[ "$cmd" =~ --batch[=[:space:]]+([^[:space:]\;\&\|\)]+) ]]; then
  batch="${BASH_REMATCH[1]}"
fi
case "$batch" in "~/"*) batch="$HOME/${batch#\~/}" ;; esac

reason="NIGHTSHIFT STAKEHOLDER DECISION BATCH. This command records decisions that the loop will treat as the Stakeholder's own words, and acts on them. Read the batch below before approving; approve only if every action is what you decided. If it is not, deny."

body=""
if [ -n "$batch" ] && [[ "$batch" != *'$'* ]] && [ -r "$batch" ]; then
  # Render at most 12000 bytes of the file: enough for any real batch, bounded for a hostile one.
  body=$(head -c 12000 "$batch" | jq -r '
      def clip: if length > 1500 then .[0:1500] + " ...[truncated]" else . end;
      "Your approved words (verbatim): " + ((.approvedWords // "(missing)") | tostring | clip),
      "Session: " + ((.sessionId // "(none)") | tostring),
      ((.actions // [])[] | "\n- " + (.kind // "?" | tostring) + " ADO-" + (.adoId | tostring)
        + (if .expectedRev != null then " (expectedRev " + (.expectedRev | tostring) + ")" else "" end)
        + (if .state then "\n  state: " + (.state | tostring) else "" end)
        + (if .reason then "\n  reason: " + (.reason | tostring | clip) else "" end)
        + (if .text then "\n  text: " + (.text | tostring | clip) else "" end)
        + (if .feedback then "\n  feedback: " + (.feedback | tostring | clip) else "" end))
    ' 2>/dev/null) || body=""
fi

if [ -n "$body" ]; then
  reason="$reason"$'\n\n'"Batch file: $batch"$'\n'"$body"
elif [ -n "$batch" ]; then
  reason="$reason"$'\n\n'"Batch file: $batch (could not be read or parsed here; open it and read it in full before approving)."
else
  reason="$reason"$'\n\n'"No --batch file was found in the command; read the full command above before approving."
fi

jq -n --arg reason "$reason" \
  '{hookSpecificOutput:{hookEventName:"PreToolUse",permissionDecision:"ask",permissionDecisionReason:$reason}}'
exit 0
