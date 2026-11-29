# Eventual consistency, no distributed locks

decrossing prevents most conflicts, but it does not lock resources atomically across computers. Between the publish of an intent and the signal to the other session there is a window of some seconds, and two sessions can pass the pre-push check at the same time. We accept this residual risk: a distributed lock needs a server (see ADR-0001), and the window is too small to justify one.

## Consequences

- A session first writes its own intent and then reads the others. Of two features that start at the same time, at least the later one always sees the earlier one.
- A fresh full scan before `git push` and before MR creation makes the window smaller, but does not close it.
