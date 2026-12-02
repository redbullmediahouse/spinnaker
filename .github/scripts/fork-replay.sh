#!/usr/bin/env bash
# Moves our patch stack onto the next upstream release (DPSCPM-664). Runs from main of the fork.
#
# 1. Find the first upstream tag spinnaker-release-<v> that is newer than the highest rb/<v> branch.
# 2. Replay the patches of that previous rb branch onto the tag in a local branch replay/<v>. A patch is
#    skipped when every upstream PR it names is already in the new tag, and empty picks are dropped.
# 3. Only if every pick applies: push rb/<v> (the bare tag, the PR base) and replay/<v>, open the PR
#    replay/<v> -> rb/<v> and start the build. A conflict fails the run and names the commit; nothing is pushed,
#    so the next run tries the same version again.
#
# Never force-pushes, never merges.
#
# Environment: GH_TOKEN (token that can push, open PRs and dispatch), REPO (owner/name), DRY_RUN=true|false,
#              VERSION (optional, e.g. 2026.4.3: replay this version instead of the next one).
# Must run in a clone of the fork whose "origin" remote is allowed to push.
set -euo pipefail

REPO="${REPO:?REPO is required}"
DRY_RUN="${DRY_RUN:-false}"
VERSION="${VERSION:-}"
UPSTREAM_URL="${UPSTREAM_URL:-https://github.com/spinnaker/spinnaker.git}"
UPSTREAM_REPO="${UPSTREAM_REPO:-spinnaker/spinnaker}"
SUMMARY="${GITHUB_STEP_SUMMARY:-/dev/null}"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

log() { printf '%s\n' "$*"; }
summary() { printf '%s\n' "$*" >> "$SUMMARY"; }
fail() { echo "::error::$*"; summary "**Failed:** $*"; exit 1; }

semver_re='^[0-9]+\.[0-9]+\.[0-9]+$'

git config user.name "fork-replay"
git config user.email "fork-replay@users.noreply.github.com"

if ! git remote get-url upstream >/dev/null 2>&1; then
  git remote add upstream "$UPSTREAM_URL"
fi

# --- 1. Which version is next? ------------------------------------------------------------------------------
git ls-remote --tags --refs upstream 'refs/tags/spinnaker-release-*' \
  | sed 's|.*refs/tags/spinnaker-release-||' | grep -E "$semver_re" | sort -V > "$WORK/upstream-versions"
git ls-remote --heads origin 'refs/heads/rb/*' \
  | sed 's|.*refs/heads/rb/||' | grep -E "$semver_re" | sort -V > "$WORK/rb-versions"

[[ -s "$WORK/rb-versions" ]] || fail "No rb/<version> branch exists yet; cut the first one by hand (DPSCPM-663)."
old="$(tail -n 1 "$WORK/rb-versions")"

if [[ -n "$VERSION" ]]; then
  [[ "$VERSION" =~ $semver_re ]] || fail "version '$VERSION' is not <major>.<minor>.<patch>."
  grep -qx "$VERSION" "$WORK/upstream-versions" || fail "Upstream has no tag spinnaker-release-$VERSION."
  ! grep -qx "$VERSION" "$WORK/rb-versions" || fail "rb/$VERSION already exists."
  new="$VERSION"
else
  # Newest rb branch is the base, so only versions above it count. Older releases are not backfilled.
  new="$( { cat "$WORK/upstream-versions"; echo "$old"; } | sort -V | uniq | awk -v o="$old" 'f{print; exit} $0==o{f=1}')"
  if [[ -z "$new" ]]; then
    log "No upstream release newer than rb/$old. Nothing to do."
    summary "No upstream release newer than rb/$old. Nothing to do."
    exit 0
  fi
  if grep -qx "$new" "$WORK/rb-versions"; then
    log "rb/$new already exists. Nothing to do."
    summary "rb/$new already exists. Nothing to do."
    exit 0
  fi
fi
# The replay base is the highest existing rb branch below the new version.
base="$(grep -vx "$new" "$WORK/rb-versions" | { cat; echo "$new"; } | sort -V | awk -v n="$new" '$0==n{print p; exit} {p=$0}')"
[[ -n "$base" ]] || fail "No rb/<version> branch below $new to replay from."
log "Replaying rb/$base onto spinnaker-release-$new"
summary "### Replay rb/$base → spinnaker-release-$new"

# --- 2. Fetch what is needed -------------------------------------------------------------------------------
old_tag="refs/tags/spinnaker-release-$base"
new_tag="refs/tags/spinnaker-release-$new"
git fetch --quiet --no-tags --filter=blob:none upstream "+$old_tag:$old_tag" "+$new_tag:$new_tag"
git fetch --quiet --no-tags --filter=blob:none origin "+refs/heads/rb/$base:refs/remotes/origin/rb/$base"
git merge-base --is-ancestor "$old_tag" "refs/remotes/origin/rb/$base" \
  || fail "rb/$base is not based on spinnaker-release-$base."

git log --format=%s "$new_tag" > "$WORK/new-tag-subjects"

# A PR counts as released when upstream merged it AND the new tag has a commit with the PR's own title followed by
# " (#N)" (squash merge, backports add " (#M)" after it). The title check matters: the monorepo history contains
# commits of the old per-service repositories, so a bare "(#N)" can be a different, unrelated PR with the same
# number. Anything uncertain (API error, PR not merged, no matching commit) counts as not released, so the patch is
# kept and a human sees it in the PR.
pr_released() {
  local n="$1" title
  title="$(gh api "repos/$UPSTREAM_REPO/pulls/$n" --jq 'select(.merged_at != null) | .title' 2>/dev/null || true)"
  [[ -n "$title" ]] || return 1
  grep -qF -- "$title (#$n)" "$WORK/new-tag-subjects"
}

# --- 3. Decide per patch ----------------------------------------------------------------------------------
: > "$WORK/kept"
: > "$WORK/dropped"
while read -r sha; do
  subject="$(git log -1 --format=%s "$sha")"
  prs="$(git log -1 --format=%B "$sha" | grep -E '^Upstream:' | grep -oE 'pull/[0-9]+' | sed 's|pull/||' | sort -un || true)"
  if [[ -z "$prs" ]]; then
    printf '%s\t%s\tno upstream PR named in the message\n' "$sha" "$subject" >> "$WORK/kept"
    continue
  fi
  released=true
  for n in $prs; do
    pr_released "$n" || released=false
  done
  if [[ "$released" == true ]]; then
    printf '%s\t%s\talready in spinnaker-release-%s (PR %s)\n' "$sha" "$subject" "$new" "$(echo $prs | sed 's/ /, #/g; s/^/#/')" >> "$WORK/dropped"
  else
    printf '%s\t%s\tupstream PR %s not released yet\n' "$sha" "$subject" "$(echo $prs | sed 's/ /, #/g; s/^/#/')" >> "$WORK/kept"
  fi
done < <(git rev-list --reverse --no-merges "$old_tag..refs/remotes/origin/rb/$base")

# --- 4. Replay locally ------------------------------------------------------------------------------------
git checkout --quiet -B "replay/$new" "$new_tag"
while IFS=$'\t' read -r sha subject why; do
  [[ -n "$sha" ]] || continue
  if ! git cherry-pick -x --empty=drop "$sha" >/dev/null 2>&1; then
    git cherry-pick --abort >/dev/null 2>&1 || true
    fail "Conflict while replaying ${sha:0:10} \"$subject\" onto spinnaker-release-$new. Nothing was pushed."
  fi
done < "$WORK/kept"
ahead="$(git rev-list --count "$new_tag..HEAD")"

# What is left after empty picks were dropped.
{
  echo "Replay of rb/$base onto upstream spinnaker-release-$new (DPSCPM-664)."
  echo
  echo "Patches kept ($ahead commits on top of the tag):"
  if [[ -s "$WORK/kept" ]]; then
    while IFS=$'\t' read -r sha subject why; do echo "- ${sha:0:10} $subject ($why)"; done < "$WORK/kept"
  else
    echo "- none"
  fi
  echo
  echo "Patches dropped:"
  if [[ -s "$WORK/dropped" ]]; then
    while IFS=$'\t' read -r sha subject why; do echo "- ${sha:0:10} $subject ($why)"; done < "$WORK/dropped"
  else
    echo "- none"
  fi
  echo
  echo "Kept patches that turned out empty on the new tag are dropped by the pick itself, so the commit count above"
  echo "can be lower than the kept list. The build for this branch is started by the workflow."
} > "$WORK/pr-body.md"
cat "$WORK/pr-body.md" >> "$SUMMARY"

if [[ "$DRY_RUN" == "true" ]]; then
  log "Dry run: nothing pushed. Replay branch has $ahead commit(s) on top of $new_tag."
  cat "$WORK/pr-body.md"
  exit 0
fi

# --- 5. Publish -------------------------------------------------------------------------------------------
git ls-remote --exit-code --heads origin "refs/heads/replay/$new" >/dev/null 2>&1 \
  && fail "replay/$new already exists on the fork. Delete it or continue by hand." || true

git push --quiet origin "$new_tag^{commit}:refs/heads/rb/$new"
if [[ "$ahead" -eq 0 ]]; then
  log "Every patch is already upstream. rb/$new is the bare tag; no replay PR needed. Starting the build on rb/$new."
  summary "Every patch is already upstream: rb/$new is the bare tag, no PR."
  gh workflow run fork-build.yml --repo "$REPO" --ref main -f "ref=rb/$new"
  exit 0
fi
git push --quiet origin "replay/$new"
gh pr create --repo "$REPO" --base "rb/$new" --head "replay/$new" \
  --title "Replay patches onto spinnaker-release-$new" --body-file "$WORK/pr-body.md"
gh workflow run fork-build.yml --repo "$REPO" --ref main -f "ref=replay/$new"
# Merge commit, never squash: the patches must stay separate commits for the next replay. GitHub merges the PR once
# the required fork-build status is green; a failed build leaves it open. Only this PR gets auto-merge, bug-fix PRs
# are merged by a human. If the repository does not allow auto-merge yet, the PR just stays open.
if gh pr merge "replay/$new" --repo "$REPO" --auto --merge; then
  merge_note="Auto-merge is on: it merges when fork-build is green."
else
  merge_note="Could not enable auto-merge (repository setting allow_auto_merge?); merge the PR by hand."
  echo "::warning::$merge_note"
fi
summary "Pushed rb/$new and replay/$new, opened the PR and started fork-build for replay/$new. $merge_note"
