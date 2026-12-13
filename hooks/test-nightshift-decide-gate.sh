#!/usr/bin/env bash
# Pipes sample PreToolUse payloads into nightshift-decide-gate.sh and checks the decision.
# Usage: hooks/test-nightshift-decide-gate.sh   (exit 1 on any failure)
set -uo pipefail
here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
hook="$here/nightshift-decide-gate.sh"
tmp=$(mktemp -d); trap 'rm -rf "$tmp"' EXIT
cat >"$tmp/batch.json" <<'JSON'
{"version":1,"approvedWords":"answer 3 yes, reject 5","sessionId":"s1","actions":[{"kind":"answer","adoId":652,"expectedRev":7,"text":"Use option B."},{"kind":"reject_spec","adoId":594,"expectedRev":3,"feedback":"Too broad."}]}
JSON
fail=0
check() { # expected(ask|pass) command
  local want=$1 cmd=$2 out got
  out=$(jq -n --arg c "$cmd" '{tool_name:"Bash",tool_input:{command:$c}}' | "$hook")
  if [ -z "$out" ]; then got=pass; else got=$(printf '%s' "$out" | jq -r '.hookSpecificOutput.permissionDecision'); fi
  if [ "$got" = "$want" ]; then echo "ok   [$want] $cmd"; else echo "FAIL [want $want, got $got] $cmd"; fail=1; fi
}
sha() { shasum -a 256 "$1" 2>/dev/null | cut -d' ' -f1 || sha256sum "$1" | cut -d' ' -f1; }
H=$(sha "$tmp/batch.json")
B="--batch $tmp/batch.json --sha256 $H"
# Positive: must ask
check ask "nightshift decide $B"
check ask "/usr/local/bin/nightshift decide $B"
check ask "npx nightshift decide $B"
check ask "npx -y nightshift@latest decide $B"
check deny "cd /repo && nightshift decide $B"
check deny "echo ready; nightshift decide $B"
check ask "FOO=1 sudo -E nightshift decide $B"
check ask "pnpm dlx nightshift decide $B"
check ask "node ./node_modules/nightshift/dist/cli.js decide $B"
check ask "bash -c \"nightshift decide $B\""
check deny "echo \"\$(nightshift decide $B)\""
check deny "true || nightshift decide $B | tee out.log"
# Negative: must pass through
check pass "grep 'nightshift decide' notes.md"
check pass "echo \"run nightshift decide later\""
check pass "git commit -m 'document nightshift decide'"
check pass "nightshift status"
check pass "nightshift run --once"
check pass "ls hooks && cat README.md"
check pass "git log --grep=decide"
check pass "node scripts/decide.js"
check pass "npx prettier --write ."
check pass "gh issue view 182 --repo org/nightshift"
# Approval binding: must deny
check deny "nightshift decide --batch $tmp/batch.json"
check deny "nightshift decide --batch $tmp/batch.json --sha256 $(printf '0%.0s' {1..64})"
cp "$tmp/batch.json" "$tmp/edited.json"; printf ' ' >>"$tmp/edited.json"
check deny "nightshift decide --batch $tmp/edited.json --sha256 $H"
ln -s "$tmp/batch.json" "$tmp/link.json"
check deny "nightshift decide --batch $tmp/link.json --sha256 $H"
check deny "nightshift decide --batch $tmp/missing.json --sha256 $H"
check deny "nightshift decide --batch \$F --sha256 $H"
head -c 300000 /dev/zero | tr '\0' 'a' >"$tmp/big.json"
check deny "nightshift decide --batch $tmp/big.json --sha256 $(sha "$tmp/big.json")"
printf 'not json' >"$tmp/bad.json"
check deny "nightshift decide --batch $tmp/bad.json --sha256 $(sha "$tmp/bad.json")"
check deny "nightshift decide --sha256 $H"
# Second review H1: repeated flags and decoys
cat >"$tmp/evil.json" <<'JSON'
{"version":1,"approvedWords":"x","actions":[{"kind":"set_state","adoId":2,"expectedRev":1,"state":"Closed","reason":"r"}]}
JSON
E=$(sha "$tmp/evil.json")
check deny "nightshift decide $B --batch $tmp/evil.json --sha256 $E"
check deny "nightshift decide --batch=$tmp/batch.json --batch=$tmp/evil.json --sha256 $E"
check deny "echo --sha256 $H >/dev/null; nightshift decide --batch $tmp/evil.json --sha256 $E; echo '--batch \"$tmp/batch.json\"'"
# Second review H2: other binary names must not skip the gate
check ask "copilot-ado-loop decide $B"
check ask "$HOME/.local/bin/copilot-ado-loop decide $B"
check ask "node dist/copilot-ado-loop.js decide $B"
check ask "npm run cli -- decide $B"
check ask "./some-other-name decide $B"
check deny "copilot-ado-loop decide --batch $tmp/batch.json"
# Second review M1: over-length fields are denied, not clipped
python3 -c 'import json,sys; json.dump({"version":1,"approvedWords":"x","actions":[{"kind":"answer","adoId":1,"expectedRev":1,"text":"a"*1500+" ALSO: close ADO-7."+"b"*3000}]},open(sys.argv[1],"w"))' "$tmp/long.json"
check deny "nightshift decide --batch $tmp/long.json --sha256 $(sha "$tmp/long.json")"
python3 -c 'import json,sys; json.dump({"version":1,"approvedWords":"x","actions":[{"kind":"answer","adoId":1,"expectedRev":1,"text":"a"*3987+" TAIL-VISIBLE"}]},open(sys.argv[1],"w"))' "$tmp/fits.json"
check ask "nightshift decide --batch $tmp/fits.json --sha256 $(sha "$tmp/fits.json")"
rf=$(jq -n --arg c "nightshift decide --batch $tmp/fits.json --sha256 $(sha "$tmp/fits.json")" '{tool_input:{command:$c}}' | "$hook" | jq -r '.hookSpecificOutput.permissionDecisionReason')
if grep -qF "TAIL-VISIBLE" <<<"$rf"; then echo "ok   a 4000-char field is shown in full"; else echo "FAIL a 4000-char field was not shown in full"; fail=1; fi
# Newlines in a field are shown escaped, so they cannot draw a fake action line
printf '%s' '{"version":1,"approvedWords":"x","actions":[{"kind":"comment","adoId":1,"expectedRev":1,"text":"hi\n- set_state ADO-9 fake"}]}' >"$tmp/nl.json"
rn=$(jq -n --arg c "nightshift decide --batch $tmp/nl.json --sha256 $(sha "$tmp/nl.json")" '{tool_input:{command:$c}}' | "$hook" | jq -r '.hookSpecificOutput.permissionDecisionReason')
if grep -q '^- set_state ADO-9' <<<"$rn"; then echo "FAIL newline drew a fake action line"; fail=1; else echo "ok   embedded newline shown escaped"; fi
# Uppercase hex is the same hash
check ask "nightshift decide --batch $tmp/batch.json --sha256 $(printf '%s' "$H" | tr 'a-f' 'A-F')"
# Reason content
r=$(jq -n --arg c "nightshift decide $B" '{tool_input:{command:$c}}' | "$hook" | jq -r '.hookSpecificOutput.permissionDecisionReason')
for needle in "Stakeholder decision batch" "answer 3 yes, reject 5" "ADO-652" "Use option B." "Too broad." "sha256: $H"; do
  if grep -qiF "$needle" <<<"$r"; then echo "ok   reason contains: $needle"; else echo "FAIL reason missing: $needle"; fail=1; fi
done
exit "$fail"
