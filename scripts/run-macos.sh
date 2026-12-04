#!/usr/bin/env bash
set -euo pipefail

BOTS_APP_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
BOTS_MAC_BUILD="${BOTS_MAC_BUILD_DIR:-$BOTS_APP_ROOT/.build/macos-preview}"

# Launch a real app bundle through Launch Services. A bare SwiftPM executable
# can stay running without presenting a usable app window on macOS.
if [[ $# == 0 ]]; then set -- --demo; fi
if [[ "${BOTS_MAC_SIGN_IDENTITY:-}" == "-" ]]; then
  BOTS_MAC_IDENTITY="-"
  echo "Unsigned preview requested: saved Keychain login may prompt again after rebuilds." >&2
else
  # Resolve before building; never silently replace a stable identity with ad hoc signing.
  BOTS_MAC_IDENTITY="$(python3 "$BOTS_APP_ROOT/scripts/preview_signing.py")"
fi
mkdir -p "$BOTS_MAC_BUILD/project"
# Keep desktop preview generation separate from the developer's iPhone signing
# settings in the ignored root Xcode project.
bash "$BOTS_APP_ROOT/scripts/release.sh" project --output "$BOTS_MAC_BUILD/project"
xcodebuild -project "$BOTS_MAC_BUILD/project/PersonalBots.xcodeproj" \
  -scheme PersonalBots-macOS -destination 'platform=macOS' \
  -derivedDataPath "$BOTS_MAC_BUILD" CODE_SIGNING_ALLOWED=NO build
# Sign the complete preview bundle with a certificate rather than the linker's
# binary hash. Preserve the preview's existing non-sandboxed storage location;
# distribution signing and its sandbox entitlements belong to release.sh.
BOTS_MAC_APP="$BOTS_MAC_BUILD/Build/Products/Debug/Troupe.app"
codesign --force --sign "$BOTS_MAC_IDENTITY" "$BOTS_MAC_APP"
codesign --verify --strict "$BOTS_MAC_APP"
# Reuse the registered instance: two processes must not race presentation.json.
# Quit the running app first when changing its build or launch arguments.
open "$BOTS_MAC_APP" --args "$@"
