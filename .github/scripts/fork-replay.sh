#!/usr/bin/env bash
# Moves our patch stack onto the next upstream release (DPSCPM-664). Runs from main of the fork.
#
# 1. Find the first upstream tag spinnaker-release-<v> that is newer than the highest rb/<v> branch.
# 2. Replay the patches of that previous rb branch onto the tag in a local branch replay/<v> with
#    git cherry-pick --empty=drop: a change upstream already shipped is empty on the new tag and drops out.
#    Nothing else decides what to keep; commit messages are not read.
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

# --- 3. Replay locally ------------------------------------------------------------------------------------
# One cherry-pick per commit of the old stack, oldest first. --empty=drop: a commit whose change the new tag already
# has comes out empty and is dropped. A conflict (for example upstream shipped our change with edits) stops the run.
git checkout --quiet -B "replay/$new" "$new_tag"
: > "$WORK/kept"
: > "$WORK/dropped"
while read -r sha; do
  subject="$(git log -1 --format=%s "$sha")"
  before="$(git rev-parse HEAD)"
  if ! git cherry-pick -x --empty=drop "$sha" >/dev/null 2>&1; then
    git cherry-pick --abort >/dev/null 2>&1 || true
    fail "Conflict while replaying ${sha:0:10} \"$subject\" onto spinnaker-release-$new. Nothing was pushed."
  fi
  if [[ "$(git rev-parse HEAD)" == "$before" ]]; then
    printf '%s\t%s\n' "$sha" "$subject" >> "$WORK/dropped"
  else
    printf '%s\t%s\n' "$sha" "$subject" >> "$WORK/kept"
  fi
done < <(git rev-list --reverse --no-merges "$old_tag..refs/remotes/origin/rb/$base")
ahead="$(git rev-list --count "$new_tag..HEAD")"

{
  echo "Replay of rb/$base onto upstream spinnaker-release-$new (DPSCPM-664)."
  echo
  echo "Patches kept ($ahead commits on top of the tag):"
  if [[ -s "$WORK/kept" ]]; then
    while IFS=$'\t' read -r sha subject; do echo "- ${sha:0:10} $subject"; done < "$WORK/kept"
  else
    echo "- none"
  fi
  echo
  echo "Patches dropped (empty on the new tag, so upstream already has the change):"
  if [[ -s "$WORK/dropped" ]]; then
    while IFS=$'\t' read -r sha subject; do echo "- ${sha:0:10} $subject"; done < "$WORK/dropped"
  else
    echo "- none"
  fi
  echo
  echo "The build for this branch is started by the workflow; the PR merges when it is green."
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
