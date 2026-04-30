# CodexMobile

Apple-native prototype for controlling a Mac-hosted Codex companion from iPhone/iPad without running a custom backend.

## Shape of this MVP

```text
iPhone / iPad SwiftUI app
  writes Task records to CloudKit private database
        |
        v
iCloud / CloudKit custom zone
  Device, Task, TaskEvent, Approval records
        |
        v
macOS companion app
  polls CloudKit, requests approval, executes a dry-run task runner, writes events back
```

The Mac companion defaults to a dry-run executor behind an explicit mobile approval gate. A Codex CLI executor scaffold is available from the companion UI, but keep dry-run selected until you intentionally want the Mac to launch `codex exec`.

## Files

- `project.yml` defines the Xcode project via XcodeGen.
- `Shared/` contains CloudKit schema, record mapping, identity, and task models.
- `Apps/CodexMobile/` contains the universal iPhone/iPad controller app.
- `Apps/CodexMacCompanion/` contains the macOS companion app and polling agent.
- `Apps/CodexMacHelper/` contains the restricted local helper command-line target.
- `Entitlements/` contains CloudKit entitlements for both apps.

## Setup

1. Generate the project:

   ```sh
   xcodegen generate
   ```

2. Open `CodexMobile.xcodeproj`.

3. In Signing & Capabilities, set your development team for both targets.

4. Confirm or change these identifiers if needed:

   - iOS bundle ID: `com.phil.CodexMobile`
   - macOS bundle ID: `com.phil.CodexMacCompanion`
   - CloudKit container: `iCloud.com.phil.CodexMobile`

5. Enable iCloud / CloudKit for the app IDs in Apple Developer if Xcode does not do it automatically.

## How to try it

1. Run `CodexMacCompanion` on the Mac. It registers the Mac as a companion device.
2. Run `CodexMobile` on iPhone/iPad simulator or device signed into the same iCloud account.
3. Tap `New Task`, select the Mac, and send a prompt.
4. The Mac companion polls every 3 seconds and changes the task to `Needs Approval`.
5. Open the task on iOS, approve or reject the Mac approval request, then watch the dry-run timeline update.

## Next integration step

Harden `CodexCLIExecutor` for real-world use: stream output without blocking the UI, add timeout/cancel support, and decide whether the Mac companion should remain sandboxed or use a separate privileged/local helper.

The current Codex CLI scaffold stores the approved execution mode, workspace root, Codex binary path, and sandbox mode on the approval record. That prevents a task from being approved under one executor configuration and then running under a different one later.

## Local helper boundary

`CodexMacHelper` is the first step toward the GitHub-distributed architecture:

```text
Sandboxed Mac companion
  owns CloudKit, UI, and mobile approvals
        |
        v
Local helper / LaunchAgent
  owns codex exec, workspace allowlist, sandbox choice, timeout, and logs
```

The helper reads one JSON request from stdin and emits JSON events to stdout. It intentionally rejects:

- unsupported request schema versions
- sandbox modes other than `read-only` or `workspace-write`
- Codex binaries outside `/opt/homebrew/bin/codex` or `/usr/local/bin/codex`
- workspaces outside the request's allowlist

The companion does not yet register this helper with `SMAppService` or call it over XPC. Until that bridge is added, keep the companion in `Dry Run` mode for normal relay testing.
