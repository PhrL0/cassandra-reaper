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

# Fork only: checks that a release tag can be published, before anything is built.
#
# usage: release-verify.sh <tag>   (DOCKERHUB_REPOSITORY=<namespace>/<repository>)
# - the tag is named <upstream release>-<suffix>.<n>, e.g. 4.2.7-phrl0.1
# - it points to a commit of the fork branch, whose base is that upstream release
# - the Docker Hub repository doesn't have that tag yet
set -euo pipefail
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

tag=${1:?usage: release-verify.sh <tag>}
[[ $tag =~ ^(${SERIES//./\\.}\.[0-9]+)-$FORK_SUFFIX\.[0-9]+$ ]] ||
  fail "tag $tag isn't named <$SERIES.x release>-$FORK_SUFFIX.<n>"
named_base=${BASH_REMATCH[1]}

commit=$(git rev-parse "refs/tags/$tag^{commit}")
git fetch --quiet origin "+refs/heads/$FORK_BRANCH:refs/remotes/origin/$FORK_BRANCH"
git merge-base --is-ancestor "$commit" "refs/remotes/origin/$FORK_BRANCH" ||
  fail "tag $tag points to $commit, which isn't on $FORK_BRANCH"
base=$(base_tag "$commit")
[ "$base" = "$named_base" ] || fail "tag $tag is named after $named_base, but its commit is based on $base"

[ -n "${DOCKERHUB_REPOSITORY:-}" ] || fail "repository variable DOCKERHUB_REPOSITORY isn't set"
code=$(curl -s -o /dev/null -w '%{http_code}' "https://hub.docker.com/v2/repositories/$DOCKERHUB_REPOSITORY/tags/$tag")
case $code in
  404) ;;
  200) fail "docker.io/$DOCKERHUB_REPOSITORY:$tag already exists, and published tags are never overwritten" ;;
  *) fail "unexpected HTTP $code from Docker Hub for $DOCKERHUB_REPOSITORY:$tag" ;;
esac

echo "tag $tag: commit $commit on $FORK_BRANCH, based on $base; docker.io/$DOCKERHUB_REPOSITORY:$tag is free"
