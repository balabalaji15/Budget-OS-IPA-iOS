# BudgetOS — iOS port workspace

This private repository is dedicated to the iOS version of BudgetOS. The original Android repository, `balabalaji15/Budget-planner`, remains the source of truth for Android and is not modified by this project.

## Source snapshot

- `source-archive/BudgetOS_Fixed_Source.zip` is a byte-for-byte copy of the source archive from the Android repository.
- The archive contains an **Android Gradle application** (AndroidManifest.xml, Kotlin MainActivity, Gradle build files) and a web UI (HTML/JavaScript). It is not already a Tauri/iOS project.
- The Android archive is preserved here for reference. Android-specific files must not be treated as an iOS app or copied blindly into an iOS build.

## iOS port strategy

1. Inspect and extract the web UI layer from the preserved archive.
2. Create a Tauri v2 project around the web UI, keeping iOS-specific capabilities isolated.
3. Replace Android-only integrations (native Kotlin services, Android manifest permissions, Android billing/notifications) with appropriate iOS/Tauri implementations.
4. Configure the iOS bundle identifier, app icons, permissions and signing.
5. Add a macOS GitHub Actions workflow using Xcode to build and export a signed IPA.
6. Add SideStore-compatible release metadata only after a valid, signed IPA can be produced.

## Build status

**Not yet IPA-buildable.** This repository currently contains the original source archive and porting documentation. A signed IPA requires a completed iOS port, macOS/Xcode build, and valid Apple signing/provisioning. No IPA or successful iOS build is claimed at this stage.

## Safety boundary

Do not push changes to the Android repository from this workspace. Keep iOS work on this repository's branches only. Never commit Apple certificates, private keys, provisioning profiles, API tokens, Firebase service-account keys, or other secrets.
