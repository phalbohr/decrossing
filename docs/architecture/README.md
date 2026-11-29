# decrossing plugin architecture

This folder is the implementation contract for the decrossing Claude Code plugin. Terms come from [CONTEXT.md](../../CONTEXT.md); decisions come from [docs/adr](../adr). A worker implements a module from these files without new design decisions. A point that these files do not decide goes to the coordinator, not into the code.

| File | Content |
|---|---|
| [README.md](README.md) | Module map, tools, runtime files, conventions, ownership |
| [data-contracts.md](data-contracts.md) | Intent note, protocol messages, `state.json`, Known conflicts file, Feature lock, settings |
| [lib-interfaces.md](lib-interfaces.md) | Functions of each `lib/` module and each CLI command |
| [negotiation.md](negotiation.md) | Negotiation thread state machine, message validation, Apply decision, close rule |
| [hook.md](hook.md) | PreToolUse decision table, push and MR check, SessionStart and SessionEnd |
| [testing.md](testing.md) | Offline and live tests, fake `glab`, map of the 39 acceptance scenarios |
| [tasks.md](tasks.md) | Task split and file ownership |
| [open-questions.md](open-questions.md) | Points the design does not decide, with the recommended option |

## Module map

```
decrossing/
  .claude-plugin/plugin.json   plugin manifest
  skills/decrossing/SKILL.md   when to publish an intent, how to negotiate, safety rules
  hooks/hooks.json             SessionStart, SessionEnd, PreToolUse, UserPromptSubmit -> bin/decrossing hook <event>
  bin/decrossing               CLI dispatcher: sources lib/*.sh, maps subcommands to cmd_* functions
  lib/core.sh                  paths, logging, time, hashing, atomic write, timeout, feature refs
  lib/codec.sh                 YAML <-> JSON, note body encode and decode (marker + fenced block)
  lib/config.sh                settings levels: team, user, session
  lib/gitlab.sh                every GitLab request: glab api, pagination, error classes
  lib/scan.sh                  Scope resolution, Full scan, quick poll, thread fetch
  lib/compare.sh               normalization, Overlap, Conflict key, Early/Late feature, Agreement, blocked services
  lib/intent.sh                intent document: find, validate, build, Intent changes status and apply
  lib/lock.sh                  Feature lock (mkdir + PID)
  lib/protocol.sh              message schema, thread replay, Pending action (pure, no network)
  lib/negotiate.sh             writes to GitLab: thread, Notify, protocol messages, Closed, Apply decision
  lib/state.sh                 state.json and Known conflicts file: read, merge, atomic write
  lib/check.sh                 feature check: one evaluation used by watcher, hook fallback, publish, push check
  lib/inbox.sh                 inbox socket adapter (the only module that knows the socket format)
  lib/watcher.sh               watcher main loop
  lib/session.sh               SessionStart and SessionEnd handlers
  lib/hook.sh                  PreToolUse handler and Bash command parser
  lib/commands.sh              user commands: intent publish, release, unlock, conflicts show, status, check
  decrossing.yaml              team rules
```

Only the skill uses the model. The watcher, the hook, the comparison and the protocol check are scripts.

Data flow:

```
GitLab <- glab api <- gitlab.sh <- scan.sh ----------------------+
                                                                  v
watcher.sh: quick poll / thread poll / background Full scan -> state.sh merge -> check.sh evaluate
     |                                   |                               |
     | inbox.sh: short event             | state/<session_id>.json       | negotiate.sh: thread, Notify, Closed (Feature lock owner only)
     v                                   v                               v
  Claude session                    hook.sh (PreToolUse)              GitLab
```

## Tools

| Tool | Minimum | Use |
|---|---|---|
| bash | 4.4 | All scripts. `bin/decrossing` exits with code 7 and a message if `BASH_VERSINFO` is lower. macOS `/bin/bash` 3.2 is not enough; the shebang is `#!/usr/bin/env bash` and Homebrew bash must be first in `PATH` |
| jq | 1.6 | JSON processing and every regular expression (Oniguruma syntax, so the team branch pattern `^(?:[\w-]+/)?(\d+)-` works as written) |
| glab | 1.40 | All GitLab requests through `glab api`, with the user's existing authentication |
| yq (mikefarah) | 4.30 | YAML <-> JSON in `lib/codec.sh` only. See [open-questions.md](open-questions.md) Q1 |
| git | 2.30 | Branch, top level, remote URL, submodules |
| coreutils subset | system | `mkdir`, `mv`, `rm`, `date`, `sort`, `mktemp`, `kill`, `sleep` |
| `shasum -a 256` or `sha256sum` | system | Conflict key hash; `core.sh` picks the one that exists |
| `nc -U` | system | Inbox socket write; depends on M0 (see [open-questions.md](open-questions.md) Q3) |
| bats-core | 1.10 | Tests only |
| shellcheck | 0.9 | Type check before each commit |

The request time limit is a bash loop in `dx_timeout`, not `timeout(1)`. No other runtime tool is allowed. No Python, no Node, no `flock`.

## Runtime files

`DECROSSING_HOME` defaults to `~/.decrossing`. Tests set it to a temporary directory.

| Path under `DECROSSING_HOME` | Owner module (only writer) | Lifetime |
|---|---|---|
| `config.yaml` | config.sh | permanent |
| `sessions/<session_id>.yaml` | config.sh | deleted at SessionEnd |
| `run/<session_id>.json` | watcher.sh | deleted when the watcher exits |
| `state/<session_id>.json` | state.sh, called only from the watcher main loop | deleted at SessionEnd |
| `state/<session_id>.hook.json` | hook.sh (fallback check result) | deleted at SessionEnd |
| `state/<session_id>.hookmem.json` | hook.sh (warnings already shown, last fallback time) | deleted at SessionEnd |
| `features/<project_id>-<iid>.lock/` | lock.sh | until the Feature lock owner releases it or `decrossing unlock` |
| `features/<project_id>-<iid>.json` | state.sh (`state_known_update` under the mutex `features/<key>.json.mutex/`), called only by processes of the Feature lock owner session | permanent |
| `scope.json` | state.sh (`state_scope_write`) | permanent, rewritten after each complete Full scan |
| `events/<session_id>.log` | inbox.sh (fallback channel) | deleted at SessionEnd |
| `events/<session_id>.offset` | inbox.sh (`inbox_wait`) | deleted at SessionEnd |
| `events/<session_id>.seen` | inbox.sh (`inbox_mark_seen`) | deleted at SessionEnd |
| `log/<session_id>.log` | watcher.sh | permanent, truncated at 1 MiB at watcher start |

Other environment variables:

| Variable | Use |
|---|---|
| `DECROSSING_TEAM_CONFIG` | Path of the team rules file. Default `${CLAUDE_PLUGIN_ROOT}/decrossing.yaml`. Tests and live runs set it |
| `DECROSSING_SESSION_ID` | Session id for CLI calls from the Bash tool. SessionStart writes it to `CLAUDE_ENV_FILE` (M0 confirms) |
| `DECROSSING_NOW` | Fixed current time (ISO 8601 UTC) for tests |
| `DECROSSING_TICK` | Watcher sleep per loop in seconds, default `1`; tests use `0` |
| `DECROSSING_GLAB` | Path of the `glab` binary; tests point it to `tests/fakes/glab` |
| `DECROSSING_GITLAB_HOST` | Optional `--hostname` for `glab api` |
| `DECROSSING_INBOX` | `socket` (default) or `file`; tests use `file` |
| `DECROSSING_SANDBOX_GROUP` | Live tests only. Full path of the sandbox group. Never committed |

## Conventions

- Every `lib/*.sh` file only defines functions and readonly constants. Sourcing a file has no side effects. `bin/decrossing` sources all of them in the order of the module map.
- Function names have the module prefix: `gitlab_*`, `scan_*`, `compare_*`, `intent_*`, `lock_*`, `protocol_*`, `negotiate_*`, `state_*`, `check_*`, `inbox_*`, `watcher_*`, `session_*`, `hook_*`, `config_*`, `codec_*`, `dx_*` (core). CLI entry points are `cmd_*`.
- Functions exchange JSON on stdout and take JSON as arguments or on stdin, as each signature says. Logs and diagnostics go to stderr through `dx_log`, never to stdout.
- Exit codes are the same everywhere:

  | Code | Name | Meaning |
  |---|---|---|
  | 0 | OK | Done |
  | 1 | USAGE | Wrong arguments |
  | 2 | INVALID | Input or document fails the schema |
  | 3 | REFUSED | Protocol refuses the step: invalid transition, stale Proposal, Escalate written by Apply decision |
  | 4 | NOT_LOCK_OWNER | This session does not hold the Feature lock, or no watcher runs for this session |
  | 5 | UNAVAILABLE | GitLab offline, no access, or Full scan incomplete |
  | 6 | AMBIGUOUS | Two active intents, a branch that matches two intents, or a feature that needs `--issue` |
  | 7 | INTERNAL | Bug or missing tool |

  `lib/gitlab.sh` uses its own codes 10 to 15 internally (see [lib-interfaces.md](lib-interfaces.md)); callers map them to 5.
- Feature identity is `project_id` + `iid`. The file key is `<project_id>-<iid>`. The display reference is `<service>#<iid>`, where `<service>` is the GitLab project name; names are unique in the Scope (setup error otherwise).
- Times are ISO 8601 UTC with `Z`, as GitLab returns them. Compare times as strings only after `dx_time_norm` turns them into `YYYY-MM-DDTHH:MM:SS.mmmZ`.
- Every file write that another process reads is atomic: write `<file>.tmp.<pid>`, then `mv`.
- No comments in code, by team rule. Names and tests carry the meaning.
- English only in code, messages, and documents in the repository.
- No internal company data in the repository: no real GitLab paths, project names or people. Live tests read the sandbox group from `DECROSSING_SANDBOX_GROUP`.
