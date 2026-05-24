# CodexMobile

CodexMobile is an Apple-native controller for running and monitoring Codex tasks on a trusted Mac from an iPhone or iPad.

It uses CloudKit as the private relay when devices are apart, and a signed local-network relay when the iOS device and Mac companion are on the same network. There is no custom backend server.

## What It Does

- Sends tasks from iPhone or iPad to a Mac companion.
- Discovers nearby Mac companions over Bonjour.
- Uses signed LAN requests when available, then falls back to CloudKit.
- Supports a safe `Dry Run` executor for testing.
- Supports an optional Codex CLI path through a macOS LaunchAgent helper.
- Streams task status, logs, approvals, and cancellation updates back to mobile.
- Imports local Codex history metadata and transcripts from the Mac so mobile history is usable without waiting on CloudKit.

## Architecture

```text
iPhone / iPad SwiftUI app
  creates tasks, approvals, cancellations, and history requests
        |
        | signed LAN when nearby
        | CloudKit private database when remote
        v
macOS companion app
  advertises Bonjour relay, polls CloudKit, imports Codex history
        |
        | optional XPC
        v
macOS LaunchAgent helper
  runs approved codex exec requests with a restricted allowlist
```

## Security Model

CodexMobile is designed around explicit trust boundaries:

- CloudKit records live in the user's private iCloud database.
- First-time LAN pairing requires a 6-digit code shown by the Mac companion.
- Later LAN requests are signed by the paired controller key.
- Codex CLI tasks still require explicit mobile approval before execution.
- The helper rejects unsupported schemas, unsupported sandbox modes, unapproved Codex binaries, workspace escapes, and symlink escapes.
- Local pairing private keys are stored in Keychain.

Keep `Dry Run` selected for normal testing. Switch to `Codex CLI` only after registering the helper and choosing a workspace root you are comfortable allowing.

## Repository Layout

```text
Apps/CodexMobile/          iPhone/iPad SwiftUI controller app
Apps/CodexMacCompanion/    macOS companion UI and foreground relay
Apps/CodexMacHelper/       restricted helper / LaunchAgent target
Shared/                    shared models, CloudKit mapping, LAN relay
Entitlements/              iCloud / CloudKit entitlements
Scripts/                   local validation and helper boundary tests
project.yml                XcodeGen project definition
CodexMobile.xcodeproj      generated Xcode project checked in for convenience
```

## Requirements

- Xcode with iOS and macOS SDKs installed.
- Apple Developer signing for iOS, macOS, iCloud, and CloudKit.
- iCloud account on both devices for CloudKit relay.
- Same Wi-Fi network for the low-latency LAN relay.
- `codex` installed on the Mac only if you want to run real Codex CLI tasks.
- XcodeGen if you want to regenerate the Xcode project from `project.yml`.

## Setup

1. Clone the repository.

2. Optional: regenerate the Xcode project after editing `project.yml`.

   ```sh
   xcodegen generate
   ```

3. Open `CodexMobile.xcodeproj`.

4. In Signing & Capabilities, set your Apple development team for:

   - `CodexMobile`
   - `CodexMacCompanion`
   - `CodexMacHelper`

5. Confirm or change the app identifiers and CloudKit container:

   - iOS bundle ID: `com.phil.CodexMobile`
   - macOS bundle ID: `com.phil.CodexMacCompanion`
   - helper bundle ID: `com.phil.CodexMacHelper`
   - CloudKit container: `iCloud.com.phil.CodexMobile`

6. Enable iCloud / CloudKit for the app IDs in Apple Developer if Xcode does not create the capabilities automatically.

7. Build and run `CodexMacCompanion` on the Mac.

8. Build and run `CodexMobile` on an iPhone, iPad, or iOS simulator signed into the same iCloud account.

## Trying the Relay

### CloudKit Relay

1. Start `CodexMacCompanion`.
2. Start `CodexMobile`.
3. Tap `New Task`.
4. Choose the Mac companion and send a prompt.
5. Approve the task when requested.
6. Watch the task timeline update from CloudKit.

### Local Dry Run Relay

1. Keep both devices on the same Wi-Fi.
2. Keep the Mac companion in `Dry Run`.
3. In iOS, choose the local Mac companion.
4. Enter the 6-digit pairing code shown on the Mac.
5. Send a task.
6. Later tasks from the same controller use signed LAN without re-entering the code.

### Local Codex CLI Relay

1. Install `codex` at an allowed path such as `/opt/homebrew/bin/codex`.
2. In the Mac companion, switch Executor mode to `Codex CLI`.
3. Press `Edit` before changing executor settings, then `Save`.
4. Register and approve the helper in System Settings if macOS asks.
5. Review and approve the local CLI card on iOS before sending the task over LAN.

## History Sync

The Mac companion can scan local Codex history under `~/.codex`, import metadata, and load full transcripts. The mobile app can fetch supported history over signed LAN when the Mac is nearby, then fall back to CloudKit.

This lets mobile history become useful immediately without waiting for slow iCloud propagation.

## Local Validation

Run the main validation script before committing product-facing changes:

```sh
./Scripts/validate-local.sh
```

It builds:

- `CodexMacCompanion`
- `CodexMobile` for a generic iOS device
- `CodexMobile` for iOS Simulator
- helper boundary regression checks

Run the helper boundary checks directly after changing helper signing, XPC, sandbox, binary allowlists, or workspace allowlists:

```sh
./Scripts/test-helper-boundary.sh
```

## Manual Smoke Checklist

- [ ] Dry Run CloudKit task reaches `Done`.
- [ ] Local Dry Run task pairs once and later runs without re-entering the code.
- [ ] Local Codex CLI task requires explicit mobile approval.
- [ ] Local task logs stream back to the iOS timeline.
- [ ] Running task cancellation stays `Cancelled`.
- [ ] Mac helper continues polling after foreground polling stops.
- [ ] Stale running task recovery marks old tasks as failed.
- [ ] Simulator without iCloud enters demo mode and can retry CloudKit later.
- [ ] History metadata syncs over LAN.
- [ ] Full transcript loads over LAN from the Mac companion.

## Privacy Before Publishing

This repository does not include API keys, private signing keys, provisioning profiles, `.env` files, or generated build products.

The checked-in project does include app identifiers, a CloudKit container name, and an Apple Team ID used by the helper boundary checks. These are not secrets, but they can identify the developer account and namespace. For a public fork, change the identifiers to your own values before shipping.

Do not commit:

- `DerivedData*`
- `.tmp-*`
- `.DS_Store`
- `.env`
- `.p8`, `.p12`, provisioning profiles, or signing certificates

The `.gitignore` already excludes the generated local build artifacts used during development.

## Current Limitations

- The direct-download Mac companion path intentionally keeps the companion unsandboxed so `SMAppService` can register the bundled LaunchAgent. An App Store-style build should move to an app-group-scoped XPC design with sandboxed components.
- CloudKit sync can still be slower than LAN; the local relay is the preferred path when both devices are nearby.
- Codex CLI execution is intentionally narrow: allowed binary paths, allowed workspaces, sandbox mode, and task approval are all checked before execution.
