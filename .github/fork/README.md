# Fork maintenance

This fork builds an unofficial Reaper image: an upstream 4.2.x release plus the patches below, until they
are released upstream. Everything under `.github/fork/` and `.github/workflows/fork-*.yml` belongs to the
fork and is never part of an upstream PR. Upstream PRs come from branches based on upstream `master`
(for example `feature/cluster-alias`), never from `phrl0/4.2`.

## Branches and tags

| Ref | Content |
| --- | --- |
| `phrl0/4.2` (default branch) | upstream release + the `[fork: CI]` commit + the patches; changed through PRs only |
| `phrl0/sync-4.2.x` | `phrl0/4.2` with a new upstream release merged in, opened by fork-sync |
| `4.2.x` | upstream release tags, pushed by fork-sync |
| `4.2.x-phrl0.N` | fork releases; never moved or deleted |

`git diff <upstream release> phrl0/4.2` shows everything the fork adds. `4.2.7-phrl0.0` is the CI commit
alone, a baseline that must behave like the official image.

## Workflows

| Workflow | Runs on | Does |
| --- | --- | --- |
| `fork-build.yml` | PRs into and pushes to `phrl0/4.2` | jar and unit tests, amd64 and arm64 images on GHCR, a smoke test on each architecture, Trivy report |
| `fork-release.yml` | tags `4.2.*-phrl0.*` | checks the tag, runs fork-build, waits for approval, copies the tested digest to Docker Hub, GitHub release |
| `fork-sync.yml` | daily | merge PR for a new upstream 4.2.x release, or an issue on conflict; issue when the upstream PR is merged, closed or conflicting |
| `fork-scan.yml` | weekly | Trivy scan of the latest released image, kept in one issue per release |

The upstream `ci.yaml` also runs on PRs, with the full integration suites. Its result is informative: the
fork workflows decide.

## Releasing

After the PR is merged into `phrl0/4.2`:

```
git fetch origin
git tag -a 4.2.7-phrl0.1 -m 4.2.7-phrl0.1 origin/phrl0/4.2
git push origin 4.2.7-phrl0.1
```

Approve the `dockerhub` deployment of the Fork release run. The GitHub release lists the digest to deploy;
use it by digest, as `docker.io/<namespace>/cassandra-reaper@sha256:...`.

## When a sync conflicts

fork-sync opens an issue with the conflicting files and the commands to merge locally. Push the
`phrl0/sync-4.2.x` branch and open the PR yourself; the next runs leave the branch alone.

## One-time setup

1. Settings → Actions → General: workflow permissions "Read repository contents", and require approval for
   workflows from outside collaborators.
2. Disable the upstream `check_pr_linked_issue.yaml` (Actions → workflow → Disable), which would fail the
   fork's own PRs.
3. Make `phrl0/4.2` the default branch: scheduled workflows only run from it.
4. Rulesets: `phrl0/4.2` changes through PRs with passing fork-build checks, merge commits allowed; tags
   `*-phrl0.*` can't be updated or deleted.
5. Environment `dockerhub`: you as required reviewer, secrets `DOCKERHUB_USERNAME` and `DOCKERHUB_TOKEN`
   (Docker Hub access token, Read & Write).
6. Repository variable `DOCKERHUB_REPOSITORY` (`<namespace>/cassandra-reaper`), and `UPSTREAM_PR` (the PR
   number) once the upstream PR is open.
7. Repository secret `SYNC_TOKEN`: fine-grained token for this repository only, read and write on Contents,
   Pull requests, Issues and Workflows. Note its expiry date.
8. Create the public Docker Hub repository, with a description saying the image is unofficial.

## Retiring the fork

Once an official release contains the patches, switch the deployment to the official image, disable the
fork workflows, and keep the tags and Docker Hub images for rollbacks.
