# Resources are keyed by their owner service

An intent records each resource under the service that defines it, not under the repository where the feature writes code. A frontend feature that calls `GET /users/{id}` records it under `user-service` with `uses`, and lists `frontend` in `used_by`. Without this, the comparison cannot match the frontend's use against another feature's `owns` in `user-service`.

## Consequences

- `used_by` tells which repositories get an Edit block for a `uses` entry. A `uses` entry without `used_by` blocks all repositories of the feature.
- When Claude is not sure which service owns a resource, it must find out (OpenAPI, base URL of the client) or ask the user. This is still an open question for the PoC.
