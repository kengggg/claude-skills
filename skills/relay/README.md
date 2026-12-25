# relay

An implement and review loop between two coding agents, in herdr tabs or in a
Claude Code session without herdr.

You design a feature with Claude Code in one tab and type `/relay handoff`.
An implement tab (Claude Code) builds it to a written spec, a review tab
(Codex by default) reviews it, the findings go back, and this repeats until
the review passes or a round cap is hit. Both agents stay live in their own
tabs, so you can watch and step in at any time.

Relay is a Claude Code skill plus one bash script. It uses the two CLIs as
they are, on your own subscriptions. There is no server, no API key and no
other harness.

There are two modes. **Herdr mode** is the default and is what this README
describes unless it says otherwise. **[Exec mode](#exec-mode-without-herdr)**
needs no herdr, and can also review the spec before anything is built.

## Requirements

| Need | Notes |
|---|---|
| herdr-core (`hc`) | Herdr mode only. Runs the terminals. Tested with hc 0.1.22 and 0.1.23. |
| Claude Code | The design tab and the implement tab. Tested with 2.1.333 to 2.1.348. |
| A reviewer CLI | Codex by default, tested with codex-cli 0.172.0 to 0.177.4. |
| `git`, `jq`, `bash` 3.2 or later | The bash and jq that macOS ships are enough. |
| Agents that report status to hc | Herdr mode only. See [Status reports](#status-reports). |

The full loop has been run on macOS only. The script's tests also pass on
Debian and Alpine Linux, but no live loop has been run there.

## Install

```sh
git clone https://github.com/kengggg/claude-skills ~/claude-skills
mkdir -p ~/.claude/skills
ln -s ~/claude-skills/skills/relay ~/.claude/skills/relay
```

The skill has to be reachable as `~/.claude/skills/relay`, as a link or as a
copy of this folder.

Then open Claude Code in a herdr tab and type `/relay doctor`. It checks the
tools, the hc core, status reports and whether both agents can be started, and
it changes nothing.

There is no per-repository setup. The first time an agent starts in a
repository, Claude Code or Codex may ask whether to trust the folder. Relay
never answers such a prompt for you:

- If the new implementer shows one, the handoff stops and says so. Answer it
  in that tab and type `/relay handoff` again.
- If the new reviewer shows one, the loop starts anyway and the first review
  waits until you answer it in the review tab.

## Use

1. In a herdr space, work out the feature with Claude Code in one tab.
2. Type `/relay handoff` in that tab.

That is the only command per feature. The handoff:

- writes the spec to `.relay/GOAL.md` from your conversation, and tells you
  which assumptions about its use it made on its own, so you can correct
  them,
- finds the implement and review tabs of that space, or starts the missing
  ones in new tabs,
- types `/relay build` into the implement tab,
- waits in the background, and comes back to you in the design tab when the
  loop ends or needs you. At the end it checks the result itself first: it
  reruns the spec's verification commands and reads the diff and the
  implementer's report,
- closes the implement and review tabs it started, when the loop passed and
  that check found nothing. In every other case they stay open for you, and
  `/relay close` closes them when you are done.

The implement tab then builds, asks for a review, fixes or rebuts the
findings, and asks again. It ends with a final report on `VERDICT: PASS`, or
at the round cap (5 by default). When a finding can only be fixed with
something the spec never mentioned, such as a lock or a new file, it pauses
and asks you rather than deciding on its own.

### Stepping in

| You want to | Do |
|---|---|
| See where the loop is | `/relay status` in any Claude Code tab of that repository |
| Tell the implementer something | Type in its tab. The loop carries on from there. |
| Answer a question it paused on | Type the answer in its tab. That ends the pause. |
| Unblock the reviewer | Answer its prompt in the review tab. If the implementer has already told you it needs you, also type `continue` in its tab. |
| End the loop early | Tell the implementer to stop the loop, or run `relay stop`. |
| Pick the loop up after `/clear` or a restart of the implement tab | Type `/relay build` there. |
| Close the implement and review tabs after a loop | `/relay close` in the design tab. It closes only what relay started. |

### Tabs and names

Relay looks at the other tabs of the space your design tab is in.

- A tab whose name contains `Implement` or `Build` is the implementer. A tab
  whose name contains `Review` is the reviewer.
- If your design tab's name carries an issue number such as `#42`, a role tab
  with the same number wins. A role tab with no number is shared and comes
  second. A role tab with another number is never used.
- A missing role gets a new terminal and a new tab named after your design
  tab, for example `#42 Dark mode - Implement`.

`/relay handoff use t7 as implementer and t8 as reviewer` names the terminals
yourself. `relay who` shows what a handoff from this tab would use, and
changes nothing.

Agents that relay starts are hc terminals with names like
`relay-myrepo-3fa2-42-impl`: folder, a hash of its path, the issue number,
the role. A later handoff finds them again by that name. hc takes a name of
32 characters at most, so a long folder name is cut shorter to fit.

Relay names a tab when it starts the agent in it, and the name stays. With
an issue number in the design tab's name, each task gets its own tabs, so
the names always say which task a tab serves. Without a number the next
handoff reuses the agents, and relay then renames the tabs it made to the
design tab's new name. Tabs you opened yourself are never renamed or closed.

`relay close` ends the agents relay started for a loop and removes their
tabs. It works once the loop has passed, reached the round cap or been
stopped, and it leaves a busy agent alone. Nothing is lost: the work is in
the repository, and `relay close` prints the `claude --resume` command for
the implementer's conversation. A Codex reviewer's is under `codex resume`.

Relay also works from an hc terminal that is in no herdr app tab. It then
starts the agents without tabs and prints their names for `hc attach`.

Relay learns which terminal it runs in from `HC_TERMINAL_ID`, and checks
it: that terminal's process must be the one the command descends from. A
conversation that Claude Code runs in the background cannot be checked this
way. Its commands come from Claude Code's daemon, whose environment names
the tab the daemon was started in, which can be another project's. Relay
places such a conversation by what the tabs show. Claude Code sets a
terminal's title to the name of the conversation it shows, so relay takes
the one terminal that runs Claude Code and carries this conversation's name.
When no terminal carries it, relay takes the tab whose Claude Code moved the
conversation to the background, as Claude Code's session records name it.
When neither names exactly one tab, relay does nothing and says so. It then
prints the command to run from a shell pane in the conversation's tab, where
the check passes.

A tab that is reused keeps its conversation. Relay never clears a session.

## Exec mode: without herdr

With `RELAY_MODE=exec`, or `/relay handoff` with "in exec mode", relay uses no
tabs and needs neither herdr nor `hc`. This suits Claude Code sessions outside
herdr.

1. Type `/relay handoff` in the design session. It writes the spec and waits.
2. Type `/relay build` in a second Claude Code session in the same folder.

From there the loop is the same: the same spec, rounds, cap, pauses and Stop
hook. `relay review` starts the reviewer as one command per round, with the
request on its standard input. Codex goes on with its conversation from round
to round. When the command ends without a verdict, relay starts it once more
in a new conversation, and then asks for a person.

### One session, no commands

`/relay run <task>` does the design and the build in one session. Claude also
starts it by itself where the project's or repository's instructions say that
changes go through relay. You approve the spec and the result:

```mermaid
stateDiagram-v2
    state "Writing the spec" as Spec
    state "Spec review (3 rounds)" as SpecReview
    state "Waiting for your approval" as Approval
    state "Building" as Build
    state "Change review (5 rounds)" as Review
    state "Paused: a question for you" as Paused
    state "Needs you" as SpecPerson
    state "Needs you" as Person
    state "Your tests (outside relay)" as Tests
    state "You check the result" as Check

    [*] --> Spec
    Spec --> SpecReview: relay spec
    SpecReview --> Spec: FAIL
    SpecReview --> Approval: PASS
    SpecReview --> SpecPerson: cap, or no verdict
    Approval --> Spec: you change it
    Approval --> Build: you approve
    Build --> Paused: relay pause
    Paused --> Build: you answer
    Build --> Review: relay review
    Review --> Build: FAIL
    Review --> Tests: PASS
    Review --> Person: cap, or no verdict
    Tests --> Build: a test fails
    Tests --> Check: tests pass
    Check --> [*]
```

`relay stop` ends the loop in any state. Relay itself ends at the PASS of the
change review. What follows, such as tests and a pull request, is what the
project's instructions say. A fix made after that PASS goes through the change
review again.

`relay spec` has the reviewer check `.relay/GOAL.md` before anything is built,
for up to `RELAY_SPEC_ROUNDS` rounds. Its files are in `.relay/spec/`. In exec
mode `relay start` refuses a spec that has not passed, or that was changed
since, unless it is given `--accept-spec`.

What differs from herdr mode:

- The reviewer cannot ask you anything, and you cannot type to it. Follow it
  with `tail -f .relay/review-N.log`.
- `relay stop`, a new handoff, or the end of the `relay review` that started
  the reviewer ends it. Running `relay review` again starts that round again.
- Relay cannot see the implement session, so `relay wait` does not notice when
  that session is closed or sits at a prompt.
- A reviewer that hangs is never given up on. End the loop with `relay stop`.
- `RELAY_REVIEW_CMD` does not apply. Put the reviewer's model and effort in
  `RELAY_EXEC_CMD`.

`relay doctor --exec` checks the setup.

## Settings

Settings live in `~/.config/relay/config` (`$XDG_CONFIG_HOME/relay/config`
when that is set) as `KEY=value` lines. An environment variable of the same
name wins. The file is read as text and never executed. Quotes around a whole
value are dropped; quotes and spaces inside it are kept.

```
RELAY_IMPL_CMD=claude --model opus --effort xhigh
RELAY_REVIEW_CMD=codex --no-daemon -s workspace-write -c model_reasoning_effort=xhigh
RELAY_MAX_ROUNDS=4
```

| Key | Default | Meaning |
|---|---|---|
| `RELAY_IMPL_CMD` | `claude` | Command that starts a new implementer |
| `RELAY_REVIEW_CMD` | `codex --no-daemon -s workspace-write` | Command that starts a new reviewer |
| `RELAY_MODE` | `herdr` | `herdr` or `exec`. `relay start --herdr` and `--exec` win over it. |
| `RELAY_EXEC_CMD` | `codex exec -s workspace-write` | Command that runs the reviewer in exec mode. Any other than `codex` gets no arguments added and a new conversation each round. |
| `RELAY_SPEC_ROUNDS` | `3` | Rounds `relay spec` gives a spec before you decide. |
| `RELAY_MAX_ROUNDS` | `5` | Review rounds before the loop gives up |
| `RELAY_TIMEOUT` | `3600` | Seconds one `relay review` waits, in all, on a reviewer that is not working (at a prompt, silent, or idle without a verdict) before it asks for a person. Time the reviewer spends working does not count. |
| `RELAY_GRACE` | `30` | Seconds an idle reviewer gets before it is asked once more |
| `RELAY_BOOT_WAIT` | `60` | Seconds a handoff gives a new or busy implementer to become free |
| `RELAY_SHELL` | `$SHELL` | Shell that starts the agents, as a login shell |
| `RELAY_IMPL_TAB` | `implement\|build` | Tab names that mean implementer (regex, any case) |
| `RELAY_REVIEW_TAB` | `review` | Tab names that mean reviewer |
| `RELAY_APP_DOC` | `herdr-app` | The hc document that holds the herdr app's layout |

The two commands only apply when relay starts an agent. A tab you already
opened keeps whatever you started in it. The round cap and the timeout are
fixed at handoff and stored in `.relay/`, so every tab agrees on them,
whatever its own environment.

Things to know when you change the commands:

- **Codex needs `--no-daemon`.** Without it, hc cannot see what Codex runs.
- **The reviewer must be able to write one file without asking.** That is
  what `-s workspace-write` is for. With a read-only sandbox the reviewer
  stops at a prompt every round.
- **The implementer runs in whatever permission mode your Claude Code uses.**
  In a mode that asks before edits or commands, the loop still works but
  waits at each prompt, and herdr shows the tab as blocked. Relay has only
  been run with an implementer in auto mode.
- **Another reviewer** has to report its status to hc, read a message and
  write `.relay/review-N.md` ending in `VERDICT: PASS` or `VERDICT: FAIL`.
  Only Codex has been tried.

## How it works

Relay is a small state machine whose state is plain files in `.relay/` at
the repository root. The agents exchange two kinds of hc message, the kick
and the review request. Everything else goes through the files, which is why
typing into a tab in the middle of a run cannot corrupt the loop.

```
Design tab (Claude)          Implement tab (Claude)            Review tab (Codex)
/relay handoff
  writes .relay/GOAL.md
  relay start
    records base commit, cap
    finds or starts both tabs
    types "/relay build" ──▶ relay claim (records session id)
  reports, then relay wait   builds to GOAL.md
    (in background)          relay review (in background)
                               creates round-1.sent
                               hc send ──────────────────────▶ reads REVIEWER.md, GOAL.md, the diff
                               polls review-1.md ◀──────────── writes review-1.md, last line VERDICT
                             new turn: the review text
                             FAIL: fix, write response-1.md,
                                   relay review again (round 2)
                             PASS or cap: final report,
  new turn: checks the ◀────── written to report.md
  result, on a clean pass
  relay close (ends both
  agents, removes their
  tabs), and tells you
```

Four mechanisms keep it running with nobody typing:

1. **The kick.** `relay start` types `/relay build` into the implement tab
   without hc's sender tag. With the tag, the text arrives wrapped in
   `<hc from="t4">` and Claude Code does not run it as a command.
2. **The background wait.** The implementer runs `relay review` in the
   background and ends its turn. The script returns once the review file has
   a verdict, however long the reviewer works on it. Claude Code starts a new
   turn when a background command ends, and the script's output is the next
   instruction. The design tab does the same with `relay wait`, which
   returns when the loop ends or needs a person.
3. **The gate.** The skill registers a Stop hook that runs `relay gate` each
   time the implement session tries to end a turn. While the loop is
   unfinished the gate refuses and names the next step. It lets the session
   rest when the loop is paused, stopped, waiting on a person, waiting on a
   review, passed, or at the cap. It only acts on the session that claimed
   the loop, and any error lets the session stop.
4. **Round markers.** Round N exists once `.relay/round-N.sent` exists. The
   file is created atomically, so two callers can never open the same round,
   and the cap is checked before a round is opened.

### Files in `.relay/`

| File | Meaning |
|---|---|
| `GOAL.md` | The spec: goal, acceptance criteria, assumptions about use, constraints, verification commands |
| `REVIEWER.md` | The reviewer's rules, copied from `reviewer-brief.md` at each handoff |
| `base`, `max`, `timeout` | Base commit, round cap and wait limit of this handoff |
| `implementer`, `reviewer`, `session` | The two terminals and the Claude Code session that owns the loop |
| `round-N.sent` | Round N was sent to the reviewer |
| `round-N.reasked` | The reviewer of round N was reminded once |
| `review-N.md` | The review. Its last line is the verdict. |
| `response-N.md` | The implementer's reply to review N, required before round N+1 |
| `paused`, `needs-human`, `stopped` | Why the loop is resting |
| `request-N.md`, `review-N.log`, `reviewer.pid` | Exec mode only: what the reviewer was asked, what it printed, and its process |
| `spec/`, `spec-passed` | The review of the spec: its own rounds, with the same files as above, and the checksum of the spec that passed |
| `lock` | A link to the process that holds it, for a moment, while `relay start` begins a handoff, `relay stop` ends the loop, or `relay review` sends, reminds or reports, so they never overlap. Only its holder removes it. |
| `log` | One line per event. A handoff's first line carries a random id. `relay review` uses a handoff only once its line `start: implementer …` shows both terminals recorded, and a review from an earlier handoff stops when it sees a newer one. |
| `report.md` | The implementer's final report, written when the loop ends. `relay wait` shows it to the design tab. |
| `history/` | Rounds and reports of earlier handoffs |

`.relay/` is added to `.git/info/exclude`, so it never shows up in
`git status` and nothing is added to your `.gitignore`. Outside the
repository, relay changes one thing, the herdr app's layout: it adds a tab
for each agent it starts, renames such a tab when a later handoff reuses it,
and removes it on `relay close`. It reads Claude Code's session records and
never writes them.

### Commands

`relay` below is `bash ~/.claude/skills/relay/scripts/relay`.

| Command | Run by | Does |
|---|---|---|
| `relay spec [--new]` | the session that wrote the spec | Has the reviewer check the spec, or waits on that review. `--new` starts it over. |
| `relay start` | design tab | Records the handoff, finds or starts the agents, kicks the implementer |
| `relay claim` | implement tab | Makes this Claude Code session the owner of the loop |
| `relay review` | implement tab | Opens the next round or waits on the open one, prints the review |
| `relay pause "<question>"` | implement tab | Lets the session stop to ask you something |
| `relay stop` | anyone | Ends the loop, and a `relay review` that is waiting. Reviews stay in `.relay/`. |
| `relay close` | design tab | Once the loop is over, ends the agents relay started and removes their tabs. Leaves agents you opened, and busy ones. |
| `relay wait [--again]` | design tab | Returns when the loop ends or needs a person, with what happened and the next step. `--again` first waits out what it already reported. Changes nothing. |
| `relay status`, `relay who`, `relay doctor` | anyone | Read-only reports |
| `relay tab <terminal> <name>` | anyone | Puts an hc terminal in a new tab of this space |

`relay review` and `relay spec` exit 0 with a verdict, 2 on a setup error or when the loop
was stopped or handed off again, 3 at the round cap, and 4 when a person is
needed. `relay wait` uses the same codes: 0 for a pass, 3 at the round cap, 4
when a person is needed, 2 when the loop was stopped or handed off again.

`relay wait` says a person is needed when the implementer paused with a
question, when `relay review` gave up on the reviewer, when either agent has
sat at a prompt for `RELAY_GRACE` seconds, when the implementer's terminal is
gone, or when neither agent has worked for a little over `RELAY_TIMEOUT`
seconds in a loop that is not finished.

### Status reports

Relay reads each agent's status from hc (`hc get <terminal> --json`, field
`status.state`). It types into a terminal only when that terminal reports
`idle` or `done`. A terminal that is busy, sits at a prompt or reports
nothing is left alone, because typing there could answer a question that is
yours to answer.

On the tested setup both Claude Code and Codex report `idle`, `working`,
`done` and `blocked` to hc. Relay does nothing to turn that on.
`/relay doctor` checks it for the Claude Code session it runs in.

An agent that never reports status cannot be driven. For such an
implementer, type `/relay build` in its tab yourself. Such a reviewer is not
supported: the review request is never sent.

## When it stops

| Message | Meaning | Do |
|---|---|---|
| `implementer … is not free (working)` | The implement tab is in the middle of a turn | Wait for it, then hand off again |
| `implementer … is waiting on a prompt only a person can answer` | A trust or permission question is showing there | Answer it in the implement tab, then hand off again |
| `implementer … reports no status to hc` | It is still starting, or this agent sends no status | Look at its tab and hand off again, or type `/relay build` there |
| `note: reviewer … is not ready` | The reviewer shows a first-run prompt | Answer it in the review tab. The first review waits for that. |
| `round N was not sent: reviewer …` | The reviewer sat at a prompt or reported no status for an hour in all (`RELAY_TIMEOUT`), or is gone. Time it spends working does not count. | Look at the review tab, then type `continue` in the implement tab |
| `no verdict for round N: reviewer … is blocked` | The reviewer needs a person in the middle of a review, and relay has waited on it for an hour in all | Answer in the review tab, then type `continue` in the implement tab |
| `no verdict for round N: reviewer … finished twice` | The reviewer ended its turn twice, once after a reminder, without writing the review | Look at the review tab, then type `continue` in the implement tab |
| `the loop is stopped` or `a new handoff … has replaced the loop` | `relay stop` or a new handoff ended the loop this review was for | Nothing. `/relay build` in the implement tab picks a stopped loop up again. |
| `relay start is setting up a handoff, or stopped half way` | A review was asked for while `relay start` ran, or after it failed | When `relay start` has finished, type `continue` in the implement tab. If it failed, hand off again. |
| `.relay/lock was left by process …, which no longer runs` | A relay command was killed while it held the lock. Nothing was done. | If no relay command is running, remove `.relay/lock` and run the command again |
| `round N is no longer open` | Another `relay review` could not send round N and withdrew it | Run `relay review` again |
| `write .relay/response-N.md first` | The implementer asked for a review without answering the last one | Nothing. It writes the reply and asks again. |
| `round cap reached` | Still FAIL after the last round | Read the final report and decide |
| `this .relay/GOAL.md has not passed a spec review` | Exec mode: the spec was never reviewed, or was changed after its PASS | Nothing. Claude runs `relay spec`. To build it as it is, tell Claude you accept the spec. |
| `could not be placed in a tab` | The terminal runs, but the app layout could not be changed | `hc attach <terminal>` |
| `could not start the implementer` or `the reviewer` | hc refused to start the terminal. Its own reason follows the command. | Fix what hc names, then hand off again |
| `Claude Code runs this conversation in the background, where HC_TERMINAL_ID (…) does not say which tab it is in` | No terminal carries the conversation's name in its title, or more than one does, and Claude Code's records do not name one tab either. Nothing was done. | Open a shell pane in the conversation's tab and run the command relay printed. The conversation can go on from there: `relay wait` needs no tab. |
| `HC_TERMINAL_ID names terminal …, but this command was not started from that terminal` | Something between the tab's shell and the command detached it, such as tmux, or the variable came from another terminal. Nothing was done. | The same: run the command relay printed from a shell pane in the tab |

## Limits

- One loop per checkout, because the state is `.relay/` at the repository root.
- Finding and creating tabs depends on the layout document of the herdr app
  as it is in hc 0.1.22 and 0.1.23. It is not a documented interface. If it
  changes, name the terminals in the handoff and open them with `hc attach`.
- Finding the tab of a background conversation reads the terminal titles hc
  reports and Claude Code's session records (`~/.claude/sessions`), as they
  are in Claude Code 2.1.346 to 2.1.354. Neither is a documented interface.
  If they change, relay does nothing from a background conversation and says
  so.
- A terminal's title carries the conversation's name once Claude Code has
  named the conversation, which it does after the first request, or after
  `/rename`. A background conversation whose name no terminal carries is
  found only in the tab that moved it to the background, and only while the
  Claude Code that did so still runs there.
- Claude Code must descend from the tab's own shell. A program in between
  that detaches it, such as tmux, fails the check.
- The implementer must be Claude Code. The loop relies on its skills, hooks
  and background commands.
- Relay does not push, merge or post to an issue. Put that in the spec if
  you want the implementer to do it.

## Tests

From this folder:

```sh
bash tests/run.sh          # every test
bash tests/run.sh gate     # only tests whose name contains "gate"
bash tests/linux.sh 3      # every test, three times each on Debian and Alpine (needs docker)
```

Run `tests/linux.sh` before you publish a change. On a Mac, `bash` is often
the same 3.2 as `/bin/bash`, so a pass there says nothing about a newer bash,
GNU tools or busybox. Several of the tests start processes that race each
other, and a test that depends on timing can pass on one system every time
and fail on another, which is why the helper takes a repeat count.

The tests run the real script against a stand-in `hc` (`tests/fake-hc`) in
throwaway repositories. They never reach a real herdr core, your settings or
your projects. They cover the gate, the round logic, the review timeout, the
design tab's wait, tab matching, starting agents, closing them, which
terminal a command runs in, settings, `relay doctor`, and that relay writes
nowhere else than it says. Every test also checks that relay typed only into
terminals that were idle or done. What they cannot cover is the behaviour
of the real CLIs, so after a change to how agents are started or messaged,
run one real loop in a scratch repository.

## Remove

Delete the link `~/.claude/skills/relay`, your clone, `~/.config/relay`, and
the `.relay/` folder of any repository you used it in.
