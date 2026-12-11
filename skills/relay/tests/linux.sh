#!/usr/bin/env bash
# Run the suite on Linux, in containers. On a Mac the only bash is often the
# 3.2 that macOS ships, so a pass there says nothing about a newer bash, GNU
# tools or busybox. Needs docker. The skill is mounted read-only and copied.
#
#   bash tests/linux.sh           once on Debian (GNU tools) and on Alpine (busybox)
#   bash tests/linux.sh 3         three times on each, to catch a test that only sometimes fails
#   bash tests/linux.sh 3 gate    the same, only the tests whose name contains "gate"

set -u
HERE=$(cd "$(dirname "$0")/.." && pwd)
command -v docker >/dev/null 2>&1 || { echo "tests/linux.sh needs docker"; exit 2; }
times=${1:-1}; filter=${2:-}; bad=0
for image in debian:stable-slim alpine:3; do
  echo "== $image"
  docker run --rm -v "$HERE":/src:ro -e TIMES="$times" -e FILTER="$filter" "$image" sh -c '
    if command -v apk >/dev/null 2>&1; then apk add --no-cache -q bash git jq >/dev/null 2>&1
    else apt-get update -qq >/dev/null 2>&1 && apt-get install -y -qq git jq >/dev/null 2>&1; fi
    command -v git >/dev/null 2>&1 && command -v jq >/dev/null 2>&1 || { echo "could not install git and jq in the container"; exit 2; }
    cp -r /src /relay && rc=0 && i=0
    while [ "$i" -lt "$TIMES" ]; do
      i=$((i + 1)); out=$(bash /relay/tests/run.sh "$FILTER" 2>&1) || rc=1
      echo "$out" | grep -E "^FAIL|tests, "
    done
    exit $rc' || bad=1
done
[ "$bad" = 0 ] && echo "linux: all runs passed" || { echo "linux: at least one run failed"; exit 1; }
