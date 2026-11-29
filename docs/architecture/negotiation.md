# Negotiation

Owner of the logic: `lib/protocol.sh` (pure: validation, replay, Pending action). Owner of the writes: `lib/negotiate.sh`.

## 1. Thread discovery

For a pair with Conflict key `K`, Early feature `E`, Late feature `L`:

1. Read all discussions of `E`'s issue (`scan_threads`).
2. Candidate threads: discussions whose first note is a valid `decross:conflict` with `conflict_id: K`, and whose `early` and `late` equal `E` and `L`.
3. A candidate with a valid `decross:closed` note is closed. It is never used again.
4. The valid thread is the open candidate with the lowest first note id. Other open candidates are ignored; nobody writes to them.
5. No open candidate: the thread is missing. The Feature lock owner of `E` or `L` creates it (`negotiate_open_thread`), then reads again and takes the valid thread by rule 4. So two sessions that create a thread at the same time end on the same thread.

The first note of a thread is valid when: marker and schema are valid, `sender` is `E` or `L`, the note author is the author of the sender's active intent, and the note is not edited.

A Notify is valid when it is on `L`'s issue, its schema is valid, its sender is `E` or `L` with the same author rule, and `thread` points to the valid thread. A successful Full scan creates a missing Notify, or a new one when the last valid Notify points to a thread that is not the valid thread.

## 2. Replay

`protocol_replay <thread_json> <context_json>` reads the notes of one thread in ascending note id order, validates each note (section 3), and applies each valid note to the state machine (section 4). Invalid notes do not change the state. The output is the thread record:

```json
{
  "conflict_id": "conf-8a41c09e7d2b",
  "discussion_id": "8f3c2a1b9d",
  "first_note_id": 2134001,
  "early": { "project_id": 101, "iid": 1 },
  "late": { "project_id": 102, "iid": 1 },
  "resources": ["…"],
  "state": "proposed",
  "ready": { "early": true, "late": true },
  "round": 1,
  "counters": 0,
  "proposal_note_id": 2134567,
  "proposal": { },
  "decisions": { "early": null, "late": null },
  "escalated": false,
  "last_message_at": "…",
  "last_message_side": "early",
  "messages": [ ],
  "ignored": [ { "note_id": 2134600, "reason": "author_not_intent_author" } ]
}
```

Each record in `messages` also has `side` (`early` or `late`), from `sender`.

`context_json` has the latest normalized intent record of `E` and of `L` (active or released; `null` when the issue has no intent note), used for the author check, `based_on` and the ops status in `decided`, and the team rules `max_counter_rounds` and `message_max_bytes`.

## 3. Validation of each note

Run in this order; the first failure gives the `reason` (names from [data-contracts.md](data-contracts.md), section 4):

| # | Check | Reason |
|---|---|---|
| 1 | Line 1 is a decrossing marker | `not_decross` (ignored silently, not listed) |
| 2 | Body size <= `message_max_bytes` | `too_large` |
| 3 | YAML parses to an object | `invalid_yaml` |
| 4 | Schema of the type: required fields, types, `protocol_version: 1`, `round` equals the marker. Unknown fields are dropped, not an error | `invalid_schema` |
| 5 | `conflict_id` equals the thread's first note | `wrong_conflict_id` |
| 6 | `sender` is `E` or `L` | `sender_not_in_pair` |
| 7 | Note `author.id` equals the author id of the sender's active intent note | `author_not_intent_author` |
| 8 | Note not edited: `protocol_note_edited` is false (rule below) | `edited` |
| 9 | A valid `decross:closed` came before | `after_closed` |
| 10 | Transition allowed in the current state (section 4) | `invalid_transition` |
| 11 | For `accept`, AI-path `decision` and manual second `decision` (in practice the move-back of section 5 runs first, so a late message usually fails check 10 with `invalid_transition`; `stale_based_on` remains the reason `protocol_build` gives before a write): the referenced Proposal was valid at this note's `created_at` (`protocol_valid_at`, section 5) | `stale_based_on` |

`protocol_note_edited`: the note is edited when `last_edited_by` is not `null`. The value comes from GraphQL `Note.lastEditedBy { username }`, added to each `decross:` note by `scan.sh` (`gitlab_notes_last_edited`) before the note reaches `protocol.sh`. Live GitLab (M5, RV-15) leaves `lastEditedBy` `null` on a new note and on every note of a resolved or unresolved thread, and sets it to the editor only when the body is edited. Do not use `lastEditedAt`: a resolve or unresolve sets it to the resolve time on every note of the thread. Do not use the REST `updated_at`: a resolve changes it too. A note without the field (GraphQL failed) is not validated: the thread read counts as failed and is retried. A note that GraphQL does not return (deleted) is ignored.

## 4. State machine

Sides: `early` is the Proposer, `late` is the Responder. `S` is the sender side, `O` the other side.

States: `open`, `negotiating`, `proposed`, `countered`, `accepted`, `escalated`, `manual_proposed`, `decided`, `closed`.

| State | Message from S | Condition | Next state | Effect |
|---|---|---|---|---|
| `open` | `ready` | `ready[S]` false | `open`, or `negotiating` when `ready[O]` is true | `ready[S] = true` |
| `open` | `decision` manual first | has `resolution`, `based_on`, `intent_changes` | `manual_proposed` | `proposal_note_id = note id`, `proposal = body`, `decisions[S] = note id` |
| `open` | `escalate` | any | `escalated` | `escalated = true` |
| `negotiating` | `proposal round=N` | S is `early`; `N == round + 1` | `proposed` | `round = N`, `proposal_note_id = note id` |
| `negotiating` | `escalate` | any | `escalated` | |
| `proposed` | `accept` | S is `late`; `in_reply_to == proposal_note_id`; Proposal valid | `accepted` | |
| `proposed` | `counter round=N` | S is `late`; `in_reply_to == proposal_note_id`; `N == round` | `countered` | `counters += 1` |
| `proposed` | `escalate` | any | `escalated` | |
| `countered` | `proposal round=N` | S is `early`; `N == round + 1`; `counters < max_counter_rounds` | `proposed` | `round = N`, `proposal_note_id = note id` |
| `countered` | `escalate` | any | `escalated` | |
| `accepted` | `decision` | `in_reply_to == proposal_note_id`; `decisions[S]` null; Proposal valid | `accepted`, or `decided` when `decisions[O]` is set | `decisions[S] = note id` |
| `accepted` | `escalate` | any (a human rejected the result) | `escalated` | `decisions` cleared |
| `escalated` | `decision` manual first | has `resolution`, `based_on`, `intent_changes` | `manual_proposed` | `proposal_note_id = note id`, `proposal = body`, `decisions[S] = note id` |
| `escalated` | `escalate` | any | `escalated` | none (valid, no change) |
| `manual_proposed` | `decision` | S is not the author side of the first Decision; `in_reply_to == proposal_note_id`; first Decision valid | `decided` | `decisions[S] = note id` |
| `manual_proposed` | `escalate` | any | `escalated` | `proposal_note_id` and `decisions` cleared |
| `decided` | `escalate` | `reason: apply_conflict` | `escalated` | `proposal_note_id` and `decisions` cleared |
| `decided` | `closed` | `reason: resolved`; `intent_ops_status` of both sides (current intents from the context) has no operation that is not `done` | `closed` | |
| `decided` | any other | | `decided` | invalid (`invalid_transition`) |
| any but `decided` and `closed` | `closed` | `reason: resolved` | `closed` | |
| `closed` | any | | `closed` | invalid (`after_closed`) |

Rules that follow from the table:

- After `escalated`, `ready`, `proposal`, `counter` and `accept` are invalid. AI negotiation never starts again for this thread, and no Full scan starts it.
- In `countered` with `counters == max_counter_rounds`, the only valid messages are `escalate` and `closed`. The Proposer's Pending action is `propose` with the note "only Escalate is allowed"; `negotiate_post` refuses a Proposal with exit 3.
- A `ready` after a manual first Decision is invalid: the state is no longer `open`.
- A duplicate valid message (same type, same side, same `in_reply_to`) is a valid no-op.
- In the manual path the first Decision also counts as the Decision of its author side.
- In `decided`, only an Escalate with `reason: apply_conflict` is valid. The script writes it when an Apply decision operation conflicts (section 7). A feature that already applied its part keeps its intent; the humans' manual Decision then starts from the current intents.

## 5. Proposal validity (Based on)

A Proposal (or a manual first Decision) is valid while both intents have the versions in its `based_on` (`intent_note_id` and `updated_at`). The replay runs again on every read, after one side may already have applied its Intent changes, so validity is judged at the time of each message, not only against the current intents.

Change time of a side, from the side's latest intent record in the context (active or released):

| Latest record | Change time |
|---|---|
| same `note_id` and same `updated_at` as in `based_on` | none (unchanged) |
| same `note_id`, other `updated_at` | the record's `updated_at` |
| other `note_id` | the record's `created_at` |
| no record | `0` (changed before everything) |

`protocol_valid_at <proposal> <time> <context>`: the Proposal is valid at `time` when each side is unchanged or its change time is later than `time`. Check 11 calls it with the message's `created_at`. So an Apply decision written after both Decisions never makes those Decisions stale, and the state stays `decided`.

The posting script (`negotiate_post`) refuses an Accept or a Decision when the Proposal is not valid against the current intents (exit 3). The time rule covers only the seconds between that check and the note. A side that changed twice (once before the Decisions, once after) shows only its last change time; the refusal at post time and the Apply decision check (section 7) cover that case.

- Before each note is applied in state `proposed`, `accepted` or `manual_proposed`, the replay checks `protocol_valid_at(proposal, note.created_at)`. When it fails, the state moves back first (rule below), and then the note is applied in the new state. So a new Proposal (`round + 1`) or a new manual Decision written after an intent change is valid. The same move-back runs once more at the end of the replay.
- When the state is `proposed`, `accepted` or `manual_proposed` and the Proposal is no longer valid, the replay moves the state back: `proposed`/`accepted` -> `negotiating` (the round number stays, so the next Proposal is `round + 1`; `counters` stays); `manual_proposed` -> `escalated` when `escalated` was true before, else `open`. `decisions` are cleared. This end-of-replay check uses the current intents without the time rule: any change makes the open Proposal stale.
- In `decided` the Proposal is not checked again: intents are expected to change now (Apply decision).
- When the set of Contested resources of the pair changes, the Conflict key changes. The old thread keeps its key; it closes by the rule in section 6, and the new key gets a new thread.

## 6. Close rule

`protocol_may_close <thread_record or null> <current_overlap_ids> <ops_status_early> <ops_status_late> <scan_meta> <found_at>` returns 0 when all are true (a Known conflict without a thread: the caller passes `{"resources": <Known conflict resources>, "state": "none"}`, so condition 2 compares with its resources; condition 3 does not apply):

1. The last Full scan is complete, and its `started_at` is later than the Known conflict's `found_at`.
2. The current Contested resource set of the pair (from that scan) is not equal to the thread's `resources`. An empty set counts as not equal.
3. No Apply decision remains: the state is not `decided`, or the state is `decided` and both features' Intent changes are all `done` (section 7).

A side without an active intent (released, or the issue closed) has all its operations `done`: a released feature has no Apply decision. `intent_ops_status` returns `[]` for a `null` record, and an empty list counts as all `done`.

A Closed note in a state other than `decided` is accepted without an Overlap check (the replay has no scan data). A Closed note written too early by a faulty peer ends that thread; the next complete scan still sees the Overlap, keeps the Known conflict (its own `protocol_may_close` fails) and opens a new thread.

When it returns 0, the Feature lock owner of either feature posts `decross:closed` (`negotiate_close`) and removes the Known conflict. Two Closed notes change nothing.

An escalated thread whose Overlap is unchanged stays open and waits for Decisions.

Cases that follow from the rule (each one has a test in M4):

| Change of the pair's Contested resources | Old thread | New Conflict |
|---|---|---|
| {A, B} -> {A, B, C} (wider) | closes after a complete scan, unless an Apply decision remains in it | new key, new thread |
| {A, B, C} -> {A, B} (narrower) | closes after a complete scan, unless an Apply decision remains in it; negotiation progress is lost (its Based on is stale anyway) | new key, new thread |
| {A, B} -> {} | closes after a complete scan, unless an Apply decision remains in it | none |
| any change, old thread `decided` and one side not applied | stays open; the side applies its Intent changes there (`decrossing decision apply <old key>`); the decision is not moved to the new thread | new key, new thread, in parallel |

While an old thread stays open for an Apply decision, the feature has two Conflicts in its state: the old one (Pending action `apply_decision`) and the new one.

## 7. Apply decision

A feature has the Pending action `apply_decision` when its thread state is `decided` and at least one of its Intent changes operations is not `done`.

`intent_ops_status <current_intent_record> <ops_json> <discussion_ref> <proposal_note_id>` gives one status per operation. It compares against all entries of the document, not only the types in `resource_types` (the same set `intent_ops_apply` uses), so a decision on a disabled type can still finish:

| Operation | `done` | `apply` | `conflict` |
|---|---|---|---|
| `remove_owns X` / `remove_uses X` | X absent from that relation, no entry in that relation overlaps X, and no `agreed` entry of another discussion has X | X present in that relation and no `agreed` entry of another discussion has X | X is in an `agreed` entry of another discussion (checked first, also when X is present); or X absent but an entry in that relation overlaps X |
| `add_owns X` / `add_uses X` | X present in that relation (and the same `used_by` for `uses`) | X absent from both relations | X present in the other relation; or, for `add_uses`, X present in `uses` with another `used_by` |
| `add_agreed A` (with `discussion`, `proposal_note_id` added) | an identical `agreed` entry exists | no entry with the same `resource`, `owner`, `consumer` | an entry with the same `resource`, `owner`, `consumer` but another `discussion` or `proposal_note_id` |

`decrossing decision apply <conflict_id>` (`negotiate_apply_decision`) runs this order. The order is required, and repeating it after a crash is safe:

1. The skill has the model update the feature's plan document first. The script cannot check this step; it prints the operations to apply on stdout before it writes anything, so the model can update the plan, and the skill tells the model to call the command after the plan update.
2. The script checks the Feature lock (exit 4 if not owner), reads the thread fresh, checks that the state is `decided`, reads the own current intent fresh, and computes `intent_ops_status`.
   - Any `conflict`: post `decross:escalate` with `reason: apply_conflict` and the conflicting operations in `details`; write nothing to the intent; exit 3. The thread state becomes `escalated`.
   - All `done`: write nothing; exit 0.
3. Set `publishing` with `state_known_update`, apply the `apply` operations to the intent document, and write the intent note (`PUT`). This is the last write: a written intent means the decision is applied completely.
4. Run `check_once` for the feature (fresh Full scan); in one `state_known_update`: `state_known_merge` of its conflicts, `record_check` with the written version when the scan is complete, clear `publishing`; then `negotiate_signal` for new Conflicts. These are the same steps as `decrossing intent publish` steps 8–9; the watcher's actions are only the fallback. On any failure after `publishing` was set, clear `publishing` before the exit.

Intent changes beyond the operations are a normal plan change: the model publishes them with `decrossing intent publish`, which runs the full comparison.

## 8. Pending action per feature

`protocol_pending <thread_record> <side> <ops_status_of_side> <config>`:

| State | Side condition | Pending |
|---|---|---|
| `open` | `ready[side]` false and no manual Decision | `choose` (Decross with AI or Settle myself) |
| `open` | `ready[side]` true | `wait` |
| `negotiating` | side is `early` | `propose` |
| `negotiating` | side is `late` | `wait` |
| `proposed` | side is `late` | `reply` |
| `proposed` | side is `early` | `wait` |
| `countered` | side is `early` | `propose` (only Escalate when `counters == max_counter_rounds`) |
| `countered` | side is `late` | `wait` |
| `accepted` | `decisions[side]` null | `confirm` |
| `accepted` | `decisions[side]` set | `wait` |
| `escalated` | | `settle` |
| `manual_proposed` | side is not the author side | `confirm` |
| `manual_proposed` | side is the author side | `wait` |
| `decided` | some operation of side not `done` | `apply_decision` |
| `decided` | all `done` | `none` |
| `closed` | | `none` |
| no thread yet | | `wait` |

Auto mode (`auto_mode: true`): when the Pending action is `choose`, the watcher of the Feature lock owner posts `decross:ready` itself and sends `PENDING_ACTION` only for later steps.

## 9. Writes

All writes go through `lib/negotiate.sh` and check the Feature lock of the sender feature first (exit 4 if this session is not the owner). Each write is one new note; nothing is edited.

| Function | GitLab call |
|---|---|
| `negotiate_open_thread` | `POST /projects/:id/issues/:iid/discussions` on the Early feature's issue, body `decross:conflict` |
| `negotiate_notify` | `POST /projects/:id/issues/:iid/notes` on the Late feature's issue, body `decross:notify` |
| `negotiate_post` | `POST /projects/:id/issues/:iid/discussions/:discussion_id/notes`, body built by `protocol_build`; the script replays the thread first and refuses an invalid transition with exit 3 |
| `negotiate_close` | as `negotiate_post`, body `decross:closed` |

Validation of `intent_changes` (in the replay schema check and in `protocol_build`): `feature` is the ref of the early or the late feature (else `invalid_schema`); every resource id has three parts `<service> / <type> / <text>`, a type from the five resource types, and is already normalized (`compare_resource_id` of its parts gives the same id; else `invalid_schema`). `protocol_build` normalizes the model's ids before this check, so the model may write `{id}` and the script stores `{}`.

`negotiate_post` takes the model's content as a YAML file with only the content fields (`intent_changes`, `strategy`, `contract`, `order`, `reason`, `alternative`, `resolution`). The script adds `protocol_version`, `conflict_id`, `sender`, `round`, `in_reply_to` and `based_on` from the replayed thread and the current intents. The model never writes these fields.

The side of a write is the side of the feature the command acts for, not the first Feature lock the session holds. `cmd_msg` and `cmd_decision_apply` take `--as <ref>`; it is required when the session leads both features of the pair (exit 6 without it), else the side comes from the session's only feature in the pair. Before a write, `negotiate_write` checks that the current GitLab user (`gitlab_current_user`) is the author of the sender's intent; else exit 4 (the peer would ignore the note).
