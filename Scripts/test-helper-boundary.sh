#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
BUILD_ROOT="${BUILD_ROOT:-$(mktemp -d "${TMPDIR:-/tmp}/codex-helper-boundary.XXXXXX")}"
PROJECT_PATH="${ROOT_DIR}/CodexMobile.xcodeproj"
SCHEME="CodexMacCompanion"
CONFIGURATION="Debug"
HELPER_BIN="${BUILD_ROOT}/Build/Products/${CONFIGURATION}/CodexMacHelper.app/Contents/MacOS/CodexMacHelper"
COMPANION_APP="${BUILD_ROOT}/Build/Products/${CONFIGURATION}/Codex Mac Companion.app"
COMPANION_REQUIREMENT='identifier "com.phil.CodexMacCompanion" and anchor apple generic and certificate leaf[subject.OU] = "T6VV6T753H"'

echo "Building ${SCHEME} into ${BUILD_ROOT}"
xcodebuild \
    -project "${PROJECT_PATH}" \
    -scheme "${SCHEME}" \
    -configuration "${CONFIGURATION}" \
    -destination 'platform=macOS' \
    -derivedDataPath "${BUILD_ROOT}" \
    build >/dev/null

if [[ ! -x "${HELPER_BIN}" ]]; then
    echo "Expected executable helper at ${HELPER_BIN}" >&2
    exit 1
fi

if [[ ! -d "${COMPANION_APP}" ]]; then
    echo "Expected companion app at ${COMPANION_APP}" >&2
    exit 1
fi

codesign -v -R="${COMPANION_REQUIREMENT}" "${COMPANION_APP}"
echo "ok - companion signature matches helper XPC requirement"

run_rejected_request() {
    local name="$1"
    local request="$2"
    local expected="$3"
    local output

    output="$(printf '%s' "${request}" | "${HELPER_BIN}" --run-once)"
    if [[ "${output}" == *"${expected}"* ]]; then
        echo "ok - ${name}"
        return
    fi

    echo "not ok - ${name}" >&2
    echo "expected: ${expected}" >&2
    echo "actual: ${output}" >&2
    exit 1
}

run_rejected_request \
    "rejects unsupported schema version" \
    '{"schemaVersion":999,"taskID":"schema","prompt":"hello","codexPath":"/tmp/codex","workspaceRoot":"/tmp","sandboxMode":"read-only","allowedWorkspaceRoots":["/tmp"],"timeoutSeconds":1}' \
    "Unsupported helper request schema version 999."

run_rejected_request \
    "rejects unsupported sandbox mode" \
    '{"schemaVersion":1,"taskID":"sandbox","prompt":"hello","codexPath":"/tmp/codex","workspaceRoot":"/tmp","sandboxMode":"danger-full-access","allowedWorkspaceRoots":["/tmp"],"timeoutSeconds":1}' \
    "Unsupported sandbox mode 'danger-full-access'."

run_rejected_request \
    "rejects codex binary outside allowlist" \
    '{"schemaVersion":1,"taskID":"codex-path","prompt":"hello","codexPath":"/tmp/codex","workspaceRoot":"/tmp","sandboxMode":"read-only","allowedWorkspaceRoots":["/tmp"],"timeoutSeconds":1}' \
    "Codex path is not in the helper allowlist"

echo "Helper boundary checks passed."
