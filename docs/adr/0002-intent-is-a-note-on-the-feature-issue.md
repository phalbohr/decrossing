# The intent is a note on the feature's issue

Each feature publishes its intent as one note with an `<!-- intent -->` marker on its own GitLab issue. Only the note's author edits it. The issue description does not change, because another tool syncs it from the developer's notes. A feature has at most one active intent note; two active notes on one issue are an error that the script reports, and it does not choose one.

## Considered Options

- **One shared issue with a description that all sessions edit**: two sessions overwrite one field and lose a write.
- **Draft MR as the place for the intent**: it needs a branch and an MR in each service before the work starts, and N requests to read.
- **An `intent` label on the issue**: it clutters the board.
- **The branch number as the feature identity**: IIDs repeat across projects (`frontend#51` and `user-service#51` can both exist), so the first publish names the issue explicitly.
