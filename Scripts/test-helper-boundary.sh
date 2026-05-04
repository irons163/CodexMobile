#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
if [[ -z "${BUILD_ROOT:-}" ]]; then
    BUILD_ROOT="$(mktemp -d "${TMPDIR:-/tmp}/codex-helper-boundary.XXXXXX")"
    trap 'rm -rf "${BUILD_ROOT}"' EXIT
fi
PROJECT_PATH="${ROOT_DIR}/CodexMobile.xcodeproj"
SCHEME="CodexMacCompanion"
CONFIGURATION="Debug"
HELPER_BIN="${BUILD_ROOT}/Build/Products/${CONFIGURATION}/CodexMacHelper.app/Contents/MacOS/CodexMacHelper"
COMPANION_APP="${BUILD_ROOT}/Build/Products/${CONFIGURATION}/Codex Mac Companion.app"
COMPANION_REQUIREMENT='identifier "com.phil.CodexMacCompanion" and anchor apple generic and certificate leaf[subject.OU] = "T6VV6T753H"'

find_allowed_codex() {
    local candidate
    for candidate in /opt/homebrew/bin/codex /usr/local/bin/codex; do
        if [[ -x "${candidate}" ]]; then
            printf '%s\n' "${candidate}"
            return 0
        fi
    done
    return 1
}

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

if ALLOWED_CODEX_BIN="$(find_allowed_codex)"; then
    WORKSPACE_ROOT="$(mktemp -d "${TMPDIR:-/tmp}/codex-helper-workspaces.XXXXXX")"
    ALLOWED_WORKSPACE="${WORKSPACE_ROOT}/allowed"
    BLOCKED_WORKSPACE="${WORKSPACE_ROOT}/blocked"
    SYMLINKED_WORKSPACE="${ALLOWED_WORKSPACE}/escape"
    mkdir -p "${ALLOWED_WORKSPACE}" "${BLOCKED_WORKSPACE}"
    ln -s "${BLOCKED_WORKSPACE}" "${SYMLINKED_WORKSPACE}"

    run_rejected_request \
        "rejects workspace outside allowlist" \
        "$(printf '{"schemaVersion":1,"taskID":"workspace","prompt":"hello","codexPath":"%s","workspaceRoot":"%s","sandboxMode":"read-only","allowedWorkspaceRoots":["%s"],"timeoutSeconds":1}' "${ALLOWED_CODEX_BIN}" "${BLOCKED_WORKSPACE}" "${ALLOWED_WORKSPACE}")" \
        "Workspace is not in the helper allowlist"

    run_rejected_request \
        "rejects symlink workspace escape" \
        "$(printf '{"schemaVersion":1,"taskID":"workspace-symlink","prompt":"hello","codexPath":"%s","workspaceRoot":"%s","sandboxMode":"read-only","allowedWorkspaceRoots":["%s"],"timeoutSeconds":1}' "${ALLOWED_CODEX_BIN}" "${SYMLINKED_WORKSPACE}" "${ALLOWED_WORKSPACE}")" \
        "Workspace is not in the helper allowlist"
else
    echo "skip - workspace allowlist checks require /opt/homebrew/bin/codex or /usr/local/bin/codex"
fi

echo "Helper boundary checks passed."
