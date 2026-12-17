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
N=0
new_session() { N=$((N + 1)); SID=sess-$N; WORK=$TMP/w$N; export CLARIFY_HOME=$TMP/c$N; unset CLAUDE_CODE_SESSION_ID; mkdir -p "$WORK" && cd "$WORK" || exit 2; }
say() { jq -cn --arg p "$1" --arg s "${2:-$SID}" --arg c "$WORK" '{hook_event_name: "UserPromptSubmit", session_id: $s, cwd: $c, prompt: $p}' | clarify hook prompt; }   # <prompt> [session]
ctx() { jq -r '.hookSpecificOutput.additionalContext // empty'; }
st() { jq -r "$1" "$CLARIFY_HOME/sessions/$SID/state.json"; }                 # <jq filter> on the state file
led() { jq -r "$1" "$CLARIFY_HOME/sessions/$SID/cycle-$(st .cycle).json"; }   # <jq filter> on the current ledger
c() { local cmd=$1; shift; clarify "$cmd" --session "$SID" "$@"; }            # <command> [args], payload on stdin

# Canned payloads (synthetic).
Q2='{"questions":[
 {"text":"Which pages should the footer change cover?","found":"the footer is defined once in the shared layout and overridden on 2 pages","why":"decides whether the two overrides are touched","options":[{"key":"a","text":"every page, overrides included","recommended":true},{"key":"b","text":"only pages that use the shared layout"}]},
 {"text":"What should happen to the old footer links?","why":"three of them point at pages that no longer exist","combinable":true,"options":[{"key":"a","text":"remove the dead ones","recommended":true},{"key":"b","text":"keep all and redirect the dead ones"},{"key":"c","text":"list them for me first"}]}]}'
QOPEN='{"questions":[{"text":"What should the empty state say?","why":"every new user sees it","open":true}]}'
A2='{"answers":[{"q":1,"said":"a","reading":"every page, overrides included"},{"q":2,"said":"a+c","reading":"remove the dead ones and list them"}]}'
asked() { new_session; say "Update the footer. ask me questions to clarify" >/dev/null; c ask <<<"$Q2" >/dev/null; }          # state ASKED
replied() { asked; say "1. a  2. a+c" >/dev/null; }                                                                          # state ANSWERING, nothing recorded yet
answered() { replied; c answer <<<"$A2" >/dev/null; }                                                                        # state ANSWERING, all answered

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

# ---- start: the store and the start of a cycle --------------------------------

test_start_trigger_arms_and_stores_the_prompt() {
  new_session; out=$(say "Update the footer. ask me questions to clarify"); eq $? 0 exit
  eq "$(st '.state + " " + .mode + " " + (.cycle|tostring) + " " + (.turn|tostring)')" "ARMED gate 1 1"
  eq "$(st .root)" "$WORK" root
  eq "$(led '.prompts[0] | .kind + "|" + .text')" "trigger|Update the footer. ask me questions to clarify"
  text=$(ctx <<<"$out")
  has "$text" "# clarify (cycle 1)"; has "$text" "Mode: Gate."; hasnt "$text" "Mode: Interview."; hasnt "$text" "{{"
  has "$text" "bash \"$PLUGIN/scripts/clarify\" ask --session $SID <<'CLARIFY_EOF'"
  is test "${#text}" -le 9500
  eq "$(cut -f3-5 "$CLARIFY_HOME/sessions/$SID/trace.tsv" | tr '\t' ' ')" "prompt:trigger IDLE ARMED"
  eq "$(ls "$CLARIFY_HOME/sessions/$SID" | grep -c tmp)" 0 "leftover temp files"
}
test_start_no_trigger_writes_nothing() {
  new_session; out=$(say "Update the footer."); eq $? 0 exit; eq "$out" "" output
  isnt test -e "$CLARIFY_HOME/sessions/$SID"
  has "$(c status)" "state: IDLE"
}
test_start_mode_and_flag_sections() {
  new_session; text=$(say "I'm new to this. interview me or proceed if nothing is open, ask me more" | ctx)
  has "$text" "Mode: Interview."; has "$text" "asked to be taught"; has "$text" "gave a go in advance"; has "$text" "asked for more questions"
  eq "$(st '.mode + " " + ([.flags[]] | map(tostring) | join(",")) + " " + (.more_pending|tostring)')" "interview true,true,true true"
  is test "${#text}" -le 9500
}
test_start_prompt_is_stored_byte_for_byte() {   # Review Focus 1
  new_session; p=$(printf 'say "hi" and `ls` and $(whoami) \\n literal\nบรรทัดสอง 🙂\tend. ask me questions to clarify')
  say "$p" >/dev/null; eq "$(led '.prompts[0].text')" "$p" "stored prompt"
}
test_start_very_long_prompt() {   # Review Focus 5
  new_session; long=$(head -c 50000 /dev/zero | tr '\0' 'x')
  text=$(say "$long ask me questions to clarify" | ctx); eq "$(st .state)" ARMED; is test "${#text}" -le 9500
}
test_start_second_prompt_while_armed() {
  new_session; say "Update the footer. ask me questions to clarify" >/dev/null
  text=$(say "also keep the year, and push it without waiting" | ctx)
  eq "$(st '.state + " " + (.turn|tostring) + " " + (.flags.advance_go|tostring)')" "ARMED 2 true"
  has "$text" "still waiting for you to ask"; eq "$(led '.prompts | length')" 2
  eq "$(led '.prompts[1] | .kind + " " + (.advance_go|tostring)')" "other true"
}
test_start_release_ends_the_cycle() {
  new_session; say "Update the footer. ask me questions to clarify" >/dev/null
  text=$(say "skip the questions and just do it" | ctx); has "$text" "released the gate"
  eq "$(st .state)" IDLE; eq "$(led '.ended.how')" released
  out=$(say "clarify off"); eq "$out" "" "release with no cycle"
}
test_start_fails_open_on_bad_input() {   # Review Focus 3
  new_session
  out=$(printf 'not json' | clarify hook prompt 2>&1); eq $? 0 exit; eq "$out" "" output; is test -s "$CLARIFY_HOME/fail.log"
  new_session   # a fresh data directory: the failure above would otherwise be announced by the next prompt
  out=$(jq -cn '{session_id: "../x", cwd: "/", prompt: "ask me questions to clarify"}' | clarify hook prompt 2>&1); eq $? 0 exit; eq "$out" "" output
  isnt test -e "$CLARIFY_HOME/x"; is test -s "$CLARIFY_HOME/fail.log"
}
test_start_damaged_state_is_announced_on_the_next_prompt() {   # Review Focus 3
  new_session; say "Update the footer. ask me questions to clarify" >/dev/null
  printf '{"v":1,"sta' >"$CLARIFY_HOME/sessions/$SID/state.json"
  out=$(say "hello"); eq $? 0 exit; eq "$out" "" "first prompt after the damage"
  out=$(say "hello again"); has "$(jq -r '.systemMessage' <<<"$out")" "the gate was unavailable 1 time(s)"; has "$(ctx <<<"$out")" "doctor"
  out=$(c status 2>&1); eq $? 2 exit; has "$out" "doctor"
}
test_start_without_jq_says_so() {
  new_session; mkdir -p "$TMP/nojq"   # every tool of /bin and /usr/bin except jq (macOS ships /usr/bin/jq)
  for d in /bin /usr/bin; do for f in "$d"/*; do [ "${f##*/}" = jq ] || ln -sf "$f" "$TMP/nojq/${f##*/}"; done; done
  out=$(jq -cn '{session_id: "s", cwd: "/", prompt: "ask me questions to clarify"}' | PATH=$TMP/nojq "$BASH" "$CLARIFY_SH" hook prompt 2>&1)
  eq $? 0 exit; has "$out" '"systemMessage"'; has "$out" "jq"; is test -s "$CLARIFY_HOME/fail.log"
}
test_start_render_failure_saves_nothing() {   # Review Focus 3: no protocol text, no closed gate
  new_session; mkdir -p "$TMP/bare/scripts"; cp "$CLARIFY_SH" "$TMP/bare/scripts/clarify"   # no protocol.md beside it
  out=$(jq -cn --arg s "$SID" --arg c "$WORK" '{session_id: $s, cwd: $c, prompt: "ask me questions to clarify"}' | "$BASH" "$TMP/bare/scripts/clarify" hook prompt 2>&1)
  eq $? 0 exit; eq "$out" "" output
  isnt test -e "$CLARIFY_HOME/sessions/$SID"; is test -s "$CLARIFY_HOME/fail.log"
  say "ask me questions to clarify" >/dev/null   # the real script: a cycle at ARMED
  out=$(jq -cn --arg s "$SID" --arg c "$WORK" '{session_id: $s, cwd: $c, prompt: "also keep the year"}' | "$BASH" "$TMP/bare/scripts/clarify" hook prompt 2>/dev/null)
  eq "$(st '.state + " " + (.turn|tostring)')" "ARMED 1" "state after a failed render while armed"
  eq "$(led '.prompts | length')" 1 "ledger after a failed render while armed"
  jq -cn --arg s "$SID" --arg c "$WORK" '{session_id: $s, cwd: $c, prompt: "clarify off"}' | "$BASH" "$TMP/bare/scripts/clarify" hook prompt >/dev/null 2>&1
  eq "$(st .state)" ARMED "state after a failed render of a release"
}
test_start_prunes_old_sessions() {
  new_session; mkdir -p "$CLARIFY_HOME/sessions/old" "$CLARIFY_HOME/sessions/recent"
  touch -t 202601010000 "$CLARIFY_HOME/sessions/old"
  say "ask me questions to clarify" >/dev/null
  isnt test -e "$CLARIFY_HOME/sessions/old"; is test -d "$CLARIFY_HOME/sessions/recent"; is test -d "$CLARIFY_HOME/sessions/$SID"
}
test_start_protocol_command_and_sections() {
  new_session; has "$(c protocol)" "# clarify (cycle"; hasnt "$(c protocol)" "{{CMD}}"
  for s in core gate interview teach advance_go more reply armed waiting reask released notice; do is test -n "$(c protocol --section "$s")"; done
  out=$(c protocol --section nope 2>&1); eq $? 2 exit
}

# ---- ask: a round of questions ---------------------------------------------------

test_ask_prints_the_block_and_moves_to_asked() {
  new_session; say "Update the footer. ask me questions to clarify" >/dev/null
  out=$(c ask <<<"$Q2"); eq $? 0 exit
  eq "$out" "$(cat <<'EOF'
Questions (clarify 1, round 1)

1. Which pages should the footer change cover?
   Found: the footer is defined once in the shared layout and overridden on 2 pages
   Why it matters: decides whether the two overrides are touched
   (a) every page, overrides included  [recommended]
   (b) only pages that use the shared layout
2. What should happen to the old footer links? (options can be combined)
   Why it matters: three of them point at pages that no longer exist
   (a) remove the dead ones  [recommended]
   (b) keep all and redirect the dead ones
   (c) list them for me first

Reply like: 1. a   2. a+c   3. your own words. Ask back anything that is unclear.
EOF
)" block
  eq "$(st '.state + " " + (.round|tostring) + " " + (.asked_turn|tostring)')" "ASKED 1 1"
  eq "$(led '[.questions[] | (.n|tostring) + .status + (.shown|tostring)] | join(" ")')" "1open1 2open1"
  eq "$(c show)" "$out" "show prints the stored block"
}
test_ask_open_question_and_no_recommendation() {
  new_session; say "ask me questions to clarify" >/dev/null
  out=$(c ask <<'EOF'
{"questions":[{"text":"What should the empty state say?","why":"every new user sees it","open":true},
 {"text":"Tabs or spaces?","why":"sets the formatter","options":[{"key":"a","text":"tabs"},{"key":"b","text":"spaces"}],"no_recommendation":"the project has no existing style"}]}
EOF
)
  has "$out" "   (answer in your own words)"; has "$out" "   No recommendation: the project has no existing style"; hasnt "$out" "[recommended]"
}
test_ask_refuses_a_bad_round() {
  new_session; say "ask me questions to clarify" >/dev/null
  bad() { out=$(c ask <<<"$1" 2>&1); eq $? 1 "exit for: $2"; has "$out" "$2"; eq "$(st .state)" ARMED; }
  bad '{"questions":[]}' "1 to 7 questions"
  bad "$(jq -c '.questions = [range(8) | {text: "Q\(.)?", why: "w", open: true}]' <<<'{}')" "1 to 7 questions"
  bad '{"questions":[{"text":"No mark","why":"w","open":true}]}' 'question 1: text must end with "?"'
  bad '{"questions":[{"text":"Q?","open":true}]}' "question 1: why is missing"
  bad '{"questions":[{"text":"Q?","why":"w","options":[{"key":"a","text":"x","recommended":true}]}]}' "question 1: give 2 to 4 options, or open"
  bad '{"questions":[{"text":"Q?","why":"w","options":[{"key":"a","text":"x"},{"key":"c","text":"y"}],"no_recommendation":"r"}]}' "question 1: option keys must be a, b, c, d in order"
  bad '{"questions":[{"text":"Q?","why":"w","options":[{"key":"a","text":"x"},{"key":"b","text":"y"}]}]}' "question 1: mark one option recommended, or give no_recommendation"
  bad '{"questions":[{"text":"Q?","why":"w","options":[{"key":"a","text":"x","recommended":true},{"key":"b","text":"y","recommended":true}]}]}' "question 1: mark one option recommended"
  bad '{"questions":[{"text":"Q?","why":"w","options":[{"key":"a","text":"x","recommended":true},{"key":"b","text":"y"}],"no_recommendation":"r"}]}' "question 1: mark one option recommended, or give no_recommendation"
  bad 'not json' "not valid JSON"
}
test_ask_interview_takes_exactly_one_with_teaching() {
  new_session; say "interview me" >/dev/null
  out=$(c ask <<<"$Q2" 2>&1); eq $? 1 exit; has "$out" "exactly 1 question"
  out=$(c ask <<<"$QOPEN" 2>&1); eq $? 1 exit; has "$out" "question 1: explain and example are needed"
  out=$(c ask <<<'{"questions":[{"text":"Who reads the list?","why":"sets the layout","open":true,"explain":"Who the page is for.","example":"A club of ten people."}]}'); eq $? 0 exit
  has "$out" "   In plain words: Who the page is for."; has "$out" "   Example: A club of ten people."
  has "$out" 'Reply with a letter or your own words, or say "not sure yet". Ask back anything that is unclear.'
}
test_ask_again_in_the_same_turn_replaces_the_round() {   # Review Focus 2
  asked; c ask <<<"$QOPEN" >/dev/null
  eq "$(led '[.questions[].text] | join("|")')" "What should the empty state say?"
  eq "$(st '.state + " " + (.round|tostring)')" "ASKED 1"; has "$(c show)" "1. What should the empty state say?"
}
test_ask_and_show_in_the_wrong_state() {
  new_session; out=$(c ask <<<"$Q2" 2>&1); eq $? 1 exit
  has "$out" "clarify: 'ask' is not valid now (state IDLE). Next: nothing: no clarify cycle is active"
  out=$(c show 2>&1); eq $? 1 exit
}

# ---- reply: answers and the next round --------------------------------------------

test_reply_moves_to_answering_and_injects_the_steps() {
  asked; text=$(say "1. a  2. a+c" | ctx)
  eq "$(st '.state + " " + (.turn|tostring) + " " + (.answers_this_reply|tostring)')" "ANSWERING 2 0"
  has "$text" "the owner has replied. Open questions: 1, 2."; has "$text" "answer --session $SID <<'CLARIFY_EOF'"
  eq "$(led '.prompts[1] | .kind + "|" + .text')" "reply|1. a  2. a+c"
}
test_answer_records_readings_and_checks_the_words() {
  asked; say "1. a  2. a+c" >/dev/null
  out=$(c answer <<<"$A2"); eq $? 0 exit
  eq "$out" "$(printf 'Recorded 1: every page, overrides included\nRecorded 2: remove the dead ones and list them')"
  eq "$(led '[.questions[] | .status + ":" + .said] | join(" ")')" "answered:a answered:a+c"
  eq "$(st .answers_this_reply)" 2
  out=$(c answer <<<'{"answers":[{"q":1,"said":"every single page","reading":"x"}]}' 2>&1); eq $? 1 exit
  has "$out" "clarify: those words are not in the owner's message. It starts: \"1. a  2. a+c\""
  out=$(c answer <<<'{"answers":[{"q":9,"said":"a","reading":"x"}]}' 2>&1); eq $? 1 exit; has "$out" "question 9 is not open"
}
test_answer_with_awkward_owner_words() {   # Review Focus 1
  asked; r=$(printf '1. use "both" & `keep` $(it)\n2. ตามที่แนะนำ 🙂'); say "$r" >/dev/null
  c answer <<<"$(jq -cn '{answers: [{q: 1, said: "use \"both\" & `keep` $(it)", reading: "both"}, {q: 2, said: "ตามที่แนะนำ 🙂", reading: "the recommended one"}]}')" >/dev/null
  eq $? 0 exit; eq "$(led '.questions[0].said')" 'use "both" & `keep` $(it)'
}
test_answer_two_at_the_same_moment_are_both_kept() {   # Review Focus 2
  asked; say "1. a  2. a+c" >/dev/null
  c answer <<<'{"answers":[{"q":1,"said":"a","reading":"one"}]}' >/dev/null & c answer <<<'{"answers":[{"q":2,"said":"a+c","reading":"two"}]}' >/dev/null; wait
  eq "$(led '[.questions[].status] | join(" ")')" "answered answered"; eq "$(st .answers_this_reply)" 2
  isnt test -e "$CLARIFY_HOME/sessions/$SID/lock"
}
test_answer_takes_over_a_stale_lock() {   # a writer that died left its lock behind
  replied; d=$CLARIFY_HOME/sessions/$SID
  mkdir "$d/lock"; echo 1000000000 >"$d/lock/at"   # the lock's age is the time written in it: here, 2001
  out=$(c answer <<<"$A2"); eq $? 0 exit; has "$out" "Recorded 2"
  isnt test -e "$d/lock"; eq "$(ls "$d" | grep -c stale)" 0 "stale lock directories left"
}
test_lock_takeover_keeps_a_fresh_lock() {   # another waiter takes over and locks between our look and our move
  replied; d=$CLARIFY_HOME/sessions/$SID; m=$TMP/shim-fresh; mkdir -p "$m"
  mkdir "$d/lock"; echo 1000000000 >"$d/lock/at"
  # a mv that, the first time it moves the lock, makes that lock fresh just before
  printf '#!/bin/sh\ncase $1 in */lock) [ -e "%s/done" ] || { : >"%s/done"; date +%%s >"$1/at"; } ;; esac\nexec /bin/mv "$@"\n' "$m" "$m" >"$m/mv"
  chmod +x "$m/mv"; t=$(date +%s)
  out=$(PATH=$m:$PATH; c answer <<<"$A2" 2>&1); eq $? 2 exit; has "$out" "busy"
  at=; read -r at <"$d/lock/at"; is test "${at:-0}" -ge "$t"   # the fresh lock is still in place
  eq "$(ls "$d" | grep -c stale)" 0 "stale lock directories left"
  eq "$(led '[.questions[].status] | join(" ")')" "open open" "answers recorded without the lock"
}
test_lock_wait_is_bounded() {   # a stale lock that cannot be moved away: the wait still ends by itself
  replied; d=$CLARIFY_HOME/sessions/$SID; m=$TMP/shim-fail; mkdir -p "$m"
  mkdir "$d/lock"; echo 1000000000 >"$d/lock/at"
  printf '#!/bin/sh\ncase $1 in */lock) exit 1 ;; esac\nexec /bin/mv "$@"\n' >"$m/mv"; chmod +x "$m/mv"
  (PATH=$m:$PATH; exec "$BASH" "$CLARIFY_SH" answer --session "$SID" <<<"$A2" >"$TMP/out" 2>&1) & pid=$!
  n=0; while kill -0 "$pid" 2>/dev/null && [ "$n" -lt 100 ]; do sleep 0.1; n=$((n + 1)); done
  if kill -0 "$pid" 2>/dev/null; then kill "$pid"; wait "$pid" 2>/dev/null; no "the wait did not end within 10 s"; return; fi
  wait "$pid"; eq $? 2 exit; has "$(cat "$TMP/out")" "busy"
}
test_skipped_question_with_a_recommendation_is_assumed_at_the_next_round() {
  asked; say "1. b" >/dev/null; c answer <<<'{"answers":[{"q":1,"said":"b","reading":"only shared layout pages"}]}' >/dev/null
  out=$(c ask <<<"$QOPEN"); eq $? 0 exit
  eq "$(led '[.questions[] | (.n|tostring) + .status] | join(" ")')" "1answered 2assumed 3open"
  has "$out" "Questions (clarify 1, round 2)"; has "$out" "3. What should the empty state say?"; hasnt "$out" "2. What should happen"
}
test_skipped_open_question_is_shown_once_more() {   # it is parked by the playback: Task 6
  new_session; say "ask me questions to clarify" >/dev/null
  c ask <<<'{"questions":[{"text":"First?","why":"w","open":true},{"text":"Second?","why":"w","open":true}]}' >/dev/null
  say "1. red" >/dev/null; c answer <<<'{"answers":[{"q":1,"said":"red","reading":"red"}]}' >/dev/null
  out=$(c ask <<<'{"questions":[]}'); eq $? 0 exit; has "$out" "2. Second? (asked before)"; hasnt "$out" "1. First?"
  eq "$(led '[.questions[] | .status + (.shown|tostring) + (.round|tostring) + (.last_round|tostring)] | join(" ")')" "answered111 open212"
  eq "$(st '.state + " " + (.round|tostring)')" "ASKED 2"
  c ask <<<"$QOPEN" >/dev/null   # again in the same turn: only the new questions are replaced, the one shown again stays
  eq "$(led '[.questions[] | (.n|tostring) + .status + (.shown|tostring)] | join(" ")')" "1answered1 2open2 3open1"; has "$(c show)" "2. Second? (asked before)"
  c ask <<<'{"questions":[]}' >/dev/null; eq "$(led '[.questions[] | (.n|tostring) + .status + (.shown|tostring)] | join(" ")')" "1answered1 2open2"
}
test_reply_that_only_asks_back_shows_everything_again() {
  asked; say "what does option a of question 1 mean in practice?" >/dev/null
  out=$(c ask <<<'{"questions":[]}'); eq $? 0 exit
  has "$out" "1. Which pages should the footer change cover? (asked before)"; has "$out" "2. What should happen to the old footer links? (options can be combined) (asked before)"
  eq "$(led '[.questions[] | .status + (.shown|tostring)] | join(" ")')" "open1 open1"; eq "$(st '.state + " " + (.round|tostring)')" "ASKED 2"
}
test_carry_names_a_question_to_show_again() {
  asked; say "1. a  and what is a dead link?" >/dev/null; c answer <<<'{"answers":[{"q":1,"said":"a","reading":"every page"}]}' >/dev/null
  out=$(c ask <<<'{"carry":[2],"questions":[]}'); has "$out" "2. What should happen to the old footer links?"; eq "$(led '.questions[1].status')" open
  say "2. not sure yet" >/dev/null
  out=$(c answer <<<'{"answers":[{"q":2,"said":"not sure yet","park":true}]}'); eq "$out" "Parked 2"; eq "$(led '.questions[1].status')" parked
  out=$(c ask <<<'{"carry":[1],"questions":[]}' 2>&1); eq $? 1 exit; has "$out" "question 1 cannot be carried"
  c ask <<<'{"carry":[2],"questions":[]}' >/dev/null; eq "$(led '.questions[1].status')" open "a parked question can be shown again"
  say "ask me more" >/dev/null; c ask <<<'{"carry":[2],"questions":[]}' >/dev/null
  eq "$(st '.state + " " + (.more_pending|tostring)')" "ASKED true" "more_pending after a round with no new question"
}
test_none_in_armed_and_with_more_pending() {
  new_session; say "Rename notes.txt. ask me questions to clarify" >/dev/null
  out=$(c none <<<"the request names the file and the new name"); eq $? 0 exit; eq "$out" "No questions: the request names the file and the new name"
  eq "$(st '.state + " " + (.none|tostring)')" "ARMED true"
  out=$(c none --reason "" 2>&1); eq $? 1 exit; has "$out" "a reason is needed"
  answered; say "ask me more" >/dev/null; eq "$(st '.state + " " + (.more_pending|tostring) + " " + (.answers_this_reply|tostring)')" "ANSWERING true 0"
  c none --reason "every remaining choice follows from the answers" >/dev/null; eq "$(st .more_pending)" false
}
test_reask_shows_the_open_questions_again() {
  asked; out=$(say "list the questions again"); text=$(ctx <<<"$out")
  eq "$(st '.state + " " + (.turn|tostring)')" "ASKED 2"; has "$text" "Output this block unchanged"; has "$text" "1. Which pages should the footer change cover?"
  eq "$(led '.prompts[1].kind')" reask; eq "$(c show)" "$(led .block)"
  out=$(c ask <<<"$QOPEN" 2>&1); eq $? 1 exit; has "$out" "(state ASKED)"   # a later turn than the one that asked
  new_session; say "ask me questions to clarify" >/dev/null   # a long round shown again still fits the cap (Review Focus 5)
  c ask <<<"$(jq -c '.questions = [range(7) | {text: (("long " * 300) + "\(.)?"), why: "w", open: true}]' <<<'{}')" >/dev/null
  text=$(say "ask me the questions again" | ctx); is test "${#text}" -le 9500; has "$text" "clarify show"
}
test_reask_with_a_failure_notice_stays_within_the_cap() {   # Review Focus 5: the cap counts the notice too
  new_session; say "ask me questions to clarify" >/dev/null
  c ask <<<"$(jq -c '.questions = [range(6) | {text: (("long " * 292) + "\(.)?"), why: "w", open: true}]' <<<'{}')" >/dev/null
  text=$(say "ask me the questions again" | ctx); is test "${#text}" -le 9500; has "$text" "5. long long"; hasnt "$text" "clarify show"
  printf 'not json' | clarify hook prompt >/dev/null   # a failure, announced by the next prompt
  text=$(say "ask me the questions again" | ctx); is test "${#text}" -le 9500
  has "$text" "clarify: the gate was unavailable 1 time(s)"; has "$text" "clarify show"
}
test_interview_answer_prints_decisions_every_five() {
  new_session; say "interview me" >/dev/null
  q() { c ask <<<"$(jq -cn --arg t "$1" '{questions: [{text: $t, why: "w", open: true, explain: "e", example: "x"}]}')" >/dev/null; }
  for i in 1 2 3 4 5; do
    q "Question $i?"; say "answer $i" >/dev/null
    out=$(c answer <<<"$(jq -cn --argjson q "$i" --arg s "answer $i" '{answers: [{q: $q, said: $s, reading: ("reading " + ($q|tostring))}]}')")
  done
  has "$out" "Decisions so far (clarify 1)"; has "$out" '5. reading 5 (you said "answer 5")'
  q "Question 6?"; say "not sure yet" >/dev/null; c answer <<<'{"answers":[{"q":6,"said":"not sure yet","park":true}]}' >/dev/null
  out=$(c ask <<<'{"carry":[6],"questions":[]}'); eq $? 0 exit; has "$out" "6. Question 6? (asked before)"
}
test_answer_and_none_in_the_wrong_state() {
  asked; out=$(c answer <<<"$A2" 2>&1); eq $? 1 exit
  has "$out" "clarify: 'answer' is not valid now (state ASKED). Next: output the question block (clarify show) and end the turn"
  out=$(c none --reason x 2>&1); eq $? 1 exit; has "$out" "(state ASKED)"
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
