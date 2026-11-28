# iOS source and IPA port status

Correct source: `balabalaji15/Budget-OS-for-IOS`.

- Full BudgetOS iOS app UI copied from its `main` branch: `index.html`, `ios-feature-pack.js`, `manifest.webmanifest`, and icons.
- Tauri v2 iOS scaffold copied from its `ios-tauri-build` branch.
- Existing iOS build workflow adapted to this repository's `main` branch and Ad Hoc IPA export.
- Android `Budget-planner` and its Android source archive are excluded.

## Implementation
- [x] Verify existing iOS repository and iOS build branch.
- [x] Copy iOS app entry point, feature pack and icons.
- [x] Copy Tauri v2 Rust scaffold and capabilities.
- [x] Configure Vite to bundle the iOS app into Tauri's frontend directory.
- [x] Adapt macOS workflow for simulator build and signed Ad Hoc IPA export.
- [ ] Run GitHub Actions and resolve build errors.
- [ ] Configure and validate Apple signing secrets and Ad Hoc provisioning profile.
- [ ] Verify IPA installation and launch on target iPhone.
- [ ] Add SideStore source metadata after a valid IPA release exists.

Bundle identifier retained: `com.balabalaji.budgetos`. Do not copy or modify Android project files or workflows.
