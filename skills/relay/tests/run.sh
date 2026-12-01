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
unset CLAUDE_CODE_SESSION_ID CLAUDE_PLUGIN_ROOT HC_SCOPE
export HOME=$TMP/home GIT_CONFIG_NOSYSTEM=1
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@t.invalid GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@t.invalid

# ---- fixtures -----------------------------------------------------------------

N=0
new_repo() { # a fresh repository and a fresh fake hc; this terminal is t1
  for v in $(env | sed -n 's/^\(RELAY_[A-Z_]*\)=.*/\1/p'); do unset "$v"; done
  PATH=$SEALED
  N=$((N + 1)); REPO=$TMP/r$N
  export FAKE_HC=$TMP/hc$N XDG_CONFIG_HOME=$TMP/xdg$N HC_TERMINAL_ID=t1 RELAY_POLL=0.2
  mkdir -p "$REPO" "$FAKE_HC/terms"
  cd "$REPO" || exit 2
  git init -q . && git commit -q --allow-empty -m init
  term t1 working
}

term() { # <address> <status|none> [kind] [msg] [name]
  jq -n --arg a "$1" --arg s "$2" --arg k "${3:-}" --arg m "${4:-}" --arg n "${5:-}" '
    {address: $a, name: (if $n == "" then null else $n end), state: "live",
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

sent() { [ -f "$FAKE_HC/sent.log" ] && wc -l <"$FAKE_HC/sent.log" | tr -d ' ' || echo 0; }   # how many sends so far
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

# ---- run ----------------------------------------------------------------------

ran=0
for f in $(declare -F | awk '{print $3}' | grep '^test_'); do
  case $f in *"${1:-}"*) ;; *) continue ;; esac
  NAME=${f#test_}; before=$FAILS
  $f
  ran=$((ran + 1))
  [ "$FAILS" -eq "$before" ] && echo "ok    $NAME"
done
wait 2>/dev/null
echo
echo "$ran tests, $CHECKS checks, $FAILS failed (bash $BASH_VERSION)"
[ "$FAILS" -eq 0 ] && [ "$ran" -gt 0 ]
