# BudgetOS — iOS / SideStore IPA workspace

This private repository is the isolated iOS build workspace for BudgetOS.

## Source
The app is sourced from [balabalaji15/Budget-OS-for-IOS](https://github.com/balabalaji15/Budget-OS-for-IOS):
- App UI and iOS feature layer: `index.html`, `ios-feature-pack.js`, `manifest.webmanifest`, and icons from its `main` branch.
- Tauri v2 iOS scaffold from its `ios-tauri-build` branch.
- The Android `Budget-planner` repository is not used.

## SideStore build
Every push to `main` (and manual workflow run) builds the frontend, generates the Tauri Xcode project, compiles an **unsigned device .app**, packages it as an IPA, uploads the IPA as a GitHub Actions artifact, and publishes a GitHub prerelease.

Workflow: [BudgetOS iOS IPA (SideStore)](../../actions/workflows/ios-build.yml)

### Signing and Team ID
This workflow deliberately does not sign the app with an Apple Developer certificate. Tauri's project generator currently requires a non-empty team field, so the workflow supplies a fake placeholder only during project generation. Xcode compilation explicitly disables code signing. The resulting IPA is intended to be imported into SideStore, which signs it with the user's Apple Account.

No Apple Developer Team ID, paid membership, certificate, provisioning profile, or signing secrets are required for this unsigned build. SideStore/free Apple Account limits and device compatibility still apply. If SideStore rejects the generated IPA, inspect its import/signing error before changing the build pipeline.

## Important
- This is a SideStore sideloading build, not an App Store/TestFlight release.
- The IPA is unsigned at build time; SideStore is expected to re-sign it on-device.
- Keep the source repository and Android repository untouched.
