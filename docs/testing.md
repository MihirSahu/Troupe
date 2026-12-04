# Testing Troupe

Offline source/configuration and regression checks:

```sh
bash scripts/check-native.sh
```

On Mac, this also hosts the actual chat view with a fake transport in isolated
AppKit windows. It checks first-character editor stability, Return submission
and Shift/Option-Return newlines, restored drafts and pending-send text without
requiring accessibility automation permission. Model regressions cover explicit
delivery recovery, failed local saves and late or stale recovery responses.
The Mac jump-button mouse regression needs an unlocked console session. A locked
Mac can render its fixture while rejecting clicks; rerun that check after unlocking.

For synthetic iOS interaction tests, generate an isolated Xcode project and run its
`PersonalBots-iOS` scheme's tests on an installed simulator:

```sh
bash scripts/release.sh project \
  --output .build/ui-tests/project
xcodebuild -project .build/ui-tests/project/PersonalBots.xcodeproj \
  -scheme PersonalBots-iOS -destination 'platform=iOS Simulator,name=YOUR_SIMULATOR_NAME' \
  -derivedDataPath .build/ui-tests/derived \
  -parallel-testing-enabled NO CODE_SIGNING_ALLOWED=NO test
```

These UI tests use a DEBUG-only synthetic launch with no saved login or network transport.
Choice regressions exercise single picks, multiple selections with Other text,
and a following free-text question in the same batch.
Credential regressions check consecutive username/password requests in the open
chat, the show/hide control, and clearing revealed input when the app backgrounds.
They check navigation during reconnect, profile edge taps, Markdown tables,
name-to-details navigation, keyboard dismissal, a cancelled back swipe, and
recovery from a failed chat open using a cancellable synthetic response. They
also check inline routine retry and status layout at the largest accessibility
text size, and loading instructions while a routine-list request remains pending.
They do not establish physical-device or live Hermes behavior.

`MobileAccessibilityTests` adds native accessibility audits for descriptions,
traits, and touch targets; setup and consent at the largest accessibility text
size; keyboard-open composer rotation with draft preservation; and cancellation
of both system attachment pickers. Rotation checks wait for the window geometry
to change before checking that the controls fit. Test results retain screenshots
for visual inspection. Form navigation waits for entire controls to be visible and stationary;
keyboard-dismissal drags stay inside the transcript above the composer overlay.
Picker cancellation waits for the system picker to disappear before proceeding.
The export test uses the native save-sheet dismissal gesture when Files exposes
only a misleading non-button Cancel element, and checks that the report becomes
usable again.
Rotation assertions inspect the main window's geometry and retain diagnostic
dimensions. If a simulator reports a landscape device pose while the app window
stays portrait, restart that test simulator and repeat the check; the pose alone
does not establish successful rotation.
These audits check the accessibility tree and do not
replace a manual VoiceOver listening and navigation pass. The offline model
suite also denies a real local file read and verifies no upload, draft loss,
or blocked retry after access is restored.

The Mac scheme has synthetic UI tests for native selection/search, sidebar
recovery with ⌘F, profile access during reconnect, keeping the composer focused
while scrolling history, Markdown and reply controls, and title-to-details navigation.
Both interaction suites also check long table rows and jumping to the latest
message. Mac regressions cover composer padding, draft relaunch and explicit
unconfirmed-send recovery:

```sh
bash scripts/release.sh project \
  --output .build/ui-tests/project
xcodebuild -project .build/ui-tests/project/PersonalBots.xcodeproj \
  -scheme PersonalBots-macOS -destination 'platform=macOS' \
  -derivedDataPath .build/ui-tests/mac-derived \
  -parallel-testing-enabled NO CODE_SIGNING_ALLOWED=YES \
  CODE_SIGN_IDENTITY=- CODE_SIGN_STYLE=Manual DEVELOPMENT_TEAM= test
```

These tests open a Mac app window using fixture bots and fake transports; they
do not connect to Hermes. Quit the normal Mac app before running tests with
that same bundle identifier.
macOS may require local authentication to initialize UI automation; a blocked
test runner is not a passing interaction test.

Optional synthetic screenshots of the app screens:

```sh
bash scripts/capture-screenshots.sh /tmp/personal-bots-screenshots
```

The default mode captures all development fixture screens on iPhone/iOS 18.3.
For listing candidates with current Troupe branding, use an empty output directory:

```sh
bash scripts/capture-screenshots.sh \
  .build/app-store-screenshots-final --app-store
```

App Store mode uses the installed iOS 26.5 runtime and captures six fictional
screens (roster, conversation, approval, activity, details/routines, connection)
on iPhone 16 Pro (**1206×2622**), iPhone 16 Pro Max (**1320×2868**), and 13-inch
iPad Pro M4 (**2064×2752**). These profiles cover the medium/large Dynamic Island
iPhone and 13-inch iPad dimensions in
[Apple's screenshot specifications](https://developer.apple.com/help/app-store-connect/reference/app-information/screenshot-specifications).
Recheck the accepted sizes before submission. Final visual branding and listing
selection still need owner approval.

The helper builds actual SwiftUI views, warms up fresh simulators so first-boot
system banners can dismiss, and exports opaque RGB PNGs. The native export step
checks every alpha value before dropping the alpha channel; it rejects actual
transparency and preserves the captured RGB values. No resizing or generated UI
is used. Each invocation creates, shuts down, and deletes only its own temporary
simulators. `--device iphone|iphone-large|ipad` selects one profile; `--runtime`
or `BOTS_SIM_RUNTIME` selects another installed runtime. Existing output is never
overwritten. `--format jpeg` is an alternate native capture format.

Outputs include `index.html`, a dimension/device manifest, and
`troupe-screenshots.zip`. The ZIP contains only selected images and the public
gallery/manifest; native source captures, build outputs, logs, and simulator IDs
stay outside it. Fixtures use an isolated store and no Hermes account or server
actions. These captures do not establish live account/device compatibility.

The selected App Store artwork direction is **D · Midnight**: the approved
three-bot icon, warm white Troupe lettering, and a dark navy/teal gradient.
Its editable layout/copy specification is
`Branding/AppStoreAssets/Midnight/artwork.json`; that folder
also retains the built-in image generator's background component and prompt.
The original icon and app asset catalogs are preserved. Generate exact-size
creative assets and matching screenshot layouts from a fresh complete capture:

```sh
xcrun swiftc scripts/export-store-artwork.swift \
  -o /tmp/troupe-export-store-artwork
/tmp/troupe-export-store-artwork . \
  .build/app-store-screenshots-final \
  .build/app-store-midnight
python3 scripts/prepare_submission.py \
  --screenshots .build/app-store-midnight
```

Use a new output directory on subsequent exports. The exporter accepts PNG or
JPEG captures, updates screenshot filenames in the output manifest to `.png`,
and rejects source paths outside the capture directory or colliding PNG output
paths before writing any artwork. The exports are opaque
sRGB PNGs: a **3840×1646** product-page header, **1920×1280** search artwork,
**5244×2950** universal creative, and six screenshot layouts for each of the
three captured device profiles. `previews/` contains the header and device
contact sheets for inspection, not upload. Layouts place complete real SwiftUI
captures proportionally below short captions; the UI is never generated.
Creative dimensions follow
[Apple's creative asset specifications](https://developer.apple.com/help/app-store-connect/reference/app-information/creative-assets-specifications).
Creative artwork is separate from the required in-use screenshots. The local
Midnight pack is prepared for owner review; App Store Connect upload and Apple
approval remain separate release steps.
Finished creatives, listing screenshots and plain captures are in
`Branding/AppStoreAssets/Midnight/`. They were made for
0.1.0 and are still on the live 0.2.0 listing. The Connection
screen predates the current wording, so capture fresh screens for the next submission.
Packaging also needs your private metadata; see [releasing](releasing.md).
