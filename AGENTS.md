# Tape development guidance

Tape is an experimental, local-first macOS and Windows meeting recorder and AI notetaker. Product requirements and approved decisions are in docs/requirements.md; approved visual references are in `design/`.

## Language and toolchain

- Implement Tape's application, UI, orchestration, file handling, and portable business logic in Blood. Do not silently substitute Swift, Rust, TypeScript, or another application stack. Use narrowly scoped native/C ABI adapters where operating-system APIs or ML libraries require them; document why.
- Target Blood `0.0.26` from the official `anomalyco/blood` release. Pin this version in the Blood package manifest; do not upgrade implicitly. The language is pre-alpha.
- Before writing Blood, read the official skill for the installed version: `~/.blood/toolchains/v0.0.26/share/skill/SKILL.md` (source: https://github.com/anomalyco/blood/tree/v0.0.26/skills/blood). Consult its references and `blood guide` for the relevant APIs. Check existing first-party packages and std signatures before implementing helpers.
- Use `blood test` throughout development. Before delivering, run `blood check`, `blood lint`, `blood build`, and test the actual target-platform entry point. Do not assume Windows parity from a macOS build.
- Do not use the pre-alpha Blood crypto/TLS implementations for sensitive traffic; rely on a vetted platform/library adapter.

## Approved design

- `design/Tape-UI-concept.png`: menu and settings visual direction.
- `design/Tape-icon-animation.gif` and `.mp4`: cassette shape and independently rotating reels. Use the updated [status icons](docs/screens/cassettes.png) for colors. Keep the white shell, white reels and thin dark outline in every state. The inner window is dark in idle, dark green when a meeting is ready, red during recording and pause, blue while processing, and orange on error. Motion must correspond to real capture, stop on pause/stop, and not affect audio responsiveness.
- Match the visual references when implementing, but use native controls, accessible labels, localized text, and correct OS state.

## Scope

Use the smallest useful implementation. No production service, database, or accounts unless explicitly requested. Do not start a recording, access a real calendar, enroll a voice, or send a meeting transcript to an external provider merely to test. Use synthetic fixtures, explicit opt-in and verified platform permissions. Never commit secrets, raw meeting recordings, voice profiles, or local credentials.
