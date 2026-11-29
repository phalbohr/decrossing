# decrossing

decrossing finds an overlap between the plans of two features before the code is written. It stops the edits of both Claude Code sessions in the contested services and gives the resolution to the agents or to the humans.

## Language

### Features and intents

**Feature**:
A unit of work that one developer builds end to end, identified by its GitLab issue (project + IID). One feature has one branch name in all repositories it touches.
_Avoid_: Story, task, ticket, branch

**Intent**:
The list of resources that a feature changes or uses, published as a note on the feature's issue. A feature has at most one active intent.
_Avoid_: Plan, claim, reservation

**Release**:
The explicit act that marks an intent as released, so that its resources are free. Only the intent's author releases it; a merged MR or a closed session does not.
_Avoid_: Unlock, finish

### Resources and services

**Resource**:
A contract that more than one feature can touch: an endpoint, a table, an event, a frontend route or a shared type.
_Avoid_: File, class, artifact

**Service**:
A GitLab project in the Scope. It owns resources and is identified by its project name.
_Avoid_: Project, repository, microservice

**Owner service**:
The service that defines a resource. An intent records each resource under its owner service, not under the service where the feature writes code.

**owns**:
The relation of a feature to a resource that it creates or changes.

**uses**:
The relation of a feature to a resource that it only consumes, while another feature defines the contract.

**used_by**:
On a `uses` entry: the services where the feature writes the code that consumes the resource.

**Scope**:
The GitLab groups and projects whose issues and services take part in the check. The team sets it, and it is the same for all members.
_Avoid_: Workspace, organization

### Conflicts

**Overlap**:
A resource that two active intents both own, or that one owns and the other uses, without a matching Agreement for that pair.
_Avoid_: Intersection, collision, crossing

**Contested resource**:
A resource in an Overlap.

**Conflict**:
One occurrence of an Overlap between a pair of features, with its own Negotiation thread. It closes only when the pair's Overlap no longer equals its contested resources, no Apply decision remains for it, and a successful Full scan confirms this.
_Avoid_: Clash, collision

**Conflict key**:
The identity of a pair of features together with their sorted contested resources (`conflict_id`). Repeated Conflicts on the same resources share one key; any change in the contested resources, wider or narrower, gives a new key.

**Known conflict**:
A Conflict that a session keeps as unresolved until a successful Full scan confirms that it is resolved. An incomplete scan or a lost connection never removes a Known conflict.

**Full scan**:
A read of all active intents in the Scope. It is successful only when every page of every source is read and the state of every active intent is known.

**Early feature / Late feature**:
In a pair, the feature whose intent note was created first / later; on equal time, the lower note id is early.

**Agreement**:
An identical entry in the intents of both features of a pair that records a resource, its owner, its consumer, the Negotiation thread and the accepted proposal. A resource has one Agreement per pair.
_Avoid_: Deal, contract

### Negotiation

**Negotiation thread**:
The GitLab discussion on the Early feature's issue where the pair settles one Conflict. A message is valid only in its own thread.
_Avoid_: Chat, channel

**Proposer / Responder**:
The Early / Late feature of the pair in a Negotiation thread. The Proposer writes the proposal; the Responder accepts it or counters it.

**Decross with AI**:
The user's choice to let the two sessions negotiate the Conflict.

**Settle myself**:
The user's choice to resolve the Conflict with the other developer; the session then records the humans' resolution as a Decision.
_Avoid_: Manual mode

**Ready**:
A message that one side agrees to Decross with AI. Negotiation starts when both sides sent Ready.

**Proposal**:
A message from the Proposer with the Intent changes that remove the Overlap, based on specific versions of both intents.

**Counter**:
A message from the Responder with an alternative to the Proposal.

**Accept**:
A message from the Responder that the Proposal fits its plan.

**Decision**:
A message that a human confirmed the accepted Proposal, or, on the manual path, that records the humans' resolution. Intents change only after both sides sent a Decision for the same Proposal.

**Escalate**:
A message that returns the Conflict to the humans. The thread stays open and waits for Decisions; AI negotiation does not start again for this Conflict.

**Notify**:
A note on the Late feature's issue that points to the Negotiation thread of a Conflict.

**Closed**:
A note that ends a Conflict. A thread with Closed is never used again.

**Intent changes**:
The exact resource additions and removals for each feature of the pair that a Proposal or a manual Decision carries.

**Based on**:
The intent versions of both features that a Proposal was written against. If either intent changes before both Decisions, the Proposal is no longer valid.

**Sender**:
The feature on whose behalf a message is written. The side in a thread is the Sender, not the note author.

### Sessions

**Session**:
A Claude Code session that works on one or more features.

**Feature lock**:
The rule that one session leads a feature: only that session writes to GitLab for the feature and asks its user.
_Avoid_: Lock, session lock

**Pending action**:
A step that a feature must still do, derived from the thread and the intents: choose how to resolve, reply to a Proposal, confirm, or Apply decision.
_Avoid_: Queue, task

**Apply decision**:
The Pending action of a feature that has Decisions from both sides but has not yet written its Intent changes into its intent.

**Edit block**:
A refusal of edits in a repository of a feature. The causes are: a Known conflict in that service, an Apply decision, no published intent, a new intent version that is not yet checked, or a feature that this computer never checked.
_Avoid_: Lock
