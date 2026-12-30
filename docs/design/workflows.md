# The rendered workflows

typescript-ci-library renders the CI and release workflows every TypeScript service archetype ships. A change
here reaches every service generated after the library's `v1` tag moves, so the rules below are
checked against a render of the library itself, before release.

Each normative sentence carries a `<!-- claim: id -->` anchor. A proof in [proofs/](../../proofs/)
names the claims it proves with `covers`, and CI fails when a claim has no passing proof or a proof
has no claim.

## What renders

<!-- claim: renders-two-workflows -->
The library renders exactly two files: `.github/workflows/build.yaml`, the one pipeline for pull
requests, merges to `main` and manual releases, and `.github/workflows/promote.yaml`, the manual
promotion of a release to an environment. The project name fills `IMAGE_NAME` and
`APPLICATION_NAME` in both, and no template marker survives the render.

## Valid workflows

<!-- claim: actionlint-clean -->
Both rendered workflows pass actionlint, including its shellcheck pass over every `run:` script,
with one known exception: shellcheck's SC2086 on the `Assemble the multi-arch manifest` step, whose
`${SOURCES}` relies on word splitting to pass one argument per platform digest. Any other finding
fails, so a workflow GitHub would reject, an expression that names an unknown context, or a new
script that word splits by accident fails here instead of in a generated service's first run.

## The actions they call

<!-- claim: actions-on-major-tags -->
Every `uses:` names an action by `owner/repo@vN`, a floating major-version tag. A branch, a minor
tag or a missing ref fails, so a generated service never rides an action's development branch.

<!-- claim: node24-majors -->
The GitHub-authored actions are on their Node 24 majors or later: `actions/checkout@v5`,
`actions/upload-artifact@v6` and `actions/download-artifact@v7`. A slip back to a Node 20 major
fails.

<!-- claim: inputs-match-actions -->
Every input a step passes in `with:` is one the action declares in its `action.yml` at the tag
the step pins, and every input the action marks required with no default is passed. An action that
renames or removes an input fails this check before a generated service's build does.

<!-- claim: pnpm-toolchain-steps -->
The build job sets up Node and pnpm with `p6m-actions/js-pnpm-setup`, cuts the version with
`p6m-actions/js-pnpm-cut-tag` on `main` only, and builds with `p6m-actions/js-pnpm-build`, in that
order. The cut step is on `js-pnpm-cut-tag@v1`; the action's v2 major is not adopted here.

## The pipeline's shape

These are the CI-parity rules prova-p6m-standards holds on every rendered service, checked here
first so a library change can't break them downstream.

<!-- claim: one-build-per-change -->
The build workflow runs on pushes to `main` only, on pull requests, and on manual dispatch. A pull
request is built once, as its merge ref, and the push to `main` owns the release tail.

<!-- claim: native-platforms -->
A `platforms` job's `resolve` step picks the image platforms from the org variable
`P6M_IMAGE_PLATFORMS`, defaulting to `linux/amd64,linux/arm64`, and maps arm64 to the native
`ubuntu-24.04-arm` runner. The image job runs on the runner the matrix names, and no job sets up
qemu.

<!-- claim: release-is-the-pipeline -->
A manual release is the same pipeline at a chosen version level: `workflow_dispatch` takes a
`version-level` input with the options `patch`, `minor` and `major`, and the build job's cut-tag
step is passed `${{ inputs.version-level || 'patch' }}`.

## The multi-arch manifest

<!-- claim: manifest-needs-every-digest -->
The build's `Assemble the multi-arch manifest` step makes one source per platform digest file the
image jobs uploaded, and fails before it creates a manifest when it can't read those files. A
missing digest never publishes a manifest with no platforms under the version tag.
