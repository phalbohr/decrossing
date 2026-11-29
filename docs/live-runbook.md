# Live runbook: steps that need a human

The automated live suite (`tests/run-live`, files in `tests/live/`) covers every scenario that one account on one computer can run without a person. This runbook lists the rest. Each step has the exact action and the expected result. Record the result next to each step when you run it.

Setup for all steps:

1. A sandbox GitLab group that only you may change. Put its path in `tests/live/.env` as `DECROSSING_SANDBOX_GROUP=<path>` (the file is in `.gitignore`).
2. Projects `user-service`, `inventory-service`, `frontend`, `umbrella` in the group, with issues as in `test-task.md` (the automated suite resets all notes of these issues before and after each test).
3. A checkout of each project on the feature branch of its issue (`1-change-user-roles`, `1-user-roles-card`, ...), remote `origin` pointing to the group project.
4. A team file with `scope.groups: [<sandbox group>]`, set in `DECROSSING_TEAM_CONFIG`, or edit `decrossing.yaml`.
5. Install the plugin: `claude --plugin-dir <this checkout>` (CLI) or add the checkout as a local plugin in Claude Code Desktop.

## 1. Inbox socket, Desktop receiver (AT-01, readiness criterion "Inbox socket")

Why a human: the socket delivery was verified headless only (M0b). The Desktop app and an interactive CLI session are not scriptable.

1. Start Claude Code Desktop in the checkout of `frontend` (branch `1-user-roles-card`). Wait until the session is idle (the prompt is empty).
2. In a terminal run the CLI for `user-service#1` and `frontend#1`: `decrossing intent publish --issue user-service#1 --file tests/fixtures/intents/user-service-1.yaml` in the `user-service` checkout, then the same for `frontend#1` with `frontend-1.yaml` in the `frontend` checkout.
3. Expected: within about 10 s the idle Desktop session starts a turn by itself. The first line it sees is `decrossing: state changed (CONFLICT_DETECTED, feature frontend#1, conflict conf-...); run `decrossing status``. It has no resource names and no note text.
4. Repeat while the session is busy (ask it to run a long task, for example `sleep 40` in the Bash tool). Expected: the notice arrives after the current tool call or turn and does not interrupt it.
5. Set `"crossSessionInbound": "hold"` in the project settings and repeat step 2. Expected: no new turn; the hook still blocks Edit; `decrossing wait` (run in the background by the skill) returns the line; the next user prompt shows `decrossing: N unread notices; run decrossing conflicts show`.
6. Pass criteria: busy and idle delivery in Desktop and in the CLI, and the fallback paths in step 5.

## 2. `/clear` and resume (AT-01, SessionStart)

1. In an interactive session with a running watcher (`ls ~/.decrossing/run/` shows the session id) type `/clear`.
2. Expected: a new session id, a new `run/<new id>.json`, the old watcher exits within about 3 loops (3 x `DECROSSING_TICK`) and releases its Feature locks; the new watcher takes the locks and reports `PENDING_ACTION` for the open conflicts again.
3. Resume the old session with `claude --resume`. Expected: a new watcher starts; no duplicate watcher for a live session.

## 3. `ExitPlanMode` hook (PoC item 3)

1. Use a project settings file with a `PreToolUse` hook for matcher `ExitPlanMode` that appends the stdin to a file: `{"hooks":{"PreToolUse":[{"matcher":"ExitPlanMode","hooks":[{"type":"command","command":"cat >> /tmp/exitplan.json"}]}]}}`.
2. Start `claude`, press Shift+Tab until plan mode, ask for a plan of any small change, approve the plan.
3. Expected result to record: does the file get a line? Which keys has `tool_input` (`plan`, `planFilePath`)? Headless `claude -p` has no `ExitPlanMode` tool, so only this interactive run answers the question.
4. If the hook does not fire, the design uses the plan file write (`PreToolUse` on `Write` fires in plan mode) as the trigger.

## 4. `!` command versus PreToolUse (RV-11)

1. In a blocked repository type in the prompt: `!echo test > x.txt` and, in a session with no conflict, `!decrossing config set paused true` (do this only in a throw-away session).
2. Expected to record: does the hook run for `!` commands (a deny reason appears) or not? If not, the user can pause only in a terminal, and the skill must say so.

## 5. Two accounts, two computers (stage 2 of test-task.md)

Needs: developer A and developer B, each with a GitLab account that is a member of the sandbox group, each on a own computer.

| Check | How | Expected |
|---|---|---|
| Foreign note in a thread | A writes `<!-- decross:accept -->` by hand in a thread where B answers | The script ignores it (`author_not_intent_author`); the thread record lists it as ignored |
| Different rights | Remove B's access to one project of the group for a moment | B's connection is `no_access`; push is denied |
| Two machines, one feature | A and B open sessions on the same feature | Known limit: the Feature lock is local; record the real behavior |
| Settle myself between two people | Round 3 of the test task through a call: Escalate, first manual Decision by one side, second by the other | Decisions apply on both sides, intents updated, thread `decided`, then closed |
| Delay between machines | Rounds 1 and 2 | Conflict notice within about 10 s, answer in the thread within about 5 s |
| Maintainer edits another user's note | A Maintainer edits or deletes a note of the other user (REST `PUT`/`DELETE`) | Record the HTTP status; then the emergency order of the design |

## 6. Real model negotiation (round 0 to 7 of test-task.md)

The automated suite uses artificial intents and `decrossing msg`. With a model:

1. Give each session the issue text only (no mention of decrossing).
2. Expected: the model plans, publishes an intent (`decrossing intent publish`), the hook blocks conflicting edits, the model negotiates through `decrossing msg` and the skill rules, the human confirms Decisions, `decrossing decision apply` runs after the plan update.
3. Record per round: time to the first notice, number of model turns, any refusal text of the hook that confused the model.

## Reset

`tests/live/reset.bash` removes every note that is not a system note from all open issues of the sandbox group projects (it only talks to paths inside the group). Run it after a manual session.
