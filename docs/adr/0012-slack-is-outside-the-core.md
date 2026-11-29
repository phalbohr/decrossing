# Slack is outside the core

The decrossing core does not depend on Slack. Notifications in Slack can come later as an optional module that a script sends without the model: Conflict found, humans needed, Agreement applied. A failed send changes nothing, because GitLab is the source of truth. A team Slack trigger that wakes agents from a channel is a separate system that decrossing can use, but does not contain.

## Consequences

- If both exist, the Slack trigger must ignore messages with the decrossing prefix, or each notification wakes all agents in the channel.
