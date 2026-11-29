# BudgetOS — Native Swift iOS Experiment

This is an isolated SwiftUI experiment branch. It does not alter the existing Tauri/HTML app or main branch.

## Build
Open NativeBudgetOS/BudgetOS.xcodeproj in Xcode, or use the branch-only GitHub Actions workflow. CI archives for iOS with code signing disabled and packages an unsigned IPA for later SideStore/AltStore signing.

## Implemented native baseline
- SwiftUI app lifecycle and native navigation.
- Five primary tabs: Home, Budget, Add Entry, Spending, Net Worth.
- Secondary screens: EMIs & Loans, JARVIS, Settings, category detail.
- Local persistence using Codable and UserDefaults.
- Add transactions, categories and loans; mark EMI paid; calculated budget and net-worth summaries.
- Purple/dark visual system, theme selector, UI/text scaling controls.
- Centered Google sign-in entry and centered onboarding.

## Google authentication and cloud sync
The Google sign-in screen is present, but authentication is not faked. Add Firebase iOS SDK, GoogleService-Info.plist, enable Google provider in Firebase Authentication, configure Google OAuth client ID and URL scheme, then implement Firebase Auth + Firestore sync and security rules. Until configured, device-only mode is available.

## Branch boundary
Only .github/workflows/native-swift-ios.yml runs for pushes and pull requests targeting experiment/swift-native-ios. The existing main branch and Tauri IPA workflow remain unchanged.
