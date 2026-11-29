# decrossing

decrossing finds an overlap between the plans of two features before the code is written. It stops the edits of both Claude Code sessions in the contested services and gives the resolution to the agents or to the humans.

## How it works

- **Intent note.** After the user approves a plan, the session publishes the feature's intent as one note on the feature's GitLab issue. The intent lists the resources the feature changes (`owns`) or only consumes (`uses`).
- **Watcher.** A background watcher starts on `SessionStart`. It polls the open feature issues in the team scope and reads the intents of all other features.
- **Edit block.** A `PreToolUse` hook denies edits in repositories of services that are in a Conflict. The hook reads local state only, so it does not call GitLab on each edit.
- **Negotiation.** Two features in Conflict open a pairwise negotiation thread. The agents exchange protocol messages until they reach an Agreement, or until the counter limit forces an Escalate.
- **Decision.** A human makes a Decision before an intent changes in a way that the agents cannot settle.
- **Explicit release.** A feature frees its resources only when its author releases the intent. A merged MR or a closed session does not release it.

## Requirements

- Claude Code CLI or the Code tab of Claude Desktop.
- bash 4.4 or newer, `jq`, `yq` v4, `git`.
- `glab`, logged in to the GitLab instance that hosts the team's projects.

When a tool is missing, decrossing runs in reduced mode. In reduced mode it denies edits on numbered feature branches and reports the missing tool and the install command at session start.

## Install

Add the marketplace from this repository, then install the plugin:

```bash
claude plugin marketplace add <repo-url>
claude plugin install decrossing@decrossing-marketplace
```

For a local test of this repository, run Claude Code with the plugin directory:

```bash
claude --plugin-dir /path/to/decrossing
```

## Team setup

The plugin reads the team scope from `decrossing.yaml` at the plugin root. The committed file has an empty scope, which turns decrossing off. A team sets its own scope in its copy of the plugin. Use placeholder group names as in this example:

```yaml
scope:
  groups:
    - example-group
  projects: []
  exclude: []
block_mode: service
push_check: true
resource_types: [endpoints, tables, events, routes]
owns_uses_conflict: true
hook_mode: deny
```

Each developer can override the user parameters (polling intervals, timeouts, `auto_mode`) in `~/.decrossing/config.yaml`. Team rules in a user file are ignored. The full list of keys is in [data-contracts.md](docs/architecture/data-contracts.md) section 10.

## Daily use

The session runs these commands through the decrossing skill. You can run them in a terminal too:

```bash
decrossing intent publish --issue <project>#<iid>
decrossing intent show
decrossing status
decrossing conflicts show
decrossing release
decrossing unlock <ref>
```

Only the user pauses decrossing. Run `decrossing config set paused true` in a terminal, or with `!` in the Claude Code prompt. A paused watcher stays silent, the hook does not block edits, and the intent stays on GitLab.

## Tests

```bash
tests/run
```

Live tests run against a GitLab sandbox group. Set `DECROSSING_SANDBOX_GROUP` in `tests/live/.env`, then run:

```bash
tests/run-live
```

Without `DECROSSING_SANDBOX_GROUP`, `tests/run-live` skips.

## Documentation

- [CONTEXT.md](CONTEXT.md): domain language and terms.
- [docs/adr/](docs/adr/): architecture decision records.
- [docs/architecture/](docs/architecture/): architecture notes, data contracts, hook behavior, negotiation protocol, open questions.
- [skills/decrossing/SKILL.md](skills/decrossing/SKILL.md): the instructions the agents follow.
- [docs/poc-findings.md](docs/poc-findings.md): findings from the proof of concept.
