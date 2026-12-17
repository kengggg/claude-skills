---
name: clarify
description: Use when the owner asks to be questioned before work starts, with a phrase such as "ask me questions to clarify" or "interview me", or when a clarify cycle is already active in the session. The hooks run the protocol; this skill is the manual entry (print the protocol, check the status, export the plan).
---

# clarify

The clarify hooks drive the protocol. When the owner writes a phrase such as "ask me questions to clarify", the prompt hook injects the instructions for the cycle, the tool hook refuses changes until the questions are answered and played back, and the stop hook refuses a turn that ends without the printed question block or playback block.

## What you do

- Follow the injected instructions exactly. They are the protocol; this file only points at it.
- The injected instructions carry the full path of the clarify script. Use that path for every command. `${CLAUDE_PLUGIN_ROOT}` is not set in the environment of Bash tool commands, so do not rely on it.
- Investigate read-only first, ask numbered plain-text questions, wait for the owner's reply, play back what you understood, then carry out the plan (low risk) or wait for the owner's go (high risk).
- Never open the gate yourself. Release comes only from the owner's own words in a prompt.

## Commands

Run each as `bash "<script path>" <command>`:

- `status`: the state of the cycle in three lines.
- `show`: print the stored question block or playback block again.
- `export`: the latest playback as Markdown (decisions, assumptions, plan). Writes nothing.
- `doctor`: checks bash, jq, the data directory, the hooks file and recent gate failures.
- `protocol`: print the full protocol text by hand.

If the script path is not in your context, this file's own location gives it. From the skill directory:

`bash "${CLAUDE_SKILL_DIR}/../../scripts/clarify" protocol`

or, where the plugin root is set:

`bash "${CLAUDE_PLUGIN_ROOT}/scripts/clarify" protocol`
