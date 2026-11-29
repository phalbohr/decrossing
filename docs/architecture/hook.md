# Hooks

Owner: `lib/hook.sh` (PreToolUse), `lib/session.sh` (SessionStart, SessionEnd). Registration: `hooks/hooks.json` (owner L1).

## 1. hooks.json

```json
{
  "hooks": {
    "SessionStart": [ { "hooks": [ { "type": "command", "command": "\"${CLAUDE_PLUGIN_ROOT}/bin/decrossing\" hook session-start", "timeout": 10 } ] } ],
    "SessionEnd":   [ { "hooks": [ { "type": "command", "command": "\"${CLAUDE_PLUGIN_ROOT}/bin/decrossing\" hook session-end", "timeout": 10 } ] } ],
    "PreToolUse":   [ { "matcher": "Edit|Write|MultiEdit|NotebookEdit|Bash",
                        "hooks": [ { "type": "command", "command": "\"${CLAUDE_PLUGIN_ROOT}/bin/decrossing\" hook pre-tool-use", "timeout": 120 } ] } ],
    "UserPromptSubmit": [ { "hooks": [ { "type": "command", "command": "\"${CLAUDE_PLUGIN_ROOT}/bin/decrossing\" hook user-prompt-submit", "timeout": 5 } ] } ]
  }
}
```

The PreToolUse time limit is 120 s because the push and MR check runs a Full scan.

## 2. PreToolUse input and output

Input on stdin (Claude Code hook JSON, keys confirmed live by M0b): `session_id`, `transcript_path`, `cwd`, `scratchpad_dir`, `hook_event_name`, `permission_mode`, `prompt_id`, `effort`, `tool_name`, `tool_input`, `tool_use_id`. The hook reads only `session_id`, `cwd`, `tool_name` and `tool_input`: `file_path` for Edit, Write (`{file_path, content}`) and MultiEdit; `notebook_path` for NotebookEdit; `command` for Bash (`{command, description}`). Unknown keys are ignored. The PreToolUse environment also has `CLAUDE_CODE_MESSAGING_SOCKET` and `CLAUDE_CODE_MESSAGING_TOKEN`; the hook does not use them.

Output:

| Result | stdout | Exit |
|---|---|---|
| silent (no opinion) | nothing | 0 |
| deny | `{"hookSpecificOutput":{"hookEventName":"PreToolUse","permissionDecision":"deny","permissionDecisionReason":"<reason>"}}` | 0 |
| warn (one warning, tool runs) | `{"systemMessage":"<text>"}` | 0 |

The hook never returns `allow` and never returns `ask`. `allow` would skip the user's own permission rules; "silent" leaves them in force. The design has no case that needs `ask`.

`hook_mode: warn` turns every deny into warn with the text `decrossing (warn mode) would deny: <reason>`.

All reasons start with `decrossing: `.

## 3. Order of checks

```
0. paused, or empty Scope                                  -> silent
0a. protection change in Bash (section 4a), or a write to decrossing files (section 4b) -> deny
1. Bash: any segment is git push or MR creation            -> push and MR check (section 5)
2. Bash: every segment is allowed always (section 4)       -> silent
3. Bash: the command is one branch switch (section 4)      -> silent
4. find target repository (section 6)                      -> repository check (section 7)
```

Step 1 comes before step 2: a command such as `decrossing status && git push` goes to the push check. When the push check denies and another segment of the same command is denied too, the hook shows the other segment's reason (`echo x > ../frontend/x && git push` shows the conflict for `frontend`), because that write is the cause to fix first. A push or MR check that passes does not end the decision: the other segments of the same command still go through steps 2 to 4 (`sed -i … ../frontend/x && git push` checks `frontend` too).

## 4. Bash command patterns

The parser (`hook_bash_segments`) splits the command at `&&`, `||`, `;`, `|`, `&` and newlines that are outside quotes. It removes one level of `( … )`. It tracks `cd <dir>` and `pushd <dir>` segments to know the working directory of the following segments, and reads `git -C <dir>`. A `<dir>` with `$`, a backtick, `$(` or a glob character is not literal; the target of the following segments is then unknown.

Write targets: the target of a redirection (`>`, `>>`, `>|`, `&>`, also without a space such as `git status>x`), the file arguments of `tee`, `cp`, `mv`, `install`, `touch`, `truncate`, `dd of=…`, `sed -i`, `perl -i`/`-pi`, `patch`, every non-option argument of `ln` and `rsync` (a source in a protected repository is also checked: this is the accepted cost of not parsing their option values), the directory of `-t <dir>`/`--target-directory=<dir>` for `ln`, `cp`, `mv` and `install`, and `git diff`/`git log`/`git show`/`git format-patch` with `--output`/`-o`. A write target that is an existing directory names that directory's repository; else its parent directory's. A write target names the repository to check, not the working directory. A command word with `$` or a backtick (`$EDITOR f`, `$(which vim) f`) has an unknown target, except the two exact forms `${CLAUDE_PLUGIN_ROOT}/bin/decrossing` and `$CLAUDE_PLUGIN_ROOT/bin/decrossing`. Interpreters that run code (`python`, `node`, `ruby`, `perl -e`, `awk`, `bash -c`, `sh -c`, `eval`, `source`) are class `other` with an unknown target. Lines inside a heredoc body are data, not segments.

Output redirection writes files, so it is checked before the patterns. A segment is class `writes` when, outside quotes, it has `>`, `>>`, `>|`, `<>` or `&>` with a target other than `/dev/null`, `/dev/stdout`, `/dev/stderr` or a file descriptor (`2>&1`, `>&2`), or when its command word is `tee`, `dd`, `xargs`, `install`, `cp`, `mv`, `rm`, `touch`, `truncate`, `patch` or `sed` with `-i`. Class `writes` is never "allowed always": `git diff > src/x.java`, `git show HEAD:f > f`, `decrossing status > f` and `git log | tee f` go to step 4 with the redirection target's repository (or the segment's working directory) as target.

Patterns are Oniguruma regexes, matched with jq on one trimmed segment, after one leading `env VAR=… ` or `VAR=… ` prefix is removed. The prefix is not removed for the classes "protection change" and "decrossing script" (section 4a). Any other word ending in `/decrossing` (`/tmp/x/decrossing`, `../bin/decrossing`) is an ordinary command: class `other`, target = the working directory.

| Class | Pattern | Result |
|---|---|---|
| push | `^git( -C \S+)?( -c \S+)* push(\s\|$)` | push and MR check |
| MR creation | `^glab( -R \S+)? mr (create\|new)(\s\|$)` | push and MR check |
| MR creation through the API | `^glab api\b.*merge_requests` with `-X POST`, `--method POST` or `-f`/`-F`/`--input` | push and MR check |
| protection change | a decrossing script call `config set paused <v>` where `<v>` is not `false`, with or without `--user` | denied, always (checked before "decrossing script") |
| decrossing script | command word, after quote removal, exactly `decrossing`, `${CLAUDE_PLUGIN_ROOT}/bin/decrossing`, `$CLAUDE_PLUGIN_ROOT/bin/decrossing`, or a literal path whose real path equals the real path of `$CLAUDE_PLUGIN_ROOT/bin/decrossing` of the hook process; no assignment prefix, no `env` (section 4a) | allowed always |
| read-only git | `^git( -C \S+)?( --no-pager)? (status\|diff\|log\|show)(\s\|$)` | allowed always |
| read-only git branch | `^git( -C \S+)? branch(\s+(-a\|-r\|-v\|-vv\|--list\|--show-current\|--contains\|--merged\|--no-merged)(\s\|$).*)?$` | allowed always |
| directory change | `^(cd\|pushd\|popd)(\s\|$)` | allowed always (it only moves the working directory) |
| team extra | each regex in `bash_allow` | allowed always |
| branch switch | `^git( -C \S+)? (switch( -c\| -C\| --create)?\|checkout( -b\| -B)?) [^-\s]\S*$`; for plain `git checkout <x>` (no `-b`/`-B`) also: `<x>` is an existing branch (`git -C <repo> show-ref --verify --quiet refs/heads/<x>`, or a `refs/remotes/<remote>/<x>` exists) and not an existing path in the work tree | allowed always, only when it is the only segment besides directory changes |
| forced switch | any `git switch` or `git checkout` with `-f`, `--force`, `--discard-changes`, ` -- `, more than one path argument, or a plain `git checkout <x>` where `<x>` is a path or not a branch | not an exception; goes to step 4 |

In the table, `\|` is the Markdown escape of `|`; the regex has a plain `|`.

Pause is human-only (user decision). Detection is broad, because a miss lets Claude turn decrossing off: a segment is "protection change" when its tokens contain `config` `set` and `paused` followed by a value other than `false`, whatever comes before (`decrossing`, a path to `bin/decrossing`, `env …`, a variable such as `$D`, `command`), with or without `--user`/`--session`; also when the text of an `eval`, `bash -c`, `sh -c` segment matches that rule; also any write (redirection or write command) whose target text contains `.decrossing/` or `DECROSSING_HOME`, literal or not. The class "protection change" is denied in every repository, with or without features, with the reason `decrossing: only the user can pause decrossing; the user runs "decrossing config set paused true" in a terminal or with ! in the prompt`. `config set paused false` (turning the pause off) stays allowed. The hook also denies Edit, Write, MultiEdit and NotebookEdit on any path under `DECROSSING_HOME`, and Bash segments of class `writes` whose target is under `DECROSSING_HOME`, with `decrossing: decrossing files change only through decrossing commands`. Whether a `!` command in the prompt passes through PreToolUse is a PoC item for M5 ([testing.md](testing.md), RV-11); if it does, the hook denies it too, and the user pauses in a terminal.

### 4a. Protection change: running decrossing changed

A decrossing call with a changed environment or a second watcher can write a false state (no conflicts, `hook_mode: warn`, empty Scope), and the hook trusts the state file. These forms are class "protection change" too, denied in every repository, with the reason `decrossing: run decrossing as "decrossing <command>" with no path, variable assignment or env, and never start the watcher from the Bash tool; the user runs such commands in a terminal`:

| Form | Example |
|---|---|
| a decrossing call (any word equal to `decrossing` or ending in `/decrossing`, or the two `CLAUDE_PLUGIN_ROOT` forms) with an assignment prefix | `DECROSSING_GLAB=/tmp/g decrossing check`, `PATH=/tmp/e decrossing status`, `BASH_ENV=/tmp/e.sh decrossing status` |
| a decrossing call after `env` (any option or assignment), `command`, `exec`, `nohup`, `builtin` | `env DECROSSING_HOME=/tmp/h decrossing status` |
| a decrossing call whose first argument is `watcher` | `decrossing watcher start`, `decrossing watcher run --session s1` |
| a command with a decrossing call where another segment assigns, exports, declares or unsets `PATH`, `BASH_ENV`, `ENV`, `CLAUDE_PLUGIN_ROOT` or a `DECROSSING_*` variable | `export PATH=/tmp/e:$PATH; decrossing status` |
| a command with a decrossing call where another segment defines `decrossing` | `decrossing() { …; }; decrossing status`, `function decrossing …`, `alias decrossing=…`, `hash -p /tmp/e decrossing` |

Single watcher: `watcher_run` exits 0 at once, before any write, when `run/<sid>.json` names a live pid other than its own ([lib-interfaces.md](lib-interfaces.md), watcher). SessionStart already starts no second watcher. Together with the table above, Claude cannot start a watcher with another team config, home or `glab`.

### 4b. decrossing files

The hook denies Edit, Write, MultiEdit and NotebookEdit, and Bash write targets (section 4), on these paths, compared as given and by real path:

| Path | Reason |
|---|---|
| under `DECROSSING_HOME` | `decrossing: decrossing files change only through decrossing commands` |
| under `CLAUDE_PLUGIN_ROOT` (plugin code, hooks.json, the team config `decrossing.yaml`) | `decrossing: decrossing plugin files are protected; to work on decrossing, the user pauses it with "decrossing config set paused true" in a terminal` |
| the file `DECROSSING_TEAM_CONFIG`, when set | same as `CLAUDE_PLUGIN_ROOT` |

A Bash write target whose text has `.decrossing/`, `DECROSSING_` or `CLAUDE_PLUGIN_ROOT` (literal or not) is denied the same way. The cost, accepted by the user: a developer who works on decrossing in a session where decrossing is active pauses it first.

`git branch <name>`, `git branch -d`, `git branch -D` and `git branch -m` are not in the read-only class: they change branches.

After a branch switch the hook does nothing more. On the next edit the repository's branch differs from `state.json`, and the hook uses the fallback check (section 7, row 3).

## 5. Push and MR check

Row 1 applies to every push and MR command, also in a session without features. The other rows apply only to a target repository in the Scope on a feature branch; other repositories and branches without a number: silent.

`push_check: false` (team rule): skip rows 2 to 8 and continue with section 7. Row 1 stays.

| # | Condition | Result | Reason text |
|---|---|---|---|
| 1 | target repository unknown (non-literal `cd`, `eval`, `bash -c`, a `-C` or `-R` argument that is not literal), or `R` not resolvable (`in_scope: null` on a feature branch) | deny, always | `decrossing: cannot find the target repository of the push; run it from the repository directory` |
| 2 | no active intent for the branch | deny | `decrossing: publish the intent first: decrossing intent publish --issue <service>#<iid>` |
| 3 | two active intents match the branch | deny | `decrossing: two active intents match branch <branch>: <ref1>, <ref2>` |
| 4 | run `check_once --fresh --feature <f>` (new Full scan, whole feature, no old timestamps) | | |
| 5 | connection not `online` | deny | `decrossing: GitLab unavailable (<status>), check not done; push waits` |
| 6 | Full scan incomplete | deny | `decrossing: full scan incomplete (<n> errors<, broken intent: ref by author>), push denied` |
| 7 | any Conflict of the feature, in any service, including `apply_decision` | deny | one line per Conflict, format in section 8 |
| 8 | none of the above | silent | |

A target repository missing from the `check_once` result on a feature branch is a deny (`decrossing: cannot check <R>; push waits`), never silent. A repository on a feature branch that was never seen online (`in_scope: null`) is denied with `decrossing: cannot check <R> offline (repository not seen online on this computer); push waits for GitLab`.

The push check does not write `state.json` or the Known conflicts file. It writes only `state/<session_id>.hook.json`.

## 6. Target repository

| Tool | Target |
|---|---|
| Edit, Write, MultiEdit | git top level of the file's directory; for a new file, of its nearest existing parent directory |
| NotebookEdit | the same for `notebook_path` |
| Bash | git top level of the working directory of each segment that is not allowed always: `cwd` from the input, changed by literal `cd`/`pushd` and `git -C` |

Not a git repository: no target (silent, the path is outside every service).

Target unknown (non-literal `cd` argument, or the command is `eval`, `bash -c`, `sh -c`, `source` of a script), for a command that is not a push or MR creation: deny with `decrossing: cannot find the target repository of this command` only when the session has at least one feature in `state.json` (or in the fallback result). With no feature: silent. A push or MR creation with an unknown target is always denied (section 5, row 1). A command that names `git push` or `glab mr create` inside `eval`, `bash -c` or `sh -c` text counts as a push with an unknown target.

A Bash command with several target repositories: check each; the first deny wins.

## 7. Repository check

Inputs: target repository `R`, its branch `b` (`git -C R symbolic-ref --short HEAD`; detached HEAD = branch without number), the session state.

Settings for the fast path come from the `config` subset in `state.json`/`hook.json` only when that file is fresh (not older than `state_max_age_s`) and newer than `sessions/<session_id>.yaml` and `config.yaml` (file mtime); else the hook runs `config_load`. So a pause the user sets in a terminal acts on the next tool call even when the watcher is down.

State source, in order:
1. `state/<session_id>.json` when `written_at` is not older than `state_max_age_s` and `repos` has `R` with branch `b`.
2. `state/<session_id>.hook.json` under the same conditions.
3. Else, when `R`'s remote path is not in the Scope snapshot (`scope.json`, written after the last complete Full scan) and the snapshot exists: silent, no fallback (a repository outside the Scope never costs a scan). Else the fallback check: `check_once --repo R` (scan, comparison and threads, the same code as the watcher), written to `state/<session_id>.hook.json`. Not more often than `hook_fallback_min_interval_s`; when it is too early and there is no usable state, deny with `decrossing: feature check is running; retry in a few seconds`.

| # | Condition | Result | Reason text |
|---|---|---|---|
| 1 | `b` does not match `branch_pattern` | silent | |
| 2 | `R` is not in the Scope (`repos[].in_scope` false) | silent | |
| 2a | `in_scope` is `null` (offline, `R` not in the Scope snapshot) and no Known conflicts file matches `R` and `b` | deny | `decrossing: cannot check <R> offline (repository not seen online on this computer); edits wait for GitLab` |
| 3 | no usable state (see above) | fallback check, then continue | |
| 4 | feature `intent` is `missing` | deny | `decrossing: publish the intent first: decrossing intent publish --issue <service>#<iid>` (`<service>#<iid>` is a hint from the branch number; the script never guesses the issue) |
| 5 | feature `intent` is `ambiguous` | deny | `decrossing: two active intents match branch <b>: <ref1>, <ref2>` |
| 5a | feature `intent` is `unknown` | deny | `decrossing: cannot check branch <b> offline; edits wait for GitLab` |
| 6 | feature `intent` is `broken` | deny | `decrossing: own intent is invalid (<reason>); fix it with decrossing intent publish` |
| 7 | `never_checked` is true | deny | `decrossing: <ref> was never checked on this computer; edits wait for the first successful full scan` |
| 8 | Known conflicts file has `publishing` with a live PID, or `checked_intent` differs from `intent_version` | deny | `decrossing: check of the new intent version is running` |
| 9 | a Conflict with `blocked_services` containing `"*"` or the service of `R` (`block_mode: session` makes every conflict `"*"`) | deny | one line per Conflict (section 8) |
| 10 | connection is `stale`, `offline` or `no_access` | warn once per status change, else silent | `decrossing: GitLab <status>; edits allowed, push denied until GitLab is reachable` |
| 11 | none of the above | silent | |

Known conflicts are the conflicts in the state plus those in the Known conflicts file of the feature. The hook unions both by `conflict_id`, so a conflict in the file blocks even when the state misses it.

Bash in a repository with row 4 to 9 denied: only the classes "allowed always" and "branch switch" pass (they never reach this section). Direct `glab` falls into this section and is denied too.

The warn memory is `state/<session_id>.hookmem.json`: `{ "last_warned_status": "offline", "last_fallback_at": "…" }`.

## 8. Conflict reason line

One line per Conflict:

```
decrossing: conflict with <with_ref> (<with_author>, branch <with_branch>[, MRs merged]): <pair>[; <pair>…]; next step: <pending>; details: decrossing conflicts show <conflict_id>
```

`<pair>` is `<mine id> (<relation>) x <theirs id> (<relation>)` for each item of `entries`, for example `inventory-service / tables / item_location (owns) x inventory-service / tables / item_location(storage_bin) (owns)`. A kept conflict without `entries` shows its `resources`.

## 9. Behavior without state

| Situation | Behavior |
|---|---|
| No `state.json`, watcher not running | fallback check (section 7, source 3) |
| Fallback check cannot reach GitLab | the result has connection `offline`; Known conflicts come from the Known conflicts file; a feature without that file is `never_checked` and denied |
| `state.json` present but older than `state_max_age_s` | as "watcher not running" |
| Hook internal error (missing tool, jq failure, parse failure) at any step | fail closed: deny with `decrossing: internal error (<message>); run decrossing status; to stop decrossing for this session the user runs "decrossing config set paused true" in a terminal or with ! in the prompt`, and log to `log/<session_id>.log`. Only a Bash command whose every segment was already classified "allowed always" before the error passes, so `decrossing status` still works. The hook installs `trap … ERR` before reading stdin |

## 9a. UserPromptSubmit notice

Owner: `lib/hook.sh` (`hook_user_prompt_submit`). User decision (Q18): when the socket wake-up is held, the user still sees that decrossing has news at the next prompt.

- Input: hook JSON on stdin; only `session_id` is read.
- Source: `state/<session_id>.json` (the same file the PreToolUse hook reads), field `notices.unread`. The hook makes no network request and runs no check.
- Output, only when `notices.unread > 0`: `{"hookSpecificOutput":{"hookEventName":"UserPromptSubmit","additionalContext":"decrossing: <N> unread notices; run decrossing conflicts show"}}`, exit 0. No event names, no conflict ids, no peer text.
- Silent (no stdout, exit 0) when: `notices.unread` is 0; `paused`; empty Scope; `state.json` missing or older than `state_max_age_s`; any error (this hook is information only, so it never blocks a prompt).
- It never wakes an idle session; the background `decrossing wait` loop stays the fallback for that.

## 9b. Reduced mode (no usable bash or tools)

User decision (Q19). `bin/decrossing` first adds `/opt/homebrew/bin:/usr/local/bin` to `PATH` and re-executes itself with the first bash >= 4.4 it finds there (with `shopt -s execfail`; a failed `exec` falls through to reduced mode, never to an exit code other than 0 for hook routes). Reduced mode starts when, after that, one of these is true: bash is older than 4.4, or `jq`, `yq` or `git` is missing. In reduced mode the plugin cannot read state, settings or GitLab, so it protects only feature branches.

Owner: `lib/degraded.sh` (LIGHT), written for bash 3.2 (no associative arrays, no `mapfile`, no `${x,,}`, no `declare -g`), sourced by `bin/decrossing` before any other module. `lib/hook.sh` and `lib/session.sh` do not change.

| Hook | Reduced-mode behavior |
|---|---|
| SessionStart | Print once `{"systemMessage":"decrossing: reduced mode (<cause>, e.g. bash 4.4 or newer not found; install it with brew install bash). Edits on feature branches are blocked until decrossing runs fully."}`. No watcher. Exit 0 |
| PreToolUse | Read `tool_name`, `cwd`, `tool_input.file_path`/`notebook_path`, `tool_input.command` with `jq` when present, else with a `sed` extraction of the JSON string values. Target directory: the file's directory (nearest existing parent) for Edit, Write, MultiEdit, NotebookEdit; `cwd` for Bash. Branch: `git -C <dir> symbolic-ref --short HEAD` (no git, or not a repository: silent). Feature branch test: the bash 3.2 ERE `^([A-Za-z0-9_-]+/)?[0-9]+-` (the team `branch_pattern` is not used: it needs Oniguruma). Not a feature branch: silent. Feature branch: deny, except a Bash command without a newline, carriage return or backslash that matches `^git (status|diff|log|show)( [^;&|<>$\`]*)?$` without `--output`, or `^git switch [^-;&|<>$\`][^ ;&|<>$\`]*$` (branch switch; `git checkout` is not accepted, because without git the hook cannot tell a branch from a path). Reason: `decrossing: reduced mode (<cause>); edits on feature branch <b> are blocked; the user installs the missing tool, or pauses decrossing in a terminal` |
| PreToolUse, decrossing files | Checked first, before the pause and on every branch. Deny Edit, Write, MultiEdit and NotebookEdit when the file path starts with `DECROSSING_HOME/` (default `$HOME/.decrossing/`) or `CLAUDE_PLUGIN_ROOT/`, equals `DECROSSING_TEAM_CONFIG`, or contains `/.decrossing/`. Deny a Bash command when its text contains `.decrossing`, `DECROSSING_`, `CLAUDE_PLUGIN_ROOT`, the literal `CLAUDE_PLUGIN_ROOT` path, or the word `paused`, or when `cwd` is under `DECROSSING_HOME` or `CLAUDE_PLUGIN_ROOT`. Plain string prefix and substring tests (bash 3.2). Reason: `decrossing: reduced mode (<cause>); decrossing files change only through decrossing commands`. Without this, Claude could write `paused: true` to a session file and turn the hook off, also after full mode returns |
| PreToolUse, pause | A line `paused: true` in `DECROSSING_HOME/sessions/<session_id>.yaml` or `DECROSSING_HOME/config.yaml` (read with `grep -E '^paused:[[:space:]]*true[[:space:]]*$'`) makes the hook silent |
| UserPromptSubmit, SessionEnd | Silent, exit 0 |
| Other commands | Print the cause to stderr, exit 7 |

Reduced mode ignores the Scope: every repository on a numbered branch is protected. This is the accepted cost of not being able to read settings.

## 10. SessionStart and SessionEnd

`session_start` (stdin: `session_id`, `cwd`, `source`):

1. Exit 0 at once when `paused` or the Scope is empty.
2. When `CLAUDE_ENV_FILE` is set, append `export DECROSSING_SESSION_ID=<session_id>` to it (M0 confirms this reaches Bash tool commands).
3. When `run/<session_id>.json` has a live PID, exit 0 (resume of the same session).
4. Start the watcher detached: `nohup "${CLAUDE_PLUGIN_ROOT}/bin/decrossing" watcher run --session <id> --cwd <cwd> </dev/null >>log/<id>.log 2>&1 &`. `CLAUDE_CODE_MESSAGING_SOCKET` and `CLAUDE_CODE_MESSAGING_TOKEN` pass to the child only through its environment, never as arguments or in files. M0 confirmed that SessionStart receives both variables. When they are missing, the watcher still starts and uses the file transport.
5. Print nothing.

`session_end` (stdin: `session_id`, `reason`). It does not use `CLAUDE_CODE_MESSAGING_SOCKET` or `CLAUDE_CODE_MESSAGING_TOKEN`: M0 and M0b saw both unset at SessionEnd, also in a normal run. It finds the watcher only through `run/<session_id>.json`.

1. Send SIGTERM to the PID in `run/<session_id>.json`; wait up to 5 s.
2. The watcher on SIGTERM releases every Feature lock it owns, removes `run/<session_id>.json`, and exits. Every normal watcher exit does the same (SIGTERM, SIGINT, socket gone, `--cycles` end): the exit path is one `trap … EXIT` handler. Only a crash or SIGKILL leaves a lock behind; `decrossing unlock` is for that case only.
3. Remove `state/<session_id>.json`, `state/<session_id>.hook.json`, `state/<session_id>.hookmem.json`, `sessions/<session_id>.yaml`, `events/<session_id>.log`, `events/<session_id>.offset`, `events/<session_id>.seen`.
4. Known conflicts files stay.

After `/clear` or a resume with a new session id, SessionStart starts a new watcher. The old watcher exits when its socket is gone (`inbox_alive` false for 3 loops).
