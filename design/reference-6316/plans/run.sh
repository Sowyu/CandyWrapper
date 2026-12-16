#!/bin/sh
# Runs one capture plan against the 6316 sandbox on port 47392.
# Usage: run.sh <capture-binary> <plan.json> <out-dir> [credential]
# Build the binary from ../../reference-4928/plans/capture-reference-extended.swift.
# The profile does not keep the session, so pass a pairing credential from
# POST /api/auth/pairing-token on every run.
set -eu
export CAPTURE_PROFILE=/tmp/cw-ref-6316-chrome-profile
export CAPTURE_PORT=9477
if [ -n "${4:-}" ]; then
  exec timeout -k 10 1200 "$1" "$2" "$3" "http://127.0.0.1:47392/pair#token=$4"
fi
exec timeout -k 10 1200 "$1" "$2" "$3"
