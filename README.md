# BudgetOS — iOS IPA workspace

This repository is the isolated iOS build workspace for BudgetOS.

## Active development target

- Repository: `balabalaji15/Budget-OS-IPA-iOS`
- Working branch: `ios-v0.3.0-reference-recreation`
- Product name: `BudgetOS`
- Bundle identifier: `com.balabalaji.budgetos`
- Current app version: `0.3.1`
- iOS build number: `14`

The Android `Budget-planner` repository and unrelated branches are not modified by this iOS workflow.

## App architecture

The existing BudgetOS web application is retained and packaged for iOS with Tauri v2. This avoids replacing working application logic with a separate rewrite.

- `index.html`: primary screen structure, styling and local-first application logic.
- `ios-feature-pack.js`: onboarding, savings goals, recurring payments, card references and Android backup migration.
- `ios-reference-layer.js`: iOS reference styling, overview widgets, spending comparison and navigation refinements.
- `ios-complete-acceptance.js`: category details, loan editing and payment ledger, net-worth asset/liability records, spending exports, saved JARVIS conversation history and Glass appearance.
- `BudgetOS-iOS-Preview.html`: standalone browser preview with fictional demo data.

New native installs use a blank personal finance store and first-run setup. The standalone browser preview retains fictional demo figures. Existing local data is loaded through the current storage key and legacy migration key; the bundle identifier remains unchanged.

## Build and distribution

The GitHub Actions workflow runs on pushes to `ios-v0.3.0-reference-recreation` and can also be started manually.

The workflow now supports two modes. When all four GitHub Actions secrets are configured — `APPLE_DEVELOPMENT_TEAM`, `IOS_CERTIFICATE`, `IOS_CERTIFICATE_PASSWORD` and `IOS_MOBILE_PROVISION` — it attempts a **signed Development IPA** using Tauri's `debugging` export method and verifies the embedded provisioning profile and code signature. When they are incomplete, it creates the **unsigned SideStore IPA** instead. The development provisioning profile must include the intended iPhone UDID. App Store Connect / TestFlight distribution is not configured by this Development-signing path.

Workflow: [BudgetOS iOS IPA (SideStore)](../../actions/workflows/ios-build.yml)

Before building, CI syntax-checks the JavaScript files and extracts/checks the inline application script, then runs the Vite and Tauri iOS build steps. IPA packaging is validated for the presence of `Payload/BudgetOS.app/`.

## Verification boundaries

A successful GitHub Actions build proves that the configured macOS runner compiled and packaged an IPA. It does not by itself prove successful installation or runtime behavior on a physical iPhone. Physical-device testing remains a separate acceptance step.
