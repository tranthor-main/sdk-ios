#!/bin/bash
# TranthorInApp in an iOS simulator: the headless tests, the renderer's behaviour tests and its snapshots.
# TRANTHOR_RECORD_SNAPSHOTS=1 rewrites the reference images (the run then fails, so they get looked at).
set -euo pipefail
cd "$(dirname "$0")/.."
scripts/generate-conformance.sh
scripts/prepare-simulator.sh
simulator_name=${TRANTHOR_SIMULATOR_NAME:-iPhone 17}
export TEST_RUNNER_TRANTHOR_RECORD_SNAPSHOTS="${TRANTHOR_RECORD_SNAPSHOTS:-0}"
python3 scripts/run-bounded.py 420 xcodebuild -project TestSupport/ConformanceHost.xcodeproj -scheme InApp \
  -destination "platform=iOS Simulator,name=$simulator_name" -derivedDataPath DerivedData/InApp -collect-test-diagnostics never \
  -parallel-testing-enabled NO test
