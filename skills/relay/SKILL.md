---
name: relay
description: Use when the user types /relay in a herdr tab to hand a designed feature to the implement and review tabs, or when a session is told to run /relay build, or needs to pause, stop or check a running relay loop.
argument-hint: "handoff [notes] | build | status | doctor"
disable-model-invocation: true
allowed-tools: Bash(bash ${CLAUDE_SKILL_DIR}/scripts/relay:*)
hooks:
  Stop:
    - hooks:
        - type: command
          command: "bash \"${CLAUDE_PLUGIN_ROOT:-$HOME/.claude/skills/relay}/scripts/relay\" gate"
  UserPromptSubmit:
    - hooks:
        - type: command
          command: "bash \"${CLAUDE_PLUGIN_ROOT:-$HOME/.claude/skills/relay}/scripts/relay\" unpause"
---

# Relay

An implement and review loop across herdr tabs. The design tab writes a spec
and starts the loop. The implement tab builds to the spec and asks the review
tab for a verdict, round after round, until the review passes or the round cap
is hit. All state is in `.relay/` at the repository root.

Every command below is `bash ${CLAUDE_SKILL_DIR}/scripts/relay <command>`,
written as `relay <command>`.

You were invoked with: `$ARGUMENTS`

Follow the section its first word names. With no arguments, follow **handoff**.

## handoff: you are the design tab

1. Write `.relay/GOAL.md` at the repository root. The implementer and the
   reviewer have not seen this conversation, so the file carries everything
   they need:
   - **Goal**: what to build and why, in a few sentences.
   - **Acceptance criteria**: a numbered list. Each one can be checked.
   - **Constraints**: decisions already made here, and the reason for each.
   - **Out of scope**: what to leave alone.
   - **Verification commands**: the exact commands and what passing looks like.
   - **Context**: files, issue and PR links, findings from this conversation.
   - **Open questions**: anything only the user can decide and has not.

   When the plan already lives elsewhere, such as an issue comment, link it
   and still copy the criteria and commands into the file.
2. Run `relay start`. When the user named the terminals to use, add
   `--implementer <terminal>` and `--reviewer <terminal>`.
3. Tell the user in three lines or fewer what `relay start` printed, then
   stop. The loop runs in the other tabs. Do not implement or wait for it.
   When `relay start` fails, give its message as it is. `relay doctor` shows
   what this setup is missing.

## build: you are the implement tab

1. Run `relay claim`. It prints the current round and the terminals.
2. Read `.relay/GOAL.md`. Work the way this repository's own instructions say
   to work.
3. Implement the spec, then run every verification command in it.
4. Run `relay review` with the Bash tool's `run_in_background` set, then end
   your turn. A review can take an hour. Its output arrives as a new turn:
   the full review and the next step.
5. On `VERDICT: FAIL`, check each BLOCKER against the code. Fix it, or rebut
   it with evidence when it is wrong. Write `.relay/response-N.md` for that
   round N, one line per finding: fixed and how, or disputed and why. Rerun
   the verification commands, then go back to step 4.
6. On `VERDICT: PASS`, or when `relay review` reports the round cap, give the
   user your final report: what was built, how many rounds, findings left
   open, and what is theirs to do. Push, merge or post only if the spec says to.

Other outcomes:

| Situation | Do |
|---|---|
| `relay review` says a person is needed | Tell the user in one line and stop. Running it again later keeps waiting on the same round. |
| Only the user can decide something | Run `relay pause "<question>"`, ask it, stop. Their answer resumes the loop. |
| The user says to abandon the loop | Run `relay stop`. |

A Stop hook holds this session until the loop is finished, paused or stopped.
When it blocks, it names the next step.

## status

Run `relay status` and report what it prints. `relay who` previews which
tabs a handoff from this tab would use or start, and changes nothing.

## doctor

Run `relay doctor` and report every line it prints that is not `ok`, then its
last line. It checks this machine and this tab and changes nothing.
