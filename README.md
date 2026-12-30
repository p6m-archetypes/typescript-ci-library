# typescript-ci-library

The GitHub Actions workflows every TypeScript service archetype renders: `build.yaml`, the one pipeline
for pull requests, merges to `main` and manual releases, and `promote.yaml`, the manual promotion
of a release to an environment. Changes land on `main` through a reviewed pull request (SOC 2
change management), and a release moves the `v1` tag that archetypes consume.

## Proofs

The rules the rendered workflows follow are specified in
[docs/design/workflows.md](docs/design/workflows.md), one claim per rule. The Prova proofs in
[proofs/](proofs/) render this library and check each claim: the files rendered, actionlint with
shellcheck, major-version action tags, Node 24 action majors, every input passed against the
called action's own `action.yml`, the pnpm toolchain steps, the pipeline's CI-parity shape and the
multi-arch manifest step. Run `prova` from the repository root; the Proofs workflow runs the same
suite on every pull request, then `prova attest` and `prova specs backfill`.
