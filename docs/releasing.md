# Releasing Troupe

### Prepare a Troupe release

Keep the [customer server requirements](server-setup.md)
in sync with `Publishing/support.txt` and the draft App Store
description. Regenerate the static public support page from the repository root:

```sh
python3 scripts/prepare-publishing.py
python3 scripts/prepare-publishing.py --check
```

These commands prepare/check local HTML only. Publishing the page to the
support website, changing App Store Connect metadata, and updating a reviewer
server are separate actions. The existing live support URLs do not establish
that this revision has been published. Recheck the reviewer server against the
Webapp/native model-control contract before submitting the updated app; older
dashboard-only test evidence is insufficient. Keep credentials only in the
private App Review Information fields, not the public description or guide.

The approved three-bot icon source is `Branding/AppIcon.png`.
After changing that artwork, regenerate both platform catalogs with
`swift scripts/export-app-icons.swift`. The exporter writes an
opaque 1024-pixel iOS icon and all seven Mac sizes with the existing inset,
rounded frame and transparent outer margin. The source artwork stays outside
the app bundles. Rebuild and reinstall to see icon changes on a device.

Use the local release helper from the repository root. It needs Python 3, Ruby,
XcodeGen, and Xcode. It generates a separate project under
`.build/releases/<version>-<build>/`; it does not overwrite
the root Xcode project, tracked plists, signing settings, or version defaults.
Logs and artifacts stay in that ignored directory.

The project has three configurations. **Release** is the public shipping
configuration: HTTPS only, no HTTP allowlist or personal-host ATS exception,
and no personal hostname embedded in its executable. **Debug** and **Private**
allow HTTP to loopback and to hosts listed in the ignored `Config/development.local.json`.
Private uses Release optimization and excludes Debug fixture routes. Debug/Private
use the existing `Config/iOS-Info.plist` and `Config/macOS-Info.plist` paths;
Release uses the new `*-Release-Info.plist` files. Generation never rewrites these
tracked plists. The core URL policy reads the allowlist from the signed bundle;
importing a connection profile cannot change it.

Both flavors preserve the existing bundle IDs, Keychain service, and cache path.
Installing a public build over an existing private installation keeps its cache,
but a saved HTTP profile/permission cannot authorize a public connection. Set up
an HTTPS endpoint and allow sharing for that address, or continue using Private.

```sh
bash scripts/release.sh check
bash scripts/release.sh build
# Optional: version overrides affect only generated release outputs.
bash scripts/release.sh build --platform ios --version 0.2.1 --build-number 1201
```

`build` compiles unsigned Release apps for iOS Simulator and macOS; use
`--platform ios` or `--platform mac` to select one. It checks product names,
preserved bundle identifiers, numeric versions, exact legal/privacy resources,
excluded development/configuration files, and absence of Debug launch routes.
Mac builds include both Apple Silicon and Intel architectures. These builds do
not install, run, or distribute either app.

To build for a private HTTP server, opt in explicitly. Private outputs live in
`.build/releases/<version>-<build>-private/` and cannot be exported for the App Store.

```sh
bash scripts/release.sh build --flavor private
bash scripts/release.sh archive --flavor private --team 'YOUR_TEAM_ID' --build-number 1201
bash scripts/release.sh export \
  .build/releases/0.2.0-1201-private/Troupe-development.xcarchive \
  --flavor private --team 'YOUR_TEAM_ID' --method debugging
```

For a locally signed iOS archive, supply your actual team ID. The default is
development signing for registered-device testing. Distribution signing requires
an installed Apple Distribution identity and matching App Store profile.

```sh
bash scripts/release.sh archive --team 'YOUR_TEAM_ID' --build-number 1201
bash scripts/release.sh export \
  .build/releases/0.2.0-1201/Troupe-development.xcarchive \
  --team 'YOUR_TEAM_ID' --method debugging

# Separate App Store preparation, once distribution signing is configured:
bash scripts/release.sh archive \
  --team 'YOUR_TEAM_ID' --signing distribution --build-number 1202
bash scripts/release.sh export \
  .build/releases/0.2.0-1202/Troupe-distribution.xcarchive \
  --team 'YOUR_TEAM_ID' --method app-store-connect
```

The iOS build/archive/export commands use existing local signing assets, without
provisioning updates or uploads. Export uses `destination=export`, keeps the requested version/build,
and rejects development/ad hoc profiles for App Store export. Existing archive
or export destinations are not overwritten; choose a new build number. A signing
failure requires fixing the local Xcode account, identity, or profile first.

Use `release.sh verify PATH` for an existing `.app`, `.xcarchive`, or `.ipa`;
add `--require-signature` for an app/archive. IPA verification always checks its
signature. Add `--flavor private` when verifying a private artifact; the public
verifier rejects private markers, HTTP exceptions, and personal hostname literals.
Embedded profiles must be unexpired; a profile expiring within 48 hours
prints a warning. The summary includes expiry, signing type, and registered-device
count, without printing device IDs or the full profile. Verification compares
resources against the current checkout, so use the matching source revision.
This verifies local artifacts, not App Store validation or device behavior.

### Prepare the Mac download

The `mac-*` release commands prepare a universal Developer ID download. They
require a locally installed **Developer ID Application** identity and its private
key, the intended team ID, and a notarytool Keychain profile. An Apple Development
identity cannot substitute for Developer ID. No signing material is stored in
the repository. Configure notary credentials interactively in your own terminal
with `xcrun notarytool store-credentials troupe-notary`; keep passwords and API
keys out of command examples, logs, and tracked files.

```sh
bash scripts/release.sh mac-archive \
  --team 'YOUR_TEAM_ID' --identity 'FULL_DEVELOPER_ID_CERTIFICATE_NAME_OR_SHA1'
bash scripts/release.sh mac-package \
  .build/releases/0.2.0-1200/Troupe-mac-DeveloperID-export/Troupe.app
```

Archive/export uses public Release, manual Developer ID signing, a secure
timestamp, hardened runtime, and both `arm64` and `x86_64`. Verification requires
the sandbox, outgoing-network, and user-selected-file entitlements and rejects
debug/JIT/library-validation exceptions. `mac-package` copies the verified app
into `.build/releases/0.2.0-1200/mac-download/staging/`, creates `submission.zip`, and
records app/ZIP hashes in `state.json`. Existing destinations are not overwritten.
Submission, status, and finalization commands hold an exclusive per-candidate
OS lock, so overlapping commands cannot race the journal or submit twice. The
empty `.release.lock` file remains; the OS releases its lock when a command exits.

Only **mac-notarize** uploads the software to Apple; it does not publish it to
customers. Submit explicitly, check the saved job, and finalize after acceptance:

```sh
bash scripts/release.sh mac-notarize \
  .build/releases/0.2.0-1200/mac-download --keychain-profile troupe-notary
bash scripts/release.sh mac-notary-status \
  .build/releases/0.2.0-1200/mac-download --keychain-profile troupe-notary
bash scripts/release.sh mac-finalize \
  .build/releases/0.2.0-1200/mac-download
```

Submission returns a job ID rather than waiting indefinitely. Run the status
command again while processing continues. If an upload is interrupted, the saved
`Submitting` state blocks another submission. Recover the matching ID using
`xcrun notarytool history --keychain-profile troupe-notary`, then pass it to
`mac-notary-status --submission-id YOUR_SUBMISSION_UUID`. Rejections save Apple's
issue log. App/ZIP mutations require a new package.

Finalization requires **Accepted** status. It staples and validates a temporary
copy of the app, checks Gatekeeper, and creates a fresh ZIP containing that
stapled copy: `Troupe-0.2.0-1200-mac.zip`, alongside `SHA256SUMS`. The submitted
candidate remains unchanged so a failed finalization can be retried. Recovery
also works if interruption happens after the ZIP is published:
the helper records its verified hash first, publishes without overwriting an
existing file, and resumes checksum/state updates only when the existing ZIP
matches that record. Re-running a completed finalization verifies that same hash
and keeps the published file. State and checksum updates use unique, exclusively
created temporary files and atomic replacement. This follows
[Apple's custom notarization workflow](https://developer.apple.com/documentation/security/customizing-the-notarization-workflow),
including re-creating ZIPs after stapling the app. `mac-verify PATH --notarized`
can check an extracted final app. Hosting and an update mechanism remain separate
product/release tasks.

Without Developer ID, `mac-package PATH --unsigned` exercises local packaging and
creates an explicitly named `UNSIGNED-PREVIEW.zip` under `mac-preview/`. That
preview is blocked from notarization and finalization. It is not the public
download.

### Manual Troupe test before release

Use the current source on a test installation and a test Hermes account with
fictional conversations, files, and harmless tool permissions. Debug/Private
and public Release use the same bundle identifiers and local storage, so
installing one over the other shares its existing app data. Record the device,
OS, version/build, flavor, Hermes version, and any failed step; do not put
credentials or private conversations in bug reports.

**Prepare the phone build first.** In Xcode
Settings → Accounts, sign in to the intended developer account and repair its
signing/provisioning access. Generate an isolated project as above, select the
correct team and registered device, and Run a fresh Debug build. Alternatively,
use the existing release archive/export commands with a new build number once
current local provisioning is available. No profile renewal, device registration,
or Apple account change is performed by the offline release checker.

Test public Release against HTTPS for the store release. Private HTTP
servers are supported only by Debug/Private. A Debug run does not prove
the shipping HTTPS policy or distribution signing; retain the public Release
build checks as a separate gate. A fresh Mac build can be run locally using
`bash scripts/run-macos.sh --demo`; public download signing
and notarization are separate.

| Step | Action | Expected result |
| --- | --- | --- |
| 0. Introduction | On an installation without completed onboarding, move forward/back through the three pages, swipe on iOS, and check large text and rotation. Close before finishing, then relaunch. Finally tap Get started and relaunch again; repeat after sign-out. | Unfinished onboarding returns. Completed onboarding stays hidden across relaunch/sign-out. Text scrolls and navigation stays reachable. The introduction grants no AI-sharing consent. |
| 1. Offline setup | Before connecting, open Connection, the bundled privacy policy, Help, and sample preview. Check the installed version/build. | Policy, licenses, Help, and sample conversations work without server access or sharing consent. |
| 2. Public links | Open Support website, Privacy policy on the web, and a support-email link. Return to Troupe. | Correct public pages open in the system handler. Email starts with only the fixed subject; it has no report, chat, password, or server data attached. Sending email is optional. |
| 3. Address and consent | In an empty test setup, enter the server/account without allowing sharing; then grant consent. Check a plain HTTP address in public Release separately. | Connect requests permission before starting a connection; cancelling sends nothing and saves no consent. Public Release rejects HTTP, including private/loopback addresses. Debug/Private retains its exact configured exception. |
| 4. Login | With consent granted, try an incorrect password, then the correct one. Test with Remember login both off and on. Relaunch after a successful saved login. | Errors stay in setup and permit retry. Successful login loads the expected bots. Only a saved, consented account reconnects automatically. |
| 5. Conversation | Send one uniquely labeled harmless message; watch streaming, leave/reopen the bot, and relaunch. | The same persistent conversation and exactly one sent message remain. Recent chats and drafts are readable offline. |
| 6. Attachments | Cancel each picker; choose a small fictional file/photo; remove a staged attachment; try an unreadable or larger-than-12-MiB file. | Cancellation/rejection preserves the draft. Valid selection uploads immediately; removing it from the composer does not delete the server upload. |
| 7. Bot details | View instructions, routine lists, and history. Change/reset a sample avatar and local pin/hide preferences. | Read-only routine views handle loading/empty/error states. Avatar changes preserve other metadata; pin/hide stays local. Verify shared avatars on a second connected client if available. |
| 8. Decisions | Use a harmless test bot that requests an approval or clarification. Cancel or answer it once. | The choice reaches the intended bot once, resolves the prompt, and does not affect another conversation. |
| 9. Recovery | Background/lock the phone during a reply, switch bots, and restore Wi-Fi/VPN after going offline. | Saved chats remain usable; the reply/history catches up after reconnect. No automatic duplicate message or decision is sent. If delivery is uncertain, use Check again and inspect server history before allowing new messages. |
| 10. Reports | Preview/refresh a support report, cancel export, then save one. Prepare a concern report, opt into a reply, redact it, and edit after reviewing. | Technical reports omit private state. Reply inclusion starts off; edits invalidate the concern preview. Export saves only reviewed text and never submits it automatically. |
| 11. Sign-out | Revoke consent and sign out; relaunch; enter a different test account/server. | Saved login, consent, recent chats, drafts, and local preferences clear. No automatic reconnect occurs. A different account requires fresh consent. Any cleanup failure is visible and retryable. Server history/uploads remain. |
| 12. Accessibility | On iPhone and iPad, check large Dynamic Type, VoiceOver labels/focus order, keyboard editing, rotation, and Reduce Motion. Repeat core navigation/editing on Mac. | Controls remain reachable, the draft survives rotation, reply actions are labeled, links remain recognizable, and reduced-motion settings are respected. |

Stop and report a duplicate send, connection without consent, cross-account
content, unexpected report data, or failed local cleanup. Screenshots and test
reports should use the fictional test account. Remote push is not implemented;
absence of a background notification is expected. Record physical-device and
live-Hermes results separately from simulator and offline checks.

The copyable App Store drafts live in `Publishing/app-store-metadata.json`. Git
ignores that file, so copy `app-store-metadata.example.json` to create it. Validate/package them
with `python3 scripts/prepare_submission.py`; use
`--screenshots .build/app-store-midnight --output
.build/submission-draft-0.2.0-1200` to create a fresh local package.
Choose a new output path on later runs. Text limits, screenshot dimensions/alpha,
and file hashes are checked; visual approval, private reviewer access,
questionnaires, and App Store Connect entry remain release decisions.
