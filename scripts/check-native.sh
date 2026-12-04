#!/usr/bin/env bash
set -euo pipefail
BOTS_NATIVE_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$BOTS_NATIVE_ROOT"

python3 - <<'PY'
from pathlib import Path
import hashlib
import json
import plistlib
import struct
import subprocess

root = Path.cwd()
agent = root / '.agents'
lock = json.loads((agent / 'skills-lock.json').read_text())
files = {str(p.relative_to(agent)) for p in (agent / 'skills').rglob('*') if p.is_file()}
assert files == set(lock['files']), 'app-local skill inventory differs from lock'
for name, digest in lock['files'].items():
    assert hashlib.sha256((agent / name).read_bytes()).hexdigest() == digest, name
assert len(lock['installed_skills']) == 15
assert 'Copyright (c) 2026 Emil Kowalski' in (agent / lock['license_file']).read_text()
paths = subprocess.check_output(['git', 'ls-files', '--cached', '--others', '--exclude-standard', '-z', '--', '.'], text=True).split('\0')
for name in filter(None, paths):
    path = root / name
    if path.is_relative_to(agent / 'skills'):
        continue
    if path.suffix == '.png':
        data = path.read_bytes()
        assert data[:8] == b'\x89PNG\r\n\x1a\n' and data[12:16] == b'IHDR', f'invalid PNG: {name}'
        assert all(struct.unpack('>II', data[16:24])), f'empty PNG: {name}'
        continue
    text = path.read_text()
    assert text.endswith('\n') and all(line == line.rstrip() for line in text.splitlines()), name
    if path.suffix == '.json':
        json.loads(text)
    if path.suffix == '.xcprivacy':
        plistlib.loads(path.read_bytes())
    if path.suffix == '.swift':
        for forbidden in ('push.milim.dev', 'import WebRTC', 'import WebKit', 'WKWebView', 'URLSession.shared'):
            assert forbidden not in text, (name, forbidden)
info = plistlib.loads((root / 'Config/iOS-Info.plist').read_bytes())
assert info['UIApplicationSceneManifest']['UIApplicationSupportsMultipleScenes'] is False
for platform in ('iOS', 'macOS'):
    info = plistlib.loads((root / f'Config/{platform}-Release-Info.plist').read_bytes())
    assert info['TroupeBuildFlavor'] == 'public' and not info.get('NSAppTransportSecurity') and not info.get('TroupeDevelopmentHTTPHosts'), f'{platform} shipping configuration must be HTTPS only'
    private = plistlib.loads((root / f'Config/{platform}-Info.plist').read_bytes())
    assert not private.get('NSAppTransportSecurity') and private['TroupeBuildFlavor'] == 'private', f'{platform} private HTTP hosts belong in Config/development.local.json'
    assert set(private['TroupeDevelopmentHTTPHosts']) == {'localhost', '127.0.0.1', '[::1]'}
    catalog = root / f'Resources/{platform}/Assets.xcassets/AppIcon.appiconset'
    for icon in json.loads((catalog / 'Contents.json').read_text())['images']:
        data = (catalog / icon['filename']).read_bytes()
        size = int(icon['size'].split('x')[0]) * int(icon.get('scale', '1x')[:-1])
        assert struct.unpack('>II', data[16:24]) == (size, size), f'{platform} icon size mismatch'
        if platform == 'iOS':
            assert data[25] == 2, 'iOS app icon must be opaque RGB'
# Configuration and scheduling are bot responsibilities. The avatar helper is
# the sole profile-write exception, limited to revisioned display metadata.
source_paths = list((root / 'Sources').rglob('*.swift'))
sources = '\n'.join(p.read_text() for p in source_paths)
for forbidden in ('"profiles.create"', 'func saveRoutine(', 'func routineAction('):
    assert forbidden not in sources, f'thin client contains a management path: {forbidden}'
for path in source_paths:
    if path != root / 'Sources/BotsCore/BotAppearance.swift':
        assert '"profiles.configure"' not in path.read_text(), f'profile write outside avatar helper: {path}'
service = (root / 'Sources/BotsCore/HermesService.swift').read_text()
for verb in ('"POST"', '"PUT"', '"DELETE"'):
    assert verb not in service, f'bot/routine service must use read-only HTTP requests: {verb}'
notices = (root / 'THIRD_PARTY_NOTICES.md').read_text().split('MIT License\n', 1)[1].split('\n## Development skills', 1)[0].strip()
resources = root / 'Sources/PersonalBots/Resources'
assert notices in (resources / 'ThirdPartyNotices.txt').read_text(), 'bundled MIT notice must retain the full upstream terms'
privacy = plistlib.loads((resources / 'PrivacyInfo.xcprivacy').read_bytes())
answers = json.loads((root / 'Publishing/app-store-privacy.json').read_text())
expected_types = {'NSPrivacyCollectedDataTypeName', 'NSPrivacyCollectedDataTypeEmailAddress',
                  'NSPrivacyCollectedDataTypeCustomerSupport', 'NSPrivacyCollectedDataTypeOtherDiagnosticData'}
assert {row['manifestType'] for row in answers['dataTypes']} == expected_types
assert answers['dataCollectionAnswer'] == 'Yes, we collect data from this app'
assert not answers['tracking'] and not answers['optionalDisclosureExceptionClaimed']
assert all(row['linkedToUser'] and not row['usedForTracking'] and row['purposes'] == ['App Functionality'] for row in answers['dataTypes'])
expected_data = [{'NSPrivacyCollectedDataType': row['manifestType'],
                  'NSPrivacyCollectedDataTypeLinked': True,
                  'NSPrivacyCollectedDataTypeTracking': False,
                  'NSPrivacyCollectedDataTypePurposes': ['NSPrivacyCollectedDataTypePurposeAppFunctionality']}
                 for row in answers['dataTypes']]
assert privacy == {'NSPrivacyTracking': False, 'NSPrivacyTrackingDomains': [],
                   'NSPrivacyCollectedDataTypes': expected_data, 'NSPrivacyAccessedAPITypes': []}, 're-audit privacy data flows before changing declarations'
policy = (resources / 'PrivacyPolicy.txt').read_text()
assert answers['publisher'] in policy and answers['contact'] in policy
assert 'Draft only' not in policy and 'Before publication:' not in policy
assert json.loads((root / 'Config/server.example.json').read_text())['url'] == 'https://hermes.example.com'
assert (root / 'Sources/PersonalBots/RosterFixtureRender.swift').read_text().startswith('#if DEBUG\n'), 'design renderer must not ship in Release'
print('Native app sources, bundled legal/privacy resources, icons, scoped HTTP exception, and pinned skills verified')
PY
for script in "$BOTS_NATIVE_ROOT"/scripts/*.sh; do
    bash -n "$script"
done
python3 "$BOTS_NATIVE_ROOT/scripts/prepare-publishing.py" --check
# App Store metadata is private and absent from a fresh clone.
if [[ -f "$BOTS_NATIVE_ROOT/Publishing/app-store-metadata.json" ]]; then
    python3 "$BOTS_NATIVE_ROOT/scripts/prepare_submission.py"
fi
python3 -m unittest discover -s "$BOTS_NATIVE_ROOT/scripts" -p 'test_*.py'
swift test --package-path "$BOTS_NATIVE_ROOT"
