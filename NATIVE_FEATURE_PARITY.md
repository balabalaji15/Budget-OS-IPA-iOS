# BORA Native iOS — Screenshot Parity & Feature Inventory

This checklist is based on the ten screenshot references supplied for the BORA iOS redesign. The screenshots define the visual hierarchy and interaction model; app data remains driven by the user's existing local records.

## Architecture and preservation requirements

- [x] Primary app UI implemented with SwiftUI rather than a WKWebView/HTML wrapper.
- [x] Native Swift Charts used for category distribution, month trends and budget visuals.
- [x] Native iOS Liquid Glass effects applied to key navigation and selection controls, with purple/cyan/pink tinting.
- [x] Existing local-first data store and database key `budgetos-local-v1` retained.
- [x] Existing Google account / Keychain / Google Drive backup and restore services left in place.
- [x] Existing Bora AI and Gemini assistant layer left in place.
- [x] BORA visible branding retained while legacy internal persistence and project identifiers are preserved.
- [ ] Xcode archive and physical-device interaction/visual comparison completed after these source changes.

## Screen-by-screen checklist

### 1. Home dashboard
- [x] Greeting/title and month selector.
- [x] Remaining balance hero card with hide/show.
- [x] Income, spent, commitments and monthly-out metric cards.
- [x] Gemini and Bora AI shortcuts.
- [x] Monthly spending chart with this/last month comparison.
- [x] Top expense categories.
- [x] Budget-health gauge.
- [x] Recent activity with route to complete spending history.

### 2. Commitments and Monthly Out detail sheets
- [x] Dedicated native detail sheet for each summary card.
- [x] Total allocation, spent/used progress and remaining calculation.
- [x] Category rows and EMI/loan summary rows for commitments.

### 3. Budget — By Category
- [x] Month selector and monthly budget summary.
- [x] Spent/remaining/allocated summary and usage ring.
- [x] Category icon, budget, spent, progress, remaining and edit route.
- [x] Add/edit category route.

### 4. Budget — By Type
- [x] Commitments, Monthly Out, Savings, Investment and Emergency group summaries.
- [x] Group budgets, spent totals, counts and remaining amounts.
- [x] Route back to category-level detail.

### 5. Budget — Insights
- [x] Remaining, total spent, monthly budget and previous-month comparison.
- [x] Spending by type chart and category breakdown.
- [x] Budget health card and locally calculated BORA insight.

### 6. Spending — Overview
- [x] Total spent, budget usage, remaining amount and average per day.
- [x] Spending by category chart/list.
- [x] Recent transactions.
- [x] Spending insight and BORA tip.

### 7. Spending — Transactions
- [x] Search by category/note.
- [x] Filter by all, commitments, monthly out, savings, investment, emergency and income.
- [x] Sort by transaction date.
- [x] Transaction type, date, category/note and amount.
- [x] Load-more pagination and income/expense/net totals.

### 8. Spending — Trends
- [x] Spending Trend and Category Trend selector.
- [x] Monthly expense chart with budget reference.
- [x] Six- and twelve-month display options.
- [x] Average/day, highest and lowest values.
- [x] Spending distribution chart.

### 9. Net Worth and Accounts & Holdings
- [x] Assets, liabilities, equity/net worth and growth summary.
- [x] Net-worth history snapshots and trend line.
- [x] Assets and liabilities distribution cards.
- [x] Bank Accounts, Investments, Gold, Other Assets, Loans & EMIs, and Other Liabilities sections.
- [x] All/Assets/Liabilities filters and search.
- [x] Add/edit/delete bank accounts with account type, bank name, last four digits, balance and Include in Net Worth toggle.
- [x] Add/edit/delete investments, gold and other assets.
- [x] Add/edit/delete other liabilities.
- [x] Add/edit/delete loans with principal, outstanding balance, EMI, tenure, paid count, interest rate and dates.
- [x] Management feature row for account/holding edits, classification, current value updates, EMI progress and net-worth updates.

### 10. Add New quick action sheet
- [x] Large Income and Expense actions.
- [x] Category, Commitment and Asset/Loan actions.
- [x] Native presentation sheet with Liquid Glass/tinted surfaces.

## Theme and native interaction checklist
- [x] Light mode, Dark mode and Pure Black mode option.
- [x] Purple, Blue, Pink, Green, Orange and Black accent styles, separate from System, Light, Dark and Pure Black appearance modes.
- [x] Native Liquid Glass floating dock: Home, Budget, Spending and Net Worth.
- [x] Separate purple Add button.
- [x] Native selected-tab animation and touch feedback.
- [x] Compact, slow/eased pull-to-refresh with a short reveal distance.
- [x] Compact syncing indicator and BORA sync status.
- [ ] Verify Light theme contrast on each screen using an iPhone build.
- [ ] Compare layout, spacing, type scale, icon placement and all sheet states against supplied screenshots on-device.
- [ ] Confirm all flows with live local data and Google Drive account sync.

## Data rules

- Use existing records for totals, charts, category names, loans, holdings and recent transactions.
- Do not seed the financial amounts visible in the reference screenshots into a real user database.
- Preserve historical local data and existing cloud-login/backup identity.
- Net-worth snapshots are retained in the existing store and written only when the monthly aggregate values change.
