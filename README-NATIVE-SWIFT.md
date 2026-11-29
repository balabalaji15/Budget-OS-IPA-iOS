# BudgetOS — Native Swift iOS Experiment

This branch packages the **same BudgetOS iOS web application source used by the repository's main branch** inside a native SwiftUI + WKWebView iOS application shell. The source HTML, feature pack, reference layer, and Drive-sync module are kept under `NativeBudgetOS/WebApp/`.

## Architecture

- Native application lifecycle and window: SwiftUI.
- Main application UI and feature behaviour: the same bundled HTML/CSS/JavaScript source as the main iOS IPA app.
- Web rendering: WKWebView with persistent WKWebsiteDataStore.
- Local app data: the existing app's local-first browser storage.
- iPhone layout: safe-area-aware responsive viewport, designed around iPhone 13's 390 × 844 pt logical display.
- Deployment target: iOS 26.0.
- CI: GitHub Actions on macOS 26 / Xcode 26.

## Parity approach

The native experiment intentionally reuses the source app rather than reimplementing its screens with a smaller set of SwiftUI demo views. This preserves the source app's existing navigation, feature screens, tables, columns, forms, labels, and interaction logic as the baseline.

## Important integration gap

The main app's Google Drive sync module currently imports Tauri-specific authentication, HTTP, and secure-keystore plugins. Those APIs are not automatically available inside a standalone WKWebView shell. A Swift native authentication/secure-storage bridge is still required before Google sign-in and Drive backup/restore can be considered functional in this experiment. Do not treat those cloud-sync controls as verified until that bridge is implemented and tested.

## Build

Open `NativeBudgetOS/BudgetOS.xcodeproj` in Xcode 26 or use the branch-only GitHub Actions workflow. The workflow builds the iOS Simulator target and archives an unsigned iOS app for later signing. A successful CI archive does not replace a physical iPhone 13 install and UI test.

## Branch isolation

All experiment work is isolated to `experiment/swift-native-ios`. The existing main branch and its Tauri iOS workflow are not modified.
