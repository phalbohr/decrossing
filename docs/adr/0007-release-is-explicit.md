# Release is explicit only

An intent frees its resources only when its author runs `decrossing release`. A merged MR, a closed session, a closed laptop or the end of the day do not free them. When all MRs of the branch are merged, the session asks its user whether to release.

## Considered Options

- **Automatic release by MR state**: some MRs of a feature may not exist yet, so the resources would become free too early.

## Consequences

- The team rule is: do not close an issue with an active intent before `decrossing release`. A closed issue drops out of the check together with its intent.
- When a feature moves to another developer, the old author releases and the new author publishes a new intent.
