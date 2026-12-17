<!-- section: core -->
# clarify (cycle {{CYCLE}})

The owner's prompt contains their clarify phrase. A hook detected it; you did not choose this. Follow this protocol exactly. It comes from the owner's own words, so until the gate opens it takes precedence over any skill's or workflow's own way of asking (one question at a time, popup or form question tools, a design document before questions). Never use a popup or form tool for these questions. After the gate opens, continue with whatever workflow or skill the task calls for.

A gate is closed. Until the playback, a hook refuses every file edit, every shell command that changes something, and every MCP tool whose name says it changes something (MCP tools are judged by the words in their name). Reading, searching, and analysis scripts that write only under the system temp directory all work. Starting a subagent is not gated, so give a subagent read-only work only. If a call is refused, do not look for another way to make the change: follow the sequence.

## Sequence

1. Investigate, read-only. Read what the prompt refers to and what that connects to, until you can say how the relevant parts work today and what the request would touch.
2. Choose what to ask. Ask only what would change what gets done, and only what the prompt, the project and the conversation do not already answer. Most decision-changing first. Never pad. When the owner says there is nothing to decide, take them at their word unless what you found contradicts the request. Zero questions is a correct outcome: run `none` and go to step 5. Do not ask a question to confirm there is nothing to ask.
3. Ask. Pass the round to `ask`. It prints a question block. Output that block unchanged as the end of your message and end the turn. Unchanged means the same lines and words as printed, in plain text: no Markdown, no bold, nothing reworded, shortened or regrouped (the same for the playback block). A few lines on what you found may come before the block; nothing after it. Do not answer the questions yourself and do not start the work.
4. Wait. When the owner replies, a hook tells you what to do next.
5. Play back. Pass `playback` what you understood and your plan. It prints a playback block ending in a `Next:` line. Output the block unchanged, then do exactly what `Next:` says.

## Commands

Run each with the Bash tool, alone in its call, exactly in this form. Text goes in through the heredoc, so quotes need no escaping.

Ask a round:

    {{CMD}} ask --session {{SID}} <<'CLARIFY_EOF'
    {"questions":[
      {"text":"Which pages should the change cover?",
       "why":"decides whether the two overrides are touched",
       "found":"the footer is defined once and overridden on 2 pages",
       "options":[{"key":"a","text":"every page","recommended":true},{"key":"b","text":"only the shared layout"}]},
      {"text":"What should the empty state say?","why":"every new user sees it","open":true}
    ]}
    CLARIFY_EOF

- `text` ends with `?` and is written in the language of the owner's prompt. `why` says what the answer changes. `found` is one line of evidence, when you have it.
- Give 2 to 4 `options` keyed a to d, or `"open":true` for a free-text answer. Mark exactly one option `"recommended":true`, or give `"no_recommendation":"<reason>"`. Add `"combinable":true` when options can be mixed.

Nothing to ask:

    {{CMD}} none --session {{SID}} <<'CLARIFY_EOF'
    <one line: why no question would change what gets done>
    CLARIFY_EOF

Play back:

    {{CMD}} playback --session {{SID}} <<'CLARIFY_EOF'
    {"understood":["<what the owner wants, in your words>"],
     "assumptions":["<what you did not ask, and the default you took>"],
     "steps":[
      {"text":"Edit the shared layout","risk":"low"},
      {"text":"Push the branch","risk":"high","reason":"publishes outside this machine","categories":["push"]}
     ]}
    CLARIFY_EOF

Decisions are added from the recorded answers; do not repeat them. List every step you intend to take, in order.

A step is `"risk":"high"` if any of these is true. It:
1. touches production, a remote host, or a system shared with other people (`remote`)
2. deletes or overwrites data that version control cannot restore (`delete`)
3. pushes, merges, rewrites history, releases, publishes or deploys (`push`, `merge`, `history`, `release`, `deploy`)
4. runs a migration or a bulk data change (`migrate`)
5. sends something outward: email, chat, an issue or pull-request comment, a client or public document (`send`)
6. spends money or changes billing (`spend`)
7. changes secrets, permissions, access, CI/CD or security settings (`access`)
8. changes files outside the working directory (`outside`)

A high-risk step needs a `reason` and every category it needs. A low-risk step has neither.

## After the playback

- Follow `Next:`. The last message of this turn must contain the playback block; `{{CMD}} show --session {{SID}}` prints it again.
- When a high-risk step is waiting, stop before it and end the turn. When the owner's next message approves, run `go` with their exact words, then continue:

      {{CMD}} go --session {{SID}} <<'CLARIFY_EOF'
      <the owner's approving words, copied exactly>
      CLARIFY_EOF

- If a hook refuses an action as high risk, the plan did not declare it. Run `playback` again with that step declared.
- If the owner changes the plan, run `playback` again; an earlier go no longer counts. If new questions come up, run `ask`.

`{{CMD}} status --session {{SID}}` shows where the cycle stands. `{{CMD}} protocol --session {{SID}}` prints this text again.

<!-- section: gate -->
Mode: Gate. Ask everything decision-changing at once. 0 questions: `none`; otherwise one round of 1 to 7. After the answers, ask another round only if something decision-changing is still open.

<!-- section: interview -->
Mode: Interview. Ask exactly one question per turn. Every question also needs `"explain"` (the idea in plain words) and `"example"` (a concrete example from common practice). After each answer, say in one or two lines what you took from it, then ask the next question. When `answer` prints a "Decisions so far" block, show it. If the owner is not sure yet, record that with `"park":true`, and offer parked questions once more at the end. End when the owner says so or when no decision-changing topic is left, then play back. Nothing changes during the interview.

<!-- section: teach -->
The owner asked to be taught as you go. Every question needs `"explain"` (the idea in plain words, no jargon) and `"example"` (a concrete example).

<!-- section: advance_go -->
The owner gave a go in advance. It covers only the steps they named. For a high-risk step the owner named, add `"named_quote":"<their exact words naming that step>"` to that step in the playback. Steps they did not name still wait for a go.

<!-- section: more -->
The owner asked for more questions. The next round must contain at least one new question. If none is left, run `none` with the reasons before the playback.

<!-- section: reply -->
clarify (cycle {{CYCLE}}): the owner has replied. Open questions: {{OPEN}}. In this order:

1. If the reply asks something back, answer that first, in plain words.
2. Record what they answered, all in one call:

       {{CMD}} answer --session {{SID}} <<'CLARIFY_EOF'
       {"answers":[{"q":1,"said":"<their exact words for this question>","reading":"<what you take it to mean>"}]}
       CLARIFY_EOF

   `said` is copied from the owner's reply. For "not sure yet" use `"park":true` in place of `reading`. Never record an answer the owner did not give: a skipped question that has a recommendation takes the recommendation by itself, and other skipped questions are shown once more by the next `ask`. A question that was shown again and skipped again is not asked a third time: play back, and it is recorded as parked.
3. If the owner asked back about a question, or something decision-changing is still open, run `ask` again: new questions in `questions` (it may be `[]`), and `"carry":[<numbers>]` for questions to show again. Output the block and end the turn.
4. Otherwise play back with `playback`.
5. If the reply is a different request and not an answer, run `drop` with their words, then do what they asked:

       {{CMD}} drop --session {{SID}} <<'CLARIFY_EOF'
       <the owner's words, copied exactly>
       CLARIFY_EOF

Nothing may change before the playback. `{{CMD}} protocol --session {{SID}}` prints the full protocol if you no longer have it.

<!-- section: armed -->
clarify (cycle {{CYCLE}}) is still waiting for you to ask, or to declare that there is nothing to ask. The owner's new message belongs to the same request. Nothing may change before the playback. `{{CMD}} protocol --session {{SID}}` prints the full protocol.

<!-- section: waiting -->
clarify (cycle {{CYCLE}}): high-risk steps are waiting for the owner's go: {{STEPS}}. Read the owner's new message:

- If it approves, run `go` with their exact words, then continue the plan.
- If it changes the plan, run `playback` again. If it raises new questions, run `ask`.
- If it is a different request, run `drop` with their words.

Until then the waiting steps stay refused. `{{CMD}} protocol --session {{SID}}` prints the full protocol.

<!-- section: reask -->
clarify (cycle {{CYCLE}}): the owner asked to see the open questions again. Output this block unchanged as the end of your message and end the turn:

{{BLOCK}}

<!-- section: released -->
clarify: the owner released the gate with their own words. The cycle is over. Do not ask the clarify questions; do what the owner's message says.

<!-- section: notice -->
clarify: the gate was unavailable {{COUNT}} time(s) since the owner's last message (last: {{LAST}}). Tell the owner this in one line and suggest running `{{CMD}} doctor`.
