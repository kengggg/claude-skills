# Claude Code skills

Custom skills for Claude Code, shared for reuse.

| Skill | Description |
|---|---|
| [`relay`](skills/relay/) | Run an implement and review loop between Claude Code and Codex in herdr tabs. Needs herdr-core (`hc`). |
| [`clarify`](plugins/clarify/) | A plugin. Type `ask me questions to clarify` and the agent asks questions and plays back its plan before it changes anything. Needs bash and jq. |

## Install

Clone the repository once, then link the skill you want into your Claude Code
skills folder:

```sh
git clone https://github.com/kengggg/claude-skills ~/claude-skills
mkdir -p ~/.claude/skills
ln -s ~/claude-skills/skills/relay ~/.claude/skills/relay
```

`git pull` in the clone updates every skill you linked. Copying a folder from
`skills/<name>/` into `~/.claude/skills/` works too.

### Plugins

A plugin installs from inside Claude Code, with no clone:

```text
/plugin marketplace add kengggg/claude-skills
/plugin install clarify@kengggg
```

Each skill's and plugin's own README says what it needs and how to use it.

## Licence

MIT. See [LICENSE](LICENSE).
