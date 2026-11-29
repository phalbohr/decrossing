# A watcher wakes the session; the hook reads only local state

Each session starts a background watcher process from the `SessionStart` hook. The watcher polls GitLab, writes the session state to a local file, and wakes Claude through the session's inbox socket with a short event. The `PreToolUse` hook reads only that local file, makes no network request and runs no model. So the Edit block does not depend on message delivery: a lost wake-up only delays the message, and the hook still blocks the next edit.

## Considered Options

- **Check only in the hook**: the Early feature learns about a Conflict only at its next edit, and Claude can write much code before that.
- **Check at `SessionStart`**: at session start Claude does not yet know what it will change.
- **Live dialogue between sessions without a registry**: it interrupts other work, uses the other user's limits, fails when the other session is closed, and opens a prompt injection path.
- **Skill and hooks in `.claude/settings.json` of each repository**: an MR in each service, copies drift, and from the root of an umbrella repository the submodules are not checked. A plugin's hooks work in any directory.

## Consequences

- The inbox socket message format is not documented and can change; all socket code is in one adapter module.
- If the PoC shows that the socket does not work, the fallback is a background `Bash` wait loop during negotiation, and Conflicts are found only by the hook.
