# Data contracts

Every format below has one owner module that writes it. Readers never write it. Field order in examples is the order writers use.

## 1. Note body encoding

Owner: `lib/codec.sh`.

Every decrossing note on GitLab (intent and protocol messages) has this body:

````
<!-- MARKER -->
```yaml
<YAML document>
```
````

- Line 1 is the marker, exactly as listed, with no leading space.
- The writer always emits the fenced block. The reader accepts the block with or without the fence lines: it removes line 1, then removes a first line that matches `^```(yaml)?$` and a last line that is exactly ```` ``` ````.
- The reader refuses a body larger than `message_max_bytes` (team rule, default 16384) before it parses YAML. An intent body has the limit `intent_max_bytes` (default 65536).
- The YAML document is converted to JSON with `yq -o=json`. A parse error, a non-object root, or YAML aliases (`*name`) make the body invalid.
- Markers: `intent`, `decross:conflict`, `decross:notify`, `decross:ready`, `decross:proposal round=N`, `decross:counter round=N`, `decross:accept`, `decross:decision`, `decross:escalate`, `decross:closed`. Regular expression of line 1: `^<!-- (intent|decross:(conflict|notify|ready|proposal|counter|accept|decision|escalate|closed))( round=([1-9][0-9]*))? -->$`. `round=` is required on `proposal` and `counter` and forbidden elsewhere. Line 1 that does not match the regex: `not_decross` (not a decrossing note; ignored silently). Line 1 that matches the regex but breaks the `round=` rule (a Proposal without `round=`, `round=` on another marker): `invalid_schema` with the marker, so the note is listed as an ignored decrossing message with a reason.

## 2. Common value formats

Owner of the functions: `lib/core.sh` (refs) and `lib/compare.sh` (resources).

| Name | Format | Example |
|---|---|---|
| Feature object | `{ "project_id": <int>, "iid": <int> }` | `{ "project_id": 101, "iid": 1 }` |
| Feature ref | `<service>#<iid>` | `user-service#1` |
| Feature key | `<project_id>-<iid>` | `101-1` |
| Resource type | one of `endpoints`, `tables`, `events`, `routes`, `types` | `endpoints` |
| Resource text | as the author wrote it under `services.<service>.<type>` | `PATCH /api/v1/users/{id}/roles` |
| Resource id | `<service> / <type> / <normalized text>` (separator is space, slash, space) | `user-service / endpoints / PATCH /api/v1/users/{}/roles` |
| Discussion ref | `<feature ref of the issue> / <discussion_id>` | `user-service#1 / 8f3c2a…` |

Normalization of resource text (`compare_normalize <type> <text>`):

1. Trim spaces at both ends; replace each run of spaces with one space.
2. `endpoints`: split into `METHOD` and path at the first space. `METHOD` in upper case. Path: lower case; each segment `{…}` or `:name` becomes `{}`; remove a trailing `/` unless the path is `/`.
3. `routes`: like the endpoint path.
4. `tables`: lower case; remove a schema prefix (`schema.table` -> `table`). A part in brackets stays: `item_location(storage_bin)`.
5. `events`, `types`: lower case.

Hierarchy: a resource text `name(part)` is a part of `name`. Two resource ids of one service and type overlap when they are equal, or when one is `name` and the other is `name(any)`. `name(a)` and `name(b)` do not overlap.

## 3. Intent note

Owner: `lib/intent.sh` builds the document; `lib/commands.sh` writes it through `lib/gitlab.sh`.

A plain note (not a discussion) on the feature's issue. Marker `intent`. Only its author edits it. The intent version is the pair (`note_id`, `updated_at`).

```yaml
schema_version: 1
status: active
branch: 1-role-badges
services:
  user-service:
    endpoints:
      uses:
        - resource: PATCH /api/v1/users/{id}/roles
          used_by: [frontend]
        - resource: GET /api/v1/users/{id}
          used_by: [frontend]
  frontend:
    routes:
      owns: [/admin/users/:id/badges]
agreed:
  - resource: user-service / endpoints / PATCH /api/v1/users/{}/roles
    owner: user-service#1
    consumer: frontend#1
    discussion: user-service#1 / 8f3c2a1b9d
    proposal_note_id: 2134567
```

| Field | Type | Rule |
|---|---|---|
| `schema_version` | int | `1`. Any other value: the intent is unreadable (`unknown_schema`) and the Full scan is incomplete |
| `status` | string | `active` or `released` |
| `branch` | string | Feature branch name, the same in every repository. Must match the team branch pattern |
| `services` | map | Key: Owner service name (GitLab project name). Value: map of resource type to relations. May be empty only when `status` is `released` |
| `services.<s>.<type>` | map | Type in the five resource types. Keys `owns` and `uses` only, at least one |
| `owns` | list of string | Resource texts |
| `uses` | list of object | `resource` (string, required), `used_by` (list of service names, optional). Missing `used_by` means all repositories of the feature |
| `agreed` | list of object | Optional. Each entry has all five fields: `resource` (resource id), `owner` (feature ref), `consumer` (feature ref), `discussion` (discussion ref), `proposal_note_id` (int) |

Unknown top-level fields: the document is invalid (`invalid_schema`). This keeps version 1 strict; a new field needs `schema_version: 2`.

Errors that the scan reports per issue and that make the Full scan incomplete: `invalid_yaml`, `invalid_schema`, `unknown_schema`, `too_large`, `confidential` (an intent note on a confidential issue), `two_active` (two active intent notes on one issue; the script names the issue, both note ids and both note authors, and chooses none). Recovery for every error is the same: the author fixes or releases the note, or a Maintainer uses the emergency order of the design.

Normalized intent record. `lib/scan.sh` produces one per intent note; every other module uses only this form:

```json
{
  "feature": { "project_id": 102, "iid": 1 },
  "ref": "frontend#1",
  "issue_state": "opened",
  "note_id": 2134510,
  "author": { "id": 77, "username": "dev-a", "name": "Dev A" },
  "created_at": "2026-11-27T10:00:01.000Z",
  "updated_at": "2026-11-27T10:00:01.000Z",
  "status": "active",
  "branch": "1-role-badges",
  "entries": [
    { "id": "user-service / endpoints / PATCH /api/v1/users/{}/roles", "service": "user-service", "type": "endpoints", "relation": "uses", "used_by": ["frontend"], "text": "PATCH /api/v1/users/{id}/roles" },
    { "id": "frontend / routes / /admin/users/{}/badges", "service": "frontend", "type": "routes", "relation": "owns", "used_by": null, "text": "/admin/users/:id/badges" }
  ],
  "agreed": [ { "resource": "…", "owner": "user-service#1", "consumer": "frontend#1", "discussion": "user-service#1 / 8f3c2a1b9d", "proposal_note_id": 2134567 } ],
  "doc": { "schema_version": 1, "status": "active", "branch": "1-role-badges", "services": {}, "agreed": [] }
}
```

`used_by: null` means "all repositories of the feature". `entries` contains only types in the team rule `resource_types`; `doc` keeps the full document for rewrite.

## 4. Protocol messages

Owner: `lib/protocol.sh` validates and builds; `lib/negotiate.sh` posts.

Common fields of every message:

| Field | Type | Rule |
|---|---|---|
| `protocol_version` | int | `1` |
| `conflict_id` | string | Conflict key, `conf-` + 12 lower-case hex characters |
| `sender` | Feature object | The feature on whose behalf the message is written |

Message types:

| Marker | Where | Extra fields | Written by |
|---|---|---|---|
| `decross:conflict` | first note of a new discussion on the Early feature's issue | `early` (Feature object), `late` (Feature object), `conflict` (list of resource ids, sorted) | Feature lock owner of either feature (script) |
| `decross:notify` | plain note on the Late feature's issue | `thread`: `{ project_id, iid, discussion_id }` | Feature lock owner of either feature (script) |
| `decross:ready` | thread | none | the side whose user chose Decross with AI (script; in auto mode the watcher) |
| `decross:proposal round=N` | thread | `round` (int, equals marker), `based_on` (two entries), `conflict` (resource ids), `intent_changes` (list), `strategy` (string), `contract` (string), `order` (string, optional) | Proposer (model content, script builds) |
| `decross:counter round=N` | thread | `round` (int, equals the answered Proposal round), `in_reply_to` (Proposal note id), `reason` (string), `alternative` (string) | Responder |
| `decross:accept` | thread | `in_reply_to` (Proposal note id) | Responder |
| `decross:decision` | thread | AI path: `in_reply_to` (accepted Proposal note id). Manual path, first Decision: `resolution` (string), `based_on`, `conflict`, `intent_changes`. Manual path, second Decision: `in_reply_to` (first Decision note id) | each side after its user confirms |
| `decross:escalate` | thread | `reason` (string; `apply_conflict` is reserved for the script), `details` (string, optional), `in_reply_to` (optional note id) | either side (model, or script after an Apply decision conflict) |
| `decross:closed` | thread | `reason`: `resolved` | Feature lock owner of either feature (script, after a successful Full scan) |

`based_on` has exactly two entries, one per feature of the pair:

```yaml
based_on:
  - feature: user-service#1
    intent_note_id: 2134500
    updated_at: "2026-11-27T10:00:00Z"
  - feature: frontend#1
    intent_note_id: 2134510
    updated_at: "2026-11-27T10:00:01Z"
```

`intent_changes` has one entry per feature that changes, at most two:

| Field | Type |
|---|---|
| `feature` | Feature ref of one side of the pair (else `invalid_schema`) |
| `remove_owns`, `add_owns` | list of normalized resource ids ([negotiation.md](negotiation.md) section 9) |
| `remove_uses` | list of resource ids |
| `add_uses` | list of `{ resource: <resource id>, used_by: [service…] }` (`used_by` optional) |
| `add_agreed` | list of `{ resource, owner, consumer }`; the script adds `discussion` and `proposal_note_id` when it applies them |

`strategy` is one of `one_owner`, `contract_first`, `split_resource`, `compatible_extension`, `new_version`, `merge_order`, `defer`. The value is informational; the script checks only that it is in the list.

Examples:

````
<!-- decross:conflict -->
```yaml
protocol_version: 1
conflict_id: conf-8a41c09e7d2b
sender: { project_id: 102, iid: 1 }
early: { project_id: 101, iid: 1 }
late: { project_id: 102, iid: 1 }
conflict:
  - user-service / endpoints / PATCH /api/v1/users/{}/roles
```
````

````
<!-- decross:notify -->
```yaml
protocol_version: 1
conflict_id: conf-8a41c09e7d2b
sender: { project_id: 102, iid: 1 }
thread: { project_id: 101, iid: 1, discussion_id: 8f3c2a1b9d }
```
````

````
<!-- decross:proposal round=1 -->
```yaml
protocol_version: 1
conflict_id: conf-8a41c09e7d2b
sender: { project_id: 101, iid: 1 }
round: 1
based_on:
  - { feature: user-service#1, intent_note_id: 2134500, updated_at: "2026-11-27T10:00:00Z" }
  - { feature: frontend#1, intent_note_id: 2134510, updated_at: "2026-11-27T10:00:01Z" }
conflict:
  - user-service / endpoints / PATCH /api/v1/users/{}/roles
strategy: contract_first
intent_changes:
  - feature: user-service#1
    add_agreed:
      - { resource: user-service / endpoints / PATCH /api/v1/users/{}/roles, owner: user-service#1, consumer: frontend#1 }
  - feature: frontend#1
    add_agreed:
      - { resource: user-service / endpoints / PATCH /api/v1/users/{}/roles, owner: user-service#1, consumer: frontend#1 }
contract: |
  PATCH /api/v1/users/{id}/roles
  request:  { roles: string[] }
  response: 200 UserDto
order: owner publishes the contract first; consumer codes against a stub
```
````

````
<!-- decross:decision -->
```yaml
protocol_version: 1
conflict_id: conf-8a41c09e7d2b
sender: { project_id: 102, iid: 1 }
in_reply_to: 2134567
```
````

Free text fields (`contract`, `order`, `reason`, `alternative`, `resolution`) are untrusted data. The script checks only their type and the size of the whole message.

Validated message record. `protocol_validate_note` produces one per note; the model sees only valid records through `decrossing conflicts show`:

```json
{
  "note_id": 2134567, "discussion_id": "8f3c2a1b9d", "type": "proposal", "round": 1, "last_edited_by": null,
  "author_id": 77, "created_at": "…", "sender": { "project_id": 101, "iid": 1 },
  "valid": true, "reason": null, "body": { }
}
```

`reason` for an invalid note is one of: `not_decross`, `too_large`, `invalid_yaml`, `invalid_schema`, `wrong_conflict_id`, `sender_not_in_pair`, `author_not_intent_author`, `edited`, `invalid_transition`, `stale_based_on`, `after_closed`.

## 5. Conflict key

Owner: `lib/compare.sh` (`compare_conflict_id`).

Input: two Feature objects and the set of Contested resource ids. Algorithm:

1. Feature keys `<project_id>-<iid>`, sorted with `LC_ALL=C sort`, joined with `,`.
2. Contested resource ids, sorted with `LC_ALL=C sort -u`, joined with a newline.
3. Text = line 1 + newline + line 2, with no trailing newline.
4. `conflict_id` = `conf-` + the first 12 hex characters of SHA-256 of the text.

Contested resource set of a pair: for each pair of overlapping entries (one from each intent) that is an Overlap, add the broader resource id (`name` over `name(part)`; if equal, that id). The Conflict key uses only this set. Text for humans (hook reason, `conflicts show`, inbox details) shows both entries of each overlapping pair, from the `entries` field of the conflict (section 6).

## 6. state.json

Owner: `lib/state.sh` (`state_write`), called only by the watcher main loop. Path `state/<session_id>.json`. The hook fallback writes the same shape to `state/<session_id>.hook.json` (owner `lib/hook.sh`).

```json
{
  "format": 1,
  "session_id": "6d1c…",
  "written_at": "2026-11-27T10:15:03.000Z",
  "watcher_pid": 48211,
  "paused": false,
  "connection": {
    "status": "online",
    "last_quick_poll_ok_at": "2026-11-27T10:15:03.000Z",
    "last_full_scan_at": "2026-11-27T10:12:40.000Z",
    "last_full_scan_complete": true,
    "last_full_scan_attempt_at": "2026-11-27T10:12:40.000Z",
    "scan_errors": [],
    "broken_intents": []
  },
  "notices": { "unread": 2, "last_event_at": "2026-11-27T10:15:02.000Z" },
  "repos": [
    { "path": "/work/frontend", "project_id": 102, "service": "frontend", "in_scope": true, "branch": "1-role-badges", "branch_iid": 1, "feature": { "project_id": 102, "iid": 1 } }
  ],
  "features": [
    {
      "feature": { "project_id": 102, "iid": 1 },
      "ref": "frontend#1",
      "branch": "1-role-badges",
      "repos": ["/work/frontend", "/work/user-service"],
      "services": ["frontend", "user-service"],
      "intent": "published",
      "intent_version": { "note_id": 2134510, "updated_at": "2026-11-27T10:00:01.000Z" },
      "checked_intent": { "note_id": 2134510, "updated_at": "2026-11-27T10:00:01.000Z" },
      "never_checked": false,
      "lock": "owner",
      "last_own_poll_at": "2026-11-27T10:15:03.000Z",
      "last_thread_poll_at": "2026-11-27T10:15:01.000Z",
      "mrs_merged": false,
      "conflicts": [
        {
          "conflict_id": "conf-8a41c09e7d2b",
          "with": { "project_id": 101, "iid": 1 },
          "with_ref": "user-service#1",
          "early": { "project_id": 101, "iid": 1 },
          "late": { "project_id": 102, "iid": 1 },
          "with_branch": "1-change-user-roles",
          "with_author": "Dev B",
          "with_mrs_merged": false,
          "resources": ["user-service / endpoints / PATCH /api/v1/users/{}/roles"],
          "entries": [
            { "resource": "user-service / endpoints / PATCH /api/v1/users/{}/roles",
              "mine": { "id": "user-service / endpoints / PATCH /api/v1/users/{}/roles", "relation": "uses" },
              "theirs": { "id": "user-service / endpoints / PATCH /api/v1/users/{}/roles", "relation": "owns" } }
          ],
          "blocked_services": ["frontend"],
          "thread": { "project_id": 101, "iid": 1, "discussion_id": "8f3c2a1b9d" },
          "thread_state": "proposed",
          "pending": "reply",
          "found_at": "2026-11-27T10:00:05.000Z",
          "source": "notify",
          "last_message": { "note_id": 2134567, "type": "proposal", "side": "early", "created_at": "2026-11-27T10:05:00.000Z" }
        }
      ]
    }
  ]
}
```

| Field | Values |
|---|---|
| `notices.unread` | number of lines in `events/<sid>.log` after the byte offset in `events/<sid>.seen` (computed by the watcher each loop) |
| `connection.status` | `online`, `stale`, `offline`, `no_access` (rules in [lib-interfaces.md](lib-interfaces.md), `state_connection_status`) |
| `connection.scan_errors` | list of `{ source, request, error }` from the last Full scan attempt |
| `connection.broken_intents` | list of `{ ref, note_ids, authors, reason }`, `reason` from section 3; `note_ids` and `authors` have two items for `two_active`, one otherwise |
| `repos[].branch_iid` | number from the team branch pattern, or `null` (branch without number) |
| `repos[].feature` | Feature object found by an active intent with this `branch`, or `null` |
| `features[]` without a feature | for `intent` `missing`, `ambiguous`, `broken` and `unknown` the entry has `feature: null`, `ref: null`, and may have `ref_hint` (`<service>#<branch number>`, a hint only), `ambiguous_refs` (list) or `broken_reason` |
| `conflicts[].last_message` | the last valid message of the thread (`note_id`, `type`, `side`, `created_at`), or `null`; entries from the offline path have no `early`, `late` or `last_message` |
| `features[].intent` | `published`, `missing`, `ambiguous` (two active intents match the branch), `broken`, `unknown` (offline, no Known conflicts file matches the repo and branch) |
| `features[].never_checked` | `true` when this computer has no successful check of the feature (no Known conflicts file with `last_success_check_at`) |
| `features[].lock` | `owner`, `follower`, `abandoned` (lock exists, PID is dead), `none` |
| `conflicts[].entries` | one item per overlapping entry pair: the contested `resource` and both entries (`mine`, `theirs`) with their own ids and relations, e.g. `item_location` (owns) and `item_location(storage_bin)` (owns). Empty for a kept conflict whose Overlap is gone |
| `conflicts[].early`, `conflicts[].late` | Feature objects of the Early and the Late feature of the pair (`compare_early`); `negotiate_apply_decision` and `negotiate_signal` use them |
| `conflicts[].blocked_services` | service names, or `["*"]` for all repositories of the feature |
| `conflicts[].thread` | `null` until a valid thread exists |
| `conflicts[].thread_state` | state names from [negotiation.md](negotiation.md), `none` (no valid thread yet), or `unknown` (thread data not fetched yet) |
| `conflicts[].pending` | Pending action of this feature: `choose`, `propose`, `reply`, `confirm`, `settle`, `apply_decision`, `wait`, `none` |
| `conflicts[].source` | `quick`, `notify`, `thread`, `full`, `publish`, `known_file` |

A conflict entry whose `pending` is `apply_decision` stays in the list even when the Overlap is gone. That entry is the Edit block of an unfinished Apply decision.

## 7. Known conflicts file

Owner: `lib/state.sh` (`state_known_update`, read-modify-write under a mutex). Only processes of the Feature lock owner session call it: the watcher main loop, and `decrossing intent publish`, `release` and `decision apply`. Path `features/<project_id>-<iid>.json`. It survives the session.

```json
{
  "format": 1,
  "feature": { "project_id": 102, "iid": 1 },
  "ref": "frontend#1",
  "checked_intent": { "note_id": 2134510, "updated_at": "2026-11-27T10:00:01.000Z" },
  "last_success_check_at": "2026-11-27T10:12:40.000Z",
  "publishing": null,
  "branch": "1-role-badges",
  "services": ["frontend", "user-service"],
  "repo_remotes": [ { "remote_path": "sandbox/services/frontend", "project_id": 102, "service": "frontend" } ],
  "conflicts": [
    {
      "conflict_id": "conf-8a41c09e7d2b",
      "with": { "project_id": 101, "iid": 1 },
      "with_ref": "user-service#1",
      "resources": ["user-service / endpoints / PATCH /api/v1/users/{}/roles"],
      "blocked_services": ["frontend"],
      "thread": { "project_id": 101, "iid": 1, "discussion_id": "8f3c2a1b9d" },
      "found_at": "2026-11-27T10:00:05.000Z",
      "source": "notify"
    }
  ]
}
```

Rules:

- A new Known conflict is added at once, from any source.
- A Known conflict is removed only when a successful Full scan whose `started_at` is later than the conflict's `found_at` shows that the thread may close (rule in [negotiation.md](negotiation.md), section 6).
- `publishing` is `{ "pid": <int>, "started_at": "…" }` while `decrossing intent publish` or `decrossing decision apply` writes a new intent version and checks it; `null` otherwise. The hook refuses edits while `publishing` is set and the PID is alive.
- `checked_intent` is the last intent version that a successful check covered.
- `branch`, `services` and `repo_remotes` are written at each owner update. Offline they map a repository (remote path, from `git remote get-url origin` without host and `.git`) and its branch to this file (`state_known_find`), and `services` gives the repositories for `blocked_services: ["*"]`.
- No file, or `last_success_check_at: null`: the feature was never checked on this computer.

## 7a. Scope snapshot

Owner: `lib/state.sh` (`state_scope_write`). Path `scope.json`. The `scan_scope` output of the last complete Full scan, plus `written_at`. Written only after a complete scan, so a partial project list never replaces a full one. Used only offline, to decide whether a repository is in the Scope. Every writer writes the same content for the same team rules, so the last atomic write wins.

## 8. Feature lock

Owner: `lib/lock.sh`.

- Directory `features/<project_id>-<iid>.lock/`, created with `mkdir` (atomic; fails when it exists).
- File inside: `owner.json`, written right after `mkdir`:

  ```json
  { "session_id": "6d1c…", "pid": 48211, "host": "laptop-a", "acquired_at": "2026-11-27T10:00:00.000Z" }
  ```

  `pid` is the watcher process of the owner session, from `run/<session_id>.json`.
- Held by me: directory exists, `owner.json.session_id` is my session, `kill -0 pid` succeeds.
- `owner.json` is written atomically: to `owner.json.tmp.<pid>` inside the directory, then `mv`.
- Abandoned: directory exists and `kill -0 pid` fails, or `owner.json` is missing or unreadable for more than 5 s after the directory `mtime`. Missing or unreadable within 5 s: follower (the owner is still writing it). The 5 s compare uses the real clock (`date +%s`), not `DECROSSING_NOW`, because `mtime` is real time. Nobody takes an abandoned lock automatically.
- Release by the owner: remove `owner.json`, then `rmdir`.
- `decrossing unlock <ref>`: refuses (exit 4) when the lock PID is alive or another `run/*.json` watcher with a live PID lists the feature in its state. Else `mv` the directory to `features/<key>.lock.removed.<pid>` (atomic; only one caller wins), then `rm -rf` it.

## 9. Watcher run file

Owner: `lib/watcher.sh`. Path `run/<session_id>.json`.

```json
{ "session_id": "6d1c…", "pid": 48211, "cwd": "/work/umbrella", "started_at": "2026-11-27T09:58:00.000Z" }
```

## 10. Settings

Owner: `lib/config.sh`. Three levels; priority session -> user -> team, only for user and session parameters. Team rules in a user or session file are ignored with one warning on stderr per process.

| Level | File |
|---|---|
| Team | `DECROSSING_TEAM_CONFIG`, default `${CLAUDE_PLUGIN_ROOT}/decrossing.yaml` |
| User | `DECROSSING_HOME/config.yaml` |
| Session | `DECROSSING_HOME/sessions/<session_id>.yaml` |

User and session parameters:

| Key | Default | Meaning |
|---|---|---|
| `poll_own_issue_s` | 10 | Quick poll interval of each own feature issue |
| `poll_thread_s` | 5 | Thread poll interval during a negotiation |
| `thread_slowdown_after_s` | 600 | Thread poll slows down after this time without a new message |
| `thread_slowdown_interval_s` | 60 | Slow thread poll interval |
| `full_scan_interval_s` | 300 | Background Full scan interval |
| `full_scan_parallel` | 16 | Parallel requests in a Full scan |
| `reminder_s` | 600 | Repeat a Pending action reminder after this time |
| `other_side_timeout_s` | 1800 | Tell the session that the other side is silent |
| `state_max_age_s` | 30 | Hook treats the watcher as down when `state.json` is older |
| `quick_poll_stale_s` | 60 | Connection is `stale` when the last good quick poll is older |
| `full_scan_stale_factor` | 2 | Connection is `stale` when the last successful Full scan is older than factor x interval |
| `hook_fallback_min_interval_s` | 10 | Minimum interval of the hook's own check when the watcher is down |
| `request_timeout_s` | 20 | Time limit of one `glab api` call |
| `quick_poll_overlap_s` | 120 | The quick poll re-reads notes this much older than its cursor (GitLab time throttling, M0) |
| `auto_mode` | false | Write Ready at once, without the user's choice |
| `paused` | false | Watcher silent, hook does not block, intent stays on GitLab |

Team rules:

| Key | Default | Meaning |
|---|---|---|
| `scope.groups` | `[]` | Group full paths, with subgroups |
| `scope.projects` | `[]` | Single GitLab project full paths |
| `scope.exclude` | `[]` | GitLab project full paths removed from the groups |
| `block_mode` | `service` | `service` (repositories of contested services) or `session` (every repository of the feature) |
| `push_check` | true | Fresh Full scan before `git push` and MR creation |
| `branch_pattern` | `^(?:[\w-]+/)?(\d+)-` | Oniguruma regex; group 1 is the issue number |
| `resource_types` | `[endpoints, tables, events, routes]` | Types that the comparison uses |
| `owns_uses_conflict` | true | `owns` + `uses` without Agreement is an Overlap |
| `hook_mode` | `deny` | `deny` or `warn` |
| `bash_allow` | see [hook.md](hook.md) | Extra Bash command regexes allowed in a blocked repository |
| `max_counter_rounds` | 2 | Counters before only Escalate is valid |
| `message_max_bytes` | 16384 | Size limit of a protocol message body |
| `intent_max_bytes` | 65536 | Size limit of an intent note body |

The issue filter is always `state=opened`; it is not a setting.

An empty Scope (no groups and no projects) turns decrossing off: the watcher does not start and the hook is silent. The committed `decrossing.yaml` has an empty Scope; a team sets its own Scope in its copy of the plugin.

Example `decrossing.yaml`:

```yaml
scope:
  groups: []
  projects: []
  exclude: []
block_mode: service
push_check: true
branch_pattern: '^(?:[\w-]+/)?(\d+)-'
resource_types: [endpoints, tables, events, routes]
owns_uses_conflict: true
hook_mode: deny
bash_allow: []
max_counter_rounds: 2
message_max_bytes: 16384
intent_max_bytes: 65536
```

## 11. Inbox events

Owner: `lib/inbox.sh`. One line per event, no note text:

```
decrossing: state changed (<EVENT>, feature <ref>[, conflict <id>][, <key>=<value>]); run `decrossing status`
```

The text is a neutral notice, never an instruction to act on a peer's content: M0b saw that the model treats text from the inbox as untrusted. It has no note text, no resource names, no peer free text. The details come only from `decrossing status` and `decrossing conflicts show`, which the script has already validated.

Delivery (M0b, live): the socket delivers to a busy and to an idle session (an idle one starts a new turn). With `crossSessionInbound: hold` the message is not delivered and the socket gives no acknowledgement. So `events/<sid>.log` is the source of truth for notices, the socket is only a wake-up, and a lost wake-up only delays the notice: the Pending action stays in the thread, `PENDING_ACTION` repeats after `reminder_s`, and the hook's deny reason names the next step. See [open-questions.md](open-questions.md) Q18 for showing unread notices at the next user prompt.

| Event | When |
|---|---|
| `CONFLICT_DETECTED` | a new Known conflict for a feature of this session |
| `MESSAGE_RECEIVED type=<type>` | a new valid message from the other side |
| `PENDING_ACTION action=<pending>` | a new Pending action, after a watcher restart, and again after `reminder_s` |
| `OTHER_SIDE_SILENT` | waiting for the other side longer than `other_side_timeout_s` |
| `CONFLICT_CLOSED` | Closed written or seen |
| `INTENT_BROKEN` | the own intent fails the schema |
| `TWO_ACTIVE_INTENTS` | the own issue has two active intent notes |
| `CONNECTION_CHANGED status=<status>` | `connection.status` changed |
| `LOCK_ABANDONED` | the Feature lock of an own feature is abandoned |
| `MRS_MERGED` | all MRs of the own branch are merged; ask the user about Release |

Only the Feature lock owner sends events about Pending actions and questions to the user. Followers send `CONFLICT_DETECTED`, `CONNECTION_CHANGED` and `LOCK_ABANDONED` only.
