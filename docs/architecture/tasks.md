# Task split and file ownership

One owner per file. A worker changes only files of its own task. A change to another owner's file goes through that owner (ask through the coordinator).

## Tasks

| ID | Worker | Task | Files (owned) | Depends on | Tests that must pass |
|---|---|---|---|---|---|
| S1 | STRONG | Architecture and contracts | `docs/architecture/**` | – | – |
| M0 | MAIN | Sandbox and PoC experiments | `docs/poc-findings.md` | – | – |
| L1 | LIGHT | Skeleton, core, codec, fake glab, test runner | `.claude-plugin/plugin.json`, `hooks/hooks.json`, `bin/decrossing`, `decrossing.yaml`, `.gitignore`, `.shellcheckrc`, `lib/degraded.sh` (reduced mode, added with L-bin), `lib/core.sh`, `lib/codec.sh`, `tests/run`, `tests/run-live`, `tests/helpers/**`, `tests/fakes/**`, `tests/fixtures/team.yaml`, `tests/fixtures/intents/**`, `tests/fixtures/seed.bash`, `tests/unit/core.bats`, `tests/unit/codec.bats`, `tests/unit/fake-glab.bats` | S1 | own unit tests |
| L4 | LIGHT | Settings | `lib/config.sh`, `tests/unit/config.bats` | L1 | own |
| L2 | LIGHT | Comparison | `lib/compare.sh`, `tests/unit/compare.bats`, `tests/fixtures/compare/**` | L1 | own; AT-06, AT-11, AT-26 |
| L3 | LIGHT | Intent document and Feature lock | `lib/intent.sh`, `lib/lock.sh`, `tests/unit/intent.bats`, `tests/unit/lock.bats`, `tests/fixtures/intent/**` | L1, L2 | own; AT-27, AT-31, AT-36 (unit) |
| M1 | MAIN | GitLab layer, Full scan, quick poll | `lib/gitlab.sh`, `lib/scan.sh`, `tests/unit/gitlab.bats`, `tests/integration/scan.bats`, `tests/fixtures/scan/**` | L1, L2 (`compare_resource_id`), L3 (`intent_record`, `intent_validate`), M0 (glab error text) | own; AT-12, AT-17, AT-22, AT-31 |
| M4 | MAIN | Protocol and negotiation writes | `lib/protocol.sh`, `lib/negotiate.sh`, `tests/unit/protocol.bats`, `tests/integration/negotiate.bats`, `tests/fixtures/protocol/**` | M1, L2, L3 | own; AT-02, AT-04, AT-05, AT-19, AT-20, AT-24, AT-30, AT-34, AT-35, AT-36 |
| M2 | MAIN | State, check, watcher, session, inbox | `lib/state.sh`, `lib/check.sh`, `lib/watcher.sh`, `lib/session.sh`, `lib/inbox.sh` (incl. `cmd_wait`), `tests/unit/state.bats`, `tests/unit/inbox.bats`, `tests/integration/check.bats`, `tests/integration/watcher.bats`, `tests/integration/session.bats`, `tests/fixtures/watcher/**` | M1, M4, L3, L4, M0 (socket, env) | own; AT-01 (unit), AT-03, AT-07, AT-08, AT-09, AT-15, AT-16, AT-18, AT-21, AT-22, AT-23, AT-32, AT-33, AT-38 |
| M3 | MAIN | PreToolUse hook | `lib/hook.sh`, `tests/unit/hook.bats`, `tests/integration/hook.bats` | M2 | own; AT-06, AT-09, AT-10, AT-13, AT-14, AT-17, AT-29, AT-39 |
| L6 | LIGHT | User commands | `lib/commands.sh`, `tests/integration/commands.bats` | M2, M4, L3 | own; AT-25, AT-28, AT-37 |
| S2 | STRONG | Skill | `skills/**` | S1, M4, L6 | – |
| S3 | STRONG | Review of hook, protocol, Feature lock, Apply decision | – (report only) | M2, M3, M4, L3 | – |
| M5 | MAIN | Live acceptance | `tests/live/**` | all | live suite, runbook |
| L5 | LIGHT | README, push, PR | `README.md` | all | full suite |

Changes against the plan doc:

- `lib/lock.sh` moves from M2 to L3: M4 (negotiate) needs it before M2 starts, and the contract is small and exact. S3 reviews it.
- New L6 for `lib/commands.sh` (publish, release, unlock glue, conflicts show, status, check). The plan doc had these commands in L3, but they need M2 (`check_once`) and M4 (`negotiate_signal`), which come later than the pure intent functions.
- M4 runs before M2: `check_evaluate` (M2) uses the protocol replay (M4).
- `lib/core.sh` and `lib/codec.sh` are new shared modules in L1.
- `lib/check.sh`, `lib/session.sh`, `lib/inbox.sh` are new files in M2 (the plan doc named only watcher, state, lock).

## Order

```
MAIN:   M0 ──► M1 ──► M4 ──► M2 ──► M3 ──────────► M5
LIGHT:  L1 ──► L4 ──► L2 ──► L3 ──────► L6 ──────► L5
STRONG: S1 ─────────────────────────────► S2, S3
```

- M1 needs L1 and L3 (`intent_record`); while L3 is not ready, M1 starts with `gitlab.sh` and stubs `intent_record` in tests.
- M4 needs L3 (`lock_require`, `intent_ops_status`).
- L6 needs M2 and M4.
- S3 reviews each of M2, M3, M4, L3 when it is in the branch.

## Shared files

| File | Owner | Rule for others |
|---|---|---|
| `bin/decrossing` | L1 | The dispatch table in [lib-interfaces.md](lib-interfaces.md) is complete; workers do not add commands. A missing command goes to the coordinator |
| `.gitignore` | L1 | Ask L1 |
| `decrossing.yaml` | L1 | Ask L1; keys only from [data-contracts.md](data-contracts.md) section 10 |
| `tests/helpers/**`, `tests/fakes/**` | L1 | A missing fake endpoint or helper: ask L1, or add it in the own test file until L1 adds it |
| `docs/architecture/**` | S1 | A contract change goes through the coordinator to STRONG |
