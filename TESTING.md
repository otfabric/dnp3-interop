# Testing

What this repository tests, with which command, and where it runs. The
targets are in the [Makefile](Makefile) (`make help`); `make ci` runs the
local gate. Everything that needs a tool beyond Docker, jq and Python runs it
in a container pinned by digest (`tooling` in [versions.yaml](versions.yaml)).

What the results say about the reference stacks is in
[docs/COMPATIBILITY.md](docs/COMPATIBILITY.md) and
[COVERAGE.md](COVERAGE.md). None of it is a statement about a library that
consumes the images, and none of it is a certification.

## Layers

| Layer | Command | What it checks |
|-------|---------|----------------|
| Pins | `make validate` (`scripts/check-versions.sh`) | versions.yaml agrees with the Dockerfiles, `go.mod`/`go.sum`, `requirements.txt` and the Makefile: upstream versions and revisions, source hashes, base image digests and their users, Debian snapshot and package versions, tooling images, published adapters, and a named engine for every role of every implementation, counted per role |
| Release notes, known bugs | `make validate` | RELEASE.md has the notes of `interop_version`; with `GH_TOKEN`, every issue of [tests/known-bugs.tsv](tests/known-bugs.tsv) is still open (`scripts/check-known-bugs.sh`) |
| Fixtures | `make validate` | Every fixture against its schema and the cross-field rules (`scripts/validate-fixtures.py`) |
| Python scripts | `make validate` | Unit tests of `scripts/test_*.py` (the interop-result-v1 writer and judge) |
| Shell scripts | `make test-scripts` | Bats tests of `scripts/lib.sh`, `scripts/check-versions.sh` (each pin changed one at a time) and `scripts/check-known-bugs.sh` |
| Lint | `make lint` | shellcheck, hadolint, ruff and bandit |
| Go adapters | `make test-go`, `make fuzz`, `make vulncheck` | `go vet` and the tests of `adapters/dscsystems`, `adapters/cbsigma` and `own/go-dnp3`, the seeds of their fuzz targets (`make fuzz` runs each target for `FUZZTIME`), govulncheck of each module |
| Contract | `make smoke` (`scripts/smoke.sh`) | Per image: the capability document, usage errors (exit 2) for bad input, for every operation the image does not list and every flag of a feature it declares false, fixtures it cannot serve (exit 4), a connection that fails (exit 3), a result that JSON cannot carry (exit 1, against `scripts/nan-outstation.py`), the server's events and a clean stop |
| Cross-stack | `make interop`, `make features` (`scripts/interop.sh`, `scripts/features.sh`) | Every master against every outstation on the baseline and the dnp3py fixture, then the features of the contract (1.1 onwards) where both sides declare them; cases in [tests/cases.tsv](tests/cases.tsv) and [tests/cases-dnp3py.tsv](tests/cases-dnp3py.tsv) |
| Documents | `make documents` | The self-tests above, keeping every document, validated against [schemas/](schemas/); writes `reports/results.json` (interop-result-v1) |
| Candidates | `make candidate-<adapter> CANDIDATE_VERSION=…` | A newer upstream release, built and self-tested before its pin moves |

## Outcomes

A check passes, fails, or is a known difference: an entry of
[tests/known-bugs.tsv](tests/known-bugs.tsv), with the upstream issue that
reports it. A known difference is never counted as a pass. A run fails on a
failure, on a known bug that no longer reproduces (its entry is stale), and
on a run that passed nothing (`scripts/interop_result.py`).

## Where it runs

| Workflow | When | What |
|----------|------|------|
| CI (`ci.yml`, called by `pr.yml`) | Every pull request, nightly | `make test-scripts lint`, the Go tests, 20 s of fuzzing per target, govulncheck, then on native amd64 and arm64 runners: build every image, `make documents` |
| Policy (`policy.yml`) | Pull requests, pushes to main | The otfabric/engineering policy checker at the pinned version |
| Upstream (`upstream.yml`) | Daily | The latest release of every stack and base image; a pin that is behind is built and self-tested as a candidate |
| Release qualification (`qualify.yml`) | After each release, or by hand | The smoke and cross-stack self-tests again against the published images, on both architectures; a Trivy scan and SBOMs. The compatibility report and each architecture's `results-<arch>.json` are attached to the release |
| Own stack (`own-go-dnp3.yml`) | By hand | OT Fabric's own image against the references of the latest release; not independent evidence (own/go-dnp3/README.md) |

## Before a release

Besides CI: static analysis of the Go modules with the `sast` target of the
otfabric/engineering Makefile, run in that repository for each nested module,
whose results are kept outside this repository (SECURITY.md); a finding is
fixed in the code, not suppressed.

## Not tested here

- Malformed frames, wrong CRCs and timer boundaries: a reference
  implementation is a correct peer, not a fault injector (COVERAGE.md).
- The dnp3c runner (`make image-dnp3c`) is built in CI, but its procedure
  runs against a device under test that this repository does not have
  (docs/CONFORMANCE.md).
- The Triangle MicroWorks adapter is on hold; nothing is built.
