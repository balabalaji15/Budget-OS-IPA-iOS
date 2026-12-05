# BORA — Native Swift iOS

This branch contains the native SwiftUI implementation of **BORA for iOS**. The shipped application screens are implemented with SwiftUI and native iOS controls. The archived `NativeBudgetOS/WebApp/` directory is retained as repository/reference material; it is not used as a WKWebView wrapper for the primary application interface.

## Native architecture

- App lifecycle and all primary screens: SwiftUI.
- Charts and financial visualisations: Swift Charts.
- Liquid Glass controls: SwiftUI `glassEffect(_:in:)`, tinted glass and `GlassEffectContainer` on iOS 26 and later.
- Local-first data: the existing `budgetos-local-v1` JSON store and migration path are retained so existing user data is not reset.
- Cloud identity and sync: the existing native Google account and Google Drive services remain the shared account/backup architecture.
- Assistant: the existing Bora AI and Gemini assistant integrations are retained; the screen redesign does not replace their service/model layer.
- Deployment target: iOS 26.0.
- CI build packaging: manual Codemagic unsigned IPA workflow.

## Screenshot-led screen inventory

The current native screen implementation is organised around these ten supplied design references:

1. Home dashboard — remaining balance, income/spent/commitment/monthly-out summaries, Gemini and Bora AI shortcuts, monthly spending, top expenses, budget health and recent activity.
2. Commitment and Monthly Out detail sheets — allocation summary, usage progress, item breakdown and remaining amounts.
3. Budget by Category — month selection, monthly budget summary, category progress, spending and remaining amount, add/edit categories.
4. Budget by Type — Commitments, Monthly Out, Savings, Investment and Emergency group summaries.
5. Budget Insights — key metrics, spending breakdown, leading categories, budget health and a locally grounded insight.
6. Spending Overview — total spent, budget usage, category breakdown, recent transactions and insight cards.
7. Spending Transactions — search, type filters, sorting, transaction rows, incremental loading and income/expense/net totals.
8. Spending Trends — spending/category trend switch, monthly chart, budget reference, average/highest/lowest summaries and spending distribution.
9. Net Worth and Accounts & Holdings — assets/liabilities/net worth, trend history, breakdowns, bank accounts, investments, gold, loans/EMIs and other liabilities; add/edit/delete forms and management actions.
10. Add New quick action sheet — Income and Expense cards plus Category, Commitment and Asset/Loan actions.

Financial values are calculated from the user's existing local records. Values shown in design-reference screenshots are not inserted as sample data.

## Appearance and motion

- System, Light, Dark and Pure Black appearance modes.
- Purple, Blue, Pink, Green, Orange and monochrome Black accent styles; Black accent and Pure Black appearance are independent settings.
- Purple, blue, pink, green and orange accent styles.
- Native Liquid Glass bottom navigation with four tabs and a separate central Add button.
- Compact pull-to-refresh header with a deliberately short visual travel distance and eased pull response.
- Native sheets, menus, controls, touch feedback and animated transitions.
- Glass effects are used selectively on key controls; ordinary information cards use native materials and tinted surfaces to avoid unnecessary glass rendering cost.

## Data and integration safeguards

- Preserve local database keys, existing financial records and migration behavior.
- Preserve the Google account selection, Keychain token storage, Google sign-in, Drive backup and restore flow.
- Preserve Bora AI/Gemini assistant entry points and their current service layer.
- Keep app display identity as BORA while retaining legacy persistence identifiers and bundle/project internals where changing them could break data or sign-in continuity.
- The screenshots are presentation references, not a source of real financial data.

## Build and verification

The Codemagic workflow remains manual-only and packages an unsigned IPA. This source update has not itself been built or installed on a physical iPhone. A successful Swift parse/archive and a physical-device visual/interaction review are still required before calling screenshot parity verified.

## Branch and build status

`new-bora` is the active working branch for this BORA iOS implementation. It has been fast-forwarded to the native SwiftUI implementation previously developed on `experiment/swift-native-ios`, preserving commit history and avoiding a force push. Keep future BORA iOS UI and feature work on `new-bora`.

Codemagic remains the intended manual-only build path for the unsigned IPA. This source branch update does not trigger GitHub Actions. The current source has not been verified by a successful Codemagic archive, IPA installation, or physical-iPhone interaction test; those checks remain required before release.
