#!/bin/sh
# Builds a stress folder (scripts/make-stress-dir.sh), runs the opt-in timing harness
# (Tests/Perf/PerfHarnessTests.swift) against it headlessly, prints its PERF lines and removes the folder.
#
#   scripts/perf-harness.sh [COUNT]     # default 50000 items
set -eu

cd "$(dirname "$0")/.."
dir=$(mktemp -d /private/tmp/finderalt-stress-XXXXXX)
trap 'rm -rf "$dir"' EXIT
rmdir "$dir"
scripts/make-stress-dir.sh "$dir" "${1:-50000}"

# TEST_RUNNER_-prefixed variables reach the test process without the prefix.
# Optimized like Release, in its own derived data folder so the normal Debug build stays as it is. Without the
# hardened runtime: its library validation refuses to load the ad-hoc signed test bundle into an optimized host.
TEST_RUNNER_FINDERALT_PERF_DIR="$dir" xcodebuild -scheme FinderAlt -destination 'platform=macOS' -derivedDataPath build/perf \
    SWIFT_OPTIMIZATION_LEVEL=-O ENABLE_HARDENED_RUNTIME=NO test -only-testing:FinderAltTests/PerfHarnessTests 2>&1 | grep -E "^PERF|error:|\*\* TEST" || true
