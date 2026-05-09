# CodexMobile

Apple-native prototype for controlling a Mac-hosted Codex companion from iPhone/iPad without running a custom backend.

## Shape of this MVP

```text
iPhone / iPad SwiftUI app
  discovers nearby Mac companions over Bonjour when available
  writes Task records to CloudKit private database when LAN is unavailable
        |
        v
iCloud / CloudKit custom zone
  Device, Task, TaskEvent, Approval records
        |
        v
macOS companion app
  polls CloudKit, requests approval, writes status events back
        |
        v
optional macOS LaunchAgent helper
  receives approved Codex CLI requests over XPC and runs the restricted executor
```

The Mac companion defaults to a dry-run executor behind an explicit mobile approval gate. A Codex CLI executor path is available from the companion UI, but keep dry-run selected until you intentionally register the helper and want the Mac to launch `codex exec`.

When the controller and Mac companion are on the same local network, the iOS app also reads the Mac's Bonjour-advertised relay mode before choosing a route. If the Mac companion is in `Dry Run`, the LAN relay accepts dry-run tasks after the controller has paired with the Mac companion: the first local task uses the 6-digit code shown on the Mac, then later LAN requests are signed by the controller's device key. If the Mac companion is in `Codex CLI`, the iOS app can explicitly approve that one task before sending it over the signed LAN relay. Task snapshots stream back immediately, and the Mac mirrors the result to CloudKit in the background.

## Files

- `project.yml` defines the Xcode project via XcodeGen.
- `Shared/` contains CloudKit schema, record mapping, identity, and task models.
- `Apps/CodexMobile/` contains the universal iPhone/iPad controller app.
- `Apps/CodexMacCompanion/` contains the macOS companion app and polling agent.
- `Apps/CodexMacHelper/` contains the restricted local helper LaunchAgent target.
- `Entitlements/` contains CloudKit entitlements for both apps.

## Setup

1. Generate the project:

   ```sh
   xcodegen generate
   ```

2. Open `CodexMobile.xcodeproj`.

3. In Signing & Capabilities, set your development team for the iOS app, Mac companion, and helper targets if Xcode asks.

4. Confirm or change these identifiers if needed:

   - iOS bundle ID: `com.phil.CodexMobile`
   - macOS bundle ID: `com.phil.CodexMacCompanion`
   - CloudKit container: `iCloud.com.phil.CodexMobile`

5. Enable iCloud / CloudKit for the app IDs in Apple Developer if Xcode does not do it automatically.

## How to try it

1. Run `CodexMacCompanion` on the Mac. It registers the Mac as a companion device.
2. Run `CodexMobile` on an iPhone/iPad running iOS 17 or newer, or on a simulator signed into the same iCloud account.
3. Keep both devices on the same Wi-Fi if you want the local relay fast path; otherwise CloudKit handles the relay.
4. Tap `New Task`, select the Mac, and send a prompt.
5. If the selected Mac is reachable over Bonjour and the companion advertises `Dry Run`, enter the 6-digit pairing code shown in the Mac companion window the first time you pair this controller. After that, LAN dry-run tasks are signed locally and run without waiting for CloudKit.
6. If the Mac advertises `Codex CLI`, review the local CLI card and approve the task before sending if you want it to run over LAN. Otherwise it uses the CloudKit approval relay.
7. Local Codex CLI returns to the task list after the first running snapshot, then keeps merging LAN log snapshots in the background while the helper runs. Cancelling a reachable local task sends a signed LAN cancellation from the originating controller first, then falls back to CloudKit if needed.
8. Open the task on iOS, approve or reject the Mac approval request, then watch the timeline update.

## End-to-end validation

Use this checklist before calling a build usable outside the development loop.

- [ ] Dry Run relay: keep the Mac companion in `Dry Run`, send a task from iOS, approve it, and confirm the timeline reaches `Done` without shell access.
- [ ] Local Dry Run relay: keep both devices on the same Wi-Fi, keep the Mac companion in `Dry Run`, enter the 6-digit pairing code on iOS for the first LAN task, send another task without re-entering the code, and confirm both timelines reach `Done` without waiting for CloudKit refresh.
- [ ] Local Codex CLI relay: keep both devices on the same Wi-Fi, switch the Mac companion to `Codex CLI`, register the helper, approve local CLI in the iOS composer, and confirm helper log events stream back without waiting for CloudKit approval.
- [ ] Codex CLI preflight: switch the Mac companion to `Codex CLI` and confirm the Preflight panel reports CloudKit, helper, Codex binary, workspace, and sandbox status clearly.
- [ ] Codex CLI relay: register and approve the helper in System Settings if needed, approve a low-risk task from iOS, and confirm helper log events appear in the task timeline.
- [ ] Running cancellation: start a Codex CLI task, cancel it from the iOS task detail screen while it is `Running`, and confirm the task stays `Cancelled` instead of flipping to `Done` or `Failed`.
- [ ] Background helper: register the helper, stop foreground polling or close the companion window, send and approve a task, and confirm the LaunchAgent continues polling and writes task events.
- [ ] Stale running recovery: simulate or inspect an old `Running` task older than 15 minutes for the current Mac and confirm the companion/helper marks it `Failed` with a recovery event.
- [ ] CloudKit retry and simulator fallback: run the iOS simulator without iCloud, confirm simulator demo mode activates, then use `Retry CloudKit` after signing into iCloud.
- [ ] Helper boundary regression: run `./Scripts/test-helper-boundary.sh` and confirm schema, sandbox, binary allowlist, workspace allowlist, and symlink escape checks pass.

## Local checks

Run the local validation script before committing product-facing changes:

```sh
./Scripts/validate-local.sh
```

It builds the Mac companion, the iOS app for a generic physical device, the iOS simulator app, and then runs the helper boundary regression.

Run the helper boundary regression script by itself after changing helper signing, XPC, sandbox, or allowlist behavior:

```sh
./Scripts/test-helper-boundary.sh
```

## Next integration step

Keep hardening the helper boundary for real-world use: decide whether to keep the direct-download Mac companion unsandboxed or move to an app-group-scoped XPC design for App Store-style sandboxing.

Codex CLI approvals store the approved execution mode, workspace root, Codex binary path, and sandbox mode on the approval record. That prevents a task from being approved under one executor configuration and then running under a different one later.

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

The helper supports two entry points:

- `SMAppService.agent(plistName:)` registers the bundled LaunchAgent from `Contents/Library/LaunchAgents/com.phil.CodexMacHelper.plist`.
- `--run-once` reads one JSON request from stdin and emits JSON events to stdout for local negative tests.

It intentionally rejects:

- unsupported request schema versions
- sandbox modes other than `read-only` or `workspace-write`
- Codex binaries outside `/opt/homebrew/bin/codex` or `/usr/local/bin/codex`
- workspaces outside the request's allowlist

The LaunchAgent starts with launchd's minimal environment, so the helper supplies a stable PATH that includes Homebrew locations before running `codex exec`.

The companion can register/unregister the helper from the Codex CLI settings panel. Registration creates a user-level LaunchAgent/Login Item, so macOS may require approval in System Settings > General > Login Items. The companion sends approved CLI-mode tasks to the helper over XPC and records helper events back into the task timeline.

Running tasks can be cancelled from the mobile controller. The foreground companion forwards Codex CLI cancellation to the helper over XPC, and the background LaunchAgent polls CloudKit so it can stop a process even when the companion UI is not active. Status changes use conditional CloudKit updates so a late completion does not overwrite a mobile cancellation.

For the direct-download GitHub path, the Mac companion is intentionally unsandboxed so `SMAppService` can register the bundled LaunchAgent without app-group setup. The helper only accepts XPC clients signed as `com.phil.CodexMacCompanion` by team `T6VV6T753H`; an App Store-style build should move to app-group-scoped XPC with sandboxed components.

The macOS companion target disables Xcode's debug dylib setting because `SMAppService` expects a normally signed app bundle when registering bundled LaunchAgents.

Keep `Dry Run` selected for normal relay testing. Switch to `Codex CLI` only after registering the helper and choosing a workspace root you are comfortable allowing.
