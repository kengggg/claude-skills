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
use() { # <tool> <tool_input json>: prints deny, allow or pass; the reason is in $TMP/reason
  local out; : >"$TMP/reason"
  out=$(jq -cn --arg t "$1" --argjson i "$2" --arg s "$SID" --arg c "$WORK" '{hook_event_name: "PreToolUse", session_id: $s, cwd: $c, tool_name: $t, tool_input: $i}' | clarify hook tool)
  [ -n "$out" ] || { echo pass; return; }
  jq -r '.hookSpecificOutput.permissionDecisionReason // ""' <<<"$out" >"$TMP/reason"; jq -r '.hookSpecificOutput.permissionDecision' <<<"$out"
}
sh_() { use Bash "$(jq -cn --arg c "$1" '{command: $c}')"; }                                  # <command>
edit() { use Edit "$(jq -cn --arg p "$1" '{file_path: $p, old_string: "a", new_string: "b"}')"; }   # <path>
stop() { # <last message> [stop_hook_active] [background_tasks json]: prints the exit code; the reason is in $TMP/err
  jq -cn --arg m "$1" --argjson a "${2:-false}" --argjson bg "${3:-[]}" --arg s "$SID" --arg c "$WORK" '{hook_event_name: "Stop", session_id: $s, cwd: $c, last_assistant_message: $m, stop_hook_active: $a, background_tasks: $bg}' | clarify hook stop >/dev/null 2>"$TMP/err"; echo $?
}

cmdline() { printf 'Run each clarify command as: bash "%s" <command> --session %s' "$CLARIFY_SH" "$SID"; }   # the last line of a deny reason

# Canned payloads (synthetic).
Q2='{"questions":[
 {"text":"Which pages should the footer change cover?","found":"the footer is defined once in the shared layout and overridden on 2 pages","why":"decides whether the two overrides are touched","options":[{"key":"a","text":"every page, overrides included","recommended":true},{"key":"b","text":"only pages that use the shared layout"}]},
 {"text":"What should happen to the old footer links?","why":"three of them point at pages that no longer exist","combinable":true,"options":[{"key":"a","text":"remove the dead ones","recommended":true},{"key":"b","text":"keep all and redirect the dead ones"},{"key":"c","text":"list them for me first"}]}]}'
QOPEN='{"questions":[{"text":"What should the empty state say?","why":"every new user sees it","open":true}]}'
A2='{"answers":[{"q":1,"said":"a","reading":"every page, overrides included"},{"q":2,"said":"a+c","reading":"remove the dead ones and list them"}]}'
P3='{"understood":["The footer changes on every page, including the two pages with their own footer."],
 "assumptions":["The copyright year stays generated at build time."],
 "steps":[{"text":"Edit the shared layout and the two overrides","risk":"low"},{"text":"Run the build and the link checker","risk":"low"},
          {"text":"Push the branch and open a pull request","risk":"high","reason":"publishes outside this machine","categories":["push","send"]}]}'
PLOW='{"understood":["Rename one file."],"assumptions":[],"steps":[{"text":"Rename the file","risk":"low"}]}'
asked() { new_session; say "Update the footer. ask me questions to clarify" >/dev/null; c ask <<<"$Q2" >/dev/null; }          # state ASKED
replied() { asked; say "1. a  2. a+c" >/dev/null; }                                                                          # state ANSWERING, nothing recorded yet
answered() { replied; c answer <<<"$A2" >/dev/null; }                                                                        # state ANSWERING, all answered
waiting() { answered; c playback <<<"$P3" >/dev/null; }                                                                       # state WAITING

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
  eq "$(jq -r '.hooks.PreToolUse[0].matcher' "$PLUGIN/hooks/hooks.json")" '^(Bash|Edit|Write|MultiEdit|NotebookEdit|mcp__.*)$'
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
  eq "$(edit "$WORK/a.txt")" pass "an edit after the release"; eq "$(sh_ "git push origin main")" pass "a push after the release"
  say "stop asking about the header and ask me questions to clarify the footer" >/dev/null; eq "$(st '.state + " " + (.cycle|tostring)')" "ARMED 2" "a trigger wins over a release in the same prompt"
  asked; say "1. a, and skip the questions from now on" >/dev/null; eq "$(st .state)" IDLE "a release inside a reply"; eq "$(led '.ended.how')" released
  out=$(say "clarify off"); eq "$out" "" "release with no cycle"
  waiting; say "go" >/dev/null; c go --quote go >/dev/null; say "clarify off" >/dev/null; has "$(c status)" "unlocked: none"   # a release from OPEN with something unlocked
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
  has "$(c protocol --section core)" 'Zero questions is a correct outcome: run `none` and go to step 5. Do not ask a question to confirm there is nothing to ask.'
  has "$(c protocol --section gate)" '0 questions: `none`; otherwise one round of 1 to 7.'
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
  text=$(say "ask me the questions again" | ctx); is test "${#text}" -le 9500; has "$text" "bash \"$CLARIFY_SH\" show --session $SID"
}
test_reask_with_a_failure_notice_stays_within_the_cap() {   # Review Focus 5: the cap counts the notice too
  new_session; say "ask me questions to clarify" >/dev/null
  c ask <<<"$(jq -c '.questions = [range(6) | {text: (("long " * 292) + "\(.)?"), why: "w", open: true}]' <<<'{}')" >/dev/null
  text=$(say "ask me the questions again" | ctx); is test "${#text}" -le 9500; has "$text" "5. long long"; hasnt "$text" "the block is long"
  printf 'not json' | clarify hook prompt >/dev/null   # a failure, announced by the next prompt
  text=$(say "ask me the questions again" | ctx); is test "${#text}" -le 9500
  has "$text" "clarify: the gate was unavailable 1 time(s)"; has "$text" "bash \"$CLARIFY_SH\" show --session $SID"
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

# ---- playback, go and drop ----------------------------------------------------------

test_playback_mixed_plan_waits_before_the_high_step() {
  answered; out=$(c playback <<<"$P3"); eq $? 0 exit
  eq "$out" "$(cat <<'EOF'
What I understood (clarify 1)
- The footer changes on every page, including the two pages with their own footer.

Decisions
1. every page, overrides included (you said "a")
2. remove the dead ones and list them (you said "a+c")

Assumptions (not asked; say if wrong)
- The copyright year stays generated at build time.

Plan
1. Edit the shared layout and the two overrides    low
2. Run the build and the link checker    low
3. Push the branch and open a pull request    HIGH: publishes outside this machine

Next: I will do the steps before step 3 now. High-risk steps waiting for your go: 3.
Reply "go" to approve them, or tell me what to change.
EOF
)" block
  eq "$(st '.state + " " + (.playback_turn|tostring) + " " + (.unlocked|join(","))')" "WAITING 2 "
}
test_playback_low_plan_opens_and_lists_none_and_assumed() {
  new_session; say "Rename notes.txt to NOTES.txt. ask me questions to clarify" >/dev/null
  out=$(c playback <<<"$PLOW" 2>&1); eq $? 1 exit; has "$out" "(state ARMED). Next: ask, or none then playback"
  c none --reason "the request names both file names" >/dev/null; out=$(c playback <<<"$PLOW"); eq $? 0 exit
  has "$out" "- none: no questions were needed (the request names both file names)"; has "$out" "$(printf 'Assumptions (not asked; say if wrong)\n- none')"
  has "$out" "Next: no step is high risk. I will carry out the plan now."; hasnt "$out" "Undecided"; eq "$(st .state)" OPEN
  asked; say "1. b" >/dev/null; c answer <<<'{"answers":[{"q":1,"said":"b","reading":"shared layout only"}]}' >/dev/null
  out=$(c playback <<<"$PLOW"); has "$out" "- Question 2 unanswered, took the recommended option: (a) remove the dead ones"
}
test_playback_named_advance_go_opens_only_the_named_category() {
  new_session; say "Update the footer and push the branch. ask me questions to clarify or proceed if none, you may push the branch without waiting" >/dev/null
  say "also keep the copyright line as it is" >/dev/null   # a second prompt of the cycle, with no advance go in it
  c none --reason "nothing is open" >/dev/null
  named=$(jq -c '.steps[2] |= (.categories = ["push"] | .named_quote = "you may push the branch")' <<<"$P3")
  out=$(c playback <<<"$(jq -c '.steps[2].named_quote = "keep the copyright line"' <<<"$named")" 2>&1); eq $? 1 "a named_quote from a prompt without an advance go"
  has "$out" "step 3: those words are not in an owner message that gave an advance go"; eq "$(st .state)" ARMED
  out=$(c playback <<<"$named"); eq $? 0 exit
  has "$out" '3. Push the branch and open a pull request    HIGH: publishes outside this machine (you named it: "you may push the branch")'
  has "$out" "Next: every high-risk step was named in your advance go. I will carry out the plan now."
  eq "$(st '.state + " " + (.unlocked|join(","))')" "OPEN push"; eq "$(led '.playbacks[-1].steps[2].confirmed')" named
  out=$(c playback <<<"$(jq -c '.steps[2].named_quote = "you may deploy it"' <<<"$named")" 2>&1); eq $? 1 exit; has "$out" "step 3: those words are not in an owner message that gave an advance go"
  new_session; say "Update the footer and push the branch. ask me questions to clarify" >/dev/null; c none --reason "nothing is open" >/dev/null
  out=$(c playback <<<"$(jq -c '.steps[2].named_quote = "push the branch"' <<<"$P3")" 2>&1); eq $? 1 exit; has "$out" "gave an advance go"   # no advance go in this cycle
}
test_playback_settles_what_is_still_open() {
  new_session; say "ask me questions to clarify" >/dev/null
  c ask <<<'{"questions":[{"text":"First?","why":"w","open":true},{"text":"Second?","why":"w","open":true}]}' >/dev/null
  say "1. red" >/dev/null; c answer <<<'{"answers":[{"q":1,"said":"red","reading":"red"}]}' >/dev/null
  out=$(c playback <<<"$PLOW" 2>&1); eq $? 1 exit; has "$out" "question 2 has no answer and no recommendation. Next: show it once more (clarify ask)"
  c ask <<<'{"questions":[]}' >/dev/null; say "nothing more to add" >/dev/null
  out=$(c playback <<<"$PLOW"); eq $? 0 exit; has "$out" "$(printf 'Undecided\n- 2. Second?')"; eq "$(led '.questions[1].status')" parked
  answered; say "ask me more" >/dev/null
  out=$(c playback <<<"$PLOW" 2>&1); eq $? 1 exit; has "$out" "the owner asked for more questions"; eq "$(st .state)" ANSWERING
  new_session; say "interview me" >/dev/null
  c ask <<<'{"questions":[{"text":"Who reads it?","why":"w","open":true,"explain":"e","example":"x"}]}' >/dev/null
  say "not sure yet" >/dev/null; c answer <<<'{"answers":[{"q":1,"said":"not sure yet","park":true}]}' >/dev/null
  out=$(c playback <<<"$PLOW" 2>&1); eq $? 1 exit; has "$out" "question 1 has no answer"   # a parked question is offered once more before an interview ends
}
test_playback_refuses_bad_steps() {
  answered; bad() { out=$(c playback <<<"$1" 2>&1); eq $? 1 "exit for: $2"; has "$out" "$2"; eq "$(st .state)" ANSWERING; }
  bad '{"understood":[],"steps":[{"text":"x","risk":"low"}]}' "understood is empty"
  bad '{"understood":["u"],"steps":[]}' "no steps"
  bad '{"understood":["u"],"steps":[{"text":"x","risk":"maybe"}]}' 'step 1: risk must be "low" or "high"'
  bad '{"understood":["u"],"steps":[{"text":"x","risk":"high","reason":"r"}]}' "step 1: a high-risk step needs a reason and at least one category"
  bad '{"understood":["u"],"steps":[{"text":"x","risk":"low","categories":["push"]}]}' "step 1: a low-risk step cannot have categories"
  bad '{"understood":["u"],"steps":[{"text":"x","risk":"high","reason":"r","categories":["publish"]}]}' 'step 1: unknown category "publish"'
}
test_go_needs_the_owners_words_after_the_playback() {
  waiting; out=$(c go --quote "1. a" 2>&1); eq $? 1 exit; has "$out" "the owner has not replied since the playback"
  say "ok, go ahead and push it" >/dev/null; eq "$(st .state)" WAITING
  out=$(c go --quote "go ahead and publish" 2>&1); eq $? 1 exit; has "$out" 'It starts: "ok, go ahead and push it"'
  out=$(c go --quote "Update the footer" 2>&1); eq $? 1 "exit of words from an earlier owner message"; has "$out" 'It starts: "ok, go ahead and push it"'
  out=$(c go --quote "o" 2>&1); eq $? 1 "exit of a one-character quote"; eq "$(st .state)" WAITING "state after a one-character quote"
  out=$(c go <<<"go ahead and push it"); eq $? 0 exit
  eq "$out" 'Go recorded (you said "go ahead and push it"). Confirmed steps: 3. Unlocked: push, send.'
  eq "$(st '.state + " " + (.unlocked|join(","))')" "OPEN push,send"; eq "$(led '.playbacks[-1].steps[2].confirmed')" go
  out=$(c go --quote "go" 2>&1); eq $? 1 exit; has "$out" "(state OPEN)"
}
test_go_with_awkward_owner_words() {   # Review Focus 1
  waiting; say 'ได้เลย `push` it "now" $(really)' >/dev/null
  c go <<<'ได้เลย `push` it "now" $(really)' >/dev/null; eq $? 0 exit; eq "$(st .state)" OPEN
}
test_playback_again_clears_an_earlier_go() {
  waiting; say "go" >/dev/null; c go --quote go >/dev/null; eq "$(st '.unlocked|join(",")')" "push,send"
  c playback <<<"$P3" >/dev/null; eq "$(st '.state + " " + (.unlocked|join(","))')" "WAITING "
  out=$(c go --quote go 2>&1); eq $? 1 exit; has "$out" "the owner has not replied since the playback"
  c ask <<<"$QOPEN" >/dev/null; eq "$(st '.state + " " + (.unlocked|join(","))')" "ASKED "
  out=$(c answer <<<"$A2" 2>&1); eq $? 1 exit
}
test_drop_only_after_an_owner_reply() {
  new_session; say "Update the footer. ask me questions to clarify" >/dev/null
  out=$(c drop --quote "Update the footer" 2>&1); eq $? 1 exit; has "$out" "(state ARMED)"
  asked; say "forget that, show me the build log instead" >/dev/null
  out=$(c drop --quote "Update the footer" 2>&1); eq $? 1 "drop with words from an earlier owner message"; eq "$(st .state)" ANSWERING
  out=$(c drop <<<"forget that"); eq $? 0 exit; has "$out" 'Dropped (you said "forget that"). The clarify cycle is over.'
  eq "$(st .state)" IDLE; eq "$(led '.ended.how')" dropped
  waiting; out=$(c drop --quote "1. a" 2>&1); eq $? 1 exit; has "$out" "the owner has not replied since the playback"
  asked; say "different topic: tidy the README. ask me questions to clarify" >/dev/null
  out=$(c drop --quote "different topic"); has "$out" "A new clarify cycle started"; eq "$(st '.state + " " + (.cycle|tostring)')" "ARMED 2"
}
test_drop_into_a_new_cycle_keeps_the_root() {   # the new cycle starts from the prompt dropped from
  asked; p='different topic: interview me about the README'; mkdir -p "$WORK/sub"
  WORK=$WORK/sub say "$p" >/dev/null   # sent from another directory
  out=$(c drop --quote "different topic"); eq $? 0 exit
  eq "$out" "Dropped (you said \"different topic\"). A new clarify cycle started from the owner's latest message: ask, or none then playback."
  eq "$(st '[.state, .cycle, .mode, .turn, .root] | map(tostring) | join(" ")')" "ARMED 2 interview 1 $WORK"
  eq "$(led '[.prompts[] | .kind + "|" + .text] | join(";")')" "trigger|$p"
  eq "$(jq -c '.ended | [.how, .quote]' "$CLARIFY_HOME/sessions/$SID/cycle-1.json")" '["dropped","different topic"]'
  eq "$(c status --trace)" "ARMED ASKED ANSWERING ARMED"
}
test_cycle_ends_and_a_second_cycle_starts() {
  new_session; say "Rename notes.txt. ask me questions to clarify" >/dev/null; c none --reason r >/dev/null; c playback <<<"$PLOW" >/dev/null
  out=$(say "thanks"); eq "$out" "" output; eq "$(st .state)" IDLE; eq "$(jq -r '.ended.how' "$CLARIFY_HOME/sessions/$SID/cycle-1.json")" completed
  say "Now the header. ask me questions to clarify" >/dev/null; eq "$(st '.state + " " + (.cycle|tostring)')" "ARMED 2"
  eq "$(c status --trace)" "ARMED OPEN IDLE ARMED"
  waiting; text=$(say "hmm, what would the pull request say?" | ctx); has "$text" "high-risk steps are waiting for the owner's go: 3."; eq "$(st .state)" WAITING
  say "start over. ask me questions to clarify" >/dev/null; eq "$(st '.state + " " + (.cycle|tostring)')" "ARMED 2"
  eq "$(jq -r '.ended.how' "$CLARIFY_HOME/sessions/$SID/cycle-1.json")" superseded
}
test_playback_and_go_are_recorded_in_the_ledger() {
  answered; out=$(c playback <<<"$(jq -c '.steps[2].categories = ["send", "push", "send"]' <<<"$P3")")
  eq "$(led '.playbacks[-1] | [.turn, (.steps | map([.n, .risk, .reason, .categories, .confirmed]))] | tojson')" \
    '[2,[[1,"low",null,[],null],[2,"low",null,[],null],[3,"high","publishes outside this machine",["push","send"],null]]]' steps
  eq "$(led .block_kind)" playback; eq "$(c show)" "$out" "show prints the playback"
  out=$(c go --quote "" <<<"go" 2>&1); eq $? 1 "exit of an empty --quote"; has "$out" "the owner's words are needed"
  say "$(printf 'yes,\ngo ahead')" >/dev/null; out=$(c go <<<"$(printf '  yes,\ngo ahead\n')"); eq $? 0 exit
  has "$out" '(you said "yes, go ahead")'; eq "$(led '.playbacks[-1].go | tojson')" '{"turn":3,"quote":"yes,\ngo ahead"}' go
  eq "$(cut -f3-6 "$CLARIFY_HOME/sessions/$SID/trace.tsv" | tail -n 3 | tr '\t' ' ')" "$(printf 'playback ANSWERING WAITING waiting: 3\nprompt:reply WAITING WAITING \ngo WAITING OPEN steps 3')" trace
}
test_status_prints_the_counts() {
  answered; out=$(c status)
  has "$out" "state: ANSWERING   cycle: 1   mode: gate   flags: none"; has "$out" "questions: 0 open, 2 answered, 0 assumed, 0 parked"; has "$out" "unlocked: none"
}
test_lifecycle_every_command_in_every_state() {   # the state-by-command table of the contract
  idle() { new_session; }
  armed() { new_session; say "Update the footer. ask me questions to clarify" >/dev/null; }
  opened() { waiting; say "go" >/dev/null; c go --quote go >/dev/null; }
  try() { # <state builder> <command> <wanted exit>
    $1; case $2 in
      ask) c ask <<<"$QOPEN" ;; answer) c answer <<<"$A2" ;; none) c none --reason r ;;
      playback) c playback <<<"$PLOW" ;; go) c go --quote go ;; drop) c drop --quote "1. a" ;;
    esac >/dev/null 2>&1; eq $? "$3" "$2 in $1"
  }
  #               ask answer none playback go drop
  set -- idle     1   1      1    1        1  1 \
         armed    0   1      0    1        1  1 \
         asked    0   1      1    1        1  1 \
         replied  0   0      0    0        1  0 \
         waiting  0   1      1    0        1  1 \
         opened   0   1      1    0        1  1
  while [ $# -gt 0 ]; do
    b=$1; i=2; for cmd in ask answer none playback go drop; do try "$b" "$cmd" "${!i}"; i=$((i + 1)); done; shift 7
  done
}

# ---- gate: the tool hook ----------------------------------------------------------

test_gate_fixture_table() {
  n=0
  while IFS=$'\t' read -r want cats kind val; do
    case $want in \#*|'') continue ;; esac
    n=$((n + 1)); val=$(printf '%b' "$val")
    got=$(jq -cn --arg k "$kind" --arg v "$val" '{kind: $k, command: $v, path: $v, name: $v, cwd: "/work", root: "/work"}' | clarify toolclass --tmpdir /var/folders/zz/T/ --home /home/u)
    eq "$(jq -r '.class + " " + (if (.categories | length) > 0 then (.categories | join(",")) else "-" end)' <<<"$got")" "$want $cats" "class of [$kind: $val]"
  done <"$HERE/fixtures/tools.tsv"
  is test "$n" -ge 215
}
test_gate_passes_everything_without_a_cycle() {
  new_session; eq "$(sh_ "git push origin main")" pass; eq "$(edit "$WORK/a.txt")" pass; isnt test -e "$CLARIFY_HOME/sessions/$SID"
}
test_gate_refuses_changes_while_questions_are_open() {
  new_session; say "Update the footer. ask me questions to clarify" >/dev/null
  eq "$(edit "$WORK/a.txt")" deny "a file in the working directory, which itself lies under temp (decision 14)"
  eq "$(cat "$TMP/reason")" "clarify: the clarify gate is closed until the playback. Ask the owner (clarify ask), or declare that nothing needs asking (clarify none) and play back (clarify playback).
$(cmdline)"
  hasnt "$(cat "$TMP/reason")" "questions are open"
  eq "$(sh_ "git commit -m wip")" deny; eq "$(sh_ "git push")" deny; eq "$(use mcp__mail__send_message '{}')" deny; eq "$(use mcp__docs__update_doc '{}')" deny
  eq "$(sh_ "git status -sb")" pass; eq "$(sh_ "rg footer src/")" pass; eq "$(use Read '{"file_path":"/work/a"}')" pass; eq "$(use mcp__drive__get_file_metadata '{}')" pass
  eq "$(use Write "$(jq -cn --arg p "${TMPDIR:-/tmp}/probe.py" '{file_path: $p, content: "x"}')")" pass "a scratch file under temp"
  c ask <<<"$Q2" >/dev/null; eq "$(edit "$WORK/a.txt")" deny; has "$(cat "$TMP/reason")" "the owner has not answered yet"
  say "1. a  2. a+c" >/dev/null; eq "$(edit "$WORK/a.txt")" deny; has "$(cat "$TMP/reason")" "the answers are not played back yet"
  has "$(cut -f3 "$CLARIFY_HOME/sessions/$SID/trace.tsv" | sort -u | tr '\n' ' ')" "tool:deny"
}
test_gate_dressed_up_changes_are_refused() {   # Review Focus 4
  new_session; say "Update the footer. ask me questions to clarify" >/dev/null
  eq "$(edit "/tmp/../$WORK/a.txt")" deny "temp path with .."
  for cmd in 'bash -c "git commit -m x"' 'cd site && git push' 'env X=1 git push' '/usr/bin/git push origin main' 'GIT_DIR=.git git commit -m x' 'echo x > notes.txt' 'find . -name "*.log" | xargs rm -rf'; do
    eq "$(sh_ "$cmd")" deny "[$cmd]"
  done
  self="bash \"$PLUGIN/scripts/clarify\""
  eq "$(sh_ "$self status --session $SID && git push")" deny "clarify then a chained push"
  eq "$(sh_ "$self status --session \$(git push)")" deny "a substitution in the arguments"
  eq "$(sh_ "$self status --session $SID; rm -rf build")" deny
  eq "$(sh_ "$(printf 'echo x # <<'"'"'E'"'"'\ngit push\nE')")" deny "a heredoc operator inside a comment"
  eq "$(sh_ "echo x <<'EO'F"$'\n'"EOF"$'\n'"git push"$'\n'"EO")" deny "a delimiter quoted in part"
  eq "$(sh_ "bash <<'E'"$'\n'"git push"$'\n'"E")" deny "a heredoc that bash runs"
  eq "$(sh_ "cat <<E |"$'\n'"git push"$'\n'"E"$'\n'"bash")" deny "a heredoc piped into bash"
  eq "$(sh_ "cat <<E"$'\n'"\$(git push)"$'\n'"E")" deny "an unquoted heredoc word lets the body expand"
  eq "$(sh_ "git commit -m \"\$(cat <<'E'"$'\n'"fix x)"$'\n'"\$(git push)"$'\n'"E"$'\n'")\"")" deny "a message heredoc whose body closes the substitution"
  has "$(tail -n 1 "$CLARIFY_HOME/sessions/$SID/trace.tsv" | cut -f6)" "push" "the deny names push"
}
test_gate_always_allows_the_clarify_script() {
  new_session; self="bash \"$PLUGIN/scripts/clarify\""
  eq "$(sh_ "$self status --session $SID")" allow "with no cycle"
  say "Update the footer. ask me questions to clarify" >/dev/null
  eq "$(sh_ "$(printf '%s ask --session %s <<'"'"'CLARIFY_EOF'"'"'\n{"questions":[{"text":"Keep it; or drop it | both?","why":"w > x","open":true}]}\nCLARIFY_EOF' "$self" "$SID")")" allow "heredoc with ; | > in the text"
  body='{"questions":[{"text":"Keep `foo()` and $(date)?","why":"w","open":true}]}'
  eq "$(sh_ "$self ask --session $SID <<'CLARIFY_EOF'"$'\n'"$body"$'\n'"CLARIFY_EOF")" allow "backticks and \$( in a quoted heredoc body"
  eq "$(sh_ "$self go --session $SID <<'CLARIFY_EOF'"$'\n'"rename \`foo\` first"$'\n'"CLARIFY_EOF")" allow "the owner's words with backticks"
  isnt test "$(sh_ "$self ask --session $SID <<CLARIFY_EOF"$'\n'"$body"$'\n'"CLARIFY_EOF")" = allow   # unquoted: the shell expands the body
  eq "$(sh_ "\"$PLUGIN/scripts/clarify\" show --session $SID 2>&1")" allow; eq "$(sh_ "$self frobnicate")" pass "an unknown command is not vouched for"
  ln -s "$PLUGIN" "$TMP/linked"; out=$(jq -cn --arg c "bash \"$TMP/linked/scripts/clarify\" status --session $SID" --arg s "$SID" '{session_id: $s, cwd: "/", tool_name: "Bash", tool_input: {command: $c}}' | "$BASH" "$TMP/linked/scripts/clarify" hook tool)
  eq "$(jq -r '.hookSpecificOutput.permissionDecision' <<<"$out")" allow "started through a linked directory"
}
test_gate_after_the_playback_refuses_only_unconfirmed_high_risk() {
  waiting; eq "$(edit "$WORK/a.txt")" pass; eq "$(sh_ "git commit -m footer")" pass
  eq "$(sh_ "git push origin footer")" deny
  eq "$(cat "$TMP/reason")" "clarify: high-risk action (push) that the owner has not confirmed. Stop before this step and ask for a go; after the owner approves, run clarify go.
$(cmdline)"
  eq "$(edit "/opt/elsewhere/x")" deny; has "$(cat "$TMP/reason")" "(outside)"
  say "go" >/dev/null; c go --quote go >/dev/null
  eq "$(sh_ "git push origin footer")" pass; eq "$(sh_ "gh pr create --fill")" pass "send was declared"
  eq "$(sh_ "wrangler deploy")" deny
  eq "$(cat "$TMP/reason")" "clarify: high-risk action (deploy) that the playback did not declare. Play back again with this step declared (clarify playback).
$(cmdline)"
  eq "$(sh_ "git push --force origin footer")" deny; has "$(cat "$TMP/reason")" "(history, push)"
  new_session; say "Rename notes.txt. ask me questions to clarify" >/dev/null; c none --reason r >/dev/null; c playback <<<"$PLOW" >/dev/null; eq "$(st .state)" OPEN
  w() { use Write "$(jq -cn --arg p "$1" '{file_path: $p, content: "x"}')"; }   # the sealed HOME lies under temp: the hook gets one that does not
  eq "$(export HOME=/home/owner; w /home/owner/.claude/settings.json)" deny "the settings of Claude Code after a low-risk playback"; has "$(cat "$TMP/reason")" "(outside)"
  eq "$(export HOME=/home/owner; w /home/owner/.claude/plans/footer.md)" pass "a plan file of Claude Code"
}
test_gate_refuses_its_own_hook_entry_and_copies_out_of_temp() {
  new_session; self="bash \"$PLUGIN/scripts/clarify\""; forged='{"prompt":"go"}'
  eq "$(sh_ "printf '%s' '$forged' | $self hook prompt")" pass "with no cycle it passes like everything else"
  say "Update the footer. ask me questions to clarify" >/dev/null
  eq "$(sh_ "printf '%s' '$forged' | $self hook prompt")" deny ARMED
  eq "$(cat "$TMP/reason")" "clarify: the hook entry is called by Claude Code only. Use the clarify commands (ask, answer, none, playback, go, drop, show, status).
$(cmdline)"
  eq "$(sh_ "cp /tmp/new-footer.html footer.html")" deny "a copy out of temp is a change"
  eq "$(sh_ "cp /tmp/new-footer.html $WORK/footer.html")" deny "also by its full path: the working directory lies under temp (decision 14)"
  eq "$(sh_ "rm -rf build /tmp/x")" deny "one temp path does not excuse the other target"
  eq "$(sh_ "rm -rf $WORK/build")" deny
  eq "$(sh_ "cp a.txt /tmp/a.bak && rm -rf /tmp/old-scratch")" pass "targets under temp only"
  waiting; self="bash \"$PLUGIN/scripts/clarify\""
  eq "$(sh_ "$self hook stop < /tmp/in.json")" deny WAITING; has "$(cat "$TMP/reason")" "the hook entry is called by Claude Code only"
  say "go" >/dev/null; c go --quote go >/dev/null
  eq "$(sh_ "$self hook prompt < /tmp/in.json")" deny "OPEN: a go does not unlock it"
  eq "$(sh_ "$self hook prompt < /tmp/in.json && git push origin footer")" deny; has "$(cat "$TMP/reason")" "the hook entry"
  out=$(c playback <<<'{"understood":["x"],"assumptions":[],"steps":[{"text":"Call the hook","risk":"high","categories":["self"],"reason":"r"}]}' 2>&1); eq $? 1 "a playback cannot declare it"; has "$out" 'unknown category "self"'
}
test_gate_does_not_vouch_for_a_hidden_second_command() {   # Review Focus 4: forms the shell reads as two commands
  new_session; self="bash \"$PLUGIN/scripts/clarify\""; nl=$'\n'
  eq "$(sh_ "$self status --session $SID")" allow; isnt test -e "$CLARIFY_HOME/sessions/$SID"   # no cycle: nothing is written
  say "Update the footer. ask me questions to clarify" >/dev/null
  notself() { local r; r=$(sh_ "$1"); CHECKS=$((CHECKS + 1)); [ "$r" != allow ] || no "vouched for [$1]"; }
  notself "$self status # <<'E'${nl}git push${nl}E"                    # the operator sits in a comment: no heredoc
  notself "$self status <<'E' \\${nl}&& git push${nl}E"                 # a line continuation moves the body down
  notself "$self status <<'EO'F${nl}EOF${nl}git push${nl}EO"            # the word is EOF, not EO
  notself "$self status \${x:-<<'E'${nl}}; git push${nl}E"              # an expansion runs across the lines
  notself "$self ask --session $SID <<EOF${nl}{}${nl}EOF"               # an unquoted word: the body is expanded
  notself "$self ask --session $SID <<'E'${nl}{}${nl}E${nl}git push"    # something after the heredoc
  notself "$self status --session $SID 2>&1x"; notself "$self status --session $SID >/dev/null"
  notself "X=1 $self status"; notself "$self none --reason \"costs \$5\""; notself "$self hook prompt"; notself "$self toolclass"
  eq "$(sh_ "$self status \\\"; git push; \\\" \"x\"")" deny "an escaped quote opens no string"
  q=$(jq -cn '{questions: [{text: "หน้าไหน? \"a\" | b; c > d $HOME", why: "w", open: true}]}')
  eq "$(sh_ "$self ask --session $SID <<'CLARIFY_EOF'${nl}${q}${nl}CLARIFY_EOF${nl}")" allow "Thai, quotes and \$ in the body, a final line break"
  eq "$(sh_ "  \"$PLUGIN/scripts/clarify\" status --session '$SID'  ")" allow "spaces around, a quoted argument"
}
test_gate_a_failed_self_check_vouches_for_nothing() {   # e.g. a jq that cannot compile the check
  new_session; say "Update the footer. ask me questions to clarify" >/dev/null; self="bash \"$PLUGIN/scripts/clarify\""
  m=$TMP/shim-jq; mkdir -p "$m"   # a jq that fails whenever it is given the variable $self, as only the check is
  printf '#!/bin/sh\nfor a in "$@"; do [ "$a" = self ] && exit 3; done\nexec "%s" "$@"\n' "$TMP/bin/jq" >"$m/jq"; chmod +x "$m/jq"
  eq "$(PATH=$m:$PATH; sh_ "$self status --session $SID")" pass "not vouched for, decided as any command"
  eq "$(PATH=$m:$PATH; sh_ "$self hook prompt")" deny "the gate still decides"
  has "$(cat "$CLARIFY_HOME/fail.log")" "hook tool"; has "$(cat "$CLARIFY_HOME/fail.log")" "the check of its own command failed"
}
test_gate_trace_names_the_tool_never_the_command() {   # a command line can carry a secret
  new_session; say "Update the footer. ask me questions to clarify" >/dev/null
  sh_ "git push https://user:s3cr3t@example.com/repo --force" >/dev/null; edit "$WORK/private-name.txt" >/dev/null
  sh_ "bash \"$PLUGIN/scripts/clarify\" status --session $SID" >/dev/null
  eq "$(cut -f3-6 "$CLARIFY_HOME/sessions/$SID/trace.tsv" | tail -n 3 | tr '\t' ' ')" \
    "$(printf 'tool:deny ARMED ARMED Bash high history,push\ntool:deny ARMED ARMED Edit change -\ntool:allow ARMED ARMED Bash none -')"
  hasnt "$(cat "$CLARIFY_HOME/sessions/$SID/trace.tsv")" "s3cr3t"; hasnt "$(cat "$CLARIFY_HOME/sessions/$SID/trace.tsv")" "private-name"
  out=$(printf 'not json' | clarify toolclass 2>&1); eq $? 1 "toolclass exit on bad input"; has "$out" "clarify: the input is not one JSON action"
  eq "$(jq -cn '{kind: "file", path: "/x/y"}' | clarify toolclass --home /x)" '{"class":"high","categories":["outside"]}'
}
test_gate_fails_open_on_a_damaged_state_file() {   # Review Focus 3
  new_session; say "Update the footer. ask me questions to clarify" >/dev/null
  printf '{"v":1,"sta' >"$CLARIFY_HOME/sessions/$SID/state.json"
  eq "$(edit "$WORK/a.txt")" pass; has "$(cat "$CLARIFY_HOME/fail.log")" "tool"
  out=$(printf 'not json' | clarify hook tool 2>&1); eq $? 0 exit; eq "$out" "" output
}

test_stop_passes_without_a_cycle() { new_session; eq "$(stop "all done")" 0 exit; }
test_stop_refuses_before_asking_at_most_twice() {
  new_session; say "Update the footer. ask me questions to clarify" >/dev/null
  eq "$(stop "I looked around.")" 2 "first"; eq "$(cat "$TMP/err")" "clarify: the turn cannot end yet. Ask (clarify ask), or declare none (clarify none) and play back (clarify playback).
$(cmdline)"
  eq "$(stop "Still nothing." true)" 2 "second"; eq "$(stop "Giving up." true)" 0 "third lets go"
  has "$(cat "$CLARIFY_HOME/fail.log")" "stop gave up"; has "$(cut -f3 "$CLARIFY_HOME/sessions/$SID/trace.tsv" | tr '\n' ' ')" "stop:refuse stop:refuse stop:giveup"
  say "hello?" >/dev/null; eq "$(stop "Hi.")" 2 "the count starts again on the next prompt"
}
test_stop_lets_a_turn_end_while_a_background_task_runs() {
  new_session; say "Update the footer. ask me questions to clarify" >/dev/null
  eq "$(stop "Waiting for the search." false '[{"status":"running","command":"rg footer"}]')" 0 exit
  eq "$(stop "Waiting." false '[{"status":"completed","command":"rg footer"}]')" 2 "a finished task does not count"
  eq "$(stop "Waiting." false '[{"status":"pending","command":"rg footer"}]')" 0 "a pending task counts"
}
test_stop_needs_the_question_block_in_the_last_message() {
  asked; block=$(c show); fence=$(printf '\140\140\140')
  eq "$(stop "Here is what I found. Questions below.")" 2 exit; has "$(cat "$TMP/err")" "must contain the question block unchanged"
  eq "$(cat "$TMP/err")" "$(printf 'clarify: your last message must contain the question block unchanged. End your message with exactly these lines, as plain text:\n\n%s' "$block")" "the refusal carries the block"
  eq "$(stop "$(cat "$TMP/err")")" 0 "the refusal itself, as the last message"
  eq "$(stop "$(printf 'I read the layout.\n\n%s' "$block")")" 0 "plain"
  eq "$(stop "$(printf '%s\n%s\n%s' "$fence" "$(printf '%s' "$block" | sed 's/^/> /')" "$fence")")" 0 "fenced and quoted"
  eq "$(stop "$(printf '%s' "$block" | sed 's/Which pages should/Which of the pages should/')")" 2 "a reworded question"
  asked; block=$(c show)   # a fresh turn: the hook refuses at most twice per turn
  eq "$(stop "$(printf '%s' "$block" | grep -v '(b) keep all')")" 2 "a missing option"
  eq "$(stop "$(printf '%s\n' "$block" | awk '/\(a\) every page/ {hold = $0; next} {print} /\(b\) only pages/ {print hold}')")" 2 "two option lines swapped"
  printf '%s' "$block" >"$TMP/msg"; c check-block --message-file "$TMP/msg"; eq $? 0 "check-block yes"
  printf 'no block here' >"$TMP/msg"; c check-block --message-file "$TMP/msg"; eq $? 1 "check-block no"
}
test_stop_needs_the_playback_in_the_turn_that_made_it() {
  waiting; block=$(c show)
  eq "$(stop "Done with steps 1 and 2.")" 2 exit; has "$(cat "$TMP/err")" "must contain the playback block unchanged"
  has "$(cat "$TMP/err")" "End your message with exactly these lines, as plain text:"; eq "$(stop "$(cat "$TMP/err")")" 0 "the refusal itself, as the last message"
  eq "$(stop "$(printf '%s\n\nSteps 1 and 2 are done.' "$block")")" 0 exit
  say "go" >/dev/null; c go --quote go >/dev/null; eq "$(stop "Pushed.")" 0 "a later turn does not need the block again"
  answered; eq "$(stop "Let me think.")" 2 "answering"; has "$(cat "$TMP/err")" "the turn cannot end yet"
}
test_stop_refusal_falls_back_to_a_runnable_line() {   # a block Claude Code would misread, or a long one
  for text in "Should the No such file error stay?" "Why can't open files load?" "$(jq -rn '"long " * 1700')?"; do
    new_session; say "ask me questions to clarify" >/dev/null; c ask <<<"$(jq -cn --arg t "$text" '{questions: [{text: $t, why: "w", open: true}]}')" >/dev/null
    eq "$(stop "Questions below.")" 2 "exit for [${text:0:30}]"; err=$(cat "$TMP/err")
    hasnt "$err" "No such file"; hasnt "$err" "can't open"; hasnt "$err" "long long"
    eq "$(tail -n 1 "$TMP/err")" "bash \"$CLARIFY_SH\" show --session $SID" "the line to run"
    eq "$("$BASH" -c "$(tail -n 1 "$TMP/err")")" "$(c show)" "the line prints the block"
  done
  has "$err" "Run this command and end your message with its output, unchanged, as plain text:"
}
test_stop_refuses_a_missing_question_block_at_most_twice() {
  asked; eq "$(stop "Questions below.")" 2 "first"; eq "$(stop "Questions below." true)" 2 "second"; eq "$(stop "Questions below." true)" 0 "third lets go"
  has "$(cut -f3 "$CLARIFY_HOME/sessions/$SID/trace.tsv" | tr '\n' ' ')" "stop:refuse stop:refuse stop:giveup"; has "$(cat "$CLARIFY_HOME/fail.log")" "stop gave up"
}
test_stop_fails_open() {
  new_session; say "Update the footer. ask me questions to clarify" >/dev/null
  out=$(printf 'not json' | clarify hook stop 2>&1); eq $? 0 exit; eq "$out" "" output
  printf '{"v":1,"sta' >"$CLARIFY_HOME/sessions/$SID/state.json"; eq "$(stop "x")" 0 "damaged state"
}

test_export_prints_markdown_from_the_ledger() {
  waiting; out=$(c export); eq $? 0 exit
  has "$out" "## Decisions"; has "$out" '1. every page, overrides included (you said "a")'
  has "$out" "## Assumptions"; has "$out" "## Plan"; has "$out" "3. Push the branch and open a pull request (high risk: publishes outside this machine)"
  eq "$(ls -A "$WORK")" "" "export writes nothing into the project"
  asked; out=$(c export 2>&1); eq $? 1 exit; has "$out" "no playback yet"
}
test_doctor_reports_each_check() {
  new_session; out=$(c doctor); has "$out" "ok    bash"; has "$out" "ok    jq"; has "$out" "ok    data directory: $CLARIFY_HOME"
  has "$out" "ok    hooks file: 3 events"; has "$out" "warn  no prompt hook has run yet"
  say "ask me questions to clarify" >/dev/null; out=$(c doctor); eq $? 0 exit; has "$out" "ok    last prompt hook:"; has "$out" "ok    no gate failures"
  printf 'x' >"$CLARIFY_HOME/sessions/$SID/state.json"; say "hello" >/dev/null
  out=$(c doctor); eq $? 1 exit; has "$out" "FAIL  gate failures: 1"; has "$out" "To delete all clarify data: rm -r $CLARIFY_HOME"
}
test_skill_file_points_at_the_script() {
  f=$PLUGIN/skills/clarify/SKILL.md
  eq "$(sed -n '1p' "$f")" "---"; has "$(sed -n '2,6p' "$f")" "name: clarify"; has "$(cat "$f")" 'Run each as `bash "<script path>" <command>`'; has "$(cat "$f")" '- `protocol`: print the full protocol text'
  hasnt "$(cat "$f")" '${CLAUDE_PLUGIN_ROOT}/scripts'   # not set for Bash tool commands: no command may rely on it
  hasnt "$(cat "$f")" "hooks:"; is test "$(wc -c <"$f")" -lt 3000
}
test_structure_hook_field_names_stay_in_the_adapter() {
  out=$(awk '/^# ==== adapter: claude code/ {a = 1} /^# ==== end adapter/ {a = 0} !a && /hookSpecificOutput|permissionDecision|tool_input|tool_name|last_assistant_message|stop_hook_active|additionalContext|systemMessage/ {print NR}' "$CLARIFY_SH")
  eq "$out" "" "lines outside the adapter that name Claude Code hook fields"
}
test_structure_no_shortcut_commands() {
  for cmd in off open unlock skip release confirm; do out=$(clarify "$cmd" 2>&1); eq $? 2 "exit of '$cmd'"; has "$out" "unknown command"; done
}

# ---- docs ---------------------------------------------------------------------

test_docs_readmes_name_the_install_and_the_limits() {
  r=$(cat "$ROOT/README.md"); p=$(cat "$PLUGIN/README.md")
  has "$r" "[\`clarify\`](plugins/clarify/)"; has "$r" "/plugin marketplace add kengggg/claude-skills"; has "$r" "/plugin install clarify@kengggg"
  has "$r" "ln -s ~/claude-skills/skills/relay ~/.claude/skills/relay"   # relay's install is untouched
  for phrase in "ask me questions to clarify" "clarify off" "skip the questions" "stop asking" "not a sandbox" "~/.clarify" "doctor" "jq"; do has "$p" "$phrase"; done
  eq "$(grep -c '/Users/' "$ROOT/README.md" "$PLUGIN/README.md" "$PLUGIN/protocol.md" "$PLUGIN/skills/clarify/SKILL.md" | awk -F: '{s += $2} END {print s}')" 0 "absolute home paths"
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
