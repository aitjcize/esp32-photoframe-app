# Agent instructions

## Tests come with every change

- Every change to code adds or updates tests in the same change, whenever the code can be tested at all. A bug fix comes with a test that fails without the fix; new or changed behavior comes with tests that pin it down.
- If the code can't run in a test as written (it needs hardware, the network or a platform SDK), move the logic that decides things into a function that can (plain inputs, injected dependencies) and test that.
- Tests never call real third-party services; use fakes and local test servers.
- Run the tests below, and the format check, before committing.

## Commands

- `make test`: Flutter unit and widget tests.
- `make coverage`: coverage.
- `make integration-test`: the integration flows in `integration_test/`.
- `make test-scripts`: the release scripts in `scripts/` (shellcheck and their tests).
- `make format-check`: dart format.
