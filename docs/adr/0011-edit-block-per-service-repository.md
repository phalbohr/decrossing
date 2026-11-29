# The Edit block covers the repositories of contested services

During a Conflict the hook blocks edits only in the repositories where the feature writes code for a contested resource: the owner service's repository for `owns`, and the `used_by` repositories for `uses`. Claude continues the independent parts of the feature during the negotiation. In a blocked repository `Bash` is blocked too, except decrossing scripts, read-only `git` commands and branch switches, because `sed`, heredocs or `glab api` would otherwise bypass the hook.

## Considered Options

- **Block the whole session**: it stops independent work for the length of a negotiation. It stays as a fallback team setting.
- **Lock files or classes**: a conflict is a contract, not a file; file locks give false alarms on shared classes.

## Consequences

- Inside a repository the block is coarse: all edits stop, not only those on the contested resource.
- The hook is not a sandbox. It stops accidental edits, not an intentional bypass.
