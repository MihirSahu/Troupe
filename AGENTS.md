# Troupe

This is a native SwiftUI iPhone/iPad and macOS app. Keep its navigation focused
on bots, their persistent conversations, and bot details/routines.

## App-local skills

The requested Emil Kowalski collection is vendored in `.agents/skills/`, pinned
by `.agents/skills-lock.json`. Read the relevant `SKILL.md` before applying it.
Preserve upstream files verbatim; keep their MIT notice in
`.agents/EMIL_SKILLS_LICENSE`. These files are development guidance, not app
resources or runtime dependencies.

- Use `write-swift/SKILL.md` for Swift changes: value models, explicit actor
  boundaries, cancellation, and rechecking identity after suspension.
- Use `apple-design/SKILL.md` for interaction and visual changes: immediate
  press feedback, native scrolling/sheets/navigation, restrained interruptible
  motion, Dynamic Type, Reduce Motion, and Reduce Transparency. Its examples
  target the web; translate the principles to Apple framework APIs.
- `mobile-native` and `animate-expo` target web and React Native respectively.
  They are installed as requested; do not introduce those stacks into this app.
- Use other collection skills only when their stated scope fits the task.

## Docs and verification

Keep user-facing setup in `docs/server-setup.md`; do not add separate
plan/design/test-report docs.

Run `bash scripts/check-native.sh` from the repository root
after app changes. It uses source checks, fake transports, and a loopback-only
WebSocket fixture using Python 3's standard library (no packages to install).
The checker never connects to Hermes.
Build native targets using `docs/building.md`. A fixture export or SDK
typecheck does not establish simulator, physical-device, or live Hermes success.
No deployment or signing is part of a design-only change.
