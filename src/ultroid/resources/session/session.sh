#!/usr/bin/env bash
# The original upstream helper performed a system-wide apt upgrade and fetched
# another script from a third-party URL. This repository disables that legacy path.
set -Eeuo pipefail
printf '%s\n' \
  'Legacy sessiongen is disabled in this deployment copy.' \
  'Use deploy/ultroid/install-ubuntu.sh to create the StringSession locally and securely.' >&2
exit 1
