#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
PROJECT_PATH="${ROOT_DIR}/CodexMobile.xcodeproj"
CONFIGURATION="${CONFIGURATION:-Debug}"

if [[ ! -d "${PROJECT_PATH}" ]]; then
    echo "Expected Xcode project at ${PROJECT_PATH}" >&2
    exit 1
fi

run_step() {
    local name="$1"
    shift

    echo "--- ${name}"
    "$@"
}

run_step \
    "Whitespace check" \
    git -C "${ROOT_DIR}" diff --check HEAD --

run_step \
    "Build CodexMacCompanion" \
    xcodebuild -quiet \
        -project "${PROJECT_PATH}" \
        -scheme CodexMacCompanion \
        -configuration "${CONFIGURATION}" \
        -destination 'platform=macOS' \
        build

run_step \
    "Build CodexMobile for iOS Device" \
    xcodebuild -quiet \
        -project "${PROJECT_PATH}" \
        -scheme CodexMobile \
        -configuration "${CONFIGURATION}" \
        -destination 'generic/platform=iOS' \
        build

run_step \
    "Build CodexMobile for iOS Simulator" \
    xcodebuild -quiet \
        -project "${PROJECT_PATH}" \
        -scheme CodexMobile \
        -configuration "${CONFIGURATION}" \
        -destination 'generic/platform=iOS Simulator' \
        build

run_step \
    "Helper boundary regression" \
    "${ROOT_DIR}/Scripts/test-helper-boundary.sh"

echo "Local validation passed."
