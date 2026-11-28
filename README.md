# BudgetOS — iOS IPA workspace

This private repository is the isolated iOS/IPA build workspace for BudgetOS.

## Source
The app is sourced from [balabalaji15/Budget-OS-for-IOS](https://github.com/balabalaji15/Budget-OS-for-IOS):
- App UI and iOS feature layer: `index.html`, `ios-feature-pack.js`, `manifest.webmanifest`, and icons from its `main` branch.
- Tauri v2 iOS scaffold and original iOS workflow from its `ios-tauri-build` branch.
- The Android `Budget-planner` repository is not used.

## Build
GitHub Actions runs on `macos-15`, builds the frontend, initializes the Tauri iOS project and exports an Ad Hoc IPA when signing secrets are configured.

Required Actions secrets:
- `IOS_CERTIFICATE`: base64-encoded Apple signing certificate (.p12)
- `IOS_CERTIFICATE_PASSWORD`: password for that .p12
- `IOS_MOBILE_PROVISION`: base64-encoded Ad Hoc provisioning profile matching the Bundle ID and registered iPhone UDID(s)
- `APPLE_DEVELOPMENT_TEAM`: Apple Developer Team ID, if required

Keep all signing material in GitHub Actions secrets. Never commit certificates, profiles, private keys, or passwords. A simulator build is not an installable iPhone IPA.
