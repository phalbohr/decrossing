# The team defines the Scope; only the issue state filters it

The team defines the Scope in the plugin's team rules as groups (with subgroups), single projects and exclusions. The Scope is the same for all members, because a different Scope lets one session see a Conflict that the other does not. The only filter on issues is `state=opened`; whether an intent holds resources depends only on its own status.

## Considered Options

- **One GitLab group set in the code**: the team's projects are in different groups; an umbrella repository that works on the services is in another group than the services.
- **A whole group that also holds unrelated projects**: such projects are added one by one instead.
- **Filter by active sprint**: a sprint is a planning tool, not a sync tool. An issue that moves out of the sprint drops out of the check together with its intent while work on the branch continues.
- **Filter by assignee, auto-assign the issue**: a manually removed assignee would hide an active intent.

## Consequences

- Only projects between which the team allows to share architecture data go into the Scope, because a Negotiation thread is visible to all readers of the Early feature's project.
- If one source in the Scope is not readable, the session treats GitLab as unavailable, so that a member with fewer rights does not silently see fewer Conflicts.
