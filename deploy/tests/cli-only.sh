#!/usr/bin/env bash
# Regression test: a host that has the Docker CLI but no engine (dockerd).
# The installer must notice, try to install the engine, and never hang or die
# silently. Run it in a clean container:
#   docker run --rm -v "$PWD:/w" -w /w ubuntu:24.04 bash deploy/tests/cli-only.sh
set -euo pipefail

cd "$(dirname "$0")/../.."

if command -v dockerd >/dev/null 2>&1; then
	echo "skip: a Docker engine is present in this environment"
	exit 0
fi

mkdir -p /tmp/fakebin
cat >/tmp/fakebin/docker <<'EOS'
#!/bin/sh
case "$1" in
	--version) echo "Docker version 29.0.0, build test" ;;
	*) exit 1 ;;
esac
EOS
chmod +x /tmp/fakebin/docker

out=$(PATH="/tmp/fakebin:$PATH" bash deploy/install.sh --dry-run -y --force 2>&1 || true)

grep -q 'engine (dockerd) is missing' <<<"$out" || {
	echo "FAIL: the CLI-only situation was not detected"
	echo "$out"
	exit 1
}
grep -q 'get.docker.com' <<<"$out" || {
	echo "FAIL: no engine installation was attempted"
	echo "$out"
	exit 1
}
grep -q 'Docker is not usable on this host' <<<"$out" || {
	echo "FAIL: expected a clear final diagnostic"
	echo "$out"
	exit 1
}
echo "CLI-only detection OK"
