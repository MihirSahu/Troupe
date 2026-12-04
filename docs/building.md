# Building Troupe

### Build on the Mac

Install Xcode 26+, its command-line tools, and XcodeGen on your Mac. In
Xcode **Settings → Components**, install the iOS platform/runtime matching the
selected SDK. The app supports iOS 17+ and macOS 14+; iOS 26/macOS 26 uses Liquid
Glass, with accessibility and older-system fallbacks. The iOS 26.5 simulator
exercises Liquid Glass; the older iOS 18.3 runtime exercises the fallback.
Both native targets include the selected coral, lavender, and teal three-bot icon. Platform-specific
asset catalogs live in `Resources/`; iOS uses an opaque
1024-pixel source and macOS includes all required icon sizes with transparent
outer padding.

From the repository root:

```sh
bash scripts/release.sh project --output .build/development-project
open .build/development-project/PersonalBots.xcodeproj
```

Select **PersonalBots-iOS** and an installed iPhone simulator, then Run. For a
physical phone, choose your signing team and unique bundle identifier in
Signing & Capabilities, connect/trust the phone, enable Developer Mode when
requested, and select it as the run destination. The generated Xcode project
is ignored; regenerate it from `project.yml` with the helper. This isolated
project preserves the existing root project's local signing settings. Persist
project-wide settings in the spec. Run and Test use Debug; Archive uses public
Release. Regenerate after adding/removing Swift source or resource files as well
as when changing configuration. A file existing on disk does not add it to an
older generated target: a missing-type error such as `ContentConcernView` can
mean stale target membership. The helper preserves the root project but
regenerates the selected output project; recheck its local signing team afterward.

For an unsigned simulator compile after its matching platform is installed:

```sh
bash scripts/release.sh build --platform ios
```

For the Troupe Mac app, start with synthetic preview data:

```sh
bash scripts/run-macos.sh --demo
```

To let your own Debug or Private builds reach a Hermes server over plain HTTP,
list its hostname in `Config/development.local.json`, which Git ignores:

```json
{"httpHosts": ["hermes.example.test"]}
```

Generate the project with the release helper or Mac launcher to apply it. Public
Release builds always require HTTPS.

Use the launcher or Xcode instead of `swift run PersonalBots --demo`: a bare
executable can keep running without displaying a usable app window. Quit the
app before relaunching to load rebuilt code. The launcher generates its own
project beneath `.build/macos-preview/`, preserving the root generated Xcode
project's iPhone signing settings. Demo/preview data makes no server
requests and cannot send messages or change real bot state.

Run the same launcher without `--demo` by passing `--live` to open the normal
client. It uses an existing saved login when available, or the profile entry
at the bottom of the sidebar to configure Connection. This flag selects the
normal launch path; it does not deploy anything on the server.

To change the server address, username or password, open **Connection → Edit
connection**. During a connection attempt the action is **Cancel connection and
edit**. It disconnects without clearing saved chats, drafts, consent or Keychain
credentials, and pauses automatic reconnect until you explicitly connect again.
Edit the fields and enter the password, review sharing consent if the server or
account changed, then choose **Connect**. Successfully connecting to a different
server/account still clears the previous account's local cache for isolation;
server history stays on the server. **Sign out and clear local data** remains
the separate action for removing saved device data.

The preview launcher signs the complete app bundle with a stable installed Apple
Development identity (or Developer ID Application if no development identity is
available). If there are multiple identities, set `BOTS_MAC_SIGN_IDENTITY` to the
full certificate name or SHA-1 fingerprint. It fails rather than silently falling
back to an identity tied to the binary hash. `BOTS_MAC_SIGN_IDENTITY=-` explicitly
opts into an ad hoc preview, where Keychain prompts may recur after rebuilds.
Preview signing preserves the existing non-sandboxed preview storage location;
shipping sandbox entitlements and distribution signing remain in the release flow.

Keep **Remember login** enabled to save dashboard credentials in Keychain. Hermes
only needs the dashboard password; your Mac password authorizes Keychain access
on this device. The first signed build may need one authorization for credentials
created by an older unsigned build. **Always Allow** grants that stable app
identity access to the item. Signing-certificate changes or a locked Keychain can
still require authorization. Within an active remembered-login session, reconnect
reuses credentials in memory rather than reading Keychain on every retry. Editing
the connection, entering sample preview, or signing out discards that memory.
Clear local data still removes the saved login; deletion failures retain a cleanup
record and report the underlying Keychain error code so cleanup can be retried.
The app does not require password or biometric confirmation on each credential
read and does not bypass macOS Keychain controls.

The Mac app uses a native resizable sidebar with one bot list and an always
visible search field. Pinned bots sort first and show a pin; right-click a bot
to pin/unpin or hide it on this device. The profile entry opens Connection and
**Your bot list**. Connection status stays inline, and cached chats remain
navigable during reconnect. There are no separate refresh or bot-management
buttons in the sidebar. Click a chat's title for its read-only bot details and
routines. Replies share mobile's Markdown tables, thinking portrait and
copy/share controls; full-reply copying is also available by right-click.

Use **⌘F** to reveal the sidebar and focus search, the native **View → Show/Hide
Sidebar** command to toggle it, arrow keys to move through the bot list when it
has focus, and **Return** (or **⌘Return**) to send or queue a message.
**⇧Return** and **⌥Return** insert a newline at the cursor, replacing any selected
text. Escape clears search. The Mac input stays in the
same row when typing starts and grows as lines wrap; its portrait animation is
isolated from sidebar resizing.
Multiline input has padded text and bottom-aligned buttons, while the editor
remains capped at seven visible lines. Growing or shrinking the Mac draft keeps
the transcript's scroll position; new reply content still follows when you were
following the latest message. Mac copy/share controls use compact
pointer targets and tooltips; mobile keeps 44-point touch targets. Attachment
filenames truncate in the middle, with their full names available in Mac tooltips.
Click unused space inside the composer to focus its editor. Saved drafts return
when their chat is reopened, including after relaunch. The down-arrow control
above the composer returns to the latest message on both platforms.
On iPhone/iPad, short drafts keep the original compact input-bar height and
editor width. Tap **+** for photo/file attachments and **Model**; the menu opens
above that button. Wrapped text grows up to seven visible lines; explicit line
breaks move the controls below the editor. Deleting the line breaks returns to
the compact row without replacing the editor or losing keyboard focus.
Use **+ → Model** on iPhone/iPad and Mac to
choose an authenticated provider/model for this conversation. The searchable
list comes from Hermes; refresh it after connecting a provider on the server.
A choice is saved through native `session.mutate` with `operation: model`, a
unique request ID, and the conversation's current revision and execution
generation. Troupe reads the saved selection back before showing success.
Subsequent messages contain no `model_override`; Hermes owns the conversation's
selection across reconnects and other clients. **Bot default** reads the owning
profile's current provider/model and selects that route; it does not send a
literal `default`, `reset`, or null model. Existing local-only picker choices
are discarded in favor of server state. Profile settings and routines are not
edited. Finish the current reply before changing its model.

A lost acknowledgement or internal mutation error triggers a read of the saved
selection without repeating the write. If the result cannot be verified, Troupe
retains the draft and blocks sending until the picker is refreshed. Model
selection guards are respected; a required confirmation is not silently granted.
Old uncertain sends retain their legacy model and submission metadata for
read-only delivery recovery, but new sends never create a per-message override.
Troupe never automatically resends an uncertain query. Delivery checks retain
the session's replay epoch and sequence; missing or truncated replay stays
uncertain.

Troupe requires a connection exposing the native conversation controls. The
standalone Hermes dashboard does not provide them. Use the
[gateway-hosted Webapp listener](https://hermes-agent.nousresearch.com/docs/user-guide/configuration#webapp),
normally on port 9120, with password sign-in.

When Hermes supplies a completed
turn's actual model and durable reply row, Troupe labels that reply and retains
the label in its local recent-history cache; it never infers the executed model
from the profile's default or the requested selection.
The chat input and roster search share the same bottom spacing on iPhone/iPad,
both at rest and above the keyboard.
Tapping the search icon or unused pill space focuses the search editor; clearing
a dismissed search leaves the keyboard dismissed. Opening a bot, Connection,
or the bot-list sheet releases search focus while keeping its query. The cached
roster avoids only its own search keyboard, so returning from chat or dismissing
a settings sheet restores the bottom bar without a stale keyboard inset.
Connection setup advances
through the server/account fields with Next, then dismisses the keyboard after
the password. Connect sits directly below the credentials. When this server/account
needs permission, Connect opens a separate disclosure with **Allow and connect**
and **Not now**; no connection starts before permission is saved. Sharing details,
revocation and the privacy policy are under **Data & privacy**. The optional
server name and profile import are under **Connection options**.
Avatar shapes show a checkmark as well as a selection border; iOS supplies
selection feedback when changing a shape or color.
