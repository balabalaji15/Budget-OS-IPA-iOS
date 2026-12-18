import SwiftUI
#if canImport(WidgetKit)
import WidgetKit
#endif

// MARK: - Local-first data store with cached monthly aggregates & file persistence

@MainActor
final class BudgetStore: ObservableObject {
    @Published var db: [String: Any] = [:] {
        didSet { invalidateDerivedCache() }
    }
    @Published var selectedMonth = Calendar(identifier: .gregorian).startOfMonth {
        didSet { invalidateDerivedCache() }
    }
    @Published var alertMessage: String?
    @Published var showingAlert = false
    @Published private(set) var syncRevision = 0
    @Published private(set) var themeRevision = 0

    static let validAppearanceModes: Set<String> = ["system", "light", "dark", "black"]
    static let validVisualThemes: Set<String> = ["purple", "blue", "pink", "green", "orange", "black", "ember"]

    private let gregorianCalendar = BoraDateFormatters.gregorianCalendar
    private var lastPersistedData: Data?

    // Cached derived aggregates to avoid O(N) re-filtering on every SwiftUI frame
    private var cachedMonthKey: String?
    private var cachedMonthEntries: [[String: Any]]?
    private var cachedRecordedIncome: Double?
    private var cachedExpenses: Double?
    private var cachedSavings: Double?
    private var cachedExpenseByCategory: [String: Double]?
    private var cachedAssetsTotal: Double?
    private var cachedLiabilitiesTotal: Double?

    private func invalidateDerivedCache() {
        cachedMonthKey = nil
        cachedMonthEntries = nil
        cachedRecordedIncome = nil
        cachedExpenses = nil
        cachedSavings = nil
        cachedExpenseByCategory = nil
        cachedAssetsTotal = nil
        cachedLiabilitiesTotal = nil
    }

    init() {
        load()
        syncThemeUserDefaults(bumpRevision: true)
    }

    private func sanitizedMode(from raw: Any?) -> String {
        let candidate = (raw as? String ?? "dark").lowercased()
        return Self.validAppearanceModes.contains(candidate) ? candidate : "dark"
    }

    private func sanitizedVisualTheme(from raw: Any?) -> String {
        let candidate = (raw as? String ?? "purple").lowercased()
        return Self.validVisualThemes.contains(candidate) ? candidate : "purple"
    }

    private func syncThemeUserDefaults(bumpRevision: Bool) {
        let settings = db["settings"] as? [String: Any] ?? [:]
        let mode = sanitizedMode(from: settings["mode"] ?? UserDefaults.standard.string(forKey: "budgetos.appearance.mode"))
        let visual = sanitizedVisualTheme(from: settings["visualTheme"] ?? UserDefaults.standard.string(forKey: "budgetos.visualTheme"))
        UserDefaults.standard.set(mode, forKey: "budgetos.appearance.mode")
        UserDefaults.standard.set(visual, forKey: "budgetos.visualTheme")
        if bumpRevision {
            themeRevision &+= 1
        }
    }

    func setSystemColorScheme(_ scheme: ColorScheme) {
        let isLightSystem = (scheme == .light)
        let current = UserDefaults.standard.bool(forKey: "budgetos.systemIsLight")
        if current != isLightSystem {
            UserDefaults.standard.set(isLightSystem, forKey: "budgetos.systemIsLight")
            if themeMode == "system" {
                themeRevision &+= 1
            }
        }
    }

    private func load() {
        if let data = BoraStorageManager.loadRawData(),
           let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            db = object
            lastPersistedData = data
        } else {
            db = ["income": 0.0, "categories": [], "entries": [], "loans": [],
                  "assets": [], "liabilities": [], "goals": [], "recurringPayments": [],
                  "paymentCards": [], "bankAccounts": [], "netWorthSnapshots": [], "chatHistory": [], "boraMemory": [],
                  "settings": ["animations": true, "glow": true, "smooth": true],
                  "profile": [:], "theme": "purple", "onboarding": ["completed": false]]
            persist(syncable: false)
        }
        normalize()
        processDueScheduledEntries()
        publishWidgetSnapshot()
    }

    private func normalize() {
        if db["boraMemory"] == nil, let oldMemory = db["jarvisMemory"] as? [[String: Any]] {
            db["boraMemory"] = oldMemory
        }
        db.removeValue(forKey: "jarvisMemory")
        var currentSettings = db["settings"] as? [String: Any] ?? [:]
        for (oldKey, newKey) in [
            ("jarvisVoiceActivation", "boraVoiceActivation"),
            ("jarvisLanguage", "boraLanguage"),
            ("jarvisVoice", "boraVoice"),
            ("jarvisMemoryEnabled", "boraMemoryEnabled"),
            ("jarvisSuggestionsEnabled", "boraSuggestionsEnabled")
        ] {
            if currentSettings[newKey] == nil, let oldValue = currentSettings[oldKey] {
                currentSettings[newKey] = oldValue
            }
            currentSettings.removeValue(forKey: oldKey)
        }
        db["settings"] = currentSettings
        for name in ["categories", "entries", "loans", "assets", "liabilities", "goals",
                     "recurringPayments", "paymentCards", "bankAccounts", "netWorthSnapshots", "chatHistory", "boraMemory"] {
            if !(db[name] is [[String: Any]]) { db[name] = [[String: Any]]() }
        }
        if !(db["settings"] is [String: Any]) { db["settings"] = [:] }
        if !(db["profile"] is [String: Any]) { db["profile"] = [:] }
    }

    func reloadFromPersistence(markPendingSync: Bool = false) {
        guard let data = BoraStorageManager.loadRawData(),
              data != lastPersistedData,
              let restored = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return }
        lastPersistedData = data
        db = restored
        normalize()
        syncThemeUserDefaults(bumpRevision: true)
        let settings = db["settings"] as? [String: Any] ?? [:]
        BoraNotificationCenter.shared.refreshAll(
            settings: settings,
            categories: categories,
            recurring: recurring
        )
        publishWidgetSnapshot()
        if markPendingSync { syncRevision += 1 }
    }

    func persist(syncable: Bool = true) {
        if syncable {
            db["updatedAt"] = BoraDateFormatters.iso8601.string(from: Date())
        }
        guard JSONSerialization.isValidJSONObject(db),
              let data = try? JSONSerialization.data(withJSONObject: db, options: [.sortedKeys]) else { return }
        lastPersistedData = data
        try? BoraStorageManager.writeRawData(data)
        let settings = db["settings"] as? [String: Any] ?? [:]
        syncThemeUserDefaults(bumpRevision: false)
        if syncable { syncRevision += 1 }
        BoraNotificationCenter.shared.refreshAll(
            settings: settings,
            categories: categories,
            recurring: recurring
        )
        publishWidgetSnapshot()
    }

    func publishWidgetSnapshot() {
        let expenseCategories = categories.filter { ($0["kind"] as? String ?? "expense") == "expense" }
        let totalBudget = expenseCategories.reduce(0.0) { $0 + budgetAmount(for: $1) }
        let summaries = expenseCategories.compactMap { item -> BoraWidgetCategorySummary? in
            let name = (item["name"] as? String) ?? ""
            guard !name.isEmpty else { return nil }
            let budget = budgetAmount(for: item)
            let spent = spentExpense(forCategory: name)
            guard spent > 0 || budget > 0 else { return nil }
            return BoraWidgetCategorySummary(
                id: (item["id"] as? String) ?? name,
                name: name,
                icon: (item["icon"] as? String) ?? "💸",
                spent: spent,
                budget: budget
            )
        }
        .sorted { $0.spent != $1.spent ? $0.spent > $1.spent : $0.budget > $1.budget }
        let emiItems: [BoraWidgetEMIItem] = loans.compactMap { loan -> BoraWidgetEMIItem? in
            let emi = number(loan["emi"])
            let bal = number(loan["balance"] ?? loan["amount"])
            guard emi > 0 || bal > 0 else { return nil }
            let name = (loan["name"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let dueDayRaw = Int(number(loan["dueDay"]))
            var dueDay = (1...31).contains(dueDayRaw) ? dueDayRaw : 5
            if dueDayRaw == 0, let startStr = loan["startDate"] as? String,
               let parsed = BoraDateFormatters.dayKey.date(from: startStr) {
                dueDay = Calendar.current.component(.day, from: parsed)
            }
            return BoraWidgetEMIItem(
                id: (loan["id"] as? String) ?? (name.isEmpty ? UUID().uuidString : name),
                name: name.isEmpty ? "Loan EMI" : name,
                emi: emi,
                dueDay: dueDay,
                paidMonths: max(0, Int(number(loan["paid"]))),
                totalMonths: max(1, Int(number(loan["total"]))),
                balance: bal
            )
        }
        let totalMonthlyEMI = emiItems.reduce(0.0) { $0 + $1.emi }
        let cal = Calendar.current
        let todayDay = cal.component(.day, from: Date())
        func daysAhead(_ dueDay: Int) -> Int {
            dueDay >= todayDay ? dueDay - todayDay : (30 - todayDay + dueDay)
        }

        // Next recurring income day
        let incomeRec = recurring.filter { ($0["type"] as? String ?? "") == "income" }
        let nextIncomeDay: Int? = incomeRec.compactMap { row -> Int? in
            if let d = row["day"] as? Int, (1...31).contains(d) { return d }
            if let s = row["nextDate"] as? String, let parsed = BoraDateFormatters.dayKey.date(from: s) {
                return cal.component(.day, from: parsed)
            }
            return nil
        }.min(by: { daysAhead($0) < daysAhead($1) })

        // Next monthly requirement / fixed bill
        let billCandidates: [(name: String, amount: Double, day: Int)] = recurring.compactMap { row -> (String, Double, Int)? in
            guard (row["type"] as? String ?? "expense") != "income" else { return nil }
            let nm = (row["name"] as? String ?? row["category"] as? String ?? "Bill").trimmingCharacters(in: .whitespacesAndNewlines)
            let amt = number(row["amount"])
            var d = Int(number(row["day"]))
            if !(1...31).contains(d), let s = row["nextDate"] as? String, let parsed = BoraDateFormatters.dayKey.date(from: s) {
                d = cal.component(.day, from: parsed)
            }
            guard (1...31).contains(d) else { return nil }
            return (nm.isEmpty ? "Bill" : nm, amt, d)
        }.sorted { daysAhead($0.day) < daysAhead($1.day) }
        let nextBill = billCandidates.first

        // Last EMI payoff date countdown
        let lastEMIInfo: (name: String, endDate: String, monthsLeft: Int)? = loans.compactMap { loan -> (String, String, Int)? in
            let paid = max(0, Int(number(loan["paid"])))
            let total = max(1, Int(number(loan["total"])))
            let left = max(0, total - paid)
            guard left > 0 else { return nil }
            let nm = (loan["name"] as? String ?? "Loan EMI").trimmingCharacters(in: .whitespacesAndNewlines)
            let endStr = (loan["endDate"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            return (nm.isEmpty ? "Loan EMI" : nm, endStr, left)
        }.max(by: { $0.monthsLeft < $1.monthsLeft })

        let monthTitle = selectedMonth.formatted(.dateTime.month(.wide).year())
        let snapshot = BoraWidgetSnapshot(
            monthTitle: monthTitle,
            monthKey: monthKey,
            monthlyIncome: monthlyIncome,
            expenses: expenses,
            savings: savings,
            remainingBalance: monthlyIncome - expenses - savings,
            totalBudget: totalBudget,
            netWorth: assetsTotal - liabilitiesTotal,
            topCategories: Array(summaries.prefix(4)),
            upcomingEMIs: emiItems,
            totalMonthlyEMI: totalMonthlyEMI,
            nextIncomeDay: nextIncomeDay,
            nextBillName: nextBill?.name,
            nextBillAmount: nextBill?.amount,
            nextBillDueDay: nextBill?.day,
            lastEMIName: lastEMIInfo?.name,
            lastEMIEndDate: lastEMIInfo?.endDate,
            lastEMIMonthsLeft: lastEMIInfo?.monthsLeft,
            updatedAt: Date()
        )
        BoraWidgetSnapshotStore.save(snapshot)
        #if canImport(WidgetKit)
        WidgetCenter.shared.reloadAllTimelines()
        #endif
    }

    // MARK: - Collection & Typed Codable Accessors

    var categories: [[String: Any]] { db["categories"] as? [[String: Any]] ?? [] }
    var entries: [[String: Any]] { db["entries"] as? [[String: Any]] ?? [] }
    var loans: [[String: Any]] { db["loans"] as? [[String: Any]] ?? [] }

    // MARK: - Auto-Classification, Saving Goals & Advanced Expense Analysis

    func autoClassifyCategory(for note: String) -> String? {
        let lower = note.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        guard !lower.isEmpty else { return nil }
        let rules: [(keywords: [String], matchers: [String])] = [
            (["swiggy", "zomato", "food", "lunch", "dinner", "breakfast", "coffee", "tea", "cafe", "hotel", "restaurant", "grocery", "groceries", "milk", "snack"], ["food", "dining", "grocer"]),
            (["uber", "ola", "rapido", "petrol", "diesel", "fuel", "metro", "bus", "train", "auto", "cab", "flight", "ticket", "parking"], ["transport", "travel", "commute"]),
            (["amazon", "flipkart", "myntra", "shopping", "clothes", "shoes", "mall", "electronics"], ["shopping", "gear"]),
            (["rent", "eb", "electricity", "water", "wifi", "broadband", "jio", "airtel", "recharge", "gas", "bill", "maintenance"], ["rent", "utilit", "bill", "housing"]),
            (["netflix", "prime", "spotify", "movie", "cinema", "game", "youtube"], ["entertain"]),
            (["hospital", "pharmacy", "medicine", "doctor", "clinic", "health", "gym"], ["health", "medical"]),
            (["emi", "loan", "credit card", "interest"], ["emi", "loan", "debt"])
        ]
        let expenseCats = categories.filter { ($0["kind"] as? String ?? "expense") == "expense" }
        for rule in rules where rule.keywords.contains(where: { lower.contains($0) }) {
            if let found = expenseCats.first(where: { cat in
                let name = (cat["name"] as? String ?? "").lowercased()
                return rule.matchers.contains { name.contains($0) }
            })?["name"] as? String {
                return found
            }
        }
        return nil
    }

    func advancedExpenseAnalysis() -> (dailyAverage: Double, projectedMonthTotal: Double, weekdaySpend: Double, weekendSpend: Double, topSpikeCategory: String?, topSpikeAmount: Double) {
        let expenseRows = monthEntries.filter { ($0["type"] as? String) == "expense" }
        let total = expenseRows.reduce(0.0) { $0 + number($1["amount"]) }
        let cal = Calendar.current
        let dayOfMonth = max(1, cal.component(.day, from: Date()))
        let daysInMonth = cal.range(of: .day, in: .month, for: selectedMonth)?.count ?? 30
        let dailyAvg = total / Double(dayOfMonth)
        let projected = dailyAvg * Double(daysInMonth)

        var weekdaySpend = 0.0
        var weekendSpend = 0.0
        var byCat: [String: Double] = [:]
        for row in expenseRows {
            let amt = number(row["amount"])
            let cat = (row["category"] as? String) ?? "Other"
            byCat[cat, default: 0] += amt
            if let dateStr = row["date"] as? String, let parsed = BoraDateFormatters.dayKey.date(from: dateStr) {
                let wd = cal.component(.weekday, from: parsed)
                if wd == 1 || wd == 7 { weekendSpend += amt } else { weekdaySpend += amt }
            } else {
                weekdaySpend += amt
            }
        }
        let top = byCat.max(by: { $0.value < $1.value })
        return (dailyAvg, projected, weekdaySpend, weekendSpend, top?.key, top?.value ?? 0)
    }

    func savingGoalsSummary() -> (totalSaved: Double, totalTarget: Double, progressPercent: Int) {
        let saved = goals.reduce(0.0) { $0 + number($1["saved"]) }
        let target = goals.reduce(0.0) { $0 + number($1["target"]) }
        let pct = target > 0 ? Int(min(100, (saved / target) * 100).rounded()) : 0
        return (saved, target, pct)
    }
    var assets: [[String: Any]] { db["assets"] as? [[String: Any]] ?? [] }
    var liabilities: [[String: Any]] { db["liabilities"] as? [[String: Any]] ?? [] }
    var bankAccounts: [[String: Any]] { db["bankAccounts"] as? [[String: Any]] ?? [] }
    var netWorthSnapshots: [[String: Any]] { db["netWorthSnapshots"] as? [[String: Any]] ?? [] }
    var goals: [[String: Any]] { db["goals"] as? [[String: Any]] ?? [] }
    var recurring: [[String: Any]] { db["recurringPayments"] as? [[String: Any]] ?? [] }

    var typedCategories: [BoraCategory] { categories.map { BoraCategory(from: $0, fallbackMonthKey: monthKey) } }
    var typedEntries: [BoraEntry] { entries.map(BoraEntry.init(from:)) }
    var typedLoans: [BoraLoan] { loans.map(BoraLoan.init(from:)) }
    var typedAssets: [BoraAsset] { assets.map(BoraAsset.init(from:)) }
    var typedLiabilities: [BoraLiability] { liabilities.map(BoraLiability.init(from:)) }
    var typedGoals: [BoraGoal] { goals.map(BoraGoal.init(from:)) }
    var typedBankAccounts: [BoraBankAccount] { bankAccounts.map(BoraBankAccount.init(from:)) }
    var typedSnapshots: [BoraNetWorthSnapshot] { netWorthSnapshots.map(BoraNetWorthSnapshot.init(from:)) }

    var themeMode: String {
        sanitizedMode(from: (db["settings"] as? [String: Any])?["mode"])
    }
    var visualTheme: String {
        sanitizedVisualTheme(from: (db["settings"] as? [String: Any])?["visualTheme"])
    }
    var animationsEnabled: Bool { (db["settings"] as? [String: Any])?["animations"] as? Bool ?? true }
    var isLight: Bool {
        if themeMode == "light" { return true }
        if themeMode == "system" { return UserDefaults.standard.bool(forKey: "budgetos.systemIsLight") }
        return false
    }
    var preferredColorScheme: ColorScheme? {
        switch themeMode {
        case "light": .light
        case "dark", "black": .dark
        default: nil
        }
    }
    var appLockEnabled: Bool { (db["settings"] as? [String: Any])?["appLockEnabled"] as? Bool == true }
    var hasMeaningfulData: Bool {
        !categories.isEmpty || !entries.isEmpty || !loans.isEmpty ||
        !assets.isEmpty || !liabilities.isEmpty || !goals.isEmpty ||
        !bankAccounts.isEmpty || number(db["income"]) > 0
    }
    var onboardingComplete: Bool {
        if (db["onboarding"] as? [String: Any])?["completed"] as? Bool == true { return true }
        let profile = db["profile"] as? [String: Any] ?? [:]
        return !categories.isEmpty || !entries.isEmpty || number(db["income"]) > 0 ||
            !(profile["name"] as? String ?? "").isEmpty
    }

    var monthKey: String {
        if let cachedMonthKey { return cachedMonthKey }
        let parts = gregorianCalendar.dateComponents([.year, .month], from: selectedMonth)
        let key = String(format: "%04d-%02d", parts.year ?? 0, parts.month ?? 1)
        cachedMonthKey = key
        return key
    }

    var monthEntries: [[String: Any]] {
        if let cachedMonthEntries { return cachedMonthEntries }
        let key = monthKey
        let filtered = entries.filter { (($0["date"] as? String) ?? "").hasPrefix(key) }
        cachedMonthEntries = filtered
        return filtered
    }

    private func ensureMonthlyTotalsComputed() {
        if cachedRecordedIncome != nil, cachedExpenses != nil, cachedSavings != nil, cachedExpenseByCategory != nil {
            return
        }
        var incomeTotal = 0.0
        var expenseTotal = 0.0
        var savingTotal = 0.0
        var categoryMap: [String: Double] = [:]
        for entry in monthEntries {
            let amt = number(entry["amount"])
            switch entry["type"] as? String {
            case "income":
                incomeTotal += amt
            case "saving":
                savingTotal += amt
            case "expense":
                expenseTotal += amt
                let cat = (entry["category"] as? String) ?? "Other"
                categoryMap[cat, default: 0] += amt
            default:
                break
            }
        }
        cachedRecordedIncome = incomeTotal
        cachedExpenses = expenseTotal
        cachedSavings = savingTotal
        cachedExpenseByCategory = categoryMap
    }

    func spentExpense(forCategory categoryName: String) -> Double {
        ensureMonthlyTotalsComputed()
        return cachedExpenseByCategory?[categoryName] ?? 0
    }

    func budgetAmount(for category: [String: Any], inMonthKey targetMonthKey: String? = nil) -> Double {
        BoraCategoryBudgetCalculator.budgetAmount(
            for: category,
            entries: entries,
            inMonthKey: targetMonthKey ?? monthKey
        )
    }

    var recordedIncome: Double {
        ensureMonthlyTotalsComputed()
        return cachedRecordedIncome ?? 0
    }

    var monthlyIncome: Double {
        let actual = recordedIncome
        let planned = recurring.filter { ($0["scheduleType"] as? String) == "income" && ($0["active"] as? Bool ?? true) }.reduce(0.0) { total, item in
            guard recurringIncomeOccurs(item, in: selectedMonth) else { return total }
            let occurrenceID = (item["id"] as? String ?? "") + "-" + monthKey
            let alreadyRecorded = entries.contains { ($0["recurringOccurrenceID"] as? String) == occurrenceID }
            return total + (alreadyRecorded ? 0 : number(item["amount"]))
        }
        return actual + planned
    }

    var expenses: Double {
        ensureMonthlyTotalsComputed()
        return cachedExpenses ?? 0
    }

    var savings: Double {
        ensureMonthlyTotalsComputed()
        return cachedSavings ?? 0
    }

    var assetsTotal: Double {
        if let cachedAssetsTotal { return cachedAssetsTotal }
        let total = assets.reduce(0) { $0 + number($1["amount"]) } +
            bankAccounts.filter { $0["includeInNetWorth"] as? Bool ?? true }.reduce(0) { $0 + number($1["balance"] ?? $1["amount"]) }
        cachedAssetsTotal = total
        return total
    }

    var liabilitiesTotal: Double {
        if let cachedLiabilitiesTotal { return cachedLiabilitiesTotal }
        let total = liabilities.reduce(0) { $0 + number($1["amount"]) } + loans.reduce(0) { $0 + number($1["balance"] ?? $1["amount"]) }
        cachedLiabilitiesTotal = total
        return total
    }

    // MARK: - Mutations

    func addEntry(type: String, amount: Double, category: String, date: Date, note: String, method: String) {
        guard amount.isFinite, amount > 0 else { return }
        let parts = gregorianCalendar.dateComponents([.year, .month, .day], from: date)
        let dateKey = String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 1, parts.day ?? 1)
        let entryMonthKey = String(format: "%04d-%02d", parts.year ?? 0, parts.month ?? 1)
        let trimmedCategory = category.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedCategory = trimmedCategory.isEmpty ? "Other" : trimmedCategory
        var rows = entries
        rows.append([
            "id": UUID().uuidString,
            "type": type,
            "amount": amount,
            "category": resolvedCategory,
            "date": dateKey,
            "note": String(note.prefix(200)),
            "paymentMethod": method
        ])
        db["entries"] = rows
        persist()
        let settings = db["settings"] as? [String: Any] ?? [:]
        BoraNotificationCenter.shared.postTransaction(type: type, amount: amount, category: resolvedCategory, settings: settings)
        if type == "expense" {
            let matching = categories.first { ($0["name"] as? String) == resolvedCategory }
            let limit = matching.map { budgetAmount(for: $0, inMonthKey: entryMonthKey) } ?? 0
            let spent = entries.filter {
                (($0["date"] as? String) ?? "").hasPrefix(entryMonthKey) &&
                ($0["category"] as? String) == resolvedCategory &&
                ($0["type"] as? String) == "expense"
            }.reduce(0) { $0 + number($1["amount"]) }
            BoraNotificationCenter.shared.postBudgetAlert(category: resolvedCategory, spent: spent, limit: limit, settings: settings, monthKey: entryMonthKey)
        }
    }

    func updateEntry(_ id: String, type: String, amount: Double, category: String, date: Date, note: String, method: String) {
        guard amount.isFinite, amount > 0 else { return }
        let parts = gregorianCalendar.dateComponents([.year, .month, .day], from: date)
        let dateKey = String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 1, parts.day ?? 1)
        let trimmedCategory = category.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedCategory = trimmedCategory.isEmpty ? "Other" : trimmedCategory
        var rows = entries
        guard let index = rows.firstIndex(where: { ($0["id"] as? String) == id }) else { return }
        rows[index]["type"] = type
        rows[index]["amount"] = amount
        rows[index]["category"] = resolvedCategory
        rows[index]["date"] = dateKey
        rows[index]["note"] = String(note.prefix(200))
        rows[index]["paymentMethod"] = method
        db["entries"] = rows
        persist()
    }

    func deleteEntry(_ id: String) {
        guard entries.contains(where: { ($0["id"] as? String) == id }) else { return }
        db["entries"] = entries.filter { ($0["id"] as? String) != id }
        persist()
    }

    func addCategory(name: String, kind: String, budget: Double, icon: String, group: String, fixed: Bool, dueDay: Int, budgetFrequency: String = "monthly", carryForward: Bool = false, createdMonth: String? = nil) {
        guard budget.isFinite, budget >= 0 else { return }
        let cleanName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanName.isEmpty else { return }
        var rows = categories
        rows.append(["id": UUID().uuidString, "name": cleanName, "kind": kind, "budget": budget,
                     "icon": icon, "group": group, "fixedEnabled": fixed, "dueDay": dueDay,
                     "budgetFrequency": budgetFrequency, "createdMonth": createdMonth ?? monthKey, "carryForward": carryForward])
        db["categories"] = rows
        persist()
    }

    func deleteCategory(_ id: String) {
        db["categories"] = categories.filter { ($0["id"] as? String) != id }
        persist()
    }

    func addRecurringIncome(name: String, amount: Double, firstDate: Date, note: String, method: String) {
        guard amount.isFinite, amount > 0 else { return }
        var rows = recurring
        rows.append(["id": UUID().uuidString, "scheduleType": "income", "name": name, "amount": amount,
                     "startDate": BoraDateFormatters.dayKey.string(from: firstDate), "day": gregorianCalendar.component(.day, from: firstDate),
                     "frequency": "monthly", "note": String(note.prefix(200)), "paymentMethod": method, "active": true])
        db["recurringPayments"] = rows
        persist()
    }

    private func recurringIncomeOccurs(_ item: [String: Any], in month: Date) -> Bool {
        guard let startString = item["startDate"] as? String, let start = BoraDateFormatters.dayKey.date(from: startString),
              let firstMonth = gregorianCalendar.date(from: gregorianCalendar.dateComponents([.year, .month], from: start)),
              let selectedMonthStart = gregorianCalendar.date(from: gregorianCalendar.dateComponents([.year, .month], from: month)) else { return false }
        return selectedMonthStart >= firstMonth
    }

    func processDueScheduledEntries(asOf date: Date = Date()) {
        postDueRecurringIncome(asOf: date)
        postDueFixedCommitments(asOf: date)
    }

    func postDueRecurringIncome(asOf date: Date = Date()) {
        let calendar = gregorianCalendar
        let today = calendar.startOfDay(for: date)
        var rows = entries
        var changed = false
        for schedule in recurring where (schedule["scheduleType"] as? String) == "income" && (schedule["active"] as? Bool ?? true) {
            guard let id = schedule["id"] as? String, let startString = schedule["startDate"] as? String else { continue }
            guard let start = BoraDateFormatters.dayKey.date(from: startString) else { continue }
            let startDay = calendar.startOfDay(for: start)
            let startMonth = calendar.date(from: calendar.dateComponents([.year, .month], from: startDay)) ?? startDay
            let todayMonth = calendar.date(from: calendar.dateComponents([.year, .month], from: today)) ?? today
            var cursor = startMonth
            while cursor <= todayMonth {
                guard let range = calendar.range(of: .day, in: .month, for: cursor),
                      let occurrenceDate = calendar.date(byAdding: .day, value: min(max(1, schedule["day"] as? Int ?? 1), range.count) - 1, to: cursor) else { break }
                let occurrenceID = id + "-" + String(format: "%04d-%02d", calendar.component(.year, from: cursor), calendar.component(.month, from: cursor))
                if occurrenceDate >= startDay && occurrenceDate <= today && !rows.contains(where: { ($0["recurringOccurrenceID"] as? String) == occurrenceID }) {
                    let parts = calendar.dateComponents([.year, .month, .day], from: occurrenceDate)
                    let dateKey = String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 1, parts.day ?? 1)
                    rows.append(["id": UUID().uuidString, "recurringOccurrenceID": occurrenceID, "type": "income", "amount": number(schedule["amount"]), "category": schedule["name"] as? String ?? "Salary", "date": dateKey, "note": schedule["note"] as? String ?? "", "paymentMethod": schedule["paymentMethod"] as? String ?? ""])
                    changed = true
                }
                guard let next = calendar.date(byAdding: .month, value: 1, to: cursor) else { break }; cursor = next
            }
        }
        if changed { db["entries"] = rows; persist() }
    }

    func postDueFixedCommitments(asOf date: Date = Date()) {
        let calendar = gregorianCalendar
        let today = calendar.startOfDay(for: date)
        let formatter = BoraDateFormatters.monthKey
        var rows = entries
        var changed = false

        for category in categories where category["fixedEnabled"] as? Bool == true {
            guard let categoryID = category["id"] as? String,
                  let name = category["name"] as? String, !name.isEmpty else { continue }
            let createdMonth = category["createdMonth"] as? String ?? formatter.string(from: today)
            guard let startMonth = formatter.date(from: createdMonth) else { continue }
            let start = calendar.date(from: calendar.dateComponents([.year, .month], from: startMonth)) ?? startMonth
            let currentMonth = calendar.date(from: calendar.dateComponents([.year, .month], from: today)) ?? today
            var cursor = start

            while cursor <= currentMonth {
                guard let dayRange = calendar.range(of: .day, in: .month, for: cursor) else { break }
                let dueDay = min(max(1, category["dueDay"] as? Int ?? 1), dayRange.count)
                guard let dueDate = calendar.date(byAdding: .day, value: dueDay - 1, to: cursor) else { break }
                let month = formatter.string(from: cursor)
                let occurrenceID = "fixed-\(categoryID)-\(month)"
                if dueDate <= today && !rows.contains(where: { ($0["recurringOccurrenceID"] as? String) == occurrenceID }) {
                    let rawOverrides = category["monthlyBudgets"] as? [String: Any] ?? [:]
                    let amount = rawOverrides[month].map { max(0, number($0)) } ?? max(0, number(category["budget"]))
                    if amount > 0 {
                        let parts = calendar.dateComponents([.year, .month, .day], from: dueDate)
                        let dateKey = String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 1, parts.day ?? 1)
                        rows.append([
                            "id": UUID().uuidString,
                            "recurringOccurrenceID": occurrenceID,
                            "type": "expense",
                            "amount": amount,
                            "category": name,
                            "date": dateKey,
                            "note": "Automatic fixed commitment",
                            "paymentMethod": category["paymentMethod"] as? String ?? ""
                        ])
                        changed = true
                    }
                }
                guard let next = calendar.date(byAdding: .month, value: 1, to: cursor) else { break }
                cursor = next
            }
        }
        if changed { db["entries"] = rows; persist() }
    }

    func addLoan(name: String, principal: Double, balance: Double, emi: Double, paid: Int, total: Int, rate: Double, start: String, end: String) {
        let safePrincipal = principal.isFinite && principal >= 0 ? principal : 0
        let safeBalance = balance.isFinite && balance >= 0 ? balance : 0
        let safeEmi = emi.isFinite && emi >= 0 ? emi : 0
        let safeRate = rate.isFinite && rate >= 0 ? rate : 0
        var rows = loans
        rows.append(["id": UUID().uuidString, "name": name, "amount": safePrincipal, "balance": safeBalance,
                     "emi": safeEmi, "paid": paid, "total": total, "interestRate": safeRate,
                     "startDate": start, "endDate": end])
        db["loans"] = rows
        persist()
    }

    func updateLoan(_ id: String, name: String, principal: Double, balance: Double, emi: Double, paid: Int, total: Int, rate: Double, start: String, end: String) {
        let safePrincipal = principal.isFinite && principal >= 0 ? principal : 0
        let safeBalance = balance.isFinite && balance >= 0 ? balance : 0
        let safeEmi = emi.isFinite && emi >= 0 ? emi : 0
        let safeRate = rate.isFinite && rate >= 0 ? rate : 0
        var rows = loans
        guard let index = rows.firstIndex(where: { ($0["id"] as? String) == id }) else { return }
        rows[index]["name"] = name
        rows[index]["amount"] = safePrincipal
        rows[index]["balance"] = safeBalance
        rows[index]["emi"] = safeEmi
        rows[index]["paid"] = paid
        rows[index]["total"] = total
        rows[index]["interestRate"] = safeRate
        rows[index]["startDate"] = start
        rows[index]["endDate"] = end
        db["loans"] = rows
        persist()
    }

    func deleteLoan(_ id: String) {
        db["loans"] = loans.filter { ($0["id"] as? String) != id }
        persist()
    }

    func addAsset(name: String, amount: Double, kind: String) {
        guard amount.isFinite, amount >= 0 else { return }
        var rows = assets
        rows.append(["id": UUID().uuidString, "name": name, "amount": amount, "kind": kind])
        db["assets"] = rows
        persist()
    }

    func addLiability(name: String, amount: Double) {
        guard amount.isFinite, amount >= 0 else { return }
        var rows = liabilities
        rows.append(["id": UUID().uuidString, "name": name, "amount": amount])
        db["liabilities"] = rows
        persist()
    }

    func addBankAccount(name: String, accountType: String, bank: String, last4: String, balance: Double, includeInNetWorth: Bool) {
        guard balance.isFinite, balance >= 0 else { return }
        var rows = bankAccounts
        rows.append([
            "id": UUID().uuidString, "name": name, "accountType": accountType,
            "bank": bank, "last4": String(last4.suffix(4)), "balance": balance,
            "includeInNetWorth": includeInNetWorth
        ])
        db["bankAccounts"] = rows
        persist()
    }

    func updateBankAccount(_ id: String, name: String, accountType: String, bank: String, last4: String, balance: Double, includeInNetWorth: Bool) {
        guard balance.isFinite, balance >= 0 else { return }
        var rows = bankAccounts
        guard let index = rows.firstIndex(where: { ($0["id"] as? String) == id }) else { return }
        rows[index]["name"] = name
        rows[index]["accountType"] = accountType
        rows[index]["bank"] = bank
        rows[index]["last4"] = String(last4.suffix(4))
        rows[index]["balance"] = balance
        rows[index]["includeInNetWorth"] = includeInNetWorth
        db["bankAccounts"] = rows
        persist()
    }

    func deleteBankAccount(_ id: String) {
        db["bankAccounts"] = bankAccounts.filter { ($0["id"] as? String) != id }
        persist()
    }

    func updateAsset(_ id: String, name: String, amount: Double, kind: String) {
        guard amount.isFinite, amount >= 0 else { return }
        var rows = assets
        guard let index = rows.firstIndex(where: { ($0["id"] as? String) == id }) else { return }
        rows[index]["name"] = name
        rows[index]["amount"] = amount
        rows[index]["kind"] = kind
        db["assets"] = rows
        persist()
    }

    func deleteAsset(_ id: String) {
        db["assets"] = assets.filter { ($0["id"] as? String) != id }
        persist()
    }

    func updateLiability(_ id: String, name: String, amount: Double) {
        guard amount.isFinite, amount >= 0 else { return }
        var rows = liabilities
        guard let index = rows.firstIndex(where: { ($0["id"] as? String) == id }) else { return }
        rows[index]["name"] = name
        rows[index]["amount"] = amount
        db["liabilities"] = rows
        persist()
    }

    func deleteLiability(_ id: String) {
        db["liabilities"] = liabilities.filter { ($0["id"] as? String) != id }
        persist()
    }

    func recordNetWorthSnapshot() {
        let now = gregorianCalendar.dateComponents([.year, .month], from: Date())
        let key = String(format: "%04d-%02d", now.year ?? 0, now.month ?? 1)
        let assetsValue = assetsTotal
        let liabilitiesValue = liabilitiesTotal
        let netWorthValue = assetsValue - liabilitiesValue
        var rows = netWorthSnapshots
        if let existing = rows.first(where: { ($0["month"] as? String) == key }),
           abs(number(existing["assets"]) - assetsValue) < 0.005,
           abs(number(existing["liabilities"]) - liabilitiesValue) < 0.005,
           abs(number(existing["netWorth"]) - netWorthValue) < 0.005 {
            return
        }
        let snapshot: [String: Any] = [
            "month": key, "assets": assetsValue, "liabilities": liabilitiesValue,
            "netWorth": netWorthValue
        ]
        if let index = rows.firstIndex(where: { ($0["month"] as? String) == key }) {
            rows[index] = snapshot
        } else {
            rows.append(snapshot)
        }
        rows.sort { (($0["month"] as? String) ?? "") < (($1["month"] as? String) ?? "") }
        db["netWorthSnapshots"] = Array(rows.suffix(18))
        persist()
    }

    func remember(_ text: String) {
        var rows = db["boraMemory"] as? [[String: Any]] ?? []
        rows.append(["id": UUID().uuidString, "text": text, "date": Date().ISO8601Format()])
        db["boraMemory"] = Array(rows.suffix(50))
        persist()
    }

    func setSetting(_ name: String, value: Any) {
        var settings = db["settings"] as? [String: Any] ?? [:]
        if name == "mode" {
            settings[name] = sanitizedMode(from: value)
        } else if name == "visualTheme" {
            settings[name] = sanitizedVisualTheme(from: value)
        } else {
            settings[name] = value
        }
        db["settings"] = settings
        if name == "mode" || name == "visualTheme" {
            syncThemeUserDefaults(bumpRevision: true)
        }
        persist()
    }

    func backupData() -> Data? {
        try? JSONSerialization.data(withJSONObject: db, options: [.prettyPrinted, .sortedKeys])
    }

    func restore(_ data: Data, syncable: Bool = true) throws {
        let decoded = try JSONSerialization.jsonObject(with: data)
        guard var object = decoded as? [String: Any] else {
            throw NSError(domain: "BudgetOS", code: 1, userInfo: [NSLocalizedDescriptionKey: "The selected file is not a valid BORA JSON backup."])
        }

        if let wrappedData = object["data"] as? [String: Any],
           (object["app"] as? String == "BudgetOS" || object["formatVersion"] != nil) {
            object = wrappedData
        }

        let knownKeys = ["categories", "entries", "loans", "assets", "liabilities", "goals", "income", "settings", "profile"]
        guard knownKeys.contains(where: { object[$0] != nil }) else {
            throw NSError(domain: "BudgetOS", code: 2, userInfo: [NSLocalizedDescriptionKey: "This JSON file does not contain a supported BORA backup. Choose a BORA backup exported from the app."])
        }

        db = object
        normalize()
        if !syncable {
            UserDefaults.standard.set(false, forKey: "bora.pendingLocalChanges")
        }
        persist(syncable: syncable)
    }

    func boraAnswer(_ prompt: String) -> String {
        let q = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        let low = q.lowercased()
        if low.hasPrefix("remember ") {
            let note = String(q.dropFirst(9))
            remember(note)
            return "I saved that note in Bora AI memory on this device."
        }
        if low.contains("emi") || low.contains("loan") {
            return "You have \(loans.count) tracked loans. Outstanding balance: \(money(liabilitiesTotal)). Open EMI Tracker to review each repayment."
        }
        if low.contains("goal") { return "You have \(goals.count) savings goals recorded. Your recorded savings this month are \(money(savings))." }
        if low.contains("spend") || low.contains("expense") || low.contains("report") {
            return "For \(monthKey), recorded income is \(money(monthlyIncome)), expenses are \(money(expenses)), and savings entries are \(money(savings))."
        }
        if low.contains("budget") { return "There are \(categories.count) budget categories. Your recorded expenses this month are \(money(expenses))." }
        return "I can summarize your locally stored BORA data. Try asking about spending, your budget, loans, savings goals, or say “remember …” to save a note."
    }
}
