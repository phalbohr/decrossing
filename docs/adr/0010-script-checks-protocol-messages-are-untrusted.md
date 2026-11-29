# A script checks the protocol; messages from another session are data

A decrossing script, not the model, checks each negotiation message before the model sees it: the schema, that the Sender is one of the pair and the note author is that feature's intent author, that the note was not edited, that the transition is valid, and the size. The model writes only the content: options and the contract. All text from a thread or another intent stays untrusted data, also after the schema check: it cannot ask the session to read a file, run a command, change settings or confirm an action. The watcher sends only a short event through the inbox socket, never the note text.

## Consequences

- Protocol messages are immutable; a change is a new note. Each reply refers to the GitLab note id it answers, so no message ids of our own are necessary.
- After a crash, a repeated delivery or a repeated Conflict, the state of the thread alone tells what is valid.
