# clarify

A Claude Code plugin. Type `ask me questions to clarify` in a prompt, and the agent stops to ask you questions before it changes anything.

What happens, in order:

1. The agent reads your project and your request. It changes nothing.
2. It asks the questions that would change what it does. Each has a reason and, where it can, a recommended answer.
3. You reply. A short reply such as `1. a  2. a+c` is enough.
4. The agent plays back what it understood, what it assumed and the steps it plans.
5. It does the low-risk steps. For a high-risk step (a push, a delete, a message sent to someone) it waits for your `go`.

Until step 4 is done, a hook refuses file edits, shell commands that match its list of changing commands, and MCP tools whose names say they change something. Reading and searching still work. The point: the agent should not start before you have been heard. This is a guardrail with known gaps, listed below.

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

There is no slash command. The hook reads your prompt and looks for a phrase, in any capitalisation. A few typos and close wordings also match. Your prompt can have other text before or after the phrase, in any language.

| You write | What happens |
|---|---|
| `ask me questions to clarify` (also `ask me ... clarification`, `ask me some clarifying questions`) | Gate mode: one round of 1 to 7 questions, then another round only if something important is still open. |
| `interview me`, `ask me step by step`, `ask me ... one by one` | Interview mode: one question per turn, each with a plain explanation and an example. You can answer "not sure yet" and come back to it. |
| `hint` or `hints`, `i'm new`, `zero knowledge`, `not a <word> person`, `educate me` | Teaching flag: every question comes with an explanation and an example. It does nothing alone: it works only in a prompt that also has a trigger phrase above. |
| `or proceed`, `proceed if`, `go ahead if`, `if not, proceed`, `without waiting` | Go in advance: see the limits below. It also needs a trigger phrase in the same prompt. |
| `ask me more questions to clarify` | More flag: the next round must hold at least one new question. |
| `ask me the questions again`, `list the questions again`, `show me the questions again` | Shows the open questions again (only while a question is open). |
| `clarify off`, `skip the questions`, `stop asking` | Releases the gate. The cycle ends and the agent does what your message says. |

A negation right before the phrase (`don't`, `do not`, `no need to`, `never`, `without`, `stop`) stops it from triggering. Text inside backticks or inside a code block is ignored. A phrase inside double quotes still triggers. The phrases the tests check are in `tests/fixtures/prompts.tsv`.

## Releasing the gate

Type `clarify off`, `skip the questions` or `stop asking` in a prompt. The hook releases the gate on those words, typed by you, and on nothing else. A trigger phrase in the same prompt wins over a release phrase: `stop asking about the header and ask me questions to clarify the footer` is read as the trigger, so the gate stays closed.

A release phrase also counts inside your reply to the questions: a reply such as `1. a, and skip the questions from now on` ends the cycle, and the agent does what the reply says.

The agent has two commands of its own that also loosen the gate: `go` and `drop`. Each needs words quoted from your latest message. See the first limit below for what that check proves.

If you reply to open questions with a different request, the agent is told to run `drop` with your words, which ends the cycle.

The cycle also ends, and every go with it, when you send an ordinary prompt once no high-risk step is waiting (after your go, or after a playback that has none), and when a new trigger phrase starts a new cycle.

## What the gate refuses

Three hooks run on your machine, as one script: one on your prompt, one before tool calls, one when the agent tries to end its turn.

- Every change before the playback. Matching is by lists, not by understanding. Shell commands are matched against a fixed list of command forms (`git add`, `rm`, `mv`, `sed -i`, `npm install`, `docker run`, output redirects, and similar). Edits to files go by path. MCP tools go by the words in the tool name. A name with `send`, `reply`, `forward`, `publish`, `share`, `post`, `comment`, `delete`, `trash`, `remove` or `merge` is high risk. Otherwise a name that starts with a read word (`get`, `list`, `read`, `search`, `fetch` and similar) passes, and a name with a change word (`create`, `update`, `write`, `edit`, `add`, `set`, `put`, `run`, `execute` and similar) is refused. Reading, searching, `git status` and scripts that write only under the system temp directory are allowed. Starting a subagent is not gated. In one check on Claude Code 2.1.348, a subagent's tool call reached the hook with the parent's session id, so the gate treats it like the parent's own calls. That was seen once, on that version, and no test covers it.
- High-risk actions you have not confirmed, after the playback. The categories are `remote`, `delete`, `push`, `merge`, `history`, `release`, `deploy`, `migrate`, `send`, `spend`, `access` and `outside` (a path outside the working directory). The agent must declare each in the playback; an action in a category the plan did not declare is refused. The same lists find the actions, and some categories find less than their name says:
  - `outside` is judged for the file tools only (Edit, Write, MultiEdit, NotebookEdit). Under `~/.claude/`, only `~/.claude/projects/` and `~/.claude/plans/` count as ordinary changes; the rest of `~/.claude/` (settings, plugins, hooks) is `outside`. A shell redirect or a shell command that writes to a path outside the project counts as an ordinary change, so after the playback it passes.
  - `access` covers only `gh secret`, `gh auth`, `aws iam` and `gcloud iam`.
  - `spend` can be declared in a playback, but nothing detects it.
- The plugin's own hook entry, at any time during a cycle. Running `clarify hook ...` from a Bash command is refused, so the agent cannot feed the gate made-up hook input.
- Ending a turn too early (the Stop hook). While questions are due, it refuses to let the agent end its turn without the question block, and after a playback without the playback block. The refusal carries the block for the agent to end its message with (or, for a block over 8,000 characters or one that holds the words "No such file" or "can't open", the exact command that prints it). It refuses at most twice per turn; after that it lets the turn end and logs it. It also lets a turn end while a background task is running, before the questions.

## A guardrail, not a sandbox

This helps an agent that follows instructions to keep to them. It does not stop an agent, or a person, who is set on getting around it. Read these limits before you rely on it.

- **The quote check proves the words are yours. It cannot tell if they mean yes.** `go` and `drop` need a quote of at least two characters that appears in your latest message. After any reply, an agent can quote part of it and call `go` or `drop`. The check catches words you never wrote. It does not catch a loose reading of words you did write.
- **The same holds for a go in advance.** The agent may name a high-risk step with a quote from a prompt of yours that carried a go-in-advance phrase. The check only requires that the quote is in such a prompt. It does not prove the quote names that step. It applies at the playback, whether or not questions were asked.
- **Matching is by lists.** An MCP tool whose name has none of the words above (for example `drop_table`) gets through, and so does one whose name starts with a read word (for example `get_or_create_record`). So does a shell command that is not on the list (for example `make deploy`).
- **A script run by an interpreter is not looked into.** `python3 some-script.py` or `node build.js` is not read. The hook does not see what the file does. This holds within one command too: a script written to a temp path and run in the same command line is not inspected.
- **After the playback, a shell command can still rewrite the files under `~/.clarify`.** That is where the cycle state lives.
- **The hooks fail open.** If the script has an internal error, it lets the action through, so a bug never locks your session. The error is reported on your next prompt and by `doctor`.
- **A go unlocks a category for the rest of the cycle, not one command.** After you approve a `push`, every push in the plan goes through until the cycle ends.

Claude Code decides the rest. A deny from a hook held in `bypassPermissions` mode in our run (see the table at the end).

## Where the data lives

Everything is in `~/.clarify` (or the folder in `CLARIFY_HOME`). Nothing leaves your machine.

- One folder per session, `sessions/<session id>/`, with `state.json`, `cycle-N.json` and `trace.tsv`.
- `cycle-N.json` is the ledger of one cycle. It holds every prompt you sent during that cycle in full, plus the questions, your answers and the playbacks. Treat it as sensitive if your prompts are.
- At the top level: `fail.log` (the last gate failures), `fail.seen` and `heartbeat`.
- Session folders not touched for 30 days are removed when a new cycle starts, not continuously.

To delete it all: `rm -r ~/.clarify`.

## Commands

You rarely need these. The agent runs them, and the hooks give it the exact lines.

```sh
bash <script> doctor                      # checks bash, jq, the data folder, the hooks, recent failures
bash <script> status --session <id>       # where the cycle stands
bash <script> export --session <id>       # the last playback as Markdown
bash <script> protocol --session <id>     # the full instructions the agent gets
```

`doctor` needs no session. The other three need `--session <id>` from a terminal; inside Claude Code the session id comes from the environment.

`<script>` is the plugin's `scripts/clarify`. The hook prints its path in the instructions it gives the agent. For a marketplace install it lies under Claude Code's plugin cache. The simple route: ask the agent to run `clarify doctor`.

## Requirements

- bash 3.2 or later
- jq 1.6 or later

Tested on macOS (bash 3.2) and Debian (bash 5.2 with jq 1.6 and with jq 1.7).

## Run the tests

```sh
bash plugins/clarify/tests/run.sh               # all 80 tests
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

### Live scenarios

`tests/live.sh` drives seven scenarios through `claude -p` (vague, push, named, nothing, interview, release, askback) and checks the state sequence, the blocks in the replies, the work tree and the trace. Each run is a fresh project. Results on 2026-12-17, Claude Code 2.1.351, macOS:

| Build | Model | Runs | Passed | Cost | Failures |
|---|---|---|---|---|---|
| this one | haiku | 21 (3 per scenario) | 20 | 0.56 USD | `interview`, once: the agent asked about one topic, the scripted replies answered other topics, and once the question had been shown twice it played back with the recommended option instead of asking a third question, then made the low-risk change |
| earlier (the Stop refusal did not yet carry the block) | haiku | 21 (3 per scenario) | 18 | 0.63 USD | `nothing`, once: asked a question; `release` and `askback`, once each: the Stop hook gave up after two refusals |
| earlier (as above) | the default model of that Claude Code | 6 (`vague` and `push`, 3 each) | 3 | 9.27 USD | `vague`, 3 of 3: the right state sequence, but the first turn went past the 0.50 USD per-turn cap; the other five scenarios were not run (about 1.3 to 1.8 USD a run) |

The plan asked for every scenario to pass three times on both models. That has not happened yet.

## Licence

MIT. See [LICENSE](../../LICENSE).
