import Foundation

// MARK: - Shared numeric parsing helper

func number(_ value: Any?) -> Double {
    if let value = value as? NSNumber { return value.doubleValue }
    if let value = value as? String { return Double(value) ?? 0 }
    return 0
}

// MARK: - Shared Gregorian / POSIX Date Formatters

enum BoraDateFormatters {
    static let gregorianCalendar = Calendar(identifier: .gregorian)

    static let monthKey: DateFormatter = {
        let formatter = DateFormatter()
        formatter.calendar = gregorianCalendar
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM"
        return formatter
    }()

    static let dayKey: DateFormatter = {
        let formatter = DateFormatter()
        formatter.calendar = gregorianCalendar
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter
    }()

    static let time24: DateFormatter = {
        let formatter = DateFormatter()
        formatter.calendar = gregorianCalendar
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "HH:mm"
        return formatter
    }()

    static let backupTime: DateFormatter = {
        let formatter = DateFormatter()
        formatter.calendar = gregorianCalendar
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "HH-mm-ss"
        return formatter
    }()

    static let iso8601: ISO8601DateFormatter = {
        ISO8601DateFormatter()
    }()

    static let iso8601Fractional: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter
    }()

    static func parseISO8601(_ value: String) -> Date? {
        iso8601Fractional.date(from: value) ?? iso8601.date(from: value)
    }
}

// MARK: - Typed Codable Models (compatible with budgetos-local-v1 JSON)

struct BoraCategory: Codable, Identifiable, Equatable {
    var id: String
    var name: String
    var kind: String
    var budget: Double
    var icon: String
    var group: String
    var fixedEnabled: Bool
    var dueDay: Int
    var budgetFrequency: String
    var createdMonth: String
    var carryForward: Bool
    var monthlyBudgets: [String: Double]

    init(from dict: [String: Any], fallbackMonthKey: String) {
        id = dict["id"] as? String ?? UUID().uuidString
        name = dict["name"] as? String ?? "Category"
        kind = dict["kind"] as? String ?? "expense"
        budget = max(0, number(dict["budget"]))
        icon = dict["icon"] as? String ?? "•"
        group = dict["group"] as? String ?? "living"
        fixedEnabled = dict["fixedEnabled"] as? Bool ?? false
        dueDay = max(1, min(31, dict["dueDay"] as? Int ?? Int(number(dict["dueDay"]))))
        budgetFrequency = dict["budgetFrequency"] as? String ?? "monthly"
        createdMonth = dict["createdMonth"] as? String ?? fallbackMonthKey
        carryForward = dict["carryForward"] as? Bool ?? false
        let rawOverrides = dict["monthlyBudgets"] as? [String: Any] ?? [:]
        var parsed: [String: Double] = [:]
        for (k, v) in rawOverrides {
            let val = number(v)
            if val.isFinite && val >= 0 { parsed[k] = val }
        }
        monthlyBudgets = parsed
    }

    func toDictionary() -> [String: Any] {
        [
            "id": id,
            "name": name,
            "kind": kind,
            "budget": budget,
            "icon": icon,
            "group": group,
            "fixedEnabled": fixedEnabled,
            "dueDay": dueDay,
            "budgetFrequency": budgetFrequency,
            "createdMonth": createdMonth,
            "carryForward": carryForward,
            "monthlyBudgets": monthlyBudgets
        ]
    }
}

struct BoraEntry: Codable, Identifiable, Equatable {
    var id: String
    var type: String
    var amount: Double
    var category: String
    var date: String
    var note: String
    var paymentMethod: String
    var recurringOccurrenceID: String?
    var bankSMSFingerprint: String?
    var loanID: String?

    init(from dict: [String: Any]) {
        id = dict["id"] as? String ?? UUID().uuidString
        type = dict["type"] as? String ?? "expense"
        amount = max(0, number(dict["amount"]))
        category = dict["category"] as? String ?? "Other"
        date = dict["date"] as? String ?? ""
        note = dict["note"] as? String ?? ""
        paymentMethod = dict["paymentMethod"] as? String ?? ""
        recurringOccurrenceID = dict["recurringOccurrenceID"] as? String
        bankSMSFingerprint = dict["bankSMSFingerprint"] as? String
        loanID = dict["loanID"] as? String
    }

    func toDictionary() -> [String: Any] {
        var result: [String: Any] = [
            "id": id,
            "type": type,
            "amount": amount,
            "category": category,
            "date": date,
            "note": note,
            "paymentMethod": paymentMethod
        ]
        if let recurringOccurrenceID { result["recurringOccurrenceID"] = recurringOccurrenceID }
        if let bankSMSFingerprint { result["bankSMSFingerprint"] = bankSMSFingerprint }
        if let loanID { result["loanID"] = loanID }
        return result
    }
}

struct BoraLoan: Codable, Identifiable, Equatable {
    var id: String
    var name: String
    var amount: Double
    var balance: Double
    var emi: Double
    var paid: Int
    var total: Int
    var interestRate: Double
    var startDate: String
    var endDate: String

    init(from dict: [String: Any]) {
        id = dict["id"] as? String ?? UUID().uuidString
        name = dict["name"] as? String ?? "Loan"
        amount = max(0, number(dict["amount"]))
        balance = max(0, number(dict["balance"] ?? dict["amount"]))
        emi = max(0, number(dict["emi"]))
        paid = max(0, Int(number(dict["paid"])))
        total = max(1, Int(number(dict["total"])))
        interestRate = max(0, number(dict["interestRate"]))
        startDate = dict["startDate"] as? String ?? ""
        endDate = dict["endDate"] as? String ?? ""
    }

    func toDictionary() -> [String: Any] {
        [
            "id": id,
            "name": name,
            "amount": amount,
            "balance": balance,
            "emi": emi,
            "paid": paid,
            "total": total,
            "interestRate": interestRate,
            "startDate": startDate,
            "endDate": endDate
        ]
    }
}

struct BoraAsset: Codable, Identifiable, Equatable {
    var id: String
    var name: String
    var amount: Double
    var kind: String

    init(from dict: [String: Any]) {
        id = dict["id"] as? String ?? UUID().uuidString
        name = dict["name"] as? String ?? "Asset"
        amount = max(0, number(dict["amount"]))
        kind = dict["kind"] as? String ?? "other"
    }

    func toDictionary() -> [String: Any] {
        ["id": id, "name": name, "amount": amount, "kind": kind]
    }
}

struct BoraLiability: Codable, Identifiable, Equatable {
    var id: String
    var name: String
    var amount: Double

    init(from dict: [String: Any]) {
        id = dict["id"] as? String ?? UUID().uuidString
        name = dict["name"] as? String ?? "Liability"
        amount = max(0, number(dict["amount"]))
    }

    func toDictionary() -> [String: Any] {
        ["id": id, "name": name, "amount": amount]
    }
}

struct BoraGoal: Codable, Identifiable, Equatable {
    var id: String
    var name: String
    var target: Double
    var saved: Double

    init(from dict: [String: Any]) {
        id = dict["id"] as? String ?? UUID().uuidString
        name = dict["name"] as? String ?? "Goal"
        target = max(0, number(dict["target"]))
        saved = max(0, number(dict["saved"]))
    }

    func toDictionary() -> [String: Any] {
        ["id": id, "name": name, "target": target, "saved": saved]
    }
}

struct BoraBankAccount: Codable, Identifiable, Equatable {
    var id: String
    var name: String
    var accountType: String
    var bank: String
    var last4: String
    var balance: Double
    var includeInNetWorth: Bool

    init(from dict: [String: Any]) {
        id = dict["id"] as? String ?? UUID().uuidString
        name = dict["name"] as? String ?? "Bank Account"
        accountType = dict["accountType"] as? String ?? "Savings Account"
        bank = dict["bank"] as? String ?? ""
        last4 = dict["last4"] as? String ?? ""
        balance = max(0, number(dict["balance"] ?? dict["amount"]))
        includeInNetWorth = dict["includeInNetWorth"] as? Bool ?? true
    }

    func toDictionary() -> [String: Any] {
        [
            "id": id,
            "name": name,
            "accountType": accountType,
            "bank": bank,
            "last4": last4,
            "balance": balance,
            "includeInNetWorth": includeInNetWorth
        ]
    }
}

struct BoraNetWorthSnapshot: Codable, Identifiable, Equatable {
    var month: String
    var assets: Double
    var liabilities: Double
    var netWorth: Double
    var id: String { month }

    init(from dict: [String: Any]) {
        month = dict["month"] as? String ?? ""
        assets = number(dict["assets"])
        liabilities = number(dict["liabilities"])
        netWorth = number(dict["netWorth"])
    }

    func toDictionary() -> [String: Any] {
        [
            "month": month,
            "assets": assets,
            "liabilities": liabilities,
            "netWorth": netWorth
        ]
    }
}

// MARK: - Coordinated Local JSON File Storage (with UserDefaults migration & mirror)

enum BoraStorageManager {
    static let primaryKey = "budgetos-local-v1"
    static let legacyKey = "budgetos-webview-v3"

    static var storageFileURL: URL {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return support.appendingPathComponent("BORA", isDirectory: true)
            .appendingPathComponent("budgetos-local-v1.json")
    }

    static func loadRawData() -> Data? {
        let fileURL = storageFileURL
        if FileManager.default.fileExists(atPath: fileURL.path) {
            var coordinatedData: Data?
            var coordinationError: NSError?
            let coordinator = NSFileCoordinator()
            coordinator.coordinate(readingItemAt: fileURL, options: .withoutChanges, error: &coordinationError) { url in
                coordinatedData = try? Data(contentsOf: url, options: .mappedIfSafe)
            }
            if let coordinatedData, !coordinatedData.isEmpty {
                return coordinatedData
            }
        }
        let defaults = UserDefaults.standard
        if let data = defaults.data(forKey: primaryKey) {
            try? writeRawData(data)
            return data
        }
        if let legacy = defaults.data(forKey: legacyKey) {
            try? writeRawData(legacy)
            return legacy
        }
        return nil
    }

    static func writeRawData(_ data: Data) throws {
        let fileURL = storageFileURL
        let directory = fileURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        var coordinationError: NSError?
        var writeError: Error?
        let coordinator = NSFileCoordinator()
        coordinator.coordinate(writingItemAt: fileURL, options: .forReplacing, error: &coordinationError) { url in
            do {
                try data.write(to: url, options: .atomic)
            } catch {
                writeError = error
            }
        }
        if let coordinationError { throw coordinationError }
        if let writeError { throw writeError }
        UserDefaults.standard.set(data, forKey: primaryKey)
    }
}

// MARK: - Pure Domain Calculators & Sync Conflict Resolver

enum BoraSyncResolver {
    static func shouldUploadLocal(localUpdatedAt: String?, remoteUpdatedAt: String?) -> Bool {
        guard let localUpdatedAt,
              let localDate = BoraDateFormatters.parseISO8601(localUpdatedAt) else {
            return false
        }
        guard let remoteUpdatedAt,
              let remoteDate = BoraDateFormatters.parseISO8601(remoteUpdatedAt) else {
            return true
        }
        return localDate > remoteDate
    }
}

enum BoraCategoryBudgetCalculator {
    static func budgetAmount(for category: [String: Any], entries: [[String: Any]], inMonthKey resolvedMonthKey: String) -> Double {
        let frequency = category["budgetFrequency"] as? String ?? "monthly"
        let createdMonth = category["createdMonth"] as? String ?? resolvedMonthKey
        let base = max(0, number(category["budget"]))
        let rawOverrides = category["monthlyBudgets"] as? [String: Any] ?? [:]
        let monthBase = rawOverrides[resolvedMonthKey].map { max(0, number($0)) } ?? base
        if frequency == "thisMonth" { return createdMonth == resolvedMonthKey ? monthBase : 0 }
        if resolvedMonthKey < createdMonth { return 0 }
        guard category["carryForward"] as? Bool == true else { return monthBase }
        let parts = createdMonth.split(separator: "-").compactMap { Int($0) }
        let selected = resolvedMonthKey.split(separator: "-").compactMap { Int($0) }
        guard parts.count == 2, selected.count == 2 else { return base }
        let calendar = BoraDateFormatters.gregorianCalendar
        let fallback = Date()
        var cursor = calendar.date(from: DateComponents(year: parts[0], month: parts[1], day: 1)) ?? fallback
        let end = calendar.date(from: DateComponents(year: selected[0], month: selected[1], day: 1)) ?? fallback
        var carry = 0.0
        let monthFormatter = BoraDateFormatters.monthKey
        let categoryName = category["name"] as? String ?? ""
        while cursor < end {
            let ym = monthFormatter.string(from: cursor)
            let monthBudget = rawOverrides[ym].map { max(0, number($0)) } ?? base
            let spent = entries.filter {
                (($0["date"] as? String) ?? "").hasPrefix(ym) &&
                ($0["category"] as? String) == categoryName &&
                ($0["type"] as? String) == "expense"
            }.reduce(0) { $0 + number($1["amount"]) }
            carry = max(0, monthBudget + carry - spent)
            guard let next = calendar.date(byAdding: .month, value: 1, to: cursor) else { break }
            cursor = next
        }
        return monthBase + carry
    }
}

enum BoraBankSMSParser {
    enum ParseOutcome: Equatable {
        case ignored(String)
        case parsed(type: String, amount: Double, category: String, cleanMessage: String, lowercased: String)
    }

    static func parse(_ rawMessage: String) -> ParseOutcome {
        let message = rawMessage.trimmingCharacters(in: .whitespacesAndNewlines)
        let lower = message.lowercased()
        guard !message.isEmpty else { return .ignored("No bank message was provided.") }

        let blockedTerms = ["otp", "one time password", "verification code", "do not share", "promotional", "offer", "win a", "loan offer"]
        guard !blockedTerms.contains(where: { lower.contains($0) }) else {
            return .ignored("Ignored: this looks like an OTP or promotional message.")
        }

        let normalizedForDirection = lower
            .replacingOccurrences(of: "credit card", with: "card")
            .replacingOccurrences(of: "debit card", with: "card")
        let expensePattern = #"\b(debited|debit|spent|purchase|withdrawn|withdrawal|paid|payment)\b"#
        let incomePattern = #"\b(credited|credit|deposited|received|refund)\b"#
        let isExpense = normalizedForDirection.range(of: expensePattern, options: .regularExpression) != nil
        let isIncome = normalizedForDirection.range(of: incomePattern, options: .regularExpression) != nil
        guard isExpense != isIncome else {
            return .ignored("Not imported: BORA could not confidently identify a debit or credit.")
        }

        let amountPattern = #"(?i)(?:₹|rs\.?|inr)\s*([0-9,]+(?:\.[0-9]{1,2})?)"#
        guard let range = lower.range(of: amountPattern, options: .regularExpression),
              let amountMatch = lower[range].range(of: #"[0-9,]+(?:\.[0-9]{1,2})?"#, options: .regularExpression) else {
            return .ignored("Not imported: no clear transaction amount was found.")
        }
        let amountText = lower[amountMatch].replacingOccurrences(of: ",", with: "")
        guard let amount = Double(amountText), amount > 0, amount.isFinite else {
            return .ignored("Not imported: the transaction amount is invalid.")
        }

        let type = isExpense ? "expense" : "income"
        let category = suggestedCategory(from: lower, type: type)
        return .parsed(type: type, amount: amount, category: category, cleanMessage: message, lowercased: lower)
    }

    static func suggestedCategory(from message: String, type: String) -> String {
        guard type == "expense" else { return "Other" }
        if ["fuel", "petrol", "diesel", "fastag"].contains(where: { message.contains($0) }) { return "Transport" }
        if ["swiggy", "zomato", "restaurant", "food", "cafe"].contains(where: { message.contains($0) }) { return "Food & Dining" }
        if ["amazon", "flipkart", "myntra", "shopping"].contains(where: { message.contains($0) }) { return "Shopping" }
        if ["electricity", "water bill", "recharge", "broadband", "mobile bill"].contains(where: { message.contains($0) }) { return "Bills & Utilities" }
        return "Other"
    }
}

// MARK: - Shared Home Screen Widget Snapshot (App Group Bridge)

struct BoraWidgetCategorySummary: Codable, Identifiable, Equatable {
    var id: String
    var name: String
    var icon: String
    var spent: Double
    var budget: Double

    var ratio: Double {
        budget > 0 ? min(max(spent / budget, 0), 1) : 0
    }
}

struct BoraWidgetEMIItem: Codable, Identifiable, Equatable {
    var id: String
    var name: String
    var emi: Double
    var dueDay: Int
    var paidMonths: Int
    var totalMonths: Int
    var balance: Double
}

struct BoraWidgetSnapshot: Codable, Equatable {
    static let appGroupIdentifier = "group.com.balabalaji.budgetos.native"
    static let defaultsKey = "bora.widget.snapshot.v1"

    var monthTitle: String
    var monthKey: String
    var monthlyIncome: Double
    var expenses: Double
    var savings: Double
    var remainingBalance: Double
    var totalBudget: Double
    var netWorth: Double
    var topCategories: [BoraWidgetCategorySummary]
    var upcomingEMIs: [BoraWidgetEMIItem]? = nil
    var totalMonthlyEMI: Double? = nil
    var nextIncomeDay: Int? = nil
    var nextBillName: String? = nil
    var nextBillAmount: Double? = nil
    var nextBillDueDay: Int? = nil
    var lastEMIName: String? = nil
    var lastEMIEndDate: String? = nil
    var lastEMIMonthsLeft: Int? = nil
    var updatedAt: Date

    static let placeholder = BoraWidgetSnapshot(
        monthTitle: "Current Month",
        monthKey: BoraDateFormatters.monthKey.string(from: Date()),
        monthlyIncome: 85000,
        expenses: 34200,
        savings: 15000,
        remainingBalance: 35800,
        totalBudget: 60000,
        netWorth: 420000,
        topCategories: [
            BoraWidgetCategorySummary(id: "cat-1", name: "Housing", icon: "🏠", spent: 18000, budget: 20000),
            BoraWidgetCategorySummary(id: "cat-2", name: "Food & Dining", icon: "🍽️", spent: 9400, budget: 12000),
            BoraWidgetCategorySummary(id: "cat-3", name: "Transport", icon: "🚕", spent: 4200, budget: 6000)
        ],
        upcomingEMIs: [
            BoraWidgetEMIItem(id: "emi-1", name: "Home Loan", emi: 18500, dueDay: 5, paidMonths: 14, totalMonths: 120, balance: 1450000),
            BoraWidgetEMIItem(id: "emi-2", name: "Car EMI", emi: 9200, dueDay: 12, paidMonths: 18, totalMonths: 48, balance: 260000)
        ],
        totalMonthlyEMI: 27700,
        updatedAt: Date()
    )
}

enum BoraWidgetSnapshotStore {
    static func snapshotFileURL(appGroupIdentifier: String = BoraWidgetSnapshot.appGroupIdentifier) -> URL? {
        FileManager.default
            .containerURL(forSecurityApplicationGroupIdentifier: appGroupIdentifier)?
            .appendingPathComponent("bora-widget-snapshot.json")
    }

    static func save(_ snapshot: BoraWidgetSnapshot, appGroupIdentifier: String = BoraWidgetSnapshot.appGroupIdentifier) {
        guard let data = try? JSONEncoder().encode(snapshot) else { return }
        if let fileURL = snapshotFileURL(appGroupIdentifier: appGroupIdentifier) {
            try? data.write(to: fileURL, options: .atomic)
        }
        UserDefaults(suiteName: appGroupIdentifier)?.set(data, forKey: BoraWidgetSnapshot.defaultsKey)
    }

    static func load(appGroupIdentifier: String = BoraWidgetSnapshot.appGroupIdentifier) -> BoraWidgetSnapshot? {
        if let fileURL = snapshotFileURL(appGroupIdentifier: appGroupIdentifier),
           let data = try? Data(contentsOf: fileURL),
           let decoded = try? JSONDecoder().decode(BoraWidgetSnapshot.self, from: data) {
            return decoded
        }
        if let data = UserDefaults(suiteName: appGroupIdentifier)?.data(forKey: BoraWidgetSnapshot.defaultsKey),
           let decoded = try? JSONDecoder().decode(BoraWidgetSnapshot.self, from: data) {
            return decoded
        }
        return nil
    }
}
