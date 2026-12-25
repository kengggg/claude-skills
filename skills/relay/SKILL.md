---
name: relay
description: Use when the user types /relay, when the project's or repository's instructions say that changes go through relay and you are about to write a spec or change code there, or when a relay loop has to be paused, stopped, checked or closed. Not for investigations, questions or issues that change no code.
argument-hint: "run [task] | handoff [notes] | build | status | close | doctor"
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

It runs in one of two modes. In **herdr mode**, the default, the agents sit in
herdr tabs. In **exec mode** there are no tabs and herdr is not needed: the
user opens the implement session, and `relay review` runs the reviewer as one
command per round (`codex exec`). `RELAY_MODE=exec` in the settings or
`relay start --exec` chooses it. Where a step below speaks of a tab, exec mode
means that session, or for the reviewer its output in `.relay/review-N.log`.

Every command below is `bash ${CLAUDE_SKILL_DIR}/scripts/relay <command>`,
written as `relay <command>`.

You were invoked with: `$ARGUMENTS`

Follow the section its first word names. When you started this skill yourself,
because the instructions say that changes go through relay, follow **run**.
When the user typed /relay with no arguments, follow **handoff**.

## run: one session takes the change from spec to finished

You write the spec, build it and answer the reviews, all in this session. The
reviewer is a separate agent. The user decides twice, on the spec and on the
result, and types no relay command.

1. Write `.relay/GOAL.md` as steps 1 and 2 of **handoff** say. Run
   `relay status` first: a loop that is still open in this folder is someone's
   work, so ask the user before you replace its spec.
2. Run `relay spec` with the Bash tool's `run_in_background` set, then end
   your turn. Its output arrives as a new turn. On `VERDICT: FAIL`, do what it
   says and run it again. Ask the user first about a `USER DECISION`.
3. When the spec has passed, show it to the user: the goal, the criteria, what
   you assumed, what the review changed, the MINOR findings you left open, and
   any open question with your recommendation. Ask for their approval, and end
   your turn. Build nothing before they approve. If they change the spec, go
   back to step 2.

   Any edit to a passed spec needs `relay spec` again. So leave a MINOR
   finding out of the spec, unless acting on it changes what gets built or how
   it is checked. Then edit the spec and go back to step 2 before you ask.
4. Run `relay start --exec`, then `relay claim`, and follow **build** from its
   step 2.
5. After `VERDICT: PASS`, do what the project's instructions put after the
   review, such as cloud tests and a pull request. When that leads to any
   change in the code, the pass no longer covers it: run `relay start --exec`,
   `relay claim` and `relay review` again before you go on. Fix what a test
   found without asking, unless the spec itself has to change. List the MINOR
   findings you left open in the pull request.

Never take a review over yourself, and do not give it to a subagent, unless
the user asks for that in this task. When the reviewer cannot run, say so and
wait.

Tell the user where the work stands, in one or two lines each time: when the
spec passed, when building starts, after each review round (the round, the
verdict, how many findings, what you do next), and when the tests end. Use the
session's own way to post a message or a checklist when it has one.

## handoff: you are the design tab

1. Write `.relay/GOAL.md` at the repository root. The implementer and the
   reviewer have not seen this conversation, so the file carries everything
   they need:
   - **Goal**: what to build and why, in a few sentences.
   - **Acceptance criteria**: a numbered list. Each one can be checked and
     says which cases it covers. The reviewer holds the change to every case
     a criterion's words include, so `never`, `every` and `always` are for
     what must hold without exception.
   - **Assumptions**: how the result will be used, only where that changes
     what must be built or tested: who runs it, on what, one at a time or
     several at once, how much. Mark each `stated` (the user said so) or
     `assumed` (your reading). The reviewer tests within these and no
     further.
   - **Constraints**: decisions already made here, and the reason for each.
     A limit on size names what the work may add: commands, files, settings,
     dependencies. A line count is met by packing lines, so it limits
     nothing.
   - **Out of scope**: what to leave alone.
   - **Verification commands**: the exact commands and what passing looks like.
   - **Context**: files, issue and PR links, findings from this conversation.
   - **Open questions**: anything only the user can decide and has not.

   When the plan already lives elsewhere, such as an issue comment, link it
   and still copy the criteria and commands into the file.
2. Check that the spec's verification commands can do their job on this
   machine. The check is three quick looks, about a minute in all:
   - every tool a command names is installed (`command -v`);
   - two commands meant to cover different things (two shells, two versions,
     two platforms) resolve to different programs here;
   - a command that already works without the new code still runs.

   Then write under the commands what they leave uncovered. The implementer
   and the reviewer test the work. This step only makes sure the commands
   are able to, so it builds and rehearses nothing.
3. Run `relay start`. When the user named the terminals to use, add
   `--implementer <terminal>` and `--reviewer <terminal>`. When the user asked
   for exec mode, or for a loop without herdr, add `--exec`.
4. Tell the user in three lines or fewer what `relay start` printed, and in
   one more line the assumptions you marked `assumed`, so they can correct
   them. When `relay start` fails, give its message as it is and stop.
   `relay doctor` shows what this setup is missing. In exec mode, also tell
   them to type `/relay build` in a new Claude Code session in this folder.
5. Run `relay wait` with the Bash tool's `run_in_background` set, then end
   your turn. The loop runs in the other tabs: do not implement, and do not
   watch them. The output of `relay wait` arrives as a new turn when the loop
   ends or needs a person, and names your next step:
   - **The loop ended.** Check the result yourself before you report: rerun
     the spec's verification commands and read the diff, the last review and
     the implementer's report. After a pass, when every command passes and
     your check leaves the implementer nothing to fix or answer, run
     `relay close`: it ends the implement and review agents and removes
     their tabs. In every other case leave the two tabs open. Then tell the
     user the verdict and rounds, what changed, what your check found,
     whether the two tabs are closed or still open, and what is theirs to
     decide.
   - **A person is needed.** Tell the user what is waiting for them and in
     which tab, then run `relay wait --again` in the background.

## build: you are the implement tab

1. Run `relay claim`. It prints the current round and the terminals.
2. Read `.relay/GOAL.md`. Work the way this repository's own instructions say
   to work.
3. Implement the spec, then run every verification command in it.
4. Run `relay review` with the Bash tool's `run_in_background` set, then end
   your turn. A review can take an hour or more: `relay review` waits as long
   as the reviewer is working. Its output arrives as a new turn: the full
   review and the next step.
5. On `VERDICT: FAIL`, take each BLOCKER in this order:
   - Check it against the code. When it is wrong, rebut it with evidence.
   - When fixing it needs something the spec does not mention (a lock, a
     cache, a new file, command, setting or dependency) or breaks one of its
     constraints, the choice is the user's, however sure you are. A spec
     that does not forbid a thing has not asked for it. Run
     `relay pause "<the finding in one line>. Options: <A>, <B>. I recommend
     <A> because <reason>."` and stop. Their answer resumes the loop.
   - Otherwise fix it. A finding shows one failing case: find every path
     with the same cause and fix them all in this round.

   Then write `.relay/response-N.md` for that round N, one line per finding:
   fixed and how, with the other paths you checked for the same cause; or
   disputed and why. Rerun the verification commands and go back to step 4.
6. On `VERDICT: PASS`, or when `relay review` reports the round cap, write
   your final report to `.relay/report.md` and give it to the user: what was
   built, how many rounds, findings left open, and what is theirs to do. The
   design tab reads that file. Push, merge or post only if the spec says to.

   After a pass, do not change the code for a MINOR finding: the pass would no
   longer cover it. List it as left open, with what you recommend. When the
   user asks for the fix, the change needs a new review. After a FAIL, you may
   fix MINOR findings within the spec along with the BLOCKERs, because the
   next round reviews them anyway.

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

## close

Run `relay close` and report what it prints. Once the loop has passed,
reached the round cap or been stopped, it ends the implement and review
agents that relay started and removes their tabs. Agents the user opened
stay, and so does one that is busy.

## doctor

Run `relay doctor`, with `--exec` when the user asks about exec mode, and report every line it prints that is not `ok`, then its
last line. It checks this machine and this tab and changes nothing.
