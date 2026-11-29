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

# Fork only: settings and helpers shared by the fork-* workflows. See .github/fork/README.md.

FORK_SUFFIX=${FORK_SUFFIX:-phrl0}
SERIES=${SERIES:-4.2}
FORK_BRANCH=${FORK_BRANCH:-$FORK_SUFFIX/$SERIES}
UPSTREAM_REPO=${UPSTREAM_REPO:-thelastpickle/cassandra-reaper}

fail() {
  echo "::error::$*" >&2
  exit 1
}

# Upstream releases of the series (4.2.0, 4.2.1, ...), oldest first. Fork tags and pre-releases are left out.
stable_tags() {
  git tag -l "$SERIES.*" | grep -E "^${SERIES//./\\.}\.[0-9]+$" | sort -V
}

# Newest upstream release that is an ancestor of the given commit: the base of the fork at that commit.
base_tag() {
  local commit=$1 tag
  for tag in $(stable_tags | sort -rV); do
    if git merge-base --is-ancestor "$tag" "$commit"; then
      echo "$tag"
      return 0
    fi
  done
  fail "no $SERIES.x release is an ancestor of $commit"
}
