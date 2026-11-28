# BudgetOS iOS port — implementation and verification status

## Source of truth and safety boundaries

- Work only in `balabalaji15/Budget-OS-IPA-iOS`, branch `ios-v0.3.0-reference-recreation`.
- Keep `com.balabalaji.budgetos` unchanged to preserve the installed app identity and local WebView data container.
- Do not modify the Android `Budget-planner` repository or unrelated branches.
- Financial values shown in the standalone browser preview are fictional demo values. New native installs start with empty user records and first-run setup; imported or existing local records are retained.

## App implementation

The application continues using its existing HTML/CSS/JavaScript interface packaged through Tauri v2. It is not a native SwiftUI rewrite.

Primary screen structure retained:
- Home / Dashboard
- Budget Management
- Spending Analytics
- Net Worth
- EMIs & Loans
- JARVIS
- Add Entry
- Settings

Additional flows present in the source:
- Onboarding with profile, income, category and priority setup.
- Category create/edit/delete, detail view, month-to-date usage, recent transactions, reorder and archive.
- Spending overview, trends and current-versus-previous-month comparison.
- CSV export and print-to-PDF report.
- Account and investment lists; separate other-asset and liability management tied to the net-worth totals.
- Loan create/edit/detail, installment status, EMI payment recording and payment history.
- Local JARVIS rule-based financial summaries, quick prompts and locally persisted conversation history.
- Savings goals, recurring payment rules, payment-card references and Android full-backup import through the feature pack.
- Dark/light styling plus a Glass appearance preset.
- Local JSON backup export and restore.

## Data and integration limits

- The app currently uses local-first browser/WebView storage. A production cloud account, authentication backend and cross-device synchronization are not configured by this repository.
- JARVIS currently provides local rule-based responses over app records. A live hosted LLM/gateway connection is not configured in this branch.
- The Settings UI exposes notification and app-lock locations, but native iOS notification scheduling and Face ID / Touch ID enforcement need native Tauri/iOS plugin integration and physical-device testing before they can be considered complete.
- CSV export is available. The PDF action opens a printable report; final PDF output depends on the iOS/WebView print workflow.
- App UI and data updates have not yet been tested on a physical iPhone.

## iOS packaging

- Framework: Tauri v2 with a Vite frontend.
- Version: `0.3.1`.
- iOS bundle build number: `14`.
- Bundle identifier: `com.balabalaji.budgetos`.
- CI runner: macOS 15.
- Build distribution: unsigned device IPA intended for SideStore signing.

The workflow supports a signed Development export when these GitHub Actions secrets are configured: `APPLE_DEVELOPMENT_TEAM` (Apple Team ID), `IOS_CERTIFICATE` (base64-encoded Apple Development .p12), `IOS_CERTIFICATE_PASSWORD` (the .p12 export password), and `IOS_MOBILE_PROVISION` (base64-encoded development .mobileprovision for the same bundle ID and target iPhone). With complete secrets the workflow uses Tauri's `--export-method debugging` and verifies `codesign` plus the embedded profile. If they are missing or incomplete, the workflow deliberately falls back to the unsigned SideStore IPA. App Store Connect / TestFlight export and Ad Hoc export are separate distribution paths and are not enabled by this Development-signing configuration.

## Acceptance checklist

- [x] Isolated iOS repository and working branch.
- [x] Existing Tauri iOS scaffold and bundle identifier retained.
- [x] Eight primary screens and five-item bottom navigation retained.
- [x] Additive category, spending, net-worth and loan detail workflows added.
- [x] Native fresh-install defaults separated from fictional browser-preview data.
- [x] CI JavaScript syntax validation added.
- [x] Unsigned device IPA packaging workflow runs on macOS.
- [ ] Validate the latest completion-layer CI run and inspect the artifact.
- [ ] Install and test on a physical iPhone.
- [ ] Complete native Face ID / Touch ID and notification integration.
- [ ] Configure and validate live JARVIS service integration.
- [ ] Export and verify a genuinely signed IPA after Apple signing credentials are supplied.
