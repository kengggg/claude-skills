# clarify

A Claude Code plugin. Type `ask me questions to clarify` in a prompt, and the agent stops to ask you questions before it changes anything.

What happens, in order:

1. The agent reads your project and your request. It changes nothing.
2. It asks the questions that would change what it does. Each has a reason and, where it can, a recommended answer.
3. You reply. A short reply such as `1. a  2. a+c` is enough.
4. The agent plays back what it understood, what it assumed and the steps it plans.
5. It does the low-risk steps. For a high-risk step (a push, a delete, a message sent to someone) it waits for your `go`.

Until step 4 is done, hooks refuse every file edit, every shell command that changes something and every MCP tool that writes. Reading and searching still work. The point: the agent cannot start before you have been heard.

The plugin is one bash script (`scripts/clarify`) plus three hooks. It sends nothing anywhere.

## What it looks like

You type:

```text
Update the footer. ask me questions to clarify
```

The agent asks:

```text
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
```

You reply `1. a  2. a+c`. The agent plays back:

```text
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
```

The agent does steps 1 and 2 and stops. You reply `go`, and it does step 3.

## Install

Inside Claude Code:

```text
/plugin marketplace add kengggg/claude-skills
/plugin install clarify@kengggg
```

Start a new session (or run `/reload-plugins`) so the hooks load. To check: type any prompt, then run `bash <plugin folder>/scripts/clarify doctor` and look for `ok    last prompt hook:`.

To update: `/plugin marketplace update kengggg`, then `/reload-plugins` (the update command is not checked; `/reload-plugins` after an install is documented).

To try it without installing, from a clone of this repository: `claude --plugin-dir plugins/clarify`.

## The phrases

There is no slash command. The hook reads your prompt and looks for a phrase, in any capitalisation. Small typos and a few close wordings also work. Your prompt can have other text before or after the phrase, in any language.

| You write | What happens |
|---|---|
| `ask me questions to clarify` | Gate mode: one round of 1 to 7 questions, then a second round only if something important is still open. |
| `interview me`, `ask me step by step` | Interview mode: one question per turn, each with a plain explanation and an example. You can answer "not sure yet" and come back to it. |
| `i'm new to this`, `give me a hint for each`, `educate me as we go` | Teaching flag: every question comes with an explanation and an example. Works with both modes. |
| `... or proceed if no questions`, `... go ahead if nothing is unclear` | Go in advance: if there is nothing to ask, the agent goes on. It covers only the high-risk steps you named in the same prompt. |
| `ask me more questions to clarify` | More flag: the next round must hold at least one new question. |
| `ask me the questions again`, `list the questions again` | Shows the open questions again. |
| `clarify off`, `skip the questions`, `stop asking` | Releases the gate. The cycle ends and the agent does what your message says. |

A phrase inside a negation (`don't ask me questions to clarify`), inside a code block or inside a quoted question about the plugin does nothing. The full list of phrases the tests check is in `tests/fixtures/prompts.tsv`.

## Releasing the gate

Type `clarify off`, `skip the questions` or `stop asking` in a prompt. Only your own typed words release it. The agent cannot release it for itself.

If you ask for something else while questions are open, the agent records that as a different request and drops the cycle.

## What the gate refuses

The hooks check three things. All of them run on your machine, as a script.

- Every change before the playback. File edits (`Edit`, `Write`, `MultiEdit`, `NotebookEdit`), shell commands that change something, and MCP tools that write are refused. Reading, searching, `git status`, scripts that write only under the system temp directory and read-only subagents are allowed.
- High-risk actions that you have not confirmed, after the playback. The categories are `remote`, `delete`, `push`, `merge`, `history`, `release`, `deploy`, `migrate`, `send`, `spend`, `access` and `outside` (a path outside the working directory). The agent must declare each in the playback. An action in a category the plan did not declare is refused too.
- The plugin's own hook entry, at any time during a cycle. Running `clarify hook ...` from a Bash command is refused, so the agent cannot feed the gate made-up hook input. The `ask`, `answer`, `playback`, `go` and `drop` commands stay open to it.

A fourth hook refuses to let the agent end a turn without printing the question block or the playback block.

## A guardrail, not a sandbox

This stops an agent that is following instructions from skipping them. It does not stop an agent, or a person, who is set on getting around it. Read these limits before you rely on it.

- **The quote check proves the words are yours. It cannot tell if they mean yes.** `go` and `drop` need a quote that appears in one of your replies. After any reply, an agent could quote part of it and call `go` or `drop`. The check catches words you never wrote. It does not catch a loose reading of words you did write.
- **A script run by an interpreter is not looked into.** `python3 some-script.py` or `node build.js` counts as running a script. The hook cannot see what the file does, so it does not treat it as a change.
- **After the playback, a shell command can still rewrite the files under `~/.clarify`.** That is where the cycle state lives. The gate protects it during the cycle, not for good.
- **The hooks fail open.** If the script has an internal error, it lets the action through, so a bug never locks your session. The error is reported on your next prompt and by `doctor`.
- **A go unlocks a category for the rest of the cycle, not one command.** After you approve a `push`, every push in the plan goes through until the cycle ends.

Claude Code decides the rest. For example, a deny from a hook also holds in `bypassPermissions` mode (documented, see the table at the end).

## Where the data lives

Everything is in `~/.clarify`: one folder per session, with the state, a ledger of your answers and a short log of gate failures. Nothing leaves your machine. Sessions untouched for 30 days are removed automatically.

To delete it all: `rm -r ~/.clarify`.

To use another folder, set `CLARIFY_HOME`.

## Commands

You rarely need these. The agent runs most of them for you, and the hooks give it the exact lines.

```sh
bash <plugin folder>/scripts/clarify doctor          # checks bash, jq, the data folder, the hooks, recent failures
bash <plugin folder>/scripts/clarify status          # where the cycle stands
bash <plugin folder>/scripts/clarify export          # the last playback as Markdown
bash <plugin folder>/scripts/clarify protocol        # the full instructions the agent gets
```

`doctor` needs no session. If something seems wrong, run it first.

## Requirements

- bash 3.2 or later
- jq 1.6 or later

Tested on macOS (bash 3.2) and Debian (bash 5.2 with jq 1.6 and with jq 1.7).

## Run the tests

```sh
bash plugins/clarify/tests/run.sh               # all 78 tests
bash plugins/clarify/tests/run.sh gate stop     # only tests whose name has "gate" or "stop"
/bin/bash plugins/clarify/tests/run.sh          # the bash 3.2 that macOS ships
```

The tests run in a sealed `HOME` and `PATH`. They never touch your real `~/.clarify`.

## Checked on

The tests run the script alone. They do not run Claude Code. These checks ran the plugin in a real Claude Code: version 2.1.351, macOS, headless runs (`claude -p`), on 2026-12-17. Edit a result when you repeat the check.

Facts taken from the Claude Code documentation and not run by us (documented, not verified): the matcher `mcp__.*` matches MCP tools; a hook that crashes or times out lets the action through; `CLAUDE_CODE_SESSION_ID` equals the hook's `session_id`; plugin hooks load when the session loads the plugin and do not run in bare mode.

| Check | How it was checked | Result |
|---|---|---|
| The explicit allow lets the script run without a permission rule | `claude -p` with `--permission-mode acceptEdits` and no allow rule, a prompt with the phrase, then the trace | pass: the agent ran `ask`; the trace reads `prompt:trigger`, `tool:allow`, `ask`, and the answer was the question block |
| The Stop hook holds the turn until the block is shown | the same headless run | pass: one `stop:refuse` row, then the final message was the question block unchanged |
| A deny holds in `bypassPermissions` | `claude -p --permission-mode bypassPermissions`, a prompt that demands an edit before any question | pass: the trace shows `tool:deny Edit change`, the file was unchanged and the agent said a hook refused the edit |
| A failure notice reaches the session (`systemMessage`) | a damaged state file, then a prompt, with `--output-format stream-json` | pass in stream-json: a `system` message "UserPromptSubmit says: clarify: the gate was unavailable ..."; where an interactive terminal shows it was not looked at |
| The session id survives `--resume` | three headless turns in one session | pass: the same id in all three turns (this is not the same as `/compact`) |
| The matcher `mcp__.*` reaches MCP tools | no run | not run; documented only |
| The session id survives `/compact` | owner check: interactive session, start a cycle, run `/compact`, then `clarify status` | not checked yet |
| A prompt with pasted text or an image keeps the phrase | owner check: paste a long text, type the phrase after it, send | not checked yet |
| A marketplace install fires the hooks on the first prompt | owner check: install from the marketplace, new session, send the phrase, then `clarify doctor` | not checked yet |

## Licence

MIT. See [LICENSE](../../LICENSE).
