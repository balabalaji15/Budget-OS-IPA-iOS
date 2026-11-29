# BudgetOS Native Swift Experiment

This is an isolated native SwiftUI experiment. It does not replace or modify the existing Tauri/HTML IPA build.

- Branch: `experiment/swift-native-v1.0`
- UI: SwiftUI, native iOS navigation, forms, sheets, Charts.
- Persistence: Codable state in UserDefaults for this prototype.
- Workflow: `.github/workflows/swift-native-ios.yml` runs only for pushes and pull requests targeting this experiment branch, plus manual dispatch when selected on this branch.
- Build: XcodeGen creates an Xcode project; GitHub Actions compiles an unsigned iPhoneOS app and packages an IPA for SideStore.

## Current implementation scope

The native prototype includes Home, Budget, Add Entry, Spending, Net Worth, EMIs & Loans, JARVIS, Settings, first-run onboarding, local persistence, editable category/entry/loan flows, and theme/display controls.

## Not yet production-connected

Google Sign-In, Firebase Authentication/Firestore cloud sync, live JARVIS AI, notifications, bank integrations, investment feeds, export, biometric lock and secure migration from the existing web/Tauri app require their respective credentials, services and implementation/testing. The Google sign-in entry currently explains the missing configuration; it does not fake authentication.

This experiment uses a separate bundle ID `com.balabalaji.budgetos.native`, so it can be installed alongside the existing app without overwriting its local data.
