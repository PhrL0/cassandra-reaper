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

# Fork only: smoke test of a Reaper image. Starts one Cassandra node with JMX authentication and the
# image with the memory backend and authentication on, then checks the REST API calls clients make.
#
# usage: smoke-test.sh <image>
#   SMOKE_ALIAS=auto|true|false  checks of the clusterAlias patch; auto = when the source has it
#   CASSANDRA_IMAGE              default cassandra:5.0.7
set -euo pipefail

IMAGE=${1:?usage: smoke-test.sh <image>}
CASSANDRA_IMAGE=${CASSANDRA_IMAGE:-cassandra:5.0.7}
ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)
SMOKE_ALIAS=${SMOKE_ALIAS:-auto}
if [ "$SMOKE_ALIAS" = auto ]; then
  if grep -q clusterAlias "$ROOT/src/server/src/main/java/io/cassandrareaper/resources/ClusterResource.java"; then
    SMOKE_ALIAS=true
  else
    SMOKE_ALIAS=false
  fi
fi

NAME=reaper-smoke-$$
WORK=$(mktemp -d)
gen() { head -c 24 /dev/urandom | base64 | tr -d '/+='; }
# random secrets for this run only; they are never printed
JMX_PASSWORD=$(gen)
ADMIN_PASSWORD=$(gen)
CRYPTO_SECRET=$(gen)$(gen)
JWT_SECRET=$(gen)$(gen)$(gen)

cleanup() {
  local status=$?
  if [ "$status" -ne 0 ]; then
    echo "--- last lines of the Reaper log"
    docker logs --tail 150 "$NAME-reaper" 2>&1 || true
    echo "--- last lines of the Cassandra log"
    docker logs --tail 40 "$NAME-cass" 2>&1 || true
  fi
  docker rm -f "$NAME-reaper" "$NAME-cass" >/dev/null 2>&1 || true
  docker network rm "$NAME" >/dev/null 2>&1 || true
  rm -rf "$WORK"
  exit "$status"
}
trap cleanup EXIT

fail() {
  echo "FAIL: $*" >&2
  exit 1
}

# req METHOD PATH [curl args...] sets STATUS, LOCATION and BODY. Only the method and path are printed.
req() {
  local method=$1 path=$2
  shift 2
  STATUS=$(curl -s -X "$method" -H "Authorization: Bearer $TOKEN" -D "$WORK/headers" -o "$WORK/body" \
    -w '%{http_code}' "$@" "$URL$path")
  LOCATION=$(grep -i '^location:' "$WORK/headers" | tr -d '\r' | sed 's/^[^:]*: *//' || true)
  BODY=$(cat "$WORK/body")
  echo "$method $path -> $STATUS${LOCATION:+, Location: $LOCATION}${BODY:+, body: ${BODY:0:200}}"
}

# register [ALIAS]: POST /cluster/auth with the JMX credentials of the test node
register() {
  local args=(-H 'Content-Type: application/x-www-form-urlencoded'
    --data-urlencode seedHost=cass --data-urlencode jmxPort=7199
    --data-urlencode jmxUsername=reaper --data-urlencode "jmxPassword=$JMX_PASSWORD")
  if [ -n "${1:-}" ]; then
    args+=(--data-urlencode "clusterAlias=$1")
  fi
  req POST /cluster/auth "${args[@]}"
}

expect_status() { [ "$STATUS" = "$1" ] || fail "expected HTTP $1, got $STATUS"; }
expect_location() { [[ $LOCATION == */cluster/"$1" ]] || fail "expected Location .../cluster/$1, got '$LOCATION'"; }
expect_body() { [[ $BODY == *"$1"* ]] || fail "expected the body to contain '$1'"; }

echo "== image $IMAGE (clusterAlias checks: $SMOKE_ALIAS)"
java_version=$(docker run --rm --entrypoint java "$IMAGE" -version 2>&1 | sed -n 1p)
echo "$java_version"
[[ $java_version == *'"11.'* ]] || fail "expected Java 11"
user=$(docker image inspect -f '{{.Config.User}}' "$IMAGE")
[ "$user" = reaper ] || fail "expected the image to run as reaper, not '$user'"

echo "== starting $CASSANDRA_IMAGE"
docker network create "$NAME" >/dev/null
docker run -d --name "$NAME-cass" --hostname cass --network "$NAME" --network-alias cass \
  -e CASSANDRA_CLUSTER_NAME="Smoke Cluster" -e MAX_HEAP_SIZE=512M -e HEAP_NEWSIZE=128M -e LOCAL_JMX=no \
  -e JVM_EXTRA_OPTS=-Dcom.sun.management.jmxremote.access.file=/etc/cassandra/jmxremote.access \
  -e JMX_PASSWORD="$JMX_PASSWORD" \
  --entrypoint bash "$CASSANDRA_IMAGE" -c '
    printf "reaper %s\n" "$JMX_PASSWORD" > /etc/cassandra/jmxremote.password &&
    echo "reaper readwrite" > /etc/cassandra/jmxremote.access &&
    chown cassandra:cassandra /etc/cassandra/jmxremote.* && chmod 400 /etc/cassandra/jmxremote.* &&
    exec docker-entrypoint.sh cassandra -f' >/dev/null

echo "== starting Reaper"
docker run -d --name "$NAME-reaper" --network "$NAME" -p 127.0.0.1::8080 \
  -e REAPER_STORAGE_TYPE=memory -e REAPER_MEMORY_STORAGE_DIRECTORY=/var/lib/cassandra-reaper/storage \
  -e REAPER_AUTH_ENABLED=true -e REAPER_AUTH_USER=admin -e REAPER_AUTH_PASSWORD="$ADMIN_PASSWORD" \
  -e JWT_SECRET="$JWT_SECRET" -e REAPER_AUTO_SCHEDULING_ENABLED=false -e REAPER_ENABLE_CROSS_ORIGIN=false \
  -e REAPER_MAX_PARALLEL_REPAIRS=1 -e REAPER_JMX_CONNECTION_TIMEOUT_IN_SECONDS=10 -e REAPER_HEAP_SIZE=512M \
  -e CRYPTO_SYSTEM_PROPERTY_SECRET=REAPER_CRYPTO_SECRET -e REAPER_CRYPTO_SECRET="$CRYPTO_SECRET" \
  "$IMAGE" >/dev/null
URL=http://127.0.0.1:$(docker port "$NAME-reaper" 8080/tcp | sed -n 1p | sed 's/.*://')

for i in $(seq 1 60); do
  if [ "$(curl -s -o /dev/null -w '%{http_code}' -I "$URL/ping")" = 204 ]; then
    echo "Reaper answers HEAD /ping after ${i}x2s"
    break
  fi
  [ "$i" -lt 60 ] || fail "Reaper didn't answer HEAD /ping"
  sleep 2
done

for i in $(seq 1 60); do
  if docker exec "$NAME-cass" nodetool -u reaper -pw "$JMX_PASSWORD" status 2>/dev/null | grep -q '^UN'; then
    echo "Cassandra is up, with JMX authentication, after ${i}x5s"
    break
  fi
  [ "$i" -lt 60 ] || fail "Cassandra didn't come up"
  sleep 5
done

TOKEN=$(curl -s -X POST --data-urlencode username=admin --data-urlencode "password=$ADMIN_PASSWORD" "$URL/login" |
  python3 -I -c 'import json, sys; print(json.load(sys.stdin)["token"])') || fail "POST /login didn't return a token"

echo "== registration without clusterAlias"
register
expect_status 201
expect_location smokecluster
register
expect_status 204
expect_location smokecluster
req GET /cluster
expect_status 200
expect_body '"smokecluster"'

if [ "$SMOKE_ALIAS" = true ]; then
  echo "== registration with clusterAlias"
  register Smoke-A
  expect_status 409
  expect_body 'which is already registered'
  req DELETE /cluster/smokecluster
  expect_status 202
  register Smoke-A
  expect_status 201
  expect_location smoke-a
  register smoke-a
  expect_status 204
  expect_location smoke-a
  register '@@@'
  expect_status 400
  expect_body 'invalid clusterAlias'
  req GET /cluster
  expect_status 200
  expect_body '"smoke-a"'
  [[ $BODY != *'"smokecluster"'* ]] || fail "smokecluster should no longer be registered"
else
  echo "== clusterAlias is ignored by an image without the patch"
  register Smoke-A
  expect_status 204
  expect_location smokecluster
fi

echo "== smoke test passed"
