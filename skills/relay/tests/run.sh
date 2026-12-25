#!/usr/bin/env bash
# Tests for scripts/relay. They run against a stand-in hc (tests/fake-hc) in
# throwaway repositories, so they never reach a real herdr core, your config
# or your projects. Needs bash, git and jq.
#
#   bash tests/run.sh           every test
#   bash tests/run.sh gate      only the tests whose name contains "gate"
#   /bin/bash tests/run.sh      the same, on the bash 3.2 that macOS ships

set -u
HERE=$(cd "$(dirname "$0")" && pwd)
RELAY_SH=$HERE/../scripts/relay
relay() { "$BASH" "$RELAY_SH" "$@"; }

# ---- a sealed environment ---------------------------------------------------

TMP=$(mktemp -d "${TMPDIR:-/tmp}/relay-test.XXXXXX") || exit 2
TMP=$(cd "$TMP" && pwd -P)
trap 'rm -rf "$TMP"' EXIT
mkdir -p "$TMP/bin" "$TMP/nohc" "$TMP/home"
for c in git jq; do
  p=$(command -v "$c") || { echo "the tests need $c on PATH"; exit 2; }
  for d in bin nohc; do printf '#!/bin/sh\nexec "%s" "$@"\n' "$p" >"$TMP/$d/$c"; chmod +x "$TMP/$d/$c"; done
done
cp "$HERE/fake-hc" "$TMP/bin/hc" && chmod +x "$TMP/bin/hc"
SEALED=$TMP/bin:/usr/bin:/bin
PATH=$SEALED
[ "$(command -v hc)" = "$TMP/bin/hc" ] || { echo "a real hc is still on PATH; refusing to run"; exit 2; }

for v in $(env | sed -n 's/^\(RELAY_[A-Z_]*\)=.*/\1/p'); do unset "$v"; done
unset CLAUDE_CODE_SESSION_ID CLAUDE_PLUGIN_ROOT HC_SCOPE CLAUDE_CONFIG_DIR
export FAKE_HC_PID=$$   # the process of every fake terminal: this runner, which every relay call descends from
export HOME=$TMP/home GIT_CONFIG_NOSYSTEM=1
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@t.invalid GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@t.invalid

# ---- fixtures -----------------------------------------------------------------

N=0
new_repo() { # a fresh repository and a fresh fake hc; this terminal is t1
  for v in $(env | sed -n 's/^\(RELAY_[A-Z_]*\)=.*/\1/p'); do unset "$v"; done
  PATH=$SEALED
  unset CLAUDE_CONFIG_DIR
  N=$((N + 1)); REPO=$TMP/r$N
  export FAKE_HC=$TMP/hc$N XDG_CONFIG_HOME=$TMP/xdg$N HC_TERMINAL_ID=t1 RELAY_POLL=0.2
  mkdir -p "$REPO" "$FAKE_HC/terms"
  cd "$REPO" || exit 2
  git init -q . && git commit -q --allow-empty -m init
  term t1 working
}

term() { # <address> <status|none> [kind] [msg] [name]
  jq -n --arg a "$1" --arg s "$2" --arg k "${3:-}" --arg m "${4:-}" --arg n "${5:-}" --argjson p "$FAKE_HC_PID" '
    {address: $a, name: (if $n == "" then null else $n end), state: "live", pid: $p,
     status: (if $s == "none" then null
              else {app: "test", state: $s} + (if $k == "" then {} else {kind: $k, msg: $m} end) end)}' >"$FAKE_HC/terms/$1.json"
}

tabs() { # "tab name=terminal" ...: one app space holding those tabs
  local v='[]' kv
  for kv in "$@"; do
    v=$(jq -c --arg n "${kv%=*}" --arg t "${kv##*=}" '. + [{id: ("tb" + $t), name: $n,
      root: {type: "row", id: ("tb" + $t), children: [{type: "block", id: ("p" + $t), content: {terminal: $t}}]}}]' <<<"$v")
  done
  jq -n --argjson tabs "$v" '{version: 7, value: {spaces: [{id: "s1", name: "Space", tabs: $tabs}]}}' >"$FAKE_HC/doc.json"
}

tab_names() { jq -r '[.value.spaces[0].tabs[].name] | join(", ")' "$FAKE_HC/doc.json"; }   # the tabs of the space, in order
retab() { jq --arg a "$1" --arg b "$2" '(.value.spaces[0].tabs[] | select(.name == $a) | .name) = $b' "$FAKE_HC/doc.json" >"$FAKE_HC/doc.new" && mv "$FAKE_HC/doc.new" "$FAKE_HC/doc.json"; }   # <old name> <new name>: the person renames a tab

spec() { mkdir -p .relay && echo "build the thing" >.relay/GOAL.md; }

loop() { # a loop already handed off: session SID-1 in t2 owns it, t3 reviews
  spec
  git rev-parse HEAD >.relay/base
  echo SID-1 >.relay/session; echo t2 >.relay/implementer; echo t3 >.relay/reviewer
  term t2 working; term t3 idle
}

reviewer_writes() { # <PASS|FAIL> [seconds]: the reviewer answers every request it is sent
  cat >"$FAKE_HC/on-send" <<EOF
#!/bin/sh
n=\$(printf '%s' "\$2" | sed -n -E 's/.*review-([0-9]+)\\.md.*/\\1/p')
[ -n "\$n" ] || exit 0
( sleep ${2:-0}; printf 'checked it\\n\\nVERDICT: $1\\n' >"$REPO/.relay/review-\$n.md" ) >/dev/null 2>&1 &
EOF
  chmod +x "$FAKE_HC/on-send"
}

on_send() { printf '#!/bin/sh\n%s\n' "$1" >"$FAKE_HC/on-send"; chmod +x "$FAKE_HC/on-send"; }   # <sh code> run after each send

sent() { [ -f "$FAKE_HC/sent.log" ] && wc -l <"$FAKE_HC/sent.log" | tr -d ' ' || echo 0; }   # how many sends so far
now() { jq -n now; }                                                                          # seconds, with a fraction
hook() { jq -cn --arg s "$1" --arg c "${3:-$REPO}" --argjson bg "${2:-[]}" '{session_id: $s, cwd: $c, background_tasks: $bg}'; }
gate() { printf '%s' "$1" | relay gate 2>"$TMP/err"; echo $?; }   # prints the exit code; the message is in $TMP/err

# ---- assertions ---------------------------------------------------------------

CHECKS=0; FAILS=0; NAME=""
no()    { FAILS=$((FAILS + 1)); echo "FAIL  $NAME: $*"; }
eq()    { CHECKS=$((CHECKS + 1)); [ "$1" = "$2" ] || no "${3:-value} is '$1', want '$2'"; }
has()   { CHECKS=$((CHECKS + 1)); case $1 in *"$2"*) ;; *) no "no '$2' in: $1" ;; esac; }
hasnt() { CHECKS=$((CHECKS + 1)); case $1 in *"$2"*) no "unwanted '$2' in: $1" ;; esac; }
is()    { CHECKS=$((CHECKS + 1)); "$@" || no "not true: $*"; }
isnt()  { CHECKS=$((CHECKS + 1)); if "$@"; then no "should not hold: $*"; fi; }

# ---- gate: the Stop hook ------------------------------------------------------

test_gate_lets_another_session_stop() { new_repo; loop; eq "$(gate "$(hook OTHER)")" 0 exit; }

test_gate_blocks_before_the_first_review() {
  new_repo; loop
  eq "$(gate "$(hook SID-1)")" 2 exit
  has "$(cat "$TMP/err")" "No review has been requested yet"
}

test_gate_allows_while_a_review_runs_in_the_background() {
  new_repo; loop
  eq "$(gate "$(hook SID-1 '[{"id":"b1","type":"shell","status":"running","command":"bash /x/skills/relay/scripts/relay review"}]')")" 0 "plain path"
  eq "$(gate "$(hook SID-1 '[{"id":"b1","type":"shell","status":"running","command":"bash \"/x y/relay/scripts/relay\" review"}]')")" 0 "quoted path"
  eq "$(gate "$(hook SID-1 '[{"id":"b1","type":"shell","status":"completed","command":"bash /x/relay/scripts/relay review"}]')")" 2 "finished review"
  eq "$(gate "$(hook SID-1 '[{"id":"b1","type":"shell","status":"running","command":"npm test"}]')")" 2 "another command"
}

test_gate_blocks_a_round_nobody_waits_for() {
  new_repo; loop; : >.relay/round-1.sent
  eq "$(gate "$(hook SID-1)")" 2 exit
  has "$(cat "$TMP/err")" "nothing is waiting for it"
}

test_gate_blocks_on_fail_and_allows_on_pass() {
  new_repo; loop; : >.relay/round-1.sent
  printf 'x\nBLOCKER a.py:1: bad\n\n**VERDICT: FAIL**  \n\n' >.relay/review-1.md
  eq "$(gate "$(hook SID-1)")" 2 "exit on FAIL"
  has "$(cat "$TMP/err")" "Round 1 is VERDICT: FAIL"
  : >.relay/round-2.sent; printf 'fine\nVERDICT: PASS\n' >.relay/review-2.md
  eq "$(gate "$(hook SID-1)")" 0 "exit on PASS"
}

test_gate_allows_fail_at_the_cap() {
  new_repo; loop; : >.relay/round-1.sent; : >.relay/round-2.sent
  printf 'no\nVERDICT: FAIL\n' >.relay/review-2.md
  eq "$(gate "$(hook SID-1)")" 2 "exit below the cap"
  echo 2 >.relay/max
  eq "$(gate "$(hook SID-1)")" 0 "exit with the cap from .relay/max"
  rm .relay/max
  eq "$(printf '%s' "$(hook SID-1)" | RELAY_MAX_ROUNDS=2 relay gate 2>/dev/null; echo $?)" 0 "exit with the cap from the environment"
}

test_gate_reads_the_verdict_from_the_last_line_only() {
  new_repo; loop; : >.relay/round-1.sent
  printf 'The verdict will be VERDICT: PASS later\nstill writing\n' >.relay/review-1.md
  eq "$(gate "$(hook SID-1)")" 2 exit
}

test_gate_allows_paused_needs_human_and_stopped() {
  new_repo; loop
  echo "which one?" >.relay/paused;  eq "$(gate "$(hook SID-1)")" 0 paused;      rm .relay/paused
  echo "blocked" >.relay/needs-human; eq "$(gate "$(hook SID-1)")" 0 needs-human; rm .relay/needs-human
  relay stop >/dev/null;             eq "$(gate "$(hook SID-1)")" 0 stopped
}

test_gate_fails_open() {
  new_repo; loop
  eq "$(gate 'not json')" 0 "garbage on stdin"
  eq "$(gate "$(hook SID-1 '[]' /)")" 0 "outside a repository"
  eq "$(gate '{}')" 0 "no session id"
}

test_gate_fails_open_on_internal_errors() {
  new_repo; loop; mkdir -p "$TMP/nojq" "$TMP/noawk"
  for c in cat dirname git sed tail tr; do ln -sf "$(command -v "$c")" "$TMP/nojq/$c"; ln -sf "$(command -v "$c")" "$TMP/noawk/$c"; done
  ln -sf "$(command -v jq)" "$TMP/noawk/jq"
  eq "$(printf '%s' "$(hook SID-1)" | PATH=$TMP/nojq relay gate 2>/dev/null; echo $?)" 0 "exit without jq"
  eq "$(gate "$(hook SID-1 '[{"status":"running","command":{}}]')")" 0 "exit when the background task query fails"
  : >.relay/round-1.sent; printf 'x\nVERDICT: FAIL\n' >.relay/review-1.md
  eq "$(gate "$(hook SID-1)")" 2 "exit on FAIL, all tools there"
  eq "$(printf '%s' "$(hook SID-1)" | PATH=$TMP/noawk relay gate 2>/dev/null; echo $?)" 0 "exit on FAIL without awk"
}

test_unpause_only_for_the_owning_session() {
  new_repo; loop; echo "which one?" >.relay/paused
  printf '%s' "$(hook OTHER)" | relay unpause; is test -e .relay/paused
  printf '%s' "$(hook SID-1)" | relay unpause; isnt test -e .relay/paused
}

# ---- review: rounds -----------------------------------------------------------

test_review_fail_then_pass() {
  new_repo; loop; reviewer_writes FAIL
  out=$(relay review); eq $? 0 "exit, round 1"
  has "$out" "round 1 of 5, VERDICT: FAIL"; has "$out" "write .relay/response-1.md"
  eq "$(sent)" 1 "requests sent"
  has "$(cat "$FAKE_HC/sent.log")" "t3	tagged	relay review, round 1 of 5"

  out=$(relay review 2>&1); eq $? 2 "exit with no response file"
  has "$out" "write .relay/response-1.md first"; eq "$(sent)" 1 "requests sent"

  echo "1: fixed" >.relay/response-1.md; reviewer_writes PASS
  out=$(relay review); eq $? 0 "exit, round 2"
  has "$out" "round 2 of 5, VERDICT: PASS"; has "$out" "The loop is complete"
  has "$(tail -1 "$FAKE_HC/sent.log")" "reply to round 1 is .relay/response-1.md"

  out=$(relay review); eq $? 0 "exit after PASS"; eq "$(sent)" 2 "no round after PASS"
}

test_review_stops_at_the_cap() {
  new_repo; loop; echo 1 >.relay/max; reviewer_writes FAIL
  out=$(relay review); eq $? 3 "exit at the cap"
  has "$out" "round cap reached (1 rounds, still FAIL)"
  echo "1: fixed" >.relay/response-1.md
  out=$(relay review); eq $? 3 "exit on a repeat call"; eq "$(sent)" 1 "no round past the cap"
}

test_review_two_callers_send_one_request() {
  new_repo; loop; reviewer_writes FAIL 1
  relay review >"$TMP/a.out" 2>&1 & p1=$!
  relay review >"$TMP/b.out" 2>&1 & p2=$!
  wait $p1; e1=$?; wait $p2; e2=$?
  eq "$e1$e2" 00 "exits"; eq "$(sent)" 1 "requests sent"
  has "$(cat "$TMP/a.out")" "VERDICT: FAIL"; has "$(cat "$TMP/b.out")" "VERDICT: FAIL"
}

test_review_waits_on_a_round_already_sent() {
  new_repo; loop; : >.relay/round-1.sent
  ( sleep 1; printf 'x\nVERDICT: PASS\n' >.relay/review-1.md ) &
  out=$(relay review); eq $? 0 exit
  has "$out" "already with the reviewer"; has "$out" "VERDICT: PASS"; eq "$(sent)" 0 "requests sent"
}

test_review_blocked_reviewer_needs_a_person_then_resumes() {
  new_repo; loop; export RELAY_TIMEOUT=2
  printf '#!/bin/sh\njq -c %s "$FAKE_HC/terms/t3.json" >"$FAKE_HC/t3.new" && mv "$FAKE_HC/t3.new" "$FAKE_HC/terms/t3.json"\n' \
    "'.status = {state: \"blocked\", kind: \"permission\", msg: \"write the review file?\"}'" >"$FAKE_HC/on-send"
  chmod +x "$FAKE_HC/on-send"
  out=$(relay review); eq $? 4 "exit while blocked"
  has "$out" "is blocked on a prompt only a person can answer (permission: write the review file?)"
  has "$out" "Running relay review again keeps waiting on the same round"
  is test -s .relay/needs-human; is test -e .relay/round-1.sent

  term t3 working                                                # the person answered, the reviewer carries on
  ( sleep 1; printf 'x\nVERDICT: PASS\n' >.relay/review-1.md ) &
  out=$(relay review); eq $? 0 "exit after the person answered"
  has "$out" "already with the reviewer"; eq "$(sent)" 1 "requests sent"; isnt test -e .relay/needs-human
}

test_review_never_types_into_a_reviewer_that_is_not_free() {
  new_repo; loop; export RELAY_TIMEOUT=2; reviewer_writes PASS
  term t3 none                                   # for example a trust question, which reports nothing
  out=$(relay review); eq $? 4 "exit, no status"
  has "$out" "round 1 was not sent"; has "$out" "reports no status to hc, so relay will not type into it"
  term t3 blocked permission "run this command?"
  out=$(relay review); eq $? 4 "exit, at a prompt"
  has "$out" "is blocked on a prompt only a person can answer (permission: run this command?)"
  eq "$(sent)" 0 "messages sent"; isnt test -e .relay/round-1.sent; is test -s .relay/needs-human

  export RELAY_TIMEOUT=30                        # the person answers while relay waits
  ( sleep 1; term t3 idle ) &
  out=$(relay review); eq $? 0 "exit once the reviewer is free"
  has "$out" "round 1 of 5, VERDICT: PASS"; eq "$(sent)" 1 "messages sent"
}

test_review_that_cannot_be_sent_opens_no_round() {
  new_repo; loop; : >"$FAKE_HC/send-fails"
  out=$(relay review); eq $? 4 exit
  has "$out" "could not type the request into reviewer t3"
  isnt test -e .relay/round-1.sent; is test -s .relay/needs-human
}

test_review_asks_an_idle_reviewer_once_more() {
  new_repo; loop; export RELAY_GRACE=1 RELAY_TIMEOUT=60
  out=$(relay review); eq $? 4 exit
  has "$out" "finished twice without writing a verdict"
  eq "$(sent)" 2 "requests sent"; is test -e .relay/round-1.reasked
  has "$(tail -1 "$FAKE_HC/sent.log")" "Reminder, .relay/review-1.md still has no final VERDICT line"
}

test_review_with_the_reviewer_gone() {
  new_repo; loop; rm "$FAKE_HC/terms/t3.json"
  out=$(relay review 2>&1); eq $? 2 exit
  has "$out" "reviewer terminal t3 is gone"; isnt test -e .relay/round-1.sent
}

test_review_after_stop_sends_nothing() {
  new_repo; loop; relay stop >/dev/null
  out=$(relay review 2>&1); eq $? 2 exit; has "$out" "the loop is stopped (relay stop)"
  eq "$(sent)" 0 "requests sent"; isnt test -e .relay/round-1.sent
}

# These start `relay review` in the background (P) and end it from outside. A
# helper (K) frees the reviewer after 3s, so that a broken relay ends too.
bg_review() { relay review >"$TMP/a.out" 2>&1 & P=$!; ( sleep 3; hc set-status "$(cat .relay/reviewer)" done ) & K=$!; }
bg_exit() { wait "$P"; E=$?; kill "$K" 2>/dev/null; wait "$K" 2>/dev/null; }
until_sent() { local i=0; while [ "$(sent)" -lt "$1" ] && [ "$i" -lt 50 ]; do sleep 0.1; i=$((i + 1)); done; }
until_waiting() { local i=0; while [ ! -s "$FAKE_HC/wait.log" ] && [ "$i" -lt 50 ]; do sleep 0.1; i=$((i + 1)); done; }   # relay waits on a busy reviewer

test_review_waiting_ends_when_the_loop_is_stopped() {
  new_repo; loop; export RELAY_TIMEOUT=3 RELAY_GRACE=1
  term t3 working; bg_review                                    # busy, so the request waits
  until_waiting; relay stop >/dev/null
  bg_exit; eq "$E" 2 "exit, stopped before the request went out"
  eq "$(sent)" 0 "requests sent"; has "$(cat "$TMP/a.out")" "the loop is stopped"

  rm .relay/stopped; hc set-status t3 idle; on_send 'case $2 in Reminder*) ;; *) hc set-status t3 working ;; esac'   # it works on the request
  bg_review; until_sent 1; relay stop >/dev/null
  bg_exit; eq "$E" 2 "exit, stopped while the review ran"
  eq "$(sent)" 1 "requests sent"; has "$(cat "$TMP/a.out")" "the loop is stopped"
}

test_review_waiting_ends_when_a_new_handoff_replaces_its_loop() {
  new_repo; loop; tabs "Design=t1" "Implement=t2" "Review=t3"; term t4 idle; export RELAY_TIMEOUT=3 RELAY_GRACE=1
  term t3 working; : >"$FAKE_HC/hold-wait"; bg_review          # round 1 waits for a busy reviewer ...
  until_waiting; relay start --no-kick --implementer t2 --reviewer t4 >/dev/null   # ... when a handoff names another one
  hc set-status t3 done; rm "$FAKE_HC/hold-wait"
  bg_exit; eq "$E" 2 "exit, round 1 not sent yet"; eq "$(sent)" 0 "requests sent"
  has "$(cat "$TMP/a.out")" "a new handoff (relay start) has replaced the loop"

  on_send 'case $2 in Reminder*) ;; *) hc set-status "$1" working ;; esac'   # round 1 is with the reviewer ...
  bg_review; until_sent 1; relay start --no-kick --implementer t2 --reviewer t4 >/dev/null   # ... at the next handoff
  bg_exit; eq "$E" 2 "exit, round 1 sent"; eq "$(sent)" 1 "requests sent"
  has "$(cat "$TMP/a.out")" "a new handoff (relay start) has replaced the loop"

  printf 'old\nVERDICT: PASS\n' >.relay/review-1.md; hc set-status t4 done   # the old review lands late
  reviewer_writes FAIL 0.5
  out=$(relay review); eq $? 0 exit; has "$out" "round 1 of 5, VERDICT: FAIL"
}

test_review_waiting_never_opens_a_round_of_a_newer_handoff() {
  new_repo; loop; tabs "Design=t1" "Implement=t2" "Review=t3"; export RELAY_TIMEOUT=3 RELAY_GRACE=1
  : >.relay/round-1.sent; printf 'x\nVERDICT: FAIL\n' >.relay/review-1.md; echo "1: fixed" >.relay/response-1.md
  term t3 working; : >"$FAKE_HC/hold-wait"; bg_review          # round 2 waits for a busy reviewer ...
  until_waiting; RELAY_MAX_ROUNDS=1 relay start --no-kick >/dev/null   # ... when a handoff with a cap of 1 begins
  : >.relay/round-1.sent; printf 'y\nVERDICT: FAIL\n' >.relay/review-1.md; echo "1: no" >.relay/response-1.md   # and fails its round 1
  hc set-status t3 done; rm "$FAKE_HC/hold-wait"
  bg_exit; eq "$E" 2 exit; eq "$(sent)" 0 "requests sent"; isnt test -e .relay/round-2.sent
  has "$(cat "$TMP/a.out")" "a new handoff (relay start) has replaced the loop"
}

until_there() { local i=0; while [ ! -e "$1" ] && [ "$i" -lt 50 ]; do sleep 0.1; i=$((i + 1)); done; }

# slow <command> <pattern>: with $TMP/slow first on PATH, the command stops on
# arguments that match while $FAKE_HC/hold-<command> exists, and makes held-<command>.
slow() {
  mkdir -p "$TMP/slow"
  printf '#!/bin/sh\ncase $* in %s) : >"$FAKE_HC/held-%s"; while [ -e "$FAKE_HC/hold-%s" ]; do sleep 0.1; done ;; esac\nexec %s "$@"\n' \
    "$2" "$1" "$1" "$(command -v "$1")" >"$TMP/slow/$1"; chmod +x "$TMP/slow/$1"
}

test_review_never_mixes_two_handoffs_read_at_once() {
  new_repo; loop; tabs "Design=t1" "Implement=t2" "Review=t3"; echo 5 >.relay/max; echo 3600 >.relay/timeout; export RELAY_GRACE=1
  : >.relay/round-1.sent; printf 'x\nVERDICT: FAIL\n' >.relay/review-1.md; echo "1: fixed" >.relay/response-1.md
  slow cat '*.relay/timeout'; : >"$FAKE_HC/hold-cat"
  PATH=$TMP/slow:$PATH relay review >"$TMP/a.out" 2>&1 & p=$!
  until_there "$FAKE_HC/held-cat"                               # the cap of this handoff is read, its timeout not yet ...
  RELAY_MAX_ROUNDS=1 relay start --no-kick >/dev/null           # ... when a handoff with a cap of 1 begins
  : >.relay/round-1.sent; printf 'y\nVERDICT: FAIL\n' >.relay/review-1.md; echo "1: no" >.relay/response-1.md   # and fails its round 1
  rm "$FAKE_HC/hold-cat"; wait $p; eq $? 2 exit
  eq "$(sent)" 0 "requests sent"; isnt test -e .relay/round-2.sent
  has "$(cat "$TMP/a.out")" "a new handoff (relay start) has replaced the loop"
}

test_review_never_reports_for_a_replaced_handoff() {
  new_repo; loop; tabs "Design=t1" "Implement=t2" "Review=t3"; slow cat '*.relay/timeout'
  for v in PASS FAIL; do
    RELAY_MAX_ROUNDS=1 relay start --no-kick >/dev/null         # a handoff with a cap of 1
    : >"$FAKE_HC/hold-cat"; rm -f "$FAKE_HC/held-cat"
    PATH=$TMP/slow:$PATH relay review >"$TMP/a.out" 2>&1 & p=$!
    until_there "$FAKE_HC/held-cat"                             # its review has read the handoff and its cap ...
    relay start --no-kick >/dev/null                            # ... when a handoff with a cap of 5 begins
    : >.relay/round-1.sent; printf 'x\nVERDICT: %s\n' "$v" >.relay/review-1.md   # and gets a verdict for its round 1
    rm "$FAKE_HC/hold-cat"; wait $p; eq $? 2 "exit on $v"
    hasnt "$(cat "$TMP/a.out")" "VERDICT: $v"; has "$(cat "$TMP/a.out")" "a new handoff (relay start) has replaced the loop"
  done
}

test_review_and_a_new_handoff_never_overlap() {
  # The default grace stays: with a short one the old review may rightly remind t3 before the handoff begins.
  new_repo; loop; tabs "Design=t1" "Implement=t2" "Review=t3"; term t4 idle; export RELAY_TIMEOUT=3
  on_send "[ \"\$1\" = t4 ] && printf 'new\nVERDICT: PASS\n' >'$REPO/.relay/review-1.md'"   # only the new reviewer answers
  slow rm '*review-1.md*'; : >"$FAKE_HC/hold-rm"
  PATH=$TMP/slow:$PATH relay review >"$TMP/a.out" 2>&1 & p=$!
  until_there "$FAKE_HC/held-rm"                                # it has claimed round 1 and not sent it yet ...
  relay start --no-kick --implementer t2 --reviewer t4 >"$TMP/b.out" 2>&1 & s=$!   # ... when a handoff begins
  sleep 0.5; eq "$(cat .relay/log 2>/dev/null | grep -c ' start: handoff ')" 0 "handoffs begun while the review acts"
  rm "$FAKE_HC/hold-rm"; wait $p; eq $? 2 "exit of the old review"; wait $s; eq $? 0 "exit of relay start"
  out=$(relay review); eq $? 0 "exit of the new review"; has "$out" "round 1 of 5, VERDICT: PASS"
  eq "$(cut -f1 "$FAKE_HC/sent.log" | tr '\n' ' ')" "t3 t4 " "requests, in order"; has "$(cat .relay/review-1.md)" new
}

test_review_reminder_and_a_new_handoff_never_overlap() {
  new_repo; loop; tabs "Design=t1" "Implement=t2" "Review=t3"; : >.relay/round-1.sent; export RELAY_GRACE=1 RELAY_TIMEOUT=30
  : >"$FAKE_HC/hold-send"
  relay review >"$TMP/a.out" 2>&1 & p=$!                       # the reviewer is idle without a verdict: a reminder ...
  until_there "$FAKE_HC/held-send"
  relay start --no-kick >"$TMP/b.out" 2>&1 & s=$!              # ... is on its way when a handoff begins
  sleep 0.5; eq "$(cat .relay/log 2>/dev/null | grep -c ' start: handoff ')" 0 "handoffs begun while the review reminds"
  rm "$FAKE_HC/hold-send"; wait $p; eq $? 2 "exit of the review"; wait $s; eq $? 0 "exit of relay start"
  eq "$(sent)" 1 "reminders sent"
}

test_lock_is_never_taken_from_its_holder() {
  new_repo; loop; tabs "Design=t1" "Implement=t2" "Review=t3"
  mkdir -p "$TMP/nosleep"; printf '#!/bin/sh\n' >"$TMP/nosleep/sleep"; chmod +x "$TMP/nosleep/sleep"   # waits cost no time
  sleep 60 & h=$!; ln -s "$h" .relay/lock                       # a live holder, for longer than any wait
  out=$(PATH=$TMP/nosleep:$PATH relay start --no-kick 2>&1); eq $? 2 "exit while a live process holds the lock"
  has "$out" "has been held by process $h for a minute. Nothing was done"
  eq "$(readlink .relay/lock)" "$h" "the lock, left to its holder"
  eq "$(cat .relay/log 2>/dev/null | grep -c ' start: handoff ')" 0 "handoffs begun"
  kill "$h"; wait "$h" 2>/dev/null                              # the holder ends without letting go
  out=$(relay start --no-kick 2>&1); eq $? 2 "exit once the holder is gone"
  has "$out" "which no longer runs. Nothing was done"; eq "$(readlink .relay/lock)" "$h" "the lock, left in place"
  rm .relay/lock; relay start --no-kick >/dev/null; eq $? 0 "exit once the lock is removed"

  reviewer_writes PASS; : >"$FAKE_HC/hold-send"
  PATH=$TMP/nosleep:$PATH relay review >"$TMP/a.out" 2>&1 & p=$!
  until_there "$FAKE_HC/held-send"                              # the review holds the lock while its request waits ...
  sleep 60 & h=$!; rm .relay/lock; ln -s "$h" .relay/lock       # ... when another process's lock takes its place
  rm "$FAKE_HC/hold-send"; wait $p; eq $? 2 "exit of the review, which cannot take that lock"
  eq "$(readlink .relay/lock)" "$h" "a lock the review does not hold, left alone"
  kill "$h"; wait "$h" 2>/dev/null; rm -f .relay/lock
}

test_review_reminder_looks_again_after_waiting_for_the_lock() {
  new_repo; loop; export RELAY_GRACE=0 RELAY_TIMEOUT=30
  on_send "hc set-status t3 working; ( sleep 1; printf 'ok\nVERDICT: PASS\n' >'$REPO/.relay/review-1.md'; hc set-status t3 done ) >/dev/null 2>&1 &"
  : >"$FAKE_HC/hold-send"
  relay review >"$TMP/a.out" 2>&1 & a=$!                        # A sends round 1 and holds the lock while it waits ...
  until_there "$FAKE_HC/held-send"
  relay review >"$TMP/b.out" 2>&1 & b=$!                        # ... B sees the round open and the reviewer idle, and
  sleep 0.8; rm "$FAKE_HC/hold-send"                            # waits for the lock to remind it; A's request starts work
  wait $a; eq $? 0 "exit of A"; wait $b; eq $? 0 "exit of B"
  eq "$(sent)" 1 "messages sent, and no reminder to a working reviewer"
}

test_review_request_looks_again_after_waiting_for_the_lock() {
  new_repo; loop; export RELAY_TIMEOUT=30
  slow jq '*'; : >"$FAKE_HC/hold-jq"
  PATH=$TMP/slow:$PATH relay review >"$TMP/b.out" 2>&1 & b=$!  # B is about to send round 1 ...
  until_there "$FAKE_HC/held-jq"
  : >"$FAKE_HC/hold-send"; : >"$FAKE_HC/send-fails"
  relay review >"$TMP/a.out" 2>&1 & a=$!                        # ... when A claims it; A's request waits, then fails
  until_there "$FAKE_HC/held-send"
  rm "$FAKE_HC/hold-jq"; sleep 0.8                              # B sees the reviewer idle and waits for the lock
  hc set-status t3 working; rm "$FAKE_HC/hold-send"             # meanwhile the person starts something in the review tab
  wait $a; eq $? 4 "exit of A"; rm "$FAKE_HC/send-fails"
  reviewer_writes PASS; sleep 0.5; hc set-status t3 done
  wait $b; eq $? 0 "exit of B"; has "$(cat "$TMP/b.out")" "round 1 of 5, VERDICT: PASS"
  eq "$(sent)" 1 "requests sent, none to a working reviewer"
}

test_review_waiting_on_a_round_whose_request_failed_ends() {
  new_repo; loop; export RELAY_GRACE=0 RELAY_TIMEOUT=30
  : >"$FAKE_HC/hold-send"; : >"$FAKE_HC/send-fails"
  relay review >"$TMP/a.out" 2>&1 & a=$!                        # A claims round 1; its request waits, then fails ...
  until_there "$FAKE_HC/held-send"; : >"$FAKE_HC/hold-get-t3"
  relay review >"$TMP/b.out" 2>&1 & b=$!                        # ... while B waits on round 1 and would remind the reviewer
  until_there "$FAKE_HC/held-get-t3"                            # B has seen round 1 open: its first look at the reviewer
  rm "$FAKE_HC/hold-get-t3"; sleep 0.5; rm "$FAKE_HC/hold-send"
  wait $a; eq $? 4 "exit of A"; wait $b; eq $? 2 "exit of B"
  has "$(cat "$TMP/b.out")" "round 1 is no longer open"; eq "$(sent)" 0 "messages sent for a round that was never sent"
}

test_stop_waits_for_a_review_that_is_sending() {
  new_repo; loop; : >"$FAKE_HC/hold-send"
  relay review >"$TMP/a.out" 2>&1 & p=$!
  until_there "$FAKE_HC/held-send"                              # the review holds the lock while its request waits ...
  relay stop >/dev/null & s=$!                                  # ... when the person stops the loop
  sleep 0.5; isnt test -e .relay/stopped
  rm "$FAKE_HC/hold-send"; wait $s; is test -e .relay/stopped
  wait $p; eq $? 2 "exit of the review"; has "$(cat "$TMP/a.out")" "the loop is stopped"
}

test_review_waits_for_a_handoff_to_be_set_up() {
  new_repo; loop; tabs "Design=t1" "Implement=t2" "Review=t3"; term t4 idle; export RELAY_TIMEOUT=3 RELAY_GRACE=1
  term t3 working; : >"$FAKE_HC/hold-wait"; bg_review          # a review waits for a busy reviewer ...
  until_waiting; : >"$FAKE_HC/hold-get-t4"
  relay start --no-kick --implementer t2 --reviewer t4 >"$TMP/b.out" 2>&1 & p=$!
  until_there "$FAKE_HC/held-get-t4"                            # ... when a handoff begins; its reviewer is not recorded yet
  hc set-status t3 done; rm "$FAKE_HC/hold-wait"                # the old reviewer is free
  bg_exit; eq "$E" 2 "exit of the waiting review"; eq "$(sent)" 0 "requests sent"
  has "$(cat "$TMP/a.out")" "a new handoff (relay start) has replaced the loop"

  reviewer_writes PASS
  out=$(relay review 2>&1); eq $? 2 "exit while relay start runs"; has "$out" "relay start is setting up a handoff"
  eq "$(sent)" 0 "requests sent"; isnt test -e .relay/round-1.sent
  rm "$FAKE_HC/hold-get-t4"; wait $p; eq $? 0 "exit of relay start"
  out=$(relay review); eq $? 0 "exit once the handoff is set up"; has "$out" "round 1 of 5, VERDICT: PASS"
  eq "$(cut -f1 "$FAKE_HC/sent.log")" t4 "the reviewer of the new handoff got the request"
}

# ---- review: the timeout counts only the time the reviewer is not working ------

test_review_request_waits_on_a_working_reviewer_past_the_timeout() {
  new_repo; loop; export RELAY_TIMEOUT=1
  term t3 working; ( sleep 1.5; hc set-status t3 done ) &      # busy with something else for longer than the timeout
  reviewer_writes PASS
  out=$(relay review); eq $? 0 exit
  has "$out" "round 1 of 5, VERDICT: PASS"; eq "$(sent)" 1 "requests sent"
}

test_review_verdict_waits_on_a_working_reviewer_past_the_timeout() {
  new_repo; loop; : >.relay/round-1.sent; export RELAY_TIMEOUT=2 RELAY_GRACE=0
  term t3 working                                               # on the review for longer than the timeout,
  ( sleep 2.5; hc set-status t3 blocked permission "run the tests?"   # then a prompt the person answers at once
    sleep 0.5; hc set-status t3 working
    sleep 0.2; printf 'ok\nVERDICT: PASS\n' >.relay/review-1.md; hc set-status t3 done ) &
  out=$(relay review); eq $? 0 exit
  has "$out" "round 1 of 5, VERDICT: PASS"
  eq "$(sent)" 0 "messages sent, and no reminder to a blocked reviewer"; isnt test -e .relay/needs-human
}

test_review_gives_up_after_the_timeout_in_all_without_work() {
  new_repo; loop; export RELAY_TIMEOUT=4 RELAY_GRACE=1
  term t3 none; ( sleep 2.6; hc set-status t3 idle ) &         # a trust question, answered after a while,
  on_send 'hc set-status t3 blocked permission "write the review file?"'   # then a prompt in the middle of the review
  t0=$(now); out=$(relay review); eq $? 4 exit
  has "$out" "no verdict for round 1: reviewer t3 is blocked on a prompt"; has "$out" "waited 4s in all"
  is test -s .relay/needs-human; eq "$(sent)" 1 "requests sent, and no reminder to a blocked reviewer"
  eq "$(jq -n --argjson t "$t0" 'now - $t < 6')" true "under 6s"   # one limit for the whole call; one for each wait would take 6.6s
}

test_verdict_line_forms() {
  new_repo; loop; : >.relay/round-1.sent
  for v in 'VERDICT: PASS' '**VERDICT: PASS**' 'VERDICT: PASS.' '> VERDICT: PASS' '## VERDICT: PASS' '`VERDICT: PASS`' \
           $'VERDICT: PASS\r' $'VERDICT: PASS  \n\n \n'; do
    printf 'body\n%s\n' "$v" >.relay/review-1.md
    has "$(relay status)" "round 1 of 5: PASS"
  done
  for v in 'VERDICT: MAYBE' 'verdict: pass' 'so VERDICT: PASS it is' 'VERDICT: PASS or VERDICT: FAIL'; do
    printf 'body\n%s\n' "$v" >.relay/review-1.md
    has "$(relay status)" "round 1 of 5: waiting for the reviewer"
  done
}

# ---- start: finding and starting the agents -------------------------------------

test_start_needs_a_spec() {
  new_repo
  out=$(relay start 2>&1); eq $? 2 exit; has "$out" "GOAL.md first"
}

test_start_uses_this_features_tabs() {
  new_repo; spec; term t2 "done"; term t3 idle; term t4 idle; term t5 idle
  tabs "#7 Foo - Design=t1" "#8 Bar - Implement=t4" "Implement=t5" "#7 Foo - Implement=t2" "#7 Foo - Review=t3"
  out=$(relay start --no-kick); eq $? 0 exit
  eq "$(cat .relay/implementer)" t2 implementer; eq "$(cat .relay/reviewer)" t3 reviewer
  eq "$(cat .relay/base)" "$(git rev-parse HEAD)" base; eq "$(cat .relay/max)" 5 cap
  is cmp -s .relay/REVIEWER.md "$HERE/../reviewer-brief.md"
  is grep -qxF '.relay/' .git/info/exclude
  isnt test -e "$FAKE_HC/run.log"; eq "$(sent)" 0 "messages sent"
  has "$out" "not kicked"
}

test_start_never_takes_another_features_tab() {
  new_repo; spec; term t4 idle; term t5 idle; term t6 idle; term t7 idle
  tabs "#7 Foo - Design=t1" "#8 Bar - Implement=t4" "Implement=t5" "#8 Bar - Review=t6" "#70 Baz - Review=t7"
  out=$(relay who)
  has "$out" "this tab: #7 Foo - Design, feature #7"
  has "$out" "implementer: t5 (idle), already running"   # the shared tab, not #8's
  has "$out" "reviewer: none yet"                        # #8 and #70 are other features
}

test_start_starts_missing_agents_in_new_tabs() {
  new_repo; spec; tabs "#7 Foo - Design=t1"
  export RELAY_IMPL_CMD='claude --model x' RELAY_REVIEW_CMD='codex --no-daemon' RELAY_SHELL=/bin/mysh
  out=$(relay start --no-kick); eq $? 0 exit
  has "$out" "started now: implementer reviewer"
  is grep -qE -- "--name relay-$(basename "$REPO")-[0-9a-f]{4}-7-impl --cwd $REPO -- /bin/mysh -lic exec claude --model x\$" "$FAKE_HC/run.log"
  is grep -qE -- "--name relay-$(basename "$REPO")-[0-9a-f]{4}-7-review --cwd $REPO -- /bin/mysh -lic exec codex --no-daemon\$" "$FAKE_HC/run.log"
  eq "$(jq -c '[.value.spaces[0].tabs[] | [.name, .root.children[0].content.terminal]]' "$FAKE_HC/doc.json")" \
     '[["#7 Foo - Design","t1"],["#7 Foo - Implement","t102"],["#7 Foo - Review","t103"]]' "tabs"
  eq "$(cat .relay/implementer) $(cat .relay/reviewer)" "t102 t103" "recorded terminals"
}

test_start_reuses_agents_it_started_before() {
  new_repo; spec; tabs "Design=t1"
  relay start --no-kick >/dev/null
  out=$(relay start --no-kick); eq $? 0 exit
  eq "$(wc -l <"$FAKE_HC/run.log" | tr -d ' ')" 2 "agents started over two handoffs"
  hasnt "$out" "started now"
}

test_start_keeps_the_tab_when_the_layout_changes_under_it() {
  new_repo; spec; tabs "Design=t1"; : >"$FAKE_HC/conflict-once"
  relay start --no-kick >/dev/null; eq $? 0 exit
  eq "$(jq -r '[.value.spaces[0].tabs[].name] | join(", ")' "$FAKE_HC/doc.json")" "Design, Implement, Review" tabs
}

test_start_outside_the_app_still_starts_agents() {
  new_repo; spec; term t9 idle; tabs "Somewhere else=t9"
  out=$(relay start --no-kick); eq $? 0 exit
  has "$out" "is running but could not be placed in a tab (hc attach relay-$(basename "$REPO")-"
  eq "$(cat .relay/implementer) $(cat .relay/reviewer)" "t103 t104" "recorded terminals"
  eq "$(jq -r '.value.spaces[0].tabs | length' "$FAKE_HC/doc.json")" 1 "tabs in the layout"
}

test_start_never_takes_another_repositorys_agents() {
  new_repo; term t9 idle; tabs "Somewhere else=t9"   # no tabs to go by, only the names relay gave its agents
  for d in a b; do
    mkdir -p "$TMP/x$N/company-service-$d" && cd "$TMP/x$N/company-service-$d" || exit 2
    git init -q . && git commit -q --allow-empty -m init; spec
    out=$(relay start --no-kick 2>&1); eq $? 0 "exit in repository $d"
    has "$out" "started now: implementer reviewer"
  done
  eq "$(wc -l <"$FAKE_HC/run.log" | tr -d ' ')" 4 "agents started for two repositories"
  out=$(relay start --no-kick 2>&1); hasnt "$out" "started now"   # its own are found again
}

test_start_renames_a_tab_it_made_when_the_task_changes() {
  new_repo; spec; tabs "Login page - Design=t1"
  relay start --no-kick >/dev/null 2>&1
  eq "$(tab_names)" "Login page - Design, Login page - Implement, Login page - Review" "tabs for the first task"
  retab "Login page - Design" "Signup - Design"                               # the person moves on to the next task
  out=$(relay start --no-kick 2>&1); eq $? 0 exit
  eq "$(tab_names)" "Signup - Design, Signup - Implement, Signup - Review" "tabs for the next task"
  eq "$(wc -l <"$FAKE_HC/run.log" | tr -d ' ')" 2 "agents started in all"     # the same two agents serve it
  has "$out" 'the tab "Login page - Implement" is now "Signup - Implement"'
}

test_start_leaves_the_names_of_tabs_the_person_opened() {
  new_repo; spec; term t2 "done"; term t3 idle; tabs "Signup - Design=t1" "Implement=t2" "Second look - Review=t3"
  relay start --no-kick >/dev/null 2>&1; eq $? 0 exit
  eq "$(cat .relay/implementer) $(cat .relay/reviewer)" "t2 t3" "recorded terminals"
  eq "$(tab_names)" "Signup - Design, Implement, Second look - Review" tabs
}

test_start_keeps_a_name_the_person_gave_its_tab_for_the_same_task() {
  new_repo; spec; tabs "#7 Foo - Design=t1"
  relay start --no-kick >/dev/null 2>&1
  retab "#7 Foo - Implement" "#7 Foo - Implement, the auth part"
  relay start --no-kick >/dev/null 2>&1; eq $? 0 exit
  eq "$(tab_names)" "#7 Foo - Design, #7 Foo - Implement, the auth part, #7 Foo - Review" tabs
}

# hc takes a name of 32 characters at most. The fake hc refuses a longer one,
# as the real hc does, so a start that succeeds here used names that fit.
long_repo() { # <this terminal's tab name>: a repository whose folder name is long
  new_repo; tabs "$1=t1"
  mkdir -p "$TMP/x$N/dashboard-services" && cd "$TMP/x$N/dashboard-services" || exit 2
  git init -q . && git commit -q --allow-empty -m init; spec
}

test_start_names_its_agents_within_what_hc_allows() {
  long_repo "#345 - Design"
  out=$(relay start --no-kick 2>&1); eq $? 0 "exit with a three-digit issue"
  has "$out" "started now: implementer reviewer"
  is grep -qE -- "--name relay-dashboard-[0-9a-f]{4}-345-impl " "$FAKE_HC/run.log"
  is grep -qE -- "--name relay-dashboard-[0-9a-f]{4}-345-review " "$FAKE_HC/run.log"
  long_repo "#123456 - Design"
  out=$(relay start --no-kick 2>&1); eq $? 0 "exit with a six-digit issue"
  is grep -qE -- "--name relay-dashboa-[0-9a-f]{4}-123456-impl " "$FAKE_HC/run.log"
  is grep -qE -- "--name relay-dashboa-[0-9a-f]{4}-123456-review " "$FAKE_HC/run.log"   # 32 characters
}

test_start_keeps_a_name_that_already_fits() {
  long_repo "#7 - Design"   # relay-dashboard-se-<hash>-7-review is 32 characters, so nothing is cut
  relay start --no-kick >/dev/null 2>&1; eq $? 0 exit
  is grep -qE -- "--name relay-dashboard-se-[0-9a-f]{4}-7-impl " "$FAKE_HC/run.log"
  is grep -qE -- "--name relay-dashboard-se-[0-9a-f]{4}-7-review " "$FAKE_HC/run.log"
}

test_start_says_why_hc_would_not_start_an_agent() {
  new_repo; spec; tabs "Design=t1"
  echo '{"error":{"kind":"busy","message":"the core is shutting down"}}' >"$FAKE_HC/run-fails"
  out=$(relay start --no-kick 2>&1); eq $? 2 exit
  has "$out" "could not start the implementer"
  has "$out" "the core is shutting down"; hasnt "$out" '{"error"'   # hc's message, not its raw JSON
  echo 'hc: no such shell' >"$FAKE_HC/run-fails"
  out=$(relay start --no-kick 2>&1); eq $? 2 exit
  has "$out" "hc: no such shell"                                    # plain text is shown as it is
}

test_start_kicks_with_a_typed_slash_command() {
  new_repo; spec; term t2 "done"; term t3 idle; tabs "Design=t1" "Implement=t2" "Review=t3"
  printf '#!/bin/sh\n[ "$2" = "/relay build" ] && echo SID-9 >"%s/.relay/session"\n' "$REPO" >"$FAKE_HC/on-send"
  chmod +x "$FAKE_HC/on-send"
  out=$(relay start); eq $? 0 exit
  has "$out" "has claimed the loop"
  eq "$(cat "$FAKE_HC/sent.log")" "t2	typed	/relay build" "what was sent"
}

test_start_types_nothing_into_a_busy_or_silent_implementer() {
  new_repo; spec; term t2 working; term t3 idle; tabs "Design=t1" "Implement=t2" "Review=t3"
  export RELAY_BOOT_WAIT=1
  out=$(relay start 2>&1); eq $? 2 "exit, busy"; has "$out" "is not free (working"
  term t2 none
  out=$(relay start 2>&1); eq $? 2 "exit, silent"; has "$out" "reports no status to hc"
  term t2 blocked permission "trust this folder"; export RELAY_BOOT_WAIT=60
  s0=$SECONDS; out=$(relay start 2>&1); eq $? 2 "exit, at a prompt"
  has "$out" "is waiting on a prompt only a person can answer (permission: trust this folder)"
  is test $((SECONDS - s0)) -lt 10   # no point waiting for a person
  eq "$(sent)" 0 "messages sent"
}

test_start_says_when_the_reviewer_is_not_ready() {
  new_repo; spec; term t2 "done"; term t3 none; tabs "Design=t1" "Implement=t2" "Review=t3"
  out=$(relay start --no-kick); eq $? 0 exit
  has "$out" "note: reviewer t3 is not ready (none)"; has "$out" "The first review waits for that"
}

test_start_refuses_a_wrong_pair() {
  new_repo; spec; term t2 idle; tabs "Design=t1"
  out=$(relay start --implementer t2 --reviewer t2 2>&1); eq $? 2 "exit, same terminal"; has "$out" "are the same terminal"
  out=$(relay start --implementer t1 --reviewer t2 2>&1); eq $? 2 "exit, itself"; has "$out" "cannot be its own"
  out=$(relay start --no-create 2>&1); eq $? 2 "exit, none found"; has "$out" "no implementer terminal"
}

test_start_archives_the_previous_handoff() {
  new_repo; loop; tabs "Design=t1" "Implement=t2" "Review=t3"
  : >.relay/round-1.sent; printf 'x\nVERDICT: FAIL\n' >.relay/review-1.md; echo r >.relay/response-1.md; : >.relay/stopped
  relay start --no-kick >/dev/null; eq $? 0 exit
  eq "$(ls .relay/history/*/ | tr '\n' ' ')" "response-1.md review-1.md round-1.sent " archived
  isnt test -e .relay/review-1.md; isnt test -e .relay/stopped; isnt test -e .relay/session
  has "$(relay status)" "round 0 of 5: no review requested yet"
}

test_claim_records_the_session() {
  new_repo; spec; term t2 working
  out=$(relay claim 2>&1); eq $? 2 "exit outside Claude Code"; has "$out" "inside a Claude Code session"
  out=$(HC_TERMINAL_ID=t2 CLAUDE_CODE_SESSION_ID=SID-7 relay claim); eq $? 0 exit
  eq "$(cat .relay/session)" SID-7 session; eq "$(cat .relay/implementer)" t2 implementer
}

# ---- settings and doctor ------------------------------------------------------

test_config_file_is_read_not_run_and_the_environment_wins() {
  new_repo; tabs "Design=t1"; mkdir -p "$XDG_CONFIG_HOME/relay"
  printf '# mine\n  RELAY_IMPL_CMD = claude --model big  \nRELAY_REVIEW_CMD="codex --no-daemon -m other"\nRELAY_MAX_ROUNDS=$(touch %s/ran)\nRELAY_TIMEOUT=77\n' \
    "$REPO" >"$XDG_CONFIG_HOME/relay/config"
  out=$(relay who)
  has "$out" "start would run: claude --model big"
  has "$out" "start would run: codex --no-daemon -m other"
  isnt test -e ran
  has "$(RELAY_IMPL_CMD='claude --model small' relay who)" "start would run: claude --model small"
  out=$(relay doctor); has "$out" "cap 5 rounds, up to 77s per review"   # a cap that is no number falls back
  isnt test -e ran
}

test_config_keeps_quotes_and_spaces_inside_a_value() {
  new_repo; tabs "Design=t1"; mkdir -p "$XDG_CONFIG_HOME/relay"
  cat >"$XDG_CONFIG_HOME/relay/config" <<'EOF'
RELAY_IMPL_CMD="claude" --append-system-prompt "be  brief"
RELAY_REVIEW_CMD='codex -c model="o  3"'
EOF
  out=$(relay who)
  has "$out" 'start would run: "claude" --append-system-prompt "be  brief"'
  has "$out" 'start would run: codex -c model="o  3"'
}

test_config_the_cap_and_timeout_of_the_handoff_win_over_the_environment() {
  new_repo; loop; echo 1 >.relay/max; echo 1 >.relay/timeout; export RELAY_MAX_ROUNDS=9 RELAY_TIMEOUT=60
  term t3 none
  s0=$SECONDS; out=$(relay review); eq $? 4 "exit, reviewer silent"
  is test $((SECONDS - s0)) -lt 10                             # the 1s of the handoff, not the 60s of this tab
  hc set-status t3 idle; reviewer_writes FAIL
  out=$(relay review); eq $? 3 "exit at the cap of the handoff"; has "$out" "round cap reached (1 rounds"
  eq "$(gate "$(hook SID-1)")" 0 "gate at the cap of the handoff"
}

test_doctor_ready() {
  new_repo; tabs "Design=t1"; export RELAY_SHELL=/bin/sh RELAY_IMPL_CMD='ls -l' RELAY_REVIEW_CMD='cat'
  out=$(CLAUDE_CODE_SESSION_ID=S relay doctor 2>&1); eq $? 0 exit
  has "$out" "terminal t1 reports status to hc (working)"; has "$out" 'herdr app tab: "Design"'
  has "$out" "starts: ls -l"; has "$out" "relay: ready"
}

test_doctor_names_what_is_missing() {
  new_repo; export RELAY_SHELL=/bin/sh RELAY_IMPL_CMD='ls' RELAY_REVIEW_CMD='no-such-agent-xyz --flag'
  out=$(relay doctor 2>&1); eq $? 2 "exit, agent missing"
  has "$out" "FAIL  no-such-agent-xyz was not found"; has "$out" "in no herdr app tab"

  export RELAY_REVIEW_CMD='cat'; term t1 none
  out=$(CLAUDE_CODE_SESSION_ID=S relay doctor 2>&1); eq $? 2 "exit, no status from Claude Code"
  has "$out" "reports no status to hc"
  out=$(relay doctor 2>&1); eq $? 0 "exit, plain shell without status"

  PATH=$TMP/nohc:/usr/bin:/bin
  out=$(relay doctor 2>&1); eq $? 2 "exit, no hc"; has "$out" "FAIL  hc is not on PATH"
}

# ---- wait: the design tab follows the loop ----------------------------------------

state() { find .relay -type f -exec cksum {} + | sort; }   # every file in .relay/, to show that a command changed nothing

test_wait_reports_a_pass_with_the_implementers_report_and_changes_nothing() {
  new_repo; loop; term t2 done
  : >.relay/round-1.sent; printf 'fine\nVERDICT: PASS\n' >.relay/review-1.md; echo "built it, nothing left open" >.relay/report.md
  was=$(state); out=$(relay wait); eq $? 0 exit; eq "$(state)" "$was" ".relay/ after relay wait"
  has "$out" "the loop passed: round 1 of 5"; has "$out" "built it, nothing left open"
  has "$out" "check the result yourself"; eq "$(sent)" 0 "messages sent"
  has "$out" "run relay close"                                # a clean pass ends with the two tabs closed
}

test_wait_returns_only_when_the_loop_ends_and_the_report_is_written() {
  new_repo; loop; export RELAY_GRACE=1
  : >.relay/round-1.sent; printf 'x\nVERDICT: FAIL\n' >.relay/review-1.md   # a failed round with rounds left: the loop goes on
  ( sleep 1.2; : >.relay/round-2.sent; printf 'ok\nVERDICT: PASS\n' >.relay/review-2.md   # round 2 passes, and the
    sleep 0.8; echo "two rounds" >.relay/report.md; hc set-status t2 done ) &              # implementer writes its report
  t0=$(now); out=$(relay wait); eq $? 0 exit
  has "$out" "the loop passed: round 2 of 5"; has "$out" "two rounds"
  eq "$(jq -n --argjson t "$t0" 'now - $t > 1.9')" true "returned once the report was there"
}

test_wait_says_so_when_the_implementer_left_no_report() {
  new_repo; loop; export RELAY_GRACE=1; term t2 done
  : >.relay/round-1.sent; printf 'fine\nVERDICT: PASS\n' >.relay/review-1.md
  out=$(relay wait); eq $? 0 exit; has "$out" "wrote no .relay/report.md"; has "$out" "its tab (t2)"
}

test_wait_reports_the_round_cap() {
  new_repo; loop; echo 1 >.relay/max; term t2 done; echo "still open: the race" >.relay/report.md
  : >.relay/round-1.sent; printf 'x\nBLOCKER a:1: bad\nVERDICT: FAIL\n' >.relay/review-1.md
  out=$(relay wait); eq $? 3 exit
  has "$out" "stopped at the round cap: round 1 of 1 is still FAIL"; has "$out" "still open: the race"
  has "$out" "Leave the implement and review tabs open"; hasnt "$out" "run relay close"   # the person decides there
}

test_wait_reports_what_needs_a_person_once_then_again_waits_for_it() {
  new_repo; loop; relay pause "one file or two?" >/dev/null
  out=$(relay wait); eq $? 4 "exit on a pause"
  has "$out" "one file or two?"; has "$out" "implement tab (t2)"; has "$out" "relay wait --again"
  relay wait --again >"$TMP/a.out" 2>&1 & p=$!                  # the pause it already reported is not reported twice ...
  sleep 1; is kill -0 $p
  rm .relay/paused; echo "reviewer t3 is blocked on a prompt" >.relay/needs-human   # ... the next thing to need a person is
  wait $p; eq $? 4 "exit on needs-human"; has "$(cat "$TMP/a.out")" "reviewer t3 is blocked on a prompt"
  hasnt "$(cat "$TMP/a.out")" "one file or two?"
}

# A marker can be gone between a look at it and the read (the person answers a
# pause while relay wait polls), and it is empty for an instant while it is
# written. A folder stands in for the first: it is there, and reading it fails.
test_wait_takes_a_marker_only_once_it_can_be_read() {
  new_repo; loop; mkdir .relay/paused; : >.relay/needs-human
  relay wait >"$TMP/a.out" 2>&1 & p=$!
  sleep 1; is kill -0 $p                                        # neither is a pause or a call for a person yet
  eq "$(cat "$TMP/a.out")" "" "output while nothing can be read"
  rmdir .relay/paused; echo "reviewer t3 is blocked on a prompt" >.relay/needs-human
  wait $p; eq $? 4 exit; has "$(cat "$TMP/a.out")" "reviewer t3 is blocked on a prompt"
}

test_status_takes_a_marker_only_once_it_can_be_read() {
  new_repo; loop; mkdir .relay/paused; : >.relay/needs-human
  out=$(relay status 2>&1); eq $? 0 exit
  hasnt "$out" "paused"; hasnt "$out" "needs a person"; hasnt "$out" "cat:"
}

test_wait_reports_an_agent_at_a_prompt_and_a_lost_implementer() {
  new_repo; loop; export RELAY_GRACE=1
  hc set-status t2 blocked permission "run npm test?"
  out=$(relay wait); eq $? 4 "exit on a blocked implementer"
  has "$out" "implementer t2 is at a prompt only a person can answer"; has "$out" "run npm test?"
  hc set-status t2 working; hc set-status t3 blocked permission "write the review?"
  out=$(relay wait); eq $? 4 "exit on a blocked reviewer"; has "$out" "reviewer t3 is at a prompt only a person can answer"
  hc set-status t3 idle; rm "$FAKE_HC/terms/t2.json"
  out=$(relay wait); eq $? 4 "exit on a lost implementer"; has "$out" "implementer terminal t2 is gone"
}

test_wait_reports_a_loop_that_no_longer_moves() {
  new_repo; loop; echo 1 >.relay/timeout; export RELAY_GRACE=1; term t2 done   # neither agent works, and nothing says why
  : >.relay/round-1.sent; printf 'x\nVERDICT: FAIL\n' >.relay/review-1.md
  out=$(relay wait); eq $? 4 exit; has "$out" "neither agent has worked for 1s"
}

test_wait_ends_with_its_loop() {
  new_repo; loop; tabs "Design=t1" "Implement=t2" "Review=t3"
  relay wait >"$TMP/a.out" 2>&1 & p=$!
  sleep 0.6; relay stop >/dev/null; wait $p; eq $? 2 "exit after relay stop"; has "$(cat "$TMP/a.out")" "the loop was stopped"

  rm .relay/stopped; : >"$FAKE_HC/hold-get-t2"
  relay wait >"$TMP/a.out" 2>&1 & p=$!
  until_there "$FAKE_HC/held-get-t2"; rm "$FAKE_HC/hold-get-t2"   # it is following this handoff ...
  relay start --no-kick >/dev/null                              # ... when the next one begins
  wait $p; eq $? 2 "exit after a new handoff"; has "$(cat "$TMP/a.out")" "a new handoff (relay start) has replaced the loop"
}

test_wait_needs_a_loop() {
  new_repo; out=$(relay wait 2>&1); eq $? 2 exit; has "$out" "no loop here"
}

test_start_archives_the_implementers_report() {
  new_repo; loop; tabs "Design=t1" "Implement=t2" "Review=t3"; echo "the old report" >.relay/report.md
  relay start --no-kick >/dev/null; isnt test -e .relay/report.md
  has "$(cat .relay/history/*/report.md 2>/dev/null)" "the old report"
}

# ---- close: the agents and their tabs go when the loop is over ---------------------

started_loop() { # [PASS|FAIL]: a handoff whose agents relay started, t102 to implement and t103 to review; round 1 has that verdict
  new_repo; spec; tabs "#7 Foo - Design=t1" "Notes=t9"
  relay start --no-kick >/dev/null 2>&1
  HC_TERMINAL_ID=t102 CLAUDE_CODE_SESSION_ID=SID-7 relay claim >/dev/null 2>&1
  [ -z "${1:-}" ] || { : >.relay/round-1.sent; printf 'looked\nVERDICT: %s\n' "$1" >.relay/review-1.md; }
}
ALL_TABS="#7 Foo - Design, Notes, #7 Foo - Implement, #7 Foo - Review"
killed() { [ -f "$FAKE_HC/kill.log" ] && tr '\n' ' ' <"$FAKE_HC/kill.log" | sed 's/ $//' || echo none; }   # the terminals ended so far

test_close_ends_the_agents_relay_started_and_removes_their_tabs() {
  started_loop PASS; eq "$(tab_names)" "$ALL_TABS" "tabs before"
  out=$(relay close 2>&1); eq $? 0 exit
  eq "$(killed)" "t102 t103" "agents ended"
  eq "$(tab_names)" "#7 Foo - Design, Notes" "tabs after"
  isnt test -e "$FAKE_HC/terms/t102.json"; isnt test -e "$FAKE_HC/terms/t103.json"   # their finished records are cleared too
  has "$out" "closed the implementer t102"; has "$out" "closed the reviewer t103"
  has "$out" "claude --resume SID-7"                                               # the way back to its conversation
  is grep -q "closed: implementer t102, reviewer t103" .relay/log
}

test_close_leaves_agents_the_person_opened() {
  new_repo; loop; term t2 "done"; tabs "Design=t1" "Implement=t2" "Review=t3"
  : >.relay/round-1.sent; printf 'fine\nVERDICT: PASS\n' >.relay/review-1.md
  out=$(relay close 2>&1); eq $? 0 exit
  eq "$(killed)" none "agents ended"; eq "$(tab_names)" "Design, Implement, Review" tabs
  has "$out" "left open: the implementer t2"; has "$out" "left open: the reviewer t3"
}

test_close_ends_only_its_own_agent_of_a_mixed_pair() {
  new_repo; spec; term t2 "done"; tabs "Design=t1" "Implement=t2"
  relay start --no-kick >/dev/null 2>&1                                            # no reviewer yet: relay starts one, t103
  : >.relay/round-1.sent; printf 'fine\nVERDICT: PASS\n' >.relay/review-1.md
  out=$(relay close 2>&1); eq $? 0 exit
  eq "$(killed)" t103 "agents ended"; eq "$(tab_names)" "Design, Implement" tabs
  has "$out" "left open: the implementer t2"; has "$out" "closed the reviewer t103"
}

test_close_refuses_while_the_loop_is_running() {
  started_loop                                                                     # handed off, no review yet
  out=$(relay close 2>&1); eq $? 2 "exit before any review"; has "$out" "the loop is still running"
  : >.relay/round-1.sent; printf 'x\nVERDICT: FAIL\n' >.relay/review-1.md         # a failed round with rounds left
  relay close >/dev/null 2>&1; eq $? 2 "exit after a failed round"
  relay pause "one file or two?" >/dev/null                                       # a pause is not an end either
  relay close >/dev/null 2>&1; eq $? 2 "exit while paused"
  eq "$(killed)" none "agents ended"; eq "$(tab_names)" "$ALL_TABS" tabs
}

test_close_works_at_the_round_cap_and_after_a_stop() {
  started_loop FAIL; echo 1 >.relay/max
  relay close >/dev/null 2>&1; eq $? 0 "exit at the cap"; eq "$(killed)" "t102 t103" "agents ended at the cap"
  started_loop; relay stop >/dev/null
  relay close >/dev/null 2>&1; eq $? 0 "exit after a stop"; eq "$(killed)" "t102 t103" "agents ended after a stop"
}

test_close_leaves_a_busy_agent_alone() {
  started_loop PASS; hc set-status t102 working                                   # the implementer is still writing its report
  out=$(relay close 2>&1); eq $? 2 exit
  has "$out" "the implementer t102 is working"; has "$out" "Nothing was closed"
  eq "$(killed)" none "agents ended"                                              # not the idle reviewer either
  hc set-status t102 blocked permission "delete it?"                              # nor one that sits at a prompt
  relay close >/dev/null 2>&1; eq $? 2 "exit while it sits at a prompt"
  eq "$(killed)" none "agents ended"; eq "$(tab_names)" "$ALL_TABS" tabs
}

test_close_is_not_for_an_agent_to_run() {
  started_loop PASS
  out=$(HC_TERMINAL_ID=t102 relay close 2>&1); eq $? 2 exit; has "$out" "from the design tab"
  eq "$(killed)" none "agents ended"
}

test_close_waits_for_an_agent_that_takes_a_moment_to_end() {
  started_loop PASS; : >"$FAKE_HC/kill-lag"
  relay close >/dev/null 2>&1; eq $? 0 exit
  isnt test -e "$FAKE_HC/terms/t102.json"; isnt test -e "$FAKE_HC/terms/t103.json"
  eq "$(tab_names)" "#7 Foo - Design, Notes" tabs
}

test_close_tidies_up_after_an_agent_that_already_ended() {
  started_loop PASS; hc kill t102; rm "$FAKE_HC/kill.log"                          # the implementer ended by itself: its tab is still there
  relay close >/dev/null 2>&1; eq $? 0 exit
  eq "$(killed)" t103 "agents ended"; eq "$(tab_names)" "#7 Foo - Design, Notes" tabs
  isnt test -e "$FAKE_HC/terms/t102.json"
}

test_close_keeps_its_place_when_the_layout_changes_under_it() {
  started_loop PASS; : >"$FAKE_HC/conflict-once"
  relay close >/dev/null 2>&1; eq $? 0 exit; eq "$(tab_names)" "#7 Foo - Design, Notes" tabs
}

test_close_keeps_a_tab_that_holds_another_terminal_too() {
  started_loop PASS                                                                # the person split the implement tab: t9 sits beside the agent
  jq '(.value.spaces[0].tabs[] | select(.name == "#7 Foo - Implement") | .root.children) += [{type: "block", id: "px", content: {terminal: "t9"}}]' \
    "$FAKE_HC/doc.json" >"$FAKE_HC/doc.new" && mv "$FAKE_HC/doc.new" "$FAKE_HC/doc.json"
  relay close >/dev/null 2>&1; eq $? 0 exit
  eq "$(killed)" "t102 t103" "agents ended"; eq "$(tab_names)" "#7 Foo - Design, Notes, #7 Foo - Implement" tabs
}

test_close_says_so_when_the_agents_are_already_gone() {
  started_loop PASS; relay close >/dev/null 2>&1
  out=$(relay close 2>&1); eq $? 0 exit; has "$out" "nothing to close"; eq "$(killed)" "t102 t103" "agents ended, once each"
}

test_close_needs_a_loop() {
  new_repo; out=$(relay close 2>&1); eq $? 2 exit; has "$out" "nothing to close"
}

# ---- which terminal this is ---------------------------------------------------------

# Claude Code can move a conversation to the background. Its commands then
# come from Claude Code's daemon and not from the tab's shell, and their
# environment names the terminal the daemon was first started in: t5 here, a
# tab of another project's space. The conversation belongs to terminal $1,
# where the Claude Code that parked it still runs, and Claude Code's session
# records tie the two together. With `unrecorded` there are no such records.
PIDS=""
setpid() { jq -c --argjson p "$2" '.pid = $p' "$FAKE_HC/terms/$1.json" >"$FAKE_HC/pid.new" && mv "$FAKE_HC/pid.new" "$FAKE_HC/terms/$1.json"; }   # <terminal> <its process>
elsewhere() { # <the terminal this conversation belongs to> [unrecorded]
  local c=$TMP/client$N w i=0
  rm -f "$c"
  sleep 60 & PIDS=$!                                     # the process of t5: no ancestor of a relay call
  term t5 done; setpid t5 "$PIDS"
  sh -c 'sleep 60 & echo $! >"$0"; wait' "$c" & w=$!     # the shell of the tab, and the Claude Code in it
  while [ ! -s "$c" ] && [ "$i" -lt 50 ]; do sleep 0.1; i=$((i + 1)); done
  PIDS="$PIDS $w $(cat "$c")"
  setpid "$1" "$w"
  export HC_TERMINAL_ID=t5 CLAUDE_CONFIG_DIR=$TMP/claude$N
  rm -rf "$CLAUDE_CONFIG_DIR"; mkdir -p "$CLAUDE_CONFIG_DIR/sessions"
  [ "${2:-}" != unrecorded ] || return 0
  jq -n --argjson p $$ '{pid: $p, kind: "bg", jobId: "j0b"}' >"$CLAUDE_CONFIG_DIR/sessions/$$.json"
  jq -n --argjson p "$(cat "$c")" '{pid: $p, kind: "interactive", parkedJobId: "j0b"}' >"$CLAUDE_CONFIG_DIR/sessions/$(cat "$c").json"
}
back() { kill $PIDS 2>/dev/null; wait $PIDS 2>/dev/null; PIDS=""; }   # end the stand-in processes

two_spaces() { # another project's space, holding t5 and a review tab of its own, then this project's with its design tab
  jq -n 'def tab($n; $t): {id: ("tb" + $t), name: $n, root: {type: "row", id: ("tb" + $t),
           children: [{type: "block", id: ("p" + $t), content: {terminal: $t}}]}};
    {version: 7, value: {spaces: [
      {id: "s1", name: "Other", tabs: [tab("Other Work"; "t5"), tab("PR Reviews"; "t8")]},
      {id: "s2", name: "Mine", tabs: [tab("#7 Foo - Design"; "t1")]}]}}' >"$FAKE_HC/doc.json"
  term t8 idle
}
space_tabs() { jq -r --arg s "$1" '[.value.spaces[] | select(.name == $s) | .tabs[].name] | join(", ")' "$FAKE_HC/doc.json"; }   # <space>: its tabs, in order

test_start_puts_the_agents_of_a_background_conversation_in_its_own_space() {
  new_repo; spec; two_spaces; elsewhere t1
  out=$(relay start --no-kick 2>&1); eq $? 0 exit; back
  has "$out" "started now: implementer reviewer"; has "$out" '"#7 Foo - Design" (t1)'
  eq "$(space_tabs Mine)" "#7 Foo - Design, #7 Foo - Implement, #7 Foo - Review" "tabs of this project's space"
  eq "$(space_tabs Other)" "Other Work, PR Reviews" "tabs of the other project's space"
  is grep -qE -- "--name relay-r[0-9]+-[0-9a-f]{4}-7-impl " "$FAKE_HC/run.log"      # named for this tab's issue
  hasnt "$(cat .relay/reviewer)" t8                                               # the other project's review tab is not its reviewer
}

test_start_refuses_a_terminal_id_it_cannot_confirm() {
  new_repo; spec; two_spaces; elsewhere t1 unrecorded
  was=$(state); out=$(relay start --no-kick 2>&1); eq $? 2 exit; back
  has "$out" "names terminal t5"; has "$out" "Nothing was done"; hasnt "$out" "in the background"
  eq "$(state)" "$was" ".relay/ after the refusal"; isnt test -e "$FAKE_HC/run.log"; eq "$(sent)" 0 "messages sent"
  eq "$(space_tabs Other)" "Other Work, PR Reviews" "tabs of the other project's space"
}

test_start_refuses_when_the_tab_that_parked_the_conversation_is_gone() {
  new_repo; spec; two_spaces; elsewhere t1; back        # the records remain, the Claude Code they name has ended
  out=$(relay start --no-kick 2>&1); eq $? 2 exit
  has "$out" "Nothing was done"; isnt test -e "$FAKE_HC/run.log"
}

test_start_refuses_when_two_tabs_claim_the_parked_conversation() {
  new_repo; spec; two_spaces; elsewhere t1
  jq -n --argjson p "${PIDS%% *}" '{pid: $p, kind: "interactive", parkedJobId: "j0b"}' >"$CLAUDE_CONFIG_DIR/sessions/${PIDS%% *}.json"   # t5 says so too
  out=$(relay start --no-kick 2>&1); eq $? 2 exit; back
  has "$out" "Nothing was done"; isnt test -e "$FAKE_HC/run.log"
}

# The daemon outlives the tab it was started in: the terminal its environment
# names may be one hc no longer has.
test_start_finds_the_tab_when_the_terminal_it_is_told_is_gone() {
  new_repo; spec; two_spaces; elsewhere t1; rm "$FAKE_HC/terms/t5.json"
  out=$(relay start --no-kick 2>&1); eq $? 0 exit; back
  eq "$(space_tabs Mine)" "#7 Foo - Design, #7 Foo - Implement, #7 Foo - Review" "tabs of this project's space"
  elsewhere t1 unrecorded; rm "$FAKE_HC/terms/t5.json"
  out=$(relay start --no-kick 2>&1); eq $? 2 "exit without the records"; back
  has "$out" "Nothing was done"
}

test_start_takes_a_terminal_at_its_word_when_hc_names_no_process() {
  new_repo; spec; tabs "#7 Foo - Design=t1"
  jq -c 'del(.pid)' "$FAKE_HC/terms/t1.json" >"$FAKE_HC/pid.new" && mv "$FAKE_HC/pid.new" "$FAKE_HC/terms/t1.json"
  out=$(FAKE_HC_PID= relay start --no-kick 2>&1); eq $? 0 exit; has "$(tab_names)" "#7 Foo - Implement"
}

# The Claude Code in the tab was started again and the conversation opened in
# it once more. Its record now names another job, one that is gone, so the
# records no longer tie the tab to the conversation. What does is the title of
# the tab's terminal: Claude Code sets it to the name of the conversation it
# shows, and the record of the conversation's host carries the same name.
rec()    { local f=$CLAUDE_CONFIG_DIR/sessions/$1.json; shift; jq -c "$@" "$f" >"$f.new" && mv "$f.new" "$f"; }   # <process> <jq program>: change its record
titled() { jq -c --arg t "$2" '.title = $t' "$FAKE_HC/terms/$1.json" >"$FAKE_HC/title.new" && mv "$FAKE_HC/title.new" "$FAKE_HC/terms/$1.json"; }   # <terminal> <title>
reopened() { # <the terminal that shows this conversation>
  elsewhere "$1"
  rec $$ '.name = "Plan the thing"'; titled "$1" "Plan the thing"
  rec "$(cat "$TMP/client$N")" '.parkedJobId = "0ld"'
}
another() { # <terminal> [job it parked]: one more Claude Code, in that terminal, with its record
  local c=$TMP/client$N-$1 w i=0
  rm -f "$c"
  sh -c 'sleep 60 & echo $! >"$0"; wait' "$c" & w=$!
  while [ ! -s "$c" ] && [ "$i" -lt 50 ]; do sleep 0.1; i=$((i + 1)); done
  PIDS="$PIDS $w $(cat "$c")"
  setpid "$1" "$w"
  jq -n --argjson p "$(cat "$c")" --arg j "${2:-}" '{pid: $p, kind: "interactive"} + (if $j == "" then {} else {parkedJobId: $j} end)' >"$CLAUDE_CONFIG_DIR/sessions/$(cat "$c").json"
}

test_start_finds_a_conversation_opened_again_in_its_tab_by_the_terminal_title() {
  new_repo; spec; two_spaces; reopened t1
  out=$(relay start --no-kick 2>&1); eq $? 0 exit; back
  has "$out" "started now: implementer reviewer"; has "$out" '"#7 Foo - Design" (t1)'; has "$out" "terminal title"
  eq "$(space_tabs Mine)" "#7 Foo - Design, #7 Foo - Implement, #7 Foo - Review" "tabs of this project's space"
  eq "$(space_tabs Other)" "Other Work, PR Reviews" "tabs of the other project's space"
}

# A tab that parked the conversation and now shows another is not where it is.
test_start_takes_the_tab_that_shows_the_conversation_over_the_one_that_parked_it() {
  new_repo; spec; two_spaces; reopened t1
  another t8 j0b; titled t8 "Something else"
  out=$(relay start --no-kick 2>&1); eq $? 0 exit; back
  has "$out" '"#7 Foo - Design" (t1)'
  eq "$(space_tabs Mine)" "#7 Foo - Design, #7 Foo - Implement, #7 Foo - Review" "tabs of this project's space"
  eq "$(space_tabs Other)" "Other Work, PR Reviews" "tabs of the other project's space"
}

test_start_refuses_when_two_tabs_show_the_conversation() {
  new_repo; spec; two_spaces; reopened t1
  another t8; titled t8 "Plan the thing"
  was=$(state); out=$(relay start --no-kick 2>&1); eq $? 2 exit; back
  has "$out" "Nothing was done"; eq "$(state)" "$was" ".relay/ after the refusal"; isnt test -e "$FAKE_HC/run.log"
  has "$out" "runs this conversation in the background"; has "$out" "(t5) does not say which tab"; hasnt "$out" "was not started from that terminal"
}

# A title counts only on a terminal that a Claude Code runs in. In t8 here
# there is none: what runs below it is this conversation's own host.
test_start_passes_over_a_terminal_that_has_the_title_but_no_claude_code() {
  new_repo; spec; two_spaces; reopened t1
  titled t8 "Plan the thing"
  out=$(relay start --no-kick 2>&1); eq $? 0 exit; back
  eq "$(space_tabs Mine)" "#7 Foo - Design, #7 Foo - Implement, #7 Foo - Review" "tabs of this project's space"
}

# Claude Code's daemon is a child of the Claude Code that started it, so a
# background conversation can run below another tab's terminal: here t5's. The
# terminal that the environment names is then above the command, and it is
# still not the conversation's.
test_start_does_not_take_the_terminal_above_a_background_conversation_for_its_own() {
  new_repo; spec; two_spaces; reopened t1; setpid t5 $$
  out=$(relay start --no-kick 2>&1); eq $? 0 exit; back
  has "$out" '"#7 Foo - Design" (t1)'
  eq "$(space_tabs Mine)" "#7 Foo - Design, #7 Foo - Implement, #7 Foo - Review" "tabs of this project's space"
  eq "$(space_tabs Other)" "Other Work, PR Reviews" "tabs of the other project's space"
}

test_start_refuses_a_background_conversation_it_cannot_place_though_a_terminal_is_above_it() {
  new_repo; spec; two_spaces; elsewhere t1; setpid t5 $$
  rec "$(cat "$TMP/client$N")" 'del(.parkedJobId)'
  was=$(state); out=$(relay start --no-kick 2>&1); eq $? 2 exit; back
  has "$out" "Nothing was done"; eq "$(state)" "$was" ".relay/ after the refusal"; isnt test -e "$FAKE_HC/run.log"
  eq "$(space_tabs Other)" "Other Work, PR Reviews" "tabs of the other project's space"
}

test_start_counts_a_terminal_once_when_two_claude_codes_run_in_it() {
  new_repo; spec; two_spaces; reopened t1
  p=$(jq -r .pid "$FAKE_HC/terms/t1.json"); jq -n --argjson p "$p" '{pid: $p, kind: "interactive"}' >"$CLAUDE_CONFIG_DIR/sessions/$p.json"
  out=$(relay start --no-kick 2>&1); eq $? 0 exit; back
  eq "$(space_tabs Mine)" "#7 Foo - Design, #7 Foo - Implement, #7 Foo - Review" "tabs of this project's space"
}

test_start_does_not_match_a_conversation_without_a_name_to_a_terminal_without_a_title() {
  new_repo; spec; two_spaces; elsewhere t1
  rec "$(cat "$TMP/client$N")" '.parkedJobId = "0ld"'
  out=$(relay start --no-kick 2>&1); eq $? 2 exit; back
  has "$out" "Nothing was done"; isnt test -e "$FAKE_HC/run.log"
}

test_a_refusal_gives_the_command_the_person_can_run_from_a_shell_pane() {
  new_repo; spec; two_spaces; elsewhere t1 unrecorded
  out=$(relay start --no-kick 2>&1); eq $? 2 exit
  has "$out" "shell pane"; has "$out" "relay start --no-kick"; has "$out" "cd $PWD && bash "
  loop; out=$(CLAUDE_CODE_SESSION_ID=SID-9 relay claim 2>&1); eq $? 2 "exit of claim"; back
  hasnt "$out" "shell pane"                                 # claim only works inside Claude Code
}

test_claim_records_the_tab_of_a_conversation_opened_again_in_it() {
  new_repo; loop; term t2 done; reopened t2
  out=$(CLAUDE_CODE_SESSION_ID=SID-9 relay claim 2>&1); eq $? 0 exit; back
  eq "$(cat .relay/implementer)" t2 implementer; is grep -q "claim: session SID-9 in t2" .relay/log
}

test_close_works_from_a_conversation_opened_again_in_its_tab() {
  started_loop PASS; reopened t1
  out=$(relay close 2>&1); eq $? 0 exit; back
  eq "$(killed)" "t102 t103" "agents ended"; eq "$(tab_names)" "#7 Foo - Design, Notes" tabs
}

test_doctor_says_when_it_found_the_tab_by_the_terminal_title() {
  new_repo; two_spaces; export RELAY_SHELL=/bin/sh RELAY_IMPL_CMD='ls' RELAY_REVIEW_CMD='cat'
  reopened t1
  out=$(CLAUDE_CODE_SESSION_ID=S relay doctor 2>&1); eq $? 0 exit; back
  has "$out" "in the background"; has "$out" "terminal title"; has "$out" 'herdr app tab: "#7 Foo - Design"'; has "$out" "relay: ready"
}

test_claim_records_the_tab_a_background_conversation_belongs_to() {
  new_repo; loop; term t2 done; elsewhere t2
  out=$(CLAUDE_CODE_SESSION_ID=SID-9 relay claim 2>&1); eq $? 0 exit; back
  eq "$(cat .relay/implementer)" t2 implementer; is grep -q "claim: session SID-9 in t2" .relay/log
}

test_claim_refuses_a_terminal_id_it_cannot_confirm() {
  new_repo; loop; elsewhere t2 unrecorded
  was=$(state); out=$(CLAUDE_CODE_SESSION_ID=SID-9 relay claim 2>&1); eq $? 2 exit; back
  has "$out" "Nothing was done"; eq "$(state)" "$was" ".relay/ after the refusal"
}

test_close_works_from_a_background_conversation() {
  started_loop PASS; elsewhere t1
  out=$(relay close 2>&1); eq $? 0 exit; back
  eq "$(killed)" "t102 t103" "agents ended"; eq "$(tab_names)" "#7 Foo - Design, Notes" tabs
}

test_close_refuses_a_terminal_id_it_cannot_confirm() {
  started_loop PASS; elsewhere t1 unrecorded
  out=$(relay close 2>&1); eq $? 2 exit; back
  has "$out" "Nothing was done"; eq "$(killed)" none "agents ended"; eq "$(tab_names)" "$ALL_TABS" tabs
}

test_doctor_says_whether_the_terminal_id_is_this_conversations() {
  new_repo; two_spaces; export RELAY_SHELL=/bin/sh RELAY_IMPL_CMD='ls' RELAY_REVIEW_CMD='cat'
  elsewhere t1 unrecorded
  out=$(CLAUDE_CODE_SESSION_ID=S relay doctor 2>&1); eq $? 2 "exit, not confirmed"; back
  has "$out" "FAIL  HC_TERMINAL_ID names terminal t5"; hasnt "$out" 'herdr app tab: "Other Work"'
  elsewhere t1
  out=$(CLAUDE_CODE_SESSION_ID=S relay doctor 2>&1); eq $? 0 "exit, found through the records"; back
  has "$out" "in the background"; has "$out" 'herdr app tab: "#7 Foo - Design"'; has "$out" "relay: ready"
}

# ---- exec mode ------------------------------------------------------------------

exec_loop() { # <what the reviewer does, in sh>: a handoff in exec mode, claimed by S, on a PATH without hc
  new_repo; spec; PATH=$TMP/nohc:/usr/bin:/bin; unset HC_TERMINAL_ID
  X=$TMP/x$N; mkdir -p "$X"
  reviewer_does "$1"
  export RELAY_SHELL=/bin/sh RELAY_EXEC_CMD="$X/codex exec"
  relay start --exec --accept-spec >"$X/start" 2>&1 || no "start failed: $(cat "$X/start")"
  CLAUDE_CODE_SESSION_ID=S relay claim >/dev/null 2>&1 || no "claim failed"
}

reviewer_does() { # <sh code>: it can use $n, the round, and "says PASS" or "says FAIL"
  cat >"$X/codex" <<'EOF'
#!/bin/sh
X=${0%/*}
echo "$*" >>"$X/args"; echo "${HC_TERMINAL_ID:-none}" >>"$X/env"
n=$(sed -n -E 's/.*Write the review to .relay\/(spec\/)?review-([0-9]+)\.md.*/\1\2/p')
case $n in spec/*) d=.relay/spec; n=${n#spec/} ;; *) d=.relay ;; esac
echo "--------"; echo "session id: 0000-$n"; echo "--------"
says() { printf 'checked\n\nVERDICT: %s\n' "$1" >"$d/review-$n.md"; }
EOF
  printf '%s\n' "$1" >>"$X/codex"; chmod +x "$X/codex"
}

runs() { wc -l <"$X/args" | tr -d ' '; }   # how often the reviewer was started
running() { # <process>: it has not ended. In a container an ended one can stay listed, in state Z
  if [ -d /proc/self ]; then grep -qE '^State:[[:space:]]+[^ZX]' "/proc/$1/status" 2>/dev/null; else kill -0 "$1" 2>/dev/null; fi
}

test_exec_loop_runs_without_hc_and_keeps_the_conversation() {
  exec_loop "says FAIL"
  isnt command -v hc; has "$(cat "$X/start")" "run relay claim"
  eq "$(gate "$(hook S)")" 2 "gate before the first review"
  out=$(HC_TERMINAL_ID=t9 relay review); eq $? 0 "exit, round 1"; has "$out" "round 1 of 5, VERDICT: FAIL"
  eq "$(cat "$X/env")" none "the terminal id the reviewer sees"
  eq "$(gate "$(hook S)")" 2 "gate on FAIL"
  out=$(relay review 2>&1); eq $? 2 "exit with no response file"
  echo "1: fixed" >.relay/response-1.md; reviewer_does "says PASS"
  out=$(relay review); eq $? 0 "exit, round 2"; has "$out" "round 2 of 5, VERDICT: PASS"
  eq "$(cat "$X/args")" "$(printf 'exec -\nexec resume 0000-1 -')" "how the reviewer was started"
  has "$(cat .relay/request-2.md)" "reply to round 1 is .relay/response-1.md"
  eq "$(gate "$(hook S)")" 0 "gate on PASS"
  echo "all done" >.relay/report.md
  out=$(relay wait); eq $? 0 "exit of wait"; has "$out" "all done"; hasnt "$out" "relay close"
  has "$(relay close)" "nothing to close"
}

test_exec_waits_until_the_reviewer_has_ended() {
  exec_loop 'says PASS; sleep 2; echo ended >"$X/ended"'
  relay review >/dev/null; eq $? 0 exit; is test -s "$X/ended"
}

test_exec_tries_once_more_then_needs_a_person_then_can_be_run_again() {
  exec_loop "echo it broke"
  out=$(relay review 2>&1); eq $? 4 exit; eq "$(runs)" 2 "reviewer runs"
  has "$out" "it broke"; has "$out" "look at that log"; is test -s .relay/needs-human
  eq "$(tail -1 "$X/args")" "exec -" "the second try starts a new conversation"
  out=$(relay wait); eq $? 4 "exit of wait"; has "$out" ".relay/review-1.log"
  reviewer_does "says PASS"
  out=$(relay review); eq $? 0 "exit once it is repaired"; has "$out" "round 1 of 5, VERDICT: PASS"
}

test_exec_stop_ends_the_reviewer_and_what_it_started() {
  exec_loop 'sleep 60 & echo $! >"$X/kid"; wait'
  relay review >"$TMP/a.out" 2>&1 & P=$!
  until_there "$X/kid"; sleep 0.3; kid=$(cat "$X/kid")
  is running "$kid"; has "$(relay status)" "exec:reviewer (working)"
  relay stop >/dev/null; wait "$P"; eq $? 2 "exit of the waiting review"
  isnt running "$kid"; has "$(relay status)" "exec:reviewer (idle)"
}

test_exec_a_review_that_is_ended_takes_its_reviewer_along_and_can_go_on() {
  exec_loop '[ -e "$X/go" ] || sleep 60; says PASS'
  "$BASH" "$RELAY_SH" review >"$TMP/a.out" 2>&1 & P=$!
  until_there "$X/args"; sleep 0.3; kill "$P"; wait "$P" 2>/dev/null
  has "$(relay status)" "exec:reviewer (idle)"
  eq "$(gate "$(hook S)")" 2 "gate with nothing waiting"
  : >"$X/go"; out=$(relay review); eq $? 0 exit; has "$out" "round 1 of 5, VERDICT: PASS"; eq "$(runs)" 2 "reviewer runs"
}

test_exec_an_ended_reviewer_that_is_still_listed_counts_as_ended() {
  exec_loop "says PASS"
  "$BASH" -c 'sleep 0.5 & echo $! >"$1"; exec sleep 6' _ "$X/z" & P=$!     # sleep never collects its child
  until_there "$X/z"; sleep 0.1; z=$(cat "$X/z")
  if [ -r "/proc/$z/stat" ]; then t=$(sed 's/.*) //' "/proc/$z/stat" | cut -d' ' -f20)
  else t=$(ps -o lstart= -p "$z" | tr -s ' ' | sed 's/^ //; s/ $//'); fi
  printf '%s\n%s\n' "$z" "$t" >.relay/reviewer.pid
  has "$(relay status)" "exec:reviewer (working)"
  sleep 1; is kill -0 "$z"; has "$(relay status)" "exec:reviewer (idle)"
  kill "$P"; wait "$P" 2>/dev/null
}

test_exec_two_callers_start_one_reviewer() {
  exec_loop "sleep 1; says PASS"
  relay review >"$TMP/a.out" 2>&1 & A=$!; relay review >"$TMP/b.out" 2>&1 & B=$!
  wait "$A"; eq $? 0 "exit, first"; wait "$B"; eq $? 0 "exit, second"; eq "$(runs)" 1 "reviewer runs"
}

test_exec_a_new_handoff_ends_the_old_reviewer_and_can_change_the_mode() {
  exec_loop "sleep 60"
  relay review >"$TMP/a.out" 2>&1 & P=$!
  until_there "$X/args"; sleep 0.3
  relay start --exec --accept-spec >/dev/null 2>&1; eq $? 0 "exit of start"; wait "$P"; eq $? 2 "exit of the old review"
  has "$(relay status)" "exec:reviewer (idle)"; is test -s "$(ls .relay/history/*/request-1.md)"
  PATH=$SEALED; export HC_TERMINAL_ID=t1; term t2 idle; term t3 idle
  relay start --no-kick --implementer t2 --reviewer t3 >/dev/null 2>&1; eq $? 0 "exit of start in herdr mode"
  eq "$(cat .relay/reviewer)" t3 reviewer
}

test_exec_start_and_doctor_name_a_missing_reviewer() {
  new_repo; spec; PATH=$TMP/nohc:/usr/bin:/bin; export RELAY_SHELL=/bin/sh RELAY_MODE=exec RELAY_EXEC_CMD=no-such-reviewer
  out=$(relay start 2>&1); eq $? 2 "exit of start"; has "$out" "no-such-reviewer was not found"; isnt test -e .relay/log
  out=$(relay doctor 2>&1); eq $? 2 "exit of doctor"; has "$out" "no-such-reviewer was not found"
  out=$(RELAY_EXEC_CMD=cat relay doctor 2>&1); eq $? 0 "exit of doctor when ready"; has "$out" "relay: ready"
  out=$(RELAY_MODE=tmux relay start 2>&1); eq $? 2 "exit with an unknown mode"; has "$out" "herdr or exec"
}

# ---- the review of the spec -----------------------------------------------------

spec_repo() { # <what the reviewer does, in sh>: a spec that nothing was built from yet, on a PATH without hc
  new_repo; spec; PATH=$TMP/nohc:/usr/bin:/bin; unset HC_TERMINAL_ID
  X=$TMP/x$N; mkdir -p "$X"; reviewer_does "$1"
  export RELAY_SHELL=/bin/sh RELAY_EXEC_CMD="$X/codex exec"
}

test_spec_must_pass_before_the_handoff_and_again_once_changed() {
  spec_repo "says FAIL"
  out=$(relay start --exec 2>&1); eq $? 2 "exit of start with no spec review"; has "$out" "Run relay spec first"; isnt test -e .relay/log
  out=$(relay spec); eq $? 0 "exit, round 1"; has "$out" "round 1 of 3, VERDICT: FAIL"; has "$out" ".relay/spec/response-1.md"
  has "$(cat .relay/spec/request-1.md)" "Nothing has been built from it yet"
  is grep -q "Spec reviewer brief" .relay/spec/REVIEWER.md; eq "$(git status --porcelain)" "" "git status"
  relay start --exec >/dev/null 2>&1; eq $? 2 "exit of start after a FAIL"
  out=$(relay spec 2>&1); eq $? 2 "exit with no response"; has "$out" ".relay/spec/response-1.md first"
  echo "1: fixed" >.relay/spec/response-1.md; echo "in more detail" >>.relay/GOAL.md; reviewer_does "says PASS"
  out=$(relay spec); eq $? 0 "exit, round 2"; has "$out" "the spec passed"; has "$out" "ask them to approve"
  eq "$(tail -1 "$X/args")" "exec resume 0000-1 -" "the conversation goes on"
  has "$(relay status)" "spec review: round 2 of 3, PASS"; has "$(relay status)" "nothing handed off yet"
  echo "one more thing" >>.relay/GOAL.md
  has "$(relay status)" "the spec has changed since"
  relay start --exec >/dev/null 2>&1; eq $? 2 "exit of start with a changed spec"
  out=$(relay spec); eq $? 0 "exit for the changed spec"; has "$out" "round 1 of 3, VERDICT: PASS"
  is test -s "$(ls .relay/history/*-spec/review-2.md)"
  relay start --exec >/dev/null 2>&1; eq $? 0 "exit of start"
  CLAUDE_CODE_SESSION_ID=S relay claim >/dev/null
  out=$(relay review); eq $? 0 "exit of the first review"; has "$out" "round 1 of 5, VERDICT: PASS"; has "$out" "The loop is complete"
  eq "$(tail -1 "$X/args")" "exec -" "the review of the change is a new conversation"
}

test_spec_a_pass_is_not_for_a_spec_changed_meanwhile() {
  spec_repo 'echo changed >>.relay/GOAL.md; says PASS'
  out=$(relay spec); eq $? 0 exit; has "$out" "not for the spec as it is now"
  relay start --exec >/dev/null 2>&1; eq $? 2 "exit of start"
}

test_spec_at_the_cap_is_for_the_user_to_decide() {
  spec_repo "says FAIL"; export RELAY_SPEC_ROUNDS=1
  out=$(relay spec); eq $? 3 "exit at the cap"; has "$out" "--accept-spec"
  out=$(relay spec); eq $? 3 "exit when asked again"; eq "$(runs)" 1 "reviewer runs"
  reviewer_does "says PASS"
  out=$(relay spec --new); eq $? 0 "exit of a new review"; has "$out" "the spec passed"
  reviewer_does "says FAIL"; echo more >>.relay/GOAL.md; relay spec >/dev/null
  out=$(relay start --exec --accept-spec); eq $? 0 "exit when the user accepts it"; has "$out" "without a passing review"
}

test_spec_review_of_an_earlier_task_is_not_shown_for_a_herdr_loop() {
  spec_repo "says PASS"; relay spec >/dev/null; relay start --exec >/dev/null 2>&1
  has "$(relay status)" "spec review: round 1"
  PATH=$SEALED; export HC_TERMINAL_ID=t1; term t2 idle; term t3 idle; echo "another task" >.relay/GOAL.md
  touch -t 202001010000 .relay/spec/log
  relay start --no-kick --implementer t2 --reviewer t3 >/dev/null 2>&1; eq $? 0 "exit of start in herdr mode"
  hasnt "$(relay status)" "spec review"
}

test_spec_review_ends_with_relay_stop_and_can_start_over() {
  spec_repo '[ -e "$X/go" ] || sleep 60; says PASS'
  relay spec >"$TMP/a.out" 2>&1 & P=$!
  until_there "$X/args"; sleep 0.3
  relay stop >/dev/null; wait "$P"; eq $? 2 "exit of the waiting call"; has "$(cat "$TMP/a.out")" "so relay spec sends nothing"
  has "$(relay status)" "(reviewer idle)"
  : >"$X/go"; out=$(relay spec); eq $? 0 "exit when started over"; has "$out" "the spec passed"
}

# ---- what relay changes ---------------------------------------------------------

files() { # every path and checksum that relay may not change
  { find "$TMP" -maxdepth 1 -type f -exec cksum {} +
    find "$REPO" "$HOME" "$XDG_CONFIG_HOME" "$HERE/.." \( -path "$REPO/.relay" -o -path "$REPO/.git/info/exclude" \) -prune \
      -o -print -type f -exec cksum {} +; } | sort
}

test_writes_only_in_relay_the_exclude_file_and_the_layout() {
  new_repo; spec; tabs "#7 Foo - Design=t1"; reviewer_writes PASS
  export RELAY_SHELL=/bin/sh RELAY_IMPL_CMD=ls RELAY_REVIEW_CMD=cat
  echo a >tracked && git add tracked && git commit -qm tracked
  touch -t 202001010000 tracked                                 # a stale index entry, which a plain git status rewrites
  printf '*.log' >.git/info/exclude                             # the person's own line, with no newline at the end
  mkdir -p "$XDG_CONFIG_HOME/relay"; echo RELAY_GRACE=5 >"$XDG_CONFIG_HOME/relay/config"
  files >"$FAKE_HC/files.before"
  { relay start --no-kick; HC_TERMINAL_ID=t102 CLAUDE_CODE_SESSION_ID=S relay claim; relay review; relay status
    relay who; relay pause "which one?"; relay wait; hook S | relay unpause; hook S | relay gate; relay stop
    relay wait; relay tab t1 Extra; relay doctor; relay close; } >/dev/null 2>&1
  files >"$FAKE_HC/files.after"; eq "$(diff "$FAKE_HC/files.before" "$FAKE_HC/files.after")" "" "changes outside .relay/"
  eq "$(cat .git/info/exclude)" "$(printf '*.log\n.relay/')" ".git/info/exclude"
  is grep -q '"Extra"' "$FAKE_HC/doc.json"; is test -s .relay/review-1.md
}

# ---- run ----------------------------------------------------------------------

ran=0
for f in $(declare -F | awk '{print $3}' | grep '^test_'); do
  case $f in *"${1:-}"*) ;; *) continue ;; esac
  NAME=${f#test_}; before=$FAILS
  $f
  # Whatever the test, relay types only into a terminal that is idle or done.
  CHECKS=$((CHECKS + 1))
  [ ! -s "${FAKE_HC:-}/unsafe.log" ] || no "typed into a terminal that was not idle or done: $(cat "$FAKE_HC/unsafe.log")"
  ran=$((ran + 1))
  [ "$FAILS" -eq "$before" ] && echo "ok    $NAME"
done
wait 2>/dev/null
echo
echo "$ran tests, $CHECKS checks, $FAILS failed (bash $BASH_VERSION)"
[ "$FAILS" -eq 0 ] && [ "$ran" -gt 0 ]
