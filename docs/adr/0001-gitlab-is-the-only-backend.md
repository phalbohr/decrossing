# GitLab is the only backend

decrossing has no server of its own. Intents, negotiation messages and the audit log are GitLab issue notes and discussions, and each session polls GitLab with `glab`. The team already has GitLab, every member already has an account with the correct access, and polling costs less than 3% of the per-user API limit.

## Considered Options

- **Own relay server or bridge with a tray app**: one more server and one more app to run, with no gain in speed over polling.
- **GitLab webhooks with a tunnel**: webhooks are available, but they save only seconds and need a tunnel and a permanent listener on each computer.
- **Claude Code cross-session messaging, agent teams, channels**: they work only for sessions of one OS user or one claude.ai account; the team has several accounts on several computers.
- **Third-party agent mail servers**: they need self-hosting, have no project boundary and no audit log.
- **Slack as the negotiation channel**: a Slack connector can read and write, but it cannot wake a session, so each check costs a model turn.
- **Login through OIDC or by email domain**: the GitLab account already gives organization, project and feature access.
