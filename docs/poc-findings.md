# PoC findings (M0)

Measured on 2026-11-29 with Claude Code 2.1.331 (Desktop) on macOS and gitlab.com. `$SANDBOX_GROUP` is the sandbox group; `$P` is its URL-encoded project path (`.../other-group/landing`). One GitLab account, role Owner.

| # | Question | Answer |
|---|---|---|
| 1 | Hooks get `CLAUDE_CODE_MESSAGING_*` | **Yes** on `SessionStart`, `UserPromptSubmit`, `PreToolUse`, `PostToolUse`; **no** on `SessionEnd` (confirmed in a normal run, see M0b) |
| 2 | Inbox socket | Delivery works to an idle and a busy headless session; `hold` blocks it (see M0b). `/clear` and Desktop still need a human |
| 3 | `ExitPlanMode` hook | Not testable headless: the tool is absent in `-p` and stream-json; needs a human (see M0b) |
| 4 | Note bumps issue `updated_at` | **Yes, but throttled**: only when the issue was last updated more than about one minute ago |
| 5 | Resolve changes note `updated_at` | **Yes**, for every note in the thread. The issue `updated_at` does not change |
| 6 | Maintainer edits or deletes another user's note | Not verifiable with one account; needs stage 2 |

## Sandbox (part A)

Created in the sandbox group, default branch `develop` everywhere:

| Project | Content |
|---|---|
| `user-service` | Spring Boot 3 / Java 21 / Flyway: table `users`, `GET /api/v1/users/{id}`. Issues #1 (roles endpoint), #2 (item history) |
| `inventory-service` | Spring Boot 3 / Java 21 / Flyway: `item`, `item_location`, `GET /api/v1/items/{id}/locations`, `ItemMovedEvent` through `EventPublisher` with a logging stub. Issues #1 (storage bin), #2 (rack), #3 (event actor) |
| `frontend` | Vue 3 / Vite / Vue Router: routes `/users/:id`, `/items/:id`, one API client per service. Issues #1 (roles card), #2 (location author), #3 (bulk roles) |
| `umbrella` | Three projects as submodules on `develop` |
| `other-group/landing` (subgroup) | README only. Issue #1. Stands in for `sandbox-landing` in the "feature in a project of another group" case |

Issue numbers match `test-task.md` (`user-service#1`, `frontend#3`, ...). Issue texts are the blockquotes from `test-task.md`; they do not mention decrossing. No intents or negotiation notes exist yet.

The projects are built from source by hand only: no Maven or Node was run (Maven is not installed on this machine), so "builds" is not verified.

## 1. `CLAUDE_CODE_MESSAGING_SOCKET` and `CLAUDE_CODE_MESSAGING_TOKEN` in hooks

Throwaway hook in a temp dir, loaded with `--settings`; the child process starts with both variables removed from the parent environment, so any value is set by Claude Code itself:

```bash
env -u CLAUDE_CODE_MESSAGING_SOCKET -u CLAUDE_CODE_MESSAGING_TOKEN \
  claude -p "run bash: echo hi" --settings settings.json --allowedTools Bash
```

The hook logs only presence and length (never the token value). Result:

```
== SessionStart      SOCKET set len=24  TOKEN set len=32  socket=/tmp/cc-socks/32117.sock
== UserPromptSubmit  SOCKET set len=24  TOKEN set len=32  socket=/tmp/cc-socks/32117.sock
== SessionEnd        SOCKET UNSET       TOKEN UNSET
```

The parent session socket was `/tmp/cc-socks/28938.sock`, the child's own was `32117.sock`: the values belong to the child session. A second run gave the same result (`32412.sock`).

Consequences:
- The watcher started from `SessionStart` can read the socket path and token. This is the base of the scheme.
- Caveat: `SessionEnd` saw no variables. Both runs ended on an authentication failure (see below), so a normal session end must be re-checked. Until then the watcher must store socket and token in its own state at start and not read them at `SessionEnd`.
- `PreToolUse` was not observed (no model call possible, see below).

Limit of the CLI route: a nested `claude -p` started from inside a Desktop session is **not logged in** (`claude auth status` → `loggedIn: false`; `-p` prints "OAuth session expired and could not be refreshed"). Hooks that fire before the first model call run; everything that needs a model turn (tool calls, plan mode, message delivery) does not. Experiments that need a model run in the user's own Desktop or terminal session.

Also: the auto-mode classifier denied `--permission-mode bypassPermissions` for a nested run and denied sending a message into this session's own socket. Both were left as they are.

## 2. Inbox socket

Not tested live. Facts taken from the Claude Code 2.1.331 binary (`strings`), to be confirmed in Desktop:

- Socket path: `/tmp/cc-socks/<pid>.sock`, mode `srw-------`, owner-only. Stale sockets of dead sessions stay in the directory (10 files seen, oldest from 2026-11-10).
- Wire format: newline-delimited JSON. The first line must authenticate; then message lines follow. The binary's own help text gives:

  ```bash
  { echo '{"type":"auth","token":"'"$CLAUDE_CODE_MESSAGING_TOKEN"'"}'
    echo '{"type":"user","message":{"role":"user","content":"hello"}}'
  } | socat - UNIX-CONNECT:<socket>
  ```

  A blank or unparseable line before authentication closes the connection.
- `crossSessionInbound` takes `accept`, `hold` or `refuse`. `hold` parks the message and shows it for review. Messages are also held when the sender's permission-mode class differs from the receiver's, or when the sender gives no mode while the receiver bypasses prompts. A repository or managed `hold` cannot be loosened by the user (`accept` is overridden); an unknown value counts as `hold`.
- A peer message for a session that sets `hold` is shown in the transcript or the terminal approval, and is not delivered to the model.

Needs a human (Desktop and CLI, one run each):
1. Idle session: send the line pair above; does the session start a turn?
2. Busy session (mid-turn): is the message queued to the next turn or injected into the running one?
3. Value `accept` through `--settings`; value `hold` in the repo; sender and receiver in different permission modes.
4. Child process of the hook (watcher started with `nohup`/`setsid`) connecting with the inherited token.
5. After `/clear`: does the session keep its socket and token, or get new ones?

Without answers 1 to 3 the fallback in the design (hook-time notices) stays mandatory.

## 3. `ExitPlanMode` hook

Not tested live (needs a model turn). From the binary: the tool's input schema is `{plan: string}`; the hook-facing input is normalized by Claude Code to carry `plan` ("injected by normalizeToolInput from disk") and `planFilePath` ("injected by normalizeToolInput"). A newer schema variant makes `plan` optional "when plan mode's reminder has you keep the plan in a Claude Doc", so `plan` can be missing and `planFilePath` should be read first. Whether `PreToolUse`/`PostToolUse` with matcher `ExitPlanMode` fire (upstream issue anthropics/claude-code#21282 says no) must be checked by a human:

```json
{"hooks":{"PreToolUse":[{"matcher":"ExitPlanMode","hooks":[{"type":"command","command":"cat >> /tmp/exitplan.json"}]}]}}
```

Run with `claude --settings <file>`, enter plan mode, finish a plan, and inspect `/tmp/exitplan.json`.

## 4. Issue `updated_at` after a new or edited note

Issue `landing#1`, one account. `ua()` reads `GET projects/$P/issues/1` → `.updated_at`.

```bash
glab api -X POST projects/$P/issues/1/notes -f body=...
glab api -X PUT  projects/$P/issues/1/notes/$id -f body=...
```

| Action | Time since the issue's last `updated_at` | Issue `updated_at` changed |
|---|---|---|
| new note (first) | ~80 s | yes, +20 ms |
| new note, edit, 5 more rounds | ~8 s between steps | no (all 11 steps) |
| new note | ~26 s | no |
| new note | 60.0 s | no |
| new note | ~108 s | yes |
| new note | ~63 s | yes |
| new note | ~73 s, ~68 s, ~132 s | yes (3 of 3) |
| edit of a note | ~78 s | yes, +22 ms |

Reading: new and edited notes both bump the issue's `updated_at` (by about 20 ms after the note), **but only when the issue's value is older than roughly one minute**. Inside that window the bump is skipped. `user_notes_count` still rises on every new note.

Consequences for the scan:
- `updated_after=<cursor>` finds an issue after its first note, but a second note in the next minute does not move `updated_at`. A scan that reads notes once at the first bump can miss that second note.
- Keep re-reading the notes of an issue for at least ~2 minutes after each observed bump (or compare `user_notes_count`). A short fast poll on the pair threads that are open stays correct.
- Edits inside the window are invisible through the issue; per-thread polling must read notes.

## 5. Resolving a discussion

Thread created with `POST projects/$P/issues/1/discussions`, a reply added, then:

```bash
glab api -X PUT "projects/$P/issues/1/discussions/$did?resolved=true"
```

- Issue discussions are resolvable here (`resolvable: true`).
- Resolve **changed `updated_at` of every note in the thread**: both notes went from their own creation times (`00:05:07`, `00:05:09`) to the same `00:05:15.122Z`.
- The issue's `updated_at` did **not** change (`00:05:07.875Z` before and after).
- A later body edit of the reply moved that note's `updated_at` to `00:05:25.447Z`.

Consequence: REST `updated_at` of a note is not an "edited" marker. Use GraphQL `lastEditedAt` (seconds precision) instead. It showed `2026-11-29T00:05:25Z` on the edited reply:

```bash
glab api graphql -f query='{ note(id:"gid://gitlab/Note/<id>"){ lastEditedAt createdAt updatedAt } }'
```

REST note fields have no `last_edited_at`. The intent-edit check should hash the body, or use `lastEditedAt`, not `updated_at`. Because resolve does not bump the issue, resolving alone is not visible to an `updated_after` scan; use `resolved` and `resolved_at` from a thread read.

## 6. Maintainer and another user's note

One account (Owner), so the cross-user case is **not verified**.

Verified:
- The author deletes an own note: `DELETE .../notes/$id` → `204`, then `404` on read.
- The author edits an own note: `PUT` works (used in §4).
- GraphQL exposes the permission for the viewer: `note(id:...){ userPermissions{ adminNote resolveNote } }` returned `adminNote: true` for the Owner on own notes.

Needs stage 2 (second account with role Maintainer, a note written by a third account or the first one):
1. As Maintainer: `PUT` and `DELETE` on the other account's note; expected status and whether the note shows as edited.
2. Same query of `userPermissions{ adminNote }` on that note.
3. As Developer, the same calls, for the contrast.

The emergency procedure of the design stays unconfirmed until this is done.

## Open items

- Re-check the hook environment on `SessionEnd` in a normal, logged-in session (§1).
- Human runs for §2 and §3 in Desktop and CLI.
- Stage 2 for §6.
- The throttle in §4 was measured on one project and one account. Repeat it under load before relying on a 2-minute margin.

## M0b: live checks with model turns

`claude` was logged in. Nested runs used `env -u ANTHROPIC_BASE_URL -u ANTHROPIC_AUTH_TOKEN -u CLAUDE_CODE_MESSAGING_SOCKET -u CLAUDE_CODE_MESSAGING_TOKEN claude -p ... --model haiku --settings <temp file>`, in temp directories.

### Hook environment and stdin (items 1 and 2)

A run with `Write` and `Bash` tool calls, hooks on `SessionStart`, `PreToolUse`, `PostToolUse`, `SessionEnd`:

| Event | `CLAUDE_CODE_MESSAGING_SOCKET` / `_TOKEN` | Top-level stdin keys |
|---|---|---|
| `SessionStart` | set (24 / 32 chars) | `session_id, transcript_path, cwd, scratchpad_dir, hook_event_name, source` |
| `PreToolUse` | set | `session_id, transcript_path, cwd, scratchpad_dir, hook_event_name, permission_mode, prompt_id, effort, tool_name, tool_input, tool_use_id` |
| `PostToolUse` | set | same as `PreToolUse` plus `tool_response, duration_ms` |
| `SessionEnd` | **UNSET** (also in a normal run that ended cleanly) | `session_id, transcript_path, cwd, scratchpad_dir, hook_event_name, prompt_id, reason` |

`tool_input` as seen: `Write` → `{file_path, content}`; `Bash` → `{command, description}`. `Edit` was not run (its fields are the documented `file_path, old_string, new_string`). Paths are absolute. `permission_mode` was `auto`.

Consequence: the watcher must save the socket path and token at `SessionStart` (or on first `PreToolUse`) and must not read them at `SessionEnd`. `SessionEnd` has `reason`.

### `ExitPlanMode` (item 3)

Not verified. With `--permission-mode plan`, both `-p` and `--input-format stream-json`, the model reports that `ExitPlanMode` is not in its tool list; the stream-json `init` event lists no tool with "Plan" in the name. Plan mode did run the hooks for `Write` (the plan file is written under the user's default plans directory, and `PreToolUse`/`PostToolUse` fired for it). So a hook on the plan file write is a possible substitute for `ExitPlanMode`. The real `ExitPlanMode` check needs an interactive CLI or Desktop session with the recipe in section 3.

### Inbox socket delivery (item 4)

Test sessions were started by this worker; token and socket path were written by a `SessionStart` hook to a temp file. Message written with Python (`AF_UNIX`), format from section 2. The auto-mode classifier did not block writing to these test sockets (it had blocked writing into the live session that runs this worker).

| Case | Result |
|---|---|
| (a) Busy: session waiting on a background `sleep 45` after its first turn, message sent after 12 s | Delivered. The model saw it as "a message from another session" and handled it as a new request. The session ran a second turn |
| (b) Idle: `stream-json` session held open on a fifo, first turn finished, message sent 15 s later | Delivered. A new turn started and the model answered it |
| (c) Receiver with `"crossSessionInbound":"hold"` in `--settings`, idle | **Not delivered**: no model turn, text absent from the stream |
| Reply on the socket | None: the socket gives no acknowledgement (2 s read timed out in all runs) |

Stream events caused by a peer message carry `origin: {"kind":"peer","from":"unknown","verifiedPeerPid":<pid>}`. `verifiedPeerPid` is the pid of the connecting process, so the sender is identified by process, not by name. `from` was `unknown` for a raw client.

The model treats a peer message as untrusted input: in (a) it declined to follow an instruction that contradicted its own task. The message text for a wake-up should be a neutral notice that points to the issue, not a command.

Not tested (need a human):
- Desktop session as receiver.
- Mid-turn delivery during a single long model turn (the busy test was the wait for a background task).
- A message after `/clear` (socket and token may change).
- A connection from a hook's child process (`nohup`): same token, same user, so expected to work; the peer pid check was not exercised for a detached child.
- Default `crossSessionInbound` value of an interactive session without a setting: here headless sessions accepted.
- The permission-mode parity hold between sender and receiver.

## M1: real `glab api` error text

Measured with `glab` against the real GitLab host (a bad token, an unknown project, an unresolvable host):

| Case | Stdout | Stderr | Class in `gitlab.sh` |
|---|---|---|---|
| 401 (bad token) | `{"message":"401 Unauthorized"}` | `glab: 401 Unauthorized (HTTP 401)` | 11 |
| 404 (unknown project) | `{"message":"404 Project Not Found"}` | `glab: 404 Project Not Found (HTTP 404)` | 12 |
| Host does not resolve | empty | a boxed `ERROR` block with `Get "https://<host>/api/v4/user": dial tcp: lookup <host>: no such host.` | 10 |
| Time limit of `dx_timeout` | empty | empty, exit 124 | 10 |

On an HTTP error the response body goes to stdout and the status line to stderr, so a caller must not read stdout on failure. `gitlab_error_class` matches `HTTP <3 digits>` in stderr (this also matches the fake's `HTTP 403 Forbidden`), then network words (`dial tcp`, `no such host`, `connection refused`, `i/o timeout`, `x509`, ...). 403 was not provoked on the real host; its text follows the same `glab: <status text> (HTTP 403)` shape.

Live smoke of `scan_scope`, `scan_full` and `scan_quick` against the sandbox group: 5 projects, 9 open issues, `complete: true`; `scan_scope` took about 1.3 s and `scan_full` about 3.3 s (one group request, nine notes requests, parallel 8).

The fake `glab` returns `{"lastEditedAt": null}` for an unknown note in a GraphQL alias, while real GitLab returns `null` for the alias. `gitlab_notes_last_edited` leaves out an alias that is `null`, so against the fake an unknown note shows up with a `null` value.
