# Negotiation is pairwise only

One Negotiation thread holds exactly two features. When three features need one resource, there are two or three separate Conflicts, each with its own Conflict key and thread. Each intent change after an Agreement starts a full comparison with all active intents, so if the Agreement of A and B touches C, this shows as a new Conflict.

## Considered Options

- **One thread for three or more features**: pairwise threads are simpler, and the repeated comparison catches the interaction of Agreements.

## Consequences

- An owner with two consumers has two independent Agreements on one resource. A new Agreement with C does not change the Agreement with B.
