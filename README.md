# jasp-actions

centralized location for custom jasp-actions

## Module PR checks

After a release containing `module-pr.yml` reaches `v1`, replace each module's
`remind-news.yml` with this caller in `.github/workflows/module-pr.yml`.

```yaml
name: Module PR checks
on:
  pull_request:
    types: [opened, reopened, synchronize, edited, labeled, unlabeled]
permissions:
  contents: read
jobs:
  check:
    uses: jasp-stats/jasp-actions/.github/workflows/module-pr.yml@v1
```

The job reads two Git trees and uses a pinned copy of the shared
[PR checker](https://github.com/jasp-stats/jasp-agent-instructions#readme).
It runs no module scripts, needs no R installation or repository secrets and
writes reminders to the job summary instead of posting comments. Update the
checker pin here after reviewing upstream changes. Test the pinned revision
with `python3 test-check-pr.py` in the instructions checkout.

Create the `ci-change` label in each pilot repository. Changes to workflows,
local actions and CODEOWNERS fail until a maintainer marks the PR with this
label. The check then lists the files for review. Labels persist across
pushes. Require code owner approval and dismiss stale reviews on new pushes
through branch rules. This check alone cannot prevent a job from starting.

A `fix/` branch, `fix:` title or `bug` label enables the patch reminder.
Reviewers decide whether the heuristics apply. A contributor can change a
module's caller, so review workflow edits too. Keep the legacy reusable
workflow until all callers migrate. Updating the shared tag alone cannot
change a module's event trigger.


## Shared R test setup

Unit tests and coverage both use `setup-r-test-env/action.yml`. Change R/package
installation, system dependencies, JAGS setup, cache settings, and jaspTools
setup there so the workflows stay aligned. The action accepts `r-version`,
`packages` (`lockfile` or `latest`), `needs-jags` (`true` or `false`),
`r-universe` and `jaspsyntax` (see below).
Common environment settings are exported through `GITHUB_ENV` and remain
available to the subsequent test or coverage steps. The caller supplies
`GITHUB_PAT`; the action does not accept or record credentials.

jaspTools imports [jaspSyntax](https://github.com/jasp-stats/jaspSyntax), which
has two branches: `development` (its default) goes with JASP development, and
`master` goes with the current JASP release and is what the
[jasp-stats R-universe](https://jasp-stats.r-universe.dev) builds. jaspTools brings
along jaspSyntax `development` (its `Remotes`). The action installs the jaspSyntax
the run uses in its own step, after the other R packages and jaspTools so that
neither pak, renv nor a cached library replaces it. It keeps the universe in the
`repos` of R, also when a module's `.Rprofile` activates renv. On Linux it also
installs `libopengl0` and `libegl1`, which jaspSyntax needs.

The JASP version the analyses run with, and where jaspSyntax comes from, is chosen
with two inputs, which the reusable unit-test workflow passes on as `r_universe` and
`jaspsyntax`. Without them (the default, on pushes, pull requests and the schedule)
the tests run with JASP development and jaspSyntax `development` from GitHub.

- `r-universe`: `true` runs with the current JASP release: the jaspSyntax of the
  R-universe, with `jaspTools::setupJaspTools(jaspVersion = "release")`, which takes
  the html files and data sets of the jasp-desktop commit its library was built
  from; `jaspsyntax` is then ignored. `false` installs jaspSyntax from GitHub, as
  named by `jaspsyntax`.
- `jaspsyntax`: `r-universe` is the same as `r-universe: true`. A jaspSyntax branch
  or commit (default `development`) runs with JASP development and that jaspSyntax,
  built in the job, e.g. the branch of a jaspSyntax pull request. Only its R code
  comes from that ref: the SyntaxInterface library is the release its `configure`
  points at, so jasp-desktop changes need a library build first. A tag with a
  [jaspSyntax release](https://github.com/jasp-stats/jaspSyntax/releases)
  (e.g. `v0.99.0.2`) runs with that JASP version: it is exported as
  `JASPTOOLS_JASP_VERSION`, so `jaspTools::setupJaspTools()` installs the jaspSyntax
  of that release and takes the html files and data sets of the jasp-desktop commit
  it was built from.

The reusable workflow's `r_universe` is a string, so a module passes a checkbox as
`format('{0}', inputs.r_universe)`, which is empty on events other than a manual run.
When `r-universe` is empty, the older inputs decide: `jasp-version` (`development`
or a release tag), `jaspsyntax` and `jaspsyntax-source` (`r-universe`, or `github`
for `development`).

With `jasp_release_job: true` the reusable unit-test workflow adds one job with the
current JASP release (ubuntu-latest, lockfile) to the JASP development jobs on every
platform, so a module also learns whether it still runs with the JASP that users
have. That job is only added when the run does not choose its JASP version or
jaspSyntax itself.

On macOS the lockfile setup checks that the packages linking to Boom (BoomSpikeSlab, bsts) load, and reinstalls
those that do not from CRAN: the Posit Package Manager binaries of these packages are built without Boom's library
and fail to load (`symbol not found in flat namespace '__ZN4BOOM9GlobalRng3rngE'`).

The workflows retain their own job matrices, schedule checks, unit tests,
environment artifacts, coverage calculation, and Codecov upload. Coverage
uses the same Linux/lockfile setup as unit tests, including installing JAGS
before setting up jaspTools when requested.

Both workflows use `$/setup-r-test-env` to load the setup action from the same
repository and commit as the reusable workflow. Modules can use `@v1` for the
current v1 release or reference a branch to test workflow changes before merging.

The older `setup-test-env` action remains available for existing callers; it
does not implement the current lockfile/latest-package setup.

## Unit-test environment records

`.github/workflows/unittests.yml` records and uploads the actual R environment
after `jaspTools::setupJaspTools()` and before running tests. Each matrix job
uploads `test-environment-<os>-R-<version>-<lockfile|latest>-attempt-<number>`,
including passing runs so that the last passing environment can be compared
with the first failing one. Separate attempt names preserve records on reruns.

Each artifact contains:

- `packages.csv`: the packages visible through `.libPaths()`, their installed
  versions, library paths, build information, repository, and GitHub remote
  references/commit SHAs when present. If multiple libraries contain the same
  package, only the first version that R would find is recorded.
- `metadata.csv`: key/value records with schema version `1`, UTC collection
  time, module commit, run ID/attempt, caller workflow reference/SHA, matrix
  configuration, R version/platform, and runner OS/architecture/image version.
- `session-info.txt`: `sessionInfo()` and `extSoftVersion()` for R's session
  and external library details. This is not a full system-package inventory.

Recording and uploading are non-blocking diagnostics; their failure does not
prevent tests or change the existing release-gating behavior. A dependency
installation or setup failure before recording will not produce an artifact.
The records use base R and do not install additional packages.
CSV fields should be read as strings (in R, `read.csv(..., colClasses = "character")`)
to preserve commit SHAs and run IDs exactly.

Artifacts expire after **30 days** by default. Callers can set
`environment_retention_days` under the reusable job's `with:` section, within
the repository's artifact retention limit. A dashboard consuming these records
should collect them before expiry and prune its own history to a bounded date
window; artifact expiry does not remove copies already stored by the dashboard.

## Update R wrappers

`.github/workflows/update-wrappers.yml` regenerates the R wrappers of a module (`R/<analysis>Wrapper.R`) and their help files (`man/*.Rd`) from its QML forms, and commits them when they changed. It installs [jaspSyntax](https://github.com/jasp-stats/jaspSyntax) `development` from GitHub (the `jaspsyntax_ref` input picks another ref, or `r-universe` for the jaspSyntax of the current JASP release from the [jasp-stats R-universe](https://jasp-stats.r-universe.dev)), with the pre-built SyntaxInterface library from its GitHub release, so nothing of JASP is built. Modules that do not set `hasWrappers: true` in `inst/Description.qml` are skipped.

Add this as `.github/workflows/update-wrappers.yml` to a module:

```yaml
name: Update R Wrappers

on:
  push:
    branches:
      - master
    paths: ['inst/qml/**', 'inst/Description.qml', '.github/workflows/update-wrappers.yml']
  workflow_dispatch:

jobs:
  update-wrappers:
    uses: jasp-stats/jasp-actions/.github/workflows/update-wrappers.yml@master
    secrets:
      PUSH_TOKEN: ${{ secrets.REPOS_KEY }}
    permissions:
      contents: write
```

`PUSH_TOKEN` must be allowed to push to the protected `master`; `REPOS_KEY` is the org token the translations already push with. It is only used for the push: the checkout uses the `GITHUB_TOKEN`, so with a bad token the wrappers are still generated and the run fails at the push, saying the token is expired or has no write access. Without `PUSH_TOKEN` the `GITHUB_TOKEN` is used, which cannot push to a protected branch. The commit carries `[skip ci]`, so it does not trigger the version bump or the unit tests again. The inputs `jaspsyntax_ref` and `syntaxinterface_release` pin the jaspSyntax version and the SyntaxInterface release.

A form may use the forms of another module through a relative import, like `import "../../../jaspDistributions"` in jaspLearnStats. Before generating, `update-wrappers/fetchImportedModules.sh` clones each such module that is missing from `jasp-stats` (default branch) and links its `inst/` folder at the imported path, which is where JASP finds the installed module.

To run it locally on a checkout, with jaspSyntax and roxygen2 installed: `Rscript update-wrappers/updateWrappers.R <module>` (run `bash update-wrappers/fetchImportedModules.sh <module>` first if its forms import another module).

## Generate the unit tests of JASP files

`.github/workflows/generate-example-tests.yml` makes a unit test for each analysis of the JASP files of a module whenever such a file is added or changed: in a pull request it adds the tests to that pull request, and on a push to `master` it proposes them in a pull request of its own. The tests are the ones `jaspTools::makeTestsFromExamples()` makes: one test file per JASP file, with a `test_that()` block per analysis that runs the R syntax of the analysis on the data of the file and compares its tables, HTML and plots with snapshots in `tests/testthat/_snaps`.

| JASP file | Test |
|---|---|
| `inst/examples/<name>.jasp` (Data Library) | `tests/testthat/test-library-<name>.R` |
| `tests/testthat/jaspfiles/verified/<name>.jasp` | `tests/testthat/test-verified-<name>.R` (only made when missing) |
| `tests/testthat/jaspfiles/other/<name>.jasp` | `tests/testthat/test-other-<name>.R` |

Add this as `.github/workflows/generate-example-tests.yml` to a module:

```yaml
name: Generate unit tests from JASP files

on:
  push:
    branches:
      - master
    paths: ['inst/examples/*.jasp', 'tests/testthat/jaspfiles/*/*.jasp', '.github/workflows/generate-example-tests.yml']
  pull_request:
    paths: ['inst/examples/*.jasp', 'tests/testthat/jaspfiles/*/*.jasp', '.github/workflows/generate-example-tests.yml']
  workflow_dispatch:
    inputs:
      files:
        description: 'JASP files to regenerate (relative to the module, comma-separated), or all. Empty: those that are out of date.'
        required: false
        default: ''

jobs:
  generate-example-tests:
    uses: jasp-stats/jasp-actions/.github/workflows/generate-example-tests.yml@master
    with:
      files: ${{ inputs.files }}
      # needs_JAGS: true   # for modules that need JAGS, as in their unit tests
    secrets:
      PUSH_TOKEN: ${{ secrets.REPOS_KEY }}
    permissions:
      contents: write
      pull-requests: write
```

and, for pull requests from forks, this as `.github/workflows/comment-example-tests.yml` (the name under `workflows` is the `name` of the file above):

```yaml
name: Comment unit tests from JASP files

# Only for pull requests from forks: their run of generate-example-tests.yml gets a read-only token, so it cannot push
# the generated tests to the pull request, nor comment. This workflow is started automatically when a run of
# generate-example-tests.yml completes (workflow_run, only from master), with write access, and comments the tests on
# the pull request as a patch to apply. It runs no code of the pull request. For other runs it is skipped.

on:
  workflow_run:
    workflows: ['Generate unit tests from JASP files']
    types: [completed]

jobs:
  comment-example-tests:
    uses: jasp-stats/jasp-actions/.github/workflows/comment-example-tests.yml@master
    permissions:
      actions: read
      pull-requests: write
```

What a run does:

- **What is out of date** is decided from the history, not from the diff of the push: a test is regenerated when it is missing, or when the last commit that changed its JASP file is not an ancestor of the last commit that changed the test. So a failed or cancelled run is caught up by the next one, and a test a developer regenerated in the same commit is left alone. This check runs first with only R and git; the full R setup (`setup-r-test-env`, lockfile packages, the module installed from the checkout) only runs when something is out of date. Pass `files: all` (or a list of files) to regenerate on demand.
- **Generating** runs each JASP file in its own R process with a time limit (`timeout_minutes`, default 30), since an analysis can crash R or never finish. A file that fails leaves nothing behind and makes the run fail after the pull request is made; the summary shows the error.
- **Snapshots**: the new test is run once, which writes its plots. With `accept: new` (default) the snapshots that had no reference yet are accepted with `jaspTools::applySnapshotReview()`, so a new test passes. A reference that changed is not accepted: its candidate (`*.new.*`) is committed for review with `jaspTools::reviewSnapshots()` on the pull request branch. `accept: all` accepts those too, `accept: none` nothing. The artifact `example-tests-attempt-<n>` holds `summary.md`, `results.json` and `snapshot-review.html`.
- **Removed JASP files**: a generated test whose JASP file is gone is removed with its snapshots. Tests without the "auto-generated" header (written by hand), tests that read their file elsewhere (older tests of `tests/testthat/jaspfiles/library/`) and existing verified tests are never changed.
- **In a pull request** the tests are added to the pull request itself, as a commit of `github-actions[bot]` on its branch, so they are reviewed and merged with the JASP files. The push needs no force: when the branch moved on in the meantime, the run of the new commits adds them. The run that commit starts (with `PUSH_TOKEN`) finds everything up to date and stops after the first check, so there is no loop; the unit tests of the module then run on the new tests.
- **In a pull request from a fork** the run gets a read-only token and no secrets, so it cannot push to the fork nor comment. It uploads the tests as `example-tests.patch` in its artifact, and `comment-example-tests.yml`, started by `workflow_run` when that run completes, comments on the pull request how to apply it (with the patch itself when it is small), and updates that comment once the tests are up to date. That workflow has write access, so it runs nothing of the pull request: it only reads the artifact, checks that it names the pull request of that run at that commit, and quotes the patch in a code block. If the author does not apply it, the run on `master` after the merge proposes the tests in its own pull request.
- **On a push to `master`** the pull request comes from `botExampleTests/<branch>` into the branch that was pushed. Each run replaces its commit with everything that is out of date at that moment, and updates the description with the summary; it is closed when nothing is out of date anymore. If someone else pushed to `botExampleTests/<branch>` (e.g. reviewed snapshots), the run does not overwrite it and comments on the pull request instead.

`PUSH_TOKEN` must be allowed to push branches and open pull requests. Without it the `GITHUB_TOKEN` is used: the repository then has to allow GitHub Actions to create pull requests (Settings > Actions > General), and neither the pull requests it opens nor the commits it pushes to a pull request start the unit-test workflows by themselves, so the checks of a pull request would not cover its new tests. The expected results are what the analyses give with the setup of the unit tests (Ubuntu, lockfile packages, JASP development); `jasp_version` and `jaspsyntax` choose another JASP version, as in the unit tests.

To run it locally on a checkout with its history, with jaspTools set up and the module installed: `Rscript generate-example-tests/generateExampleTests.R <module> <output dir>` (`DRY_RUN=true` only lists what is out of date; `FILES`, `SOURCES`, `ACCEPT` and `TIMEOUT_MINUTES` as the inputs above).
