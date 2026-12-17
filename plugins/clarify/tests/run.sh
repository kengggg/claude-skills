#!/usr/bin/env bash
# Tests for scripts/clarify. They run in a sealed HOME and PATH, in throwaway
# directories, so they never touch your real ~/.clarify or your projects.
# Needs bash and jq.
#
#   bash tests/run.sh               every test
#   bash tests/run.sh gate stop     only the tests whose name contains "gate" or "stop"
#   /bin/bash tests/run.sh          the same, on the bash 3.2 that macOS ships

set -u
HERE=$(cd "$(dirname "$0")" && pwd)
PLUGIN=$(cd "$HERE/.." && pwd)
ROOT=$(cd "$PLUGIN/../.." && pwd)
CLARIFY_SH=$PLUGIN/scripts/clarify

# ---- a sealed environment ---------------------------------------------------

TMP=$(mktemp -d "${TMPDIR:-/tmp}/clarify-test.XXXXXX") || exit 2
TMP=$(cd "$TMP" && pwd -P)
trap 'rm -rf "$TMP"' EXIT
mkdir -p "$TMP/bin" "$TMP/home"
for c in jq; do
  p=$(command -v "$c") || { echo "the tests need $c on PATH"; exit 2; }
  printf '#!/bin/sh\nexec "%s" "$@"\n' "$p" >"$TMP/bin/$c"; chmod +x "$TMP/bin/$c"
done
PATH=$TMP/bin:/usr/bin:/bin

for v in $(env | sed -n 's/^\(CLARIFY_[A-Z_]*\)=.*/\1/p'); do unset "$v"; done
unset CLAUDE_CODE_SESSION_ID CLAUDE_PLUGIN_ROOT CLAUDE_CONFIG_DIR
export HOME=$TMP/home

clarify() { "$BASH" "$CLARIFY_SH" "$@"; }

# ---- assertions ---------------------------------------------------------------

CHECKS=0; FAILS=0; NAME=""
no()    { FAILS=$((FAILS + 1)); echo "FAIL  $NAME: $*"; }
eq()    { CHECKS=$((CHECKS + 1)); [ "$1" = "$2" ] || no "${3:-value} is '$1', want '$2'"; }
has()   { CHECKS=$((CHECKS + 1)); case $1 in *"$2"*) ;; *) no "no '$2' in: $1" ;; esac; }
hasnt() { CHECKS=$((CHECKS + 1)); case $1 in *"$2"*) no "unwanted '$2' in: $1" ;; esac; }
is()    { CHECKS=$((CHECKS + 1)); "$@" || no "not true: $*"; }
isnt()  { CHECKS=$((CHECKS + 1)); if "$@"; then no "should not hold: $*"; fi; }

# ---- scaffold -----------------------------------------------------------------

test_scaffold_manifests_are_valid() {
  eq "$(jq -r '.name' "$ROOT/.claude-plugin/marketplace.json")" kengggg
  eq "$(jq -r '.plugins[0] | .name + " " + .source' "$ROOT/.claude-plugin/marketplace.json")" "clarify ./plugins/clarify"
  eq "$(jq -r '.name + " " + (.license // "")' "$PLUGIN/.claude-plugin/plugin.json")" "clarify MIT"
  eq "$(jq -r '.version // "none"' "$PLUGIN/.claude-plugin/plugin.json")" none
  eq "$(jq -r '.hooks | keys | join(",")' "$PLUGIN/hooks/hooks.json")" "PreToolUse,Stop,UserPromptSubmit"
  eq "$(jq -r '.hooks.PreToolUse[0].matcher' "$PLUGIN/hooks/hooks.json")" 'Bash|Edit|Write|MultiEdit|NotebookEdit|mcp__.*'
  for e in UserPromptSubmit:prompt PreToolUse:tool Stop:stop; do
    eq "$(jq -r --arg e "${e%:*}" '.hooks[$e][0].hooks[0] | .type + " " + .command' "$PLUGIN/hooks/hooks.json")" "command bash \"\${CLAUDE_PLUGIN_ROOT}/scripts/clarify\" hook ${e#*:}"
  done
}
test_scaffold_usage_and_unknown_command() {
  out=$(clarify 2>&1); eq $? 2 exit; has "$out" "usage: clarify"
  out=$(clarify frobnicate 2>&1); eq $? 2 exit; has "$out" "unknown command"
  is test -x "$CLARIFY_SH"
}
test_scaffold_unknown_hook_is_silent() { out=$(echo '{}' | clarify hook nonsense 2>&1); eq $? 0 exit; eq "$out" "" output; }
test_scaffold_sections_are_in_order() {
  eq "$(grep -o '^# ==== [a-z: ]*' "$CLARIFY_SH" | tr '\n' '|')" "# ==== tables|# ==== store|# ==== machine|# ==== render|# ==== adapter: claude code|# ==== end adapter|# ==== commands|"
}

# ---- classify -----------------------------------------------------------------

test_classify_fixture_table() {
  n=0
  while IFS=$'\t' read -r trig mode flags rel reask prompt; do
    case $trig in \#*|'') continue ;; esac
    n=$((n + 1)); got=$(printf '%b' "$prompt" | clarify classify)
    eq "$(jq -r 'if .trigger then "yes" else "no" end' <<<"$got")" "$trig" "trigger of [$prompt]"
    eq "$(jq -r 'if .release then "yes" else "no" end' <<<"$got")" "$rel" "release of [$prompt]"
    eq "$(jq -r 'if .reask then "yes" else "no" end' <<<"$got")" "$reask" "reask of [$prompt]"
    [ "$trig" = yes ] || continue
    eq "$(jq -r '.mode' <<<"$got")" "$mode" "mode of [$prompt]"
    eq "$(jq -r '[.flags | to_entries[] | select(.value) | .key] | join(",") | if . == "" then "-" else . end' <<<"$got")" "$flags" "flags of [$prompt]"
  done <"$HERE/fixtures/prompts.tsv"
  is test "$n" -ge 60
}
test_classify_long_prompt_and_empty_prompt() {
  long=$(head -c 50000 /dev/zero | tr '\0' 'x')
  eq "$(printf '%s\nask me questions to clarify' "$long" | clarify classify | jq -r .trigger)" true "50,000 characters then the phrase"
  eq "$(printf '' | clarify classify | jq -c '[.trigger, .release, .reask]')" "[false,false,false]" "empty prompt"
}

# ---- run ----------------------------------------------------------------------

ran=0
for f in $(declare -F | awk '{print $3}' | grep '^test_'); do
  if [ $# -gt 0 ]; then
    hit=0
    for w in "$@"; do case $f in *"$w"*) hit=1 ;; esac; done
    [ "$hit" -eq 1 ] || continue
  fi
  NAME=${f#test_}; before=$FAILS
  $f
  ran=$((ran + 1))
  [ "$FAILS" -eq "$before" ] && echo "ok    $NAME"
done
echo
echo "$ran tests, $CHECKS checks, $FAILS failed (bash $BASH_VERSION)"
[ "$FAILS" -eq 0 ] && [ "$ran" -gt 0 ]
