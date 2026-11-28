# iOS port status and implementation checklist

## Source audit (confirmed from the source archive's ZIP directory)

The source archive contains:
- Android Gradle project files: `build.gradle`, `settings.gradle`, `gradle.properties`, `app/build.gradle`.
- Android native code: `app/src/main/AndroidManifest.xml` and Kotlin classes under `app/src/main/java/com/budgetos/app/`.
- Main web UI: `app/src/main/assets/index.html` and root `app.js`.
- Web/Firebase integration assets and rules under `firebase-sync/`.
- Android CI workflow templates under `ci/`.
- UI, Jarvis and release notes.

## What this means

The current package is an Android application with an embedded web interface. It does not contain `src-tauri/`, a Tauri configuration, an iOS Xcode project, or an IPA export configuration. Therefore, simply renaming/copying the Android project would not create a working iPhone app.

## Port work sequence

- [x] Verify the new repository exists and is private.
- [x] Preserve a byte-for-byte copy of the original source ZIP in this repository.
- [x] Record the Android/iOS separation boundary.
- [ ] Extract and review the web UI source files.
- [ ] Create a Tauri v2 shell and adapt web/native bridges.
- [ ] Audit Firebase authentication, persistence and URL handling on iOS.
- [ ] Replace Android-only Kotlin features with iOS equivalents or documented alternatives.
- [ ] Add iOS icons, launch screen, permissions and bundle identifier.
- [ ] Add macOS/Xcode CI and signed IPA export.
- [ ] Add SideStore source metadata and validate update installation.

## Signing and distribution prerequisites

A GitHub Actions macOS runner with Xcode is required for iOS builds. A signed IPA also requires an Apple signing identity and provisioning configuration. Store credentials only in GitHub Actions secrets; do not place them in source files. SideStore refresh/installation does not remove the need for correct signing.

## Non-goals

- Do not modify `balabalaji15/Budget-planner`.
- Do not change Android build workflows.
- Do not claim an IPA exists until a real signed build has completed successfully.
