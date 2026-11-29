# Test strategy

## 1. Levels

| Level | Folder | Network | Runner | Gate |
|---|---|---|---|---|
| Unit | `tests/unit/<module>.bats` | none | `tests/run` | every commit |
| Integration (offline) | `tests/integration/<area>.bats` | fake `glab` | `tests/run` | every commit |
| Live | `tests/live/*.bats` | sandbox GitLab group | `tests/run-live` | M5, before the PR |
| Live with Claude sessions | `tests/live/runbook.md` | sandbox GitLab group, real sessions | manual, M5 | before the PR |

`tests/run` (owner L1): runs `shellcheck -x -s bash bin/decrossing lib/*.sh tests/fakes/glab tests/helpers/*.bash`, then `bats tests/unit tests/integration`. Exit non-zero on any failure. This is the gate of team rule 4.

`tests/run-live` (owner L1): exits 0 with "skipped" when `DECROSSING_SANDBOX_GROUP` is not set; else runs `bats tests/live`.

## 2. Common test setup

`tests/helpers/common.bash` (owner L1), loaded by every test file:

- `setup`: `DECROSSING_HOME=$BATS_TEST_TMPDIR/home`, `DECROSSING_TEAM_CONFIG=$BATS_TEST_TMPDIR/decrossing.yaml` (written from `tests/fixtures/team.yaml` with the fake Scope), `DECROSSING_GLAB=$REPO/tests/fakes/glab`, `FAKE_GLAB_DIR=$BATS_TEST_TMPDIR/gitlab`, `DECROSSING_INBOX=file`, `DECROSSING_TICK=0`, `DECROSSING_NOW` fixed, `DECROSSING_SESSION_ID=s1`.
- `load_lib <module>…`: sources `lib/core.sh`, `lib/codec.sh` and the named modules.
- `make_repo <dir> <remote path> <branch>`: `git init`, one commit, `origin` set to `https://gitlab.example/<remote path>.git`, branch checked out.
- `make_umbrella <dir> <submodule specs…>`: a repository with submodules on given branches.
- `run_hook <json>`: pipes JSON into `bin/decrossing hook pre-tool-use`; `assert_denied <text>`, `assert_silent`, `assert_warned`.

Modules are tested through their functions; a test may define a stub function after `load_lib` to replace a dependency (for example `check_once` in `negotiate_apply_decision` tests).

## 3. Fake glab

`tests/fakes/glab` (owner L1) is a bash script that implements `glab api` (REST) and `glab api graphql` (only the `note(id:)` aliases query) on files. Any other glab subcommand exits 1 with `unsupported` on stderr.

Data folder `FAKE_GLAB_DIR`:

| File | Content |
|---|---|
| `users.json` | array of `{id, username, name}` |
| `current_user` | id of the user that `glab` acts as; `FAKE_GLAB_USER` overrides it per call |
| `groups.json` | array of `{id, full_path, projects: [project id…]}` (projects include subgroups) |
| `projects.json` | array of `{id, name, path_with_namespace, previous_paths: […]}` |
| `issues/<pid>.json` | array of issues `{id, iid, project_id, state, confidential, title, assignees}` |
| `discussions/<pid>-<iid>.json` | array of discussions `{id, individual_note, notes: [note…]}`; plain notes are discussions with `individual_note: true` |
| `mrs/<pid>.json` | array of `{iid, source_branch, state}` |
| `clock` | current fake time; each write adds 1 s; notes get `created_at` = `updated_at` = clock |
| `next_id` | next note id |
| `faults.tsv` | lines `<method>\t<path regex>\t<result>\t<count>`; result is an HTTP status (`403`, `404`, `429`, `503`) or `offline` or `timeout`; count `-1` is unlimited |
| `requests.log` | one line per call: `<method> <path>` |

Supported requests (path after `api`, URL-encoded project paths accepted):

| Method | Path |
|---|---|
| GET | `user` |
| GET | `projects/:id` (id or encoded path, also a `previous_paths` entry) |
| GET | `groups/:id/projects` |
| GET | `groups/:id/issues`, `projects/:id/issues`, `projects/:id/issues/:iid` |
| GET | `projects/:id/issues/:iid/notes` (with `sort`, `order_by` `created_at`/`updated_at`) |
| GET | `projects/:id/issues/:iid/discussions`, `…/discussions/:did` |
| GET | `projects/:id/merge_requests?source_branch=…` |
| POST | `projects/:id/issues/:iid/notes`, `…/discussions`, `…/discussions/:did/notes` |
| PUT | `projects/:id/issues/:iid/notes/:nid` (only by the note author, else 403; sets `updated_at` = clock, `last_edited_at` = clock and `last_edited_by` = the current user; the clock adds 1 s per write) |
| PUT | `projects/:id/issues/:iid/discussions/:did?resolved=true\|false` (sets `updated_at` = clock and `last_edited_at` = clock on every note of the discussion, as GitLab does; `last_edited_by` unchanged) |
| POST | `graphql` with `-f query=…`: for each alias `n<id>: note(id: "gid://gitlab/Note/<id>") { lastEditedBy { username } lastEditedAt createdAt }` returns `{"data":{"n<id>":{"lastEditedBy":{"username":"<last_edited_by>"} or null,"lastEditedAt":"<last_edited_at>","createdAt":"<created_at>"}}}` with only the requested fields and times at whole seconds (`…:SSZ`), as live GitLab does; an unknown note gives `null` for its alias |

Each stored note has `last_edited_at`, equal to `created_at` at creation, and `last_edited_by`, `null` at creation, as live GitLab does (M5); the REST response never shows them. Issue `updated_at` is not used by decrossing, so the fake does not model the GitLab throttle. Every GET honors `per_page` and `page`. `state=opened` filters issues; `confidential` issues are returned only to their author (like GitLab hides them). Errors print the same stderr text as real `glab` (M1 documents it) and exit 1.

`tests/fakes/fakelab.bash` (owner L1) gives seed functions: `fl_user`, `fl_group`, `fl_project`, `fl_issue`, `fl_note <pid> <iid> <body file> [user]`, `fl_discussion`, `fl_reply`, `fl_edit_note`, `fl_resolve <pid> <iid> <did>`, `fl_fault`, `fl_tick <seconds>`, `fl_requests`.

Fixtures (owner L1): `tests/fixtures/team.yaml` (Scope = one fake group `sandbox/services` and one project `other/landing`), `tests/fixtures/intents/*.yaml` (the eight intents of the test task: `user-service-1`, `frontend-1`, `frontend-2`, `frontend-3`, `inventory-service-1`, `inventory-service-2`, `inventory-service-3`, `user-service-2`), `tests/fixtures/seed.bash` (`seed_test_task`: the three services, umbrella, issues 1–3 per service, users `dev-a` and `dev-b`).

## 4. Live tests

- Group path from `DECROSSING_SANDBOX_GROUP` or `tests/live/.env` (in `.gitignore`). Never in a committed file, log or test name.
- Each run creates projects and issues with a run prefix `dx<UTC yyyymmddHHMM>` under the sandbox group, so runs do not see each other's intents. The team config of the run has the Scope of this run only (a subgroup `<group>/<prefix>-services`, plus `<group>/<prefix>-other/landing` in `scope.projects` for the "other group" scenario).
- Teardown: `decrossing release` of every intent the run published, then close the run's issues. Projects stay for inspection; `tests/live/cleanup.bash` deletes old run subgroups on request.
- Live tests never touch any GitLab path outside the sandbox group. `tests/live/helpers.bash` refuses to run when a path does not start with `DECROSSING_SANDBOX_GROUP/`.

## 5. Acceptance scenarios

IDs `AT-01` to `AT-39` follow the order of the table in design.md, "Open questions". Each scenario has one offline test (unit `U` or integration `I`) unless it needs real sessions, and a live test (`L`) or a runbook step (`R`) on the sandbox. The test name in bats starts with the ID, for example `@test "AT-06 foreign API conflict blocks used_by repository"`.

| ID | Scenario | Offline test | Live | Owner of the offline test |
|---|---|---|---|---|
| AT-01 | Inbox socket | U `inbox.bats`: line format, file transport | R round 0–7, CLI and Desktop | M2 |
| AT-02 | Simultaneous publish | I `negotiate.bats`: two lock owners open threads at the same time; both end on the lowest first note id | L | M4 |
| AT-03 | Change of the Early feature | I `watcher.bats`: Late watcher gets the Conflict from `decross:notify` in one quick poll | L | M2 |
| AT-04 | Repeated Conflict | U `protocol.bats`: Accept and Decision from a closed thread with the same key are not counted in the new thread | L | M4 |
| AT-05 | Human rejects | I `negotiate.bats`: Accept, then Escalate; intents unchanged; Pending action `settle` | R round 3 | M4 |
| AT-06 | Conflict on a foreign API | U `compare.bats`: `blocked_services` = `used_by`; I `hook.bats`: `frontend` denied, `user-service` silent for the consumer | L | L2, M3 |
| AT-07 | Two local sessions | I `watcher.bats`: two watchers, one Feature lock; both states have the Conflict; only the owner writes | L | M2 |
| AT-08 | Watcher restart | I `watcher.bats`: stop in `proposed`; new watcher restores the Conflict and Pending action and reports it | L | M2 |
| AT-09 | Network loss | I `watcher.bats` + `hook.bats`: fault `offline`; Known conflicts still deny; push denied | L (fault by invalid host) | M2, M3 |
| AT-10 | Branch switch | I `hook.bats`: after a switch the old feature's state is not used; fallback check runs | L | M3 |
| AT-11 | Three features | U `compare.bats`: an Agreement of A and B that touches C gives a new pair A–C | L | L2 |
| AT-12 | Assignee removed | I `scan.bats`: issue without assignee, intent still in the scan | L | M1 |
| AT-13 | First publish | U `hook.bats`: `decrossing intent publish` on a feature branch without intent is silent | L | M3 |
| AT-14 | Push | I `hook.bats`: Conflict only in another service of the feature still denies push | L | M3 |
| AT-15 | Umbrella | I `check.bats`: root on `develop`, submodule on the feature branch; feature found | L, R round 3 | M2 |
| AT-16 | Feature in another group | I `check.bats`: `scope.projects` project and group project conflict | L | M2 |
| AT-17 | No access to a source | I `scan.bats`: fault 403 on one source -> `no_access`; I `hook.bats`: push denied | R stage 2 | M1, M3 |
| AT-18 | Escalate | I `watcher.bats`: escalated thread, five Full scans, no Ready, no new thread, no new Proposal accepted | L | M2 |
| AT-19 | Partially applied Agreement | I `negotiate.bats`: side A applied, side B crashed; restart gives `apply_decision`; apply without new negotiation | L | M4 |
| AT-20 | Stale Proposal | U `protocol.bats`: intent version changed before both Decisions -> state `negotiating`, Accept invalid | L | M4 |
| AT-21 | Start without network | I `watcher.bats`: offline start uses the Known conflicts file; a feature without the file is denied | L | M2 |
| AT-22 | Incomplete scan | I `scan.bats` + `watcher.bats`: one 503 of ~185 requests; Known conflict stays; `last_full_scan_at` unchanged | L | M1, M2 |
| AT-23 | Parallel poll | U `state.bats`: an older Full scan result does not remove an intent or Conflict that the quick poll found later | – | M2 |
| AT-24 | Missing Notify | I `negotiate.bats`: thread without Notify; next complete scan creates it | L | M4 |
| AT-25 | Feature transfer | I `commands.bats`: new author publish refused until the old author releases; then one active intent of the new author | L | L6 |
| AT-26 | Several consumers | U `compare.bats`: owner with two Agreements on one resource; each pair matches only its own | L | L2 |
| AT-27 | Abandoned Feature lock | U `lock.bats`: two parallel `lock_acquire` on an abandoned lock both fail; `lock_unlock` removes it once | – | L3 |
| AT-28 | First publish without `--issue` | I `commands.bats`: exit 6, no note written, even when the branch number matches an issue | L | L6 |
| AT-29 | Branch switch during a Conflict | U `hook.bats`: `git switch other` silent in a blocked repository; I: new repository state computed | L | M3 |
| AT-04a | Resolved thread (M0 finding, extra test) | U `protocol.bats` + I `negotiate.bats`: a human resolves and then unresolves the thread; `updated_at` and `last_edited_at` of every note change, `last_edited_by` stays `null`; all messages stay valid. An edited note (`last_edited_by` set) is invalid | L | M4 |
| AT-30 | Same author for two features | U `protocol.bats`: one author, two senders; sides come from `sender` | L (stage 1 is one account) | M4 |
| AT-31 | Unknown `schema_version` | U `intent.bats` + I `scan.bats`: `schema_version: 2` -> broken, scan incomplete | L | L3, M1 |
| AT-32 | Notify, then restart without network | I `watcher.bats` | L | M2 |
| AT-33 | Decision applied by one side | U `check.bats`: no Overlap, other side `apply_decision` still blocks | L | M2 |
| AT-34 | Crash between plan and intent | I `negotiate.bats`: `decision apply` twice; second run `nothing_to_do`, no extra write | L | M4 |
| AT-35 | Same Conflict key days later | U `protocol.bats` + I `negotiate.bats`: closed thread not reused; new thread created | L | M4 |
| AT-36 | Two Decisions on one intent | U `intent.bats`: ops status `conflict`; I `negotiate.bats`: Escalate `apply_conflict`, intent unchanged | L | L3, M4 |
| AT-37 | Feature lock at first publish | I `commands.bats`: lock taken by `--issue` before the note is written; publish passes | L | L6 |
| AT-38 | Two sessions, old scan | I `watcher.bats`: follower's scan never writes the Known conflicts file | L | M2 |
| AT-39 | Change of own intent | U `hook.bats`: `checked_intent` older than `intent_version` -> deny; `publishing` set -> deny | L | M3 |

Extra tests from the contract review (not acceptance scenarios; same owners):

| ID | Test | Owner |
|---|---|---|
| RV-01 | U `protocol.bats`: one side applies after both Decisions; replay still gives `decided`, the other side keeps `apply_decision` | M4 |
| RV-02 | U `protocol.bats`: Closed in `decided` with an operation not `done` is invalid | M4 |
| RV-03 | U `state.bats`: watcher update and publish update of one Known conflicts file at the same time; no conflict and no `publishing` lost | M2 |
| RV-04 | I `watcher.bats`: owner session ends; the follower takes the Feature lock in its next loop and reports Pending actions | M2 |
| RV-05 | I `hook.bats`: offline, repo in Scope snapshot, Known conflicts file found by remote and branch -> denied; repo not in snapshot -> denied with "cannot check offline" | M3 |
| RV-06 | U `hook.bats`: `git diff > f`, `decrossing status > f`, `git log \| tee f` in a blocked repository are denied | M3 |
| RV-07 | U `hook.bats`: `git checkout src/x.java` in a blocked repository is denied; `git checkout <existing branch>` passes | M3 |
| RV-08 | U `hook.bats`: an internal error (jq missing from `PATH`) denies an Edit and a push | M3 |
| RV-09 | I `check.bats`: hook fallback with a complete scan clears `never_checked` in its result without a watcher | M2 |
| RV-10 | I `scan.bats`: intent note on a confidential issue -> broken `confidential`, scan incomplete; 404 on the own issue in the quick poll -> `no_access` | M1 |

| RV-11 | R runbook (M5, PoC item): does a `!` command in the prompt pass through PreToolUse? Record the result; if yes, the user pauses only in a terminal | M5 |
| RV-12 | U `hook.bats`: `decrossing config set paused true` from the Bash tool is denied with the human-only reason; `config set paused false` passes; Write to `DECROSSING_HOME/sessions/<sid>.yaml` is denied | M3 |
| RV-13 | U `hook.bats`: UserPromptSubmit prints one line with the count when `notices.unread > 0`; silent at 0, when paused, and when `state.json` is stale; the line has no conflict id and no peer text | M3 |
| RV-14 | I `watcher.bats`: events raise `notices.unread`; `decrossing status` resets it to 0 | M2 |
| RV-15 | L (M5): create a thread with two notes; query `note(id){ lastEditedBy { username } lastEditedAt createdAt }` for both; resolve the discussion (`PUT …/discussions/<id>?resolved=true`); query again; edit the body of note 2; query again; unresolve; query again. Expected: `lastEditedBy` is `null` for both notes after creation and after the resolve; after the edit it is the editor for note 2 only; the unresolve changes neither. `lastEditedAt` changes on the resolve (recorded, not used) | M5 |
| RV-16 | U `hook.bats` (S3e F1): in a repository with a Known conflict, deny with the 4a reason: `/tmp/e/decrossing status` gives the repository check (deny), and these give protection change: `PATH=/tmp/e decrossing status`, `BASH_ENV=/tmp/e.sh decrossing status`, `DECROSSING_GLAB=/tmp/g decrossing check`, `env DECROSSING_HOME=/tmp/h decrossing status`, `DECROSSING_TEAM_CONFIG=/tmp/t.yaml decrossing watcher start`, `decrossing watcher run --session s1`, `export PATH=/tmp/e:$PATH; decrossing status`, `decrossing() { :; }; decrossing status`. Still allowed: `decrossing status`, `${CLAUDE_PLUGIN_ROOT}/bin/decrossing status`, `export PATH=/x:$PATH; npm test` in a repository without features. I `watcher.bats`: a second `watcher run` for a session with a live watcher exits 0 and writes nothing | M3 (hook), M2 (watcher) |
| RV-17 | U `hook.bats` (S3e F2): with `CLAUDE_PLUGIN_ROOT` outside any repository, Edit on `$CLAUDE_PLUGIN_ROOT/decrossing.yaml` and on `$CLAUDE_PLUGIN_ROOT/lib/hook.sh`, Write on the `DECROSSING_TEAM_CONFIG` file, and `cp x <literal plugin root>/decrossing.yaml` are denied with the plugin-files reason; the same through a symlink to the plugin root | M3 |
| RV-18 | U `hook.bats` (S3e F4): in a repository without features, `ln -t ../fe a`, `rsync -a src/ ../fe/ --exclude x` and `ln -s ../fe/x` check `fe` (deny when `fe` has a Known conflict) | M3 |
| RV-19 | U `degraded.bats` (S3e F3), both the jq and the sed read: deny with the reduced-mode files reason a Write of `paused: true` to `$DECROSSING_HOME/sessions/<sid>.yaml`, an Edit under `CLAUDE_PLUGIN_ROOT`, and Bash `echo paused: true >> s1.yaml` with `cwd` under `DECROSSING_HOME`, also from a repository on a branch that is not a feature branch; deny `git status \nrm -rf src` (real newline) and `git status \\` on a feature branch; `git status` and `git log -p` stay allowed | L1 |
| RV-20 | U `degraded.bats` (S3e F5): on a feature branch `git checkout x.txt` and `git checkout main` are denied; `git switch main` is allowed | L1 |

PoC readiness criteria:

| Criterion | Tests |
|---|---|
| Inbox socket | AT-01, runbook rounds in CLI and Desktop |
| Hook | AT-06, AT-09, AT-10, AT-13, AT-14, AT-29, AT-39 |
| Umbrella | AT-15 |
| Recovery | AT-08, AT-19, AT-21, AT-22, AT-32, AT-34 |
| Speed | `tests/live/speed.bats`: Full scan of the run Scope and a push check; time printed and checked against 60 s (push check) and the hook limit of 120 s |

The runbook `tests/live/runbook.md` (owner M5) follows test-task.md rounds 0–7 with real Claude sessions and records the result of each round.
