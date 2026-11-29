#!/usr/bin/env bash
#
# Licensed under the Apache License, Version 2.0 (the "License");
# you may not use this file except in compliance with the License.
# You may obtain a copy of the License at
#
#     http://www.apache.org/licenses/LICENSE-2.0
#
# Unless required by applicable law or agreed to in writing, software
# distributed under the License is distributed on an "AS IS" BASIS,
# WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
# See the License for the specific language governing permissions and
# limitations under the License.

# Fork only: keeps the fork branch on the latest upstream release of the series, and watches the upstream PR.
#
# - A new upstream release (4.2.x) is merged into a branch <suffix>/sync-4.2.x, which is pushed with the
#   release tag and proposed as a PR into the fork branch. A merge conflict opens an issue instead.
# - When UPSTREAM_PR is set, an issue is opened once the upstream PR is merged, closed or in conflict.
#
# Every step checks first whether its branch or issue already exists, so the script can run every day.
# Needs git, gh (GH_TOKEN) and a checkout whose origin is the fork.
set -euo pipefail
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

UPSTREAM_URL=${UPSTREAM_URL:-https://github.com/$UPSTREAM_REPO.git}

issue_exists() { # TITLE [open|all]
  local titles
  # read the whole answer first: with pipefail, grep -q closing the pipe early would read as "no issue"
  titles=$(gh issue list --state "${2:-open}" --limit 200 --search "in:title \"$1\"" --json title --jq '.[].title') ||
    fail "couldn't list the issues"
  grep -Fxq -- "$1" <<<"$titles"
}

open_issue() { # TITLE BODY [open|all]: creates the issue unless one with this title exists in that state
  if issue_exists "$1" "${3:-open}"; then
    echo "issue already exists: $1"
  else
    gh issue create --title "$1" --body "$2"
  fi
}

sync_release() {
  local tag=$1 head=$2 base=$3
  local branch="$FORK_SUFFIX/sync-$tag"
  local conflict_title="Sync: merging upstream $tag into $FORK_BRANCH conflicts"
  if git ls-remote --exit-code --heads origin "$branch" >/dev/null; then
    echo "branch $branch already exists, nothing to do"
    return 0
  fi
  if issue_exists "$conflict_title"; then
    echo "issue '$conflict_title' is open, nothing to do"
    return 0
  fi

  git checkout --quiet -B "$branch" "$head"
  if git merge --no-ff --no-edit -m "Merge upstream $tag into $FORK_BRANCH" "$tag"; then
    git push origin "refs/tags/$tag" "refs/heads/$branch"
    gh pr create --base "$FORK_BRANCH" --head "$branch" --title "Sync: upstream $tag" --body "$(cat <<EOT
Merges the upstream release \`$tag\` into \`$FORK_BRANCH\`, opened by the fork-sync workflow.

- Upstream changes: https://github.com/$UPSTREAM_REPO/compare/$base...$tag
- What the fork adds on top of \`$tag\`: \`git diff $tag origin/$branch\`

Merge it with a merge commit once the checks pass. Then tag the release on \`$FORK_BRANCH\`:

\`\`\`
git fetch origin && git tag -a $tag-$FORK_SUFFIX.1 -m "$tag-$FORK_SUFFIX.1" origin/$FORK_BRANCH
git push origin $tag-$FORK_SUFFIX.1
\`\`\`
EOT
)"
  else
    local files
    # shellcheck disable=SC2016 # literal backticks, for Markdown
    files=$(git diff --name-only --diff-filter=U | sed 's/^/- `/; s/$/`/')
    git merge --abort
    open_issue "$conflict_title" "$(cat <<EOT
The fork-sync workflow couldn't merge the upstream release \`$tag\` into \`$FORK_BRANCH\`. Conflicting files:

$files

Resolve it locally, then open the PR. The next sync sees the branch and doesn't touch it:

\`\`\`
git fetch origin && git fetch $UPSTREAM_URL tag $tag
git switch -c $branch origin/$FORK_BRANCH
git merge $tag   # fix the conflicts, then git commit
git push origin refs/tags/$tag $branch
\`\`\`

Then open a PR from \`$branch\` into \`$FORK_BRANCH\` and close this issue.
EOT
)"
  fi
}

check_upstream_pr() {
  if [ -z "${UPSTREAM_PR:-}" ]; then
    echo "repository variable UPSTREAM_PR isn't set, the upstream PR isn't checked"
    return 0
  fi
  local url="https://github.com/$UPSTREAM_REPO/pull/$UPSTREAM_PR" state mergeable
  read -r state mergeable < <(gh pr view "$UPSTREAM_PR" --repo "$UPSTREAM_REPO" --json state,mergeable \
    --jq '"\(.state) \(.mergeable)"')
  echo "upstream PR #$UPSTREAM_PR: $state, $mergeable"
  case $state in
    MERGED)
      open_issue "Upstream PR #$UPSTREAM_PR was merged" \
        "$url was merged. Once an official release contains it, plan the move back to the official image." all
      ;;
    CLOSED)
      open_issue "Upstream PR #$UPSTREAM_PR was closed without merging" \
        "$url was closed without being merged. Decide whether the fork stays, and for how long." all
      ;;
    OPEN)
      if [ "$mergeable" = CONFLICTING ]; then
        open_issue "Upstream PR #$UPSTREAM_PR has conflicts" "$url conflicts with its base branch. Rebase it."
      fi
      ;;
  esac
}

git remote get-url upstream >/dev/null 2>&1 || git remote add upstream "$UPSTREAM_URL"
git fetch --quiet --no-tags upstream "+refs/tags/$SERIES.*:refs/tags/$SERIES.*"
git fetch --quiet origin "+refs/heads/$FORK_BRANCH:refs/remotes/origin/$FORK_BRANCH"

head=refs/remotes/origin/$FORK_BRANCH
base=$(base_tag "$head")
latest=$(stable_tags | tail -1)
echo "$FORK_BRANCH is based on $base, the latest upstream $SERIES release is $latest"
if [ "$base" != "$latest" ]; then
  sync_release "$latest" "$head" "$base"
fi
check_upstream_pr
