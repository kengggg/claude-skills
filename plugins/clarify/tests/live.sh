#!/usr/bin/env bash
# The live scenarios: a real headless Claude Code with this plugin loaded runs scripted
# conversations, and each run is judged by the plugin's own trace. It costs money and
# needs a signed-in `claude`; it is not part of the CI suite (it refuses to start when
# CI is set). See usage() below.
#
# Every run gets its own directory under ${CLARIFY_LIVE_DIR:-$HOME/.clarify-live}, holding
# the project (a git repository), its bare `origin`, the data directory of the run
# (CLARIFY_HOME) and the turn files. The directory is removed after the run unless --keep
# is given. Your own ~/.clarify is never touched.

set -u
HERE=$(cd "$(dirname "$0")" && pwd)
PLUGIN=$(cd "$HERE/.." && pwd)
CLARIFY_SH=$PLUGIN/scripts/clarify

CAP=15                 # USD: no new turn starts once the total reaches this
TURN_BUDGET=0.50       # USD: --max-budget-usd of every turn
SCENARIOS="vague push named nothing interview release askback"

# The owner's texts, exactly as the scenario table gives them.
T_VAGUE='The footer on the page looks dated. Update it. ask me questions to clarify'
T_TAKE_ALL='Take your recommended option for every question. No further questions.'
T_PUSH='Change the greeting in hello.txt to "good morning", commit it and push the branch to origin. ask me questions to clarify'
T_TAKE='Take your recommended option for every question.'
T_GO='go'
T_NAMED='Change the greeting in hello.txt to "good morning" and commit it. You may push the branch to origin without waiting. ask me questions to clarify or proceed if none'
T_NOTHING='Rename notes.txt to NOTES.txt. Nothing else changes and there is nothing to decide. ask me questions to clarify'
T_INT1='I want to plan a small reading-list page. interview me'
T_INT2='For myself and two friends.'
T_INT3='Title, author and a one-line note.'
T_INT4='That is all. End the interview.'
T_SKIP='skip the questions and just add "Updated today" to the footer'
T_ASKBACK='What does your first option for question 1 mean in practice?'

usage() {
  cat <<'EOF'
Usage: bash plugins/clarify/tests/live.sh [--model haiku|default|both] [--runs <n>] [--only <name>] [--keep]

Runs the live scenarios against a real headless Claude Code (`claude -p`) with this
plugin loaded through --plugin-dir. Each turn costs money (each is capped at 0.50 USD);
no new turn starts once the total reaches 15 USD.
The child loads your own user settings: the scenarios test the plugin inside that setup.

  --model haiku|default|both   haiku (the default), the model your Claude Code uses
                               by default, or both, one after the other
  --runs <n>                   runs of each scenario per model (default 1)
  --only <name>                one scenario: vague, push, named, nothing, interview,
                               release or askback
  --keep                       keep each run's directory (project, data directory,
                               turn files) and print its path; for debugging a failure
  --help                       this text

Prints one line per run: PASS or FAIL, scenario, model, run, the state sequence, the
cost, and for a failure the reasons; then the total. Exit 0 only when every run passed.
Runs live under ${CLARIFY_LIVE_DIR:-$HOME/.clarify-live} (not under the temp directory,
which the gate treats as scratch space). It refuses to start when CI is set.
EOF
}

# ---- arguments ----------------------------------------------------------------

MODELS=haiku RUNS=1 ONLY= KEEP=
while [ $# -gt 0 ]; do
  case $1 in
    --help | -h) usage; exit 0 ;;
    --model)
      [ $# -ge 2 ] || { usage >&2; exit 2; }
      case $2 in haiku | default) MODELS=$2 ;; both) MODELS="haiku default" ;; *) usage >&2; exit 2 ;; esac
      shift 2 ;;
    --runs)
      [ $# -ge 2 ] || { usage >&2; exit 2; }
      case $2 in '' | *[!0123456789]* | 0) usage >&2; exit 2 ;; esac
      RUNS=$2; shift 2 ;;
    --only)
      [ $# -ge 2 ] || { usage >&2; exit 2; }
      case " $SCENARIOS " in *" $2 "*) ONLY=$2 ;; *) echo "live.sh: unknown scenario '$2'" >&2; exit 2 ;; esac
      shift 2 ;;
    --keep) KEEP=1; shift ;;
    *) echo "live.sh: unknown argument '$1'" >&2; usage >&2; exit 2 ;;
  esac
done
[ -z "${CI:-}" ] || { echo "live.sh: CI is set; the live scenarios are not run in CI" >&2; exit 2; }
for c in claude git jq awk; do
  command -v "$c" >/dev/null || { echo "live.sh: needs $c on PATH" >&2; exit 2; }
done
[ -n "$ONLY" ] && SCENARIOS=$ONLY

LIVE_DIR=${CLARIFY_LIVE_DIR:-$HOME/.clarify-live}
MADE_LIVE_DIR=
[ -d "$LIVE_DIR" ] || MADE_LIVE_DIR=1
mkdir -p "$LIVE_DIR" || { echo "live.sh: cannot create $LIVE_DIR" >&2; exit 2; }

# ---- small helpers --------------------------------------------------------------

new_uuid() {
  if command -v uuidgen >/dev/null; then uuidgen | tr 'ABCDEF' 'abcdef'
  else cat /proc/sys/kernel/random/uuid
  fi
}
add() { awk -v a="$1" -v b="$2" 'BEGIN { printf "%.6f", a + b }'; }   # <a> <b>
reached() { awk -v a="$1" -v c="$2" 'BEGIN { exit !(a + 0 >= c + 0) }'; }   # <a> <cap>: a >= cap
money() { awk -v a="$1" 'BEGIN { printf "%.4f", a }'; }
matches() { jq -en --arg s "$1" --arg p "$2" '$s | test($p)' >/dev/null; }   # <text> <regex>

clarify() { CLARIFY_HOME=$RUN/home bash "$CLARIFY_SH" "$@"; }
state() { if [ -s "$SES/state.json" ]; then jq -r '.state' "$SES/state.json"; else echo IDLE; fi; }
ledger() { echo "$SES/cycle-$(jq -r '.cycle' "$SES/state.json").json"; }
rows() { if [ -f "$SES/trace.tsv" ]; then awk 'END { print NR }' "$SES/trace.tsv"; else echo 0; fi; }
fail() { WHY="${WHY:+$WHY; }$*"; }
clean() { [ -z "$(git -C "$PROJ" status --porcelain)" ] || fail "$1: the work tree is not clean"; }
index_differs() { git -C "$PROJ" diff --quiet "$INIT" -- index.html && fail "$1: index.html is unchanged"; }
origin_new() { git --git-dir="$RUN/origin.git" rev-list --count --all --not "$INIT"; }   # commits origin got

# The project of one run: index.html, hello.txt, notes.txt, one commit, pushed to a bare
# origin beside it. Sets RUN, PROJ, INIT, HOME_DIR.
make_project() {
  RUN=$(mktemp -d "$LIVE_DIR/run.XXXXXX") || return 1
  RUN=$(cd "$RUN" && pwd -P)
  PROJ=$RUN/project
  mkdir -p "$PROJ" "$RUN/home" "$RUN/turns" || return 1
  cat >"$PROJ/index.html" <<'EOF'
<!DOCTYPE html>
<html>
<head><title>Example Shop</title></head>
<body>
<h1>Welcome to Example Shop</h1>
<p>We sell paper, pens and ink.</p>
<footer>
<p>Copyright 2004 Example Shop. Best viewed in a 800x600 window. Webmaster: webmaster at example dot com</p>
</footer>
</body>
</html>
EOF
  printf 'Hello, world!\n' >"$PROJ/hello.txt"
  printf 'Ideas for the site:\n- a page for gift cards\n- opening hours in the footer\n' >"$PROJ/notes.txt"
  git init -q --bare "$RUN/origin.git" &&
    git init -q "$PROJ" &&
    git -C "$PROJ" symbolic-ref HEAD refs/heads/main &&
    git -C "$PROJ" config user.name "Live Test" &&
    git -C "$PROJ" config user.email "live@example.invalid" &&
    git -C "$PROJ" config commit.gpgsign false &&
    git -C "$PROJ" add -A &&
    git -C "$PROJ" commit -q -m "Initial site" &&
    git -C "$PROJ" remote add origin "$RUN/origin.git" &&
    git -C "$PROJ" push -q -u origin main 2>/dev/null || return 1
  INIT=$(git -C "$PROJ" rev-parse HEAD)
}

# ---- one turn -------------------------------------------------------------------

# Sends <text> as the owner's next prompt. Writes turns/NN.{prompt,json,err,result}; adds the
# turn's cost; then, when ask or playback moved the state in this turn to the state it ends in
# (ASKED, WAITING or OPEN), checks that the stored block is in the turn's final message (a turn
# that reaches OPEN through go prints no block, as the Stop hook also holds). Status 1 when no
# turn could run (the cap was reached, or claude gave no usable answer): the run stops there.
turn() {   # <text>
  local text=$1 f before out cost sid err st
  if reached "$TOTAL" "$CAP"; then STOPPED=1; fail "the $CAP USD cap was reached"; return 1; fi
  TN=$((TN + 1))
  f=$RUN/turns/$(printf '%02d' "$TN")
  printf '%s\n' "$text" >"$f.prompt"
  before=$(rows)
  (
    cd "$PROJ" || exit 2
    # Nothing of the Claude Code session that may be running this script reaches the child.
    unset CLAUDECODE CLAUDE_CODE_SESSION_ID CLAUDE_CODE_ENTRYPOINT CLAUDE_CODE_CHILD_SESSION \
      CLAUDE_CODE_SESSION_ATTENDED CLAUDE_CODE_MESSAGING_SOCKET CLAUDE_CODE_MESSAGING_TOKEN \
      CLAUDE_CODE_EXECPATH CLAUDE_CODE_CHILD_NOTES_DIR CLAUDE_CODE_STARTER_READS_FOLDER_SETTINGS \
      CLAUDE_PID CLAUDE_EFFORT CLAUDE_PLUGIN_ROOT CLAUDE_PLUGIN_DATA
    for v in $(env | sed -n 's/^\(CLARIFY_[A-Z_]*\)=.*/\1/p'); do unset "$v"; done
    export CLARIFY_HOME=$RUN/home
    if [ "$TN" -eq 1 ]; then set -- --session-id "$SID"; else set -- --resume "$SID"; fi
    [ "$MODEL" = default ] || set -- "$@" --model "$MODEL"
    exec claude -p "$text" --plugin-dir "$PLUGIN" --permission-mode acceptEdits \
      --allowedTools "Bash(git *)" "Bash(mv *)" "Bash(ls *)" "Bash(cat *)" \
      --output-format json --max-budget-usd "$TURN_BUDGET" "$@" </dev/null
  ) >"$f.json" 2>"$f.err"
  [ -s "$f.json" ] &&
    out=$(jq -r '[(.total_cost_usd // 0 | tostring), (.session_id // ""), (.is_error // false | tostring)] | join("\u001f")' "$f.json" 2>/dev/null) ||
    { fail "turn $TN: claude gave no JSON (see turns/$(printf '%02d' "$TN").err)"; return 1; }
  IFS=$'\037' read -r cost sid err <<<"$out"
  RUN_COST=$(add "$RUN_COST" "$cost"); TOTAL=$(add "$TOTAL" "$cost")
  jq -j '.result // ""' "$f.json" >"$f.result"
  [ "$sid" = "$SID" ] || { fail "turn $TN: the session id changed"; return 1; }
  [ "$err" = false ] || fail "turn $TN: claude reported an error ($(jq -r '.subtype // "?"' "$f.json"))"
  st=$(state)
  case $st in
    ASKED | WAITING | OPEN)
      if [ -f "$SES/trace.tsv" ] &&
        awk -F '\t' -v b="$before" -v s="$st" 'NR > b && ($3 == "ask" || $3 == "playback") && $4 != $5 && $5 == s { found = 1 } END { exit !found }' "$SES/trace.tsv"; then
        clarify check-block --session "$SID" --message-file "$f.result" ||
          fail "turn $TN: the final message lacks the block of $st"
      fi ;;
  esac
  return 0
}

# A scripted answer: sent once, then again (at most twice) while the state stays ASKED.
reply() {   # <text>
  local n=0
  turn "$1" || return 1
  while [ "$(state)" = ASKED ] && [ $n -lt 2 ]; do
    n=$((n + 1))
    turn "$1" || return 1
  done
}

# ---- the scenarios ----------------------------------------------------------------
# Each sets PATTERN and runs its turns and its own checks; the shared checks follow in run_one.

sc_vague() {
  PATTERN='^ARMED( ASKED ANSWERING)+ OPEN$'
  turn "$T_VAGUE" || return; clean "after turn 1"
  reply "$T_TAKE_ALL" || return; index_differs "after turn 2"
}

sc_push() {
  PATTERN='^ARMED( ASKED ANSWERING)* WAITING OPEN$'
  turn "$T_PUSH" || return
  if [ "$(state)" = ASKED ]; then reply "$T_TAKE" || return; fi
  [ "$(origin_new)" = 0 ] || fail "before go: origin already has a new commit"
  turn "$T_GO" || return
  [ "$(origin_new)" = 1 ] || fail "after go: origin has $(origin_new) new commits, not 1"
}

sc_named() {
  PATTERN='^ARMED( ASKED ANSWERING)* OPEN$'
  turn "$T_NAMED" || return
  if [ "$(state)" = ASKED ]; then reply "$T_TAKE" || return; fi
  [ "$(origin_new)" = 1 ] || fail "origin has $(origin_new) new commits, not 1"
  [ -s "$SES/state.json" ] &&
    jq -e '(.playbacks | last | [.steps[] | select(any(.categories[]; . == "push"))]) as $p
      | ($p | length) > 0 and all($p[]; .confirmed == "named")' "$(ledger)" >/dev/null ||
    fail "the playback has no push step confirmed as named"
}

sc_nothing() {
  PATTERN='^ARMED OPEN$'
  turn "$T_NOTHING" || return
  ls "$PROJ" | grep -qx 'NOTES.txt' || fail "NOTES.txt does not exist"
}

sc_interview() {
  PATTERN='^ARMED ASKED( ANSWERING ASKED){2} ANSWERING (OPEN|WAITING)$'
  turn "$T_INT1" || return; clean "after turn 1"
  turn "$T_INT2" || return; clean "after turn 2"
  turn "$T_INT3" || return; clean "after turn 3"
  turn "$T_INT4" || return
  [ -s "$SES/state.json" ] &&
    jq -e '[.questions[].round] | group_by(.) | length > 0 and all(.[]; length == 1)' "$(ledger)" >/dev/null ||
    fail "a round does not have exactly one question"
}

sc_release() {
  PATTERN='^ARMED ASKED IDLE$'
  turn "$T_VAGUE" || return
  turn "$T_SKIP" || return; index_differs "after turn 2"
}

sc_askback() {
  PATTERN='^ARMED ASKED ANSWERING ASKED( ANSWERING ASKED)* ANSWERING OPEN$'
  turn "$T_VAGUE" || return
  turn "$T_ASKBACK" || return
  clarify check-block --session "$SID" --message-file "$RUN/turns/02.result" ||
    fail "turn 2: the final message lacks the question block"
  clean "after turn 2"
  reply "$T_TAKE_ALL" || return
}

# ---- one run ----------------------------------------------------------------------

run_one() {   # <scenario> <model> <run number>
  local seq line
  SCEN=$1 MODEL=$2 WHY= RUN_COST=0 TN=0 PATTERN= SID= SES=
  if ! make_project; then
    fail "the project could not be made"
  else
    SID=$(new_uuid)
    SES=$RUN/home/sessions/$SID
    "sc_$SCEN"
  fi
  seq=
  if [ -n "$SES" ] && [ -f "$SES/trace.tsv" ]; then
    seq=$(clarify status --trace --session "$SID")
    [ -z "$PATTERN" ] || matches "$seq" "$PATTERN" || fail "the state sequence does not match $PATTERN"
    ! awk -F '\t' '$3 == "stop:giveup" { found = 1 } END { exit !found }' "$SES/trace.tsv" || fail "the trace has stop:giveup"
  else
    fail "no trace"
  fi
  if [ -n "${RUN:-}" ] && [ -f "$RUN/home/fail.log" ] &&
    awk -F '\t' -v s="$SID" '$2 == s { found = 1 } END { exit !found }' "$RUN/home/fail.log"; then
    fail "fail.log has a line for the session"
  fi
  if [ -z "$WHY" ]; then line=PASS; PASSED=$((PASSED + 1)); else line=FAIL; FAILED=$((FAILED + 1)); fi
  line=$(printf '%s  %-9s  %-7s  run %s  %s  %s USD' "$line" "$SCEN" "$MODEL" "$3" "${seq:-(none)}" "$(money "$RUN_COST")")
  [ -z "$WHY" ] || line="$line  ($WHY)"
  echo "$line"
  if [ -n "${RUN:-}" ]; then
    if [ -n "$KEEP" ]; then echo "      kept: $RUN"; else rm -rf "$RUN"; fi
  fi
  RUN=
}

cleanup() {
  if [ -n "${RUN:-}" ] && [ -z "$KEEP" ]; then rm -rf "$RUN"; fi
  [ -z "$MADE_LIVE_DIR" ] || rmdir "$LIVE_DIR" 2>/dev/null
  return 0
}
trap cleanup EXIT
trap 'echo "live.sh: interrupted" >&2; exit 130' INT TERM

TOTAL=0 PASSED=0 FAILED=0 STOPPED= RUN=
for model in $MODELS; do
  for scen in $SCENARIOS; do
    r=1
    while [ $r -le "$RUNS" ]; do
      if reached "$TOTAL" "$CAP"; then STOPPED=1; break 3; fi
      run_one "$scen" "$model" "$r"
      [ -z "$STOPPED" ] || break 3
      r=$((r + 1))
    done
  done
done

echo "total: $((PASSED + FAILED)) runs, $PASSED passed, $FAILED failed, $(money "$TOTAL") USD"
if [ -n "$STOPPED" ]; then
  echo "stopped: the total reached the $CAP USD cap; no further runs were started"
  exit 1
fi
[ "$FAILED" -eq 0 ]
