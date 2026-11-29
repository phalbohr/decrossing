# Only two relations: owns and uses

An intent knows only two relations of a feature to a resource: `owns` (creates or changes it) and `uses` (consumes it while another feature defines it). The result of a comparison is only "conflict" or "no conflict", without severity levels.

## Considered Options

- **Six operations (`creates`, `modifies`, `extends`, `removes`, `uses`, `refactors`)**: `refactors` does not change a contract, so it is not a resource of an intent. `extends` still needs a check and acts like `owns`. The matrix is larger and the outcomes are the same.
- **Severity levels (critical to info)**: with two relations there are in fact two outcomes. A trial run in `warn` mode measures the noise; if noise is a problem, we look at this again.
- **A dependency graph of resources**: for a small team an explicit `uses` is enough.
