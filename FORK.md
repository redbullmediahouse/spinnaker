# Our fork of Spinnaker

This repository is the Red Bull fork of [spinnaker/spinnaker](https://github.com/spinnaker/spinnaker). We run
clouddriver, deck, echo, front50, gate, igor, orca and rosco from it: upstream release tags plus a small stack of
patches. Epic: DPSCPM-661. This file is the only documentation of the fork; the rest of the repository is upstream's.

## The short version

* Every release we run is an `rb/<version>` branch: the upstream tag `spinnaker-release-<version>` plus one commit per
  patch. Every patch has an upstream PR, linked in its commit message.
* A scheduled workflow (`fork-replay`) moves the patches onto each new upstream release, opens a PR, builds the images
  and merges the PR when the build is green.
* Images go to Google Artifact Registry as `<version>-rb.<n>`. They reach staging and production only when someone
  changes the pin in `configs-cloud-spin`.

## Branches

| Branch | What it is | Who changes it |
|---|---|---|
| `main` | Upstream plus our CI files (`.github/workflows/fork-*.yml`, `.github/scripts/fork-replay.sh`, `.github/repo-policies/`) and this guide. All workflows run from here. | PRs (1 review, code owner) |
| `rb/<version>` | Upstream tag `spinnaker-release-<version>` plus our patches. Carries **no** CI files. | PRs only; merge commit or rebase, never squash; no force push, no deletion (ruleset `rb-branches`) |
| `replay/<version>` | Temporary: the previous `rb/*` patches cherry-picked onto the new tag. Deleted after its PR merges. | The `fork-replay` workflow |

Why no squash on `rb/*`: the patches must stay separate commits. The next replay reads them one by one and drops the
ones upstream has shipped.

Why no CI files on `rb/*`: they stay a clean "upstream plus patches". The workflows live on `main` and check out the
ref they build.

## Patches

* One commit per patch, on top of the upstream tag.
* The commit message ends with a line `Upstream: https://github.com/spinnaker/spinnaker/pull/<n>` (several lines
  if one patch covers several PRs). The replay reads it: if the PR is merged **and** the new tag contains a commit
  with that PR's title followed by `(#<n>)`, the patch is dropped as already shipped. A patch without that line is
  always kept.
* No patch without an upstream PR. If it is a fix we need, send it upstream first (or at the same time).

## Images and tags

Registry: `europe-west1-docker.pkg.dev/rbmh-pf-spinapps-prod-mu/spinnaker/<service>` (Terraform:
`spin-cloud-terraform`, `main_gar.tf`; cleanup keeps the 10 most recent versions of each image, deletes tagged ones
older than 90 days).

| Built from | Tag | Meaning |
|---|---|---|
| `rb/<version>` or `replay/<version>` | `<version>-rb.<n>` | A release. `n` counts up per version, starting at 1. |
| any other ref (`main`, a feature branch) | `<ref>-<short sha>` | A snapshot to try something out. Never looks like a release. |

`fork-build` builds all eight services for one ref and publishes them under the same tag. Run it with
**Actions → Fork build → Run workflow**, or:

```bash
gh workflow run fork-build.yml --repo redbullmediahouse/spinnaker --ref main -f ref=rb/2026.4.3
```

Use `-f dry-run=true` to build without pushing. When it finishes it posts the commit status `fork-build` on the
built commit; `rb/*` PRs need that status to be green.

## What runs by itself: `fork-replay`

Weekdays at about 07:00 CET (and on demand: **Actions → Fork replay**, inputs `version` and `dry-run`).

1. Finds the first upstream release newer than the highest `rb/*` branch. None: it stops.
2. Replays that branch's patches onto the new tag in a local branch, dropping shipped patches (see Patches).
3. If every patch applies: pushes `rb/<new>` (the bare tag) and `replay/<new>`, opens the PR `replay/<new>` →
   `rb/<new>`, starts `fork-build` for `replay/<new>` and turns on auto-merge (merge commit).
4. When `fork-build` is green, GitHub merges the PR. A failed build leaves it open.
5. If a patch conflicts, the run fails and names the commit. Nothing is pushed, so the next run tries again.

It never force-pushes. It authenticates through the cloud platform bot (GitHub STS, trust policy
`.github/repo-policies/spinnaker-replay.sts.yaml`); that token is also what may create `rb/*` branches. It also
disables any upstream workflow that shows up on the fork, so only `fork-build` and `fork-replay` run.

## Deploying

The images go live only through `configs-cloud-spin`, in
`kustomize/overlays/staging/kustomization.yml` and `.../production/kustomization.yml`: one `newTag` for all eight
services.

1. Pin the new tag in the **staging** overlay (PR, merge to master applies it), verify.
2. Copy the same tag into the **production** overlay.
3. Rollback: put the previous tag back (revert the PR). Old tags stay in GAR (see Images and tags).

## Recipes

**A new bug fix of our own**
1. Open the PR upstream (or find the existing one).
2. Branch from the newest `rb/<version>`, commit the fix with an `Upstream: <PR url>` line.
3. Open a PR into that `rb/<version>`; run `fork-build` for your branch (it posts the required status).
   A human reviews and merges it (merge commit or rebase). Auto-merge is only for replay PRs.
4. Build `rb/<version>` again (`<version>-rb.<n+1>`) and pin it.

**Take an upstream PR we need before it is released**
Same as a bug fix: cherry-pick the upstream commits onto a branch from `rb/<version>` (`git cherry-pick -x`), add the
`Upstream:` line, PR into `rb/<version>`.

**A new upstream release came out** Nothing to do until the replay PR has merged. Then check the PR's lists of patches
kept and dropped, build `rb/<version>` if you want a tag that matches the branch (not required, see FAQ), and pin it.

**The replay failed with a conflict** The run names the commit. Resolve it by hand on a `replay/<version>` branch
cut from the new tag, with the earlier patches picked in the same order, and open the PR into `rb/<version>`. If you
cannot create `rb/<version>` yourself, ask the cloud platform team: only the bot may create `rb/*` (unverified
whether a normal push of a new `rb/*` branch is also blocked by the ruleset).

## FAQ

**Do I have to run `fork-build` after merging the replay PR?** No. The build of `replay/<version>` already
published `<version>-rb.1` with the same content as the merged branch; the merge does not change any file. A new build
of `rb/<version>` gives `<version>-rb.2`, whose image label points at a commit on the branch, which is only cosmetic.

**What if a replay PR stays open?** The next replay starts from the newest `rb/*` branch, which is then the bare
tag, and silently loses the patches. Merge or close-and-fix it before the next upstream release.

**Can I build `main` and try it in staging?** Yes: `fork-build` with `ref=main` gives `main-<short sha>`. Pin that in
the staging overlay only.

**Why are `rb/*` PRs allowed without review?** The ruleset requires only the green `fork-build` status, so auto-merge
works for replays. Bug-fix PRs should still get a human review before they merge.
