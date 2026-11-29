# BudgetOS Native iOS Feature Parity

This inventory is derived from the original `main` branch source files:
- `index.html`
- `ios-feature-pack.js`
- `ios-reference-layer.js`
- `drive-sync.js`

The native iOS branch must preserve behavior and data semantics while replacing the HTML/CSS/JavaScript presentation and runtime with SwiftUI and native iOS APIs. Do not modify the main branch.

## Existing core data contract

The original local database key is `budgetos-local-v1` (with legacy read fallback `budgetos-webview-v3`). The base database contains:
- `income`
- `categories[]`: id, name, kind (expense/saving), budget, icon, group, and optional fixedEnabled/dueDay metadata
- `entries[]`: date, type, category, amount, note, paymentMethod, plus IDs and optional metadata
- `loans[]`
- `assets[]`
- `liabilities[]`
- `settings`: animations, glow, smooth and additional UI settings
- `theme`, `profile`

The iOS feature pack extends this database with:
- `goals[]`
- `recurringPayments[]`
- `paymentCards[]` (nickname/issuer/network/last4/limit/used only; never full PAN/CVV/PIN)
- `bankAccounts[]`
- `chatHistory[]`
- `jarvisMemory[]`
- `onboarding`, `auth`, and Android-import metadata

## Screen and behavior parity checklist

### Primary navigation
- [ ] Home dashboard: month selector, income/spending/remaining, fixed commitments, other category budgets, monthly overview, budget-use and savings-progress indicators, EMI and bill counts.
- [ ] Budget: all/expense/saving filters; category cards; add/edit/delete category; category name, icon, type, budget, group, fixed commitment and due-day settings.
- [ ] Quick Add: transaction, income, expense, category, loan and fixed-bill actions.
- [ ] Spending: month selection, overview, transaction list, six-month trend chart, month comparison, category breakdown and totals.
- [ ] Net Worth: net worth calculation, assets/liabilities totals and expandable Accounts, Investments, EMIs & Loans sections.
- [ ] EMI Tracker: loan cards, add/edit/delete loan, active/closed filters, repayment progress and loan metadata.
- [ ] Jarvis: chat history, quick prompts, voice input, local memory/remember command and finance-aware answers.
- [ ] Insights: locally computed financial suggestions.
- [ ] Settings and Appearance: profile, dark/light theme, accent colors, notifications, backup/restore, manage data, app lock, about, animation/glow/smooth and UI/text scale preferences.
- [ ] More: EMI, Jarvis, Insights, Settings and Appearance routes.

### Additional feature pack
- [ ] First-run onboarding: profile name, monthly income, category selection/budgets, priority and skip/resume behavior.
- [ ] Savings goals: create/edit/delete and target/saved progress.
- [ ] Recurring payments: create, pause/resume, frequency and due day.
- [ ] Payment cards: add/remove safe card references; store last four digits only.
- [ ] Budget Coach and monthly report.
- [ ] Transaction CSV export.
- [ ] Standard local backup export/import.
- [ ] Full Android backup import, including monthly transactions, categories, loans, assets, liabilities, goals and safe payment-card metadata.
- [ ] Google Drive backup/restore, sign-in, token refresh and disconnect.

## Native implementation requirements

- SwiftUI views for every screen and sheet; no WKWebView, HTML, CSS or JavaScript in the shipped app.
- Native safe-area-aware layout, scrolling and navigation; no fixed pixel viewport hacks or duplicate safe-area insets.
- Local-first persistence with explicit versioned JSON migration preserving existing data. Do not reset or overwrite existing user data during migration.
- Swift Charts for spending trends/comparison and progress visuals.
- Keychain for OAuth tokens and URLSession for Drive APIs; replace Tauri-only auth/http/secure-keystore dependencies with native equivalents.
- Native file importer/exporter and share sheet for backups/CSV.
- Preserve existing calculation rules and date/month behavior.
- Use fictional placeholder data only in previews and screenshots.

## Current status

The current branch still contains a SwiftUI shell around WKWebView. That is not feature parity and is not an acceptable final implementation. This checklist is the acceptance gate for the native rewrite. A successful archive alone does not mean the migration is complete; each applicable item must be implemented and tested.
