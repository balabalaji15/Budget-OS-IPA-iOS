import SwiftUI
import LocalAuthentication
import Charts
import UniformTypeIdentifiers
import UIKit
import Network
import AuthenticationServices
import CryptoKit
import Security
import UserNotifications
import AVFoundation
import AppIntents

// MARK: - Native app entry

@main
struct BudgetOSNativeApp: App {
    @StateObject private var store = BudgetStore()
    @StateObject private var drive = GoogleDriveService()
    var body: some Scene {
        WindowGroup {
            BudgetOSRootView()
                .environmentObject(store)
                .environmentObject(drive)
                .preferredColorScheme(store.preferredColorScheme)
                .tint(AppPalette.lavender)
                .background((AppPalette.isPureBlackTheme ? Color.black : AppPalette.background).ignoresSafeArea())
        }
    }
}


// MARK: - Native notification delivery
@MainActor
final class BoraNotificationCenter: NSObject {
    static let shared = BoraNotificationCenter()
    private let center = UNUserNotificationCenter.current()
    private var upcomingTask: Task<Void, Never>?

    private override init() {
        super.init()
        center.delegate = self
    }

    func requestAuthorization() async -> Bool {
        do {
            let current = await center.notificationSettings()
            if current.authorizationStatus == .authorized || current.authorizationStatus == .provisional { return true }
            guard current.authorizationStatus == .notDetermined else { return false }
            return try await center.requestAuthorization(options: [.alert, .badge, .sound])
        } catch { return false }
    }

    private func notificationSound(_ choice: String) -> UNNotificationSound? {
        guard choice != "None" else { return nil }
        guard choice != "Default" else { return .default }
        prepareCustomSounds()
        let fileName = "BORA-\(choice).wav"
        return UNNotificationSound(named: UNNotificationSoundName(fileName))
    }

    private func prepareCustomSounds() {
        let soundsDirectory = FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Sounds", isDirectory: true)
        try? FileManager.default.createDirectory(at: soundsDirectory, withIntermediateDirectories: true)
        let definitions: [(String, [Double])] = [
            ("Chime", [880, 1175]),
            ("Soft", [523, 659]),
            ("Bell", [1047, 784, 1047]),
            ("Spend", [1047, 1318, 1568, 1318]),
            ("MoneyAdded", [659, 880, 1175, 1568])
        ]
        for (name, frequencies) in definitions {
            let destination = soundsDirectory.appendingPathComponent("BORA-\(name).wav")
            guard !FileManager.default.fileExists(atPath: destination.path) else { continue }
            let sampleRate = 22050
            let segmentSamples = sampleRate / 7
            var pcm = Data()
            for (index, frequency) in frequencies.enumerated() {
                for sample in 0..<segmentSamples {
                    let t = Double(sample) / Double(sampleRate)
                    let fade = min(1.0, min(Double(sample) / 500.0, Double(segmentSamples - sample) / 900.0))
                    let value = sin(2.0 * Double.pi * frequency * t) * max(0, fade) * 0.24
                    var frame = Int16(max(-1, min(1, value)) * Double(Int16.max)).littleEndian
                    withUnsafeBytes(of: &frame) { pcm.append(contentsOf: $0) }
                }
                if index < frequencies.count - 1 {
                    pcm.append(contentsOf: repeatElement(UInt8(0), count: 900))
                }
            }
            var wav = Data()
            func appendU16(_ value: UInt16) { var v = value.littleEndian; withUnsafeBytes(of: &v) { wav.append(contentsOf: $0) } }
            func appendU32(_ value: UInt32) { var v = value.littleEndian; withUnsafeBytes(of: &v) { wav.append(contentsOf: $0) } }
            wav.append(contentsOf: Array("RIFF".utf8)); appendU32(UInt32(36 + pcm.count))
            wav.append(contentsOf: Array("WAVEfmt ".utf8)); appendU32(16); appendU16(1); appendU16(1)
            appendU32(UInt32(sampleRate)); appendU32(UInt32(sampleRate * 2)); appendU16(2); appendU16(16)
            wav.append(contentsOf: Array("data".utf8)); appendU32(UInt32(pcm.count)); wav.append(pcm)
            try? wav.write(to: destination, options: .atomic)
        }
    }

    func refreshAll(settings: [String: Any], categories: [[String: Any]], recurring: [[String: Any]]) {
        refreshDailyReminder(settings: settings)
        upcomingTask?.cancel()
        upcomingTask = Task { @MainActor [weak self] in
            guard let self else { return }
            await self.scheduleUpcomingPaymentReminders(settings: settings, categories: categories, recurring: recurring)
        }
    }

    private func scheduleUpcomingPaymentReminders(settings: [String: Any], categories: [[String: Any]], recurring: [[String: Any]]) async {
        let enabled = settings["notificationsEnabled"] as? Bool ?? false
        let remindersEnabled = settings["billEMIReminders"] as? Bool ?? true
        let pending = await center.pendingNotificationRequests()
        guard !Task.isCancelled else { return }
        let managedIDs = pending.map(\.identifier).filter { $0.hasPrefix("bora.commitment.") }
        if !managedIDs.isEmpty { center.removePendingNotificationRequests(withIdentifiers: managedIDs) }
        guard enabled, remindersEnabled else { return }

        let calendar = Calendar.current
        let now = Date()
        let sound = notificationSound(settings["alertSound"] as? String ?? "Default")
        var scheduled = 0
        let maximumScheduled = 48

        func upcomingReminderDates(day: Int) -> [Date] {
            var dates: [Date] = []
            let monthStart = calendar.date(from: calendar.dateComponents([.year, .month], from: now)) ?? now
            for offset in 0...2 {
                guard let month = calendar.date(byAdding: .month, value: offset, to: monthStart),
                      let range = calendar.range(of: .day, in: .month, for: month) else { continue }
                let safeDay = min(max(1, day), range.count)
                guard let dueDate = calendar.date(byAdding: .day, value: safeDay - 1, to: month) else { continue }
                let reminderDate = calendar.date(byAdding: .day, value: safeDay > 1 ? -1 : 0, to: dueDate) ?? dueDate
                var components = calendar.dateComponents([.year, .month, .day], from: reminderDate)
                components.hour = 9
                components.minute = 0
                if let candidate = calendar.date(from: components), candidate > now {
                    dates.append(candidate)
                }
                if dates.count == 2 { break }
            }
            return dates
        }

        for category in categories where category["fixedEnabled"] as? Bool == true {
            guard let id = category["id"] as? String, !id.isEmpty,
                  let name = category["name"] as? String, !name.isEmpty else { continue }
            let amount = number(category["budget"])
            for date in upcomingReminderDates(day: category["dueDay"] as? Int ?? 1) where scheduled < maximumScheduled {
                let content = UNMutableNotificationContent()
                content.title = "Upcoming bill / EMI"
                content.body = amount > 0 ? "\(name) is due soon · \(money(amount))" : "\(name) is due soon."
                content.sound = sound
                let components = calendar.dateComponents([.year, .month, .day, .hour, .minute], from: date)
                let monthKey = String(format: "%04d-%02d", calendar.component(.year, from: date), calendar.component(.month, from: date))
                let request = UNNotificationRequest(
                    identifier: "bora.commitment.category.\(id).\(monthKey)",
                    content: content,
                    trigger: UNCalendarNotificationTrigger(dateMatching: components, repeats: false)
                )
                do { try await center.add(request); scheduled += 1 } catch { continue }
            }
        }

        for item in recurring where (item["active"] as? Bool ?? true) && (item["scheduleType"] as? String != "income") {
            guard let id = item["id"] as? String, !id.isEmpty,
                  let name = item["name"] as? String, !name.isEmpty else { continue }
            let amount = number(item["amount"])
            for date in upcomingReminderDates(day: item["day"] as? Int ?? 1) where scheduled < maximumScheduled {
                let content = UNMutableNotificationContent()
                content.title = "Upcoming payment"
                content.body = amount > 0 ? "\(name) is due soon · \(money(amount))" : "\(name) is due soon."
                content.sound = sound
                let components = calendar.dateComponents([.year, .month, .day, .hour, .minute], from: date)
                let monthKey = String(format: "%04d-%02d", calendar.component(.year, from: date), calendar.component(.month, from: date))
                let request = UNNotificationRequest(
                    identifier: "bora.commitment.recurring.\(id).\(monthKey)",
                    content: content,
                    trigger: UNCalendarNotificationTrigger(dateMatching: components, repeats: false)
                )
                do { try await center.add(request); scheduled += 1 } catch { continue }
            }
        }
    }

    func sendTestNotification(sound: String) async -> Bool {
        let current = await center.notificationSettings()
        guard current.authorizationStatus == .authorized || current.authorizationStatus == .provisional else { return false }
        prepareCustomSounds()
        let content = UNMutableNotificationContent()
        content.title = "BORA notification test"
        content.body = "Your BORA alert sound is ready."
        content.sound = notificationSound(sound)
        let request = UNNotificationRequest(identifier: "bora.notification.test.\(UUID().uuidString)", content: content,
            trigger: UNTimeIntervalNotificationTrigger(timeInterval: 1, repeats: false))
        do { try await center.add(request); return true } catch { return false }
    }

    func refreshDailyReminder(settings: [String: Any]) {
        center.removePendingNotificationRequests(withIdentifiers: ["bora.daily.reminder"])
        guard settings["notificationsEnabled"] as? Bool ?? false,
              settings["billEMIReminders"] as? Bool ?? true else { return }
        let time = settings["reminderTime"] as? String ?? "09:00"
        let parts = time.split(separator: ":").compactMap { Int($0) }
        let content = UNMutableNotificationContent()
        content.title = "BORA daily reminder"
        content.body = "Take a moment to review your budget, upcoming bills and financial activity."
        content.sound = notificationSound(settings["alertSound"] as? String ?? "Default")
        var date = DateComponents()
        date.hour = parts.first ?? 9
        date.minute = parts.count > 1 ? parts[1] : 0
        let request = UNNotificationRequest(identifier: "bora.daily.reminder", content: content,
                                            trigger: UNCalendarNotificationTrigger(dateMatching: date, repeats: true))
        center.add(request)
    }

    func postTransaction(type: String, amount: Double, category: String, settings: [String: Any]) {
        guard settings["notificationsEnabled"] as? Bool ?? false,
              settings["transactionAlerts"] as? Bool ?? true else { return }
        let content = UNMutableNotificationContent()
        content.title = type == "expense" ? "Expense recorded" : (type == "income" ? "Income recorded" : "Savings recorded")
        content.body = "\(category): \(money(amount))"
        prepareCustomSounds()
        content.sound = notificationSound(settings["alertSound"] as? String ?? "Default")
        let request = UNNotificationRequest(identifier: "bora.transaction.\(UUID().uuidString)",
                                            content: content, trigger: UNTimeIntervalNotificationTrigger(timeInterval: 1, repeats: false))
        center.add(request)
    }

    // Await delivery registration so a Shortcuts automation can finish only after
    // iOS has accepted the bank-transaction notification request.
    func postImportedBankTransaction(type: String, amount: Double, category: String, settings: [String: Any]) async {
        guard settings["notificationsEnabled"] as? Bool ?? false,
              settings["transactionAlerts"] as? Bool ?? true else { return }
        let content = UNMutableNotificationContent()
        content.title = type == "expense" ? "Bank expense detected" : "Bank credit detected"
        content.body = "\(category): \(money(amount))"
        content.sound = notificationSound(settings["alertSound"] as? String ?? "Default")
        let request = UNNotificationRequest(
            identifier: "bora.bank.transaction.\(UUID().uuidString)",
            content: content,
            trigger: UNTimeIntervalNotificationTrigger(timeInterval: 1, repeats: false)
        )
        do { try await center.add(request) } catch {
            // The imported transaction remains saved; iOS notification settings may block delivery.
        }
    }

    func postBudgetAlert(category: String, spent: Double, limit: Double, settings: [String: Any], monthKey: String? = nil) {
        guard settings["notificationsEnabled"] as? Bool ?? false,
              settings["budgetAlerts"] as? Bool ?? true, limit > 0, spent >= limit else { return }
        let content = UNMutableNotificationContent()
        content.title = "Budget limit reached"
        content.body = "\(category) has reached its budget of \(money(limit))."
        content.sound = notificationSound(settings["alertSound"] as? String ?? "Default")
        let gregorian = Calendar(identifier: .gregorian)
        let now = Date()
        let monthSuffix = monthKey ?? String(format: "%04d-%02d", gregorian.component(.year, from: now), gregorian.component(.month, from: now))
        let request = UNNotificationRequest(identifier: "bora.budget.\(category).\(monthSuffix)",
                                            content: content, trigger: UNTimeIntervalNotificationTrigger(timeInterval: 1, repeats: false))
        center.add(request)
    }
}

extension BoraNotificationCenter: UNUserNotificationCenterDelegate {
    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter,
        willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        completionHandler([.banner, .list, .sound, .badge])
    }
}

// MARK: - Local-first data store

@MainActor
final class BudgetStore: ObservableObject {
    @Published var db: [String: Any] = [:]
    @Published var selectedMonth = Calendar.current.startOfMonth
    @Published var alertMessage: String?
    @Published var showingAlert = false
    @Published private(set) var syncRevision = 0

    private let key = "budgetos-local-v1"
    private let legacyKey = "budgetos-webview-v3"
    private let gregorianCalendar = Calendar(identifier: .gregorian)
    private var lastPersistedData: Data?

    private static func posixFormatter(_ format: String) -> DateFormatter {
        let formatter = DateFormatter()
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = format
        return formatter
    }

    init() {
        load()
        // Keep the palette's shared appearance source aligned with persisted app settings.
        let startupSettings = db["settings"] as? [String: Any] ?? [:]
        let storedMode = startupSettings["mode"] as? String ?? "dark"
        let storedVisualTheme = startupSettings["visualTheme"] as? String ?? "purple"
        UserDefaults.standard.set(storedMode, forKey: "budgetos.appearance.mode")
        UserDefaults.standard.set(storedVisualTheme, forKey: "budgetos.visualTheme")
    }

    private func load() {
        let defaults = UserDefaults.standard
        if let data = defaults.data(forKey: key),
           let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            db = object
            lastPersistedData = data
        } else if let legacy = defaults.data(forKey: legacyKey),
                  let object = try? JSONSerialization.jsonObject(with: legacy) as? [String: Any] {
            db = object
            persist()
        } else {
            db = ["income": 0.0, "categories": [], "entries": [], "loans": [],
                  "assets": [], "liabilities": [], "goals": [], "recurringPayments": [],
                  "paymentCards": [], "bankAccounts": [], "netWorthSnapshots": [], "chatHistory": [], "boraMemory": [],
                  "settings": ["animations": true, "glow": true, "smooth": true],
                  "profile": [:], "theme": "purple", "onboarding": ["completed": false]]
            persist()
        }
        normalize()
        processDueScheduledEntries()
    }

    private func normalize() {
        // Migrate older local assistant memories/settings into Bora AI without losing user data.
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
        guard let data = UserDefaults.standard.data(forKey: key),
              data != lastPersistedData,
              let restored = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return }
        lastPersistedData = data
        db = restored
        normalize()
        let settings = db["settings"] as? [String: Any] ?? [:]
        UserDefaults.standard.set(settings["mode"] as? String ?? "dark", forKey: "budgetos.appearance.mode")
        UserDefaults.standard.set(settings["visualTheme"] as? String ?? "purple", forKey: "budgetos.visualTheme")
        BoraNotificationCenter.shared.refreshAll(
            settings: settings,
            categories: db["categories"] as? [[String: Any]] ?? [],
            recurring: db["recurringPayments"] as? [[String: Any]] ?? []
        )
        if markPendingSync { syncRevision += 1 }
    }

    func persist(syncable: Bool = true) {
        guard JSONSerialization.isValidJSONObject(db),
              let data = try? JSONSerialization.data(withJSONObject: db, options: [.sortedKeys]) else { return }
        lastPersistedData = data
        UserDefaults.standard.set(data, forKey: key)
        let settings = db["settings"] as? [String: Any] ?? [:]
        let appearanceMode = settings["mode"] as? String ?? "dark"
        let visualTheme = settings["visualTheme"] as? String ?? "purple"
        UserDefaults.standard.set(appearanceMode, forKey: "budgetos.appearance.mode")
        UserDefaults.standard.set(visualTheme, forKey: "budgetos.visualTheme")
        if syncable { syncRevision += 1 }
        BoraNotificationCenter.shared.refreshAll(
            settings: settings,
            categories: db["categories"] as? [[String: Any]] ?? [],
            recurring: db["recurringPayments"] as? [[String: Any]] ?? []
        )
    }

    var categories: [[String: Any]] { db["categories"] as? [[String: Any]] ?? [] }
    var entries: [[String: Any]] { db["entries"] as? [[String: Any]] ?? [] }
    var loans: [[String: Any]] { db["loans"] as? [[String: Any]] ?? [] }
    var assets: [[String: Any]] { db["assets"] as? [[String: Any]] ?? [] }
    var liabilities: [[String: Any]] { db["liabilities"] as? [[String: Any]] ?? [] }
    var bankAccounts: [[String: Any]] { db["bankAccounts"] as? [[String: Any]] ?? [] }
    var netWorthSnapshots: [[String: Any]] { db["netWorthSnapshots"] as? [[String: Any]] ?? [] }
    var goals: [[String: Any]] { db["goals"] as? [[String: Any]] ?? [] }
    var recurring: [[String: Any]] { db["recurringPayments"] as? [[String: Any]] ?? [] }
    var themeMode: String { (db["settings"] as? [String: Any])?["mode"] as? String ?? "dark" }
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
    var onboardingComplete: Bool {
        if (db["onboarding"] as? [String: Any])?["completed"] as? Bool == true { return true }
        let profile = db["profile"] as? [String: Any] ?? [:]
        return !categories.isEmpty || !entries.isEmpty || number(db["income"]) > 0 ||
            !(profile["name"] as? String ?? "").isEmpty
    }

    var monthKey: String {
        let parts = gregorianCalendar.dateComponents([.year, .month], from: selectedMonth)
        return String(format: "%04d-%02d", parts.year ?? 0, parts.month ?? 1)
    }
    var monthEntries: [[String: Any]] { entries.filter { (($0["date"] as? String) ?? "").hasPrefix(monthKey) } }

    func budgetAmount(for category: [String: Any], inMonthKey targetMonthKey: String? = nil) -> Double {
        let resolvedMonthKey = targetMonthKey ?? monthKey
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
        var cursor = gregorianCalendar.date(from: DateComponents(year: parts[0], month: parts[1], day: 1)) ?? selectedMonth
        let end = gregorianCalendar.date(from: DateComponents(year: selected[0], month: selected[1], day: 1)) ?? selectedMonth
        var carry = 0.0
        let monthFormatter = Self.posixFormatter("yyyy-MM")
        while cursor < end {
            let ym = monthFormatter.string(from: cursor)
            let monthBudget = rawOverrides[ym].map { max(0, number($0)) } ?? base
            let spent = entries.filter { (($0["date"] as? String) ?? "").hasPrefix(ym) && ($0["category"] as? String) == (category["name"] as? String ?? "") && ($0["type"] as? String) == "expense" }.reduce(0) { $0 + number($1["amount"]) }
            carry = max(0, monthBudget + carry - spent)
            guard let next = gregorianCalendar.date(byAdding: .month, value: 1, to: cursor) else { break }
            cursor = next
        }
        return monthBase + carry
    }
    var recordedIncome: Double {
        monthEntries.filter { ($0["type"] as? String) == "income" }.reduce(0) { $0 + number($1["amount"]) }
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
    var expenses: Double { monthEntries.filter { ($0["type"] as? String) == "expense" }.reduce(0) { $0 + number($1["amount"]) } }
    var savings: Double { monthEntries.filter { ($0["type"] as? String) == "saving" }.reduce(0) { $0 + number($1["amount"]) } }
    var assetsTotal: Double {
        assets.reduce(0) { $0 + number($1["amount"]) } +
        bankAccounts.filter { $0["includeInNetWorth"] as? Bool ?? true }.reduce(0) { $0 + number($1["balance"] ?? $1["amount"]) }
    }
    var liabilitiesTotal: Double { liabilities.reduce(0) { $0 + number($1["amount"]) } + loans.reduce(0) { $0 + number($1["balance"] ?? $1["amount"]) } }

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
        // Category spend, remaining budget, monthly totals and trends are derived from entries.
        // Removing an expense therefore refunds its full amount to its original category immediately.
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
        let formatter = Self.posixFormatter("yyyy-MM-dd")
        var rows = recurring
        rows.append(["id": UUID().uuidString, "scheduleType": "income", "name": name, "amount": amount,
                     "startDate": formatter.string(from: firstDate), "day": gregorianCalendar.component(.day, from: firstDate),
                     "frequency": "monthly", "note": String(note.prefix(200)), "paymentMethod": method, "active": true])
        db["recurringPayments"] = rows
        persist()
    }

    private func recurringIncomeOccurs(_ item: [String: Any], in month: Date) -> Bool {
        let formatter = Self.posixFormatter("yyyy-MM-dd")
        guard let startString = item["startDate"] as? String, let start = formatter.date(from: startString),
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
        let formatter = Self.posixFormatter("yyyy-MM-dd")
        var rows = entries
        var changed = false
        for schedule in recurring where (schedule["scheduleType"] as? String) == "income" && (schedule["active"] as? Bool ?? true) {
            guard let id = schedule["id"] as? String, let startString = schedule["startDate"] as? String else { continue }
            guard let start = formatter.date(from: startString) else { continue }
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

    // Posts each enabled fixed monthly commitment as an expense on its due date.
    // The occurrence ID makes processing safe to repeat on launch and foreground entry.
    func postDueFixedCommitments(asOf date: Date = Date()) {
        let calendar = gregorianCalendar
        let today = calendar.startOfDay(for: date)
        let formatter = Self.posixFormatter("yyyy-MM")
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
        settings[name] = value
        db["settings"] = settings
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

        // Accept both the plain local export and the versioned Google Drive backup envelope.
        if object["app"] as? String == "BudgetOS",
           object["formatVersion"] as? Int == 1,
           let wrappedData = object["data"] as? [String: Any] {
            object = wrappedData
        }

        guard object["categories"] is [[String: Any]],
              object["entries"] is [[String: Any]] else {
            throw NSError(domain: "BudgetOS", code: 2, userInfo: [NSLocalizedDescriptionKey: "This JSON file does not contain a supported BORA backup. Choose a BORA backup exported from the app."])
        }

        db = object
        normalize()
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

// MARK: - Navigation and edge-to-edge layout


private struct GoogleDriveTokens: Codable {
    var accessToken: String
    var refreshToken: String?
    var expiresAt: TimeInterval
}

struct GoogleAccountProfile: Codable, Identifiable, Equatable {
    var email: String
    var photoURL: String?
    var id: String { email.lowercased() }
}

@MainActor
final class GoogleDriveService: NSObject, ObservableObject, ASWebAuthenticationPresentationContextProviding {
    @Published private(set) var email = ""
    @Published private(set) var photoURL: URL?
    @Published private(set) var signedInAccounts: [GoogleAccountProfile] = []
    @Published private(set) var isSignedIn = false
    @Published private(set) var isBusy = false
    @Published private(set) var isWiFiAvailable = false
    @Published var statusMessage = "Google Drive is not connected."
    @Published private(set) var backupHistory: [[String: Any]] = []
    private var wasNetworkConnected = false
    private let networkMonitor = NWPathMonitor()
    private let networkQueue = DispatchQueue(label: "BudgetOS.NetworkMonitor")
    private var backupRequestedWhileBusy = false

    private let clientID = "992722983409-v95basvmf0b41hsctac4nga5kpcapigt.apps.googleusercontent.com"
    private let callbackScheme = "com.googleusercontent.apps.992722983409-v95basvmf0b41hsctac4nga5kpcapigt"
    private let rootFolderName = "BORA"
    private let backupsFolderName = "Backups"
    private let mainDataName = "Main App Data.json"
    private let keychainService = "com.balabalaji.budgetos.google-drive"
    private let keychainAccount = "oauth-tokens"
    private let accountsKey = "budgetos-google-drive-accounts-v1"
    private let activeAccountKey = "budgetos-google-drive-active-account-v1"
    // Keychain items may survive app deletion/reinstallation. This local preference
    // records that the user explicitly connected Google in this installation.
    private let explicitConnectionKey = "budgetos-google-drive-explicit-connection-v1"
    private var authSession: ASWebAuthenticationSession?

    override init() {
        super.init()
        networkMonitor.pathUpdateHandler = { [weak self] path in
            DispatchQueue.main.async {
                guard let self else { return }
                self.isWiFiAvailable = path.usesInterfaceType(.wifi)
                if path.status == .satisfied && !self.wasNetworkConnected {
                    NotificationCenter.default.post(name: .budgetOSNetworkAvailable, object: nil)
                }
                self.wasNetworkConnected = path.status == .satisfied
            }
        }
        networkMonitor.start(queue: networkQueue)
        Task { await restoreSavedSession() }
    }

    func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        if let keyWindow = scenes.flatMap(\.windows).first(where: \.isKeyWindow) { return keyWindow }
        if let firstWindow = scenes.flatMap(\.windows).first { return firstWindow }
        if let activeScene = scenes.first { return UIWindow(windowScene: activeScene) }
        return UIWindow()
    }

    private func driveFileURL(fileID: String, query: String? = nil, upload: Bool = false) throws -> URL {
        let trimmed = fileID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              let encoded = trimmed.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) else {
            throw DriveError.invalidURL
        }
        let base = upload
            ? "https://www.googleapis.com/upload/drive/v3/files/\(encoded)"
            : "https://www.googleapis.com/drive/v3/files/\(encoded)"
        let full = query.map { "\(base)?\($0)" } ?? base
        guard let url = URL(string: full) else { throw DriveError.invalidURL }
        return url
    }

    private func updateAuthMetadata(_ updates: [String: Any], in store: BudgetStore) {
        var auth = store.db["auth"] as? [String: Any] ?? [:]
        for (k, v) in updates { auth[k] = v }
        store.db["auth"] = auth
    }

    func signIn() async {
        guard !isBusy else { return }
        isBusy = true
        statusMessage = "Opening secure Google sign-in…"
        defer { isBusy = false }
        do {
            let verifier = Self.randomURLSafeString(byteCount: 48)
            let digest = Data(SHA256.hash(data: Data(verifier.utf8)))
            let challenge = digest.base64EncodedString()
                .replacingOccurrences(of: "+", with: "-")
                .replacingOccurrences(of: "/", with: "_")
                .replacingOccurrences(of: "=", with: "")
            let state = Self.randomURLSafeString(byteCount: 24)
            var components = URLComponents(string: "https://accounts.google.com/o/oauth2/v2/auth")!
            components.queryItems = [
                URLQueryItem(name: "client_id", value: clientID),
                URLQueryItem(name: "redirect_uri", value: callbackScheme + ":/oauth2redirect"),
                URLQueryItem(name: "response_type", value: "code"),
                URLQueryItem(name: "scope", value: "openid email https://www.googleapis.com/auth/drive"),
                URLQueryItem(name: "access_type", value: "offline"),
                URLQueryItem(name: "prompt", value: "select_account consent"),
                URLQueryItem(name: "include_granted_scopes", value: "true"),
                URLQueryItem(name: "state", value: state),
                URLQueryItem(name: "code_challenge", value: challenge),
                URLQueryItem(name: "code_challenge_method", value: "S256")
            ]
            guard let url = components.url else { throw DriveError.invalidURL }
            let callback = try await authorizationCallback(for: url, expectedState: state)
            guard let code = URLComponents(url: callback, resolvingAgainstBaseURL: false)?
                .queryItems?.first(where: { $0.name == "code" })?.value else {
                throw DriveError.missingCode
            }

            let response = try await exchange(code: code, verifier: verifier)
            var tokens = try makeTokens(from: response, previous: nil)
            let user = try await getJSON("https://www.googleapis.com/oauth2/v2/userinfo", token: tokens.accessToken)
            let accountEmail = (user["email"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !accountEmail.isEmpty else { throw DriveError.invalidResponse }

            // Preserve a previously granted refresh token for this same Google account only.
            if tokens.refreshToken == nil {
                tokens.refreshToken = readTokens(for: accountEmail)?.refreshToken
            }
            saveTokens(tokens, for: accountEmail)
            let profile = GoogleAccountProfile(email: accountEmail, photoURL: user["picture"] as? String)
            var profiles = loadAccountProfiles().filter { $0.id != profile.id }
            profiles.insert(profile, at: 0)
            saveAccountProfiles(profiles)
            UserDefaults.standard.set(accountEmail, forKey: activeAccountKey)
            UserDefaults.standard.set(true, forKey: explicitConnectionKey)

            signedInAccounts = profiles
            email = accountEmail
            photoURL = profile.photoURL.flatMap(URL.init(string:))
            isSignedIn = true
            statusMessage = "Connected as \(email). Your other signed-in Google accounts are still available."
        } catch {
            statusMessage = "Google sign-in failed: \(error.localizedDescription)"
        }
    }

    func switchAccount(to accountEmail: String) async {
        guard !isBusy else { return }
        guard let saved = readTokens(for: accountEmail) else {
            statusMessage = "This Google account needs sign-in again."
            return
        }
        isBusy = true
        defer { isBusy = false }
        do {
            let tokens = try await currentTokens(saved, for: accountEmail)
            let user = try await getJSON("https://www.googleapis.com/oauth2/v2/userinfo", token: tokens.accessToken)
            let verifiedEmail = (user["email"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard verifiedEmail.caseInsensitiveCompare(accountEmail) == .orderedSame else {
                throw DriveError.invalidResponse
            }
            saveTokens(tokens, for: verifiedEmail)
            let profile = GoogleAccountProfile(email: verifiedEmail, photoURL: user["picture"] as? String)
            var profiles = loadAccountProfiles().filter { $0.id != profile.id }
            profiles.insert(profile, at: 0)
            saveAccountProfiles(profiles)
            UserDefaults.standard.set(verifiedEmail, forKey: activeAccountKey)
            signedInAccounts = profiles
            email = verifiedEmail
            photoURL = profile.photoURL.flatMap(URL.init(string:))
            isSignedIn = true
            statusMessage = "Switched to \(email)."
        } catch {
            if let urlError = error as? URLError,
               let cached = loadAccountProfiles().first(where: { $0.email.caseInsensitiveCompare(accountEmail) == .orderedSame }),
               saved.refreshToken != nil || saved.expiresAt > Date().timeIntervalSince1970 {
                email = cached.email
                photoURL = cached.photoURL.flatMap(URL.init(string:))
                isSignedIn = true
                statusMessage = "Offline (\(urlError.localizedDescription)). Google Drive will sync when online."
            } else {
                statusMessage = "Couldn't switch Google account: \(error.localizedDescription)"
            }
        }
    }

    private func loadAccountProfiles() -> [GoogleAccountProfile] {
        guard let data = UserDefaults.standard.data(forKey: accountsKey),
              let profiles = try? JSONDecoder().decode([GoogleAccountProfile].self, from: data) else { return [] }
        return profiles
    }

    private func saveAccountProfiles(_ profiles: [GoogleAccountProfile]) {
        signedInAccounts = profiles
        guard let data = try? JSONEncoder().encode(profiles) else { return }
        UserDefaults.standard.set(data, forKey: accountsKey)
    }

    @discardableResult
    func backup(store: BudgetStore) async -> Bool {
        let settings = store.db["settings"] as? [String: Any] ?? [:]
        if (settings["syncWifiOnly"] as? Bool ?? true) && !isWiFiAvailable {
            statusMessage = "Waiting for Wi-Fi. Wi-Fi-only sync is enabled in Settings."
            return false
        }
        guard !isBusy else {
            backupRequestedWhileBusy = true
            return false
        }
        isBusy = true
        statusMessage = "Updating BORA/Main App Data.json…"
        defer {
            isBusy = false
            if backupRequestedWhileBusy {
                backupRequestedWhileBusy = false
                Task { await self.backup(store: store) }
            }
        }
        do {
            let tokens = try await validTokens()
            var snapshot = store.db
            snapshot.removeValue(forKey: "auth")
            let data = try JSONSerialization.data(withJSONObject: snapshot, options: [.prettyPrinted, .sortedKeys])
            let rootID = try await ensureFolder(rootFolderName, parentID: nil, token: tokens.accessToken)
            let existingMain = try await findFile(named: mainDataName, parentID: rootID, token: tokens.accessToken)
            let main = try await uploadJSON(data, name: mainDataName, parentID: rootID,
                                            existingID: existingMain?["id"] as? String,
                                            token: tokens.accessToken)

            updateAuthMetadata([
                "mode": "google-drive", "localOnly": false, "email": email,
                "lastDriveSyncAt": ISO8601DateFormatter().string(from: Date()),
                "driveFileId": main["id"] as? String ?? ""
            ], in: store)
            store.persist(syncable: false)
            UserDefaults.standard.set(false, forKey: "bora.pendingLocalChanges")
            statusMessage = "Sync complete. Shared BORA/Main App Data.json is up to date."
            return true
        } catch {
            statusMessage = "Backup failed: \(error.localizedDescription)"
            return false
        }
    }

    // The canonical live JSON is shared with Gemini. Dated files are immutable restore points.
    func syncFromCloud(store: BudgetStore) async {
        guard isSignedIn else {
            statusMessage = "Connect Google Drive in Settings to sync your data."
            return
        }
        let settings = store.db["settings"] as? [String: Any] ?? [:]
        if (settings["syncWifiOnly"] as? Bool ?? true) && !isWiFiAvailable {
            statusMessage = "Waiting for Wi-Fi. Wi-Fi-only sync is enabled in Settings."
            return
        }
        guard !isBusy else { return }
        isBusy = true
        statusMessage = "Checking BORA/Main App Data.json…"
        defer {
            isBusy = false
            if backupRequestedWhileBusy {
                backupRequestedWhileBusy = false
                Task { await self.backup(store: store) }
            }
        }
        do {
            let tokens = try await validTokens()
            let rootID = try await ensureFolder(rootFolderName, parentID: nil, token: tokens.accessToken)
            guard let file = try await findFile(named: mainDataName, parentID: rootID, token: tokens.accessToken),
                  let fileID = file["id"] as? String else {
                statusMessage = "No BORA main file found yet. Creating it from this iPhone…"
                isBusy = false
                await backup(store: store)
                return
            }
            let url = try driveFileURL(fileID: fileID, query: "alt=media")
            var authorized = URLRequest(url: url)
            authorized.setValue("Bearer \(tokens.accessToken)", forHTTPHeaderField: "Authorization")
            let data = try await performData(authorized)
            // BudgetStore.restore validates plain exports and the versioned { app, formatVersion, data } envelope.
            // Avoid rejecting a valid wrapped backup before the restore validator can inspect it.
            try store.restore(data, syncable: false)
            updateAuthMetadata([
                "mode": "google-drive", "localOnly": false, "email": email,
                "driveFileId": fileID,
                "lastDriveSyncAt": ISO8601DateFormatter().string(from: Date())
            ], in: store)
            store.persist(syncable: false)
            try await loadBackupHistory(token: tokens.accessToken)
            statusMessage = "Sync complete. Latest shared BORA data loaded from Google Drive."
        } catch {
            statusMessage = "Sync failed: \(error.localizedDescription)"
        }
    }

    func refreshBackupHistory() async {
        guard isSignedIn, !isBusy else { return }
        do {
            let tokens = try await validTokens()
            try await loadBackupHistory(token: tokens.accessToken)
            if backupHistory.count > 5 {
                for old in backupHistory.dropFirst(5) {
                    if let oldID = old["id"] as? String { try await deleteDriveFile(oldID, token: tokens.accessToken) }
                }
                try await loadBackupHistory(token: tokens.accessToken)
            }
        } catch {
            statusMessage = "Couldn't load backup history: \(error.localizedDescription)"
        }
    }

    func createBackup(store: BudgetStore) async {
        guard isSignedIn else {
            statusMessage = "Connect Google Drive before creating a cloud backup."
            return
        }
        guard !isBusy else { return }
        isBusy = true
        statusMessage = "Creating a dated BORA backup…"
        defer {
            isBusy = false
            if backupRequestedWhileBusy {
                backupRequestedWhileBusy = false
                Task { await self.backup(store: store) }
            }
        }
        do {
            let tokens = try await validTokens()
            var snapshot = store.db
            snapshot.removeValue(forKey: "auth")
            let data = try JSONSerialization.data(withJSONObject: snapshot, options: [.prettyPrinted, .sortedKeys])
            let rootID = try await ensureFolder(rootFolderName, parentID: nil, token: tokens.accessToken)
            let backupsID = try await ensureFolder(backupsFolderName, parentID: rootID, token: tokens.accessToken)
            let now = Date()
            let dateFormatter = DateFormatter()
            dateFormatter.calendar = Calendar(identifier: .gregorian)
            dateFormatter.locale = Locale(identifier: "en_US_POSIX")
            dateFormatter.dateFormat = "yyyy-MM-dd"
            let dateFolderID = try await ensureFolder(dateFormatter.string(from: now), parentID: backupsID, token: tokens.accessToken)
            let timeFormatter = DateFormatter()
            timeFormatter.calendar = Calendar(identifier: .gregorian)
            timeFormatter.locale = Locale(identifier: "en_US_POSIX")
            timeFormatter.dateFormat = "HH-mm-ss"
            let fileName = "Backup_\(dateFormatter.string(from: now))_\(timeFormatter.string(from: now)).json"
            _ = try await uploadJSON(data, name: fileName, parentID: dateFolderID, existingID: nil, token: tokens.accessToken)
            try await loadBackupHistory(token: tokens.accessToken)
            // Keep only the five newest backup files across all dated folders.
            if backupHistory.count > 5 {
                for old in backupHistory.dropFirst(5) {
                    if let oldID = old["id"] as? String { try await deleteDriveFile(oldID, token: tokens.accessToken) }
                }
                try await loadBackupHistory(token: tokens.accessToken)
            }
            updateAuthMetadata([
                "mode": "google-drive", "localOnly": false, "email": email,
                "lastDriveBackupAt": ISO8601DateFormatter().string(from: now),
                "driveFileId": (try await findFile(named: mainDataName, parentID: rootID, token: tokens.accessToken))?["id"] as? String ?? ""
            ], in: store)
            store.persist(syncable: false)
            statusMessage = "Backup created. The five newest backups are retained."
        } catch {
            statusMessage = "Backup failed: \(error.localizedDescription)"
        }
    }

    private func deleteDriveFile(_ fileID: String, token: String) async throws {
        var request = URLRequest(url: try driveFileURL(fileID: fileID))
        request.httpMethod = "DELETE"
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        _ = try await performData(request)
    }

    func restoreBackup(store: BudgetStore, fileID: String) async {
        guard !isBusy else { return }
        isBusy = true
        statusMessage = "Restoring selected BORA backup…"
        defer {
            isBusy = false
            if backupRequestedWhileBusy {
                backupRequestedWhileBusy = false
                Task { await self.backup(store: store) }
            }
        }
        do {
            let tokens = try await validTokens()
            let url = try driveFileURL(fileID: fileID, query: "alt=media")
            var authorized = URLRequest(url: url)
            authorized.setValue("Bearer \(tokens.accessToken)", forHTTPHeaderField: "Authorization")
            let data = try await performData(authorized)
            try store.restore(data, syncable: false)
            isBusy = false
            let synced = await backup(store: store) // Replaces the live file and records the restored state.
            if synced {
                updateAuthMetadata(["lastDriveRestoreAt": ISO8601DateFormatter().string(from: Date())], in: store)
                store.persist(syncable: false)
                statusMessage = "Backup restored. The live BORA file has been updated."
            } else {
                UserDefaults.standard.set(true, forKey: "bora.pendingLocalChanges")
                statusMessage = "Backup restored locally. Live Drive file will update when sync completes."
            }
        } catch {
            statusMessage = "Restore failed: \(error.localizedDescription)"
        }
    }

    func restore(store: BudgetStore) async {
        guard !isBusy else { return }
        isBusy = true
        statusMessage = "Checking existing BORA data in Google Drive…"
        defer {
            isBusy = false
            if backupRequestedWhileBusy {
                backupRequestedWhileBusy = false
                Task { await self.backup(store: store) }
            }
        }
        do {
            let tokens = try await validTokens()
            let rootID = try await ensureFolder(rootFolderName, parentID: nil, token: tokens.accessToken)
            _ = try await ensureFolder(backupsFolderName, parentID: rootID, token: tokens.accessToken)
            guard let file = try await findFile(named: mainDataName, parentID: rootID, token: tokens.accessToken),
                  let fileID = file["id"] as? String else {
                statusMessage = "BORA Drive folders are ready. No existing cloud data was found; your local data was left untouched."
                return
            }
            let url = try driveFileURL(fileID: fileID, query: "alt=media")
            var authorized = URLRequest(url: url)
            authorized.setValue("Bearer \(tokens.accessToken)", forHTTPHeaderField: "Authorization")
            let data = try await performData(authorized)
            try store.restore(data, syncable: false)
            updateAuthMetadata([
                "mode": "google-drive", "localOnly": false, "email": email,
                "driveFileId": fileID, "lastDriveRestoreAt": ISO8601DateFormatter().string(from: Date())
            ], in: store)
            store.persist(syncable: false)
            statusMessage = "Existing BORA data was read from Google Drive. No Drive files were changed."
        } catch {
            statusMessage = "Restore failed: \(error.localizedDescription)"
        }
    }

    private func ensureFolder(_ name: String, parentID: String?, token: String) async throws -> String {
        var components = URLComponents(string: "https://www.googleapis.com/drive/v3/files")!
        var query = "name = '\(name)' and mimeType = 'application/vnd.google-apps.folder' and trashed = false"
        if let parentID { query += " and '\(parentID)' in parents" }
        else { query += " and 'root' in parents" }
        components.queryItems = [
            URLQueryItem(name: "q", value: query),
            URLQueryItem(name: "spaces", value: "drive"),
            URLQueryItem(name: "pageSize", value: "20"),
            URLQueryItem(name: "fields", value: "files(id,name)")
        ]
        let found = try await getJSON(components.url!, token: token)
        if let id = (found["files"] as? [[String: Any]])?.first?["id"] as? String { return id }
        var metadata: [String: Any] = ["name": name, "mimeType": "application/vnd.google-apps.folder"]
        if let parentID { metadata["parents"] = [parentID] }
        var request = URLRequest(url: URL(string: "https://www.googleapis.com/drive/v3/files")!)
        request.httpMethod = "POST"
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: metadata)
        let created = try await performJSON(request)
        guard let id = created["id"] as? String else { throw DriveError.invalidResponse }
        return id
    }

    private func findFile(named name: String, parentID: String, token: String) async throws -> [String: Any]? {
        var components = URLComponents(string: "https://www.googleapis.com/drive/v3/files")!
        components.queryItems = [
            URLQueryItem(name: "q", value: "name = '\(name)' and '\(parentID)' in parents and trashed = false"),
            URLQueryItem(name: "spaces", value: "drive"),
            URLQueryItem(name: "pageSize", value: "20"),
            URLQueryItem(name: "orderBy", value: "modifiedTime desc"),
            URLQueryItem(name: "fields", value: "files(id,name,modifiedTime,size)")
        ]
        let result = try await getJSON(components.url!, token: token)
        return (result["files"] as? [[String: Any]])?.first
    }

    private func uploadJSON(_ data: Data, name: String, parentID: String, existingID: String?, token: String) async throws -> [String: Any] {
        var metadataObject: [String: Any] = ["name": name, "mimeType": "application/json"]
        if existingID == nil { metadataObject["parents"] = [parentID] }
        let metadata = try JSONSerialization.data(withJSONObject: metadataObject)
        let boundary = "bora_" + Self.randomURLSafeString(byteCount: 18)
        var body = Data()
        body.append(Data("--\(boundary)\r\nContent-Type: application/json; charset=UTF-8\r\n\r\n".utf8))
        body.append(metadata)
        body.append(Data("\r\n--\(boundary)\r\nContent-Type: application/json; charset=UTF-8\r\n\r\n".utf8))
        body.append(data)
        body.append(Data("\r\n--\(boundary)--".utf8))
        let url: URL
        let method: String
        if let existingID {
            url = try driveFileURL(fileID: existingID, query: "uploadType=multipart", upload: true)
            method = "PATCH"
        } else {
            url = URL(string: "https://www.googleapis.com/upload/drive/v3/files?uploadType=multipart")!
            method = "POST"
        }
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.httpBody = body
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("multipart/related; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        return try await performJSON(request)
    }

    private func loadBackupHistory(token: String) async throws {
        let rootID = try await ensureFolder(rootFolderName, parentID: nil, token: token)
        let backupsID = try await ensureFolder(backupsFolderName, parentID: rootID, token: token)
        var foldersQuery = URLComponents(string: "https://www.googleapis.com/drive/v3/files")!
        foldersQuery.queryItems = [
            URLQueryItem(name: "q", value: "'\(backupsID)' in parents and mimeType = 'application/vnd.google-apps.folder' and trashed = false"),
            URLQueryItem(name: "spaces", value: "drive"),
            URLQueryItem(name: "pageSize", value: "100"),
            URLQueryItem(name: "orderBy", value: "name desc"),
            URLQueryItem(name: "fields", value: "files(id,name)")
        ]
        let folders = try await getJSON(foldersQuery.url!, token: token)["files"] as? [[String: Any]] ?? []
        var history: [[String: Any]] = []
        for folder in folders {
            guard let folderID = folder["id"] as? String else { continue }
            var filesQuery = URLComponents(string: "https://www.googleapis.com/drive/v3/files")!
            filesQuery.queryItems = [
                URLQueryItem(name: "q", value: "'\(folderID)' in parents and mimeType != 'application/vnd.google-apps.folder' and trashed = false"),
                URLQueryItem(name: "spaces", value: "drive"),
                URLQueryItem(name: "pageSize", value: "100"),
                URLQueryItem(name: "orderBy", value: "name desc"),
                URLQueryItem(name: "fields", value: "files(id,name,modifiedTime,size)")
            ]
            let files = try await getJSON(filesQuery.url!, token: token)["files"] as? [[String: Any]] ?? []
            for var file in files {
                file["folderName"] = folder["name"] as? String ?? ""
                history.append(file)
            }
        }
        backupHistory = history.sorted {
            (($0["modifiedTime"] as? String) ?? "") > (($1["modifiedTime"] as? String) ?? "")
        }
    }

    func disconnect(store: BudgetStore) {
        let activeEmail = email
        backupHistory = []
        if !activeEmail.isEmpty {
            deleteTokens(for: activeEmail)
            let profiles = loadAccountProfiles().filter { $0.id != activeEmail.lowercased() }
            saveAccountProfiles(profiles)
            if let next = profiles.first {
                UserDefaults.standard.set(next.email, forKey: activeAccountKey)
                email = next.email
                photoURL = next.photoURL.flatMap(URL.init(string:))
                updateAuthMetadata(["mode": "google-drive", "localOnly": false, "email": next.email], in: store)
                store.persist(syncable: false)
                Task { await switchAccount(to: next.email) }
                statusMessage = "Disconnected \(activeEmail). Switched to \(next.email)."
                return
            } else {
                UserDefaults.standard.removeObject(forKey: activeAccountKey)
                UserDefaults.standard.set(false, forKey: explicitConnectionKey)
                isSignedIn = false
                email = ""
                photoURL = nil
            }
        } else {
            isSignedIn = false
            email = ""
            photoURL = nil
        }
        updateAuthMetadata(["mode": "local", "localOnly": true, "disconnectedAt": ISO8601DateFormatter().string(from: Date())], in: store)
        store.persist(syncable: false)
        statusMessage = "Google account disconnected from this iPhone. Local BORA data and Drive files were not deleted."
    }

    private func restoreSavedSession() async {
        signedInAccounts = loadAccountProfiles()
        let selectedEmail = UserDefaults.standard.string(forKey: activeAccountKey)

        // Migrate the previous single-account Keychain item into the new account-keyed store.
        if UserDefaults.standard.bool(forKey: explicitConnectionKey), selectedEmail == nil, let legacyTokens = readTokens(for: nil) {
            do {
                let tokens = try await currentTokens(legacyTokens)
                let user = try await getJSON("https://www.googleapis.com/oauth2/v2/userinfo", token: tokens.accessToken)
                let accountEmail = (user["email"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                if !accountEmail.isEmpty {
                    saveTokens(tokens, for: accountEmail)
                    let profile = GoogleAccountProfile(email: accountEmail, photoURL: user["picture"] as? String)
                    saveAccountProfiles([profile])
                    UserDefaults.standard.set(accountEmail, forKey: activeAccountKey)
                    UserDefaults.standard.set(true, forKey: explicitConnectionKey)
                    await switchAccount(to: accountEmail)
                    return
                }
            } catch {
                // Fall through to a clean signed-out state; legacy credentials remain untouched.
            }
        }

        guard UserDefaults.standard.bool(forKey: explicitConnectionKey),
              let accountEmail = UserDefaults.standard.string(forKey: activeAccountKey),
              readTokens(for: accountEmail) != nil else {
            isSignedIn = false
            email = ""
            photoURL = nil
            statusMessage = "Google Drive is not connected. Sign in when you are ready."
            return
        }
        await switchAccount(to: accountEmail)
        if !isSignedIn {
            statusMessage = "Google session expired. Sign in again to use Drive."
        }
    }

    private func authorizationCallback(for url: URL, expectedState: String) async throws -> URL {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<URL, Error>) in
            let session = ASWebAuthenticationSession(url: url, callbackURLScheme: callbackScheme) { [weak self] callback, error in
                Task { @MainActor [weak self] in
                    self?.authSession = nil
                    if let error { continuation.resume(throwing: error); return }
                    guard let callback else { continuation.resume(throwing: DriveError.missingCallback); return }
                    let query = URLComponents(url: callback, resolvingAgainstBaseURL: false)?.queryItems ?? []
                    let state = query.first(where: { $0.name == "state" })?.value
                    guard state == expectedState else { continuation.resume(throwing: DriveError.stateMismatch); return }
                    if let oauthError = query.first(where: { $0.name == "error" })?.value {
                        continuation.resume(throwing: DriveError.provider(oauthError)); return
                    }
                    continuation.resume(returning: callback)
                }
            }
            session.presentationContextProvider = self
            session.prefersEphemeralWebBrowserSession = false
            authSession = session
            if !session.start() {
                authSession = nil
                continuation.resume(throwing: DriveError.sessionUnavailable)
            }
        }
    }

    private func exchange(code: String, verifier: String) async throws -> [String: Any] {
        var fields = URLComponents()
        fields.queryItems = [
            URLQueryItem(name: "client_id", value: clientID),
            URLQueryItem(name: "code", value: code),
            URLQueryItem(name: "code_verifier", value: verifier),
            URLQueryItem(name: "grant_type", value: "authorization_code"),
            URLQueryItem(name: "redirect_uri", value: callbackScheme + ":/oauth2redirect")
        ]
        var request = URLRequest(url: URL(string: "https://oauth2.googleapis.com/token")!)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.httpBody = fields.percentEncodedQuery?.data(using: .utf8)
        return try await performJSON(request)
    }

    private func makeTokens(from json: [String: Any], previous: GoogleDriveTokens?) throws -> GoogleDriveTokens {
        guard let access = json["access_token"] as? String else { throw DriveError.missingToken }
        return GoogleDriveTokens(
            accessToken: access,
            refreshToken: json["refresh_token"] as? String ?? previous?.refreshToken,
            expiresAt: Date().timeIntervalSince1970 + (json["expires_in"] as? Double ?? 3600)
        )
    }

    private func validTokens() async throws -> GoogleDriveTokens {
        guard let saved = readTokens() else { throw DriveError.notSignedIn }
        let accountEmail = UserDefaults.standard.string(forKey: activeAccountKey)
        return try await currentTokens(saved, for: accountEmail)
    }

    private func currentTokens(_ saved: GoogleDriveTokens, for accountEmail: String? = nil) async throws -> GoogleDriveTokens {
        if saved.expiresAt > Date().timeIntervalSince1970 + 60 { return saved }
        guard let refresh = saved.refreshToken else { throw DriveError.reauthentication }
        var fields = URLComponents()
        fields.queryItems = [
            URLQueryItem(name: "client_id", value: clientID),
            URLQueryItem(name: "refresh_token", value: refresh),
            URLQueryItem(name: "grant_type", value: "refresh_token")
        ]
        var request = URLRequest(url: URL(string: "https://oauth2.googleapis.com/token")!)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.httpBody = fields.percentEncodedQuery?.data(using: .utf8)
        let json = try await performJSON(request)
        var next = try makeTokens(from: json, previous: saved)
        if next.refreshToken == nil { next.refreshToken = refresh }
        if let accountEmail { saveTokens(next, for: accountEmail) }
        return next
    }

    private func ensureBackupFolder(token: String) async throws -> String {
        func findOrCreate(_ name: String, parent: String?) async throws -> String {
            var components = URLComponents(string: "https://www.googleapis.com/drive/v3/files")!
            var query = "name = '\(name)' and mimeType = 'application/vnd.google-apps.folder' and trashed = false"
            if let parent { query += " and '\(parent)' in parents" }
            else { query += " and 'root' in parents" }
            components.queryItems = [
                URLQueryItem(name: "q", value: query),
                URLQueryItem(name: "spaces", value: "drive"),
                URLQueryItem(name: "pageSize", value: "10"),
                URLQueryItem(name: "fields", value: "files(id,name)")
            ]
            let found = try await getJSON(components.url!, token: token)
            if let id = (found["files"] as? [[String: Any]])?.first?["id"] as? String { return id }
            var metadata: [String: Any] = ["name": name, "mimeType": "application/vnd.google-apps.folder"]
            if let parent { metadata["parents"] = [parent] }
            var request = URLRequest(url: URL(string: "https://www.googleapis.com/drive/v3/files")!)
            request.httpMethod = "POST"
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSONSerialization.data(withJSONObject: metadata)
            let created = try await performJSON(request)
            guard let id = created["id"] as? String else { throw DriveError.invalidResponse }
            return id
        }
        let root = try await findOrCreate(rootFolderName, parent: nil)
        return try await findOrCreate(backupsFolderName, parent: root)
    }

    private func findBackup(token: String) async throws -> [String: Any]? {
        let folderID = try await ensureBackupFolder(token: token)
        var components = URLComponents(string: "https://www.googleapis.com/drive/v3/files")!
        components.queryItems = [
            URLQueryItem(name: "q", value: "name = '\(mainDataName)' and '\(folderID)' in parents and trashed = false"),
            URLQueryItem(name: "spaces", value: "drive"),
            URLQueryItem(name: "pageSize", value: "20"),
            URLQueryItem(name: "orderBy", value: "modifiedTime desc"),
            URLQueryItem(name: "fields", value: "files(id,name,modifiedTime,size)")
        ]
        let result = try await getJSON(components.url!, token: token)
        return (result["files"] as? [[String: Any]])?.first
    }

    private func getJSON(_ urlString: String, token: String) async throws -> [String: Any] {
        guard let url = URL(string: urlString) else { throw DriveError.invalidURL }
        return try await getJSON(url, token: token)
    }

    private func getJSON(_ url: URL, token: String) async throws -> [String: Any] {
        var request = URLRequest(url: url)
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        return try await performJSON(request)
    }

    private func performJSON(_ request: URLRequest) async throws -> [String: Any] {
        let data = try await performData(request)
        guard let result = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw DriveError.invalidResponse
        }
        return result
    }

    private func performData(_ request: URLRequest) async throws -> Data {
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw DriveError.invalidResponse }
        guard (200..<300).contains(http.statusCode) else {
            let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
            let message = json?["error_description"] as? String
                ?? (json?["error"] as? [String: Any])?["message"] as? String
                ?? "Google request failed (\(http.statusCode))."
            throw DriveError.http(message)
        }
        return data
    }

    private func readTokens(for accountEmail: String? = nil) -> GoogleDriveTokens? {
        let selectedEmail = accountEmail ?? UserDefaults.standard.string(forKey: activeAccountKey)
        let itemAccount = selectedEmail.map { "oauth-tokens:\($0.lowercased())" } ?? keychainAccount
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: keychainService,
            kSecAttrAccount as String: itemAccount,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var result: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data else { return nil }
        return try? JSONDecoder().decode(GoogleDriveTokens.self, from: data)
    }

    private func saveTokens(_ tokens: GoogleDriveTokens, for accountEmail: String) {
        guard let data = try? JSONEncoder().encode(tokens) else { return }
        let itemAccount = "oauth-tokens:\(accountEmail.lowercased())"
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: keychainService,
            kSecAttrAccount as String: itemAccount
        ]
        SecItemDelete(query as CFDictionary)
        var item = query
        item[kSecValueData as String] = data
        item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        let status = SecItemAdd(item as CFDictionary, nil)
        if status != errSecSuccess {
            statusMessage = "Warning: Google session could not be stored in Keychain (\(status))."
        }
    }

    private func deleteTokens(for accountEmail: String) {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: keychainService,
            kSecAttrAccount as String: "oauth-tokens:\(accountEmail.lowercased())"
        ]
        SecItemDelete(query as CFDictionary)
    }

    private static func randomURLSafeString(byteCount: Int) -> String {
        var bytes = [UInt8](repeating: 0, count: byteCount)
        let result = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        if result != errSecSuccess { return UUID().uuidString.replacingOccurrences(of: "-", with: "") }
        return Data(bytes).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    private enum DriveError: LocalizedError {
        case invalidURL, missingCode, missingCallback, stateMismatch, sessionUnavailable
        case provider(String), missingToken, notSignedIn, reauthentication, backupNotFound
        case unsupportedBackup, invalidResponse, http(String)
        var errorDescription: String? {
            switch self {
            case .invalidURL: "Could not create the Google authorization URL."
            case .missingCode: "Google did not return an authorization code."
            case .missingCallback: "Google sign-in did not return to BORA."
            case .stateMismatch: "Google sign-in state check failed. Please try again."
            case .sessionUnavailable: "The secure browser session could not be started."
            case .provider(let value): value
            case .missingToken: "Google did not return an access token."
            case .notSignedIn: "Sign in with Google first."
            case .reauthentication: "Your Google session expired. Please sign in again."
            case .backupNotFound: "No BORA backup was found in this Google Drive account."
            case .unsupportedBackup: "The selected Drive file is not a supported BORA backup."
            case .invalidResponse: "Google returned an invalid response."
            case .http(let value): value
            }
        }
    }
}

struct OnboardingFlowScreen: View {
    @EnvironmentObject private var store: BudgetStore
    @EnvironmentObject private var drive: GoogleDriveService
    @State private var step = 0
    @State private var name = ""
    @State private var income = ""
    @State private var selected = Set(["Housing", "Food & Groceries", "Transport", "Bills & Utilities", "Personal", "Savings"])
    @State private var budgets: [String: String] = [:]
    @State private var priority = "debt"
    @State private var loaded = false
    @State private var errorMessage = ""
    @State private var categoriesExpanded = false
    @State private var isAddingCategory = false
    @State private var newCategoryName = ""
    @State private var customCategories: [String] = []
    private let suggestedOptions = ["Housing", "Food & Groceries", "Transport", "Bills & Utilities", "Subscriptions", "Health", "Personal", "Education", "Savings", "Debt / EMI"]
    private var options: [String] { suggestedOptions + customCategories }

    var body: some View {
        ZStack {
            AppPalette.background.ignoresSafeArea()
            VStack(spacing: 0) {
                ScrollView(showsIndicators: false) {
                    VStack(spacing: 17) {
                        Image("logo").resizable().scaledToFit().frame(width: 86, height: 86)
                            .clipShape(RoundedRectangle(cornerRadius: 23))
                        Text("BORA").font(.system(size: 12, weight: .heavy, design: .rounded))
                            .tracking(1.6).foregroundStyle(AppPalette.lavender)
                        Text(stepTitle).font(.system(size: 25, weight: .bold, design: .rounded))
                            .foregroundStyle(AppPalette.text).multilineTextAlignment(.center)
                        Text(stepSubtitle).font(.system(size: 12)).foregroundStyle(AppPalette.muted)
                            .multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
                        HStack(spacing: 6) {
                            ForEach(1...4, id: \.self) { index in
                                Capsule().fill(index <= max(1, step) ? AppPalette.purple : AppPalette.card).frame(height: 5)
                            }
                        }
                        Group {
                            switch step {
                            case 0: signInStep
                            case 1: profileStep
                            case 2: incomeStep
                            case 3: categoriesStep
                            default: priorityStep
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        if !errorMessage.isEmpty {
                            Text(errorMessage).font(.system(size: 11)).foregroundStyle(AppPalette.pink)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                    .padding(.horizontal, 22).padding(.top, 34).padding(.bottom, 18)
                    .frame(maxWidth: 520).frame(maxWidth: .infinity)
                }
                onboardingFooter
            }
        }
        .onAppear(perform: loadCurrentData)
        .alert("Create category", isPresented: $isAddingCategory) {
            TextField("Category name", text: $newCategoryName)
            Button("Cancel", role: .cancel) { newCategoryName = "" }
            Button("Add") {
                let value = newCategoryName.trimmingCharacters(in: .whitespacesAndNewlines)
                if !value.isEmpty && !options.contains(where: { $0.caseInsensitiveCompare(value) == .orderedSame }) {
                    customCategories.append(value)
                    selected.insert(value)
                    budgets[value] = ""
                }
                newCategoryName = ""
            }
        } message: {
            Text("Add a category to your BORA setup.")
        }
    }

    private var onboardingFooter: some View {
        VStack(spacing: 12) {
            // The first launch sign-in screen stays clean: no Back or Continue controls.
            if step > 0 {
                HStack(spacing: 14) {
                    Button {
                        step -= 1
                        errorMessage = ""
                    } label: {
                        Image(systemName: "chevron.left")
                            .font(.system(size: 22, weight: .medium))
                            .foregroundStyle(AppPalette.text)
                            .frame(width: 48, height: 54)
                            .contentShape(Rectangle())
                    }
                    Button(action: advance) {
                        HStack(spacing: 12) {
                            Text(step == 4 ? "Finish setup" : "Continue")
                                .font(.system(size: 16, weight: .bold))
                            Image(systemName: "arrow.right").font(.system(size: 22, weight: .medium))
                        }
                        .foregroundStyle(.white)
                        .frame(maxWidth: .infinity).frame(height: 58)
                        .background(LinearGradient(colors: [AppPalette.purple, Color(hex: 0x5424C8)], startPoint: .leading, endPoint: .trailing), in: Capsule())
                        .overlay(Capsule().stroke(Color.white.opacity(0.2), lineWidth: 1))
                        .shadow(color: AppPalette.purple.opacity(0.28), radius: 12, y: 5)
                    }
                    .buttonStyle(.plain)
                }
            }
            Button("Set up later") { skipSetup() }
                .font(.system(size: 13, weight: .medium)).foregroundStyle(AppPalette.muted)
            Text("Your data stays on this iPhone unless you choose to connect.")
                .font(.system(size: 10)).foregroundStyle(AppPalette.muted)
                .multilineTextAlignment(.center)
        }
        .padding(.horizontal, 22).padding(.top, 10).padding(.bottom, 12)
        .frame(maxWidth: 520).frame(maxWidth: .infinity)
        .background(AppPalette.background)
    }
    private var stepTitle: String {
        ["Sign in & Sync", "Welcome", "Monthly income", "Choose your categories", "Set your priority"][min(step, 4)]
    }
    private var stepSubtitle: String {
        switch step {
        case 0: "Sign in with Google to connect your BORA account and Google Drive."
        case 1: "Create your local BORA profile."
        case 2: "Set your regular monthly take-home income."
        case 3: "Choose your categories and monthly budgets."
        default: "Choose what BORA should prioritize."
        }
    }

    private var signInStep: some View {
        VStack(spacing: 15) {
            GoogleDriveSyncIllustration()
                .padding(.horizontal, 4)
            HStack(spacing: 0) {
                benefitTile("icloud.and.arrow.up", "Backup", " & Sync")
                Rectangle().fill(AppPalette.stroke).frame(width: 1, height: 34)
                benefitTile("iphone.and.ipad", "Use on", "Multiple Devices")
                Rectangle().fill(AppPalette.stroke).frame(width: 1, height: 34)
                benefitTile("checkmark.shield.fill", "Keep Your", "Data Safe")
            }
            .padding(.vertical, 12)
            .background(AppPalette.card.opacity(0.9), in: RoundedRectangle(cornerRadius: 17))
            .overlay(RoundedRectangle(cornerRadius: 17).stroke(AppPalette.stroke, lineWidth: 1))

            Button {
                Task {
                    errorMessage = ""
                    await drive.signIn()
                    if !drive.isSignedIn { errorMessage = drive.statusMessage }
                }
            } label: {
                HStack(spacing: 11) {
                    Text("G").font(.system(size: 24, weight: .bold, design: .rounded))
                        .foregroundStyle(Color(hex: 0x4285F4))
                    Text(drive.isBusy ? "Connecting…" : "Sign in with Google")
                        .font(.system(size: 15, weight: .bold)).foregroundStyle(Color(hex: 0x17131F))
                }
                .frame(maxWidth: .infinity).frame(height: 54)
                .background(.white, in: Capsule())
                .shadow(color: .white.opacity(0.12), radius: 10, y: 3)
            }
            .disabled(drive.isBusy)
            .opacity(drive.isBusy ? 0.7 : 1)

            Button {
                step = 1
                errorMessage = ""
            } label: {
                HStack(spacing: 10) {
                    Image(systemName: "wifi.slash").font(.system(size: 16, weight: .semibold))
                    Text("Continue locally").font(.system(size: 15, weight: .semibold))
                }
                .foregroundStyle(AppPalette.lavender)
                .frame(maxWidth: .infinity).frame(height: 52)
                .background(AppPalette.purple.opacity(0.1), in: Capsule())
                .overlay(Capsule().stroke(AppPalette.purple, lineWidth: 1.3))
            }
            .buttonStyle(.plain)

            if drive.isSignedIn {
                HStack(spacing: 11) {
                    Image(systemName: "checkmark.circle.fill").font(.system(size: 23)).foregroundStyle(AppPalette.green)
                    VStack(alignment: .leading, spacing: 3) {
                        Text("Connected as").font(.system(size: 11)).foregroundStyle(AppPalette.muted)
                        Text(drive.email).font(.system(size: 13, weight: .bold)).foregroundStyle(AppPalette.green)
                            .lineLimit(1).minimumScaleFactor(0.75)
                    }
                    Spacer(minLength: 0)
                    Image(systemName: "externaldrive.fill.badge.checkmark").font(.system(size: 21)).foregroundStyle(AppPalette.lavender)
                }
                .padding(13)
                .background(Color(hex: 0x0B332D).opacity(0.75), in: RoundedRectangle(cornerRadius: 15))
                .overlay(RoundedRectangle(cornerRadius: 15).stroke(AppPalette.green.opacity(0.65), lineWidth: 1))
            } else {
                Text("Google Drive is not connected. You can sign in later from Settings.")
                    .font(.system(size: 10)).foregroundStyle(AppPalette.muted)
                    .multilineTextAlignment(.center)
            }
        }
    }

    private func benefitTile(_ symbol: String, _ first: String, _ second: String) -> some View {
        VStack(spacing: 6) {
            Image(systemName: symbol).font(.system(size: 17, weight: .semibold)).foregroundStyle(AppPalette.lavender)
            VStack(spacing: 1) {
                Text(first).font(.system(size: 9, weight: .medium))
                Text(second).font(.system(size: 9, weight: .medium))
            }.foregroundStyle(AppPalette.text).multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
    }

    private var profileStep: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("What should we call you?").font(.system(size: 12, weight: .semibold))
            TextField("Your name", text: $name).textContentType(.name)
                .padding(13).background(AppPalette.card, in: RoundedRectangle(cornerRadius: 12))
        }
        .padding(15).nativeCard()
    }

    private var incomeStep: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Monthly income (₹)").font(.system(size: 12, weight: .semibold))
            TextField("Enter amount", text: $income).keyboardType(.decimalPad)
                .padding(13).background(AppPalette.card, in: RoundedRectangle(cornerRadius: 12))
        }
        .padding(15).nativeCard()
    }

    private var categoriesStep: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(spacing: 14) {
                Button { withAnimation(.easeInOut(duration: 0.2)) { categoriesExpanded.toggle() } } label: {
                    HStack(spacing: 13) {
                        Image(systemName: "square.stack.3d.up")
                            .font(.system(size: 22, weight: .semibold)).foregroundStyle(AppPalette.lavender)
                        Text("Suggested Categories").font(.system(size: 16, weight: .semibold)).foregroundStyle(AppPalette.text)
                        Spacer()
                        Image(systemName: categoriesExpanded ? "chevron.up" : "chevron.down")
                            .font(.system(size: 17, weight: .semibold)).foregroundStyle(AppPalette.text)
                    }
                    .padding(.horizontal, 16).frame(height: 58)
                    .background(Color.white.opacity(0.09), in: RoundedRectangle(cornerRadius: 17))
                    .overlay(RoundedRectangle(cornerRadius: 17).stroke(Color.white.opacity(0.08), lineWidth: 1))
                }
                .buttonStyle(.plain)

                if categoriesExpanded {
                    VStack(spacing: 8) {
                        ForEach(suggestedOptions, id: \.self) { item in
                            Toggle(item, isOn: Binding(
                                get: { selected.contains(item) },
                                set: { isOn in
                                    if isOn { selected.insert(item) } else { selected.remove(item) }
                                }
                            ))
                            .tint(AppPalette.purple)
                            .font(.system(size: 13, weight: .medium))
                        }
                    }
                    .padding(12)
                    .background(AppPalette.card.opacity(0.8), in: RoundedRectangle(cornerRadius: 13))
                }

                Button { isAddingCategory = true } label: {
                    HStack(spacing: 14) {
                        Image(systemName: "plus").font(.system(size: 27, weight: .medium))
                        Text("Create Category").font(.system(size: 17, weight: .semibold))
                        Spacer()
                    }
                    .foregroundStyle(AppPalette.lavender)
                    .padding(.horizontal, 18).frame(height: 62)
                    .background(Color.clear, in: RoundedRectangle(cornerRadius: 18))
                    .overlay(RoundedRectangle(cornerRadius: 18).stroke(AppPalette.purple, lineWidth: 1.5))
                }
                .buttonStyle(.plain)

                Rectangle().fill(AppPalette.stroke.opacity(0.8)).frame(height: 1).padding(.vertical, 4)

                if selected.isEmpty {
                    Text("Choose suggested categories or create your own.")
                        .font(.system(size: 12)).foregroundStyle(AppPalette.muted)
                        .frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 8)
                } else {
                    ForEach(options.filter { selected.contains($0) }, id: \.self) { item in
                        HStack(spacing: 12) {
                            Text(item).font(.system(size: 14, weight: .medium)).foregroundStyle(AppPalette.text)
                            Spacer()
                            TextField("0", text: Binding(
                                get: { budgets[item] ?? "" },
                                set: { budgets[item] = $0 }
                            ))
                            .keyboardType(.decimalPad)
                            .multilineTextAlignment(.trailing)
                            .font(.system(size: 15, weight: .medium))
                            .foregroundStyle(AppPalette.text)
                            .frame(width: 105)
                        }
                        .padding(.vertical, 5)
                    }
                }
            }
            .padding(16)
            .background(
                LinearGradient(colors: [AppPalette.card.opacity(0.96), AppPalette.background.opacity(0.9)], startPoint: .topLeading, endPoint: .bottomTrailing),
                in: RoundedRectangle(cornerRadius: 25, style: .continuous)
            )
            .overlay(RoundedRectangle(cornerRadius: 25, style: .continuous).stroke(AppPalette.stroke, lineWidth: 1))
        }
    }
    private var priorityStep: some View {
        VStack(spacing: 8) {
            ForEach([("debt", "Debt first"), ("balance", "Balanced budget"), ("savings", "Build savings"), ("goals", "Reach a goal")], id: \.0) { item in
                Button { priority = item.0 } label: {
                    HStack {
                        Text(item.1).font(.system(size: 13, weight: .semibold))
                        Spacer()
                        Image(systemName: priority == item.0 ? "largecircle.fill.circle" : "circle")
                    }
                    .foregroundStyle(priority == item.0 ? AppPalette.lavender : AppPalette.text)
                    .padding(13).background(AppPalette.card, in: RoundedRectangle(cornerRadius: 12))
                }
                .buttonStyle(.plain)
            }
        }
    }

    private func loadCurrentData() {
        guard !loaded else { return }
        loaded = true
        let profile = store.db["profile"] as? [String: Any] ?? [:]
        name = profile["name"] as? String ?? ""
        income = number(store.db["income"]) > 0 ? String(number(store.db["income"])) : ""
        if !store.categories.isEmpty {
            selected = Set(store.categories.compactMap { $0["name"] as? String })
            for row in store.categories {
                if let title = row["name"] as? String { budgets[title] = String(number(row["budget"])) }
            }
        }
    }

    private func advance() {
        errorMessage = ""
        if step == 1 && name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            errorMessage = "Enter your name to continue."
            return
        }
        if step == 2 {
            let parsedIncome = Double(income)
            if parsedIncome == nil || !(parsedIncome?.isFinite ?? false) || (parsedIncome ?? -1) < 0 {
                errorMessage = "Enter a valid monthly income."
                return
            }
        }
        if step < 4 { step += 1; return }
        finishSetup()
    }

    private func finishSetup() {
        let iconMap = [
            "Housing": "🏠", "Food & Groceries": "🛒", "Transport": "🚗",
            "Bills & Utilities": "💡", "Subscriptions": "🎧", "Health": "🩺",
            "Personal": "👤", "Education": "📚", "Savings": "💰", "Debt / EMI": "💳"
        ]
        var rows = store.categories
        for item in options where selected.contains(item) {
            let parsedBudget = Double(budgets[item] ?? "")
            let safeBudget = (parsedBudget?.isFinite == true && (parsedBudget ?? -1) >= 0) ? parsedBudget! : 0
            if let index = rows.firstIndex(where: { ($0["name"] as? String) == item }) {
                if let parsedBudget, parsedBudget.isFinite, parsedBudget >= 0 { rows[index]["budget"] = parsedBudget }
            } else {
                rows.append([
                    "id": UUID().uuidString, "name": item,
                    "kind": item == "Savings" ? "saving" : "expense",
                    "budget": safeBudget,
                    "icon": iconMap[item] ?? "•",
                    "group": item == "Savings" ? "saving" : (item == "Debt / EMI" ? "fixed" : "living"),
                    "fixedEnabled": item == "Debt / EMI", "dueDay": 1,
                    "budgetFrequency": "monthly", "createdMonth": store.monthKey, "carryForward": false
                ])
            }
        }
        store.db["profile"] = ["name": name.trimmingCharacters(in: .whitespacesAndNewlines), "onboardingCompleted": true]
        let parsedIncome = Double(income)
        store.db["income"] = (parsedIncome?.isFinite == true && (parsedIncome ?? -1) >= 0) ? parsedIncome! : number(store.db["income"])
        store.db["categories"] = rows
        store.db["onboarding"] = [
            "completed": true, "iosSetupFlowVersion": 2, "priority": priority,
            "completedAt": ISO8601DateFormatter().string(from: Date())
        ]
        var settings = store.db["settings"] as? [String: Any] ?? [:]
        settings["priority"] = priority
        store.db["settings"] = settings
        store.persist()
    }

    private func skipSetup() {
        store.db["onboarding"] = ["completed": true, "iosSetupFlowVersion": 2, "skipped": true]
        var profile = store.db["profile"] as? [String: Any] ?? [:]
        profile["onboardingCompleted"] = true
        store.db["profile"] = profile
        store.persist()
    }
}

struct SettingsScreen: View {
    @EnvironmentObject private var store: BudgetStore
    @EnvironmentObject private var drive: GoogleDriveService

    private var profileName: String {
        let profile = store.db["profile"] as? [String: Any] ?? [:]
        let value = (profile["name"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        return value.isEmpty ? "BORA User" : value
    }

    var body: some View {
        ScrollView(showsIndicators: false) {
            VStack(alignment: .leading, spacing: 17) {
                Text("Manage your app, data and experience")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(AppPalette.muted)
                    .frame(maxWidth: .infinity)
                    .padding(.top, 4)

                NavigationLink {
                    ProfileSettingsScreen()
                        .navigationTitle("Profile & Account")
                        .navigationBarTitleDisplayMode(.inline)
                } label: {
                    HStack(spacing: 13) {
                        ZStack {
                            LinearGradient(colors: [Color(hex: 0xA878F5), Color(hex: 0x4E247D), Color(hex: 0x221536)],
                                           startPoint: .topLeading, endPoint: .bottomTrailing)
                            Circle().fill(Color.white.opacity(0.2)).frame(width: 22, height: 22).offset(x: 21, y: -20)
                            Ellipse().fill(Color(hex: 0x40236D)).frame(width: 75, height: 42).offset(x: -10, y: 38)
                            Ellipse().fill(Color(hex: 0x7040A0)).frame(width: 65, height: 33).offset(x: 22, y: 42)
                            Text(String(profileName.prefix(1)).uppercased())
                                .font(.system(size: 30, weight: .bold, design: .rounded))
                                .foregroundStyle(.white.opacity(0.9))
                        }
                        .frame(width: 76, height: 76)
                        .clipShape(RoundedRectangle(cornerRadius: 17, style: .continuous))
                        VStack(alignment: .leading, spacing: 4) {
                            Text(profileName).font(.system(size: 16, weight: .bold)).foregroundStyle(AppPalette.text)
                            Text("BORA User").font(.system(size: 12)).foregroundStyle(AppPalette.muted)
                        }
                        Spacer()
                        Image(systemName: "chevron.right").font(.system(size: 12, weight: .bold)).foregroundStyle(AppPalette.lavender)
                    }
                    .padding(13)
                    .nativeCard()
                }
                .buttonStyle(.plain)

                settingsGroup("APP EXPERIENCE") {
                    settingsLink("Appearance & Themes", "paintpalette.fill", "Theme, colour palette, and visual style") {
                        DestinationDetailScreen(destination: .appearance)
                    }
                    settingsDivider
                    settingsLink("Notifications & Alerts", "bell", "Transaction, budget, and reminder alerts") {
                        NotificationSettingsScreen()
                    }
                }

                settingsGroup("BORA SETTINGS") {
                    settingsLink("Bora Settings", "waveform", "Voice, language, speaking style, and Hey Bora activation") {
                        BoraVoiceSettingsScreen()
                    }
                }

                settingsGroup("FINANCE TOOLS") {
                    settingsLink("EMI Tracker", "calendar", "Track and manage your EMIs") {
                        DestinationDetailScreen(destination: .emi)
                    }
                    settingsDivider
                    settingsLink("Savings Goals", "target", "Set and track your savings targets") {
                        DestinationDetailScreen(destination: .goals)
                    }
                    settingsDivider
                    settingsLink("Recurring Payments", "arrow.clockwise", "Manage subscriptions and regular bills") {
                        DestinationDetailScreen(destination: .recurring)
                    }
                }

                settingsGroup("DATA & SYNC") {
                    settingsLink("Backup & Restore", "icloud.and.arrow.up", "Create, restore, or download a backup") {
                        BackupSettingsScreen()
                    }
                    settingsDivider
                    settingsLink("Sync with Google Drive", "externaldrive.fill", "Keep your data safe and in sync across devices") {
                        GoogleDriveSettingsScreen()
                    }
                    settingsDivider
                    settingsLink("Manage Data", "cylinder.split.1x2", "Export, import, or clear app data") {
                        ManageDataSettingsScreen()
                    }
                }

                settingsGroup("SECURITY & PRIVACY") {
                    settingsLink("App Lock", "lock.fill", "Use PIN, pattern or biometrics to secure the app") {
                        AppLockSettingsScreen()
                    }
                }

                settingsGroup("ABOUT") {
                    settingsLink("About BORA", "info.circle", "App version, credits and support") {
                        AboutBudgetOSScreen()
                    }
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 9)
            .padding(.bottom, 25)
        }
        .background(AppPalette.background)
        .navigationTitle("Settings")
        .navigationBarTitleDisplayMode(.inline)
    }

    private var settingsDivider: some View {
        Divider().overlay(AppPalette.stroke).padding(.leading, 47)
    }

    private func settingsGroup<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            Text(title)
                .font(.system(size: 10, weight: .semibold))
                .tracking(0.65)
                .foregroundStyle(AppPalette.muted)
                .padding(.leading, 5)
            VStack(spacing: 0, content: content)
                .padding(.horizontal, 12)
                .nativeCard()
        }
    }

    private func settingsLink<Destination: View>(
        _ title: String,
        _ symbol: String,
        _ subtitle: String,
        @ViewBuilder destination: () -> Destination
    ) -> some View {
        NavigationLink {
            destination()
                .navigationTitle(title)
                .navigationBarTitleDisplayMode(.inline)
        } label: {
            HStack(spacing: 12) {
                Image(systemName: symbol)
                    .font(.system(size: 21, weight: .medium))
                    .foregroundStyle(AppPalette.lavender)
                    .frame(width: 34, height: 38)
                VStack(alignment: .leading, spacing: 3) {
                    Text(title).font(.system(size: 13, weight: .semibold)).foregroundStyle(AppPalette.text)
                    Text(subtitle).font(.system(size: 10, weight: .medium)).foregroundStyle(AppPalette.muted)
                        .lineLimit(1).minimumScaleFactor(0.8)
                }
                Spacer(minLength: 4)
                Image(systemName: "chevron.right").font(.system(size: 11, weight: .bold)).foregroundStyle(AppPalette.lavender)
            }
            .padding(.vertical, 10)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

struct SettingsToggleRow: View {
    let title: String
    let subtitle: String
    let symbol: String
    @Binding var isOn: Bool
    var body: some View {
        HStack(spacing: 11) {
            Image(systemName: symbol)
                .font(.system(size: 17, weight: .medium))
                .foregroundStyle(AppPalette.lavender)
                .frame(width: 28)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.system(size: 12, weight: .semibold)).foregroundStyle(AppPalette.text)
                Text(subtitle).font(.system(size: 10)).foregroundStyle(AppPalette.muted)
            }
            Spacer(minLength: 3)
            Toggle(title, isOn: $isOn).labelsHidden().tint(AppPalette.purple)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 11)
    }
}

struct SettingsActionRow: View {
    let title: String
    let subtitle: String
    let symbol: String
    var tint: Color = AppPalette.lavender
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            HStack(spacing: 11) {
                Image(systemName: symbol).font(.system(size: 17, weight: .medium)).foregroundStyle(tint).frame(width: 28)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.system(size: 12, weight: .semibold)).foregroundStyle(tint)
                    Text(subtitle).font(.system(size: 10)).foregroundStyle(AppPalette.muted)
                }
                Spacer()
                Image(systemName: "chevron.right").font(.system(size: 10, weight: .bold)).foregroundStyle(AppPalette.muted)
            }
            .padding(.horizontal, 12).padding(.vertical, 12)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

struct SettingsSectionCard<Content: View>: View {
    let title: String
    let content: Content
    init(_ title: String, @ViewBuilder content: () -> Content) {
        self.title = title
        self.content = content()
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            Text(title.uppercased()).font(.system(size: 10, weight: .semibold)).tracking(0.65)
                .foregroundStyle(AppPalette.muted).padding(.leading, 5)
            VStack(spacing: 0) { content }.nativeCard()
        }
    }
}

private struct QuickAddLiquidConnector: View {
    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30.0, paused: false)) { timeline in
            Canvas { context, size in
                let time = timeline.date.timeIntervalSinceReferenceDate
                var strand = Path()
                strand.move(to: CGPoint(x: size.width * 0.96, y: size.height * 1.02))
                strand.addCurve(
                    to: CGPoint(x: size.width * 0.83, y: size.height * 0.58),
                    control1: CGPoint(x: size.width * (0.91 + sin(time * 1.4) * 0.035),
                                      y: size.height * 0.88),
                    control2: CGPoint(x: size.width * (0.78 + cos(time * 1.1) * 0.045),
                                      y: size.height * 0.76)
                )
                context.drawLayer { layer in
                    layer.addFilter(.blur(radius: 13))
                    layer.stroke(strand, with: .color(AppPalette.purple.opacity(0.48)),
                                 style: StrokeStyle(lineWidth: 31, lineCap: .round))
                }
                context.stroke(strand, with: .color(AppPalette.lavender.opacity(0.22)),
                               style: StrokeStyle(lineWidth: 3, lineCap: .round))
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

private struct QuickAddLiquidMetaballs: View {
    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30.0, paused: false)) { timeline in
            Canvas { context, size in
                let time = timeline.date.timeIntervalSinceReferenceDate
                context.drawLayer { layer in
                    layer.addFilter(.blur(radius: 19))
                    layer.addFilter(.alphaThreshold(min: 0.43, color: AppPalette.lavender))
                    for index in 0..<4 {
                        let phase = time * (0.72 + Double(index) * 0.09) + Double(index) * 1.55
                        let x = size.width * (0.18 + Double(index) * 0.22) + sin(phase) * 24
                        let y = size.height * (0.48 + cos(phase * 0.82) * 0.22)
                        let diameter = CGFloat(48 + (index % 2) * 17)
                        let blob = CGRect(x: x - diameter / 2, y: y - diameter / 2,
                                          width: diameter, height: diameter)
                        layer.fill(Path(ellipseIn: blob), with: .color(.white))
                    }
                }
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

struct QuickAddMenuScreen: View {
    @Environment(\.dismiss) private var dismiss
    let quickAddNamespace: Namespace.ID
    let onSelect: (NativeSheet) -> Void

    var body: some View {
        VStack(spacing: 17) {
            Capsule().fill(AppPalette.muted.opacity(0.55)).frame(width: 42, height: 5).padding(.top, 10)
            VStack(alignment: .leading, spacing: 5) {
                Text("Add New").font(.system(size: 23, weight: .bold, design: .rounded)).foregroundStyle(AppPalette.text)
                Text("Quickly add and manage your finances")
                    .font(.system(size: 13, weight: .medium)).foregroundStyle(AppPalette.muted)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            LazyVGrid(columns: [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)], spacing: 10) {
                quickCard(title: "Income", subtitle: "Add money received", symbol: "arrow.down.to.line", tint: AppPalette.green, large: true) {
                    onSelect(.income)
                }
                quickCard(title: "Expense", subtitle: "Add money spent", symbol: "arrow.up.right", tint: AppPalette.pink, large: true) {
                    onSelect(.expense)
                }
            }
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 3), spacing: 9) {
                quickCard(title: "Category", subtitle: "Add or edit", symbol: "square.stack.3d.up.fill", tint: AppPalette.lavender, large: false) {
                    onSelect(.category)
                }
                quickCard(title: "Commitment", subtitle: "Add recurring", symbol: "calendar", tint: Color(hex: 0x48C7F2), large: false) {
                    onSelect(.bill)
                }
                quickCard(title: "Asset / Loan", subtitle: "Add or update", symbol: "wallet.pass", tint: AppPalette.purple, large: false) {
                    onSelect(.destination(.accountsHoldings))
                }
            }
            Button { dismiss() } label: {
                Label("Close", systemImage: "xmark")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(AppPalette.text)
                    .frame(maxWidth: .infinity).frame(height: 48)
                    .background(AppPalette.card.opacity(0.8), in: Capsule())
                    .overlay(Capsule().stroke(AppPalette.stroke, lineWidth: 1))
                    .glassEffect(.regular.tint(AppPalette.purple.opacity(0.1)).interactive(), in: Capsule())
            }.buttonStyle(.plain)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 18).padding(.bottom, 12)
        .background {
            ZStack {
                AppPalette.background
                QuickAddLiquidConnector()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .opacity(0.82)
                RoundedRectangle(cornerRadius: 30, style: .continuous)
                    .fill(.ultraThinMaterial)
                    .matchedGeometryEffect(id: "bora.quick.add.liquid.surface", in: quickAddNamespace)
                QuickAddLiquidMetaballs()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .opacity(0.62)
                RadialGradient(colors: [AppPalette.purple.opacity(0.26), .clear], center: .topLeading, startRadius: 10, endRadius: 430)
                RadialGradient(colors: [Color(hex: 0x123D86).opacity(0.18), .clear], center: .topTrailing, startRadius: 0, endRadius: 360)
                RadialGradient(colors: [Color(hex: 0xA62DCC).opacity(0.16), .clear], center: .bottomLeading, startRadius: 0, endRadius: 390)
            }.ignoresSafeArea()
        }
        .overlay {
            RoundedRectangle(cornerRadius: 30, style: .continuous)
                .stroke(AngularGradient(colors: [AppPalette.purple.opacity(0.8), Color(hex: 0x2869D8).opacity(0.65),
                                                  Color(hex: 0xD34BC4).opacity(0.8), AppPalette.purple.opacity(0.8)],
                                         center: .center), lineWidth: 1)
                .allowsHitTesting(false)
        }
    }

    private func quickCard(title: String, subtitle: String, symbol: String, tint: Color, large: Bool, action: @escaping () -> Void) -> some View {
        Button {
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            action()
        } label: {
            VStack(spacing: large ? 6 : 7) {
                Image(systemName: symbol)
                    .font(.system(size: large ? 28 : 22, weight: .semibold))
                    .foregroundStyle(tint)
                    .frame(width: large ? 48 : 40, height: large ? 48 : 40)
                    .background(tint.opacity(0.18), in: RoundedRectangle(cornerRadius: 15))
                Text(title).font(.system(size: large ? 17 : 13, weight: .bold)).foregroundStyle(AppPalette.text)
                Text(subtitle).font(.system(size: large ? 11 : 9, weight: .medium)).foregroundStyle(AppPalette.muted)
                    .multilineTextAlignment(.center).lineLimit(2)
            }
            .frame(maxWidth: .infinity, minHeight: large ? 126 : 112)
            .padding(9)
            .background(AppPalette.card.opacity(0.76), in: RoundedRectangle(cornerRadius: 24, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 24, style: .continuous).stroke(AppPalette.stroke, lineWidth: 1))
            .glassEffect(.regular.tint(tint.opacity(0.12)), in: RoundedRectangle(cornerRadius: 24, style: .continuous))
        }.buttonStyle(.plain)
    }
}



private struct QuickAddIconRail: View {
    let selectedIndex: Int
    let showSelectedName: Bool
    private let items: [(String, String, Color)] = [
        ("Income", "arrow.down.to.line", AppPalette.green),
        ("Expense", "arrow.up.to.line", AppPalette.pink),
        ("Category", "square.grid.2x2", AppPalette.lavender),
        ("Commitment", "calendar", Color(hex: 0x48C7F2)),
        ("Asset & Loans", "square.stack.3d.up.fill", AppPalette.purple)
    ]

    var body: some View {
        GlassEffectContainer(spacing: 10) {
            VStack(alignment: .trailing, spacing: 7) {
                ForEach(items.indices, id: \.self) { index in
                    HStack(spacing: 9) {
                        Spacer(minLength: 0)
                        if index == selectedIndex && showSelectedName {
                            Text(items[index].0)
                                .font(.system(size: 12, weight: .semibold, design: .rounded))
                                .foregroundStyle(AppPalette.text)
                                .padding(.horizontal, 11)
                                .padding(.vertical, 8)
                                .background(.ultraThinMaterial, in: Capsule())
                                .glassEffect(.regular.tint(items[index].2.opacity(0.12)), in: Capsule())
                                .transition(.move(edge: .leading).combined(with: .opacity))
                        }
                        Image(systemName: items[index].1)
                            .font(.system(size: 18, weight: .semibold))
                            .foregroundStyle(items[index].2)
                            .frame(width: 46, height: 46)
                            .background(.ultraThinMaterial, in: Circle())
                            .glassEffect(
                                .regular.tint(items[index].2.opacity(index == selectedIndex ? 0.24 : 0.10)).interactive(),
                                in: Circle()
                            )
                            .scaleEffect(index == selectedIndex ? 1.12 : 1)
                    }
                    .frame(maxWidth: .infinity, alignment: .trailing)
                    .animation(.spring(response: 0.32, dampingFraction: 0.82), value: selectedIndex)
                    .animation(.spring(response: 0.36, dampingFraction: 0.84), value: showSelectedName)
                }
            }
        }
        .accessibilityHidden(true)
    }
}

struct QuickAddFloatingMenu: View {
    let onSelect: (NativeSheet) -> Void
    @State private var selectedIndex: Int? = nil

    private let items: [(String, String, Color, NativeSheet)] = [
        ("Income", "arrow.down.to.line", AppPalette.green, .income),
        ("Expense", "arrow.up.to.line", AppPalette.pink, .expense),
        ("Category", "square.grid.2x2", AppPalette.lavender, .category),
        ("Commitment", "calendar", Color(hex: 0x48C7F2), .bill),
        ("Asset & Loans", "square.stack.3d.up.fill", AppPalette.purple, .destination(.accountsHoldings))
    ]

    var body: some View {
        GlassEffectContainer(spacing: 10) {
            VStack(alignment: .trailing, spacing: 7) {
                ForEach(items.indices, id: \.self) { index in
                    let item = items[index]
                    Button {
                        selectedIndex = index
                        UIImpactFeedbackGenerator(style: .light).impactOccurred()
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.14) {
                            onSelect(item.3)
                        }
                    } label: {
                        HStack(spacing: 9) {
                            Spacer(minLength: 0)
                            if selectedIndex == index {
                                Text(item.0)
                                    .font(.system(size: 12, weight: .semibold, design: .rounded))
                                    .foregroundStyle(AppPalette.text)
                                    .padding(.horizontal, 11)
                                    .padding(.vertical, 8)
                                    .background(.ultraThinMaterial, in: Capsule())
                                    .glassEffect(.regular.tint(item.2.opacity(0.12)), in: Capsule())
                                    .transition(.move(edge: .trailing).combined(with: .opacity))
                            }
                            Image(systemName: item.1)
                                .font(.system(size: 18, weight: .semibold))
                                .foregroundStyle(item.2)
                                .frame(width: 46, height: 46)
                                .background(.ultraThinMaterial, in: Circle())
                                .glassEffect(.regular.tint(item.2.opacity(selectedIndex == index ? 0.24 : 0.10)).interactive(), in: Circle())
                                .scaleEffect(selectedIndex == index ? 1.12 : 1)
                        }
                        .frame(maxWidth: .infinity, alignment: .trailing)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .animation(.spring(response: 0.24, dampingFraction: 0.78), value: selectedIndex)
                }
            }
        }
    }
}

struct ProfileSettingsScreen: View {
    @EnvironmentObject private var store: BudgetStore
    @State private var name = ""
    @State private var income = ""
    @State private var saved = false

    var body: some View {
        ScrollView(showsIndicators: false) {
            VStack(alignment: .leading, spacing: 15) {
                HStack(spacing: 12) {
                    ZStack {
                        LinearGradient(colors: [Color(hex: 0xA878F5), Color(hex: 0x4E247D)], startPoint: .topLeading, endPoint: .bottomTrailing)
                        Image(systemName: "person.fill").font(.system(size: 29)).foregroundStyle(.white)
                    }
                    .frame(width: 64, height: 64)
                    .clipShape(RoundedRectangle(cornerRadius: 16))
                    VStack(alignment: .leading, spacing: 3) {
                        Text(name.isEmpty ? "Your profile" : name).font(.system(size: 16, weight: .bold))
                        Text("BORA User").font(.system(size: 11)).foregroundStyle(AppPalette.muted)
                    }
                }
                .padding(14).nativeCard()

                SettingsSectionCard("Profile details") {
                    VStack(alignment: .leading, spacing: 7) {
                        Text("Name").font(.system(size: 11, weight: .semibold)).foregroundStyle(AppPalette.muted)
                        TextField("Your name", text: $name).font(.system(size: 14)).padding(12)
                            .background(AppPalette.background, in: RoundedRectangle(cornerRadius: 12))
                    }
                    .padding(14)
                }

                Button {
                    var profile = store.db["profile"] as? [String: Any] ?? [:]
                    profile["name"] = name.trimmingCharacters(in: .whitespacesAndNewlines)
                    store.db["profile"] = profile
                    store.persist()
                    UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                    saved = true
                } label: {
                    Text("Save changes")
                        .font(.system(size: 14, weight: .bold))
                        .foregroundStyle(.white)
                        .frame(maxWidth: .infinity).padding(.vertical, 14)
                        .background(LinearGradient(colors: [AppPalette.purple, Color(hex: 0x5424C8)], startPoint: .leading, endPoint: .trailing), in: Capsule())
                }
                .buttonStyle(.plain)
            }
            .padding(16)
        }
        .background(AppPalette.background)
        .onAppear {
            name = (store.db["profile"] as? [String: Any])?["name"] as? String ?? ""
            income = String(number(store.db["income"]))
        }
        .alert("Profile saved", isPresented: $saved) { Button("OK", role: .cancel) {} }
    }
}

struct NotificationSettingsScreen: View {
    @EnvironmentObject private var store: BudgetStore
    @State private var enabled = true
    @State private var transactionAlerts = true
    @State private var budgetAlerts = true
    @State private var billEMIReminders = true
    @State private var savingsGoalUpdates = true
    @State private var bankSMSImportEnabled = false
    @State private var bankSMSAutoAdd = false
    @State private var reminderTime = Calendar.current.date(from: DateComponents(hour: 9, minute: 0)) ?? Date()
    @State private var alertSound = "Default"

    var body: some View {
        ScrollView(showsIndicators: false) {
            VStack(alignment: .leading, spacing: 15) {
                SettingsSectionCard("Notifications") {
                    SettingsToggleRow(title: "Enable Notifications", subtitle: "Allow BORA to send alerts on this iPhone", symbol: "bell", isOn: $enabled)
                        .onChange(of: enabled) { _, value in
                            Task { @MainActor in
                                if value {
                                    let granted = await BoraNotificationCenter.shared.requestAuthorization()
                                    guard granted else {
                                        enabled = false
                                        store.setSetting("notificationsEnabled", value: false)
                                        return
                                    }
                                }
                                store.setSetting("notificationsEnabled", value: value)
                                let settings = store.db["settings"] as? [String: Any] ?? [:]
                                BoraNotificationCenter.shared.refreshDailyReminder(settings: settings)
                            }
                        }
                }

                SettingsSectionCard("Alerts") {
                    SettingsToggleRow(title: "Transaction Alerts", subtitle: "Get notified for new transactions", symbol: "arrow.left.arrow.right", isOn: $transactionAlerts)
                        .onChange(of: transactionAlerts) { _, value in
                            store.setSetting("transactionAlerts", value: value)
                            let settings = store.db["settings"] as? [String: Any] ?? [:]
                            BoraNotificationCenter.shared.refreshDailyReminder(settings: settings)
                        }
                    Divider().overlay(AppPalette.stroke).padding(.leading, 50)
                    SettingsToggleRow(title: "Budget Alerts", subtitle: "Alerts when you reach budget limits", symbol: "calendar", isOn: $budgetAlerts)
                        .onChange(of: budgetAlerts) { _, value in
                            store.setSetting("budgetAlerts", value: value)
                            let settings = store.db["settings"] as? [String: Any] ?? [:]
                            BoraNotificationCenter.shared.refreshDailyReminder(settings: settings)
                        }
                    Divider().overlay(AppPalette.stroke).padding(.leading, 50)
                    SettingsToggleRow(title: "Bill & EMI Reminders", subtitle: "Remind about upcoming bill payments", symbol: "doc.text", isOn: $billEMIReminders)
                        .onChange(of: billEMIReminders) { _, value in
                            store.setSetting("billEMIReminders", value: value)
                            let settings = store.db["settings"] as? [String: Any] ?? [:]
                            BoraNotificationCenter.shared.refreshDailyReminder(settings: settings)
                        }
                    Divider().overlay(AppPalette.stroke).padding(.leading, 50)
                    SettingsToggleRow(title: "Savings Goal Updates", subtitle: "Progress and goal milestone alerts", symbol: "target", isOn: $savingsGoalUpdates)
                        .onChange(of: savingsGoalUpdates) { _, value in
                            store.setSetting("savingsGoalUpdates", value: value)
                            let settings = store.db["settings"] as? [String: Any] ?? [:]
                            BoraNotificationCenter.shared.refreshDailyReminder(settings: settings)
                        }
                }
                .disabled(!enabled)
                .opacity(enabled ? 1 : 0.52)

                SettingsSectionCard("Bank SMS Import") {
                    SettingsToggleRow(title: "Bank Message Import", subtitle: "Allow BORA to receive bank messages through Apple Shortcuts", symbol: "message.badge", isOn: $bankSMSImportEnabled)
                        .onChange(of: bankSMSImportEnabled) { _, value in
                            store.setSetting("bankSMSImportEnabled", value: value)
                        }
                    Divider().overlay(AppPalette.stroke).padding(.leading, 50)
                    SettingsToggleRow(title: "Automatically Add Transactions", subtitle: "Only import recognised debit and credit alerts; ignore OTPs and promotions", symbol: "arrow.down.doc", isOn: $bankSMSAutoAdd)
                        .onChange(of: bankSMSAutoAdd) { _, value in
                            store.setSetting("bankSMSAutoAdd", value: value)
                        }
                        .disabled(!bankSMSImportEnabled)
                        .opacity(bankSMSImportEnabled ? 1 : 0.5)
                    VStack(alignment: .leading, spacing: 10) {
                        VStack(alignment: .leading, spacing: 5) {
                            Text("Connect with Apple Shortcuts").font(.system(size: 12, weight: .semibold))
                            Text("BORA adds its Import Bank Message action to Shortcuts when the app is installed. To finish the one-time setup, open Shortcuts → Automation → + → Message, choose the bank sender if you want, select Run Immediately, add BORA’s “Import Bank Message with BORA” action, set Bank Message to Message Content, then save. iOS requires you to approve this personal automation.")
                                .font(.system(size: 10)).foregroundStyle(AppPalette.muted)
                        }
                        Button {
                            guard let url = URL(string: "shortcuts://") else { return }
                            UIApplication.shared.open(url)
                        } label: {
                            HStack(spacing: 8) {
                                Image(systemName: "arrow.up.right.square")
                                Text("Connect Bank SMS")
                                Spacer()
                                Image(systemName: "chevron.right").font(.system(size: 10, weight: .bold))
                            }
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 12)
                            .background(LinearGradient(colors: [AppPalette.purple, Color(hex: 0x5424C8)], startPoint: .leading, endPoint: .trailing), in: Capsule())
                        }
                        .buttonStyle(.plain)
                        Text("When the automation runs, BORA saves the transaction locally and requests its notification. When you next open BORA, the saved transaction appears automatically. iOS may restrict automations or notification delivery based on your device settings.")
                            .font(.system(size: 10)).foregroundStyle(AppPalette.muted)
                    }
                    .padding(12)
                }

                SettingsSectionCard("Alert timing") {
                    HStack(spacing: 11) {
                        Image(systemName: "calendar.badge.clock").foregroundStyle(AppPalette.lavender).frame(width: 28)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Reminder Time").font(.system(size: 12, weight: .semibold))
                            Text("Daily reminder schedule").font(.system(size: 10)).foregroundStyle(AppPalette.muted)
                        }
                        Spacer()
                        DatePicker("", selection: $reminderTime, displayedComponents: .hourAndMinute)
                            .labelsHidden().tint(AppPalette.purple)
                            .onChange(of: reminderTime) { _, value in
                                let formatter = DateFormatter()
                                formatter.calendar = Calendar(identifier: .gregorian)
                                formatter.locale = Locale(identifier: "en_US_POSIX")
                                formatter.dateFormat = "HH:mm"
                                store.setSetting("reminderTime", value: formatter.string(from: value))
                                let settings = store.db["settings"] as? [String: Any] ?? [:]
                                BoraNotificationCenter.shared.refreshDailyReminder(settings: settings)
                            }
                    }
                    .padding(12)
                    Divider().overlay(AppPalette.stroke).padding(.leading, 50)
                    HStack(spacing: 11) {
                        Image(systemName: "speaker.wave.2").foregroundStyle(AppPalette.lavender).frame(width: 28)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Alert Sound").font(.system(size: 12, weight: .semibold))
                            Text("Choose your notification sound").font(.system(size: 10)).foregroundStyle(AppPalette.muted)
                        }
                        Spacer()
                        Menu {
                            ForEach(["Default", "Chime", "Soft", "Bell", "None"], id: \.self) { sound in
                                Button {
                                    alertSound = sound
                                    store.setSetting("alertSound", value: sound)
                                    let settings = store.db["settings"] as? [String: Any] ?? [:]
                                    BoraNotificationCenter.shared.refreshDailyReminder(settings: settings)
                                } label: {
                                    if alertSound == sound { Label(sound == "Default" ? "iOS Default" : (sound == "None" ? "Silent" : sound), systemImage: "checkmark") }
                                    else { Text(sound == "Default" ? "iOS Default" : (sound == "None" ? "Silent" : sound)) }
                                }
                            }
                        } label: {
                            HStack(spacing: 5) {
                                Text(alertSound == "Default" ? "iOS Default" : (alertSound == "None" ? "Silent" : alertSound)).font(.system(size: 11, weight: .medium)).foregroundStyle(AppPalette.text)
                                Image(systemName: "chevron.right").font(.system(size: 9, weight: .bold)).foregroundStyle(AppPalette.muted)
                            }
                        }
                        Button {
                            Task { @MainActor in
                                let sent = await BoraNotificationCenter.shared.sendTestNotification(sound: alertSound)
                                if !sent {
                                    store.alertMessage = "Allow BORA notifications in iPhone Settings to preview alerts."
                                    store.showingAlert = true
                                }
                            }
                        } label: {
                            Label("Preview notification", systemImage: "play.circle")
                                .font(.system(size: 11, weight: .semibold)).foregroundStyle(AppPalette.lavender)
                        }
                        .buttonStyle(.plain)
                    }
                    .padding(12)
                }
            }
            .padding(16)
        }
        .background(AppPalette.background)
        .onAppear {
            let settings = store.db["settings"] as? [String: Any] ?? [:]
            enabled = settings["notificationsEnabled"] as? Bool ?? false
            transactionAlerts = settings["transactionAlerts"] as? Bool ?? true
            budgetAlerts = settings["budgetAlerts"] as? Bool ?? true
            billEMIReminders = settings["billEMIReminders"] as? Bool ?? true
            savingsGoalUpdates = settings["savingsGoalUpdates"] as? Bool ?? true
            bankSMSImportEnabled = settings["bankSMSImportEnabled"] as? Bool ?? false
            bankSMSAutoAdd = settings["bankSMSAutoAdd"] as? Bool ?? false
            alertSound = settings["alertSound"] as? String ?? "Default"
            if let value = settings["reminderTime"] as? String {
                let formatter = DateFormatter()
                formatter.calendar = Calendar(identifier: .gregorian)
                formatter.locale = Locale(identifier: "en_US_POSIX")
                formatter.dateFormat = "HH:mm"
                if let parsed = formatter.date(from: value) { reminderTime = parsed }
            }
            if enabled {
                Task { @MainActor in
                    let granted = await BoraNotificationCenter.shared.requestAuthorization()
                    if !granted {
                        enabled = false
                        store.setSetting("notificationsEnabled", value: false)
                    } else {
                        store.setSetting("notificationsEnabled", value: true)
                    }
                    let latest = store.db["settings"] as? [String: Any] ?? [:]
                    BoraNotificationCenter.shared.refreshDailyReminder(settings: latest)
                }
            }
        }
    }
}

struct BackupSettingsScreen: View {
    @EnvironmentObject private var store: BudgetStore
    @EnvironmentObject private var drive: GoogleDriveService
    @State private var exportBackup = false
    @State private var importBackup = false
    @State private var confirmRestore = false
    @State private var importedData: Data?
    @State private var confirmDriveBackup = false
    @State private var selectedCloudBackupID: String?
    @State private var showCloudRestoreConfirmation = false
    @State private var message = ""
    @State private var showingMessage = false

    private var lastBackupText: String {
        let auth = store.db["auth"] as? [String: Any] ?? [:]
        let raw = (auth["lastDriveBackupAt"] as? String) ?? ((store.db["settings"] as? [String: Any])?["lastBackupAt"] as? String ?? "")
        guard !raw.isEmpty else { return "No backup yet" }
        let formatter = ISO8601DateFormatter()
        guard let date = formatter.date(from: raw) else { return raw }
        return date.formatted(date: .abbreviated, time: .shortened)
    }

    var body: some View {
        ScrollView(showsIndicators: false) {
            VStack(alignment: .leading, spacing: 14) {
                VStack(spacing: 10) {
                    ZStack {
                        Circle().fill(AppPalette.purple.opacity(0.15)).frame(width: 92, height: 92)
                        Image(systemName: "icloud.and.arrow.up").font(.system(size: 43, weight: .light)).foregroundStyle(AppPalette.lavender)
                        Image(systemName: "checkmark.circle.fill").font(.system(size: 22)).foregroundStyle(AppPalette.green).offset(x: 33, y: 31)
                    }
                    Text("Last Backup").font(.system(size: 12, weight: .semibold)).foregroundStyle(AppPalette.muted)
                    Text(lastBackupText).font(.system(size: 13, weight: .semibold)).foregroundStyle(AppPalette.text)
                    Button {
                        if drive.isSignedIn {
                            Task {
                                await drive.createBackup(store: store)
                                if drive.statusMessage.localizedCaseInsensitiveContains("backup created") {
                                    store.setSetting("lastBackupAt", value: ISO8601DateFormatter().string(from: Date()))
                                    message = "Backup saved to Google Drive."
                                } else {
                                    message = drive.statusMessage
                                }
                                showingMessage = true
                            }
                        } else {
                            exportBackup = true
                        }
                    } label: {
                        Label("Back Up Now", systemImage: "arrow.up.to.line")
                            .font(.system(size: 13, weight: .bold))
                            .foregroundStyle(.white).frame(maxWidth: .infinity).padding(.vertical, 13)
                            .background(LinearGradient(colors: [AppPalette.purple, Color(hex: 0x9A45D8)], startPoint: .leading, endPoint: .trailing), in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .disabled(drive.isBusy)
                    .opacity(drive.isBusy ? 0.6 : 1)
                }
                .frame(maxWidth: .infinity)
                .padding(17)
                .background(LinearGradient(colors: [AppPalette.card, AppPalette.purple.opacity(0.22)], startPoint: .topLeading, endPoint: .bottomTrailing), in: RoundedRectangle(cornerRadius: 20))
                .overlay(RoundedRectangle(cornerRadius: 20).stroke(AppPalette.stroke, lineWidth: 1))

                SettingsSectionCard("Backup options") {
                    SettingsActionRow(title: "Restore from Backup", subtitle: "Choose a BORA backup file", symbol: "arrow.down.to.line") {
                        importBackup = true
                    }
                    Divider().overlay(AppPalette.stroke).padding(.leading, 50)
                    SettingsActionRow(title: "Download Backup", subtitle: "Save a copy of your data as a JSON file", symbol: "square.and.arrow.down") {
                        exportBackup = true
                    }
                    Divider().overlay(AppPalette.stroke).padding(.leading, 50)
                    Text("Cloud sync keeps Main App Data.json updated automatically. Backup files are created only when you choose Back Up Now.")
                        .font(.system(size: 11)).foregroundStyle(AppPalette.muted)
                        .frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 8)
                }
                SettingsSectionCard("Google Drive backups") {
                    if !drive.isSignedIn {
                        Text("Connect Google Drive in Data Sync settings to view cloud backups.")
                            .font(.system(size: 11)).foregroundStyle(AppPalette.muted)
                    } else if drive.backupHistory.isEmpty {
                        Text("No cloud backups yet. Choose Back Up Now to create one.")
                            .font(.system(size: 11)).foregroundStyle(AppPalette.muted)
                    } else {
                        ForEach(drive.backupHistory.enumerated().map { (id: ($0.element["id"] as? String) ?? "backup-\($0.offset)", element: $0.element) }, id: \.id) { item in
                            let backup = item.element
                            Button {
                                selectedCloudBackupID = backup["id"] as? String
                                showCloudRestoreConfirmation = true
                            } label: {
                                HStack(spacing: 10) {
                                    Image(systemName: "clock.arrow.circlepath").foregroundStyle(AppPalette.lavender)
                                    VStack(alignment: .leading, spacing: 3) {
                                        Text(backup["name"] as? String ?? "BORA backup")
                                            .font(.system(size: 11, weight: .semibold)).foregroundStyle(AppPalette.text)
                                            .lineLimit(1)
                                        Text(backup["folderName"] as? String ?? "")
                                            .font(.system(size: 10)).foregroundStyle(AppPalette.muted)
                                    }
                                    Spacer()
                                    Text("Restore").font(.system(size: 10, weight: .bold)).foregroundStyle(AppPalette.lavender)
                                }.padding(.vertical, 7)
                            }.buttonStyle(.plain)
                            Divider().overlay(AppPalette.stroke)
                        }
                    }
                    if drive.isSignedIn {
                        Button { Task { await drive.refreshBackupHistory() } } label: {
                            Label("Refresh backup list", systemImage: "arrow.clockwise")
                                .font(.system(size: 11, weight: .semibold)).foregroundStyle(AppPalette.lavender)
                        }.padding(.top, 5)
                    }
                }

                Text(drive.isSignedIn ? "Google Drive: \(drive.email)" : "Google Drive is not connected. Back Up Now will download a local backup.")
                    .font(.system(size: 10)).foregroundStyle(AppPalette.muted)
                    .padding(.horizontal, 4)
            }
            .padding(16)
        }
        .background(AppPalette.background)
        .onAppear { if drive.isSignedIn { Task { await drive.refreshBackupHistory() } } }
        .confirmationDialog("Restore this cloud backup?", isPresented: $showCloudRestoreConfirmation, titleVisibility: .visible) {
            Button("Restore Backup", role: .destructive) {
                guard let selectedCloudBackupID else { return }
                Task { await drive.restoreBackup(store: store, fileID: selectedCloudBackupID) }
            }
            Button("Cancel", role: .cancel) { selectedCloudBackupID = nil }
        } message: {
            Text("This replaces the data on this iPhone and updates the shared BORA Main App Data.json file.")
        }
        .fileExporter(isPresented: $exportBackup, document: BudgetBackupDocument(data: store.backupData() ?? Data()),
                      contentType: .json, defaultFilename: "BORA-Backup") { result in
            switch result {
            case .success:
                var settings = store.db["settings"] as? [String: Any] ?? [:]
                settings["lastBackupAt"] = ISO8601DateFormatter().string(from: Date())
                store.db["settings"] = settings
                store.persist(syncable: false)
                message = "Backup downloaded."
            case .failure(let error): message = error.localizedDescription
            }
            showingMessage = true
        }
        .fileImporter(isPresented: $importBackup, allowedContentTypes: [.json]) { result in
            do {
                let url = try result.get()
                importedData = try readImportedBackup(from: url)
                confirmRestore = true
            } catch {
                message = "Couldn't read this backup file: \(error.localizedDescription)"
                showingMessage = true
            }
        }
        .alert("Restore this backup?", isPresented: $confirmRestore) {
            Button("Cancel", role: .cancel) { importedData = nil }
            Button("Restore", role: .destructive) {
                do {
                    if let data = importedData { try store.restore(data) }
                    message = "Backup restored."
                } catch { message = error.localizedDescription }
                importedData = nil
                showingMessage = true
            }
        } message: { Text("This replaces the data currently stored on this iPhone.") }
        .alert("Backup & Restore", isPresented: $showingMessage) { Button("OK", role: .cancel) {} } message: { Text(message) }
        .confirmationDialog("Create a Google Drive backup now?", isPresented: $confirmDriveBackup) {
            Button("Back Up Now") { Task { await drive.createBackup(store: store) } }
            Button("Cancel", role: .cancel) {}
        }
    }
}

struct GoogleDriveSettingsScreen: View {
    @EnvironmentObject private var store: BudgetStore
    @EnvironmentObject private var drive: GoogleDriveService
    @State private var dataSync = true
    @State private var wifiOnly = true
    @State private var confirmDisconnect = false
    @State private var isSyncing = false
    @State private var selectedBackupID: String?
    @State private var showRestoreConfirmation = false

    private var lastSyncText: String {
        let auth = store.db["auth"] as? [String: Any] ?? [:]
        let raw = auth["lastDriveSyncAt"] as? String ?? ""
        guard !raw.isEmpty else { return "Not synced yet" }
        guard let date = ISO8601DateFormatter().date(from: raw) else { return raw }
        return date.formatted(date: .abbreviated, time: .shortened)
    }

    var body: some View {
        ScrollView(showsIndicators: false) {
            VStack(spacing: 14) {
                VStack(spacing: 9) {
                    ZStack {
                        Circle().fill(AppPalette.purple.opacity(0.13)).frame(width: 96, height: 96)
                        Image(systemName: "externaldrive.fill").font(.system(size: 43)).foregroundStyle(AppPalette.lavender)
                    }
                    Text(drive.isSignedIn ? "Connected" : "Not Connected")
                        .font(.system(size: 15, weight: .bold))
                        .foregroundStyle(drive.isSignedIn ? AppPalette.green : AppPalette.muted)
                    Text(drive.isSignedIn ? drive.email : "Connect Google Drive to sync across devices")
                        .font(.system(size: 11)).foregroundStyle(AppPalette.muted)
                }
                .frame(maxWidth: .infinity).padding(17).nativeCard()

                SettingsSectionCard("Data sync") {
                    SettingsToggleRow(title: "Data Sync", subtitle: "Sync app data with Google Drive", symbol: "icloud", isOn: $dataSync)
                        .onChange(of: dataSync) { _, value in store.setSetting("dataSyncEnabled", value: value) }
                    Divider().overlay(AppPalette.stroke).padding(.leading, 50)
                    SettingsToggleRow(title: "Sync Over Wi-Fi Only", subtitle: "Save mobile data", symbol: "wifi", isOn: $wifiOnly)
                        .onChange(of: wifiOnly) { _, value in store.setSetting("syncWifiOnly", value: value) }
                    Divider().overlay(AppPalette.stroke).padding(.leading, 50)
                    HStack(spacing: 11) {
                        Image(systemName: "clock").foregroundStyle(AppPalette.lavender).frame(width: 28)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Last Sync").font(.system(size: 12, weight: .semibold))
                            Text(lastSyncText).font(.system(size: 10)).foregroundStyle(AppPalette.muted)
                        }
                        Spacer()
                        Circle().fill(drive.isBusy ? AppPalette.purple : (drive.isSignedIn ? AppPalette.green : AppPalette.muted)).frame(width: 7, height: 7)
                    }.padding(12)
                }
                .opacity(dataSync ? 1 : 0.58)

                SettingsSectionCard("Backup history") {
                    if drive.backupHistory.isEmpty {
                        Text("No backups yet. Choose Create Backup to save a restore point.")
                            .font(.system(size: 11)).foregroundStyle(AppPalette.muted)
                            .frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 8)
                    } else {
                        ForEach(drive.backupHistory.enumerated().map { (id: ($0.element["id"] as? String) ?? "backup-\($0.offset)", element: $0.element) }, id: \.id) { item in
                            let backup = item.element
                            let fileID = backup["id"] as? String ?? ""
                            Button {
                                selectedBackupID = fileID
                                showRestoreConfirmation = true
                            } label: {
                                HStack(spacing: 10) {
                                    Image(systemName: "clock.arrow.circlepath").foregroundStyle(AppPalette.lavender)
                                    VStack(alignment: .leading, spacing: 3) {
                                        Text(backup["name"] as? String ?? "BORA backup")
                                            .font(.system(size: 11, weight: .semibold)).foregroundStyle(AppPalette.text)
                                            .lineLimit(1)
                                        Text(backup["folderName"] as? String ?? "")
                                            .font(.system(size: 10)).foregroundStyle(AppPalette.muted)
                                    }
                                    Spacer()
                                    Text("Restore").font(.system(size: 10, weight: .bold)).foregroundStyle(AppPalette.lavender)
                                }.padding(.vertical, 7)
                            }
                            .buttonStyle(.plain)
                            Divider().overlay(AppPalette.stroke)
                        }
                    }
                    Button { Task { await drive.refreshBackupHistory() } } label: {
                        Label("Refresh history", systemImage: "arrow.clockwise")
                            .font(.system(size: 11, weight: .semibold)).foregroundStyle(AppPalette.lavender)
                    }
                    .padding(.top, 5)
                }

                Button {
                    if !drive.isSignedIn {
                        Task { await drive.signIn() }
                    } else {
                        Task {
                            isSyncing = true
                            if UserDefaults.standard.bool(forKey: "bora.pendingLocalChanges") {
                                await drive.backup(store: store)
                            } else {
                                await drive.syncFromCloud(store: store)
                            }
                            if drive.statusMessage.localizedCaseInsensitiveContains("sync complete") {
                                var auth = store.db["auth"] as? [String: Any] ?? [:]
                                auth["lastDriveSyncAt"] = ISO8601DateFormatter().string(from: Date())
                                store.db["auth"] = auth
                                store.persist(syncable: false)
                            }
                            isSyncing = false
                        }
                    }
                } label: {
                    HStack(spacing: 8) {
                        if drive.isBusy || isSyncing { ProgressView().tint(.white) }
                        else { Image(systemName: drive.isSignedIn ? "arrow.triangle.2.circlepath" : "g.circle.fill") }
                        Text(drive.isSignedIn ? "Sync Now" : "Connect Google Drive")
                    }
                    .font(.system(size: 14, weight: .bold)).foregroundStyle(.white)
                    .frame(maxWidth: .infinity).padding(.vertical, 14)
                    .background(LinearGradient(colors: [AppPalette.purple, Color(hex: 0x9A45D8)], startPoint: .leading, endPoint: .trailing), in: Capsule())
                }
                .buttonStyle(.plain).disabled(drive.isBusy || isSyncing || (drive.isSignedIn && !dataSync))
                if drive.isSignedIn {
                    Button("Disconnect Google Drive", role: .destructive) { confirmDisconnect = true }
                        .font(.system(size: 11, weight: .semibold))
                }
                Text(drive.statusMessage).font(.system(size: 10)).foregroundStyle(AppPalette.muted)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(16)
        }
        .background(AppPalette.background)
        .onAppear {
            let settings = store.db["settings"] as? [String: Any] ?? [:]
            dataSync = settings["dataSyncEnabled"] as? Bool ?? true
            wifiOnly = settings["syncWifiOnly"] as? Bool ?? true
            Task { await drive.refreshBackupHistory() }
        }
        .confirmationDialog("Restore this backup?", isPresented: $showRestoreConfirmation, titleVisibility: .visible) {
            Button("Restore Backup", role: .destructive) {
                guard let selectedBackupID else { return }
                Task { await drive.restoreBackup(store: store, fileID: selectedBackupID) }
            }
            Button("Cancel", role: .cancel) { selectedBackupID = nil }
        } message: {
            Text("This replaces the current data on this iPhone and updates the shared Main App Data.json file.")
        }
        .alert("Disconnect Google Drive?", isPresented: $confirmDisconnect) {
            Button("Cancel", role: .cancel) {}
            Button("Disconnect", role: .destructive) { drive.disconnect(store: store) }
        } message: {
            Text("Your local data and the backup in Google Drive will not be deleted.")
        }
    }
}

struct ManageDataSettingsScreen: View {
    @EnvironmentObject private var store: BudgetStore
    @State private var exportData = false
    @State private var importData = false
    @State private var importedData: Data?
    @State private var confirmRestore = false
    @State private var confirmClear = false
    @State private var cleared = false
    @State private var message = ""
    @State private var showingMessage = false

    var body: some View {
        ScrollView(showsIndicators: false) {
            VStack(alignment: .leading, spacing: 13) {
                SettingsSectionCard("Stored on this iPhone") {
                    dataCountRow("Categories", count: store.categories.count, symbol: "square.grid.2x2")
                    Divider().overlay(AppPalette.stroke).padding(.leading, 50)
                    dataCountRow("Transactions", count: store.entries.count, symbol: "arrow.left.arrow.right")
                    Divider().overlay(AppPalette.stroke).padding(.leading, 50)
                    dataCountRow("Loans & EMIs", count: store.loans.count, symbol: "calendar")
                    Divider().overlay(AppPalette.stroke).padding(.leading, 50)
                    dataCountRow("Assets", count: store.assets.count, symbol: "building.2")
                    Divider().overlay(AppPalette.stroke).padding(.leading, 50)
                    dataCountRow("Liabilities", count: store.liabilities.count, symbol: "creditcard")
                    Divider().overlay(AppPalette.stroke).padding(.leading, 50)
                    dataCountRow("Savings goals", count: store.goals.count, symbol: "target")
                }
                SettingsSectionCard("Data controls") {
                    SettingsActionRow(title: "Export Data", subtitle: "Download your data as a file", symbol: "doc.arrow.down") { exportData = true }
                    Divider().overlay(AppPalette.stroke).padding(.leading, 50)
                    SettingsActionRow(title: "Import Data", subtitle: "Restore data from a file", symbol: "square.and.arrow.down") { importData = true }
                    Divider().overlay(AppPalette.stroke).padding(.leading, 50)
                    SettingsActionRow(title: "Clear Data", subtitle: "Remove all app data (cannot undo)", symbol: "trash", tint: Color(hex: 0xE04A59)) { confirmClear = true }
                }
                BoraModelSettingsCard()
            }
            .padding(16)
        }
        .background(AppPalette.background)
        .fileExporter(isPresented: $exportData, document: BudgetBackupDocument(data: store.backupData() ?? Data()),
                      contentType: .json, defaultFilename: "BORA-Data") { result in
            switch result {
            case .success: message = "BORA data exported."
            case .failure(let error): message = error.localizedDescription
            }
            showingMessage = true
        }
        .fileImporter(isPresented: $importData, allowedContentTypes: [.json]) { result in
            do {
                let url = try result.get()
                importedData = try readImportedBackup(from: url)
                confirmRestore = true
            } catch {
                message = "Couldn't read this backup file: \(error.localizedDescription)"
                showingMessage = true
            }
        }
        .alert("Import BORA data?", isPresented: $confirmRestore) {
            Button("Cancel", role: .cancel) { importedData = nil }
            Button("Import", role: .destructive) {
                do {
                    if let importedData { try store.restore(importedData); message = "BORA data imported." }
                } catch { message = error.localizedDescription }
                importedData = nil
                showingMessage = true
            }
        } message: { Text("Import replaces the data currently stored on this iPhone.") }
        .confirmationDialog("Clear all BORA data from this iPhone?", isPresented: $confirmClear, titleVisibility: .visible) {
            Button("Clear all data", role: .destructive) {
                store.db = [
                    "income": 0.0, "categories": [[String: Any]](), "entries": [[String: Any]](),
                    "loans": [[String: Any]](), "assets": [[String: Any]](), "liabilities": [[String: Any]](),
                    "goals": [[String: Any]](), "recurringPayments": [[String: Any]](),
                    "paymentCards": [[String: Any]](), "bankAccounts": [[String: Any]](),
                    "netWorthSnapshots": [[String: Any]](),
                    "chatHistory": [[String: Any]](), "boraMemory": [[String: Any]](),
                    "settings": ["animations": true, "glow": true, "smooth": true, "mode": "dark"],
                    "profile": [:], "theme": "purple", "onboarding": ["completed": true]
                ]
                UserDefaults.standard.set(false, forKey: "bora.pendingLocalChanges")
                store.persist(syncable: false)
                cleared = true
            }
            Button("Cancel", role: .cancel) {}
        }
        .alert("Manage Data", isPresented: $showingMessage) { Button("OK", role: .cancel) {} } message: { Text(message) }
        .alert("Data cleared", isPresented: $cleared) { Button("OK", role: .cancel) {} }
    }

    private func dataCountRow(_ title: String, count: Int, symbol: String) -> some View {
        HStack(spacing: 11) {
            Image(systemName: symbol).foregroundStyle(AppPalette.lavender).frame(width: 28)
            Text(title).font(.system(size: 12, weight: .medium)).foregroundStyle(AppPalette.text)
            Spacer()
            Text(String(count)).font(.system(size: 12, weight: .bold, design: .rounded)).foregroundStyle(AppPalette.muted)
        }.padding(12)
    }
}

struct AppLockSettingsScreen: View {
    @EnvironmentObject private var store: BudgetStore
    @State private var enabled = false
    @State private var status = ""
    @State private var preserveStatusOnDisable = false

    var body: some View {
        ScrollView(showsIndicators: false) {
            VStack(spacing: 13) {
                Image(systemName: "lock.shield.fill")
                    .font(.system(size: 39)).foregroundStyle(AppPalette.lavender)
                    .frame(maxWidth: .infinity).padding(.vertical, 22)
                    .background(AppPalette.card, in: RoundedRectangle(cornerRadius: 20))
                SettingsSectionCard("Security") {
                    SettingsToggleRow(title: "App Lock", subtitle: "Require device authentication to open BORA",
                                      symbol: "faceid", isOn: $enabled)
                        .onChange(of: enabled) { _, value in
                            if value {
                                status = ""
                                let context = LAContext()
                                var error: NSError?
                                guard context.canEvaluatePolicy(.deviceOwnerAuthentication, error: &error) else {
                                    status = error?.localizedDescription ?? "Device authentication is not available."
                                    preserveStatusOnDisable = true
                                    enabled = false
                                    return
                                }
                                context.evaluatePolicy(.deviceOwnerAuthentication,
                                                       localizedReason: "Enable authentication to unlock BORA") { success, authError in
                                    DispatchQueue.main.async {
                                        if !success {
                                            status = authError?.localizedDescription ?? "Authentication was not completed."
                                            preserveStatusOnDisable = true
                                        } else {
                                            status = ""
                                        }
                                        enabled = success
                                        store.setSetting("appLockEnabled", value: success)
                                    }
                                }
                            } else {
                                store.setSetting("appLockEnabled", value: false)
                                if preserveStatusOnDisable {
                                    preserveStatusOnDisable = false
                                } else {
                                    status = ""
                                }
                            }
                        }
                }
                SettingsSectionCard("Unlock methods") {
                    HStack(spacing: 11) {
                        Image(systemName: "faceid").foregroundStyle(AppPalette.lavender).frame(width: 28)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Face ID / Touch ID").font(.system(size: 12, weight: .semibold))
                            Text("Uses the biometrics available on this device").font(.system(size: 10)).foregroundStyle(AppPalette.muted)
                        }
                        Spacer()
                    }.padding(12)
                    Divider().overlay(AppPalette.stroke).padding(.leading, 50)
                    HStack(spacing: 11) {
                        Image(systemName: "lock").foregroundStyle(AppPalette.lavender).frame(width: 28)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Device passcode").font(.system(size: 12, weight: .semibold))
                            Text("Fallback authentication provided by iOS").font(.system(size: 10)).foregroundStyle(AppPalette.muted)
                        }
                        Spacer()
                    }.padding(12)
                }
                if !status.isEmpty {
                    Text(status).font(.system(size: 11)).foregroundStyle(AppPalette.pink).frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .padding(16)
        }
        .background(AppPalette.background)
        .onAppear { enabled = store.appLockEnabled }
    }
}

struct AboutBudgetOSScreen: View {
    var body: some View {
        ScrollView(showsIndicators: false) {
            VStack(spacing: 18) {
                VStack(spacing: 7) {
                    Image("logo")
                        .resizable().scaledToFit()
                        .frame(width: 116, height: 116)
                        .clipShape(RoundedRectangle(cornerRadius: 27, style: .continuous))
                        .shadow(color: AppPalette.purple.opacity(0.42), radius: 20, y: 7)
                    HStack(spacing: 0) {
                        Text("Budget").foregroundStyle(AppPalette.text)
                        Text("OS").foregroundStyle(
                            LinearGradient(colors: [Color(hex: 0xD7B9FF), Color(hex: 0xA04BFF)],
                                           startPoint: .topLeading, endPoint: .bottomTrailing)
                        )
                    }
                    .font(.system(size: 29, weight: .bold, design: .rounded))
                    Text("Plan · Track · Grow")
                        .font(.system(size: 15, weight: .medium))
                        .foregroundStyle(AppPalette.muted)
                    Text("Version 1.4.0 (Build 140)")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 19).padding(.vertical, 9)
                        .background(LinearGradient(colors: [Color(hex: 0x5424C8), Color(hex: 0x28133F)],
                                                   startPoint: .leading, endPoint: .trailing), in: Capsule())
                        .overlay(Capsule().stroke(AppPalette.lavender.opacity(0.65), lineWidth: 1))
                        .shadow(color: AppPalette.purple.opacity(0.25), radius: 10)
                        .padding(.top, 5)
                }
                .frame(maxWidth: .infinity)
                .padding(.top, 18)
                .padding(.bottom, 5)

                VStack(alignment: .leading, spacing: 9) {
                    HStack(alignment: .top, spacing: 13) {
                        ZStack {
                            RoundedRectangle(cornerRadius: 16).fill(AppPalette.purple.opacity(0.2))
                            Image(systemName: "square.3.layers.3d")
                                .font(.system(size: 29, weight: .medium))
                                .foregroundStyle(AppPalette.lavender)
                        }
                        .frame(width: 65, height: 65)
                        VStack(alignment: .leading, spacing: 6) {
                            Text("What is BORA?")
                                .font(.system(size: 18, weight: .bold))
                                .foregroundStyle(AppPalette.text)
                            Text("A simple and powerful personal finance app to plan your budget, track your spending, and grow your savings.")
                                .font(.system(size: 13))
                                .lineSpacing(3)
                                .foregroundStyle(AppPalette.text.opacity(0.88))
                        }
                    }
                    .padding(16)
                    .background(
                        LinearGradient(colors: [Color(hex: 0x25143A), Color(hex: 0x32184F), Color(hex: 0x50218A)],
                                       startPoint: .topLeading, endPoint: .bottomTrailing),
                        in: RoundedRectangle(cornerRadius: 20, style: .continuous)
                    )
                    .overlay(alignment: .bottomTrailing) {
                        AboutWaveShape()
                            .fill(LinearGradient(colors: [Color(hex: 0xA04BFF).opacity(0.05), Color(hex: 0xA04BFF).opacity(0.55)],
                                                 startPoint: .top, endPoint: .bottom))
                            .frame(height: 34)
                            .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
                    }
                    .overlay(RoundedRectangle(cornerRadius: 20).stroke(AppPalette.stroke, lineWidth: 1))
                }

                VStack(spacing: 9) {
                    AboutNavigationRow(title: "What's New", subtitle: "See the latest features and improvements.", symbol: "sparkles") {
                        WhatsNewScreen()
                    }
                    AboutNavigationRow(title: "Changelog", subtitle: "View version history and updates.", symbol: "doc.text") {
                        BudgetOSChangelogScreen()
                    }
                    AboutNavigationRow(title: "Credits", subtitle: "People and tools that make BORA possible.", symbol: "person.2") {
                        BudgetOSCreditsScreen()
                    }
                }
            }
            .padding(.horizontal, 15)
            .padding(.top, 6)
            .padding(.bottom, 30)
        }
        .background(AppPalette.background)
    }
}

private struct AboutNavigationRow<Destination: View>: View {
    let title: String
    let subtitle: String
    let symbol: String
    let destination: Destination

    init(title: String, subtitle: String, symbol: String, @ViewBuilder destination: () -> Destination) {
        self.title = title
        self.subtitle = subtitle
        self.symbol = symbol
        self.destination = destination()
    }

    var body: some View {
        NavigationLink {
            destination.navigationBarTitleDisplayMode(.inline)
        } label: {
            HStack(spacing: 13) {
                Image(systemName: symbol)
                    .font(.system(size: 24, weight: .medium))
                    .foregroundStyle(AppPalette.lavender)
                    .frame(width: 38)
                VStack(alignment: .leading, spacing: 4) {
                    Text(title).font(.system(size: 15, weight: .bold)).foregroundStyle(AppPalette.text)
                    Text(subtitle).font(.system(size: 11)).foregroundStyle(AppPalette.muted)
                        .multilineTextAlignment(.leading)
                }
                Spacer()
                Image(systemName: "chevron.right")
                    .font(.system(size: 12, weight: .bold))
                    .foregroundStyle(AppPalette.muted)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 15)
            .background(AppPalette.card, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 18).stroke(AppPalette.stroke, lineWidth: 1))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

private struct WhatsNewScreen: View {
    private let features: [(String, String, String)] = [
        ("Enhanced Dashboard", "A cleaner, faster and more insightful dashboard experience.", "sparkles"),
        ("Smarter Budget Planning", "Create and manage categories with ease.", "square.3.layers.3d"),
        ("Improved EMI Tracker", "Better tracking, reminders and payment insights.", "chart.bar.fill"),
        ("More Reliable Sync", "Faster and safer data sync across devices.", "cloud"),
        ("UI & Performance Improvements", "A smoother, more polished experience throughout the app.", "paintpalette")
    ]

    var body: some View {
        ScrollView(showsIndicators: false) {
            VStack(alignment: .leading, spacing: 13) {
                ZStack(alignment: .leading) {
                    RoundedRectangle(cornerRadius: 22).fill(
                        LinearGradient(colors: [Color(hex: 0x170923), Color(hex: 0x3D145C), Color(hex: 0x170923)],
                                       startPoint: .topLeading, endPoint: .bottomTrailing)
                    )
                    HStack(spacing: 0) {
                        VStack(alignment: .leading, spacing: 10) {
                            Text("What’s New in\nBORA")
                                .font(.system(size: 21, weight: .bold, design: .rounded))
                                .foregroundStyle(.white)
                            Text("Version 1.4.0")
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(.white)
                                .padding(.horizontal, 12).padding(.vertical, 6)
                                .background(Color(hex: 0x5424C8).opacity(0.6), in: Capsule())
                                .overlay(Capsule().stroke(AppPalette.lavender.opacity(0.7), lineWidth: 1))
                        }
                        Spacer(minLength: 0)
                        RocketLaunchArtwork()
                            .frame(width: 155, height: 188)
                    }
                    .padding(.horizontal, 15)
                    .padding(.vertical, 10)
                }
                .frame(height: 215)
                .overlay(RoundedRectangle(cornerRadius: 22).stroke(AppPalette.stroke, lineWidth: 1))

                ForEach(Array(features.enumerated()), id: \.offset) { index, feature in
                    HStack(spacing: 12) {
                        ZStack {
                            Circle().fill(AppPalette.purple.opacity(0.17))
                            Image(systemName: feature.2)
                                .font(.system(size: 22, weight: .medium))
                                .foregroundStyle(AppPalette.lavender)
                        }
                        .frame(width: 52, height: 52)
                        VStack(alignment: .leading, spacing: 4) {
                            Text(feature.0).font(.system(size: 14, weight: .bold)).foregroundStyle(AppPalette.text)
                            Text(feature.1).font(.system(size: 11)).lineSpacing(2).foregroundStyle(AppPalette.text.opacity(0.88))
                        }
                        Spacer(minLength: 0)
                    }
                    .padding(12)
                    .background(AppPalette.card, in: RoundedRectangle(cornerRadius: 17))
                    .overlay(RoundedRectangle(cornerRadius: 17).stroke(AppPalette.stroke, lineWidth: 1))
                }
            }
            .padding(14)
        }
        .background(AppPalette.background)
        .navigationTitle("What’s New")
    }
}

private struct RocketLaunchArtwork: View {
    @State private var exhaustActive = false

    var body: some View {
        ZStack {
            Circle().fill(Color(hex: 0x9E3EFF).opacity(0.19)).frame(width: 126, height: 126).blur(radius: 24)
            Ellipse().fill(Color(hex: 0x8D35D7).opacity(0.42)).frame(width: 130, height: 28).blur(radius: 13).offset(y: 73)
            VStack(spacing: -3) {
                ZStack {
                    Image(systemName: "flame.fill")
                        .font(.system(size: 36))
                        .foregroundStyle(LinearGradient(colors: [Color(hex: 0xFFB3F7), Color(hex: 0xB54BFF), Color(hex: 0x6923D1)],
                                                         startPoint: .top, endPoint: .bottom))
                        .scaleEffect(x: exhaustActive ? 0.82 : 1.08, y: exhaustActive ? 1.12 : 0.82)
                        .offset(y: 15)
                        .blur(radius: 0.3)
                    Image(systemName: "rocket.fill")
                        .font(.system(size: 69, weight: .regular))
                        .symbolRenderingMode(.palette)
                        .foregroundStyle(Color(hex: 0xE7B9FF), Color(hex: 0x9A45E8))
                        .shadow(color: Color(hex: 0xA83EFF).opacity(0.65), radius: 15, y: 5)
                }
                Image(systemName: "cloud.fill")
                    .font(.system(size: 47))
                    .foregroundStyle(Color(hex: 0x7131B4).opacity(0.7))
                    .offset(y: -2)
            }
            .rotationEffect(.degrees(-25))
            .offset(y: exhaustActive ? -4 : 4)
        }
        .task {
            while !Task.isCancelled {
                withAnimation(.easeInOut(duration: 0.55)) { exhaustActive.toggle() }
                try? await Task.sleep(for: .milliseconds(560))
            }
        }
        .accessibilityLabel("Animated purple rocket launching")
    }
}

private struct BudgetOSChangelogScreen: View {
    private let releases: [(String, String, [String])] = [
        ("v1.4.0 (Current)", "Nov 30, 2026", [
            "Enhanced dashboard UI and performance",
            "Improved budget planning & category management",
            "EMI tracker with better reminders",
            "More reliable data sync and bug fixes"
        ]),
        ("v1.3.0", "Nov 10, 2026", [
            "New Savings Goals experience",
            "Appearance & theme customization",
            "Notification & alerts improvements",
            "Minor bug fixes"
        ]),
        ("v1.2.0", "Oct 25, 2026", [
            "Net Worth tracking",
            "Better transaction management",
            "UI refinements and performance boost"
        ]),
        ("v1.1.0", "Oct 10, 2026", [
            "Bora AI (AI Assistant) enhancements",
            "Smarter suggestions and quick actions",
            "General stability improvements"
        ]),
        ("v1.0.0", "Oct 01, 2026", [
            "Initial release of BORA 🎉"
        ])
    ]

    var body: some View {
        ScrollView(showsIndicators: false) {
            VStack(spacing: 12) {
                ZStack {
                    RoundedRectangle(cornerRadius: 18)
                        .fill(LinearGradient(colors: [Color(hex: 0x35104F), Color(hex: 0x1B0B2B)],
                                             startPoint: .topLeading, endPoint: .bottomTrailing))
                        .frame(width: 116, height: 82)
                    Image(systemName: "doc.on.doc.fill")
                        .font(.system(size: 51, weight: .light))
                        .symbolRenderingMode(.palette)
                        .foregroundStyle(Color(hex: 0xE6A8FF), Color(hex: 0x8F35D5))
                        .shadow(color: AppPalette.purple.opacity(0.5), radius: 15, y: 5)
                }
                .padding(.top, 8)
                Text("Version history and detailed updates.")
                    .font(.system(size: 12)).foregroundStyle(AppPalette.text.opacity(0.9))
                    .padding(.bottom, 5)

                HStack(alignment: .top, spacing: 12) {
                    VStack(spacing: 0) {
                        ForEach(releases.indices, id: \.self) { index in
                            Circle()
                                .fill(LinearGradient(colors: [Color(hex: 0xF3B6FF), Color(hex: 0x9C3CE6)],
                                                     startPoint: .top, endPoint: .bottom))
                                .frame(width: 12, height: 12)
                                .shadow(color: AppPalette.purple.opacity(0.7), radius: 7)
                                .padding(.top, 15)
                            if index < releases.count - 1 {
                                Rectangle().fill(AppPalette.purple.opacity(0.75)).frame(width: 1.5, height: 24)
                            }
                        }
                    }
                    .frame(width: 12)
                    VStack(spacing: 11) {
                        ForEach(Array(releases.enumerated()), id: \.offset) { index, release in
                            VStack(alignment: .leading, spacing: 9) {
                                HStack(alignment: .firstTextBaseline) {
                                    Text(release.0).font(.system(size: 14, weight: .bold)).foregroundStyle(Color(hex: 0xDFA0FF))
                                    Spacer(minLength: 4)
                                    Text(release.1).font(.system(size: 9, weight: .medium)).foregroundStyle(AppPalette.muted)
                                }
                                VStack(alignment: .leading, spacing: 5) {
                                    ForEach(Array(release.2.enumerated()), id: \.offset) { _, line in
                                        HStack(alignment: .top, spacing: 6) {
                                            Text("•").foregroundStyle(AppPalette.lavender)
                                            Text(line).foregroundStyle(AppPalette.text.opacity(0.92))
                                        }
                                        .font(.system(size: 11))
                                    }
                                }
                            }
                            .padding(12)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(
                                LinearGradient(colors: [Color(hex: 0x291339), Color(hex: 0x1B1028)],
                                               startPoint: .topLeading, endPoint: .bottomTrailing),
                                in: RoundedRectangle(cornerRadius: 16)
                            )
                            .overlay(RoundedRectangle(cornerRadius: 16).stroke(AppPalette.purple.opacity(0.38), lineWidth: 1))
                        }
                    }
                }
                .padding(.horizontal, 3)
            }
            .padding(14)
        }
        .background(AppPalette.background)
        .navigationTitle("Changelog")
    }
}

private struct BudgetOSCreditsScreen: View {
    private let ownerRepository = URL(string: "https://github.com/balabalaji15/Budget-OS-IPA-iOS")!
    private let thanksRepository = URL(string: "https://github.com/gideon-jacob")!

    var body: some View {
        ScrollView(showsIndicators: false) {
            VStack(spacing: 13) {
                CreditsMedalArtwork()
                    .frame(width: 185, height: 175)
                    .padding(.top, 7)
                Text("Credits").font(.system(size: 26, weight: .bold, design: .rounded)).foregroundStyle(AppPalette.text)
                Text("People and tools that make\nBORA possible.")
                    .font(.system(size: 13)).multilineTextAlignment(.center)
                    .foregroundStyle(AppPalette.text.opacity(0.9))
                    .padding(.bottom, 7)

                VStack(spacing: 8) {
                    creditLinkRow(symbol: "person", title: "Developed by", name: "Balaji", badge: "Owner of the App",
                                  badgeSymbol: "crown.fill", url: ownerRepository)
                    creditInfoRow(symbol: "chevron.left.forwardslash.chevron.right", title: "Built with", detail: "SwiftUI · ChatGPT")
                    creditInfoRow(symbol: "square.3.layers.3d", title: "Design & UI", detail: "ChatGPT (by Owner)")
                    creditLinkRow(symbol: "heart", title: "Special Thanks", name: "Gideon Jacob",
                                  badge: "GitHub", badgeSymbol: "github", url: thanksRepository,
                                  detail: "For support, feedback and ideas.")
                }

                Spacer(minLength: 30)
                ZStack {
                    AboutWaveShape().fill(
                        LinearGradient(colors: [Color(hex: 0x35104F).opacity(0.05), Color(hex: 0x7D31C6).opacity(0.7)],
                                       startPoint: .top, endPoint: .bottom)
                    )
                    VStack(spacing: 5) {
                        HStack(spacing: 4) {
                            Image(systemName: "b.circle.fill").font(.system(size: 24, weight: .bold))
                            HStack(spacing: 0) {
                                Text("Budget").foregroundStyle(.white)
                                Text("OS").foregroundStyle(Color(hex: 0xD9A0FF))
                            }.font(.system(size: 23, weight: .bold, design: .rounded))
                        }
                        Text("Plan · Track · Grow").font(.system(size: 12, weight: .medium)).foregroundStyle(.white.opacity(0.82))
                    }
                    .padding(.top, 48)
                }
                .frame(height: 125)
                .frame(maxWidth: .infinity)
            }
            .padding(14)
        }
        .background(AppPalette.background)
        .navigationTitle("Credits")
    }

    private func creditInfoRow(symbol: String, title: String, detail: String) -> some View {
        HStack(spacing: 11) {
            Image(systemName: symbol).font(.system(size: 25, weight: .medium))
                .foregroundStyle(AppPalette.lavender).frame(width: 38)
            Rectangle().fill(AppPalette.lavender.opacity(0.7)).frame(width: 1, height: 40)
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.system(size: 13, weight: .bold)).foregroundStyle(AppPalette.text)
                Text(detail).font(.system(size: 11)).foregroundStyle(AppPalette.text.opacity(0.88))
            }
            Spacer(minLength: 0)
        }
        .padding(12)
        .background(AppPalette.card, in: RoundedRectangle(cornerRadius: 15))
        .overlay(RoundedRectangle(cornerRadius: 15).stroke(AppPalette.stroke, lineWidth: 1))
    }

    private func creditLinkRow(symbol: String, title: String, name: String, badge: String,
                               badgeSymbol: String, url: URL, detail: String? = nil) -> some View {
        Link(destination: url) {
            HStack(spacing: 11) {
                Image(systemName: symbol).font(.system(size: 25, weight: .medium))
                    .foregroundStyle(AppPalette.lavender).frame(width: 38)
                Rectangle().fill(AppPalette.lavender.opacity(0.7)).frame(width: 1, height: 42)
                VStack(alignment: .leading, spacing: 3) {
                    Text(title).font(.system(size: 13, weight: .bold)).foregroundStyle(AppPalette.text)
                    Text(name).font(.system(size: 11)).foregroundStyle(AppPalette.text.opacity(0.9))
                    if let detail {
                        Text(detail).font(.system(size: 9)).foregroundStyle(AppPalette.muted)
                    }
                }
                Spacer(minLength: 2)
                HStack(spacing: 5) {
                    Image(systemName: badgeSymbol == "github" ? "chevron.left.forwardslash.chevron.right" : badgeSymbol)
                        .font(.system(size: 10, weight: .bold))
                    Text(badge).font(.system(size: 9, weight: .bold))
                }
                .foregroundStyle(.white)
                .padding(.horizontal, 10).padding(.vertical, 7)
                .background(LinearGradient(colors: [Color(hex: 0xA33FE0), Color(hex: 0x6D26B7)],
                                           startPoint: .leading, endPoint: .trailing), in: Capsule())
                .overlay(Capsule().stroke(Color(hex: 0xD9A0FF).opacity(0.55), lineWidth: 1))
            }
            .padding(11)
            .background(AppPalette.card, in: RoundedRectangle(cornerRadius: 15))
            .overlay(RoundedRectangle(cornerRadius: 15).stroke(AppPalette.stroke, lineWidth: 1))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

private struct CreditsMedalArtwork: View {
    var body: some View {
        ZStack {
            HStack(spacing: 54) {
                laurelBranch
                    .rotationEffect(.degrees(-15))
                laurelBranch
                    .scaleEffect(x: -1, y: 1)
                    .rotationEffect(.degrees(15))
            }
            .offset(y: 7)

            VStack(spacing: -2) {
                MedalScallopShape()
                    .fill(LinearGradient(colors: [Color(hex: 0xF6B7FF), Color(hex: 0xA23DDF), Color(hex: 0x5A1E9B)],
                                         startPoint: .topLeading, endPoint: .bottomTrailing))
                    .overlay(MedalScallopShape().stroke(Color(hex: 0xE9A8FF), lineWidth: 1.3))
                    .frame(width: 114, height: 114)
                    .shadow(color: AppPalette.purple.opacity(0.65), radius: 15, y: 7)
                    .overlay {
                        Circle().fill(LinearGradient(colors: [Color(hex: 0x341050), Color(hex: 0x190B2C)],
                                                     startPoint: .topLeading, endPoint: .bottomTrailing))
                            .frame(width: 78, height: 78)
                            .overlay(Circle().stroke(Color(hex: 0xDDA0FF), lineWidth: 1.5))
                            .overlay {
                                Image(systemName: "b.circle.fill")
                                    .font(.system(size: 39, weight: .bold))
                                    .foregroundStyle(Color(hex: 0xF1C0FF))
                                    .shadow(color: AppPalette.purple, radius: 8)
                            }
                    }
                HStack(spacing: 15) {
                    Capsule().fill(LinearGradient(colors: [Color(hex: 0xB45AF0), Color(hex: 0x6424A8)],
                                                  startPoint: .top, endPoint: .bottom))
                        .frame(width: 22, height: 47).rotationEffect(.degrees(18))
                    Capsule().fill(LinearGradient(colors: [Color(hex: 0xB45AF0), Color(hex: 0x6424A8)],
                                                  startPoint: .top, endPoint: .bottom))
                        .frame(width: 22, height: 47).rotationEffect(.degrees(-18))
                }
                .offset(y: -6)
            }
        }
        .accessibilityLabel("BORA award emblem with laurel wreath")
    }

    private var laurelBranch: some View {
        ZStack {
            Path { path in
                path.move(to: CGPoint(x: 30, y: 142))
                path.addCurve(to: CGPoint(x: 16, y: 25), control1: CGPoint(x: -5, y: 98), control2: CGPoint(x: 1, y: 48))
            }
            .stroke(Color(hex: 0xC65AF1), style: StrokeStyle(lineWidth: 2.2, lineCap: .round))
            ForEach(0..<6, id: \.self) { index in
                Ellipse()
                    .fill(LinearGradient(colors: [Color(hex: 0xE99CFF), Color(hex: 0x9B3AD5)],
                                         startPoint: .topLeading, endPoint: .bottomTrailing))
                    .frame(width: 9, height: 21)
                    .rotationEffect(.degrees(index.isMultiple(of: 2) ? -32 : 32))
                    .offset(x: index.isMultiple(of: 2) ? -8 : 8, y: CGFloat(110 - index * 17))
            }
        }
        .frame(width: 40, height: 150)
        .shadow(color: AppPalette.purple.opacity(0.35), radius: 4)
    }
}

private struct MedalScallopShape: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        let center = CGPoint(x: rect.midX, y: rect.midY)
        let count = 48
        for index in 0...count {
            let angle = Double(index) * 2 * Double.pi / Double(count) - Double.pi / 2
            let radius = min(rect.width, rect.height) * (index.isMultiple(of: 2) ? 0.49 : 0.43)
            let point = CGPoint(x: center.x + CGFloat(cos(angle)) * radius,
                                y: center.y + CGFloat(sin(angle)) * radius)
            if index == 0 { path.move(to: point) } else { path.addLine(to: point) }
        }
        path.closeSubpath()
        return path
    }
}

private struct AboutWaveShape: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        path.move(to: CGPoint(x: 0, y: rect.height * 0.68))
        path.addCurve(to: CGPoint(x: rect.width, y: rect.height * 0.30),
                      control1: CGPoint(x: rect.width * 0.32, y: rect.height * 0.10),
                      control2: CGPoint(x: rect.width * 0.60, y: rect.height * 1.05))
        path.addLine(to: CGPoint(x: rect.width, y: rect.height))
        path.addLine(to: CGPoint(x: 0, y: rect.height))
        path.closeSubpath()
        return path
    }
}

enum BudgetTab: String, CaseIterable {
    case home = "Home", budget = "Budget", spending = "Spending", netWorth = "Net Worth"
    var symbol: String {
        switch self {
        case .home: "house"
        case .budget: "square.grid.2x2"
        case .spending: "chart.pie.fill"
        case .netWorth: "square.stack.3d.up.fill"
        }
    }
}

private struct BudgetOSSplashScreen: View {
    var body: some View {
        GeometryReader { proxy in
            Image("SplashScreen")
                .resizable()
                .scaledToFill()
                .frame(width: proxy.size.width, height: proxy.size.height)
                .clipped()
                .ignoresSafeArea()
        }
        .ignoresSafeArea()
        .accessibilityLabel("BORA splash screen")
    }
}

private struct BoraAmbientBackdrop: View {
    var body: some View {
        GeometryReader { proxy in
            ZStack(alignment: .top) {
                Color.black

                // Full-width horizontal blend: no off-screen ellipses, so neither edge is cut.
                LinearGradient(
                    stops: [
                        .init(color: Color(hex: 0x26C8F5).opacity(0.18), location: 0),
                        .init(color: Color(hex: 0x6954FF).opacity(0.18), location: 0.50),
                        .init(color: Color(hex: 0xEA43D5).opacity(0.18), location: 1)
                    ],
                    startPoint: .leading,
                    endPoint: .trailing
                )
                .frame(height: min(500, proxy.size.height * 0.44))
                .mask {
                    // Strongest at the status-bar edge; fades smoothly to transparent below.
                    LinearGradient(
                        stops: [
                            .init(color: .white, location: 0),
                            .init(color: .white.opacity(0.82), location: 0.24),
                            .init(color: .white.opacity(0.42), location: 0.58),
                            .init(color: .clear, location: 1)
                        ],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                }
                .frame(maxHeight: .infinity, alignment: .top)
                .allowsHitTesting(false)
            }
            .frame(width: proxy.size.width, height: proxy.size.height)
            .background(Color.black)
        }
    }
}

struct BudgetOSRootView: View {
    @EnvironmentObject private var store: BudgetStore
    @Environment(\.colorScheme) private var systemColorScheme
    @State private var tab: BudgetTab = .home
    @State private var previousTab: BudgetTab = .home
    @State private var tabTransitionEdge: Edge = .trailing
    @State private var sheet: NativeSheet?
    @State private var showMore = false
    @State private var showDashboardEditor = false
    @State private var showAccountSheet = false
    @State private var quickActionPressing = false
    @State private var quickActionSelectedIndex = 4
    @State private var quickActionHasMoved = false
    @State private var isLocked = false
    @State private var didApplyInitialLock = false
    @State private var showLaunchSplash = true
    @State private var enteredBackground = false
    @Environment(\.scenePhase) private var scenePhase
    @State private var backupDocument: BudgetBackupDocument?
    @State private var showingImporter = false
    @State private var showingExporter = false
    @State private var changeSyncTask: Task<Void, Never>?
    @Namespace private var dockNamespace
    @Namespace private var quickAddNamespace

    @EnvironmentObject private var drive: GoogleDriveService

    private var profileDisplayName: String {
        let profile = store.db["profile"] as? [String: Any] ?? [:]
        let value = (profile["name"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        return value.isEmpty ? "BORA" : value
    }

    var body: some View {
        Group {
            if store.onboardingComplete {
                ZStack {
                    BoraAmbientBackdrop().ignoresSafeArea()
                    VStack(spacing: 0) {
                        HStack(spacing: 13) {
                            Button { showAccountSheet = true } label: {
                                HStack(spacing: 7) {
                                    Group {
                                        if let profileURL = drive.photoURL {
                                            AsyncImage(url: profileURL) { image in
                                                image.resizable().scaledToFill()
                                            } placeholder: {
                                                Image(systemName: "person.crop.circle.fill")
                                                    .resizable().scaledToFit().foregroundStyle(AppPalette.lavender)
                                            }
                                        } else {
                                            Image(systemName: "person.crop.circle.fill")
                                                .resizable().scaledToFit().foregroundStyle(AppPalette.lavender)
                                        }
                                    }
                                    .frame(width: 36, height: 36)
                                    .clipShape(Circle())
                                    .overlay(Circle().stroke(AppPalette.lavender.opacity(0.28), lineWidth: 1))
                                    .overlay(alignment: .bottomTrailing) {
                                        if drive.isSignedIn {
                                            Text("G").font(.system(size: 9, weight: .heavy))
                                                .foregroundStyle(Color(hex: 0x4285F4))
                                                .frame(width: 16, height: 16)
                                                .background(.white, in: Circle())
                                                .overlay(Circle().stroke(AppPalette.background, lineWidth: 1))
                                                .offset(x: 3, y: 2)
                                        }
                                    }
                                    VStack(alignment: .leading, spacing: 3) {
                                        Text(profileDisplayName)
                                            .font(.system(size: 16, weight: .bold, design: .rounded))
                                            .lineLimit(1)
                                            .minimumScaleFactor(0.8)
                                        Text("PLAN · TRACK · GROW")
                                            .font(.system(size: 8, weight: .medium))
                                            .tracking(1.1)
                                            .lineLimit(1)
                                            .truncationMode(.middle)
                                            .frame(maxWidth: 112, alignment: .leading)
                                    }
                                }
                                .foregroundStyle(AppPalette.lavender)
                            }
                            .buttonStyle(.plain)
                            .sheet(isPresented: $showAccountSheet) {
                                BoraAccountSheet()
                                    .environmentObject(store)
                                    .environmentObject(drive)
                                    .presentationDetents([.large])
                                    .presentationDragIndicator(.visible)
                                    .presentationCornerRadius(28)
                                    .presentationBackground(AppPalette.background)
                            }
                            Spacer(minLength: 4)
                            Button { open(.notifications) } label: {
                                Image(systemName: "bell")
                                    .overlay(alignment: .topTrailing) {
                                        Circle().fill(AppPalette.purple).frame(width: 6, height: 6).offset(x: 1, y: -1)
                                    }
                            }
                            Button { open(.settings) } label: { Image(systemName: "gearshape") }
                            Button { showDashboardEditor = true } label: {
                                Image(systemName: "pencil")
                                    .font(.system(size: 15, weight: .semibold))
                                    .foregroundStyle(AppPalette.lavender)
                                    .frame(width: 36, height: 36)
                                    .background(AppPalette.card, in: RoundedRectangle(cornerRadius: 12))
                                    .overlay(RoundedRectangle(cornerRadius: 12).stroke(AppPalette.stroke, lineWidth: 1))
                            }
                            .buttonStyle(.plain)
                            .sheet(isPresented: $showDashboardEditor) {
                                DashboardCustomizationSheet()
                                    .environmentObject(store)
                                    .presentationDetents([.large])
                                    .presentationDragIndicator(.visible)
                                    .presentationCornerRadius(28)
                                    .presentationBackground(AppPalette.background)
                            }
                        }
                        .font(.system(size: 17, weight: .semibold))
                        .foregroundStyle(AppPalette.lavender)
                        .padding(.horizontal, 18)
                        .padding(.top, 8)
                        .padding(.bottom, 9)
                        .background(.clear)

                        // Keep tab screens mounted to preserve scroll position and local state.
                        // Directional spring slides keep the native tab navigation fluid.
                        GeometryReader { geometry in
                            ZStack {
                                DashboardScreen(onOpen: open, onRefresh: { await syncFromCloudIfEnabled() })
                                    .contentMargins(.bottom, 104, for: .scrollContent)
                                    .frame(width: geometry.size.width, height: geometry.size.height)
                                    .opacity(tab == .home || previousTab == .home ? 1 : 0)
                                    .offset(x: tabOffset(for: .home, width: geometry.size.width))
                                    .scaleEffect(tab == .home ? 1 : (previousTab == .home ? 0.985 : 0.995))
                                    .zIndex(tab == .home ? 2 : (previousTab == .home ? 1 : 0))
                                    .allowsHitTesting(tab == .home)
                                    .accessibilityHidden(tab != .home)

                                BudgetScreen(onAdd: { sheet = .category }, onEdit: { sheet = .editCategory($0) }, onRefresh: { await syncFromCloudIfEnabled() })
                                    .contentMargins(.bottom, 104, for: .scrollContent)
                                    .frame(width: geometry.size.width, height: geometry.size.height)
                                    .opacity(tab == .budget || previousTab == .budget ? 1 : 0)
                                    .offset(x: tabOffset(for: .budget, width: geometry.size.width))
                                    .scaleEffect(tab == .budget ? 1 : (previousTab == .budget ? 0.985 : 0.995))
                                    .zIndex(tab == .budget ? 2 : (previousTab == .budget ? 1 : 0))
                                    .allowsHitTesting(tab == .budget)
                                    .accessibilityHidden(tab != .budget)

                                SpendingScreen(onRefresh: { await syncFromCloudIfEnabled() })
                                    .contentMargins(.bottom, 104, for: .scrollContent)
                                    .frame(width: geometry.size.width, height: geometry.size.height)
                                    .opacity(tab == .spending || previousTab == .spending ? 1 : 0)
                                    .offset(x: tabOffset(for: .spending, width: geometry.size.width))
                                    .scaleEffect(tab == .spending ? 1 : (previousTab == .spending ? 0.985 : 0.995))
                                    .zIndex(tab == .spending ? 2 : (previousTab == .spending ? 1 : 0))
                                    .allowsHitTesting(tab == .spending)
                                    .accessibilityHidden(tab != .spending)

                                NetWorthScreen(onAddAsset: { sheet = .asset }, onAddLiability: { sheet = .liability }, onManageHoldings: { sheet = .destination(.accountsHoldings) }, onRefresh: { await syncFromCloudIfEnabled() })
                                    .contentMargins(.bottom, 104, for: .scrollContent)
                                    .frame(width: geometry.size.width, height: geometry.size.height)
                                    .opacity(tab == .netWorth || previousTab == .netWorth ? 1 : 0)
                                    .offset(x: tabOffset(for: .netWorth, width: geometry.size.width))
                                    .scaleEffect(tab == .netWorth ? 1 : (previousTab == .netWorth ? 0.985 : 0.995))
                                    .zIndex(tab == .netWorth ? 2 : (previousTab == .netWorth ? 1 : 0))
                                    .allowsHitTesting(tab == .netWorth)
                                    .accessibilityHidden(tab != .netWorth)
                            }
                            .frame(width: geometry.size.width, height: geometry.size.height)
                            .clipped()
                            .animation(.spring(response: 0.52, dampingFraction: 0.86, blendDuration: 0.18), value: tab)
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .overlay(alignment: .bottom) {
                            let dockFadeColor = AppPalette.isLightTheme ? AppPalette.background : Color.black
                            ZStack {
                                BottomDockBlur(style: AppPalette.isLightTheme ? .systemUltraThinMaterialLight : .systemUltraThinMaterialDark)
                                    .opacity(0.54)
                                LinearGradient(
                                    stops: [
                                        .init(color: .clear, location: 0),
                                        .init(color: dockFadeColor.opacity(0.18), location: 0.34),
                                        .init(color: dockFadeColor.opacity(0.72), location: 0.76),
                                        .init(color: dockFadeColor, location: 1)
                                    ],
                                    startPoint: .top,
                                    endPoint: .bottom
                                )
                            }
                            .frame(height: 230)
                            .mask {
                                LinearGradient(
                                    stops: [
                                        .init(color: .clear, location: 0),
                                        .init(color: .white.opacity(0.16), location: 0.18),
                                        .init(color: .white.opacity(0.72), location: 0.64),
                                        .init(color: .white, location: 1)
                                    ],
                                    startPoint: .top,
                                    endPoint: .bottom
                                )
                            }
                            .ignoresSafeArea(edges: .bottom)
                            .allowsHitTesting(false)
                        }
                        .overlay(alignment: .bottom) {
                            bottomDock
                                // Keep the dock visually close to the screen edge without crowding the home indicator.
                                .padding(.bottom, 3)
                        }
                    }
                }
            } else {
                OnboardingFlowScreen()
                    .environmentObject(store)
                    .environmentObject(drive)
            }
        }
        .sheet(item: $sheet) { item in
            NativeFormSheet(kind: item)
                .environmentObject(store)
                .environmentObject(drive)
                .presentationDetents([.large])
                .presentationDragIndicator(.visible)
                .presentationCornerRadius(28)
                .presentationBackground(AppPalette.background)
        }
        .sheet(isPresented: $showMore) {
            MoreFeaturesScreen(
                onOpen: open,
                onImport: { showingImporter = true },
                onExport: {
                    backupDocument = BudgetBackupDocument(data: store.backupData() ?? Data())
                    showingExporter = true
                }
            )
            .environmentObject(store)
            .environmentObject(drive)
            .presentationDetents([.large])
        }
        .fileImporter(isPresented: $showingImporter, allowedContentTypes: [.json]) { result in
            do {
                let url = try result.get()
                let data = try readImportedBackup(from: url)
                try store.restore(data)
                store.alertMessage = "BORA backup imported successfully."
            } catch {
                store.alertMessage = "Import failed: \(error.localizedDescription)"
            }
            store.showingAlert = true
        }
        .fileExporter(isPresented: $showingExporter, document: backupDocument ?? BudgetBackupDocument(data: Data()), contentType: .json, defaultFilename: "BORA-Backup") { _ in
            backupDocument = nil
        }
        .alert("BORA", isPresented: $store.showingAlert) { Button("OK", role: .cancel) {} } message: { Text(store.alertMessage ?? "") }
        .overlay {
            if showLaunchSplash {
                BudgetOSSplashScreen()
                    .transition(.opacity)
                    .zIndex(10)
            }
        }
        .task {
            try? await Task.sleep(for: .seconds(1.35))
            withAnimation(.easeOut(duration: 0.28)) { showLaunchSplash = false }
            if drive.isSignedIn {
                await syncFromCloudIfEnabled()
            }
        }
        .overlay {
            if isLocked {
                ZStack {
                    AppPalette.background.ignoresSafeArea()
                    VStack(spacing: 14) {
                        Image("logo").resizable().scaledToFit().frame(width: 84, height: 84)
                            .clipShape(RoundedRectangle(cornerRadius: 22))
                        Text("BORA is locked").font(.system(size: 22, weight: .bold))
                        Text("Verify your identity to continue.").font(.system(size: 12)).foregroundStyle(AppPalette.muted)
                        Button {
                            authenticateToUnlock()
                        } label: {
                            Label("Unlock with Face ID or Passcode", systemImage: "lock.fill")
                                .font(.system(size: 15, weight: .semibold))
                                .frame(maxWidth: .infinity).padding(.vertical, 13)
                        }
                        .buttonStyle(.borderedProminent).tint(AppPalette.purple)
                    }.padding(24)
                }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .boraBankSMSImported)) { _ in
            store.reloadFromPersistence(markPendingSync: true)
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { store.reloadFromPersistence(markPendingSync: false) }
        }
        .onReceive(NotificationCenter.default.publisher(for: .budgetOSRequestEditEntry)) { notification in
            if let id = notification.object as? String {
                sheet = .editEntry(id)
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .budgetOSRequestEditLoan)) { notification in
            if let id = notification.object as? String {
                sheet = .editLoan(id)
            }
        }
        .onAppear {
            if store.themeMode == "system" {
                UserDefaults.standard.set(systemColorScheme == .light, forKey: "budgetos.systemIsLight")
            }
            guard !didApplyInitialLock else { return }
            didApplyInitialLock = true
            if store.appLockEnabled { isLocked = true }
        }
        .onChange(of: systemColorScheme) { _, scheme in
            if store.themeMode == "system" {
                UserDefaults.standard.set(scheme == .light, forKey: "budgetos.systemIsLight")
            }
        }
        .onChange(of: scenePhase) { _, phase in
            // Face ID / passcode presentation can make the scene inactive.
            // Only relock after the app genuinely entered the background.
            if phase == .background {
                enteredBackground = true
                changeSyncTask?.cancel()
                changeSyncTask = nil
            } else if phase == .active {
                store.processDueScheduledEntries()
                let latestSettings = store.db["settings"] as? [String: Any] ?? [:]
                BoraNotificationCenter.shared.refreshAll(
                    settings: latestSettings,
                    categories: store.categories,
                    recurring: store.recurring
                )
                if enteredBackground && store.appLockEnabled { isLocked = true }
                enteredBackground = false
            }
        }
        .onChange(of: store.syncRevision) { _, _ in
            let settings = store.db["settings"] as? [String: Any] ?? [:]
            guard settings["dataSyncEnabled"] as? Bool ?? true else { return }
            UserDefaults.standard.set(true, forKey: "bora.pendingLocalChanges")
            changeSyncTask?.cancel()
            guard drive.isSignedIn else { return }
            changeSyncTask = Task {
                try? await Task.sleep(for: .milliseconds(800))
                guard !Task.isCancelled else { return }
                await drive.backup(store: store)
            }
        }
        .onChange(of: drive.isSignedIn) { _, connected in
            guard connected else { return }
            Task {
                // Let the interactive sign-in/Keychain restore finish before starting Drive sync.
                await Task.yield()
                await syncFromCloudIfEnabled()
            }
        }
        .onChange(of: tab) { _, newTab in
            // Keep the outgoing screen mounted until the directional spring slide finishes.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.58) {
                if tab == newTab { previousTab = newTab }
            }
        }
    }

    private func syncFromCloudIfEnabled() async {
        let settings = store.db["settings"] as? [String: Any] ?? [:]
        guard settings["dataSyncEnabled"] as? Bool ?? true else {
            drive.statusMessage = "Data Sync is turned off in Settings."
            return
        }
        if UserDefaults.standard.bool(forKey: "bora.pendingLocalChanges") {
            await drive.backup(store: store)
        } else {
            await drive.syncFromCloud(store: store)
        }
    }

    private func authenticateToUnlock() {
        let context = LAContext()
        var error: NSError?
        guard context.canEvaluatePolicy(.deviceOwnerAuthentication, error: &error) else {
            isLocked = false
            store.setSetting("appLockEnabled", value: false)
            store.alertMessage = (error?.localizedDescription ?? "Device authentication is unavailable.") + " App Lock was disabled so you are not locked out."
            store.showingAlert = true
            return
        }
        context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: "Unlock BORA") { success, _ in
            DispatchQueue.main.async { isLocked = !success }
        }
    }

    private var bottomDock: some View {
        GlassEffectContainer(spacing: 18) {
            HStack(spacing: 11) {
                GeometryReader { geometry in
                    HStack(spacing: 2) {
                        ForEach(BudgetTab.allCases, id: \.self) { item in
                            dockButton(item)
                        }
                    }
                    .padding(5)
                    .background {
                        Capsule().fill(AppPalette.purple.opacity(AppPalette.isLightTheme ? 0.045 : 0.075))
                    }
                    .glassEffect(.regular.tint(Color.gray.opacity(0.10)).interactive(), in: Capsule())
                    .contentShape(Capsule())
                    .simultaneousGesture(
                        DragGesture(minimumDistance: 8)
                            .onChanged { value in
                                let slotWidth = geometry.size.width / CGFloat(BudgetTab.allCases.count)
                                guard slotWidth > 0 else { return }
                                let rawIndex = Int(value.location.x / slotWidth)
                                let index = min(max(rawIndex, 0), BudgetTab.allCases.count - 1)
                                let destination = BudgetTab.allCases[index]
                                if tab != destination {
                                    previousTab = tab
                                    tabTransitionEdge = tabOrder(destination) > tabOrder(tab) ? .trailing : .leading
                                    withAnimation(.spring(response: 0.58, dampingFraction: 0.94, blendDuration: 0.2)) {
                                        tab = destination
                                    }
                                    UISelectionFeedbackGenerator().selectionChanged()
                                }
                            }
                    )
                }
                .frame(height: 66)

                Button {
                    if !quickActionPressing {
                        openQuickAction(1)
                    }
                } label: {
                    Image(systemName: "plus")
                        .font(.system(size: 25, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(width: 49, height: 49)
                        .background {
                            Circle()
                                .fill(LinearGradient(colors: [AppPalette.purple, Color(hex: 0xA72CFF), Color(hex: 0xE34BBE)],
                                                     startPoint: .topLeading, endPoint: .bottomTrailing))
                                .matchedGeometryEffect(id: "bora.quick.add.liquid.surface", in: quickAddNamespace)
                        }
                        .shadow(color: AppPalette.purple.opacity(0.42), radius: 15, y: 5)
                        .glassEffect(.regular.tint(AppPalette.purple.opacity(0.2)).interactive(), in: Circle())
                        .overlay(alignment: .bottomTrailing) {
                            if quickActionPressing {
                                QuickAddIconRail(selectedIndex: quickActionSelectedIndex, showSelectedName: quickActionHasMoved)
                                    .frame(width: 49, alignment: .trailing)
                                    // Anchor the last action to the plus button itself,
                                    // so the rail always expands vertically above it.
                                    .offset(y: -57)
                                    .transition(.scale(scale: 0.88, anchor: .bottomTrailing).combined(with: .opacity))
                                    .zIndex(45)
                                    .allowsHitTesting(false)
                            }
                        }
                }
                .buttonStyle(.plain)
                .simultaneousGesture(
                    LongPressGesture(minimumDuration: 0.12)
                        .sequenced(before: DragGesture(minimumDistance: 0, coordinateSpace: .local))
                        .onChanged { value in
                            guard case .second(true, let drag) = value, let drag else { return }
                            if !quickActionPressing {
                                quickActionHasMoved = false
                                UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                            }
                            if abs(drag.translation.height) > 12 {
                                quickActionHasMoved = true
                            }
                            let index = Int(round(4 + (drag.translation.height + 95) / 53))
                            quickActionSelectedIndex = min(max(index, 0), 4)
                            withAnimation(.spring(response: 0.28, dampingFraction: 0.78)) {
                                quickActionPressing = true
                            }
                        }
                        .onEnded { value in
                            guard case .second(true, let drag) = value, let drag else {
                                quickActionPressing = false
                                quickActionHasMoved = false
                                return
                            }
                            let index = min(max(Int(round(4 + (drag.translation.height + 95) / 53)), 0), 4)
                            quickActionPressing = false
                            quickActionHasMoved = false
                            openQuickAction(index)
                        }
                )
                .accessibilityLabel("Hold and drag upward to choose an action.")
            }
            .padding(.horizontal, 12)
            .padding(.top, 7)
            .padding(.bottom, 5)
        }
    }



    private func dockButton(_ value: BudgetTab) -> some View {
        Button {
            if tab != value {
                UISelectionFeedbackGenerator().selectionChanged()
                previousTab = tab
                tabTransitionEdge = tabOrder(value) > tabOrder(tab) ? .trailing : .leading
            }
            withAnimation(.spring(response: 0.58, dampingFraction: 0.94, blendDuration: 0.2)) { tab = value }
        } label: {
            VStack(spacing: 5) {
                Image(systemName: value.symbol).font(.system(size: 20, weight: .semibold))
                Text(value.rawValue).font(.system(size: 10, weight: .medium)).lineLimit(1)
            }
            .foregroundStyle(tab == value ? AppPalette.lavender : AppPalette.muted)
            .frame(maxWidth: .infinity)
            .frame(height: 56)
            .background {
                if tab == value {
                    Capsule()
                        .fill(AppPalette.purple.opacity(0.12))
                        .glassEffect(.regular.tint(AppPalette.purple.opacity(0.18)).interactive(), in: Capsule())
                        .matchedGeometryEffect(id: "bora.selected.tab", in: dockNamespace)
                }
            }
        }
        .buttonStyle(.plain)
    }


    private func openQuickAction(_ index: Int) {
        let actions: [NativeSheet] = [.income, .expense, .category, .bill, .destination(.accountsHoldings)]
        guard actions.indices.contains(index) else { return }
        UISelectionFeedbackGenerator().selectionChanged()
        sheet = actions[index]
    }

    private func tabOffset(for screen: BudgetTab, width: CGFloat) -> CGFloat {
        if screen == tab { return 0 }
        if screen == previousTab {
            return tabTransitionEdge == .trailing ? -width : width
        }
        return tabOrder(screen) > tabOrder(tab) ? width : -width
    }

    private func tabOrder(_ value: BudgetTab) -> Int {
        switch value {
        case .home: 0
        case .budget: 1
        case .spending: 2
        case .netWorth: 3
        }
    }

    private func open(_ destination: NativeDestination) {
        showMore = false
        let destinationTab: BudgetTab? = {
            switch destination {
            case .home: .home
            case .budget: .budget
            case .spending: .spending
            case .netWorth: .netWorth
            default: nil
            }
        }()
        if let destinationTab, destinationTab != tab {
            previousTab = tab
            tabTransitionEdge = tabOrder(destinationTab) > tabOrder(tab) ? .trailing : .leading
        }
        switch destination {
        case .home, .budget, .spending, .netWorth:
            withAnimation(.easeInOut(duration: 0.30)) {
                switch destination {
                case .home: tab = .home
                case .budget: tab = .budget
                case .spending: tab = .spending
                case .netWorth: tab = .netWorth
                default: break
                }
            }
        default: sheet = .destination(destination)
        }
    }
}

enum NativeDestination: String, CaseIterable, Identifiable {
    case home = "Home", budget = "Budget", spending = "Spending", netWorth = "Net Worth"
    case emi = "EMI Tracker", bora = "Bora AI", insights = "Insights", settings = "Settings", notifications = "Notifications", appearance = "Appearance", goals = "Savings Goals", recurring = "Recurring Payments", cards = "Payment Cards", coach = "Budget Coach", accountsHoldings = "Accounts & Holdings"
    var id: String { rawValue }
    var symbol: String {
        switch self {
        case .home: "house.fill"
        case .budget: "square.grid.2x2.fill"
        case .spending: "chart.pie.fill"
        case .netWorth: "diamond.fill"
        case .emi: "calendar.badge.clock"
        case .bora: "sparkles"
        case .insights: "lightbulb"
        case .settings: "gearshape"
        case .notifications: "bell"
        case .appearance: "paintpalette"
        case .goals: "target"
        case .recurring: "repeat"
        case .cards: "creditcard"
        case .coach: "chart.bar.doc.horizontal"
        case .accountsHoldings: "rectangle.stack.fill"
        }
    }
}

extension Notification.Name {
    static let budgetOSRequestEditEntry = Notification.Name("budgetOSRequestEditEntry")
    static let budgetOSRequestEditLoan = Notification.Name("budgetOSRequestEditLoan")
    static let budgetOSNetworkAvailable = Notification.Name("budgetOSNetworkAvailable")
}

enum NativeSheet: Identifiable, Equatable {
    case transaction, income, expense, category, loan, bill, asset, liability
    case editCategory(String)
    case editEntry(String)
    case editLoan(String)
    case destination(NativeDestination)
    var id: String {
        switch self {
        case .transaction: "transaction"
        case .income: "income"
        case .expense: "expense"
        case .category: "category"
        case .loan: "loan"
        case .bill: "bill"
        case .asset: "asset"
        case .liability: "liability"
        case .editCategory(let id): "edit-category-\(id)"
        case .editEntry(let id): "edit-entry-\(id)"
        case .editLoan(let id): "edit-loan-\(id)"
        case .destination(let d): d.rawValue
        }
    }
}


private struct MonthlySpendBar: Identifiable {
    let label: String
    let amount: Double
    let selected: Bool
    var id: String { label }
}

private struct TopSpendItem: Identifiable {
    let name: String
    let icon: String
    let amount: Double
    let share: Double
    var id: String { name }
}

private enum DashboardDetailKind: String, Identifiable {
    case commitments, monthlyOut
    var id: String { rawValue }
}

struct DashboardScreen: View {
    @EnvironmentObject private var store: BudgetStore
    @Environment(\.openURL) private var openURL
    @AppStorage("budgetos.hideIncomeValue") private var hideIncomeValue = false
    @AppStorage("budgetos.hideRemainingValue") private var hideRemainingValue = false
    let onOpen: (NativeDestination) -> Void
    let onRefresh: () async -> Void
    @State private var comparison = "This Month"
    @State private var detailSheet: DashboardDetailKind?
    @State private var balanceCardIsPressed = false
    @State private var balanceCardDrag = CGSize.zero
    @State private var balanceCardLongPressTriggered = false
    @AppStorage("bora.voice.manualActivationNonce") private var manualActivationNonce = 0

    private var expenseCategories: [[String: Any]] {
        store.categories.filter { ($0["kind"] as? String ?? "expense") == "expense" }
    }
    private var fixedCategories: [[String: Any]] {
        expenseCategories.filter { ($0["fixedEnabled"] as? Bool) == true || ($0["group"] as? String) == "fixed" }
    }
    private var monthlyOutCategories: [[String: Any]] {
        expenseCategories.filter { ($0["fixedEnabled"] as? Bool) != true && ($0["group"] as? String) != "fixed" }
    }
    private var fixedCommitmentTotal: Double {
        let loanTotal = store.loans.reduce(0) { $0 + number($1["emi"]) }
        let categoryTotal = fixedCategories.reduce(0) { $0 + store.budgetAmount(for: $1) }
        return loanTotal + categoryTotal
    }
    private var monthlyOutBudget: Double {
        monthlyOutCategories.reduce(0) { $0 + store.budgetAmount(for: $1) }
    }
    private var budgetBalance: Double { fixedCommitmentTotal + monthlyOutBudget }
    private var remaining: Double { store.monthlyIncome - store.expenses }
    private var allocatedBudget: Double {
        expenseCategories.reduce(0) { $0 + store.budgetAmount(for: $1) }
    }
    private var budgetHealth: Double {
        guard allocatedBudget > 0 else { return 100 }
        return max(0, min(100, 100 - (store.expenses / allocatedBudget * 100)))
    }
    private var previousMonthSpent: Double {
        guard let prior = Calendar.current.date(byAdding: .month, value: -1, to: store.selectedMonth) else { return 0 }
        let parts = Calendar.current.dateComponents([.year, .month], from: prior)
        let key = String(format: "%04d-%02d", parts.year ?? 0, parts.month ?? 1)
        return store.entries.filter { (($0["date"] as? String) ?? "").hasPrefix(key) && ($0["type"] as? String) == "expense" }
            .reduce(0) { $0 + number($1["amount"]) }
    }
    private var monthBars: [MonthlySpendBar] {
        (0..<6).reversed().compactMap { offset in
            guard let date = Calendar.current.date(byAdding: .month, value: -offset, to: store.selectedMonth) else { return nil }
            let parts = Calendar.current.dateComponents([.year, .month], from: date)
            let key = String(format: "%04d-%02d", parts.year ?? 0, parts.month ?? 1)
            let total = store.entries.filter { (($0["date"] as? String) ?? "").hasPrefix(key) && ($0["type"] as? String) == "expense" }
                .reduce(0) { $0 + number($1["amount"]) }
            return MonthlySpendBar(label: date.formatted(.dateTime.month(.abbreviated)), amount: total, selected: offset == 0)
        }
    }
    private var topExpenses: [TopSpendItem] {
        let grouped = Dictionary(grouping: store.monthEntries.filter { ($0["type"] as? String) == "expense" },
                                 by: { ($0["category"] as? String) ?? "Other" })
        let items = grouped.map { name, rows in
            TopSpendItem(name: name,
                         icon: store.categories.first(where: { ($0["name"] as? String) == name }).flatMap { $0["icon"] as? String } ?? "💸",
                         amount: rows.reduce(0) { $0 + number($1["amount"]) },
                         share: store.expenses > 0 ? rows.reduce(0) { $0 + number($1["amount"]) } / store.expenses : 0)
        }
        return items.sorted { $0.amount > $1.amount }.prefix(3).map { $0 }
    }
    private var latestEntries: [[String: Any]] {
        Array(store.monthEntries.sorted { (($0["date"] as? String) ?? "") > (($1["date"] as? String) ?? "") }.prefix(3))
    }

    var body: some View {
        CloudRefreshableScrollView(onRefresh: onRefresh) {
            VStack(alignment: .leading, spacing: 14) {
                titleRow
                balanceCard
                quickMetrics
                assistantLinks
                monthlySpendingCard
                HStack(alignment: .top, spacing: 10) {
                    topExpensesCard
                    budgetHealthCard
                }
                recentActivityCard
            }
            .padding(.horizontal, 16).padding(.top, 15).padding(.bottom, 26)
        }
        .sheet(item: $detailSheet) { kind in
            DashboardBreakdownSheet(kind: kind)
                .environmentObject(store)
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
                .presentationCornerRadius(30)
                .presentationBackground(AppPalette.background)
        }
    }

    private var titleRow: some View {
        HStack(alignment: .center) {
            VStack(alignment: .leading, spacing: 3) {
                Text("Good day 👋").font(.system(size: 13, weight: .semibold)).foregroundStyle(AppPalette.muted)
                Text("Your Finances").font(.system(size: 27, weight: .bold, design: .rounded)).foregroundStyle(AppPalette.text)
            }
            Spacer()
            monthMenu
        }
    }

    private var monthMenu: some View {
        Menu {
            ForEach(-6...6, id: \.self) { offset in
                let date = Calendar.current.date(byAdding: .month, value: offset, to: Date()) ?? Date()
                Button {
                    withAnimation(.smooth(duration: 0.35)) { store.selectedMonth = date }
                } label: { Text(date.formatted(.dateTime.month(.abbreviated).year())) }
            }
        } label: {
            HStack(spacing: 7) {
                Text(store.selectedMonth.formatted(.dateTime.month(.abbreviated).year()))
                Image(systemName: "chevron.down").font(.system(size: 10, weight: .bold))
            }
            .font(.system(size: 12, weight: .semibold)).foregroundStyle(AppPalette.text)
            .padding(.horizontal, 14).padding(.vertical, 10)
            .background(AppPalette.card.opacity(0.85), in: Capsule())
            .overlay(Capsule().stroke(AppPalette.stroke, lineWidth: 1))
            .glassEffect(.regular.tint(AppPalette.purple.opacity(0.08)), in: Capsule())
        }
    }

    private var balanceCardBackground: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 28, style: .continuous).fill(.ultraThinMaterial)
            RoundedRectangle(cornerRadius: 28, style: .continuous)
                .fill(LinearGradient(
                    colors: [
                        Color(hex: 0x253044).opacity(0.72),
                        Color(hex: 0x171B35).opacity(0.70),
                        Color(hex: 0x29152F).opacity(0.76)
                    ],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                ))
            BoraCardAmbientVoice()
                .clipShape(RoundedRectangle(cornerRadius: 28, style: .continuous))
                .allowsHitTesting(false)
            balanceCardGlow
        }
        .clipShape(RoundedRectangle(cornerRadius: 28, style: .continuous))
    }

    private var balanceCardGlow: some View {
        ZStack {
            Ellipse().fill(Color(hex: 0x26C8F5).opacity(0.55))
                .frame(width: 205, height: 125).blur(radius: 48).offset(x: -140, y: 42)
            Ellipse().fill(Color(hex: 0x6954FF).opacity(0.62))
                .frame(width: 225, height: 125).blur(radius: 52).offset(x: 10, y: 16)
            Ellipse().fill(Color(hex: 0xEA43D5).opacity(0.58))
                .frame(width: 190, height: 118).blur(radius: 48).offset(x: 142, y: 46)
            Ellipse().fill(Color.white.opacity(0.14))
                .frame(width: 260, height: 55).blur(radius: 38).offset(x: 0, y: -56)
        }
    }

    private var balanceCard: some View {
        VStack(alignment: .leading, spacing: 13) {
            HStack {
                Text("Remaining Balance").font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.88))
                Spacer()
                Button {
                    withAnimation(.spring(response: 0.38, dampingFraction: 0.72)) {
                        hideRemainingValue.toggle()
                    }
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                } label: {
                    Image(systemName: hideRemainingValue ? "eye.slash" : "eye")
                        .font(.system(size: 17, weight: .medium))
                        .foregroundStyle(.white)
                        .frame(width: 36, height: 36)
                        .background(.white.opacity(0.13), in: Circle())
                        .contentTransition(.symbolEffect(.replace))
                }
                .buttonStyle(.plain)
                .accessibilityLabel(hideRemainingValue ? "Reveal remaining balance" : "Hide remaining balance")
            }
            AnimatedMoneyText(amount: remaining, hidden: hideRemainingValue, fontSize: 36, color: .white)
                .font(.system(size: 36, weight: .bold, design: .rounded)).foregroundStyle(.white)
                .lineLimit(1).minimumScaleFactor(0.72)
            HStack(spacing: 8) {
                Label("Spent \(money(store.expenses))", systemImage: "arrow.down.right")
                Spacer(minLength: 4)
                Rectangle().fill(.white.opacity(0.4)).frame(width: 1, height: 15)
                Spacer(minLength: 4)
                Label("Budget balance \(money(budgetBalance))", systemImage: "arrow.up.right")
            }.font(.system(size: 10, weight: .semibold)).foregroundStyle(.white.opacity(0.92))
        }
        .padding(.horizontal, 20).padding(.vertical, 16).frame(maxWidth: .infinity, alignment: .leading)
        .background { balanceCardBackground }
        .overlay(RoundedRectangle(cornerRadius: 28, style: .continuous)
            .stroke(LinearGradient(colors: [.white.opacity(0.62), .white.opacity(0.12), .white.opacity(0.48)],
                                   startPoint: .topLeading, endPoint: .bottomTrailing), lineWidth: 1))
        // A full-card native Liquid Glass layer, matching the selected dock surface.
        .glassEffect(
            .regular.tint(Color(hex: 0x8A75FF).opacity(0.12)).interactive(),
            in: RoundedRectangle(cornerRadius: 28, style: .continuous)
        )
        // Gentle elastic response while the card is held and dragged.
        .scaleEffect(
            x: balanceCardIsPressed ? 1.008 : 1,
            y: balanceCardIsPressed ? 0.992 : 1
        )
        .offset(x: balanceCardDrag.width * 0.10, y: balanceCardDrag.height * 0.10)
        .rotation3DEffect(
            .degrees(Double(balanceCardDrag.width) * 0.035),
            axis: (x: 0, y: 1, z: 0),
            perspective: 0.65
        )
        .rotation3DEffect(
            .degrees(Double(balanceCardDrag.height) * -0.025),
            axis: (x: 1, y: 0, z: 0),
            perspective: 0.65
        )
        .animation(.spring(response: 0.30, dampingFraction: 0.58, blendDuration: 0.16), value: balanceCardDrag)
        .animation(.spring(response: 0.26, dampingFraction: 0.62), value: balanceCardIsPressed)
        .simultaneousGesture(
            LongPressGesture(minimumDuration: 0.12)
                .sequenced(before: DragGesture(minimumDistance: 0, coordinateSpace: .local))
                .onChanged { value in
                    guard case .second(true, let drag) = value, let drag else { return }
                    if !balanceCardLongPressTriggered {
                        balanceCardLongPressTriggered = true
                        manualActivationNonce += 1
                        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                    }
                    balanceCardIsPressed = true
                    balanceCardDrag = CGSize(
                        width: min(max(drag.translation.width, -28), 28),
                        height: min(max(drag.translation.height, -24), 24)
                    )
                }
                .onEnded { _ in
                    balanceCardLongPressTriggered = false
                    withAnimation(.spring(response: 0.42, dampingFraction: 0.46, blendDuration: 0.18)) {
                        balanceCardIsPressed = false
                        balanceCardDrag = .zero
                    }
                }
        )
        .shadow(color: Color(hex: 0x805BFF).opacity(0.20), radius: 22, y: 9)
    }

    private var quickMetrics: some View {
        HStack(spacing: 8) {
            dashboardMetric("Income", money(store.monthlyIncome), "wallet.pass.fill", AppPalette.green) {
                hideIncomeValue.toggle()
            }
            dashboardMetric("Spent", money(store.expenses), "arrow.up.right", AppPalette.pink) {}
            dashboardMetric("Commitments", money(fixedCommitmentTotal), "square.stack.3d.up.fill", AppPalette.purple) {
                detailSheet = .commitments
            }
            dashboardMetric("Monthly Out", money(monthlyOutBudget), "calendar", Color(hex: 0x43BFF0)) {
                detailSheet = .monthlyOut
            }
        }
    }

    private func dashboardMetric(_ title: String, _ amount: String, _ symbol: String, _ tint: Color, action: @escaping () -> Void) -> some View {
        Button {
            if title == "Income" {
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
            }
            action()
        } label: {
            VStack(spacing: 7) {
                Image(systemName: symbol).font(.system(size: 16, weight: .semibold)).foregroundStyle(tint)
                    .frame(width: 29, height: 29).background(tint.opacity(0.15), in: RoundedRectangle(cornerRadius: 10))
                Text(title).font(.system(size: 10, weight: .medium)).foregroundStyle(AppPalette.text)
                    .lineLimit(1).minimumScaleFactor(0.7)
                Text(title == "Income" && hideIncomeValue ? "••••" : amount)
                    .font(.system(size: 14, weight: .bold, design: .rounded)).foregroundStyle(AppPalette.text)
                    .lineLimit(1).minimumScaleFactor(0.65)
            }
            .frame(maxWidth: .infinity).frame(height: 84)
            .padding(.horizontal, 4)
            .background(AppPalette.card.opacity(0.78), in: RoundedRectangle(cornerRadius: 22, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 22).stroke(AppPalette.stroke, lineWidth: 1))
            .glassEffect(.regular.tint(tint.opacity(0.09)), in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        }.buttonStyle(.plain)
    }

    private var assistantLinks: some View {
        HStack(spacing: 0) {
            Button { openURL(URL(string: "https://gemini.google.com/app")!) } label: {
                HStack(spacing: 11) {
                    Image(systemName: "sparkles").font(.system(size: 24, weight: .medium))
                        .foregroundStyle(AppPalette.lavender)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Budget with").font(.system(size: 12, weight: .semibold)).foregroundStyle(AppPalette.text)
                        Text("Gemini").font(.system(size: 17, weight: .bold)).foregroundStyle(AppPalette.purple)
                    }
                    Spacer(minLength: 0)
                    Image(systemName: "chevron.right").font(.system(size: 11, weight: .bold)).foregroundStyle(AppPalette.muted)
                }.padding(13).contentShape(Rectangle())
            }.buttonStyle(.plain)
            Rectangle().fill(AppPalette.stroke).frame(width: 1, height: 47)
            Button { onOpen(.bora) } label: {
                HStack(spacing: 11) {
                    Image(systemName: "square.stack.3d.up.fill").font(.system(size: 23, weight: .semibold)).foregroundStyle(AppPalette.purple)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Bora AI").font(.system(size: 14, weight: .bold)).foregroundStyle(AppPalette.text)
                        Text("Local AI").font(.system(size: 10)).foregroundStyle(AppPalette.muted)
                    }
                    Spacer(minLength: 0)
                    Image(systemName: "chevron.right").font(.system(size: 11, weight: .bold)).foregroundStyle(AppPalette.muted)
                }.padding(13).contentShape(Rectangle())
            }.buttonStyle(.plain)
        }
        .background(AppPalette.card.opacity(0.76), in: RoundedRectangle(cornerRadius: 21, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 21).stroke(AppPalette.stroke, lineWidth: 1))
        .glassEffect(.regular.tint(AppPalette.purple.opacity(0.08)), in: RoundedRectangle(cornerRadius: 21, style: .continuous))
    }

    private var monthlySpendingCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Label("Monthly Spending", systemImage: "chart.bar.fill")
                    .font(.system(size: 14, weight: .bold)).foregroundStyle(AppPalette.text)
                Spacer(minLength: 4)
                ShiftTabBar(titles: ["This Month", "Last Month"],
                            values: ["This Month", "Last Month"],
                            selection: $comparison, compact: true, showsIcons: false)
                    .frame(maxWidth: 176)
            }
            let current = comparison == "This Month" ? store.expenses : previousMonthSpent
            let prior = comparison == "This Month" ? previousMonthSpent : store.expenses
            let delta = prior > 0 ? ((current - prior) / prior) * 100 : 0
            HStack(alignment: .bottom, spacing: 10) {
                VStack(alignment: .leading, spacing: 8) {
                    Text(money(current))
                        .font(.system(size: 27, weight: .bold, design: .rounded))
                        .foregroundStyle(AppPalette.text)
                        .contentTransition(.numericText())
                    HStack(spacing: 4) {
                        if prior > 0 {
                            Image(systemName: delta <= 0 ? "arrow.down" : "arrow.up")
                            Text(String(format: "%.0f%% vs %@", abs(delta), comparison == "This Month" ? "last month" : "this month"))
                                .lineLimit(1).minimumScaleFactor(0.72)
                        } else {
                            Image(systemName: "minus")
                            Text("No comparison yet")
                                .lineLimit(1).minimumScaleFactor(0.72)
                        }
                    }
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(prior > 0 ? (delta <= 0 ? AppPalette.green : AppPalette.pink) : AppPalette.muted)
                    .padding(.horizontal, 8).padding(.vertical, 5)
                    .background((prior > 0 ? (delta <= 0 ? AppPalette.green : AppPalette.pink) : AppPalette.muted).opacity(0.13), in: Capsule())
                }
                Chart(monthBars) { point in
                    BarMark(x: .value("Month", point.label), y: .value("Spent", point.amount))
                        .foregroundStyle(point.selected ? AppPalette.lavender : AppPalette.purple.opacity(0.72))
                        .cornerRadius(5)
                }
                .chartYAxis(.hidden)
                .chartXAxis {
                    AxisMarks { value in
                        AxisValueLabel().foregroundStyle(AppPalette.muted)
                    }
                }
                .frame(maxWidth: .infinity)
                .frame(height: 65)
            }
        }
        .padding(13)
        .nativeCard()
    }

    private var topExpensesCard: some View {
        VStack(alignment: .leading, spacing: 9) {
            Label("Top Expenses", systemImage: "chart.pie.fill")
                .font(.system(size: 13, weight: .bold)).foregroundStyle(AppPalette.text)
            if topExpenses.isEmpty {
                Text("No expenses yet").font(.system(size: 10)).foregroundStyle(AppPalette.muted).frame(maxWidth: .infinity, alignment: .leading)
            } else {
                ForEach(topExpenses) { item in
                    HStack(spacing: 6) {
                        Text(item.icon).font(.system(size: 14)).frame(width: 24, height: 24)
                            .background(AppPalette.purple.opacity(0.14), in: Circle())
                        Text(item.name).font(.system(size: 10, weight: .medium)).lineLimit(1)
                        Spacer(minLength: 2)
                        Text(String(format: "%.0f%%", item.share * 100)).font(.system(size: 10, weight: .semibold)).foregroundStyle(AppPalette.muted)
                    }
                }
            }
        }.frame(maxWidth: .infinity, alignment: .leading).padding(12).nativeCard()
    }

    private var budgetHealthCard: some View {
        VStack(alignment: .leading, spacing: 7) {
            Label("Budget Health", systemImage: "scope")
                .font(.system(size: 13, weight: .bold)).foregroundStyle(AppPalette.text)
            Spacer(minLength: 0)
            ZStack {
                SemiCircularGaugeArc(progress: 1)
                    .stroke(AppPalette.track, style: StrokeStyle(lineWidth: 11, lineCap: .round))
                SemiCircularGaugeArc(progress: CGFloat(budgetHealth / 100))
                    .stroke(
                        LinearGradient(colors: [AppPalette.purple, AppPalette.lavender],
                                       startPoint: .leading, endPoint: .trailing),
                        style: StrokeStyle(lineWidth: 11, lineCap: .round)
                    )
                VStack(spacing: 2) {
                    Text("\(Int(budgetHealth))%")
                        .font(.system(size: 21, weight: .bold, design: .rounded))
                        .foregroundStyle(AppPalette.text)
                    Text(budgetHealth >= 45 ? "On Track" : "Needs Care")
                        .font(.system(size: 9, weight: .medium)).foregroundStyle(AppPalette.muted)
                }
                .offset(y: 12)
            }
            .frame(maxWidth: .infinity)
            .frame(height: 78)
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .nativeCard()
    }

    private var recentActivityCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Label("Recent Activity", systemImage: "doc.text")
                    .font(.system(size: 14, weight: .bold)).foregroundStyle(AppPalette.text)
                Spacer()
                Button { onOpen(.spending) } label: {
                    Label("View All", systemImage: "chevron.right").font(.system(size: 11, weight: .medium))
                        .foregroundStyle(AppPalette.muted)
                }.buttonStyle(.plain)
            }
            if latestEntries.isEmpty {
                Text("No transactions yet").font(.system(size: 11)).foregroundStyle(AppPalette.muted)
            } else {
                ForEach(Array(latestEntries.enumerated()), id: \.offset) { _, item in
                    HStack(spacing: 9) {
                        Image(systemName: (item["type"] as? String) == "income" ? "arrow.down.left" : "arrow.up.right")
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle((item["type"] as? String) == "income" ? AppPalette.green : AppPalette.pink)
                            .frame(width: 34, height: 34).background(AppPalette.card, in: Circle())
                        VStack(alignment: .leading, spacing: 2) {
                            Text((item["category"] as? String) ?? "Transaction").font(.system(size: 11, weight: .semibold))
                            Text((item["date"] as? String) ?? "").font(.system(size: 9)).foregroundStyle(AppPalette.muted)
                        }
                        Spacer()
                        Text(money(number(item["amount"]))).font(.system(size: 12, weight: .bold))
                    }
                }
            }
        }.padding(13).nativeCard()
    }
}

private struct SemiCircularGaugeArc: Shape {
    var progress: CGFloat

    func path(in rect: CGRect) -> Path {
        // A true upper half-circle: consistent radius and symmetric endpoints.
        let inset: CGFloat = 6
        let radius = min((rect.width / 2) - inset, rect.height - inset)
        guard radius > 0 else { return Path() }
        let center = CGPoint(x: rect.midX, y: rect.maxY - inset)
        var arc = Path()
        arc.addArc(
            center: center,
            radius: radius,
            startAngle: .degrees(180),
            endAngle: .degrees(0),
            clockwise: false
        )
        return arc.trimmedPath(from: 0, to: max(0, min(1, progress)))
    }
}

private struct DashboardBreakdownSheet: View {
    @EnvironmentObject private var store: BudgetStore
    let kind: DashboardDetailKind
    private var isCommitments: Bool { kind == .commitments }
    private var items: [([String: Any], Bool)] {
        let source = store.categories.filter { item in
            let kind = item["kind"] as? String ?? "expense"
            let created = item["createdMonth"] as? String ?? store.monthKey
            let freq = item["budgetFrequency"] as? String ?? "monthly"
            guard kind == "expense",
                  created <= store.monthKey,
                  freq != "thisMonth" || created == store.monthKey else { return false }
            let group = (item["group"] as? String ?? "").lowercased()
            let isFixed = (item["fixedEnabled"] as? Bool) == true || group == "fixed" || group.contains("commit")
            if isCommitments { return isFixed }
            return !isFixed && !group.contains("invest") && !group.contains("emergency")
        }
        return source.map { ($0, false) }
    }
    private var totalBudget: Double {
        if isCommitments {
            return store.loans.reduce(0) { $0 + number($1["emi"]) } + items.reduce(0) { $0 + store.budgetAmount(for: $1.0) }
        }
        return items.reduce(0) { $0 + store.budgetAmount(for: $1.0) }
    }
    private func spent(_ category: String) -> Double {
        store.monthEntries.filter { ($0["category"] as? String) == category && ($0["type"] as? String) == "expense" }
            .reduce(0) { $0 + number($1["amount"]) }
    }
    private var totalSpent: Double { items.reduce(0) { $0 + spent(($1.0["name"] as? String) ?? "") } }
    // Commitments include both fixed-category spend and loan/EMI payments made this month.
    // Monthly Out includes only its own non-fixed categories.
    private var totalUsed: Double { totalSpent + (isCommitments ? totalLoanPaidThisMonth : 0) }
    private var remainingAmount: Double { max(0, totalBudget - totalUsed) }
    private var usageProgress: Double {
        totalBudget > 0 ? min(1, totalUsed / totalBudget) : 0
    }
    private var title: String { isCommitments ? "Commitments" : "Monthly Out" }
    private var subtitle: String { isCommitments ? "Your fixed and recurring payments" : "Your regular monthly expenses" }
    private var commitmentAccent: Color { isCommitments ? Color(hex: 0xF0A13A) : Color(hex: 0x42C7F5) }
    private var monthlyEMITotal: Double { store.loans.reduce(0) { $0 + number($1["emi"]) } }
    private var totalOutstanding: Double { store.loans.reduce(0) { $0 + number($1["balance"] ?? $1["amount"]) } }
    private func paidThisMonth(for loan: [String: Any]) -> Double {
        let loanID = loan["id"] as? String ?? ""
        let loanName = (loan["name"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return store.monthEntries.filter { entry in
            guard (entry["type"] as? String) == "expense" else { return false }
            if !loanID.isEmpty && (entry["loanID"] as? String) == loanID { return true }
            let category = (entry["category"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let note = (entry["note"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let paymentCategory = (loan["paymentCategory"] as? String ?? loan["category"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if !paymentCategory.isEmpty && category == paymentCategory { return true }
            guard !loanName.isEmpty else { return false }
            if category == loanName || note == loanName { return true }
            return loanName.count >= 4 && note.range(of: "\\b\(NSRegularExpression.escapedPattern(for: loanName))\\b", options: .regularExpression) != nil
        }.reduce(0) { $0 + number($1["amount"]) }
    }
    private var totalLoanPaidThisMonth: Double {
        store.loans.reduce(0) { $0 + paidThisMonth(for: $1) }
    }

    private func commitmentLoanCard(_ loan: [String: Any]) -> some View {
        let name = loan["name"] as? String ?? "Loan / EMI"
        let emi = number(loan["emi"])
        let balance = number(loan["balance"] ?? loan["amount"])
        let paidCount = Int(number(loan["paid"]))
        let totalCount = max(1, Int(number(loan["total"])))
        let leftCount = max(0, totalCount - paidCount)
        let paidAmount = paidThisMonth(for: loan)
        let isPaidThisMonth = emi > 0 && paidAmount >= emi
        let endDate = loan["endDate"] as? String ?? "Not set"

        return Button {
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            NotificationCenter.default.post(name: .budgetOSRequestEditLoan, object: loan["id"] as? String ?? "")
        } label: {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 9) {
                Image(systemName: "motorcycle").font(.system(size: 20, weight: .semibold))
                    .foregroundStyle(AppPalette.lavender).frame(width: 42, height: 42)
                    .background(AppPalette.purple.opacity(0.18), in: RoundedRectangle(cornerRadius: 13))
                VStack(alignment: .leading, spacing: 3) {
                    Text(name).font(.system(size: 13, weight: .bold)).foregroundStyle(AppPalette.text).lineLimit(1)
                    Text("Loan / EMI").font(.system(size: 9, weight: .medium)).foregroundStyle(AppPalette.muted)
                        .padding(.horizontal, 7).padding(.vertical, 3)
                        .background(AppPalette.purple.opacity(0.12), in: Capsule())
                }
                Spacer(minLength: 3)
                VStack(alignment: .trailing, spacing: 2) {
                    Text(money(emi) + " / month").font(.system(size: 11, weight: .bold))
                    Image(systemName: "chevron.right").font(.system(size: 9, weight: .semibold)).foregroundStyle(AppPalette.muted)
                }
            }
            HStack(spacing: 8) {
                Label(isPaidThisMonth ? "Paid for \(store.selectedMonth.formatted(.dateTime.month(.abbreviated)))" : "Payment not recorded",
                      systemImage: isPaidThisMonth ? "checkmark.circle.fill" : "clock")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(isPaidThisMonth ? AppPalette.green : AppPalette.muted)
                    .padding(.horizontal, 9).padding(.vertical, 6)
                    .background((isPaidThisMonth ? AppPalette.green : AppPalette.muted).opacity(0.13), in: Capsule())
                Spacer(minLength: 2)
                Text("This Month Paid").font(.system(size: 9)).foregroundStyle(AppPalette.muted)
                Text(money(paidAmount)).font(.system(size: 12, weight: .bold)).foregroundStyle(AppPalette.green)
            }
            HStack(spacing: 0) {
                loanStat("EMIs Paid", "\(paidCount) of \(totalCount)", "calendar")
                Rectangle().fill(AppPalette.stroke).frame(width: 1, height: 43)
                loanStat("Remaining EMIs", "\(leftCount)", "arrow.clockwise")
                Rectangle().fill(AppPalette.stroke).frame(width: 1, height: 43)
                loanStat("Outstanding", money(balance), "indianrupeesign.circle")
                Rectangle().fill(AppPalette.stroke).frame(width: 1, height: 43)
                loanStat("Loan Ends On", endDate, "flag")
            }
            .padding(.vertical, 8)
            .background(AppPalette.background.opacity(0.56), in: RoundedRectangle(cornerRadius: 13))
            HStack(spacing: 8) {
                GeometryReader { proxy in
                    ZStack(alignment: .leading) {
                        Capsule().fill(AppPalette.track)
                        Capsule().fill(LinearGradient(colors: [AppPalette.purple, AppPalette.lavender], startPoint: .leading, endPoint: .trailing))
                            .frame(width: proxy.size.width * CGFloat(min(1, Double(paidCount) / Double(totalCount))))
                    }
                }.frame(height: 7)
                Text("\(Int(Double(paidCount) / Double(totalCount) * 100))% Cleared")
                    .font(.system(size: 9, weight: .semibold)).foregroundStyle(AppPalette.muted).lineLimit(1)
            }
        }
        .padding(12)
        .background(LinearGradient(colors: [Color(hex: 0x201B35), Color(hex: 0x171725)],
                                   startPoint: .topLeading, endPoint: .bottomTrailing),
                    in: RoundedRectangle(cornerRadius: 19, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 19, style: .continuous).stroke(AppPalette.stroke, lineWidth: 1))
        }
        .buttonStyle(.plain)
    }

    private func loanStat(_ title: String, _ value: String, _ symbol: String) -> some View {
        VStack(spacing: 4) {
            Image(systemName: symbol).font(.system(size: 12, weight: .medium)).foregroundStyle(AppPalette.lavender)
            Text(title).font(.system(size: 7, weight: .medium)).foregroundStyle(AppPalette.muted).lineLimit(1).minimumScaleFactor(0.65)
            Text(value).font(.system(size: 9, weight: .bold)).foregroundStyle(AppPalette.text).lineLimit(1).minimumScaleFactor(0.6)
        }.frame(maxWidth: .infinity).padding(.horizontal, 2)
    }

    var body: some View {
        VStack(spacing: 0) {
            Capsule().fill(AppPalette.muted.opacity(0.5)).frame(width: 42, height: 5).padding(.top, 10)
            HStack(spacing: 12) {
                Image(systemName: isCommitments ? "square.stack.3d.up.fill" : "calendar")
                    .font(.system(size: 22, weight: .semibold))
                    .foregroundStyle(isCommitments ? commitmentAccent : Color(hex: 0x57C9F4))
                    .frame(width: 48, height: 48)
                    .background(commitmentAccent.opacity(0.16),
                                in: RoundedRectangle(cornerRadius: 14))
                VStack(alignment: .leading, spacing: 3) {
                    Text(title).font(.system(size: 20, weight: .bold))
                    Text(subtitle).font(.system(size: 11)).foregroundStyle(AppPalette.muted)
                }
                Spacer()
                Button { dismissSheet() } label: {
                    Image(systemName: "xmark").font(.system(size: 13, weight: .bold))
                        .foregroundStyle(AppPalette.muted).frame(width: 34, height: 34).background(AppPalette.card, in: Circle())
                }.buttonStyle(.plain)
            }.padding(.horizontal, 18).padding(.vertical, 15)
            ScrollView {
                VStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 9) {
                        HStack(alignment: .top) {
                            VStack(alignment: .leading, spacing: 3) {
                                Text(isCommitments ? "Total Commitments" : "Total Monthly Out").font(.system(size: 12, weight: .medium))
                                Text(money(isCommitments ? totalBudget : totalSpent)).font(.system(size: 27, weight: .bold, design: .rounded))
                            }
                            Spacer()
                            VStack(alignment: .trailing, spacing: 3) {
                                Label("Remaining", systemImage: "arrow.uturn.backward.circle.fill")
                                    .font(.system(size: 10, weight: .semibold))
                                    .foregroundStyle(remainingAmount <= 0 ? .red : AppPalette.green)
                                Text(money(remainingAmount))
                                    .font(.system(size: 15, weight: .bold))
                                    .foregroundStyle(remainingAmount <= 0 ? .red : AppPalette.green)
                            }
                        }
                        ProgressView(value: usageProgress)
                            .tint(remainingAmount <= 0 ? .red : (isCommitments ? commitmentAccent : Color(hex: 0x43BFF0)))
                        HStack {
                            Spacer()
                            Text("\(String(format: "%.1f", usageProgress * 100))% used")
                        }.font(.system(size: 10, weight: .medium)).foregroundStyle(AppPalette.muted)
                    }
                    .padding(15)
                    .background {
                        RoundedRectangle(cornerRadius: 19, style: .continuous)
                            .fill(LinearGradient(
                                colors: isCommitments
                                    ? [Color(hex: 0x38214E), Color(hex: 0x251B35), Color(hex: 0x211A2C)]
                                    : [Color(hex: 0x1D354B), Color(hex: 0x1A2536), Color(hex: 0x191E2C)],
                                startPoint: .topLeading, endPoint: .bottomTrailing
                            ))
                    }
                    .overlay(RoundedRectangle(cornerRadius: 19, style: .continuous)
                        .stroke((isCommitments ? AppPalette.purple : Color(hex: 0x42C7F5)).opacity(0.18), lineWidth: 1))

                    if isCommitments {
                        HStack(spacing: 0) {
                            loanStat("Total Loans", "\(store.loans.count)", "doc.text")
                            Rectangle().fill(AppPalette.stroke).frame(width: 1, height: 48)
                            loanStat("Monthly EMI", money(monthlyEMITotal), "calendar")
                            Rectangle().fill(AppPalette.stroke).frame(width: 1, height: 48)
                            loanStat("Paid This Month", money(totalLoanPaidThisMonth), "checkmark.circle")
                            Rectangle().fill(AppPalette.stroke).frame(width: 1, height: 48)
                            loanStat("Total Outstanding", money(totalOutstanding), "square.stack.3d.up")
                        }
                        .padding(.vertical, 10)
                        .background(AppPalette.card.opacity(0.94), in: RoundedRectangle(cornerRadius: 17, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 17).stroke(AppPalette.stroke, lineWidth: 1))
                    }

                    HStack(spacing: 10) {
                        VStack(alignment: .leading, spacing: 3) {
                            Label(isCommitments ? "Budget for Commitments" : "Monthly Budget", systemImage: "wallet.pass")
                                .font(.system(size: 10, weight: .medium))
                            Text(money(store.monthlyIncome)).font(.system(size: 14, weight: .bold))
                        }
                        Spacer(minLength: 4)
                        Rectangle().fill(AppPalette.stroke).frame(width: 1, height: 38)
                        VStack(alignment: .trailing, spacing: 3) {
                            Text(isCommitments ? "Remaining" : "Spent").font(.system(size: 9)).foregroundStyle(AppPalette.muted)
                            Text(money(isCommitments ? max(0, store.monthlyIncome - totalBudget) : totalSpent))
                                .font(.system(size: 14, weight: .bold))
                                .foregroundStyle(isCommitments ? AppPalette.green : AppPalette.text)
                        }
                    }
                    .padding(13)
                    .background(AppPalette.card.opacity(0.94), in: RoundedRectangle(cornerRadius: 17, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 17).stroke(AppPalette.stroke, lineWidth: 1))

                    VStack(spacing: 0) {
                        ForEach(Array(items.enumerated()), id: \.offset) { index, pair in
                            let item = pair.0
                            let name = (item["name"] as? String) ?? "Item"
                            let budget = store.budgetAmount(for: item)
                            let actual = spent(name)
                            HStack(spacing: 10) {
                                Text((item["icon"] as? String) ?? "•").font(.system(size: 19))
                                    .frame(width: 38, height: 38)
                                    .background(commitmentAccent.opacity(0.15),
                                                in: RoundedRectangle(cornerRadius: 11))
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(name).font(.system(size: 13, weight: .semibold))
                                    Text(isCommitments && number(item["dueDay"]) > 0
                                         ? "Due on \(Int(number(item["dueDay"]))) \(store.selectedMonth.formatted(.dateTime.month(.abbreviated)))"
                                         : "Budget: \(money(budget))")
                                        .font(.system(size: 10)).foregroundStyle(AppPalette.muted)
                                    HStack(spacing: 5) {
                                        GeometryReader { proxy in
                                            ZStack(alignment: .leading) {
                                                Capsule().fill(AppPalette.track)
                                                Capsule()
                                                    .fill(commitmentAccent)
                                                    .frame(width: proxy.size.width * CGFloat(budget > 0 ? min(1, actual / budget) : 0))
                                            }
                                        }.frame(height: 6)
                                        Text("\(String(format: "%.1f", budget > 0 ? min(100, actual / budget * 100) : 0))%")
                                            .font(.system(size: 8, weight: .medium)).foregroundStyle(AppPalette.muted)
                                            .lineLimit(1)
                                    }
                                }
                                Spacer(minLength: 6)
                                VStack(alignment: .trailing, spacing: 5) {
                                    Text(money(actual)).font(.system(size: 12, weight: .bold))
                                    if isCommitments && budget > 0 && actual >= budget {
                                        Label("Paid", systemImage: "checkmark.circle.fill")
                                            .font(.system(size: 8, weight: .bold)).foregroundStyle(.white)
                                            .padding(.horizontal, 9).padding(.vertical, 5)
                                            .background(AppPalette.green.opacity(0.82), in: Capsule())
                                    } else {
                                        let remaining = max(0, budget - actual)
                                        Text(money(remaining) + " Remaining")
                                            .font(.system(size: 8, weight: .semibold))
                                            .foregroundStyle(!isCommitments && budget > 0 && actual >= budget ? .red : AppPalette.green)
                                            .padding(.horizontal, 8).padding(.vertical, 5)
                                            .background((!isCommitments && budget > 0 && actual >= budget ? Color.red : AppPalette.green).opacity(0.14), in: Capsule())
                                    }
                                }
                            }.padding(12)
                            if index < items.count - 1 { Divider().overlay(AppPalette.stroke) }
                        }
                    }.nativeCard()
                    if isCommitments {
                        ForEach(Array(store.loans.enumerated()), id: \.offset) { _, loan in
                            commitmentLoanCard(loan)
                        }
                    }
                }.padding(.horizontal, 16).padding(.bottom, 24)
            }
        }
        .background(AppPalette.background.ignoresSafeArea())
    }

    @Environment(\.dismiss) private var dismiss
    private func dismissSheet() { dismiss() }
}



private struct BudgetGroupSummary: Identifiable {
    let title: String
    let icon: String
    let tint: Color
    let items: [[String: Any]]
    let budget: Double
    let spent: Double
    var id: String { title }
}

struct BudgetScreen: View {
    @EnvironmentObject private var store: BudgetStore
    let onAdd: () -> Void
    let onEdit: (String) -> Void
    let onRefresh: () async -> Void
    @State private var selectedMode = "By Category"
    @State private var selectedTypeFilter: String? = nil

    private var rows: [[String: Any]] {
        store.categories.filter { item in
            let kind = item["kind"] as? String ?? "expense"
            let created = item["createdMonth"] as? String ?? store.monthKey
            return (kind == "expense" || kind == "saving") && created <= store.monthKey &&
                ((item["budgetFrequency"] as? String ?? "monthly") != "thisMonth" || created == store.monthKey)
        }
    }
    private var visibleRows: [[String: Any]] {
        guard let selectedTypeFilter else { return rows }
        return rows.filter { typeName($0) == selectedTypeFilter }
    }
    private var totalAllocated: Double { rows.reduce(0) { $0 + store.budgetAmount(for: $1) } }
    private var totalSpent: Double { store.expenses + store.savings }
    private var remaining: Double { max(0, store.monthlyIncome - store.expenses) }

    private func spent(for item: [String: Any]) -> Double {
        let name = (item["name"] as? String) ?? ""
        return store.monthEntries.filter { ($0["category"] as? String) == name && (["expense", "saving"].contains(($0["type"] as? String) ?? "")) }
            .reduce(0) { $0 + number($1["amount"]) }
    }

    private func budgetTint(for item: [String: Any]) -> Color {
        switch typeName(item) {
        case "Commitments": return AppPalette.purple
        case "Monthly Out": return Color(hex: 0x48C4F3)
        case "Savings": return AppPalette.green
        case "Investment": return Color(hex: 0xE8BD42)
        case "Emergency": return AppPalette.pink
        default: return AppPalette.lavender
        }
    }

    private func typeName(_ item: [String: Any]) -> String {
        let kind = (item["kind"] as? String ?? "expense").lowercased()
        let group = (item["group"] as? String ?? "").lowercased()
        if (item["fixedEnabled"] as? Bool) == true || group.contains("fixed") || group.contains("commit") { return "Commitments" }
        if kind == "saving" || group.contains("saving") { return "Savings" }
        if group.contains("invest") { return "Investment" }
        if group.contains("emergency") { return "Emergency" }
        return "Monthly Out"
    }

    private var groupSummaries: [BudgetGroupSummary] {
        let definitions: [(String, String, Color)] = [
            ("Commitments", "square.stack.3d.up.fill", AppPalette.purple),
            ("Monthly Out", "calendar", Color(hex: 0x44C3F2)),
            ("Savings", "leaf.fill", AppPalette.green),
            ("Investment", "chart.bar.fill", Color(hex: 0xE8B936)),
            ("Emergency", "light.beacon.max.fill", AppPalette.pink)
        ]
        return definitions.compactMap { title, icon, tint in
            let items = rows.filter { typeName($0) == title }
            guard !items.isEmpty else { return nil }
            let budget = items.reduce(0) { $0 + store.budgetAmount(for: $1) }
            let total = items.reduce(0) { $0 + spent(for: $1) }
            return BudgetGroupSummary(title: title, icon: icon, tint: tint, items: items, budget: budget, spent: total)
        }
    }

    var body: some View {
        CloudRefreshableScrollView(onRefresh: onRefresh) {
            VStack(alignment: .leading, spacing: 14) {
                HStack(alignment: .center) {
                    ScreenTitle(title: "Budget", subtitle: "Plan · Allocate · Track")
                    Spacer()
                    monthMenu
                }
                budgetSummaryCard
                ShiftTabBar(titles: ["By Category", "By Type", "Insights"],
                            values: ["By Category", "By Type", "Insights"], selection: $selectedMode)
                switch selectedMode {
                case "By Type": byTypeContent
                case "Insights": insightsContent
                default: byCategoryContent
                }
            }.padding(.horizontal, 16).padding(.top, 16).padding(.bottom, 24)
        }
    }

    private var monthMenu: some View {
        Menu {
            ForEach(-6...6, id: \.self) { offset in
                let date = Calendar.current.date(byAdding: .month, value: offset, to: Date()) ?? Date()
                Button { withAnimation(.smooth(duration: 0.32)) { store.selectedMonth = date } } label: {
                    Text(date.formatted(.dateTime.month(.abbreviated).year()))
                }
            }
        } label: {
            HStack(spacing: 7) {
                Text(store.selectedMonth.formatted(.dateTime.month(.abbreviated).year()))
                Image(systemName: "chevron.down").font(.system(size: 9, weight: .bold))
            }
            .font(.system(size: 11, weight: .semibold)).foregroundStyle(AppPalette.text)
            .padding(.horizontal, 12).padding(.vertical, 10)
            .background(AppPalette.card, in: Capsule())
            .overlay(Capsule().stroke(AppPalette.stroke.opacity(0.7), lineWidth: 1))
            .glassEffect(.regular.tint(AppPalette.purple.opacity(0.08)), in: Capsule())
        }
    }

    private var budgetSummaryCard: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Monthly Income").font(.system(size: 12, weight: .semibold)).foregroundStyle(.white.opacity(0.82))
                Text(money(store.monthlyIncome)).font(.system(size: 28, weight: .bold, design: .rounded)).foregroundStyle(.white).lineLimit(1).minimumScaleFactor(0.7)
                Text("Income this month").font(.system(size: 10)).foregroundStyle(.white.opacity(0.8))
            }
            Spacer(minLength: 0)
            ZStack {
                Circle().stroke(.white.opacity(0.15), lineWidth: 8)
                Circle().trim(from: 0, to: store.monthlyIncome > 0 ? min(1, store.expenses / store.monthlyIncome) : 0)
                    .stroke(AppPalette.green, style: StrokeStyle(lineWidth: 8, lineCap: .round)).rotationEffect(.degrees(-90))
                VStack(spacing: 2) {
                    Text("\(Int(store.monthlyIncome > 0 ? min(100, store.expenses / store.monthlyIncome * 100) : 0))%")
                        .font(.system(size: 14, weight: .bold)).foregroundStyle(.white)
                    Text("Used").font(.system(size: 9)).foregroundStyle(.white.opacity(0.8))
                }
            }.frame(width: 68, height: 68)
            Rectangle().fill(.white.opacity(0.28)).frame(width: 1, height: 62)
            VStack(alignment: .leading, spacing: 7) {
                legendLine("Spent", money(store.expenses), AppPalette.lavender)
                legendLine("Remaining", money(remaining), AppPalette.green)
                legendLine("Allocated", money(totalAllocated), AppPalette.purple)
            }
            .frame(width: 115, alignment: .leading)
            .frame(maxHeight: .infinity, alignment: .center)
        }
        .padding(15)
        .background {
            RoundedRectangle(cornerRadius: 25, style: .continuous)
                .fill(LinearGradient(colors: [Color(hex: 0x123D7C), Color(hex: 0x182F75), Color(hex: 0x7721A7)],
                                     startPoint: .topLeading, endPoint: .bottomTrailing))
                .overlay {
                    RoundedRectangle(cornerRadius: 25, style: .continuous)
                        .fill(RadialGradient(colors: [Color(hex: 0x13D8F5).opacity(0.34), .clear],
                                             center: .leading, startRadius: 0, endRadius: 210))
                }
                .overlay {
                    RoundedRectangle(cornerRadius: 25, style: .continuous)
                        .fill(RadialGradient(colors: [Color(hex: 0xE842D4).opacity(0.35), .clear],
                                             center: .trailing, startRadius: 0, endRadius: 220))
                }
        }
        .overlay(RoundedRectangle(cornerRadius: 22).stroke(.white.opacity(0.22), lineWidth: 1))
        .glassEffect(.regular.tint(AppPalette.purple.opacity(0.14)), in: RoundedRectangle(cornerRadius: 22, style: .continuous))
    }

    private func legendLine(_ title: String, _ value: String, _ tint: Color) -> some View {
        HStack(spacing: 5) {
            Circle().fill(tint).frame(width: 6, height: 6)
            Text(title).font(.system(size: 9)).foregroundStyle(.white.opacity(0.88))
                .lineLimit(1).minimumScaleFactor(0.68)
            Spacer(minLength: 2)
            Text(value).font(.system(size: 10, weight: .bold)).foregroundStyle(.white)
                .lineLimit(1).minimumScaleFactor(0.68)
        }
        .frame(width: 112, alignment: .leading)
        .frame(minHeight: 0, alignment: .center)
    }

    private var byCategoryContent: some View {
        VStack(spacing: 10) {
            if let selectedTypeFilter {
                HStack(spacing: 8) {
                    Text("Showing \(selectedTypeFilter)")
                        .font(.system(size: 11, weight: .semibold)).foregroundStyle(AppPalette.lavender)
                    Spacer()
                    Button("Show All") {
                        withAnimation(.smooth(duration: 0.28)) { self.selectedTypeFilter = nil }
                    }
                    .font(.system(size: 10, weight: .semibold)).foregroundStyle(AppPalette.text)
                    .padding(.horizontal, 11).padding(.vertical, 7)
                    .background(AppPalette.card, in: Capsule())
                }
                .padding(.horizontal, 3)
            }
            if visibleRows.isEmpty {
                EmptyCard(text: selectedTypeFilter == nil ? "No budget categories yet. Add your first category to start allocating your money." : "No categories are assigned to \(selectedTypeFilter ?? "this type") yet.")
            }
            ForEach(Array(visibleRows.enumerated()), id: \.offset) { _, item in
                budgetCategoryRow(item)
            }
            addEditRow(title: "Add / Edit Categories", subtitle: "Create or update your budget categories", action: onAdd)
        }
    }

    private func budgetCategoryRow(_ item: [String: Any]) -> some View {
        let name = (item["name"] as? String) ?? "Category"
        let budget = store.budgetAmount(for: item)
        let actual = spent(for: item)
        let left = budget - actual
        let percent = budget > 0 ? min(100, Int(actual / budget * 100)) : 0
        let tint = budgetTint(for: item)
        return Button {
            if let id = item["id"] as? String { onEdit(id) }
        } label: {
            HStack(spacing: 10) {
                Text((item["icon"] as? String) ?? "•").font(.system(size: 20))
                    .frame(width: 38, height: 38).background(tint.opacity(0.15), in: RoundedRectangle(cornerRadius: 12))
                VStack(alignment: .leading, spacing: 5) {
                    Text(name).font(.system(size: 14, weight: .bold)).foregroundStyle(AppPalette.text).lineLimit(1)
                    Text("Budget: \(money(budget))").font(.system(size: 10)).foregroundStyle(AppPalette.muted)
                    HStack(spacing: 6) {
                        GeometryReader { proxy in
                            ZStack(alignment: .leading) {
                                Capsule().fill(AppPalette.track)
                                Capsule().fill(tint).frame(width: proxy.size.width * CGFloat(budget > 0 ? min(1, actual / budget) : 0))
                            }
                        }.frame(height: 7)
                        Text("\(percent)%").font(.system(size: 10, weight: .semibold)).foregroundStyle(AppPalette.muted)
                    }
                }
                Rectangle().fill(AppPalette.stroke).frame(width: 1, height: 51)
                VStack(alignment: .leading, spacing: 4) {
                    Text("Spent").font(.system(size: 9)).foregroundStyle(AppPalette.muted)
                    Text(money(actual)).font(.system(size: 12, weight: .bold)).foregroundStyle(AppPalette.text).lineLimit(1).minimumScaleFactor(0.7)
                    Text(left < 0 ? "Over \(money(abs(left)))" : "\(money(left)) Remaining")
                        .font(.system(size: 8, weight: .semibold)).foregroundStyle(.white)
                        .padding(.horizontal, 7).padding(.vertical, 4)
                        .background(left < 0 ? Color(hex: 0xAA3444) : AppPalette.green.opacity(0.72), in: Capsule())
                        .lineLimit(1).minimumScaleFactor(0.7)
                }.frame(width: 88, alignment: .leading)
                Image(systemName: "chevron.right").font(.system(size: 11, weight: .bold)).foregroundStyle(AppPalette.muted)
            }.padding(.horizontal, 11).padding(.vertical, 9).nativeCard()
        }.buttonStyle(.plain)
    }

    private var byTypeContent: some View {
        VStack(spacing: 10) {
            ForEach(groupSummaries) { group in
                Button {
                    withAnimation(.smooth(duration: 0.3)) {
                        selectedTypeFilter = group.title
                        selectedMode = "By Category"
                    }
                } label: {
                    HStack(spacing: 7) {
                        Image(systemName: group.icon)
                            .font(.system(size: 19, weight: .semibold))
                            .foregroundStyle(group.tint)
                            .frame(width: 40, height: 40)
                            .background(group.tint.opacity(0.16), in: RoundedRectangle(cornerRadius: 12))
                        VStack(alignment: .leading, spacing: 5) {
                            Text(group.title).font(.system(size: 12, weight: .bold))
                                .foregroundStyle(AppPalette.text).lineLimit(1)
                            Text("\(group.items.count) Categories")
                                .font(.system(size: 9)).foregroundStyle(AppPalette.muted)
                            GeometryReader { proxy in
                                ZStack(alignment: .leading) {
                                    Capsule().fill(AppPalette.track)
                                    Capsule().fill(group.tint)
                                        .frame(width: proxy.size.width * CGFloat(group.budget > 0 ? min(1, group.spent / group.budget) : 0))
                                }
                            }.frame(height: 6)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        Rectangle().fill(AppPalette.stroke).frame(width: 1, height: 45)
                        groupValueColumn("Budget", money(group.budget), tint: AppPalette.text)
                        groupValueColumn("Spent", money(group.spent), tint: AppPalette.text)
                        groupValueColumn("Remaining", money(max(0, group.budget - group.spent)),
                                         tint: group.spent <= group.budget ? AppPalette.green : AppPalette.pink)
                        Image(systemName: "chevron.right")
                            .font(.system(size: 10, weight: .bold)).foregroundStyle(AppPalette.muted)
                    }
                    .padding(.horizontal, 10).padding(.vertical, 11)
                    .nativeCard()
                }
                .buttonStyle(.plain)
            }
            Button(action: onAdd) {
                HStack(spacing: 10) {
                    Image(systemName: "plus").font(.system(size: 15, weight: .bold))
                        .foregroundStyle(.white).frame(width: 34, height: 34)
                        .background(AppPalette.purple, in: Circle())
                    Text("Add Category").font(.system(size: 13, weight: .bold)).foregroundStyle(AppPalette.text)
                    Spacer()
                    Image(systemName: "chevron.right").foregroundStyle(AppPalette.muted)
                }
                .padding(11).nativeCard()
            }.buttonStyle(.plain)
        }
    }

    private func groupValueColumn(_ title: String, _ value: String, tint: Color) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.system(size: 7, weight: .medium)).foregroundStyle(AppPalette.muted)
                .lineLimit(1).minimumScaleFactor(0.75)
            Text(value).font(.system(size: 8, weight: .bold)).foregroundStyle(tint)
                .lineLimit(1).minimumScaleFactor(0.55)
        }
        .frame(width: title == "Remaining" ? 51 : 44, alignment: .leading)
    }

    private var insightsContent: some View {
        VStack(spacing: 11) {
            HStack(spacing: 7) {
                insightMetric("Remaining", money(remaining), "chart.line.downtrend.xyaxis", AppPalette.green)
                insightMetric("Total Spent", money(store.expenses), "wallet.pass", AppPalette.purple)
                insightMetric("Monthly Budget", money(store.monthlyIncome), "calendar", Color(hex: 0x42BFF1))
                insightMetric("vs Last Month", previousMonthChange, "chart.line.uptrend.xyaxis", AppPalette.pink)
            }
            spendingByTypeCard
            topSpendingCategoriesCard
            HStack(spacing: 9) {
                VStack(alignment: .leading, spacing: 8) {
                    Label("Budget Health", systemImage: "scope").font(.system(size: 13, weight: .bold))
                    Text(store.expenses <= store.monthlyIncome ? "Good" : "Over Budget")
                        .font(.system(size: 12, weight: .bold)).foregroundStyle(.white)
                        .padding(.horizontal, 12).padding(.vertical, 6)
                        .background(store.expenses <= store.monthlyIncome ? AppPalette.green : AppPalette.pink, in: Capsule())
                    Text(store.expenses <= store.monthlyIncome ? "Your recorded spending is within your monthly income." : "Your recorded spending is above your monthly income.")
                        .font(.system(size: 10)).foregroundStyle(AppPalette.muted)
                }.frame(maxWidth: .infinity, alignment: .leading).padding(13).nativeCard()
                VStack(alignment: .leading, spacing: 8) {
                    Label("AI Insight", systemImage: "sparkles").font(.system(size: 13, weight: .bold)).foregroundStyle(AppPalette.lavender)
                    Text(highestSpendingCategory.map { "Your highest recorded expense category is \($0). Review it against your monthly allocation." } ?? "Add transactions to receive a useful spending insight.")
                        .font(.system(size: 10)).foregroundStyle(AppPalette.muted)
                }.frame(maxWidth: .infinity, alignment: .leading).padding(13).nativeCard()
            }
        }
    }

    private var highestSpendingCategory: String? {
        rows.filter { spent(for: $0) > 0 }
            .max { spent(for: $0) < spent(for: $1) }?["name"] as? String
    }

    private var previousMonthSpent: Double {
        guard let prior = Calendar.current.date(byAdding: .month, value: -1, to: store.selectedMonth) else { return 0 }
        let parts = Calendar.current.dateComponents([.year, .month], from: prior)
        let key = String(format: "%04d-%02d", parts.year ?? 0, parts.month ?? 1)
        return store.entries.filter {
            (($0["date"] as? String) ?? "").hasPrefix(key) &&
            ($0["type"] as? String) == "expense"
        }.reduce(0) { $0 + number($1["amount"]) }
    }

    private var previousMonthChange: String {
        guard previousMonthSpent > 0 else { return "—" }
        let change = (store.expenses - previousMonthSpent) / previousMonthSpent * 100
        return String(format: "%+.0f%%", change)
    }

    private func insightMetric(_ title: String, _ value: String, _ symbol: String, _ tint: Color) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            Image(systemName: symbol).font(.system(size: 17, weight: .semibold)).foregroundStyle(tint)
            Text(value).font(.system(size: 15, weight: .bold, design: .rounded)).foregroundStyle(AppPalette.text).lineLimit(1).minimumScaleFactor(0.7)
            Text(title).font(.system(size: 9, weight: .medium)).foregroundStyle(AppPalette.muted)
        }.frame(maxWidth: .infinity, alignment: .leading)
            .frame(height: 78, alignment: .topLeading)
            .padding(10).nativeCard()
    }

    private var spendingByTypeCard: some View {
        let totalTypeSpend = groupSummaries.reduce(0) { $0 + $1.spent }
        return VStack(alignment: .leading, spacing: 8) {
            Label("Spending by Type", systemImage: "chart.pie.fill").font(.system(size: 14, weight: .bold))
            if totalTypeSpend <= 0 {
                EmptyCard(text: "Add expenses or savings this month to view the breakdown by type.")
            } else {
                HStack(spacing: 8) {
                    Chart(groupSummaries.filter { $0.spent > 0 }) { group in
                        SectorMark(angle: .value("Spent", group.spent), innerRadius: .ratio(0.62), angularInset: 2)
                            .foregroundStyle(group.tint)
                    }
                    .overlay {
                        VStack(spacing: 2) {
                            Text(money(totalTypeSpend)).font(.system(size: 12, weight: .bold, design: .rounded))
                                .lineLimit(1).minimumScaleFactor(0.65)
                            Text("Total").font(.system(size: 8)).foregroundStyle(AppPalette.muted)
                        }.frame(width: 76)
                    }
                    .frame(width: 112, height: 112)
                    VStack(alignment: .leading, spacing: 7) {
                        ForEach(groupSummaries) { group in
                            HStack(spacing: 5) {
                                Circle().fill(group.tint).frame(width: 7, height: 7)
                                Text(group.title).font(.system(size: 9)).lineLimit(1)
                                Spacer(minLength: 1)
                                Text(money(group.spent)).font(.system(size: 9, weight: .semibold))
                                Text(String(format: "%.1f%%", totalTypeSpend > 0 ? group.spent / totalTypeSpend * 100 : 0))
                                    .font(.system(size: 8)).foregroundStyle(AppPalette.muted).frame(width: 34, alignment: .trailing)
                            }
                        }
                    }
                }
            }
        }.padding(13).nativeCard()
    }

    private var topSpendingCategoriesCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label("Top Spending Categories", systemImage: "chart.bar.fill").font(.system(size: 14, weight: .bold))
            ForEach(Array(rows.sorted { spent(for: $0) > spent(for: $1) }.prefix(3).enumerated()), id: \.offset) { _, item in
                let budget = store.budgetAmount(for: item)
                let total = spent(for: item)
                HStack(spacing: 7) {
                    Text((item["icon"] as? String) ?? "•").frame(width: 26)
                    Text((item["name"] as? String) ?? "Category").font(.system(size: 10)).lineLimit(1)
                    GeometryReader { proxy in
                        ZStack(alignment: .leading) {
                            Capsule().fill(AppPalette.track)
                            Capsule().fill(AppPalette.purple).frame(width: proxy.size.width * CGFloat(store.expenses > 0 ? min(1, total / store.expenses) : 0))
                        }
                    }.frame(height: 7)
                    Text(money(total)).font(.system(size: 9, weight: .semibold)).frame(width: 53, alignment: .trailing)
                    Text(String(format: "%.1f%%", store.expenses > 0 ? total / store.expenses * 100 : 0))
                        .font(.system(size: 8)).foregroundStyle(AppPalette.muted).frame(width: 34, alignment: .trailing)
                }
            }
        }.padding(13).nativeCard()
    }

    private func addEditRow(title: String, subtitle: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: "plus").font(.system(size: 16, weight: .bold)).foregroundStyle(.white)
                    .frame(width: 36, height: 36).background(AppPalette.purple, in: Circle())
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.system(size: 13, weight: .bold)).foregroundStyle(AppPalette.text)
                    Text(subtitle).font(.system(size: 9)).foregroundStyle(AppPalette.muted)
                }
                Spacer()
                Image(systemName: "chevron.right").foregroundStyle(AppPalette.muted)
            }.padding(12).nativeCard()
        }.buttonStyle(.plain)
    }
}


private struct GoogleDriveRibbon: Shape {
    let points: [CGPoint]
    func path(in rect: CGRect) -> Path {
        var path = Path()
        guard let first = points.first else { return path }
        path.move(to: CGPoint(x: rect.minX + first.x * rect.width, y: rect.minY + first.y * rect.height))
        for point in points.dropFirst() {
            path.addLine(to: CGPoint(x: rect.minX + point.x * rect.width, y: rect.minY + point.y * rect.height))
        }
        path.closeSubpath()
        return path
    }
}

private struct GoogleDriveLogoMark: View {
    var body: some View {
        ZStack {
            GoogleDriveRibbon(points: [
                CGPoint(x: 0.16, y: 0.55), CGPoint(x: 0.39, y: 0.15),
                CGPoint(x: 0.53, y: 0.39), CGPoint(x: 0.30, y: 0.79)
            ]).fill(Color(hex: 0x4285F4))
            GoogleDriveRibbon(points: [
                CGPoint(x: 0.39, y: 0.15), CGPoint(x: 0.62, y: 0.15),
                CGPoint(x: 0.86, y: 0.55), CGPoint(x: 0.63, y: 0.55)
            ]).fill(Color(hex: 0x0F9D58))
            GoogleDriveRibbon(points: [
                CGPoint(x: 0.30, y: 0.55), CGPoint(x: 0.76, y: 0.55),
                CGPoint(x: 0.64, y: 0.79), CGPoint(x: 0.17, y: 0.79)
            ]).fill(Color(hex: 0xF4B400))
        }
        .frame(width: 70, height: 60)
        .shadow(color: .black.opacity(0.16), radius: 2, y: 1)
        .accessibilityLabel("Google Drive")
    }
}

private struct GoogleDriveDeviceTile: View {
    let symbol: String
    var body: some View {
        Image(systemName: symbol)
            .font(.system(size: 27, weight: .light))
            .foregroundStyle(AppPalette.lavender)
            .frame(width: 56, height: 56)
            .background(
                LinearGradient(colors: [AppPalette.card, AppPalette.background], startPoint: .topLeading, endPoint: .bottomTrailing),
                in: RoundedRectangle(cornerRadius: 16)
            )
            .overlay(RoundedRectangle(cornerRadius: 16).stroke(AppPalette.purple.opacity(0.55), lineWidth: 1))
            .shadow(color: AppPalette.purple.opacity(0.16), radius: 8)
    }
}

private struct GoogleDriveSyncIllustration: View {
    @State private var glow = false

    var body: some View {
        ZStack {
            GeometryReader { proxy in
                let midY = proxy.size.height * 0.53
                Path { path in
                    path.move(to: CGPoint(x: 65, y: midY))
                    path.addLine(to: CGPoint(x: proxy.size.width * 0.5 - 74, y: midY))
                    path.move(to: CGPoint(x: proxy.size.width * 0.5 + 74, y: midY))
                    path.addLine(to: CGPoint(x: proxy.size.width - 65, y: midY))
                }
                .stroke(AppPalette.lavender.opacity(0.65), style: StrokeStyle(lineWidth: 1.2, dash: [2, 5]))
                Circle().fill(AppPalette.lavender).frame(width: 5, height: 5)
                    .shadow(color: AppPalette.purple, radius: 6)
                    .position(x: proxy.size.width * 0.29, y: midY)
                Circle().fill(AppPalette.lavender).frame(width: 5, height: 5)
                    .shadow(color: AppPalette.purple, radius: 6)
                    .position(x: proxy.size.width * 0.71, y: midY)
                Circle().fill(.white).frame(width: 3, height: 3)
                    .shadow(color: AppPalette.purple, radius: 5)
                    .position(x: proxy.size.width * 0.25, y: midY + 10)
                Circle().fill(.white).frame(width: 3, height: 3)
                    .shadow(color: AppPalette.purple, radius: 5)
                    .position(x: proxy.size.width * 0.75, y: midY - 10)
            }

            HStack(spacing: 0) {
                GoogleDriveDeviceTile(symbol: "iphone")
                Spacer(minLength: 0)
                ZStack {
                    Circle().fill(AppPalette.purple.opacity(glow ? 0.22 : 0.12))
                        .frame(width: 142, height: 106).blur(radius: 18)
                    Image(systemName: "cloud.fill")
                        .font(.system(size: 112, weight: .regular))
                        .symbolRenderingMode(.palette)
                        .foregroundStyle(Color(hex: 0x6757FF), Color(hex: 0x3433B8))
                        .shadow(color: Color(hex: 0x633DFF).opacity(glow ? 0.75 : 0.45), radius: glow ? 19 : 11)
                    GoogleDriveLogoMark().offset(y: 7)
                }
                .frame(width: 148, height: 132)
                .scaleEffect(glow ? 1.035 : 0.985)
                Spacer(minLength: 0)
                GoogleDriveDeviceTile(symbol: "laptopcomputer")
            }
            .padding(.horizontal, 2)
        }
        .frame(height: 146)
        .onAppear {
            withAnimation(.easeInOut(duration: 1.8).repeatForever(autoreverses: true)) {
                glow = true
            }
        }
    }
}

private struct CloudRefreshOffsetPreferenceKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = nextValue()
    }
}


struct CloudRefreshableScrollView<Content: View>: View {
    let onRefresh: () async -> Void
    @ViewBuilder let content: () -> Content

    @State private var rawPull: CGFloat = 0
    @State private var isDragging = false
    @State private var isRefreshing = false
    @State private var didTriggerPullHaptic = false
    @State private var isAtTop = true
    @State private var dragStartedAtTop = false
    @State private var refreshHeaderHeight: CGFloat = 0

    // A firmer rubber-band pull: the indicator stretches progressively,
    // while the larger trigger distance prevents accidental refreshes.
    private let triggerDistance: CGFloat = 120
    private let refreshingHeaderHeight: CGFloat = 58
    private let pullResistance: CGFloat = 0.45

    var body: some View {
        ScrollView(showsIndicators: false) {
            VStack(spacing: 0) {
                GeometryReader { proxy in
                    Color.clear.preference(
                        key: CloudRefreshOffsetPreferenceKey.self,
                        value: proxy.frame(in: .named("BORARefreshScroll")).minY
                    )
                }
                .frame(height: 0)

                if refreshHeaderHeight > 0.5 {
                    CloudRefreshAnimation(
                        isArmed: rawPull >= triggerDistance,
                        isRefreshing: isRefreshing,
                        pullProgress: isRefreshing ? 1 : min(1, rawPull / triggerDistance)
                    )
                    .frame(maxWidth: .infinity)
                    .frame(height: refreshHeaderHeight)
                    .transition(.identity)
                }
                content()
            }
        }
        .coordinateSpace(name: "BORARefreshScroll")
        .onPreferenceChange(CloudRefreshOffsetPreferenceKey.self) { value in
            isAtTop = value >= -1
        }
        .simultaneousGesture(
            DragGesture(minimumDistance: 24)
                .onChanged { gesture in
                    // Leave ordinary scrolling entirely to SwiftUI/UIKit. Only
                    // observe a deliberate downward pull that starts at the top.
                    guard !isRefreshing,
                          isAtTop,
                          gesture.translation.height > 0,
                          abs(gesture.translation.height) > abs(gesture.translation.width) * 1.15 else { return }

                    if !isDragging {
                        isDragging = true
                        dragStartedAtTop = true
                    }
                    guard dragStartedAtTop else { return }

                    // Use the current pull distance, not the maximum reached.
                    // This lets the spring retract naturally when the finger moves up.
                    let currentPull = max(0, gesture.translation.height)
                    rawPull = currentPull
                    refreshHeaderHeight = min(76, currentPull * pullResistance)

                    if currentPull >= triggerDistance && !didTriggerPullHaptic {
                        didTriggerPullHaptic = true
                        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                    } else if currentPull < triggerDistance {
                        didTriggerPullHaptic = false
                    }
                }
                .onEnded { _ in
                    guard isDragging else { return }
                    let shouldRefresh = dragStartedAtTop &&
                        rawPull >= triggerDistance && !isRefreshing
                    isDragging = false
                    dragStartedAtTop = false

                    if shouldRefresh {
                        UIImpactFeedbackGenerator(style: .light).impactOccurred()
                        Task { await runRefresh() }
                    } else {
                        withAnimation(.interactiveSpring(response: 0.46, dampingFraction: 0.76)) {
                            refreshHeaderHeight = 0
                            rawPull = 0
                            didTriggerPullHaptic = false
                        }
                    }
                }
        )
    }

    @MainActor
    private func runRefresh() async {
        guard !isRefreshing else { return }
        isRefreshing = true
        withAnimation(.spring(response: 0.42, dampingFraction: 0.78)) {
            refreshHeaderHeight = refreshingHeaderHeight
            rawPull = 0
        }

        let startedAt = Date()
        await onRefresh()
        let elapsed = Date().timeIntervalSince(startedAt)
        let minimumDisplayTime = 1.05
        if elapsed < minimumDisplayTime {
            try? await Task.sleep(nanoseconds: UInt64((minimumDisplayTime - elapsed) * 1_000_000_000))
        }

        UINotificationFeedbackGenerator().notificationOccurred(.success)
        withAnimation(.interactiveSpring(response: 0.48, dampingFraction: 0.84)) {
            refreshHeaderHeight = 0
        }
        try? await Task.sleep(nanoseconds: 360_000_000)
        isRefreshing = false
        rawPull = 0
        didTriggerPullHaptic = false
    }
}

private struct CloudRefreshAnimation: View {
    let isArmed: Bool
    let isRefreshing: Bool
    let pullProgress: CGFloat
    @State private var spin = false

    var body: some View {
        GeometryReader { proxy in
            let progress = max(0, min(1, pullProgress))
            let verticalStretch = isRefreshing ? 1 : 1 + progress * 0.55

            ZStack {
                Circle()
                    .stroke(AppPalette.purple.opacity(0.20), lineWidth: 2.5)
                Circle()
                    .trim(from: 0.015, to: isRefreshing ? 0.78 : 0.985)
                    .stroke(
                        AngularGradient(
                            colors: [AppPalette.lavender, AppPalette.purple, AppPalette.pink, AppPalette.lavender],
                            center: .center
                        ),
                        style: StrokeStyle(lineWidth: 2.8, lineCap: .round)
                    )
                    .rotationEffect(.degrees(spin ? 360 : 0))
            }
            .frame(width: 22, height: 22)
            .scaleEffect(x: 1, y: verticalStretch)
            .shadow(color: AppPalette.purple.opacity(isArmed || isRefreshing ? 0.48 : 0.22),
                    radius: isArmed || isRefreshing ? 10 : 4)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .onChange(of: isRefreshing) { _, active in
                if active {
                    spin = false
                    withAnimation(.linear(duration: 0.85).repeatForever(autoreverses: false)) {
                        spin = true
                    }
                } else {
                    withAnimation(.spring(response: 0.3, dampingFraction: 0.8)) {
                        spin = false
                    }
                }
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(isRefreshing ? "Refreshing" : (isArmed ? "Release to refresh" : "Pull to refresh"))
    }
}

private struct DailySpendPoint: Identifiable {
    let day: String
    let amount: Double
    var id: String { day }
}

private struct ThanosDustOverlay: View {
    let progress: CGFloat

    var body: some View {
        Canvas { context, size in
            for index in 0..<92 {
                    let seed = CGFloat(index)
                    let startX = (seed * 37.17).truncatingRemainder(dividingBy: max(size.width, 1))
                    let startY = (seed * 19.73).truncatingRemainder(dividingBy: max(size.height, 1))
                    let direction: CGFloat = seed.truncatingRemainder(dividingBy: 2) == 0 ? 1 : -1
                    let driftX = direction * (18 + (seed.truncatingRemainder(dividingBy: 11) * 5))
                    let driftY = -12 - (seed.truncatingRemainder(dividingBy: 17) * 4)
                    let x = startX + driftX * progress
                    let y = startY + driftY * progress
                    let radius = max(0.7, 2.8 - progress * 1.7 + (seed.truncatingRemainder(dividingBy: 3) * 0.35))
                    let rect = CGRect(x: x, y: y, width: radius * 2, height: radius * 2)
                    let palette: [Color] = [AppPalette.lavender, AppPalette.purple, AppPalette.pink, .white]
                    context.opacity = Double(1 - progress)
                    context.fill(Path(ellipseIn: rect), with: .color(palette[index % palette.count]))
            }
        }
        .blendMode(.screen)
    }
}


private struct SpendingCategory: Identifiable {
    let name: String
    let icon: String
    let amount: Double
    let budget: Double
    var id: String { name }
}

private struct CategoryTrendPoint: Identifiable {
    let month: String
    let category: String
    let amount: Double
    var id: String { "\(category)-\(month)" }
}

struct SpendingScreen: View {
    @EnvironmentObject private var store: BudgetStore
    let onRefresh: () async -> Void
    @State private var selectedMode = "Overview"
    @State private var selectedTrend = "Spending Trend"
    @State private var selectedCategoryTrendMonth: String? = nil
    @State private var trendWindow = "Last 6 Months"
    @State private var searchText = ""
    @State private var categoryFilter = "All"
    @State private var ascending = false
    @State private var visibleCount = 12
    @State private var showFilterOptions = false

    private let chartColors: [Color] = [
        Color(hex: 0xA64CFF), Color(hex: 0x269FE8), Color(hex: 0x19C99A),
        Color(hex: 0xF3B32F), Color(hex: 0xE76BC6), Color(hex: 0x53B6A5)
    ]
    private var monthlyBudget: Double { store.monthlyIncome }
    private var remaining: Double { monthlyBudget - store.expenses }
    private var previousMonthSpent: Double {
        guard let prior = Calendar.current.date(byAdding: .month, value: -1, to: store.selectedMonth) else { return 0 }
        let parts = Calendar.current.dateComponents([.year, .month], from: prior)
        let key = String(format: "%04d-%02d", parts.year ?? 0, parts.month ?? 1)
        return store.entries.filter {
            (($0["date"] as? String) ?? "").hasPrefix(key) &&
            ($0["type"] as? String) == "expense"
        }.reduce(0) { $0 + number($1["amount"]) }
    }
    private var averagePerDay: Double {
        let days = Calendar.current.isDate(store.selectedMonth, equalTo: Date(), toGranularity: .month)
            ? max(1, Calendar.current.component(.day, from: Date()))
            : max(1, Calendar.current.range(of: .day, in: .month, for: store.selectedMonth)?.count ?? 30)
        return store.expenses / Double(days)
    }
    private var spentByCategory: [SpendingCategory] {
        let grouped = Dictionary(grouping: store.monthEntries.filter { ($0["type"] as? String) == "expense" },
                                 by: { ($0["category"] as? String) ?? "Other" })
        return grouped.map { name, values in
            let amount = values.reduce(0) { $0 + number($1["amount"]) }
            let item = store.categories.first { ($0["name"] as? String) == name }
            return SpendingCategory(name: name, icon: (item?["icon"] as? String) ?? "💸",
                                    amount: amount, budget: item.map { store.budgetAmount(for: $0) } ?? 0)
        }.sorted { $0.amount > $1.amount }
    }
    private var spendingByType: [(title: String, amount: Double, tint: Color)] {
        let definitions: [(String, Color)] = [
            ("Commitments", AppPalette.purple),
            ("Monthly Out", Color(hex: 0x2AACEB)),
            ("Savings", AppPalette.green),
            ("Investment", Color(hex: 0xF0C840)),
            ("Emergency", AppPalette.pink)
        ]
        return definitions.compactMap { title, tint in
            let total = store.monthEntries
                .filter { ($0["type"] as? String) == "expense" &&
                    typeName(for: ($0["category"] as? String) ?? "Other") == title }
                .reduce(0) { $0 + number($1["amount"]) }
            return total > 0 ? (title: title, amount: total, tint: tint) : nil
        }
    }

    private var trendMonths: [MonthlySpendBar] {
        let count = trendWindow == "Last 12 Months" ? 12 : 6
        return (0..<count).reversed().compactMap { offset in
            guard let date = Calendar.current.date(byAdding: .month, value: -offset, to: store.selectedMonth) else { return nil }
            let parts = Calendar.current.dateComponents([.year, .month], from: date)
            let key = String(format: "%04d-%02d", parts.year ?? 0, parts.month ?? 1)
            let amount = store.entries.filter { (($0["date"] as? String) ?? "").hasPrefix(key) && ($0["type"] as? String) == "expense" }
                .reduce(0) { $0 + number($1["amount"]) }
            return MonthlySpendBar(label: date.formatted(.dateTime.month(.abbreviated)), amount: amount, selected: offset == 0)
        }
    }
    private var categoryTrendPoints: [CategoryTrendPoint] {
        let count = trendWindow == "Last 12 Months" ? 12 : 6
        let months: [(key: String, label: String)] = (0..<count).reversed().compactMap { offset in
            guard let date = Calendar.current.date(byAdding: .month, value: -offset, to: store.selectedMonth) else { return nil }
            let parts = Calendar.current.dateComponents([.year, .month], from: date)
            let key = String(format: "%04d-%02d", parts.year ?? 0, parts.month ?? 1)
            return (key, date.formatted(.dateTime.month(.abbreviated)))
        }

        var totalsByCategory: [String: [String: Double]] = [:]
        for entry in store.entries where (entry["type"] as? String) == "expense" {
            let dateKey = entry["date"] as? String ?? ""
            let monthKey = String(dateKey.prefix(7))
            guard months.contains(where: { $0.key == monthKey }) else { continue }
            let category = entry["category"] as? String ?? "Other"
            totalsByCategory[category, default: [:]][monthKey, default: 0] += number(entry["amount"])
        }

        let topCategories = totalsByCategory.map { name, monthlyTotals in
            (name: name, total: monthlyTotals.values.reduce(0, +))
        }.sorted { $0.total > $1.total }.prefix(5).map(\.name)

        return months.flatMap { month in
            topCategories.map { category in
                CategoryTrendPoint(
                    month: month.label,
                    category: category,
                    amount: totalsByCategory[category]?[month.key] ?? 0
                )
            }
        }
    }

    private var categoryTrendNames: [String] {
        var names: [String] = []
        for point in categoryTrendPoints where !names.contains(point.category) {
            names.append(point.category)
        }
        return names
    }

    private var monthlyValues: [Double] { trendMonths.map(\.amount) }
    private var highestMonth: Double { monthlyValues.max() ?? 0 }
    private var lowestMonth: Double { monthlyValues.filter { $0 > 0 }.min() ?? 0 }
    private var filteredEntries: [[String: Any]] {
        let needle = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let rows = store.monthEntries.filter { entry in
            let name = (entry["category"] as? String) ?? ""
            let entryType = (entry["type"] as? String) ?? "expense"
            guard needle.isEmpty || name.lowercased().contains(needle) ||
                    ((entry["note"] as? String) ?? "").lowercased().contains(needle) else { return false }
            if categoryFilter == "All" { return true }
            if categoryFilter == "Savings" { return entryType == "saving" }
            if categoryFilter == "Income" { return entryType == "income" }
            return entryType == "expense" && typeName(for: name) == categoryFilter
        }
        return rows.sorted {
            let left = $0["date"] as? String ?? ""
            let right = $1["date"] as? String ?? ""
            return ascending ? left < right : left > right
        }
    }
    private var visibleEntries: [[String: Any]] { Array(filteredEntries.prefix(visibleCount)) }

    private func typeName(for category: String) -> String {
        guard let item = store.categories.first(where: { ($0["name"] as? String) == category }) else { return "Monthly Out" }
        let group = (item["group"] as? String ?? "").lowercased()
        if (item["fixedEnabled"] as? Bool) == true || group.contains("fixed") || group.contains("commit") { return "Commitments" }
        if group.contains("invest") { return "Investment" }
        if (item["kind"] as? String) == "saving" || group.contains("saving") { return "Savings" }
        if group.contains("emergency") { return "Emergency" }
        return "Monthly Out"
    }

    var body: some View {
        CloudRefreshableScrollView(onRefresh: onRefresh) {
            VStack(alignment: .leading, spacing: 13) {
                HStack(alignment: .center) {
                    ScreenTitle(title: "Spending", subtitle: "Track · Analyze · Manage")
                    Spacer(minLength: 4)
                    monthMenu
                }
                spendingSummary
                ShiftTabBar(titles: ["Overview", "Transactions", "Trends"],
                            values: ["Overview", "Transactions", "Trends"], selection: $selectedMode)
                Group {
                    if selectedMode == "Transactions" {
                        transactionsContent
                    } else if selectedMode == "Trends" {
                        trendsContent
                    } else {
                        overviewContent
                    }
                }
                .transition(.asymmetric(insertion: .opacity.combined(with: .move(edge: .trailing)),
                                        removal: .opacity.combined(with: .move(edge: .leading))))
            }
            .padding(.horizontal, 16)
            .padding(.top, 15)
            .padding(.bottom, 25)
            .animation(.spring(response: 0.38, dampingFraction: 0.86), value: selectedMode)
        }
        .confirmationDialog("Filter Transactions", isPresented: $showFilterOptions, titleVisibility: .visible) {
            ForEach(["All", "Commitments", "Monthly Out", "Savings", "Investment", "Emergency", "Income"], id: \.self) { value in
                Button(value) { categoryFilter = value; visibleCount = 6 }
            }
        }
    }

    private var monthMenu: some View {
        HStack {
            Spacer()
            Menu {
                ForEach(-6...6, id: \.self) { offset in
                    let date = Calendar.current.date(byAdding: .month, value: offset, to: Date()) ?? Date()
                    Button { store.selectedMonth = date } label: { Text(date.formatted(.dateTime.month(.abbreviated).year())) }
                }
            } label: {
                Label(store.selectedMonth.formatted(.dateTime.month(.abbreviated).year()), systemImage: "calendar")
                    .font(.system(size: 11, weight: .semibold)).foregroundStyle(AppPalette.text)
                    .padding(.horizontal, 12).padding(.vertical, 9).background(AppPalette.card, in: Capsule())
                    .glassEffect(.regular.tint(AppPalette.purple.opacity(0.08)), in: Capsule())
            }
        }
    }

    private var spendingSummary: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Total Spent").font(.system(size: 12, weight: .semibold)).foregroundStyle(.white.opacity(0.82))
                Text(money(store.expenses)).font(.system(size: 28, weight: .bold, design: .rounded)).foregroundStyle(.white)
                    .lineLimit(1).minimumScaleFactor(0.7)
                Text("of \(money(monthlyBudget)) Budget").font(.system(size: 10)).foregroundStyle(.white.opacity(0.8))
            }
            Spacer(minLength: 0)
            ZStack {
                Circle().stroke(.white.opacity(0.18), lineWidth: 8)
                Circle().trim(from: 0, to: monthlyBudget > 0 ? min(1, store.expenses / monthlyBudget) : 0)
                    .stroke(AppPalette.green, style: StrokeStyle(lineWidth: 8, lineCap: .round)).rotationEffect(.degrees(-90))
                VStack(spacing: 1) {
                    Text("\(Int(monthlyBudget > 0 ? min(100, store.expenses / monthlyBudget * 100) : 0))%")
                        .font(.system(size: 14, weight: .bold)).foregroundStyle(.white)
                    Text("Used").font(.system(size: 9)).foregroundStyle(.white.opacity(0.82))
                }
            }.frame(width: 68, height: 68)
            Rectangle().fill(.white.opacity(0.28)).frame(width: 1, height: 62)
            VStack(alignment: .leading, spacing: 7) {
                summaryLegend("Remaining", money(remaining), AppPalette.green)
                summaryLegend("Budget", money(monthlyBudget), AppPalette.lavender)
                summaryLegend("Avg / Day", money(averagePerDay), AppPalette.pink)
            }.frame(width: 115)
        }
        .padding(15)
        .background {
            RoundedRectangle(cornerRadius: 25, style: .continuous)
                .fill(LinearGradient(colors: [Color(hex: 0x113D7A), Color(hex: 0x162B70), Color(hex: 0x7D20A6)],
                                     startPoint: .topLeading, endPoint: .bottomTrailing))
                .overlay {
                    RoundedRectangle(cornerRadius: 25, style: .continuous)
                        .fill(RadialGradient(colors: [Color(hex: 0x12D7F4).opacity(0.34), .clear],
                                             center: .leading, startRadius: 0, endRadius: 205))
                }
                .overlay {
                    RoundedRectangle(cornerRadius: 25, style: .continuous)
                        .fill(RadialGradient(colors: [Color(hex: 0xE548D0).opacity(0.37), .clear],
                                             center: .trailing, startRadius: 0, endRadius: 220))
                }
        }
        .overlay(RoundedRectangle(cornerRadius: 25).stroke(.white.opacity(0.22), lineWidth: 1))
        .glassEffect(.regular.tint(AppPalette.purple.opacity(0.14)), in: RoundedRectangle(cornerRadius: 25, style: .continuous))
    }

    private func summaryLegend(_ title: String, _ value: String, _ tint: Color) -> some View {
        HStack(spacing: 5) {
            Circle().fill(tint).frame(width: 6, height: 6)
            Text(title).font(.system(size: 9)).foregroundStyle(.white.opacity(0.88))
            Spacer(minLength: 1)
            Text(value).font(.system(size: 9, weight: .bold)).foregroundStyle(.white).lineLimit(1).minimumScaleFactor(0.7)
        }
    }

    private var overviewContent: some View {
        VStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Label("Spending by Category", systemImage: "chart.pie.fill").font(.system(size: 14, weight: .bold))
                    Spacer()
                    Button { selectedMode = "Transactions" } label: {
                        Label("View All", systemImage: "chevron.right").font(.system(size: 10, weight: .medium)).foregroundStyle(AppPalette.muted)
                    }.buttonStyle(.plain)
                }
                if spentByCategory.isEmpty {
                    EmptyCard(text: "Add expenses this month to see spending by category.")
                } else {
                    HStack(spacing: 10) {
                        categoryDonut
                        Rectangle().fill(AppPalette.stroke).frame(width: 1, height: 142)
                        VStack(alignment: .leading, spacing: 9) {
                            ForEach(Array(spentByCategory.prefix(5).enumerated()), id: \.offset) { index, item in
                                HStack(spacing: 6) {
                                    Text(item.icon).font(.system(size: 13)).frame(width: 21)
                                    Text(item.name).font(.system(size: 10)).lineLimit(1)
                                    Spacer(minLength: 1)
                                    Text(money(item.amount)).font(.system(size: 10, weight: .bold)).lineLimit(1)
                                    Text(String(format: "%.0f%%", store.expenses > 0 ? item.amount / store.expenses * 100 : 0))
                                        .font(.system(size: 9, weight: .bold))
                                        .foregroundStyle(chartColors[index % chartColors.count])
                                        .frame(width: 35, alignment: .trailing)
                                }
                            }
                        }
                    }
                }
            }.padding(13).nativeCard()

            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Label("Recent Transactions", systemImage: "clock.arrow.circlepath").font(.system(size: 14, weight: .bold))
                    Spacer()
                    Button("View All") { selectedMode = "Transactions" }.font(.system(size: 10, weight: .medium)).foregroundStyle(AppPalette.muted)
                }
                if store.monthEntries.isEmpty {
                    EmptyCard(text: "Your recent transactions will appear here.")
                } else {
                    ForEach(Array(store.monthEntries.sorted { (($0["date"] as? String) ?? "") > (($1["date"] as? String) ?? "") }.prefix(3).enumerated()), id: \.offset) { _, entry in
                        transactionRow(entry, compact: true)
                    }
                }
            }.padding(13).nativeCard()

            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 7) {
                    Label("Spending Insight", systemImage: "scope").font(.system(size: 12, weight: .bold))
                    Text("You recorded \(money(store.expenses)) in expenses this month.")
                        .font(.system(size: 10)).foregroundStyle(AppPalette.muted)
                }.frame(maxWidth: .infinity, alignment: .leading).padding(12).nativeCard()
                VStack(alignment: .leading, spacing: 7) {
                    Label("Bora AI Tip", systemImage: "sparkles").font(.system(size: 12, weight: .bold)).foregroundStyle(AppPalette.lavender)
                    Text(spentByCategory.first.map { "\($0.name) is your largest expense category this month." } ?? "Add expenses to get a useful BORA spending tip.")
                        .font(.system(size: 10)).foregroundStyle(AppPalette.muted)
                }.frame(maxWidth: .infinity, alignment: .leading).padding(12).nativeCard()
            }
        }
    }

    private var categoryDonut: some View {
        Chart(Array(spentByCategory.prefix(5).enumerated()), id: \.offset) { index, item in
            if item.amount > 0 {
                SectorMark(angle: .value("Spent", item.amount), innerRadius: .ratio(0.64), angularInset: 2)
                    .foregroundStyle(chartColors[index % chartColors.count])
            }
        }
        .overlay {
            VStack(spacing: 3) {
                Text(money(store.expenses)).font(.system(size: 14, weight: .bold, design: .rounded)).lineLimit(1).minimumScaleFactor(0.6)
                Text("Total Spent").font(.system(size: 8)).foregroundStyle(AppPalette.muted)
            }.frame(width: 70)
        }
        .frame(width: 116, height: 116)
    }

    private var transactionIncomeTotal: Double {
        filteredEntries.filter { ($0["type"] as? String) == "income" }
            .reduce(0) { $0 + number($1["amount"]) }
    }

    private var transactionOutflowTotal: Double {
        filteredEntries.filter { ($0["type"] as? String) == "expense" }
            .reduce(0) { $0 + number($1["amount"]) }
    }

    private var transactionsContent: some View {
        VStack(spacing: 10) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 7) {
                    ForEach(["All", "Commitments", "Monthly Out", "Savings", "Investment", "Emergency", "Income"] as [String], id: \.self) { item in
                        Button {
                            withAnimation(.spring(response: 0.28, dampingFraction: 0.82)) {
                                categoryFilter = item
                                visibleCount = 12
                            }
                            UISelectionFeedbackGenerator().selectionChanged()
                        } label: {
                            HStack(spacing: 5) {
                                Image(systemName: filterSymbol(for: item))
                                    .font(.system(size: 9, weight: .semibold))
                                Text(item).font(.system(size: 10, weight: .semibold))
                            }
                            .foregroundStyle(categoryFilter == item ? .white : filterTint(for: item))
                            .padding(.horizontal, 11).padding(.vertical, 8)
                            .background {
                                if categoryFilter == item {
                                    LinearGradient(colors: [Color(hex: 0xF0A13A), AppPalette.purple],
                                                   startPoint: .leading, endPoint: .trailing)
                                } else {
                                    AppPalette.card
                                }
                            }
                            .clipShape(Capsule())
                            .overlay(Capsule().stroke(AppPalette.stroke, lineWidth: 1))
                        }.buttonStyle(.plain)
                    }
                }
                .padding(.vertical, 1)
            }

            HStack(spacing: 9) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(AppPalette.muted)
                TextField("Search transactions", text: $searchText)
                    .font(.system(size: 12, weight: .medium))
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                if !searchText.isEmpty {
                    Button { searchText = "" } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(AppPalette.muted)
                    }.buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .background(AppPalette.card.opacity(0.78), in: RoundedRectangle(cornerRadius: 13))
            .overlay(RoundedRectangle(cornerRadius: 13).stroke(AppPalette.stroke, lineWidth: 1))

            VStack(spacing: 0) {
                HStack(alignment: .center, spacing: 8) {
                    Text("Transactions (\(filteredEntries.count))")
                        .font(.system(size: 13, weight: .bold))
                    Button {
                        withAnimation(.smooth(duration: 0.22)) { ascending.toggle() }
                    } label: {
                        Label(ascending ? "Oldest" : "Newest", systemImage: "arrow.up.arrow.down")
                            .font(.system(size: 9, weight: .semibold)).foregroundStyle(AppPalette.lavender)
                            .padding(.horizontal, 8).padding(.vertical, 4)
                            .background(AppPalette.purple.opacity(0.12), in: Capsule())
                    }.buttonStyle(.plain)
                    Spacer(minLength: 4)
                    HStack(spacing: 10) {
                        VStack(alignment: .trailing, spacing: 2) {
                            Text("Income").font(.system(size: 8, weight: .medium)).foregroundStyle(AppPalette.muted)
                            Text("+\(money(transactionIncomeTotal))")
                                .font(.system(size: 11, weight: .bold)).foregroundStyle(AppPalette.green)
                                .lineLimit(1).minimumScaleFactor(0.72)
                        }
                        VStack(alignment: .trailing, spacing: 2) {
                            Text("Expense").font(.system(size: 8, weight: .medium)).foregroundStyle(AppPalette.muted)
                            Text("−\(money(transactionOutflowTotal))")
                                .font(.system(size: 11, weight: .bold)).foregroundStyle(AppPalette.text)
                                .lineLimit(1).minimumScaleFactor(0.72)
                        }
                    }
                }.padding(.horizontal, 13).padding(.vertical, 12)
                Divider().overlay(AppPalette.stroke)
                if visibleEntries.isEmpty {
                    Text("No transactions match this filter.")
                        .font(.system(size: 11)).foregroundStyle(AppPalette.muted).padding(18)
                } else {
                    VStack(spacing: 7) {
                        ForEach(Array(visibleEntries.enumerated()), id: \.offset) { _, entry in
                            transactionRow(entry, compact: false)
                        }
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 8)
                }
                if filteredEntries.count > visibleCount {
                    Button {
                        withAnimation(.smooth(duration: 0.3)) { visibleCount += 6 }
                    } label: {
                        Label("Load More", systemImage: "chevron.down")
                            .font(.system(size: 11, weight: .semibold)).foregroundStyle(AppPalette.text)
                            .padding(.horizontal, 18).padding(.vertical, 9)
                            .background(AppPalette.card, in: Capsule())
                    }.padding(12)
                }
            }.nativeCard()
        }
    }

    private func filterSymbol(for value: String) -> String {
        switch value {
        case "Commitments": return "square.stack.3d.up.fill"
        case "Monthly Out": return "calendar"
        case "Savings": return "leaf.fill"
        case "Investment": return "chart.bar.fill"
        case "Emergency": return "light.beacon.max.fill"
        case "Income": return "arrow.down.left"
        default: return "line.3.horizontal.decrease"
        }
    }

    private func filterTint(for value: String) -> Color {
        switch value {
        case "Commitments": return AppPalette.lavender
        case "Monthly Out": return Color(hex: 0x42C7F5)
        case "Savings": return AppPalette.green
        case "Investment": return Color(hex: 0xE8B936)
        case "Emergency": return AppPalette.pink
        case "Income": return AppPalette.green
        default: return AppPalette.muted
        }
    }

    private func transactionRow(_ entry: [String: Any], compact: Bool) -> some View {
        let category = (entry["category"] as? String) ?? "Expense"
        let type = (entry["type"] as? String) ?? "expense"
        let amount = number(entry["amount"])
        let icon = store.categories.first(where: { ($0["name"] as? String) == category }).flatMap { $0["icon"] as? String } ?? "💸"
        let entryID = entry["id"] as? String ?? ""

        return HStack(spacing: 9) {
            Text(icon).font(.system(size: compact ? 17 : 19))
                .frame(width: compact ? 32 : 40, height: compact ? 32 : 40)
                .background(AppPalette.purple.opacity(0.16), in: RoundedRectangle(cornerRadius: 12))
            VStack(alignment: .leading, spacing: 3) {
                let trimmedNote = ((entry["note"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                Text(category).font(.system(size: 12, weight: .semibold)).foregroundStyle(AppPalette.text).lineLimit(1)
                Text("\((entry["date"] as? String) ?? "") · \(trimmedNote.isEmpty ? type.capitalized : trimmedNote)")
                    .font(.system(size: 9)).foregroundStyle(AppPalette.muted).lineLimit(1)
            }
            Spacer(minLength: 3)
            if !compact {
                Text(type == "income" ? "Income" : typeName(for: category))
                    .font(.system(size: 8, weight: .semibold))
                    .foregroundStyle(type == "income" ? AppPalette.green : filterTint(for: typeName(for: category)))
                    .padding(.horizontal, 7).padding(.vertical, 5)
                    .background((type == "income" ? AppPalette.green : filterTint(for: typeName(for: category))).opacity(0.13), in: Capsule())
                    .lineLimit(1)
            }
            Text((type == "income" ? "+" : "−") + money(amount))
                .font(.system(size: 11, weight: .bold))
                .foregroundStyle(type == "income" ? AppPalette.green : AppPalette.text)
                .lineLimit(1).minimumScaleFactor(0.72)
        }
        .padding(.horizontal, compact ? 0 : 10)
        .padding(.vertical, compact ? 6 : 9)
        .frame(maxWidth: .infinity)
        .background(compact ? Color.clear : AppPalette.card.opacity(0.92),
                    in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay {
            if !compact {
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .stroke(AppPalette.stroke.opacity(0.75), lineWidth: 1)
            }
        }
        .contentShape(Rectangle())
        .frame(minHeight: compact ? 42 : 62)
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        .contextMenu {
            if !compact && !entryID.isEmpty {
                Button {
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    NotificationCenter.default.post(name: .budgetOSRequestEditEntry, object: entryID)
                } label: {
                    Label("Edit transaction", systemImage: "pencil")
                }
                Button(role: .destructive) {
                    UINotificationFeedbackGenerator().notificationOccurred(.warning)
                    withAnimation(.spring(response: 0.32, dampingFraction: 0.84)) {
                        store.deleteEntry(entryID)
                    }
                } label: {
                    Label("Delete transaction", systemImage: "trash")
                }
            }
        }
    }

    private func footerMetric(_ title: String, _ amount: String, _ color: Color) -> some View {
        VStack(spacing: 4) {
            Text(title).font(.system(size: 9)).foregroundStyle(AppPalette.muted)
            Text(amount).font(.system(size: 11, weight: .bold)).foregroundStyle(color).lineLimit(1).minimumScaleFactor(0.65)
        }.frame(maxWidth: .infinity)
    }

    private var trendsContent: some View {
        VStack(spacing: 10) {
            HStack(spacing: 8) {
                ShiftTabBar(titles: ["Spending Trend", "Category Trend"],
                            values: ["Spending Trend", "Category Trend"],
                            selection: $selectedTrend, compact: true, showsIcons: false)
                Spacer(minLength: 2)
                Menu {
                    Button("Monthly") { withAnimation(.smooth(duration: 0.3)) { trendWindow = "Last 6 Months" } }
                    Button("Yearly") { withAnimation(.smooth(duration: 0.3)) { trendWindow = "Last 12 Months" } }
                } label: {
                    HStack(spacing: 5) {
                        Text(trendWindow == "Last 12 Months" ? "Yearly" : "Monthly")
                        Image(systemName: "chevron.down").font(.system(size: 8, weight: .bold))
                    }
                    .font(.system(size: 9, weight: .semibold)).foregroundStyle(AppPalette.text)
                    .padding(.horizontal, 10).padding(.vertical, 7)
                    .background(AppPalette.card, in: Capsule())
                    .overlay(Capsule().stroke(AppPalette.stroke, lineWidth: 1))
                }
            }

            if selectedTrend == "Spending Trend" {
                VStack(alignment: .leading, spacing: 7) {
                    Label("Monthly Spending Trend", systemImage: "chart.line.uptrend.xyaxis")
                        .font(.system(size: 13, weight: .bold))
                    HStack(spacing: 8) {
                        Text(money(store.expenses))
                            .font(.system(size: 23, weight: .bold, design: .rounded))
                        let change = previousMonthSpent > 0 ? (store.expenses - previousMonthSpent) / previousMonthSpent * 100 : 0
                        HStack(spacing: 4) {
                            if previousMonthSpent > 0 {
                                Image(systemName: change <= 0 ? "arrow.down" : "arrow.up")
                                Text(String(format: "%.0f%% vs %@", abs(change), Calendar.current.date(byAdding: .month, value: -1, to: store.selectedMonth)?.formatted(.dateTime.month(.abbreviated)) ?? "last month"))
                            } else {
                                Image(systemName: "minus")
                                Text("No comparison")
                            }
                        }
                        .font(.system(size: 8, weight: .semibold))
                        .foregroundStyle(previousMonthSpent > 0 ? (change <= 0 ? AppPalette.green : AppPalette.pink) : AppPalette.muted)
                        .padding(.horizontal, 8).padding(.vertical, 5)
                        .background((previousMonthSpent > 0 ? (change <= 0 ? AppPalette.green : AppPalette.pink) : AppPalette.muted).opacity(0.13), in: Capsule())
                        Spacer(minLength: 0)
                    }
                    Chart {
                        RuleMark(y: .value("Budget", monthlyBudget))
                            .foregroundStyle(Color(hex: 0x22D3D7))
                            .lineStyle(StrokeStyle(lineWidth: 1.4, dash: [5, 4]))
                            .annotation(position: .top, alignment: .trailing) {
                                Text("Budget \(money(monthlyBudget))").font(.system(size: 8, weight: .semibold))
                                    .foregroundStyle(Color(hex: 0x22D3D7)).padding(4).background(AppPalette.card, in: Capsule())
                            }
                        ForEach(trendMonths) { point in
                            AreaMark(x: .value("Month", point.label), y: .value("Spent", point.amount))
                                .foregroundStyle(LinearGradient(colors: [AppPalette.purple.opacity(0.36), AppPalette.purple.opacity(0.02)], startPoint: .top, endPoint: .bottom))
                                .interpolationMethod(.catmullRom)
                            LineMark(x: .value("Month", point.label), y: .value("Spent", point.amount))
                                .foregroundStyle(AppPalette.purple).lineStyle(StrokeStyle(lineWidth: 2.2))
                                .interpolationMethod(.catmullRom)
                            PointMark(x: .value("Month", point.label), y: .value("Spent", point.amount))
                                .foregroundStyle(AppPalette.lavender).symbolSize(35)
                        }
                    }
                    .chartYAxis { AxisMarks(position: .leading) }
                    .chartXAxis { AxisMarks { AxisValueLabel().foregroundStyle(AppPalette.muted) } }
                    .frame(height: 112)
                    HStack {
                        Label("Spending", systemImage: "circle.fill").foregroundStyle(AppPalette.purple)
                        Spacer()
                        Label("Budget", systemImage: "line.diagonal").foregroundStyle(Color(hex: 0x22D3D7))
                    }.font(.system(size: 9, weight: .medium))
                }
                .padding(13).nativeCard()
            } else {
                VStack(alignment: .leading, spacing: 14) {
                    HStack {
                        Label("Category Spending Trend", systemImage: "chart.line.uptrend.xyaxis")
                            .font(.system(size: 13, weight: .bold))
                        Spacer()
                        Text("Top Categories").font(.system(size: 8, weight: .medium)).foregroundStyle(AppPalette.muted)
                    }
                    if categoryTrendPoints.isEmpty {
                        EmptyCard(text: "No category spending history is available for this period yet.")
                    } else {
                        Chart {
                            ForEach(categoryTrendPoints) { point in
                                LineMark(
                                    x: .value("Month", point.month),
                                    y: .value("Spent", point.amount),
                                    series: .value("Category", point.category)
                                )
                                .foregroundStyle(by: .value("Category", point.category))
                                .interpolationMethod(.catmullRom)
                                .lineStyle(StrokeStyle(lineWidth: 2.2))
                                PointMark(x: .value("Month", point.month), y: .value("Spent", point.amount))
                                    .foregroundStyle(by: .value("Category", point.category))
                                    .symbolSize(28)
                            }
                            if let selectedMonth = selectedCategoryTrendMonth {
                                RuleMark(x: .value("Selected month", selectedMonth))
                                    .foregroundStyle(AppPalette.text.opacity(0.72))
                                    .lineStyle(StrokeStyle(lineWidth: 1.5, dash: [4, 3]))
                                    .annotation(position: .top, spacing: 6) {
                                        Text(selectedMonth)
                                            .font(.system(size: 9, weight: .bold))
                                            .foregroundStyle(AppPalette.text)
                                            .padding(.horizontal, 8).padding(.vertical, 5)
                                            .background(AppPalette.card, in: Capsule())
                                            .overlay(Capsule().stroke(AppPalette.stroke, lineWidth: 1))
                                    }
                            }
                        }
                        .chartXSelection(value: $selectedCategoryTrendMonth)
                        .chartLegend(.hidden)
                        .chartForegroundStyleScale(
                            domain: categoryTrendNames,
                            range: categoryTrendNames.indices.map { chartColors[$0 % chartColors.count] }
                        )
                        .chartYAxis {
                            AxisMarks(position: .leading) { value in
                                AxisGridLine().foregroundStyle(AppPalette.stroke.opacity(0.65))
                                AxisValueLabel().font(.system(size: 9, weight: .medium))
                                    .foregroundStyle(AppPalette.muted)
                            }
                        }
                        .chartXAxis {
                            AxisMarks(values: .automatic(desiredCount: trendWindow == "Last 12 Months" ? 6 : 6)) {
                                AxisGridLine().foregroundStyle(.clear)
                                AxisValueLabel().font(.system(size: 10, weight: .medium))
                                    .foregroundStyle(AppPalette.muted)
                            }
                        }
                        .frame(height: 218)
                        .padding(.top, 8)
                        if let selectedMonth = selectedCategoryTrendMonth {
                            let selectedPoints = categoryTrendPoints.filter { $0.month == selectedMonth }
                            if !selectedPoints.isEmpty {
                                VStack(alignment: .leading, spacing: 7) {
                                    Text(selectedMonth)
                                        .font(.system(size: 10, weight: .bold))
                                        .foregroundStyle(AppPalette.text)
                                    ForEach(selectedPoints) { point in
                                        HStack(spacing: 7) {
                                            Circle().fill(chartColors[categoryTrendNames.firstIndex(of: point.category).map { $0 % chartColors.count } ?? 0])
                                                .frame(width: 6, height: 6)
                                            Text(point.category).font(.system(size: 10, weight: .medium))
                                                .foregroundStyle(AppPalette.muted)
                                            Spacer()
                                            Text(money(point.amount)).font(.system(size: 11, weight: .bold, design: .rounded))
                                                .foregroundStyle(AppPalette.text)
                                        }
                                    }
                                }
                                .padding(10)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .background(AppPalette.purple.opacity(0.08), in: RoundedRectangle(cornerRadius: 12))
                            }
                        } else {
                            Text("Tap or drag across the chart to inspect exact amounts.")
                                .font(.system(size: 9, weight: .medium))
                                .foregroundStyle(AppPalette.muted)
                        }
                        LazyVGrid(columns: [GridItem(.flexible(), alignment: .leading),
                                             GridItem(.flexible(), alignment: .leading)],
                                  alignment: .leading, spacing: 13) {
                            ForEach(Array(categoryTrendNames.enumerated()), id: \.element) { index, name in
                                HStack(spacing: 6) {
                                    Circle().fill(chartColors[index % chartColors.count]).frame(width: 7, height: 7)
                                    Text(name).font(.system(size: 9, weight: .medium))
                                        .foregroundStyle(AppPalette.muted)
                                        .lineLimit(1).minimumScaleFactor(0.72)
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.vertical, 3)
                            }
                        }
                        .padding(.top, 7)
                        Text("Showing up to five highest-spending categories in the selected period.")
                            .font(.system(size: 9)).foregroundStyle(AppPalette.muted)
                    }
                }
                .padding(13).nativeCard()
            }

            HStack(spacing: 8) {
                trendMetric("Avg / Day", money(averagePerDay), "calendar", AppPalette.lavender)
                trendMetric("Highest", money(highestMonth), "chart.line.uptrend.xyaxis", AppPalette.pink)
                trendMetric("Lowest", money(lowestMonth), "chart.line.downtrend.xyaxis", AppPalette.green)
            }
            VStack(alignment: .leading, spacing: 8) {
                Label("Spending by Type", systemImage: "chart.pie.fill").font(.system(size: 14, weight: .bold))
                if spendingByType.isEmpty {
                    EmptyCard(text: "Add expenses this month to see spending by type.")
                } else {
                    HStack(spacing: 9) {
                        Chart(Array(spendingByType.enumerated()), id: \.offset) { _, item in
                            SectorMark(angle: .value("Spent", item.amount), innerRadius: .ratio(0.62), angularInset: 2)
                                .foregroundStyle(item.tint)
                        }
                        .frame(width: 112, height: 112)
                        VStack(alignment: .leading, spacing: 7) {
                            ForEach(Array(spendingByType.enumerated()), id: \.offset) { _, item in
                                HStack(spacing: 5) {
                                    Circle().fill(item.tint).frame(width: 7, height: 7)
                                    Text(item.title).font(.system(size: 9)).lineLimit(1)
                                    Spacer(minLength: 1)
                                    Text(money(item.amount)).font(.system(size: 9, weight: .semibold))
                                    Text(String(format: "%.1f%%", store.expenses > 0 ? item.amount / store.expenses * 100 : 0))
                                        .font(.system(size: 8)).foregroundStyle(AppPalette.muted).frame(width: 31, alignment: .trailing)
                                }
                            }
                        }
                    }
                }
            }.padding(13).nativeCard()
        }
    }

    private func trendMetric(_ title: String, _ amount: String, _ symbol: String, _ tint: Color) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            Image(systemName: symbol).font(.system(size: 16, weight: .semibold)).foregroundStyle(tint)
            Text(amount).font(.system(size: 12, weight: .bold, design: .rounded)).foregroundStyle(AppPalette.text).lineLimit(1).minimumScaleFactor(0.65)
            Text(title).font(.system(size: 9)).foregroundStyle(AppPalette.muted)
        }.frame(maxWidth: .infinity, alignment: .leading)
            .frame(height: 78, alignment: .topLeading)
            .padding(10).nativeCard()
    }
}



private struct NetWorthBucket: Identifiable {
    let title: String
    let amount: Double
    let tint: Color
    var id: String { title }
}

private struct NetWorthTrendPoint: Identifiable {
    let month: String
    let value: Double
    var id: String { month }
}

struct NetWorthScreen: View {
    @EnvironmentObject private var store: BudgetStore
    @AppStorage("budgetos.hideNetWorthValues") private var hideNetWorthValues = false
    @State private var netWorthTrendWindow = "Last 6 Months"
    let onAddAsset: () -> Void
    let onAddLiability: () -> Void
    let onManageHoldings: () -> Void
    let onRefresh: () async -> Void

    private var netWorth: Double { store.assetsTotal - store.liabilitiesTotal }
    private var trendRows: [[String: Any]] { store.netWorthSnapshots.sorted { ($0["month"] as? String ?? "") < ($1["month"] as? String ?? "") } }
    private var netWorthTrendMonths: [(key: String, label: String)] {
        let count = netWorthTrendWindow == "Last 12 Months" ? 12 : 6
        return (0..<count).reversed().compactMap { offset in
            guard let date = Calendar.current.date(byAdding: .month, value: -offset, to: store.selectedMonth) else { return nil }
            let parts = Calendar.current.dateComponents([.year, .month], from: date)
            let key = String(format: "%04d-%02d", parts.year ?? 0, parts.month ?? 1)
            return (key, date.formatted(.dateTime.month(.abbreviated)))
        }
    }
    private var netWorthTrendPoints: [NetWorthTrendPoint] {
        netWorthTrendMonths.compactMap { month in
            guard let snapshot = trendRows.first(where: { ($0["month"] as? String) == month.key }) else { return nil }
            return NetWorthTrendPoint(month: month.label, value: number(snapshot["netWorth"]))
        }
    }
    private var growthValue: Double? {
        let upToSelected = trendRows.filter { ($0["month"] as? String ?? "") <= store.monthKey }
        guard let priorRow = upToSelected.dropLast().last else { return nil }
        let prior = number(priorRow["netWorth"])
        guard prior != 0 else { return nil }
        return (netWorth - prior) / abs(prior) * 100
    }
    private var growthLabel: String {
        guard let growthValue else { return "New tracking" }
        return String(format: "%+.1f%%", growthValue)
    }
    private var growthSymbol: String {
        guard let growthValue else { return "arrow.up.right" }
        return growthValue < 0 ? "arrow.down" : "arrow.up.right"
    }
    private var growthTint: Color {
        guard let growthValue else { return Color(hex: 0xE6BC38) }
        return growthValue < 0 ? AppPalette.pink : AppPalette.green
    }
    private func isInvestmentKind(_ raw: String) -> Bool {
        let kind = raw.lowercased()
        return ["investment", "mutual", "stock", "share", "bond", "sip", "fd", "fixed deposit", "etf"]
            .contains { kind.contains($0) }
    }
    private var assetBuckets: [NetWorthBucket] {
        let investments = store.assets.filter { isInvestmentKind($0["kind"] as? String ?? "") }
            .reduce(0) { $0 + number($1["amount"]) }
        let gold = store.assets.filter { (($0["kind"] as? String) ?? "").lowercased().contains("gold") }.reduce(0) { $0 + number($1["amount"]) }
        let bank = store.bankAccounts.filter { $0["includeInNetWorth"] as? Bool ?? true }.reduce(0) { $0 + number($1["balance"] ?? $1["amount"]) }
        let other = store.assets.filter {
            let kind = (($0["kind"] as? String) ?? "").lowercased()
            return !isInvestmentKind(kind) && !kind.contains("gold")
        }.reduce(0) { $0 + number($1["amount"]) }
        return [NetWorthBucket(title: "Bank Accounts", amount: bank, tint: Color(hex: 0x28BDEB)),
                NetWorthBucket(title: "Investments", amount: investments, tint: AppPalette.green),
                NetWorthBucket(title: "Gold", amount: gold, tint: Color(hex: 0xE6BC38)),
                NetWorthBucket(title: "Other Assets", amount: other, tint: AppPalette.purple)].filter { $0.amount > 0 }
    }
    private var liabilityBuckets: [NetWorthBucket] {
        let loans = store.loans.reduce(0) { $0 + number($1["balance"] ?? $1["amount"]) }
        let others = store.liabilitiesTotal - loans
        return [NetWorthBucket(title: "Loans & EMIs", amount: loans, tint: AppPalette.pink),
                NetWorthBucket(title: "Other Liabilities", amount: max(0, others), tint: Color(hex: 0xD99B39))].filter { $0.amount > 0 }
    }

    var body: some View {
        CloudRefreshableScrollView(onRefresh: onRefresh) {
            VStack(alignment: .leading, spacing: 13) {
                titleHeader
                netWorthCard
                quickTotals
                trendCard
                HStack(alignment: .top, spacing: 9) {
                    breakdownCard(title: "Assets Breakdown", buckets: assetBuckets, total: store.assetsTotal)
                    breakdownCard(title: "Liabilities Breakdown", buckets: liabilityBuckets, total: store.liabilitiesTotal)
                }
                accountsPreview
                boraInsight
            }.padding(.horizontal, 16).padding(.top, 15).padding(.bottom, 26)
        }
        .background {
            LinearGradient(
                stops: [
                    .init(color: .clear, location: 0),
                    .init(color: AppPalette.background.opacity(0.34), location: 0.30),
                    .init(color: AppPalette.background.opacity(0.78), location: 0.72),
                    .init(color: AppPalette.background, location: 1)
                ],
                startPoint: .top,
                endPoint: .bottom
            )
            .frame(height: 170)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .ignoresSafeArea()
        }
        .onAppear { store.recordNetWorthSnapshot() }
    }

    private var titleHeader: some View {
        HStack(alignment: .center) {
            ScreenTitle(title: "Net Worth", subtitle: "Assets · Liabilities · Growth")
            Spacer(minLength: 5)
            monthMenu
        }
    }

    private var monthMenu: some View {
        Menu {
            ForEach(-6...6, id: \.self) { offset in
                let date = Calendar.current.date(byAdding: .month, value: offset, to: Date()) ?? Date()
                Button { withAnimation(.smooth(duration: 0.32)) { store.selectedMonth = date } } label: {
                    Text(date.formatted(.dateTime.month(.abbreviated).year()))
                }
            }
        } label: {
            HStack(spacing: 6) {
                Text(store.selectedMonth.formatted(.dateTime.month(.abbreviated).year()))
                Image(systemName: "chevron.down").font(.system(size: 8, weight: .bold))
            }
            .font(.system(size: 10, weight: .semibold)).foregroundStyle(AppPalette.text)
            .padding(.horizontal, 10).padding(.vertical, 9)
            .background(AppPalette.card, in: Capsule())
            .overlay(Capsule().stroke(AppPalette.stroke.opacity(0.7), lineWidth: 1))
            .glassEffect(.regular.tint(AppPalette.purple.opacity(0.08)), in: Capsule())
        }
    }

    private var netWorthCard: some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 5) {
                Text("Net Worth").font(.system(size: 11, weight: .semibold)).foregroundStyle(.white.opacity(0.85))
                AnimatedMoneyText(amount: netWorth, hidden: hideNetWorthValues, fontSize: 25, color: .white)
                HStack(spacing: 4) {
                    Image(systemName: growthSymbol).font(.system(size: 8, weight: .bold))
                    Text(growthLabel + " vs " + (Calendar.current.date(byAdding: .month, value: -1, to: store.selectedMonth)?.formatted(.dateTime.month(.abbreviated)) ?? "previous month"))
                }
                .font(.system(size: 8, weight: .bold)).foregroundStyle(.white)
                .padding(.horizontal, 8).padding(.vertical, 4)
                .background(.white.opacity(0.16), in: Capsule())
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Rectangle().fill(.white.opacity(0.25)).frame(width: 1, height: 56)
            VStack(alignment: .leading, spacing: 5) {
                netWorthLegend("Total Assets", money(store.assetsTotal), Color(hex: 0x16D7B0))
                netWorthLegend("Total Liabilities", money(store.liabilitiesTotal), Color(hex: 0xEF62B7))
                netWorthLegend("Net Worth", money(netWorth), AppPalette.lavender)
            }.frame(width: 127)
        }
        .padding(13)
        .background {
            RoundedRectangle(cornerRadius: 24, style: .continuous)
                .fill(LinearGradient(colors: [Color(hex: 0x123F88), Color(hex: 0x24236C), Color(hex: 0x7020A8)],
                                                     startPoint: .topLeading, endPoint: .bottomTrailing))
                .overlay {
                    RoundedRectangle(cornerRadius: 24, style: .continuous)
                        .fill(LinearGradient(
                            colors: [
                                AppPalette.purple.opacity(0.10),
                                AppPalette.lavender.opacity(0.07),
                                AppPalette.purple.opacity(0.10)
                            ],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        ))
                }
        }
        .clipShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 24, style: .continuous).stroke(.white.opacity(0.22), lineWidth: 1))
        .glassEffect(.regular.tint(AppPalette.purple.opacity(0.14)), in: RoundedRectangle(cornerRadius: 24, style: .continuous))
    }

    private func netWorthLegend(_ title: String, _ amount: String, _ tint: Color) -> some View {
        HStack(spacing: 5) {
            Circle().fill(tint).frame(width: 5, height: 5)
            Text(title).font(.system(size: 8)).foregroundStyle(.white.opacity(0.88))
            Spacer(minLength: 1)
            Text(hideNetWorthValues ? "••••" : amount)
                .font(.system(size: 8, weight: .bold)).foregroundStyle(.white).lineLimit(1)
        }
    }

    private var quickTotals: some View {
        HStack(spacing: 7) {
            netWorthMetric("Assets", money(store.assetsTotal), "square.stack.3d.up.fill", AppPalette.green)
            netWorthMetric("Liabilities", money(store.liabilitiesTotal), "creditcard.fill", AppPalette.pink)
            netWorthMetric("Equity", money(netWorth), "chart.bar.fill", AppPalette.lavender)
            netWorthMetric("Growth", growthLabel, growthSymbol, growthTint)
        }
    }

    private func netWorthMetric(_ title: String, _ value: String, _ symbol: String, _ tint: Color) -> some View {
        VStack(spacing: 5) {
            Image(systemName: symbol).font(.system(size: 16, weight: .semibold)).foregroundStyle(tint)
            Text(hideNetWorthValues && title != "Growth" ? "••••" : value)
                .font(.system(size: 10, weight: .bold, design: .rounded)).foregroundStyle(AppPalette.text)
                .lineLimit(1).minimumScaleFactor(0.6)
            Text(title).font(.system(size: 8, weight: .medium)).foregroundStyle(AppPalette.muted)
        }.frame(maxWidth: .infinity).frame(height: 75).padding(5).nativeCard()
    }

    private var trendCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Label("Net Worth Trend", systemImage: "chart.xyaxis.line").font(.system(size: 13, weight: .bold))
                Spacer()
                Menu {
                    Button("Last 6 Months") { withAnimation(.smooth(duration: 0.3)) { netWorthTrendWindow = "Last 6 Months" } }
                    Button("Last 12 Months") { withAnimation(.smooth(duration: 0.3)) { netWorthTrendWindow = "Last 12 Months" } }
                } label: {
                    HStack(spacing: 4) {
                        Text(netWorthTrendWindow)
                        Image(systemName: "chevron.down").font(.system(size: 7, weight: .bold))
                    }
                    .font(.system(size: 8, weight: .medium)).foregroundStyle(AppPalette.muted)
                    .padding(.horizontal, 8).padding(.vertical, 6)
                    .background(AppPalette.card, in: Capsule())
                    .overlay(Capsule().stroke(AppPalette.stroke, lineWidth: 1))
                }
            }
            if netWorthTrendPoints.count < 2 {
                Text("Net-worth history will fill in as monthly snapshots are recorded. Older months without a saved balance remain blank.")
                    .font(.system(size: 10)).foregroundStyle(AppPalette.muted).padding(.vertical, 20)
            } else {
                Chart(netWorthTrendPoints) { point in
                    AreaMark(x: .value("Month", point.month), y: .value("Net Worth", point.value))
                        .foregroundStyle(LinearGradient(colors: [Color(hex: 0xF0A13A).opacity(0.25), .clear],
                                                         startPoint: .top, endPoint: .bottom))
                        .interpolationMethod(.catmullRom)
                    LineMark(x: .value("Month", point.month), y: .value("Net Worth", point.value))
                        .foregroundStyle(Color(hex: 0xF0A13A)).lineStyle(StrokeStyle(lineWidth: 2.2))
                        .interpolationMethod(.catmullRom)
                    PointMark(x: .value("Month", point.month), y: .value("Net Worth", point.value))
                        .foregroundStyle(Color(hex: 0xFFD18A)).symbolSize(35)
                }
                .chartXScale(domain: netWorthTrendMonths.map(\.label))
                .chartXAxis {
                    AxisMarks(values: netWorthTrendMonths.map(\.label)) {
                        AxisValueLabel().foregroundStyle(AppPalette.muted)
                    }
                }
                .chartYAxis { AxisMarks(position: .trailing) }
                .frame(height: 128)
                .id(netWorthTrendWindow)
            }
        }.padding(13).nativeCard()
    }

    private func shortMonthLabel(_ key: String) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM"
        guard let date = formatter.date(from: key) else { return key }
        return date.formatted(.dateTime.month(.abbreviated))
    }

    private func breakdownCard(title: String, buckets: [NetWorthBucket], total: Double) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(.system(size: 11, weight: .bold)).lineLimit(1).minimumScaleFactor(0.75)
            if buckets.isEmpty {
                Text("No data yet").font(.system(size: 9)).foregroundStyle(AppPalette.muted).frame(height: 90)
            } else {
                Chart(buckets) { item in
                    SectorMark(angle: .value("Amount", item.amount), innerRadius: .ratio(0.62), angularInset: 1)
                        .foregroundStyle(item.tint)
                }
                .overlay {
                    VStack(spacing: 2) {
                        Text(hideNetWorthValues ? "••••" : money(total))
                            .font(.system(size: 10, weight: .bold, design: .rounded))
                            .foregroundStyle(AppPalette.text).lineLimit(1).minimumScaleFactor(0.6)
                        Text(title.hasPrefix("Assets") ? "Assets" : "Liabilities")
                            .font(.system(size: 8, weight: .medium)).foregroundStyle(AppPalette.muted)
                    }
                    .frame(width: 74)
                }
                .frame(height: 105)
                ForEach(buckets) { item in
                    HStack(spacing: 4) {
                        Circle().fill(item.tint).frame(width: 6, height: 6)
                        Text(item.title).font(.system(size: 8)).lineLimit(1)
                        Spacer(minLength: 1)
                        Text(hideNetWorthValues ? "••••" : money(item.amount)).font(.system(size: 8, weight: .semibold)).lineLimit(1)
                        Text(String(format: "%.0f%%", total > 0 ? item.amount / total * 100 : 0))
                            .font(.system(size: 8, weight: .semibold))
                    }
                }
            }
        }.frame(maxWidth: .infinity, alignment: .leading).padding(10).nativeCard()
    }

    private var accountsPreview: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Label("Your Accounts & Holdings", systemImage: "rectangle.stack.fill")
                    .font(.system(size: 13, weight: .bold))
                Spacer()
                Button(action: onManageHoldings) {
                    Label("Manage", systemImage: "chevron.right")
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(AppPalette.lavender)
                }.buttonStyle(.plain)
            }
            if assetBuckets.isEmpty && store.loans.isEmpty && store.liabilities.isEmpty {
                Text("Add bank accounts, investments, gold, loans or other holdings.")
                    .font(.system(size: 10)).foregroundStyle(AppPalette.muted)
                    .padding(.vertical, 6)
            } else {
                ForEach(assetBuckets) { group in
                    let symbol: String = {
                        switch group.title {
                        case "Bank Accounts": return "building.columns.fill"
                        case "Investments": return "chart.bar.fill"
                        case "Gold": return "circle.hexagongrid.fill"
                        default: return "house.fill"
                        }
                    }()
                    holdingPreviewRow(group.title, hideNetWorthValues ? "••••" : money(group.amount), symbol, group.tint)
                }
                if !store.loans.isEmpty {
                    holdingPreviewRow("Loans & EMIs",
                                       hideNetWorthValues ? "••••" : money(store.loans.reduce(0) { $0 + number($1["balance"] ?? $1["amount"]) }),
                                       "car.side.fill", AppPalette.pink)
                }
                if !store.liabilities.isEmpty {
                    holdingPreviewRow("Other Liabilities",
                                       hideNetWorthValues ? "••••" : money(store.liabilities.reduce(0) { $0 + number($1["amount"]) }),
                                       "creditcard.fill", Color(hex: 0xE49A45))
                }
            }
        }
        .padding(12)
        .nativeCard()
    }

    private func holdingPreviewRow(_ title: String, _ amount: String, _ symbol: String, _ tint: Color) -> some View {
        Button(action: onManageHoldings) {
            HStack(spacing: 8) {
                Image(systemName: symbol)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(tint)
                    .frame(width: 31, height: 31)
                    .background(tint.opacity(0.14), in: RoundedRectangle(cornerRadius: 9))
                Text(title).font(.system(size: 10, weight: .medium)).foregroundStyle(AppPalette.text)
                Spacer(minLength: 4)
                Text(amount).font(.system(size: 10, weight: .bold)).foregroundStyle(AppPalette.text)
                Image(systemName: "chevron.right").font(.system(size: 8, weight: .semibold)).foregroundStyle(AppPalette.muted)
            }
            .padding(.vertical, 2)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private var boraInsight: some View {
        HStack(alignment: .top, spacing: 9) {
            Image(systemName: "sparkles").font(.system(size: 20, weight: .semibold)).foregroundStyle(AppPalette.lavender)
            VStack(alignment: .leading, spacing: 4) {
                Text("Bora AI Insight").font(.system(size: 12, weight: .bold))
                Text(netWorth >= 0 ? "Your recorded assets are currently higher than your listed liabilities. Keep balances updated for a clearer net-worth picture." : "Your recorded liabilities are higher than your assets. Review outstanding balances and repayment progress.")
                    .font(.system(size: 10)).foregroundStyle(AppPalette.muted)
            }
        }.padding(13).nativeCard()
    }
}


private struct NetWorthTrendLine: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        let points: [CGPoint] = [
            CGPoint(x: 0.02, y: 0.91), CGPoint(x: 0.20, y: 0.79),
            CGPoint(x: 0.37, y: 0.62), CGPoint(x: 0.55, y: 0.35),
            CGPoint(x: 0.70, y: 0.45), CGPoint(x: 0.86, y: 0.27),
            CGPoint(x: 0.99, y: 0.04)
        ].map { CGPoint(x: rect.width * $0.x, y: rect.height * $0.y) }
        guard let first = points.first else { return path }
        path.move(to: first)
        for index in 1..<points.count {
            let previous = points[index - 1]
            let current = points[index]
            let midpoint = CGPoint(x: (previous.x + current.x) / 2,
                                   y: (previous.y + current.y) / 2)
            path.addQuadCurve(to: midpoint, control: previous)
            if index == points.count - 1 { path.addQuadCurve(to: current, control: current) }
        }
        return path
    }
}

struct NativeFormSheet: View {
    @EnvironmentObject private var store: BudgetStore
    @Environment(\.dismiss) private var dismiss
    let kind: NativeSheet

    @State private var name = ""
    @State private var amount = ""
    @State private var category = ""
    @State private var type = "expense"
    @State private var note = ""
    @State private var icon = "📁"
    @State private var group = "living"
    @State private var fixed = false
    @State private var budgetFrequency = "monthly"
    @State private var budgetStartMonth = Calendar.current.startOfMonth
    @State private var carryForward = false
    @State private var account = ""
    @State private var assetKind = "account"
    @State private var entryDate = Date()
    @State private var commitmentDate = Date()
    @State private var principal = ""
    @State private var balance = ""
    @State private var emi = ""
    @State private var paidCount = 0
    @State private var tenureMonths = 12
    @State private var loanStartDate = Date()
    @State private var loanEndDate = Calendar.current.date(byAdding: .month, value: 12, to: Date()) ?? Date()
    @State private var recurringIncomeEnabled = false
    @State private var recurringIncomeDate = Date()
    @State private var suppressLoanEndDateAutoUpdate = false

    private var title: String {
        switch kind {
        case .transaction: "Add Transaction"
        case .income: "Add Income"
        case .expense: "Add Spend"
        case .category: "New Category"
        case .loan: "Add Loan / EMI"
        case .editLoan: "Edit Loan / EMI"
        case .bill: "Add Fixed Bill"
        case .asset: "Add Asset"
        case .liability: "Add Liability"
        case .editCategory: "Edit Category"
        case .editEntry: "Edit Transaction"
        case .destination(let destination): destination.rawValue
        }
    }

    private var isEntryForm: Bool {
        kind == .transaction || kind == .income || kind == .expense || {
            if case .editEntry = kind { return true }
            return false
        }()
    }

    private var selectedCategory: [String: Any]? {
        store.categories.first { ($0["name"] as? String) == category }
    }

    private var selectedCategoryBudget: Double {
        guard let selectedCategory else { return 0 }
        return store.budgetAmount(for: selectedCategory)
    }

    private var selectedCategorySpent: Double {
        store.monthEntries.filter {
            ($0["category"] as? String) == category && ($0["type"] as? String) == "expense"
        }.reduce(0) { $0 + number($1["amount"]) }
    }

    private var selectedCategoryRemaining: Double {
        selectedCategoryBudget - selectedCategorySpent
    }

    private var accountOptions: [String] {
        let saved = (store.db["bankAccounts"] as? [[String: Any]] ?? [])
            .compactMap { $0["name"] as? String }
        return (["UPI", "Cash", "Bank Account", "Card"] + saved)
            .reduce(into: [String]()) { result, item in
                if !result.contains(item) { result.append(item) }
            }
    }

    private var annualInterestRate: Double {
        let amount = Double(principal) ?? 0
        let payment = Double(emi) ?? 0
        guard amount > 0, payment > 0, tenureMonths > 0,
              payment * Double(tenureMonths) > amount else { return 0 }

        var low = 0.0
        var high = 1.0
        for _ in 0..<64 {
            let mid = (low + high) / 2
            let denominator = 1 - pow(1 + mid, -Double(tenureMonths))
            let calculatedPayment = denominator > 0 ? amount * mid / denominator : amount
            if calculatedPayment > payment { high = mid } else { low = mid }
        }
        let monthlyRate = (low + high) / 2
        return (pow(1 + monthlyRate, 12) - 1) * 100
    }

    private var canSave: Bool {
        let validPositiveAmount: Bool = {
            guard let v = Double(amount), v.isFinite, v > 0 else { return false }
            return true
        }()
        if isEntryForm { return validPositiveAmount }
        switch kind {
        case .category, .bill, .editCategory:
            let validBudget = (Double(amount).map { $0.isFinite && $0 >= 0 } ?? false) || amount.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            return !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && validBudget
        case .editEntry: return validPositiveAmount
        case .loan, .editLoan:
            let p = Double(principal) ?? 0
            return !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && p.isFinite && p > 0
        case .asset, .liability: return !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && validPositiveAmount
        case .transaction, .income, .expense: return validPositiveAmount
        case .destination: return false
        }
    }

    var body: some View {
        Group {
            switch kind {
            case .transaction, .income, .expense:
                entryForm
            case .category, .bill, .editCategory(_):
                categoryForm
            case .editEntry(_):
                entryForm
            case .loan, .editLoan(_):
                loanForm
            case .asset, .liability:
                simpleAmountForm
            case .destination(let destination):
                NavigationStack {
                    DestinationDetailScreen(destination: destination)
                        .navigationTitle(destination.rawValue)
                        .navigationBarTitleDisplayMode(.inline)
                        .toolbar {
                            ToolbarItem(placement: .navigationBarTrailing) {
                                Button("Done") { dismiss() }
                            }
                        }
                }
            }
        }
        .tint(AppPalette.purple)
        .background(AppPalette.background.ignoresSafeArea())
        .onAppear {
            loadExistingCategory()
            loadExistingEntry()
            loadExistingLoan()
            if isEntryForm && kind != .income && category.isEmpty {
                category = store.categories.first.flatMap { $0["name"] as? String } ?? ""
            }
        }
        .onChange(of: note) { _, value in
            if value.count > 200 { note = String(value.prefix(200)) }
        }
        .onChange(of: tenureMonths) { _, value in
            guard !suppressLoanEndDateAutoUpdate else { return }
            loanEndDate = Calendar.current.date(byAdding: .month, value: value, to: loanStartDate) ?? loanEndDate
        }
        .onChange(of: loanStartDate) { _, value in
            guard !suppressLoanEndDateAutoUpdate else { return }
            loanEndDate = Calendar.current.date(byAdding: .month, value: tenureMonths, to: value) ?? loanEndDate
        }
    }

    // MARK: Add transaction / spend

    private var entryForm: some View {
        VStack(spacing: 0) {
            topBar(title, compactClose: true, save: save)
            ScrollView(showsIndicators: false) {
                VStack(spacing: 0) {
                    if kind == .income {
                        entryRow(icon: "square.stack.3d.up", title: "Income Type") {
                            TextField("Enter income type", text: $category)
                                .font(.system(size: 14))
                                .foregroundStyle(AppPalette.text)
                        }
                    } else {
                        entryRow(icon: "square.stack.3d.up", title: "Category") {
                            categoryMenu
                        }
                    }
                    rowDivider
                    entryRow(icon: "indianrupeesign", title: "Amount") {
                        TextField("Enter amount (₹)", text: $amount)
                            .keyboardType(.decimalPad)
                            .font(.system(size: 14))
                            .foregroundStyle(AppPalette.text)
                    }
                    if !(kind == .income && recurringIncomeEnabled) {
                        rowDivider
                        entryRow(icon: "calendar", title: "Date") {
                            DatePicker("", selection: $entryDate, displayedComponents: .date)
                                .datePickerStyle(.compact).labelsHidden()
                                .tint(AppPalette.lavender)
                        }
                    }
                    if kind == .income {
                        rowDivider
                        entryRow(icon: "repeat", title: "Repeat income") {
                            Toggle("Every month", isOn: $recurringIncomeEnabled).labelsHidden().tint(AppPalette.purple)
                        }
                        if recurringIncomeEnabled {
                            rowDivider
                            entryRow(icon: "calendar", title: "Salary date") {
                                DatePicker("", selection: $recurringIncomeDate, displayedComponents: .date).labelsHidden().datePickerStyle(.compact).tint(AppPalette.lavender)
                            }
                            Text("Future months will show this planned income. A transaction is recorded only when its scheduled date arrives.")
                                .font(.system(size: 10)).foregroundStyle(AppPalette.muted).frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 14).padding(.vertical, 8)
                        }
                    }
                    rowDivider
                    entryRow(icon: "wallet.pass", title: "Account") {
                        Menu {
                            ForEach(accountOptions, id: \.self) { option in
                                Button(option) { account = option }
                            }
                        } label: {
                            HStack(spacing: 6) {
                                Text(account.isEmpty ? "Select Account" : account)
                                Image(systemName: "chevron.up.chevron.down").font(.system(size: 10, weight: .semibold))
                            }
                            .font(.system(size: 13)).foregroundStyle(AppPalette.text)
                        }
                    }
                    if kind != .income {
                        rowDivider
                        entryRow(icon: "arrow.left.arrow.right", title: "Type") {
                            Picker("Type", selection: $type) {
                                Text("Expense").tag("expense")
                                Text("Income").tag("income")
                                Text("Savings").tag("saving")
                            }
                            .pickerStyle(.menu)
                            .tint(AppPalette.text)
                        }
                    }
                    rowDivider
                    VStack(alignment: .leading, spacing: 10) {
                        HStack(spacing: 6) {
                            Image(systemName: "note.text").foregroundStyle(AppPalette.lavender)
                            Text("Note").font(.system(size: 13, weight: .semibold))
                            Text("(Optional)").font(.system(size: 12)).foregroundStyle(AppPalette.muted)
                        }
                        ZStack(alignment: .topLeading) {
                            if note.isEmpty {
                                Text("Add a short note...")
                                    .font(.system(size: 12)).foregroundStyle(AppPalette.muted)
                                    .padding(.horizontal, 12).padding(.top, 12)
                            }
                            TextEditor(text: $note)
                                .font(.system(size: 12)).foregroundStyle(AppPalette.text)
                                .scrollContentBackground(.hidden)
                                .padding(7).frame(minHeight: 88)
                        }
                        .background(AppPalette.card, in: RoundedRectangle(cornerRadius: 13))
                        .overlay(RoundedRectangle(cornerRadius: 13).stroke(AppPalette.stroke, lineWidth: 1))
                        HStack {
                            Spacer()
                            Text("\(note.count)/200").font(.system(size: 10)).foregroundStyle(AppPalette.muted)
                        }
                    }
                    .padding(14)
                }
                .background(AppPalette.card.opacity(0.55), in: RoundedRectangle(cornerRadius: 22))
                .overlay(RoundedRectangle(cornerRadius: 22).stroke(AppPalette.stroke, lineWidth: 1))
                .padding(.horizontal, 14).padding(.bottom, 24)
            }
            .scrollDismissesKeyboard(.interactively)
        }
        .background(AppPalette.background.ignoresSafeArea())
    }

    private var categoryMenu: some View {
        Menu {
            ForEach(store.categories, id: \.idString) { item in
                let title = (item["name"] as? String) ?? "Category"
                let budget = store.budgetAmount(for: item)
                let used = store.monthEntries.filter {
                    ($0["category"] as? String) == title && ($0["type"] as? String) == "expense"
                }.reduce(0) { $0 + number($1["amount"]) }
                Button {
                    category = title
                } label: {
                    HStack {
                        Text("\((item["icon"] as? String) ?? "•") \(title)")
                        Text("Remaining \(money(budget - used))").foregroundStyle(budget - used < 0 ? AppPalette.pink : AppPalette.green)
                    }
                }
            }
        } label: {
            HStack(spacing: 7) {
                Text((selectedCategory?["icon"] as? String) ?? "▱").font(.system(size: 17))
                Text(category.isEmpty ? "Select Category" : category)
                    .font(.system(size: 13, weight: .medium)).lineLimit(1)
                Image(systemName: "chevron.up.chevron.down").font(.system(size: 10, weight: .semibold))
                if !category.isEmpty {
                    Divider().frame(height: 30)
                    VStack(alignment: .trailing, spacing: 2) {
                        Text("Remaining").font(.system(size: 9)).foregroundStyle(AppPalette.muted)
                        Text(money(selectedCategoryRemaining))
                            .font(.system(size: 12, weight: .bold))
                            .foregroundStyle(selectedCategoryRemaining >= 0 ? AppPalette.green : AppPalette.pink)
                    }
                }
            }
            .foregroundStyle(AppPalette.text)
            .padding(.horizontal, 10).padding(.vertical, 8)
            .background(AppPalette.card, in: RoundedRectangle(cornerRadius: 13))
            .overlay(RoundedRectangle(cornerRadius: 13).stroke(AppPalette.stroke, lineWidth: 1))
        }
    }

    // MARK: New / edit category

    private var categoryForm: some View {
        VStack(spacing: 0) {
            topBar(title, compactClose: false, save: save)
            ScrollView(showsIndicators: false) {
                VStack(spacing: 0) {
                    detailRow(icon: "tag", title: "Category name") {
                        TextField("Enter category name", text: $name)
                            .textFieldStyle(.plain).font(.system(size: 13))
                    }
                    rowDivider
                    detailRow(icon: "indianrupeesign.circle", title: "Budget amount (₹)") {
                        TextField("Enter amount", text: $amount)
                            .keyboardType(.decimalPad).textFieldStyle(.plain).font(.system(size: 13))
                    }
                    rowDivider
                    detailRow(icon: "repeat", title: "Budget period", subtitle: "Choose when this budget applies") {
                        Picker("Budget period", selection: $budgetFrequency) {
                            Text("Every month").tag("monthly")
                            Text("This month").tag("thisMonth")
                        }.pickerStyle(.menu).tint(AppPalette.text)
                    }
                    if budgetFrequency == "monthly" {
                        detailRow(icon: "calendar", title: "Start month", subtitle: "This category repeats from the selected month") {
                            DatePicker("", selection: $budgetStartMonth, displayedComponents: [.date])
                                .datePickerStyle(.compact).labelsHidden().tint(AppPalette.lavender)
                        }
                    }
                    rowDivider
                    HStack(spacing: 12) {
                        iconTile("arrowshape.turn.up.right")
                        VStack(alignment: .leading, spacing: 3) {
                            Text("Carry forward unused budget").font(.system(size: 13, weight: .semibold))
                            Text("Add the remaining amount to the next month").font(.system(size: 10)).foregroundStyle(AppPalette.muted)
                        }
                        Spacer()
                        Toggle("Carry forward unused budget", isOn: $carryForward).labelsHidden().tint(AppPalette.purple)
                    }.padding(.vertical, 13)
                    .disabled(budgetFrequency != "monthly")
                    .opacity(budgetFrequency == "monthly" ? 1 : 0.5)
                    rowDivider
                    detailRow(icon: "square.stack.3d.up", title: "Group", subtitle: "Assign to a group") {
                        Picker("Group", selection: $group) {
                            Text("Living / Monthly Out").tag("living")
                            Text("Fixed / Commitments").tag("fixed")
                            Text("Savings").tag("savings")
                            Text("Investment").tag("investment")
                            Text("Emergency").tag("emergency")
                            Text("Income").tag("income")
                        }.pickerStyle(.menu).tint(AppPalette.text)
                    }
                    rowDivider
                    if group == "living" || group == "fixed" {
                        HStack(spacing: 12) {
                            iconTile("calendar.badge.checkmark")
                            VStack(alignment: .leading, spacing: 3) {
                                Text("Fixed monthly commitment").font(.system(size: 13, weight: .semibold))
                                Text("Is this a fixed monthly expense?").font(.system(size: 10)).foregroundStyle(AppPalette.muted)
                            }
                            Spacer()
                            Toggle("Fixed monthly commitment", isOn: $fixed).labelsHidden().tint(AppPalette.purple)
                        }.padding(.vertical, 13)
                    }

                    if fixed && (group == "living" || group == "fixed") {
                        HStack(spacing: 11) {
                            iconTile("calendar")
                            VStack(alignment: .leading, spacing: 3) {
                                Text("Commitment date").font(.system(size: 12, weight: .semibold))
                                Text("Monthly due date for this category").font(.system(size: 10)).foregroundStyle(AppPalette.muted)
                            }
                            Spacer()
                            DatePicker("", selection: $commitmentDate, displayedComponents: .date)
                                .datePickerStyle(.compact).labelsHidden().tint(AppPalette.lavender)
                        }
                        .padding(11)
                        .background(AppPalette.card, in: RoundedRectangle(cornerRadius: 14))
                        .overlay(RoundedRectangle(cornerRadius: 14).stroke(AppPalette.stroke, lineWidth: 1))
                        .padding(.leading, 12).padding(.bottom, 8)
                    }
                }
                .padding(15)
                .background(AppPalette.card.opacity(0.62), in: RoundedRectangle(cornerRadius: 23))
                .overlay(RoundedRectangle(cornerRadius: 23).stroke(AppPalette.stroke, lineWidth: 1))
                .padding(.horizontal, 14).padding(.top, 12).padding(.bottom, 24)
            }
        }
        .background(AppPalette.background.ignoresSafeArea())
    }

    // MARK: Loan / EMI

    private var loanForm: some View {
        VStack(spacing: 0) {
            topBar(title, compactClose: false, save: save)
            ScrollView(showsIndicators: false) {
                VStack(spacing: 0) {
                    detailRow(icon: "doc.text", title: "Loan name") {
                        TextField("Enter loan name", text: $name).textFieldStyle(.plain).font(.system(size: 13))
                    }
                    rowDivider
                    detailRow(icon: "indianrupeesign.circle", title: "Original principal (₹)") {
                        TextField("Enter total loan amount", text: $principal)
                            .keyboardType(.decimalPad).textFieldStyle(.plain).font(.system(size: 13))
                    }
                    rowDivider
                    detailRow(icon: "wallet.pass", title: "Outstanding balance (₹)") {
                        TextField("Enter remaining amount", text: $balance)
                            .keyboardType(.decimalPad).textFieldStyle(.plain).font(.system(size: 13))
                    }
                    rowDivider
                    detailRow(icon: "calendar.badge.clock", title: "Monthly EMI (₹)") {
                        TextField("Enter EMI amount", text: $emi)
                            .keyboardType(.decimalPad).textFieldStyle(.plain).font(.system(size: 13))
                    }
                    rowDivider
                    HStack(spacing: 12) {
                        iconTile("calendar.badge.checkmark")
                        VStack(alignment: .leading, spacing: 3) {
                            Text("EMIs paid").font(.system(size: 13, weight: .semibold))
                            Text("How many EMIs have you already paid?").font(.system(size: 10)).foregroundStyle(AppPalette.muted)
                        }
                        Spacer()
                        HStack(spacing: 12) {
                            Button { paidCount = max(0, paidCount - 1) } label: { Image(systemName: "minus") }
                            Text("\(paidCount)").font(.system(size: 14, weight: .semibold)).frame(minWidth: 18)
                            Button { paidCount = min(tenureMonths, paidCount + 1) } label: { Image(systemName: "plus") }
                        }
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(AppPalette.text)
                        .padding(.horizontal, 11).padding(.vertical, 8)
                        .background(AppPalette.card, in: Capsule())
                        .overlay(Capsule().stroke(AppPalette.stroke, lineWidth: 1))
                    }.padding(.vertical, 13)
                    rowDivider
                    detailRow(icon: "hourglass", title: "Loan tenure (Months)", subtitle: "Total EMI duration") {
                        Menu {
                            ForEach([3, 6, 9, 12, 18, 24, 36, 48, 60, 72, 84, 120], id: \.self) { months in
                                Button("\(months) Months") { tenureMonths = months; paidCount = min(paidCount, months) }
                            }
                        } label: {
                            HStack(spacing: 7) {
                                Text("\(tenureMonths) Months")
                                Image(systemName: "chevron.down").font(.system(size: 10, weight: .semibold))
                            }
                            .font(.system(size: 12, weight: .medium)).foregroundStyle(AppPalette.text)
                            .padding(.horizontal, 11).padding(.vertical, 10)
                            .background(AppPalette.card, in: Capsule())
                            .overlay(Capsule().stroke(AppPalette.stroke, lineWidth: 1))
                        }
                    }
                    rowDivider
                    HStack(spacing: 12) {
                        Image(systemName: "percent").font(.system(size: 22, weight: .medium))
                            .foregroundStyle(AppPalette.lavender).frame(width: 36)
                        VStack(alignment: .leading, spacing: 3) {
                            Text("Interest rate (p.a.)").font(.system(size: 13, weight: .semibold))
                            Text("Automatically calculated from loan amount, EMI and tenure")
                                .font(.system(size: 10)).foregroundStyle(AppPalette.muted)
                        }
                        Spacer(minLength: 4)
                        HStack(spacing: 7) {
                            Image(systemName: "function").font(.system(size: 12, weight: .semibold))
                            Text(String(format: "%.2f%%", annualInterestRate)).font(.system(size: 13, weight: .bold))
                        }
                        .foregroundStyle(AppPalette.green)
                        .padding(.horizontal, 11).padding(.vertical, 9)
                        .background(AppPalette.green.opacity(0.13), in: Capsule())
                    }.padding(.vertical, 13)
                    rowDivider
                    detailRow(icon: "calendar", title: "Loan start date") {
                        DatePicker("", selection: $loanStartDate, displayedComponents: .date)
                            .datePickerStyle(.compact).labelsHidden().tint(AppPalette.lavender)
                    }
                    rowDivider
                    detailRow(icon: "flag", title: "Last EMI / End date") {
                        DatePicker("", selection: $loanEndDate, displayedComponents: .date)
                            .datePickerStyle(.compact).labelsHidden().tint(AppPalette.lavender)
                    }
                }
                .padding(.horizontal, 14).padding(.vertical, 10)
                .background(AppPalette.card.opacity(0.62), in: RoundedRectangle(cornerRadius: 23))
                .overlay(RoundedRectangle(cornerRadius: 23).stroke(AppPalette.stroke, lineWidth: 1))
                .padding(.horizontal, 14).padding(.top, 12).padding(.bottom, 24)
            }
        }
        .background(AppPalette.background.ignoresSafeArea())
    }

    private var simpleAmountForm: some View {
        VStack(spacing: 0) {
            topBar(title, compactClose: false, save: save)
            VStack(spacing: 0) {
                detailRow(icon: "doc.text", title: "Name") {
                    TextField("Enter name", text: $name).textFieldStyle(.plain)
                }
                rowDivider
                detailRow(icon: "indianrupeesign.circle", title: "Amount (₹)") {
                    TextField("Enter amount", text: $amount).keyboardType(.decimalPad).textFieldStyle(.plain)
                }
                if kind == .asset {
                    rowDivider
                    detailRow(icon: "square.stack.3d.up", title: "Type") {
                        Picker("Type", selection: $assetKind) {
                            Text("Account").tag("account")
                            Text("Investment").tag("investment")
                            Text("Other").tag("other")
                        }.pickerStyle(.menu).tint(AppPalette.text)
                    }
                }
            }
            .padding(15).background(AppPalette.card.opacity(0.62), in: RoundedRectangle(cornerRadius: 23))
            .overlay(RoundedRectangle(cornerRadius: 23).stroke(AppPalette.stroke, lineWidth: 1))
            .padding(.horizontal, 14).padding(.top, 12)
            Spacer()
        }
        .background(AppPalette.background.ignoresSafeArea())
    }

    // MARK: Shared form components

    private func topBar(_ title: String, compactClose: Bool, save action: @escaping () -> Void) -> some View {
        HStack(spacing: 10) {
            Button { dismiss() } label: {
                Group {
                    if compactClose {
                        Image(systemName: "xmark").font(.system(size: 17, weight: .medium))
                            .frame(width: 43, height: 43)
                    } else {
                        Text("Cancel").font(.system(size: 13, weight: .semibold))
                            .padding(.horizontal, 16).frame(height: 42)
                    }
                }
                .foregroundStyle(AppPalette.lavender)
                .background(AppPalette.card, in: Capsule())
                .overlay(Capsule().stroke(AppPalette.stroke.opacity(0.8), lineWidth: 1))
            }.buttonStyle(.plain)
            Spacer(minLength: 3)
            Text(title).font(.system(size: 17, weight: .bold)).foregroundStyle(AppPalette.text)
                .lineLimit(1).minimumScaleFactor(0.8)
            Spacer(minLength: 3)
            Button(action: action) {
                Text("Save").font(.system(size: 13, weight: .bold)).foregroundStyle(.white)
                    .padding(.horizontal, 18).frame(height: 42)
                    .background(AppPalette.purple, in: Capsule())
            }
            .buttonStyle(.plain).disabled(!canSave).opacity(canSave ? 1 : 0.5)
        }
        .padding(.horizontal, 15).padding(.top, 18).padding(.bottom, 15)
        .background(AppPalette.background)
    }

    private var rowDivider: some View {
        Rectangle().fill(AppPalette.stroke.opacity(0.85)).frame(height: 1)
    }

    private func iconTile(_ symbol: String) -> some View {
        Image(systemName: symbol).font(.system(size: 18, weight: .medium))
            .foregroundStyle(AppPalette.lavender)
            .frame(width: 43, height: 43)
            .background(AppPalette.purple.opacity(0.15), in: RoundedRectangle(cornerRadius: 12))
    }

    private func entryRow<Content: View>(icon: String, title: String, @ViewBuilder content: () -> Content) -> some View {
        HStack(spacing: 11) {
            Image(systemName: icon).font(.system(size: 18, weight: .medium))
                .foregroundStyle(AppPalette.lavender).frame(width: 30)
            Text(title).font(.system(size: 13, weight: .semibold)).frame(width: 80, alignment: .leading)
            Spacer(minLength: 4)
            content().frame(maxWidth: 225, alignment: .leading)
        }.padding(.horizontal, 13).padding(.vertical, 13)
    }

    private func detailRow<Content: View>(icon: String, title: String, subtitle: String? = nil, @ViewBuilder content: () -> Content) -> some View {
        HStack(spacing: 13) {
            iconTile(icon)
            VStack(alignment: .leading, spacing: 5) {
                Text(title).font(.system(size: 13, weight: .semibold)).foregroundStyle(AppPalette.text)
                if let subtitle {
                    Text(subtitle).font(.system(size: 10)).foregroundStyle(AppPalette.muted)
                }
                content().font(.system(size: 13)).foregroundStyle(AppPalette.text)
            }
            Spacer(minLength: 5)
        }.padding(.vertical, 13)
    }

    private func loadExistingEntry() {
        guard case .editEntry(let id) = kind,
              let item = store.entries.first(where: { ($0["id"] as? String) == id }) else { return }
        category = (item["category"] as? String) ?? "Other"
        amount = String(number(item["amount"]))
        type = (item["type"] as? String) ?? "expense"
        note = (item["note"] as? String) ?? ""
        account = (item["paymentMethod"] as? String) ?? ""
        let formatter = DateFormatter()
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd"
        entryDate = formatter.date(from: (item["date"] as? String) ?? "") ?? Date()
    }

    private func loadExistingLoan() {
        guard case .editLoan(let id) = kind,
              let loan = store.loans.first(where: { ($0["id"] as? String) == id }) else { return }
        suppressLoanEndDateAutoUpdate = true
        name = loan["name"] as? String ?? ""
        principal = String(number(loan["amount"]))
        balance = String(number(loan["balance"] ?? loan["amount"]))
        emi = String(number(loan["emi"]))
        paidCount = Int(number(loan["paid"]))
        tenureMonths = max(1, Int(number(loan["total"])))
        let formatter = DateFormatter()
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd"
        loanStartDate = formatter.date(from: loan["startDate"] as? String ?? "") ?? Date()
        loanEndDate = formatter.date(from: loan["endDate"] as? String ?? "") ?? (Calendar.current.date(byAdding: .month, value: tenureMonths, to: loanStartDate) ?? Date())
        DispatchQueue.main.async { suppressLoanEndDateAutoUpdate = false }
    }

    private func loadExistingCategory() {
        guard case .editCategory(let id) = kind,
              let item = store.categories.first(where: { ($0["id"] as? String) == id }) else { return }
        name = (item["name"] as? String) ?? ""
        let rawBudgets = item["monthlyBudgets"] as? [String: Any] ?? [:]
        let monthBudget = rawBudgets[store.monthKey].map { number($0) } ?? number(item["budget"])
        amount = String(monthBudget)
        icon = (item["icon"] as? String) ?? "📁"
        type = (item["kind"] as? String) ?? "expense"
        group = (item["group"] as? String) ?? "living"
        fixed = (item["fixedEnabled"] as? Bool) ?? false
        budgetFrequency = (item["budgetFrequency"] as? String) ?? "monthly"
        let created = item["createdMonth"] as? String ?? store.monthKey
        let monthFormatter = DateFormatter()
        monthFormatter.calendar = Calendar(identifier: .gregorian)
        monthFormatter.locale = Locale(identifier: "en_US_POSIX")
        monthFormatter.dateFormat = "yyyy-MM"
        budgetStartMonth = monthFormatter.date(from: created) ?? store.selectedMonth
        carryForward = (item["carryForward"] as? Bool) ?? false
        let gregorian = Calendar(identifier: .gregorian)
        let now = Date()
        let monthRange = gregorian.range(of: .day, in: .month, for: now)
        let clampedDay = min(max(1, (item["dueDay"] as? Int) ?? 1), monthRange?.count ?? 28)
        var components = gregorian.dateComponents([.year, .month], from: now)
        components.day = clampedDay
        commitmentDate = gregorian.date(from: components) ?? now
    }

    // MARK: Save

    private func save() {
        let parsed = Double(amount) ?? 0
        let value = parsed.isFinite ? max(0, parsed) : 0
        switch kind {
        case .transaction, .income, .expense:
            let selectedType = kind == .income ? "income" : type
            if kind == .income && recurringIncomeEnabled {
                store.addRecurringIncome(name: category.isEmpty ? "Salary" : category, amount: value, firstDate: recurringIncomeDate, note: note, method: account)
                store.postDueRecurringIncome()
            } else {
                store.addEntry(
                    type: selectedType,
                    amount: value,
                    category: category.isEmpty ? "Other" : category,
                    date: entryDate,
                    note: note,
                    method: account
                )
            }
        case .editEntry(let id):
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            store.updateEntry(
                id,
                type: type,
                amount: value,
                category: category.isEmpty ? "Other" : category,
                date: entryDate,
                note: note,
                method: account
            )
        case .category, .bill:
            store.addCategory(
                name: name.trimmingCharacters(in: .whitespacesAndNewlines),
                kind: group == "income" ? "income" : group == "savings" ? "saving" : "expense",
                budget: value,
                icon: categoryIcon(for: name),
                group: group,
                fixed: ((group == "living" || group == "fixed") && fixed) || kind == .bill,
                dueDay: Calendar(identifier: .gregorian).component(.day, from: commitmentDate),
                budgetFrequency: budgetFrequency,
                carryForward: carryForward,
                createdMonth: budgetFrequency == "monthly" ? String(format: "%04d-%02d", Calendar(identifier: .gregorian).component(.year, from: budgetStartMonth), Calendar(identifier: .gregorian).component(.month, from: budgetStartMonth)) : store.monthKey
            )
        case .editCategory(let id):
            var rows = store.categories
            if let index = rows.firstIndex(where: { ($0["id"] as? String) == id }) {
                let oldName = (rows[index]["name"] as? String) ?? ""
                let cleanName = name.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !cleanName.isEmpty else { break }
                rows[index]["name"] = cleanName
                rows[index]["kind"] = group == "income" ? "income" : group == "savings" ? "saving" : "expense"
                rows[index]["budget"] = value
                var monthBudgets = (rows[index]["monthlyBudgets"] as? [String: Any] ?? [:]).mapValues { number($0) }
                monthBudgets[store.monthKey] = value
                rows[index]["monthlyBudgets"] = monthBudgets
                rows[index]["icon"] = icon == "📁" ? categoryIcon(for: cleanName) : icon
                rows[index]["group"] = group
                rows[index]["fixedEnabled"] = (group == "living" || group == "fixed") ? fixed : false
                rows[index]["dueDay"] = Calendar(identifier: .gregorian).component(.day, from: commitmentDate)
                rows[index]["budgetFrequency"] = budgetFrequency
                if budgetFrequency == "monthly" {
                    let gregorian = Calendar(identifier: .gregorian)
                    rows[index]["createdMonth"] = String(format: "%04d-%02d", gregorian.component(.year, from: budgetStartMonth), gregorian.component(.month, from: budgetStartMonth))
                } else {
                    rows[index]["createdMonth"] = store.monthKey
                }
                rows[index]["carryForward"] = carryForward
                store.db["categories"] = rows
                if !oldName.isEmpty && oldName != cleanName {
                    var updatedEntries = store.entries
                    for idx in updatedEntries.indices where (updatedEntries[idx]["category"] as? String) == oldName {
                        updatedEntries[idx]["category"] = cleanName
                    }
                    store.db["entries"] = updatedEntries
                }
                store.persist()
            }
        case .loan, .editLoan:
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.dateFormat = "yyyy-MM-dd"
            if case .editLoan(let id) = kind {
                store.updateLoan(
                    id,
                    name: name.trimmingCharacters(in: .whitespacesAndNewlines),
                    principal: Double(principal) ?? 0,
                    balance: Double(balance) ?? (Double(principal) ?? 0),
                    emi: Double(emi) ?? 0,
                    paid: paidCount,
                    total: tenureMonths,
                    rate: annualInterestRate,
                    start: formatter.string(from: loanStartDate),
                    end: formatter.string(from: loanEndDate)
                )
            } else {
                store.addLoan(
                    name: name.trimmingCharacters(in: .whitespacesAndNewlines),
                    principal: Double(principal) ?? 0,
                    balance: Double(balance) ?? (Double(principal) ?? 0),
                    emi: Double(emi) ?? 0,
                    paid: paidCount,
                    total: tenureMonths,
                    rate: annualInterestRate,
                    start: formatter.string(from: loanStartDate),
                    end: formatter.string(from: loanEndDate)
                )
            }
            store.recordNetWorthSnapshot()
        case .asset:
            store.addAsset(name: name, amount: value, kind: assetKind)
            store.recordNetWorthSnapshot()
        case .liability:
            store.addLiability(name: name, amount: value)
            store.recordNetWorthSnapshot()
        case .destination:
            break
        }
        dismiss()
    }

    private func categoryIcon(for value: String) -> String {
        let lower = value.lowercased()
        if lower.contains("food") || lower.contains("grocery") { return "🛒" }
        if lower.contains("transport") || lower.contains("petrol") || lower.contains("bike") { return "🛵" }
        if lower.contains("emi") || lower.contains("loan") || lower.contains("debt") { return "💳" }
        if lower.contains("bill") || lower.contains("electric") { return "💡" }
        if lower.contains("health") || lower.contains("medical") { return "🩺" }
        if lower.contains("saving") || lower.contains("goal") { return "💰" }
        if lower.contains("home") || lower.contains("rent") { return "🏠" }
        if lower.contains("personal") { return "👤" }
        return "📁"
    }
}

private enum HoldingFormKind: Equatable {
    case bankAccount, asset(String), liability, loan

    var title: String {
        switch self {
        case .bankAccount: "Bank Account"
        case .asset(let kind): kind == "gold" ? "Gold" : kind == "investment" ? "Investment" : "Other Asset"
        case .liability: "Other Liability"
        case .loan: "Loan / EMI"
        }
    }
}
private struct HoldingEditTarget: Identifiable, Equatable {
    let kind: HoldingFormKind
    let recordID: String?
    var id: String { "\(kind.title)-\(recordID ?? "new")" }
}
private struct HoldingMenuAction: Identifiable {
    let title: String
    let subtitle: String
    let symbol: String
    let tint: Color
    let kind: HoldingFormKind
    var id: String { title }
}
private struct AddNewHoldingSheet: View {
    @Environment(\.dismiss) private var dismiss
    let onSelect: (HoldingFormKind) -> Void
    private let actions: [HoldingMenuAction] = [
        .init(title: "Bank Account", subtitle: "Savings, current or other bank accounts", symbol: "building.columns.fill", tint: Color(hex: 0x42C7F5), kind: .bankAccount),
        .init(title: "Investment", subtitle: "Mutual funds, stocks, bonds, FD", symbol: "chart.bar.fill", tint: AppPalette.green, kind: .asset("investment")),
        .init(title: "Gold", subtitle: "Physical gold or digital holdings", symbol: "dollarsign.circle.fill", tint: Color(hex: 0xE9C34F), kind: .asset("gold")),
        .init(title: "Loan / EMI", subtitle: "Add or track a loan and EMI", symbol: "car.side.fill", tint: AppPalette.pink, kind: .loan),
        .init(title: "Other Asset", subtitle: "Property, vehicle and more", symbol: "square.stack.3d.up.fill", tint: AppPalette.lavender, kind: .asset("other")),
        .init(title: "Other Liability", subtitle: "Credit card dues and other debts", symbol: "creditcard.fill", tint: Color(hex: 0xE49A45), kind: .liability)
    ]
    var body: some View {
        VStack(spacing: 13) {
            Capsule().fill(AppPalette.muted.opacity(0.5)).frame(width: 42, height: 5).padding(.top, 10)
            HStack {
                VStack(alignment: .leading, spacing: 3) {
                    Text("Add New").font(.system(size: 22, weight: .bold))
                    Text("Choose an account, asset or liability").font(.system(size: 11)).foregroundStyle(AppPalette.muted)
                }
                Spacer()
                Button { dismiss() } label: {
                    Image(systemName: "xmark").font(.system(size: 13, weight: .bold))
                        .foregroundStyle(AppPalette.muted).frame(width: 34, height: 34).background(AppPalette.card, in: Circle())
                }.buttonStyle(.plain)
            }.padding(.horizontal, 17)

            ScrollView(showsIndicators: false) {
                VStack(spacing: 8) {
                    ForEach(actions) { action in
                        Button {
                            UIImpactFeedbackGenerator(style: .light).impactOccurred()
                            dismiss()
                            onSelect(action.kind)
                        } label: {
                            HStack(spacing: 11) {
                                Image(systemName: action.symbol)
                                    .font(.system(size: 20, weight: .semibold))
                                    .foregroundStyle(action.tint)
                                    .frame(width: 42, height: 42)
                                    .background(action.tint.opacity(0.16), in: RoundedRectangle(cornerRadius: 12))
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(action.title).font(.system(size: 12, weight: .bold)).foregroundStyle(AppPalette.text)
                                    Text(action.subtitle).font(.system(size: 9)).foregroundStyle(AppPalette.muted).lineLimit(1)
                                }
                                Spacer(minLength: 4)
                                Image(systemName: "chevron.right")
                                    .font(.system(size: 10, weight: .semibold)).foregroundStyle(AppPalette.muted)
                            }
                            .padding(.horizontal, 11).padding(.vertical, 8)
                            .frame(maxWidth: .infinity, minHeight: 58, alignment: .leading)
                            .background(AppPalette.card.opacity(0.82), in: RoundedRectangle(cornerRadius: 15, style: .continuous))
                            .overlay(RoundedRectangle(cornerRadius: 15, style: .continuous).stroke(AppPalette.stroke, lineWidth: 1))
                            .glassEffect(.regular.tint(action.tint.opacity(0.08)), in: RoundedRectangle(cornerRadius: 15, style: .continuous))
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 14)
                .padding(.bottom, 6)
            }
            Spacer(minLength: 0)
        }
        .background {
            ZStack {
                AppPalette.background
                RadialGradient(colors: [AppPalette.purple.opacity(0.22), .clear],
                               center: .topLeading, startRadius: 0, endRadius: 360)
                RadialGradient(colors: [Color(hex: 0x143B8D).opacity(0.12), .clear],
                               center: .topTrailing, startRadius: 0, endRadius: 280)
            }
            .ignoresSafeArea()
        }
    }
}
private struct HoldingEditorSheet: View {
    @EnvironmentObject private var store: BudgetStore
    @Environment(\.dismiss) private var dismiss
    let target: HoldingEditTarget
    @State private var name = ""
    @State private var accountType = "Savings Account"
    @State private var bankName = ""
    @State private var last4 = ""
    @State private var amount = ""
    @State private var assetKind = "investment"
    @State private var includeInNetWorth = true
    @State private var principal = ""
    @State private var balance = ""
    @State private var emi = ""
    @State private var paidCount = 0
    @State private var tenureMonths = 12
    @State private var interestRate = ""
    @State private var loanStartDate = Date()
    @State private var loanEndDate = Calendar.current.date(byAdding: .month, value: 12, to: Date()) ?? Date()
    @State private var showDeleteConfirmation = false
    private var isEditing: Bool { target.recordID != nil }
    private var title: String { isEditing ? "Update \(target.kind.title)" : "Add \(target.kind.title)" }
    private var valid: Bool {
        !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
        (target.kind == .loan
            ? ((Double(principal) ?? 0) > 0 && (Double(balance) ?? -1) >= 0 && (Double(emi) ?? 0) >= 0 && tenureMonths > 0)
            : (target.kind == .bankAccount
                ? ((Double(amount) ?? -1) >= 0 &&
                   !bankName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
                   last4.count <= 4)
                : (Double(amount) ?? -1) >= 0))
    }
    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Button { dismiss() } label: {
                    Image(systemName: "chevron.left")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(AppPalette.text)
                        .frame(width: 34, height: 34, alignment: .leading)
                }
                Spacer()
                Text(title).font(.system(size: 17, weight: .bold)).foregroundStyle(AppPalette.text)
                Spacer()
                Button("Save") { save() }
                    .font(.system(size: 12, weight: .bold)).foregroundStyle(.white)
                    .padding(.horizontal, 17).padding(.vertical, 9)
                    .background(AppPalette.purple, in: Capsule())
                    .disabled(!valid).opacity(valid ? 1 : 0.45)
            }
            .padding(.horizontal, 16).padding(.top, 14).padding(.bottom, 9)

            ScrollView(showsIndicators: false) {
                if target.kind == .bankAccount {
                    bankAccountForm
                } else {
                    VStack(spacing: 0) {
                        VStack(spacing: 0) {
                            row("Name", "doc.text") {
                                TextField("Name", text: $name)
                                    .textInputAutocapitalization(.words).textFieldStyle(.plain)
                            }
                            Divider().overlay(AppPalette.stroke)
                            if target.kind == .loan {
                                row("Original Principal (₹)", "indianrupeesign.circle") {
                                    TextField("Loan amount", text: $principal).keyboardType(.decimalPad).textFieldStyle(.plain)
                                }
                                Divider().overlay(AppPalette.stroke)
                                row("Outstanding Balance (₹)", "wallet.pass") {
                                    TextField("Remaining balance", text: $balance).keyboardType(.decimalPad).textFieldStyle(.plain)
                                }
                                Divider().overlay(AppPalette.stroke)
                                row("Monthly EMI (₹)", "calendar") {
                                    TextField("EMI amount", text: $emi).keyboardType(.decimalPad).textFieldStyle(.plain)
                                }
                                Divider().overlay(AppPalette.stroke)
                                row("EMIs Paid", "checkmark.circle") {
                                    Stepper("\(paidCount) / \(tenureMonths)", value: $paidCount, in: 0...max(1, tenureMonths)).labelsHidden()
                                }
                                Divider().overlay(AppPalette.stroke)
                                row("Loan Tenure", "hourglass") {
                                    let tenureOptions = Array(Set([3, 6, 9, 12, 18, 24, 36, 48, 60, 72, 84, 120, tenureMonths])).sorted()
                                    Picker("Loan Tenure", selection: $tenureMonths) {
                                        ForEach(tenureOptions, id: \.self) { months in
                                            Text("\(months) months").tag(months)
                                        }
                                    }.pickerStyle(.menu).tint(AppPalette.text)
                                        .onChange(of: tenureMonths) { _, value in paidCount = min(paidCount, value) }
                                }
                                Divider().overlay(AppPalette.stroke)
                                row("Interest Rate p.a. (%)", "percent") {
                                    TextField("Rate", text: $interestRate).keyboardType(.decimalPad).textFieldStyle(.plain)
                                }
                                Divider().overlay(AppPalette.stroke)
                                row("Start Date", "calendar") {
                                    DatePicker("", selection: $loanStartDate, displayedComponents: .date).labelsHidden().datePickerStyle(.compact)
                                }
                                Divider().overlay(AppPalette.stroke)
                                row("End Date", "flag") {
                                    DatePicker("", selection: $loanEndDate, displayedComponents: .date).labelsHidden().datePickerStyle(.compact)
                                }
                            } else {
                                if case .asset = target.kind {
                                    row("Category", "square.stack.3d.up") {
                                        Picker("Category", selection: $assetKind) {
                                            Text("Investment").tag("investment")
                                            Text("Gold").tag("gold")
                                            Text("Other Asset").tag("other")
                                            Text("Property").tag("property")
                                            Text("Vehicle").tag("vehicle")
                                        }.pickerStyle(.menu).tint(AppPalette.text)
                                    }
                                    Divider().overlay(AppPalette.stroke)
                                }
                                row("Current Value (₹)", "indianrupeesign.circle") {
                                    TextField("Enter current value", text: $amount).keyboardType(.decimalPad).textFieldStyle(.plain)
                                }
                            }
                        }
                        .padding(14).background(AppPalette.card.opacity(0.72), in: RoundedRectangle(cornerRadius: 20))
                        .overlay(RoundedRectangle(cornerRadius: 20).stroke(AppPalette.stroke, lineWidth: 1))
                        .padding(14)
                        if isEditing {
                            Button(role: .destructive) { showDeleteConfirmation = true } label: {
                                Label("Delete \(target.kind.title)", systemImage: "trash")
                                    .font(.system(size: 12, weight: .semibold)).frame(maxWidth: .infinity).padding(13)
                                    .background(AppPalette.pink.opacity(0.12), in: Capsule())
                            }.padding(.horizontal, 14).padding(.bottom, 20)
                        }
                    }
                }
            }
        }
        .background {
            ZStack {
                AppPalette.background
                RadialGradient(colors: [AppPalette.purple.opacity(0.13), .clear],
                               center: .topLeading, startRadius: 0, endRadius: 390)
                RadialGradient(colors: [Color(hex: 0x123D86).opacity(0.12), .clear],
                               center: .topTrailing, startRadius: 0, endRadius: 320)
            }
            .ignoresSafeArea()
        }
        .onAppear { load() }
        .confirmationDialog("Delete this holding?", isPresented: $showDeleteConfirmation, titleVisibility: .visible) {
            Button("Delete", role: .destructive) { delete() }
            Button("Cancel", role: .cancel) {}
        }
    }

    private var bankAccountForm: some View {
        VStack(alignment: .leading, spacing: 13) {
            ZStack(alignment: .bottomTrailing) {
                RoundedRectangle(cornerRadius: 15, style: .continuous)
                    .fill(Color(hex: 0x42C7F5).opacity(0.16))
                    .frame(width: 58, height: 58)
                Image(systemName: "building.columns.fill")
                    .font(.system(size: 26, weight: .semibold))
                    .foregroundStyle(Color(hex: 0x42C7F5))
                    .frame(width: 58, height: 58)
                Image(systemName: "pencil")
                    .font(.system(size: 8, weight: .bold))
                    .foregroundStyle(.white)
                    .frame(width: 18, height: 18)
                    .background(AppPalette.purple, in: Circle())
                    .overlay(Circle().stroke(AppPalette.background, lineWidth: 2))
                    .offset(x: 3, y: 3)
            }
            .frame(maxWidth: .infinity)
            .padding(.top, 8).padding(.bottom, 5)

            bankField("Account Name", required: true) {
                TextField("Account name", text: $name)
                    .textInputAutocapitalization(.words).textFieldStyle(.plain)
            }

            bankField("Account Type", required: true) {
                Menu {
                    Picker("Account Type", selection: $accountType) {
                        Text("Savings Account").tag("Savings Account")
                        Text("Current Account").tag("Current Account")
                        Text("Other").tag("Other")
                    }
                } label: {
                    HStack {
                        Text(accountType).foregroundStyle(AppPalette.text)
                        Spacer()
                        Image(systemName: "chevron.down").font(.system(size: 10, weight: .semibold)).foregroundStyle(AppPalette.muted)
                    }
                }
            }

            bankField("Bank", required: true) {
                TextField("Bank name", text: $bankName)
                    .textInputAutocapitalization(.words).textFieldStyle(.plain)
            }

            bankField("Account Number (Last 4 digits)") {
                TextField("Last 4 digits", text: $last4)
                    .keyboardType(.numberPad).textFieldStyle(.plain)
                    .onChange(of: last4) { _, value in last4 = String(value.filter(\.isNumber).suffix(4)) }
            }

            bankField("Current Balance", required: true) {
                TextField("₹0", text: $amount)
                    .keyboardType(.decimalPad).textFieldStyle(.plain)
            }

            Toggle(isOn: $includeInNetWorth) {
                Text("Include in Net Worth").font(.system(size: 12, weight: .semibold)).foregroundStyle(AppPalette.text)
            }
            .tint(AppPalette.purple)
            .padding(.vertical, 7)

            if isEditing {
                Button(role: .destructive) { showDeleteConfirmation = true } label: {
                    Label("Delete Bank Account", systemImage: "trash")
                        .font(.system(size: 12, weight: .semibold)).frame(maxWidth: .infinity).padding(13)
                        .background(AppPalette.pink.opacity(0.12), in: Capsule())
                }.padding(.top, 6)
            }
        }
        .padding(.horizontal, 17).padding(.top, 5).padding(.bottom, 24)
    }

    private func bankField<Content: View>(_ title: String, required: Bool = false,
                                          @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 2) {
                Text(title).font(.system(size: 11, weight: .medium)).foregroundStyle(AppPalette.text)
                if required { Text("*").font(.system(size: 11, weight: .bold)).foregroundStyle(AppPalette.pink) }
            }
            content()
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(AppPalette.text)
                .frame(maxWidth: .infinity, minHeight: 45, alignment: .leading)
                .padding(.horizontal, 13)
                .background(AppPalette.card, in: RoundedRectangle(cornerRadius: 13, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 13, style: .continuous).stroke(AppPalette.stroke, lineWidth: 1))
        }
    }

    private func row<Content: View>(_ title: String, _ symbol: String, @ViewBuilder content: () -> Content) -> some View {
        HStack(spacing: 11) {
            Image(systemName: symbol).font(.system(size: 17, weight: .medium)).foregroundStyle(AppPalette.lavender).frame(width: 27)
            Text(title).font(.system(size: 11, weight: .semibold)).foregroundStyle(AppPalette.text).frame(width: 122, alignment: .leading)
            Spacer(minLength: 5)
            content().font(.system(size: 12)).foregroundStyle(AppPalette.text).frame(maxWidth: .infinity, alignment: .trailing)
        }.padding(.vertical, 13)
    }
    private func load() {
        guard let id = target.recordID else {
            if case .asset(let kind) = target.kind { assetKind = kind }
            return
        }
        switch target.kind {
        case .bankAccount:
            guard let item = store.bankAccounts.first(where: { ($0["id"] as? String) == id }) else { return }
            name = item["name"] as? String ?? ""
            accountType = item["accountType"] as? String ?? "Savings Account"
            bankName = item["bank"] as? String ?? ""
            last4 = item["last4"] as? String ?? ""
            amount = String(number(item["balance"] ?? item["amount"]))
            includeInNetWorth = item["includeInNetWorth"] as? Bool ?? true
        case .asset:
            guard let item = store.assets.first(where: { ($0["id"] as? String) == id }) else { return }
            name = item["name"] as? String ?? ""
            assetKind = item["kind"] as? String ?? "other"
            amount = String(number(item["amount"]))
        case .liability:
            guard let item = store.liabilities.first(where: { ($0["id"] as? String) == id }) else { return }
            name = item["name"] as? String ?? ""
            amount = String(number(item["amount"]))
        case .loan:
            guard let item = store.loans.first(where: { ($0["id"] as? String) == id }) else { return }
            name = item["name"] as? String ?? ""
            principal = String(number(item["amount"]))
            balance = String(number(item["balance"] ?? item["amount"]))
            emi = String(number(item["emi"]))
            paidCount = Int(number(item["paid"]))
            tenureMonths = max(1, Int(number(item["total"])))
            interestRate = String(number(item["interestRate"]))
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.dateFormat = "yyyy-MM-dd"
            loanStartDate = formatter.date(from: item["startDate"] as? String ?? "") ?? Date()
            loanEndDate = formatter.date(from: item["endDate"] as? String ?? "") ?? (Calendar.current.date(byAdding: .month, value: tenureMonths, to: loanStartDate) ?? Date())
        }
    }
    private func save() {
        let value = Double(amount) ?? 0
        let cleanName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd"
        switch target.kind {
        case .bankAccount:
            if let id = target.recordID {
                store.updateBankAccount(id, name: cleanName, accountType: accountType, bank: bankName, last4: last4, balance: value, includeInNetWorth: includeInNetWorth)
            } else {
                store.addBankAccount(name: cleanName, accountType: accountType, bank: bankName, last4: last4, balance: value, includeInNetWorth: includeInNetWorth)
            }
        case .asset:
            if let id = target.recordID { store.updateAsset(id, name: cleanName, amount: value, kind: assetKind) }
            else { store.addAsset(name: cleanName, amount: value, kind: assetKind) }
        case .liability:
            if let id = target.recordID { store.updateLiability(id, name: cleanName, amount: value) }
            else { store.addLiability(name: cleanName, amount: value) }
        case .loan:
            let principalValue = Double(principal) ?? 0
            let balanceValue = Double(balance) ?? principalValue
            let emiValue = Double(emi) ?? 0
            let rateValue = Double(interestRate) ?? 0
            let start = formatter.string(from: loanStartDate)
            let end = formatter.string(from: loanEndDate)
            if let id = target.recordID {
                store.updateLoan(id, name: cleanName, principal: principalValue, balance: balanceValue, emi: emiValue,
                                 paid: paidCount, total: tenureMonths, rate: rateValue, start: start, end: end)
            } else {
                store.addLoan(name: cleanName, principal: principalValue, balance: balanceValue, emi: emiValue,
                              paid: paidCount, total: tenureMonths, rate: rateValue, start: start, end: end)
            }
        }
        store.recordNetWorthSnapshot()
        dismiss()
    }
    private func delete() {
        guard let id = target.recordID else { return }
        switch target.kind {
        case .bankAccount: store.deleteBankAccount(id)
        case .asset: store.deleteAsset(id)
        case .liability: store.deleteLiability(id)
        case .loan: store.deleteLoan(id)
        }
        store.recordNetWorthSnapshot()
        dismiss()
    }
}
private struct AccountsHoldingsScreen: View {
    @EnvironmentObject private var store: BudgetStore
    @EnvironmentObject private var drive: GoogleDriveService
    @State private var selectedFilter = "All"
    @State private var searchText = ""
    @State private var showAddMenu = false
    @State private var pendingEditorKind: HoldingFormKind?
    @State private var editorTarget: HoldingEditTarget?
    private var filteredBankAccounts: [[String: Any]] {
        store.bankAccounts.filter { item in
            matches([item["name"] as? String ?? "", item["bank"] as? String ?? "", item["accountType"] as? String ?? "", item["last4"] as? String ?? ""], filter: "Assets")
        }
    }
    private var filteredAssets: [[String: Any]] {
        store.assets.filter { item in
            matches([item["name"] as? String ?? "", item["kind"] as? String ?? ""], filter: "Assets")
        }
    }
    private var filteredLiabilities: [[String: Any]] {
        store.liabilities.filter { item in
            matches([item["name"] as? String ?? ""], filter: "Liabilities")
        }
    }
    private var filteredLoans: [[String: Any]] {
        store.loans.filter { item in
            matches([item["name"] as? String ?? ""], filter: "Liabilities")
        }
    }

    var body: some View {
        ScrollView(showsIndicators: false) {
            VStack(alignment: .leading, spacing: 13) {
                ShiftTabBar(titles: ["All", "Assets", "Liabilities"], values: ["All", "Assets", "Liabilities"], selection: $selectedFilter)
                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass").foregroundStyle(AppPalette.muted)
                    TextField("Search accounts, holdings...", text: $searchText).font(.system(size: 11)).textFieldStyle(.plain)
                    Button { searchText = "" } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(AppPalette.muted) }.opacity(searchText.isEmpty ? 0 : 1)
                }.padding(11).background(AppPalette.card, in: Capsule()).overlay(Capsule().stroke(AppPalette.stroke, lineWidth: 1))
                if !filteredBankAccounts.isEmpty {
                    section("Bank Accounts", count: filteredBankAccounts.count, total: filteredBankAccounts.reduce(0) { $0 + number($1["balance"] ?? $1["amount"]) }, symbol: "building.columns.fill", tint: Color(hex: 0x42C7F5)) {
                        ForEach(Array(filteredBankAccounts.enumerated()), id: \.offset) { _, item in
                            let last4 = (item["last4"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                            let suffix = last4.isEmpty ? "" : " · ••\(last4)"
                            holdingRow(name: item["name"] as? String ?? "Bank Account",
                                       subtitle: "\(item["accountType"] as? String ?? "Account") · \(item["bank"] as? String ?? "Bank")\(suffix)",
                                       amount: number(item["balance"] ?? item["amount"]), symbol: "building.columns.fill", tint: Color(hex: 0x42C7F5)) {
                                editorTarget = HoldingEditTarget(kind: .bankAccount, recordID: item["id"] as? String)
                            }
                        }
                    }
                }
                let assetGroups = Dictionary(grouping: filteredAssets, by: { assetGroupTitle($0["kind"] as? String ?? "other") })
                ForEach(assetGroups.keys.sorted { assetGroupOrder($0) < assetGroupOrder($1) }, id: \.self) { group in
                    let items = assetGroups[group] ?? []
                    section(group, count: items.count, total: items.reduce(0) { $0 + number($1["amount"]) },
                            symbol: group.localizedCaseInsensitiveContains("gold") ? "circle.hexagongrid.fill" : "chart.line.uptrend.xyaxis",
                            tint: group.localizedCaseInsensitiveContains("gold") ? Color(hex: 0xE9C34F) : AppPalette.green) {
                        ForEach(Array(items.enumerated()), id: \.offset) { _, item in
                            holdingRow(name: item["name"] as? String ?? group, subtitle: group, amount: number(item["amount"]),
                                       symbol: group.localizedCaseInsensitiveContains("gold") ? "circle.hexagongrid.fill" : "chart.line.uptrend.xyaxis",
                                       tint: group.localizedCaseInsensitiveContains("gold") ? Color(hex: 0xE9C34F) : AppPalette.green) {
                                editorTarget = HoldingEditTarget(kind: .asset(item["kind"] as? String ?? "other"), recordID: item["id"] as? String)
                            }
                        }
                    }
                }
                if !filteredLoans.isEmpty {
                    section("Loans & EMIs", count: filteredLoans.count, total: filteredLoans.reduce(0) { $0 + number($1["balance"] ?? $1["amount"]) }, symbol: "car.side.fill", tint: AppPalette.pink) {
                        ForEach(Array(filteredLoans.enumerated()), id: \.offset) { _, item in
                            holdingRow(name: item["name"] as? String ?? "Loan", subtitle: "EMI · \(Int(number(item["total"]) - number(item["paid"]))) months left",
                                       amount: number(item["balance"] ?? item["amount"]), symbol: "car.side.fill", tint: AppPalette.pink) { editorTarget = HoldingEditTarget(kind: .loan, recordID: item["id"] as? String) }
                        }
                    }
                }
                if !filteredLiabilities.isEmpty {
                    section("Other Liabilities", count: filteredLiabilities.count, total: filteredLiabilities.reduce(0) { $0 + number($1["amount"]) }, symbol: "creditcard.fill", tint: Color(hex: 0xE49A45)) {
                        ForEach(Array(filteredLiabilities.enumerated()), id: \.offset) { _, item in
                            holdingRow(name: item["name"] as? String ?? "Liability", subtitle: "Liability", amount: number(item["amount"]),
                                       symbol: "creditcard.fill", tint: Color(hex: 0xE49A45)) {
                                editorTarget = HoldingEditTarget(kind: .liability, recordID: item["id"] as? String)
                            }
                        }
                    }
                }
                if filteredBankAccounts.isEmpty && filteredAssets.isEmpty && filteredLoans.isEmpty && filteredLiabilities.isEmpty {
                    EmptyCard(text: "No accounts or holdings match this filter. Add your first item to track your net worth.")
                }
                Button { showAddMenu = true } label: {
                    Label("Add New", systemImage: "plus").font(.system(size: 13, weight: .bold)).foregroundStyle(.white)
                        .frame(maxWidth: .infinity).padding(.vertical, 13)
                        .background(LinearGradient(colors: [AppPalette.purple, Color(hex: 0xA334E3)], startPoint: .leading, endPoint: .trailing), in: Capsule())
                        .glassEffect(.regular.tint(AppPalette.purple.opacity(0.12)).interactive(), in: Capsule())
                }.buttonStyle(.plain)
                VStack(alignment: .leading, spacing: 12) {
                    Label("Manage – Key Features", systemImage: "gearshape.fill").font(.system(size: 13, weight: .bold))
                    HStack(spacing: 0) {
                        feature("plus.circle", "Add / Edit / Delete", "Accounts & Holdings")
                        feature("square.stack.3d.up", "Categorize as", "Asset or Liability")
                        feature("arrow.up.arrow.down", "Update", "Current Value")
                        feature("calendar", "Track EMI /", "Loan Progress")
                        feature("clock.arrow.circlepath", "Auto Update", "Net Worth")
                    }
                }.padding(13).nativeCard()
            }.padding(14)
        }
        .background(AppPalette.background)
        .sheet(isPresented: $showAddMenu, onDismiss: {
            if let selected = pendingEditorKind {
                pendingEditorKind = nil
                editorTarget = HoldingEditTarget(kind: selected, recordID: nil)
            }
        }) {
            AddNewHoldingSheet { selected in
                pendingEditorKind = selected
                showAddMenu = false
            }
            .presentationDetents([.large]).presentationDragIndicator(.visible)
            .presentationCornerRadius(28).presentationBackground(AppPalette.background)
        }
        .sheet(item: $editorTarget) { target in
            HoldingEditorSheet(target: target).environmentObject(store)
                .presentationDetents([.large]).presentationDragIndicator(.visible)
                .presentationCornerRadius(28).presentationBackground(AppPalette.background)
        }
        .navigationTitle("Accounts & Holdings").navigationBarTitleDisplayMode(.inline)
    }
    private func assetGroupOrder(_ title: String) -> Int {
        switch title {
        case "Investments": return 0
        case "Gold": return 1
        default: return 2
        }
    }

    private func assetGroupTitle(_ raw: String) -> String {
        let kind = raw.lowercased()
        if kind.contains("gold") { return "Gold" }
        if ["investment", "mutual", "stock", "share", "bond", "sip", "fd", "fixed deposit", "etf"]
            .contains(where: { kind.contains($0) }) { return "Investments" }
        return "Other Assets"
    }

    private func matches(_ fields: [String], filter: String) -> Bool {
        let needle = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        return (selectedFilter == "All" || selectedFilter == filter) &&
            (needle.isEmpty || fields.contains { $0.localizedCaseInsensitiveContains(needle) })
    }
    private func section<Content: View>(_ title: String, count: Int, total: Double, symbol: String, tint: Color,
                                        @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Image(systemName: symbol).foregroundStyle(tint).frame(width: 24)
                Text("\(title) (\(count))").font(.system(size: 13, weight: .bold))
                Spacer()
                Text(money(total)).font(.system(size: 12, weight: .bold))
            }.padding(.horizontal, 11).padding(.vertical, 9)
            VStack(spacing: 0, content: content).padding(.horizontal, 9).padding(.bottom, 7)
        }.nativeCard()
    }
    private func holdingRow(name: String, subtitle: String, amount: Double, symbol: String, tint: Color, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 9) {
                Image(systemName: symbol).font(.system(size: 17, weight: .semibold)).foregroundStyle(tint)
                    .frame(width: 38, height: 38).background(tint.opacity(0.14), in: RoundedRectangle(cornerRadius: 11))
                VStack(alignment: .leading, spacing: 3) {
                    Text(name).font(.system(size: 11, weight: .semibold)).foregroundStyle(AppPalette.text)
                    Text(subtitle).font(.system(size: 9)).foregroundStyle(AppPalette.muted).lineLimit(1)
                }
                Spacer(minLength: 5)
                Text(money(amount)).font(.system(size: 11, weight: .bold)).foregroundStyle(AppPalette.text)
                Image(systemName: "chevron.right").font(.system(size: 10, weight: .semibold)).foregroundStyle(AppPalette.muted)
            }.padding(.vertical, 9)
        }.buttonStyle(.plain)
    }
    private func feature(_ icon: String, _ title: String, _ subtitle: String) -> some View {
        VStack(spacing: 7) {
            Image(systemName: icon).font(.system(size: 17, weight: .medium)).foregroundStyle(AppPalette.lavender)
            Text(title).font(.system(size: 8, weight: .semibold)).multilineTextAlignment(.center).foregroundStyle(AppPalette.text)
            Text(subtitle).font(.system(size: 8)).multilineTextAlignment(.center).foregroundStyle(AppPalette.muted)
        }.frame(maxWidth: .infinity)
    }
}


struct DestinationDetailScreen: View {
    @EnvironmentObject private var store: BudgetStore
    @EnvironmentObject private var drive: GoogleDriveService
    @State private var presentedSheet: NativeSheet?
    @State private var boraVoiceActivation = true
    @State private var boraLanguage = "English"
    @State private var boraVoice = "Male"
    @State private var boraMemory = true
    @State private var boraSuggestions = true
    @State private var showAppIconInfo = false
    @State private var showAccentColorOptions = false
    let destination: NativeDestination
    @State private var prompt = ""
    @State private var response = "Hello! I’m Bora AI. Ask about your budget, spending, savings or EMIs."
    @State private var filter = "all"
    @State private var newGoal = ""
    @State private var goalTarget = ""
    @State private var recurringName = ""
    @State private var recurringAmount = ""
    @State private var recurringFrequency = "Monthly"
    @State private var cardName = ""
    @State private var cardLast4 = ""
    @State private var profileName = ""
    @State private var profileIncome = ""
    @State private var loanToDeleteID: String?
    @State private var goalToFundID: String?
    @State private var goalFundAmount = ""
    var body: some View {
        Group {
            switch destination {
            case .home, .budget, .spending, .netWorth: Text("Open this section from the main navigation.")
            case .accountsHoldings: AccountsHoldingsScreen()
            case .emi: emiView
            case .bora: BoraAIChatScreen()
            case .insights: insightsView
            case .settings: settingsView
            case .notifications: NotificationSettingsScreen()
            case .appearance: appearanceView
            case .goals: goalsView
            case .recurring: recurringView
            case .cards: cardsView
            case .coach: coachView
            }
        }
        .padding(.horizontal, 4)
        .sheet(item: $presentedSheet) { item in
            NativeFormSheet(kind: item)
                .environmentObject(store)
                .environmentObject(drive)
                .presentationDetents([.large])
                .presentationDragIndicator(.visible)
                .presentationCornerRadius(28)
                .presentationBackground(AppPalette.background)
        }
    }

    private var emiView: some View {
        ScrollView(showsIndicators: false) {
            VStack(alignment: .leading, spacing: 13) {
                let activeLoans = store.loans.filter { number($0["balance"] ?? $0["amount"]) > 0 }
                let monthlyTotal = activeLoans.reduce(0) { $0 + number($1["emi"]) }
                let longestRemaining = activeLoans.map {
                    max(0, Int(number($0["total"])) - Int(number($0["paid"])))
                }.max() ?? 0

                VStack(alignment: .leading, spacing: 12) {
                    Text("Total EMI per Month").font(.system(size: 11, weight: .medium)).foregroundStyle(.white.opacity(0.8))
                    HStack {
                        Text(money(monthlyTotal)).font(.system(size: 26, weight: .bold, design: .rounded)).foregroundStyle(.white)
                        Spacer()
                        Image(systemName: "calendar").font(.system(size: 25)).foregroundStyle(.white.opacity(0.8))
                    }
                    Divider().overlay(.white.opacity(0.2))
                    HStack {
                        VStack(spacing: 3) {
                            Text(String(activeLoans.count)).font(.system(size: 17, weight: .bold)).foregroundStyle(.white)
                            Text("Active EMIs").font(.system(size: 10)).foregroundStyle(.white.opacity(0.72))
                        }.frame(maxWidth: .infinity)
                        Rectangle().fill(.white.opacity(0.2)).frame(width: 1, height: 32)
                        VStack(spacing: 3) {
                            Text("\(longestRemaining) months").font(.system(size: 17, weight: .bold)).foregroundStyle(.white)
                            Text("Longest Remaining").font(.system(size: 10)).foregroundStyle(.white.opacity(0.72))
                        }.frame(maxWidth: .infinity)
                    }
                }
                .padding(16)
                .background(LinearGradient(colors: [Color(hex: 0x7330C8), Color(hex: 0x3E176F)], startPoint: .topLeading, endPoint: .bottomTrailing), in: RoundedRectangle(cornerRadius: 19))

                ForEach(Array(store.loans.enumerated()), id: \.offset) { index, loan in
                    let total = max(1, Int(number(loan["total"])))
                    let paid = min(total, max(0, Int(number(loan["paid"]))))
                    let remainingMonths = max(0, total - paid)
                    let balance = number(loan["balance"] ?? loan["amount"])
                    VStack(alignment: .leading, spacing: 9) {
                        HStack(spacing: 10) {
                            Image(systemName: (loan["name"] as? String ?? "").localizedCaseInsensitiveContains("camera") ? "camera.fill" : "bicycle")
                                .font(.system(size: 18, weight: .semibold))
                                .foregroundStyle(AppPalette.lavender)
                                .frame(width: 42, height: 42)
                                .background(AppPalette.purple.opacity(0.18), in: RoundedRectangle(cornerRadius: 13))
                            VStack(alignment: .leading, spacing: 3) {
                                Text((loan["name"] as? String) ?? "Loan").font(.system(size: 13, weight: .semibold))
                                Text("\(money(number(loan["emi"]))) / month").font(.system(size: 10)).foregroundStyle(AppPalette.muted)
                            }
                            Spacer()
                            Text("\(remainingMonths) months left").font(.system(size: 10, weight: .medium)).foregroundStyle(AppPalette.muted)
                        }
                        ProgressCard(title: "Repayment progress · \(paid)/\(total) paid", amount: Double(paid), target: Double(total))
                        HStack {
                            Text("Outstanding").font(.system(size: 10)).foregroundStyle(AppPalette.muted)
                            Spacer()
                            Text(money(balance)).font(.system(size: 12, weight: .bold)).foregroundStyle(AppPalette.text)
                        }
                        HStack {
                            Button {
                                if let id = loan["id"] as? String { presentedSheet = .editLoan(id) }
                            } label: {
                                Label("Edit EMI", systemImage: "pencil").font(.system(size: 10, weight: .semibold))
                            }
                            Spacer()
                            Button(role: .destructive) {
                                loanToDeleteID = (loan["id"] as? String) ?? ""
                            } label: {
                                Label("Remove EMI", systemImage: "trash").font(.system(size: 10, weight: .semibold))
                            }
                        }
                    }
                    .padding(13).nativeCard()
                }
                .confirmationDialog("Remove this loan / EMI?", isPresented: Binding(get: { loanToDeleteID != nil }, set: { if !$0 { loanToDeleteID = nil } }), titleVisibility: .visible) {
                    Button("Remove EMI", role: .destructive) {
                        if let id = loanToDeleteID, !id.isEmpty {
                            store.deleteLoan(id)
                            store.recordNetWorthSnapshot()
                        }
                        loanToDeleteID = nil
                    }
                    Button("Cancel", role: .cancel) { loanToDeleteID = nil }
                }

                if store.loans.isEmpty {
                    EmptyCard(text: "No EMIs added yet. Add your first loan or EMI to track repayments.")
                }

                Button {
                    presentedSheet = .loan
                } label: {
                    Label("Add EMI", systemImage: "plus")
                        .font(.system(size: 13, weight: .bold)).foregroundStyle(.white)
                        .frame(maxWidth: .infinity).padding(.vertical, 13)
                        .background(LinearGradient(colors: [AppPalette.purple, Color(hex: 0x9A45D8)], startPoint: .leading, endPoint: .trailing), in: Capsule())
                }
                .buttonStyle(.plain)
            }
            .padding(12)
        }
        .background(AppPalette.background)
    }

    private var boraSettingsView: some View {
        ScrollView(showsIndicators: false) {
            VStack(spacing: 14) {
                ZStack {
                    Circle().fill(AppPalette.purple.opacity(0.12)).frame(width: 170, height: 170).blur(radius: 8)
                    Circle().stroke(AppPalette.purple.opacity(0.4), lineWidth: 1.2).frame(width: 136, height: 136)
                    Circle().stroke(AppPalette.lavender.opacity(0.55), lineWidth: 1).frame(width: 104, height: 104)
                    Image(systemName: "sparkles").font(.system(size: 50, weight: .light)).foregroundStyle(AppPalette.lavender)
                        .shadow(color: AppPalette.purple, radius: 14)
                }
                .frame(maxWidth: .infinity).padding(.vertical, 9)

                SettingsSectionCard("Voice activation") {
                    SettingsToggleRow(title: "Voice Activation", subtitle: "Use the microphone to talk to Bora AI", symbol: "mic", isOn: $boraVoiceActivation)
                        .onChange(of: boraVoiceActivation) { _, value in store.setSetting("boraVoiceActivation", value: value) }
                }
                SettingsSectionCard("Voice preferences") {
                    HStack(spacing: 11) {
                        Image(systemName: "globe").foregroundStyle(AppPalette.lavender).frame(width: 28)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Language").font(.system(size: 12, weight: .semibold))
                            Text("Choose your preferred language").font(.system(size: 10)).foregroundStyle(AppPalette.muted)
                        }
                        Spacer()
                        Menu {
                            ForEach(["English", "Tamil"], id: \.self) { value in
                                Button(value) { boraLanguage = value; store.setSetting("boraLanguage", value: value) }
                            }
                        } label: {
                            HStack(spacing: 4) { Text(boraLanguage).font(.system(size: 11)); Image(systemName: "chevron.right").font(.system(size: 9)) }
                                .foregroundStyle(AppPalette.muted)
                        }
                    }.padding(12)
                    Divider().overlay(AppPalette.stroke).padding(.leading, 50)
                    HStack(spacing: 11) {
                        Image(systemName: "waveform").foregroundStyle(AppPalette.lavender).frame(width: 28)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Voice").font(.system(size: 12, weight: .semibold))
                            Text("Select Bora AI voice").font(.system(size: 10)).foregroundStyle(AppPalette.muted)
                        }
                        Spacer()
                        Menu {
                            ForEach(["Male", "Female"], id: \.self) { value in
                                Button(value) { boraVoice = value; store.setSetting("boraVoice", value: value) }
                            }
                        } label: {
                            HStack(spacing: 4) { Text(boraVoice).font(.system(size: 11)); Image(systemName: "chevron.right").font(.system(size: 9)) }
                                .foregroundStyle(AppPalette.muted)
                        }
                    }.padding(12)
                }
                SettingsSectionCard("Personalisation") {
                    SettingsToggleRow(title: "AI Memory", subtitle: "Let Bora AI remember your preferences", symbol: "memorychip", isOn: $boraMemory)
                        .onChange(of: boraMemory) { _, value in store.setSetting("boraMemoryEnabled", value: value) }
                    Divider().overlay(AppPalette.stroke).padding(.leading, 50)
                    SettingsToggleRow(title: "Suggestions", subtitle: "Get smart budget tips and insights", symbol: "sparkles", isOn: $boraSuggestions)
                        .onChange(of: boraSuggestions) { _, value in store.setSetting("boraSuggestionsEnabled", value: value) }
                }
            }
            .padding(12)
        }
        .background(AppPalette.background)
        .onAppear {
            let settings = store.db["settings"] as? [String: Any] ?? [:]
            boraVoiceActivation = settings["boraVoiceActivation"] as? Bool ?? true
            boraLanguage = settings["boraLanguage"] as? String ?? "English"
            boraVoice = settings["boraVoice"] as? String ?? "Male"
            boraMemory = settings["boraMemoryEnabled"] as? Bool ?? true
            boraSuggestions = settings["boraSuggestionsEnabled"] as? Bool ?? true
        }
    }

    private var insightsView: some View {
        VStack(alignment: .leading, spacing: 10) {
            insight("Spending snapshot", "You have recorded \(money(store.expenses)) in expenses this month.")
            insight("Cash flow", "Recorded income minus expenses is \(money(store.monthlyIncome - store.expenses)).")
            let budget = store.categories.filter { ($0["kind"] as? String) == "expense" }.reduce(0) { $0 + number($1["budget"]) }
            insight("Budget usage", budget > 0 ? "\(Int(store.expenses / budget * 100))% of your category budgets has been used." : "Add category budgets to calculate usage.")
        }
    }
    private var settingsView: some View { SettingsScreen() }
    @AppStorage("budgetos.appearance.mode") private var selectedAppearanceMode = "dark"
    @AppStorage("budgetos.visualTheme") private var selectedVisualTheme = "purple"

    private let visualThemes: [(id: String, name: String, colors: [Color])] = [
        ("purple", "Purple (Default)", [Color(hex: 0x823CFF), Color(hex: 0xD7B9FF), Color(hex: 0x5424C8)]),
        ("blue", "Blue", [Color(hex: 0x1558C9), Color(hex: 0x38C8F4), Color(hex: 0x0A3A94)]),
        ("pink", "Pink", [Color(hex: 0xD94BCB), Color(hex: 0xF4A3E8), Color(hex: 0x8C267F)]),
        ("green", "Green", [Color(hex: 0x18A878), Color(hex: 0x97F1C7), Color(hex: 0x0B684A)]),
        ("orange", "Orange", [Color(hex: 0xE98A35), Color(hex: 0xFFD09C), Color(hex: 0xA84F1D)]),
        ("black", "Black", [Color(hex: 0x08080B), Color(hex: 0xBFC0CA), Color(hex: 0x4A4B54)])
    ]

    private var appearanceView: some View {
        ScrollView(showsIndicators: false) {
            VStack(alignment: .leading, spacing: 14) {
                SettingsSectionCard("App Theme") {
                    HStack(spacing: 8) {
                        themeModeOption(id: "system", title: "System", symbol: "circle.lefthalf.filled")
                        themeModeOption(id: "light", title: "Light", symbol: "sun.max.fill")
                        themeModeOption(id: "dark", title: "Dark", symbol: "moon.fill")
                        themeModeOption(id: "black", title: "Pure Black", symbol: "circle.fill")
                    }.padding(10)
                }

                SettingsSectionCard("Theme Style") {
                    VStack(spacing: 0) {
                        ForEach(Array(visualThemes.enumerated()), id: \.offset) { index, theme in
                            Button {
                                selectedVisualTheme = theme.id
                                UserDefaults.standard.set(theme.id, forKey: "budgetos.visualTheme")
                                store.setSetting("visualTheme", value: theme.id)
                                UISelectionFeedbackGenerator().selectionChanged()
                            } label: {
                                HStack(spacing: 10) {
                                    Circle().fill(theme.colors[0]).frame(width: 17, height: 17)
                                    Text(theme.name).font(.system(size: 12, weight: .semibold)).foregroundStyle(AppPalette.text)
                                    Spacer()
                                    Image(systemName: selectedVisualTheme == theme.id ? "checkmark.circle.fill" : "circle")
                                        .font(.system(size: 17, weight: .semibold))
                                        .foregroundStyle(selectedVisualTheme == theme.id ? theme.colors[1] : AppPalette.muted)
                                }
                                .padding(.horizontal, 13).padding(.vertical, 12)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            if index < visualThemes.count - 1 { Divider().overlay(AppPalette.stroke).padding(.leading, 40) }
                        }
                    }
                }

                SettingsSectionCard("Visual Options") {
                    SettingsActionRow(title: "App Icon", subtitle: "BORA app icon", symbol: "app") {
                        showAppIconInfo = true
                    }
                    Divider().overlay(AppPalette.stroke).padding(.leading, 50)
                    SettingsActionRow(title: "Accent Color", subtitle: "Choose the colour accents used across BORA", symbol: "paintpalette") {
                        showAccentColorOptions = true
                    }
                }
            }
            .padding(12)
        }
        .background(AppPalette.background)
        .onAppear {
            selectedAppearanceMode = store.themeMode
            selectedVisualTheme = UserDefaults.standard.string(forKey: "budgetos.visualTheme") ?? ((store.db["settings"] as? [String: Any])?["visualTheme"] as? String ?? "purple")
        }
        .alert("App Icon", isPresented: $showAppIconInfo) {
            Button("OK", role: .cancel) {}
        } message: {
            Text("This build includes the BORA default app icon. Additional alternate icons are not included yet.")
        }
        .sheet(isPresented: $showAccentColorOptions) {
            NavigationStack {
                ScrollView {
                    VStack(spacing: 8) {
                        ForEach(Array(visualThemes.enumerated()), id: \.offset) { index, theme in
                            Button {
                                selectedVisualTheme = theme.id
                                UserDefaults.standard.set(theme.id, forKey: "budgetos.visualTheme")
                                store.setSetting("visualTheme", value: theme.id)
                                UISelectionFeedbackGenerator().selectionChanged()
                                showAccentColorOptions = false
                            } label: {
                                HStack(spacing: 11) {
                                    ForEach(Array(theme.colors.enumerated()), id: \.offset) { swatch in
                                        Circle().fill(swatch.element).frame(width: 26, height: 26)
                                    }
                                    Text(theme.name).font(.system(size: 13, weight: .semibold)).foregroundStyle(AppPalette.text)
                                    Spacer()
                                    if selectedVisualTheme == theme.id { Image(systemName: "checkmark.circle.fill").foregroundStyle(AppPalette.lavender) }
                                }
                                .padding(13).nativeCard()
                            }.buttonStyle(.plain)
                        }
                    }.padding(16)
                }
                .background(AppPalette.background)
                .navigationTitle("Accent Color")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .navigationBarTrailing) {
                        Button("Done") { showAccentColorOptions = false }
                    }
                }
            }
            .presentationDetents([.medium, .large])
            .presentationDragIndicator(.visible)
        }
    }

    private func themeModeOption(id: String, title: String, symbol: String) -> some View {
        let selected = selectedAppearanceMode == id
        return Button {
            selectedAppearanceMode = id
            UserDefaults.standard.set(id, forKey: "budgetos.appearance.mode")
            store.setSetting("mode", value: id)
            UISelectionFeedbackGenerator().selectionChanged()
        } label: {
            VStack(spacing: 9) {
                HStack {
                    Spacer()
                    Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                        .font(.system(size: 17, weight: .semibold))
                        .foregroundStyle(selected ? AppPalette.lavender : AppPalette.muted)
                }
                Image(systemName: symbol).font(.system(size: 22, weight: .medium))
                    .foregroundStyle(selected ? AppPalette.lavender : AppPalette.muted)
                Text(title).font(.system(size: 11, weight: .semibold)).foregroundStyle(AppPalette.text)
            }
            .frame(maxWidth: .infinity, minHeight: 86)
            .padding(8)
            .background(selected ? AppPalette.purple.opacity(0.10) : AppPalette.card.opacity(0.72), in: RoundedRectangle(cornerRadius: 13))
            .overlay(RoundedRectangle(cornerRadius: 13).stroke(selected ? AppPalette.lavender : AppPalette.stroke, lineWidth: selected ? 1.5 : 1))
        }
        .buttonStyle(.plain)
    }

    private var goalsView: some View {
        ScrollView(showsIndicators: false) {
            VStack(alignment: .leading, spacing: 13) {
                let totalTarget = store.goals.reduce(0) { $0 + number($1["target"]) }
                let activeCount = store.goals.filter { number($0["saved"]) < number($0["target"]) }.count

                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Image(systemName: "target").font(.system(size: 25)).foregroundStyle(AppPalette.lavender)
                        Spacer()
                        Text("\(activeCount) Active Goals").font(.system(size: 10, weight: .semibold)).foregroundStyle(.white.opacity(0.8))
                    }
                    Text("Total Goal Amount").font(.system(size: 11, weight: .medium)).foregroundStyle(.white.opacity(0.75))
                    Text(money(totalTarget)).font(.system(size: 25, weight: .bold, design: .rounded)).foregroundStyle(.white)
                }
                .padding(16)
                .background(LinearGradient(colors: [Color(hex: 0x6430A6), Color(hex: 0x32134F)], startPoint: .topLeading, endPoint: .bottomTrailing), in: RoundedRectangle(cornerRadius: 18))

                SettingsSectionCard("Add a goal") {
                    VStack(spacing: 9) {
                        TextField("Goal name", text: $newGoal).font(.system(size: 13)).padding(12)
                            .background(AppPalette.background, in: RoundedRectangle(cornerRadius: 11))
                        TextField("Target amount (₹)", text: $goalTarget).keyboardType(.decimalPad)
                            .font(.system(size: 13)).padding(12).background(AppPalette.background, in: RoundedRectangle(cornerRadius: 11))
                        Button {
                            let trimmed = newGoal.trimmingCharacters(in: .whitespacesAndNewlines)
                            let target = Double(goalTarget) ?? 0
                            guard !trimmed.isEmpty, target > 0 else { return }
                            var rows = store.goals
                            rows.append(["id": UUID().uuidString, "name": trimmed, "target": target, "saved": 0.0])
                            store.db["goals"] = rows
                            store.persist()
                            newGoal = ""
                            goalTarget = ""
                            UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                        } label: {
                            Label("Add Goal", systemImage: "plus")
                                .font(.system(size: 12, weight: .bold)).foregroundStyle(.white)
                                .frame(maxWidth: .infinity).padding(.vertical, 12)
                                .background(AppPalette.purple, in: Capsule())
                        }.buttonStyle(.plain)
                    }.padding(12)
                }

                ForEach(Array(store.goals.enumerated()), id: \.offset) { index, goal in
                    VStack(alignment: .leading, spacing: 9) {
                        HStack(spacing: 10) {
                            Image(systemName: (goal["name"] as? String ?? "").localizedCaseInsensitiveContains("travel") ? "airplane" : "target")
                                .font(.system(size: 18)).foregroundStyle(AppPalette.lavender)
                                .frame(width: 40, height: 40).background(AppPalette.purple.opacity(0.15), in: RoundedRectangle(cornerRadius: 12))
                            VStack(alignment: .leading, spacing: 2) {
                                Text((goal["name"] as? String) ?? "Goal").font(.system(size: 13, weight: .semibold))
                                Text("\(money(number(goal["saved"]))) saved · \(money(number(goal["target"]))) target")
                                    .font(.system(size: 10)).foregroundStyle(AppPalette.muted)
                            }
                            Spacer()
                            Text(money(number(goal["target"]))).font(.system(size: 11, weight: .bold))
                        }
                        ProgressCard(title: "Progress", amount: number(goal["saved"]), target: number(goal["target"]))
                        HStack {
                            Button {
                                goalToFundID = goal["id"] as? String
                                goalFundAmount = ""
                            } label: {
                                Label("Add Savings", systemImage: "plus.circle").font(.system(size: 10, weight: .semibold))
                                    .foregroundStyle(AppPalette.lavender)
                            }.disabled((goal["id"] as? String ?? "").isEmpty)
                            Spacer()
                            Button(role: .destructive) {
                                var rows = store.goals
                                if let goalID = goal["id"] as? String, !goalID.isEmpty {
                                    rows.removeAll { ($0["id"] as? String) == goalID }
                                } else if rows.indices.contains(index) {
                                    rows.remove(at: index)
                                }
                                store.db["goals"] = rows
                                store.persist()
                            } label: {
                                Label("Remove", systemImage: "trash").font(.system(size: 10, weight: .semibold))
                            }
                        }
                    }
                    .padding(12).nativeCard()
                }
                .alert("Add Savings to Goal", isPresented: Binding(get: { goalToFundID != nil }, set: { if !$0 { goalToFundID = nil } })) {
                    TextField("Amount (₹)", text: $goalFundAmount).keyboardType(.decimalPad)
                    Button("Add") {
                        if let goalID = goalToFundID,
                           let delta = Double(goalFundAmount), delta.isFinite, delta > 0 {
                            var rows = store.goals
                            if let idx = rows.firstIndex(where: { ($0["id"] as? String) == goalID }) {
                                rows[idx]["saved"] = max(0, number(rows[idx]["saved"]) + delta)
                                store.db["goals"] = rows
                                store.persist()
                            }
                        }
                        goalToFundID = nil
                    }
                    Button("Cancel", role: .cancel) { goalToFundID = nil }
                }
                if store.goals.isEmpty { EmptyCard(text: "Add a savings goal to start tracking your progress.") }
            }
            .padding(12)
        }
        .background(AppPalette.background)
    }

    private var recurringView: some View {
        ScrollView(showsIndicators: false) {
            VStack(alignment: .leading, spacing: 13) {
                let activePayments = store.recurring.filter { $0["active"] as? Bool ?? true }
                let monthlyTotal = activePayments.reduce(0.0) { total, item in
                    let amount = number(item["amount"])
                    switch (item["frequency"] as? String ?? "monthly").lowercased() {
                    case "weekly": return total + amount * 4.33
                    case "yearly": return total + amount / 12.0
                    default: return total + amount
                    }
                }

                VStack(alignment: .leading, spacing: 5) {
                    Text("Estimated monthly recurring").font(.system(size: 11, weight: .medium)).foregroundStyle(.white.opacity(0.78))
                    Text(money(monthlyTotal)).font(.system(size: 25, weight: .bold, design: .rounded)).foregroundStyle(.white)
                    Text("\(activePayments.count) active payments").font(.system(size: 10)).foregroundStyle(.white.opacity(0.72))
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(16)
                .background(LinearGradient(colors: [Color(hex: 0x6630A8), Color(hex: 0x32134F)], startPoint: .topLeading, endPoint: .bottomTrailing), in: RoundedRectangle(cornerRadius: 18))

                SettingsSectionCard("Add recurring payment") {
                    VStack(spacing: 9) {
                        TextField("Payment name", text: $recurringName).font(.system(size: 13)).padding(12)
                            .background(AppPalette.background, in: RoundedRectangle(cornerRadius: 11))
                        TextField("Amount (₹)", text: $recurringAmount).keyboardType(.decimalPad)
                            .font(.system(size: 13)).padding(12).background(AppPalette.background, in: RoundedRectangle(cornerRadius: 11))
                        HStack {
                            Text("Frequency").font(.system(size: 11, weight: .medium)).foregroundStyle(AppPalette.muted)
                            Spacer()
                            Menu {
                                ForEach(["Monthly", "Weekly", "Yearly"], id: \.self) { value in
                                    Button(value) { recurringFrequency = value }
                                }
                            } label: {
                                HStack(spacing: 4) { Text(recurringFrequency).font(.system(size: 11, weight: .semibold)); Image(systemName: "chevron.down").font(.system(size: 9)) }
                                    .foregroundStyle(AppPalette.text)
                            }
                        }.padding(.horizontal, 3)
                        Button {
                            let trimmed = recurringName.trimmingCharacters(in: .whitespacesAndNewlines)
                            let amount = Double(recurringAmount) ?? 0
                            guard !trimmed.isEmpty, amount > 0 else { return }
                            var rows = store.recurring
                            rows.append(["id": UUID().uuidString, "name": trimmed, "amount": amount, "day": 1, "frequency": recurringFrequency.lowercased(), "active": true])
                            store.db["recurringPayments"] = rows
                            store.persist()
                            recurringName = ""
                            recurringAmount = ""
                            UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                        } label: {
                            Label("Add Recurring Payment", systemImage: "plus")
                                .font(.system(size: 12, weight: .bold)).foregroundStyle(.white)
                                .frame(maxWidth: .infinity).padding(.vertical, 12)
                                .background(AppPalette.purple, in: Capsule())
                        }.buttonStyle(.plain)
                    }.padding(12)
                }

                ForEach(Array(store.recurring.enumerated()), id: \.offset) { index, item in
                    let itemID = item["id"] as? String ?? ""
                    HStack(spacing: 10) {
                        Image(systemName: (item["name"] as? String ?? "").localizedCaseInsensitiveContains("cloud") ? "cloud" : "repeat")
                            .font(.system(size: 18)).foregroundStyle(AppPalette.lavender)
                            .frame(width: 40, height: 40).background(AppPalette.purple.opacity(0.15), in: RoundedRectangle(cornerRadius: 12))
                        VStack(alignment: .leading, spacing: 3) {
                            Text((item["name"] as? String) ?? "Payment").font(.system(size: 12, weight: .semibold))
                            Text("\(money(number(item["amount"]))) / \((item["frequency"] as? String ?? "monthly").capitalized)")
                                .font(.system(size: 10)).foregroundStyle(AppPalette.muted)
                        }
                        Spacer()
                        Toggle("Active", isOn: Binding(
                            get: {
                                if !itemID.isEmpty, let match = store.recurring.first(where: { ($0["id"] as? String) == itemID }) {
                                    return match["active"] as? Bool ?? true
                                }
                                return store.recurring.indices.contains(index) ? (store.recurring[index]["active"] as? Bool ?? true) : false
                            },
                            set: { value in
                                var rows = store.recurring
                                if !itemID.isEmpty, let idx = rows.firstIndex(where: { ($0["id"] as? String) == itemID }) {
                                    rows[idx]["active"] = value
                                } else if rows.indices.contains(index) {
                                    rows[index]["active"] = value
                                }
                                store.db["recurringPayments"] = rows
                                store.persist()
                            }
                        )).labelsHidden().tint(AppPalette.purple)
                        Button(role: .destructive) {
                            var rows = store.recurring
                            if !itemID.isEmpty {
                                rows.removeAll { ($0["id"] as? String) == itemID }
                            } else if rows.indices.contains(index) {
                                rows.remove(at: index)
                            }
                            store.db["recurringPayments"] = rows
                            store.persist()
                        } label: {
                            Image(systemName: "trash").font(.system(size: 12)).foregroundStyle(AppPalette.pink)
                        }.buttonStyle(.plain)
                    }
                    .padding(12).nativeCard()
                }
                if store.recurring.isEmpty { EmptyCard(text: "Your subscriptions and regular bills will appear here.") }
            }
            .padding(12)
        }
        .background(AppPalette.background)
    }

    private var cardsView: some View {
        let savedCards = store.db["paymentCards"] as? [[String: Any]] ?? []
        let cleanName = cardName.trimmingCharacters(in: .whitespacesAndNewlines)
        let digits = cardLast4.filter(\.isNumber)
        let canAddCard = !cleanName.isEmpty && digits.count == 4
        return ScrollView(showsIndicators: false) {
            VStack(alignment: .leading, spacing: 12) {
                SettingsSectionCard("Add card reference") {
                    VStack(alignment: .leading, spacing: 10) {
                        TextField("Card nickname", text: $cardName)
                            .font(.system(size: 13)).padding(12)
                            .background(AppPalette.background, in: RoundedRectangle(cornerRadius: 11))
                        TextField("Last four digits only", text: $cardLast4)
                            .keyboardType(.numberPad)
                            .font(.system(size: 13)).padding(12)
                            .background(AppPalette.background, in: RoundedRectangle(cornerRadius: 11))
                            .onChange(of: cardLast4) { _, val in cardLast4 = String(val.filter(\.isNumber).prefix(4)) }
                        Button {
                            guard canAddCard else { return }
                            var rows = store.db["paymentCards"] as? [[String: Any]] ?? []
                            rows.append(["id": UUID().uuidString, "name": cleanName, "last4": digits])
                            store.db["paymentCards"] = rows
                            store.persist()
                            cardName = ""
                            cardLast4 = ""
                        } label: {
                            Label("Save card reference", systemImage: "plus")
                                .font(.system(size: 12, weight: .bold)).foregroundStyle(.white)
                                .frame(maxWidth: .infinity).padding(.vertical, 12)
                                .background(AppPalette.purple, in: Capsule())
                        }
                        .buttonStyle(.plain).disabled(!canAddCard).opacity(canAddCard ? 1 : 0.5)
                        Text("Never store a full card number, CVV or PIN.").font(.system(size: 10)).foregroundStyle(AppPalette.muted)
                    }.padding(12)
                }
                if savedCards.isEmpty {
                    EmptyCard(text: "No saved card references yet.")
                } else {
                    ForEach(Array(savedCards.enumerated()), id: \.offset) { idx, card in
                        HStack(spacing: 10) {
                            Image(systemName: "creditcard.fill").foregroundStyle(AppPalette.lavender)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(card["name"] as? String ?? "Card").font(.system(size: 13, weight: .semibold))
                                Text("•••• \(card["last4"] as? String ?? "")").font(.system(size: 10)).foregroundStyle(AppPalette.muted)
                            }
                            Spacer()
                            Button(role: .destructive) {
                                var rows = store.db["paymentCards"] as? [[String: Any]] ?? []
                                if let id = card["id"] as? String { rows.removeAll { ($0["id"] as? String) == id } }
                                else if rows.indices.contains(idx) { rows.remove(at: idx) }
                                store.db["paymentCards"] = rows
                                store.persist()
                            } label: {
                                Image(systemName: "trash").font(.system(size: 12)).foregroundStyle(AppPalette.pink)
                            }.buttonStyle(.plain)
                        }.padding(12).nativeCard()
                    }
                }
            }.padding(12)
        }.background(AppPalette.background)
    }
    private var coachView: some View {
        VStack(alignment: .leading, spacing: 10) {
            insight("Income", money(store.monthlyIncome))
            insight("Recorded spending", money(store.expenses))
            insight("Fixed budget plan", money(store.categories.filter { ($0["group"] as? String) == "fixed" }.reduce(0) { $0 + number($1["budget"]) }))
            insight("Top category", store.categories.max { a, b in categorySpend(a) < categorySpend(b) }.flatMap { $0["name"] as? String } ?? "Not enough data")
        }
    }
    private var profileView: some View {
        Form {
            TextField("Name", text: $profileName)
            TextField("Monthly income", text: $profileIncome).keyboardType(.decimalPad)
            Button("Save profile") { store.db["profile"] = ["name": profileName]; store.db["income"] = Double(profileIncome) ?? store.monthlyIncome; store.persist() }
        }
    }
    private var backupSettings: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Your BORA data is stored locally on this device.")
            Text("Use the More menu to export or restore a JSON backup.")
        }
    }
    private func insight(_ title: String, _ detail: String) -> some View {
        VStack(alignment: .leading, spacing: 5) { Text(title).font(.system(size: 14, weight: .semibold)); Text(detail).font(.system(size: 12)).foregroundStyle(AppPalette.muted) }.padding(13).frame(maxWidth: .infinity, alignment: .leading).nativeCard()
    }
    private func categorySpend(_ item: [String: Any]) -> Double {
        store.monthEntries.filter { ($0["category"] as? String) == (item["name"] as? String) }.reduce(0) { $0 + number($1["amount"]) }
    }
}

struct MoreFeaturesScreen: View {
    @EnvironmentObject private var store: BudgetStore
    let onOpen: (NativeDestination) -> Void
    let onImport: () -> Void
    let onExport: () -> Void
    var body: some View {
        NavigationStack {
            List {
                Section("Finance") {
                    ForEach([NativeDestination.emi, .bora, .insights, .goals, .recurring, .cards, .coach], id: \.self) { destination in
                        Button { onOpen(destination) } label: { Label(destination.rawValue, systemImage: destination.symbol) }
                    }
                }
                Section("App") {
                    ForEach([NativeDestination.settings, .appearance], id: \.self) { destination in Button { onOpen(destination) } label: { Label(destination.rawValue, systemImage: destination.symbol) } }
                }
                Section("Data") {
                    Button(action: onExport) { Label("Export BORA backup", systemImage: "square.and.arrow.up") }
                    Button(action: onImport) { Label("Restore BORA backup", systemImage: "square.and.arrow.down") }
                    Button("Export transactions CSV") { exportCSV() }
                }
            }
            .scrollContentBackground(.hidden)
            .background(AppPalette.background)
            .navigationTitle("More features")
            .navigationBarTitleDisplayMode(.inline)
        }
    }
    private func exportCSV() {
        let rows = [["Date", "Type", "Category", "Amount", "Note", "Payment method"]] + store.entries.map {
            [($0["date"] as? String) ?? "", ($0["type"] as? String) ?? "", ($0["category"] as? String) ?? "", String(number($0["amount"])), ($0["note"] as? String) ?? "", ($0["paymentMethod"] as? String) ?? ""]
        }
        let csv = rows.map { $0.map { "\"" + $0.replacingOccurrences(of: "\"", with: "\"\"") + "\"" }.joined(separator: ",") }.joined(separator: "\n")
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("BORA-Transactions.csv")
        do {
            try (csv.data(using: .utf8) ?? Data()).write(to: url, options: .atomic)
            let activity = UIActivityViewController(activityItems: [url], applicationActivities: nil)
            if let presenter = UIApplication.shared.topViewController {
                if let popover = activity.popoverPresentationController {
                    popover.sourceView = presenter.view
                    popover.sourceRect = CGRect(x: presenter.view.bounds.midX, y: presenter.view.bounds.midY, width: 1, height: 1)
                    popover.permittedArrowDirections = []
                }
                presenter.present(activity, animated: true)
            }
        } catch {
            store.alertMessage = "Couldn't export CSV: \(error.localizedDescription)"
            store.showingAlert = true
        }
    }
}

// MARK: - Reusable native components

private struct BottomDockBlur: UIViewRepresentable {
    let style: UIBlurEffect.Style

    func makeUIView(context: Context) -> UIVisualEffectView {
        let view = UIVisualEffectView(effect: UIBlurEffect(style: style))
        view.backgroundColor = .clear
        view.isUserInteractionEnabled = false
        return view
    }

    func updateUIView(_ view: UIVisualEffectView, context: Context) {
        if view.effect == nil {
            view.effect = UIBlurEffect(style: style)
        }
        view.backgroundColor = .clear
    }
}

struct BrandMark: View {
    var body: some View {
        HStack(spacing: 8) {
            Image("logo").resizable().scaledToFit().frame(width: 34, height: 34)
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            VStack(alignment: .leading, spacing: 1) {
                Text("BORA").font(.system(size: 12, weight: .heavy, design: .rounded)).tracking(1.1)
                Text("PLAN · TRACK · GROW").font(.system(size: 7, weight: .medium)).tracking(0.8).foregroundStyle(AppPalette.muted)
            }
        }
        .foregroundStyle(AppPalette.text)
    }
}
struct ShiftTabBar: View {
    let titles: [String]
    let values: [String]
    @Binding var selection: String
    var compact: Bool = false
    var showsIcons: Bool = true
    @Namespace private var liquidTabNamespace

    private func symbol(for title: String) -> String {
        switch title.lowercased() {
        case "by category", "all", "expenses": "square.stack.3d.up"
        case "by type", "transactions": "arrow.left.arrow.right"
        case "insights": "chart.bar.xaxis"
        case "overview": "list.bullet"
        case "trends": "chart.bar"
        case "savings": "leaf"
        default: "circle.grid.2x2"
        }
    }

    var body: some View {
        HStack(spacing: 3) {
            ForEach(values.indices, id: \.self) { index in
                Button {
                    withAnimation(.spring(response: 0.32, dampingFraction: 0.82)) {
                        selection = values[index]
                    }
                    UISelectionFeedbackGenerator().selectionChanged()
                } label: {
                    HStack(spacing: 6) {
                        if showsIcons && titles.indices.contains(index) {
                            Image(systemName: symbol(for: titles[index]))
                                .font(.system(size: compact ? 10 : 13, weight: .semibold))
                        }
                        Text(titles.indices.contains(index) ? titles[index] : values[index])
                            .font(.system(size: compact ? 9 : 11, weight: .semibold))
                            .lineLimit(1).minimumScaleFactor(0.78)
                    }
                    .foregroundStyle(selection == values[index] ? .white : AppPalette.muted)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, compact ? 6 : 11)
                    .background {
                        if selection == values[index] {
                            Capsule()
                                .fill(LinearGradient(colors: [AppPalette.purple, Color(hex: 0x9F35EE)],
                                                     startPoint: .topLeading, endPoint: .bottomTrailing))
                                .matchedGeometryEffect(id: "spending.liquid.tab.indicator", in: liquidTabNamespace)
                                .glassEffect(.regular.tint(AppPalette.purple.opacity(0.22)).interactive(), in: Capsule())
                                .shadow(color: AppPalette.purple.opacity(0.28), radius: 8, y: 3)
                        }
                    }
                }
                .buttonStyle(.plain)
            }
        }
        .padding(compact ? 3 : 4)
        .background(AppPalette.card.opacity(0.78), in: Capsule())
        .overlay(Capsule().stroke(AppPalette.stroke.opacity(0.8), lineWidth: 1))
        .glassEffect(.regular.tint(AppPalette.purple.opacity(0.08)), in: Capsule())
        .simultaneousGesture(
            DragGesture(minimumDistance: 18)
                .onEnded { gesture in
                    guard abs(gesture.translation.width) > 35, !values.isEmpty,
                          let current = values.firstIndex(of: selection) else { return }
                    let next = gesture.translation.width < 0 ? min(current + 1, values.count - 1)
                                                             : max(current - 1, 0)
                    guard next != current else { return }
                    withAnimation(.spring(response: 0.32, dampingFraction: 0.82)) {
                        selection = values[next]
                    }
                    UISelectionFeedbackGenerator().selectionChanged()
                }
        )
    }
}



struct ScreenTitle: View {
    let title: String
    let subtitle: String
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.system(size: 27, weight: .bold, design: .rounded)).foregroundStyle(AppPalette.text)
            Text(subtitle).font(.system(size: 12)).foregroundStyle(AppPalette.muted)
        }
    }
}
struct MetricCard: View {
    let title: String; let amount: String; let symbol: String; let tint: Color
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label(title, systemImage: symbol).font(.system(size: 11, weight: .medium)).foregroundStyle(tint)
            Text(amount).font(.system(size: 20, weight: .bold, design: .rounded)).foregroundStyle(amount.trimmingCharacters(in: .whitespaces).hasPrefix("-") ? AppPalette.pink : AppPalette.text).lineLimit(1).minimumScaleFactor(0.7)
                .contentTransition(.numericText())
                .animation(.snappy(duration: 0.58), value: amount)
        }.frame(maxWidth: .infinity, alignment: .leading).padding(14).nativeCard()
    }
}

private struct AnimatedMoneyText: View {
    let amount: Double
    let hidden: Bool
    let fontSize: CGFloat
    let color: Color
    @State private var animatedAmount: Double?

    var body: some View {
        Group {
            if hidden {
                Text("••••••")
            } else {
                Text(money(animatedAmount ?? amount))
                    .foregroundStyle((animatedAmount ?? amount) < 0 ? AppPalette.pink : color)
                    .contentTransition(.numericText())
            }
        }
        .font(.system(size: fontSize, weight: .bold, design: .rounded))
        .foregroundStyle(color)
        .lineLimit(1)
        .minimumScaleFactor(0.7)
        .onAppear {
            if animatedAmount == nil {
                animatedAmount = 0
                withAnimation(.easeOut(duration: 0.38).delay(0.03)) {
                    animatedAmount = amount
                }
            }
        }
        // Each value also animates independently when its actual value changes.
        .onChange(of: amount) { _, newValue in
            guard abs(newValue - (animatedAmount ?? newValue)) > 0.005 else { return }
            withAnimation(.easeOut(duration: 0.38)) {
                animatedAmount = newValue
            }
        }
        .onChange(of: hidden) { _, isHidden in
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            guard !isHidden else { return }
            // Re-count from zero each time the user reveals the value.
            animatedAmount = 0
            withAnimation(.easeOut(duration: 0.72).delay(0.04)) {
                animatedAmount = amount
            }
        }
    }
}
struct ProgressCard: View {
    let title: String; let amount: Double; let target: Double
    var ratio: Double { target > 0 ? min(max(amount / target, 0), 1) : 0 }
    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack { Text(title).font(.system(size: 11)).foregroundStyle(AppPalette.muted); Spacer(); Text(target > 0 ? "\(Int(ratio * 100))%" : "—").font(.system(size: 11, weight: .bold)).foregroundStyle(AppPalette.lavender) }
            GeometryReader { proxy in ZStack(alignment: .leading) { Capsule().fill(AppPalette.track); Capsule().fill(LinearGradient(colors: [AppPalette.purple, AppPalette.pink], startPoint: .leading, endPoint: .trailing)).frame(width: proxy.size.width * ratio) } }.frame(height: 7)
        }.padding(12).background(AppPalette.card.opacity(0.75), in: RoundedRectangle(cornerRadius: 13))
    }
}
struct CategoryRow: View {
    let category: [String: Any]
    var body: some View {
        HStack {
            Text((category["icon"] as? String) ?? "•")
            Text((category["name"] as? String) ?? "Category").font(.system(size: 13, weight: .medium))
            Spacer()
            Text(money(number(category["budget"]))).font(.system(size: 13, weight: .semibold)).foregroundStyle(number(category["budget"]) < 0 ? AppPalette.pink : AppPalette.text)
        }.padding(12).nativeCard()
    }
}
struct AssetRow: View {
    let item: [String: Any]; var amountKey = "amount"
    var body: some View {
        HStack {
            Text((item["name"] as? String) ?? "Item")
            Spacer()
            Text(money(number(item[amountKey])))
                .fontWeight(.semibold)
                .foregroundStyle(number(item[amountKey]) < 0 ? AppPalette.pink : AppPalette.text)
        }.font(.system(size: 13)).padding(12).nativeCard()
    }
}
struct QuickLink: View {
    let title: String; let symbol: String; let action: () -> Void
    var body: some View {
        Button(action: action) { Label(title, systemImage: symbol).font(.system(size: 12, weight: .semibold)).frame(maxWidth: .infinity, alignment: .leading).padding(14).nativeCard() }.buttonStyle(.plain)
    }
}
struct EmptyCard: View {
    let text: String
    var body: some View { Text(text).font(.system(size: 12)).foregroundStyle(AppPalette.muted).frame(maxWidth: .infinity, alignment: .leading).padding(15).nativeCard() }
}
struct NativeCardModifier: ViewModifier {
    func body(content: Content) -> some View {
        content
            .background {
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .fill(AppPalette.isLightTheme ? Color.clear : (AppPalette.isPureBlackTheme ? Color(hex: 0x08090D) : Color(hex: 0x17131F)))
                    .overlay {
                        if AppPalette.isLightTheme {
                            RoundedRectangle(cornerRadius: 18, style: .continuous)
                                .fill(.ultraThinMaterial)
                                .overlay {
                                    RoundedRectangle(cornerRadius: 18, style: .continuous)
                                        .fill(LinearGradient(colors: AppPalette.cardGradient, startPoint: .topLeading, endPoint: .bottomTrailing))
                                }
                        }
                    }
            }
            .overlay {
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .stroke(
                        AppPalette.isLightTheme
                            ? AppPalette.stroke.opacity(0.8)
                            : Color.white.opacity(AppPalette.isPureBlackTheme ? 0.075 : 0.09),
                        lineWidth: 1
                    )
            }
    }
}

extension View { func nativeCard() -> some View { modifier(NativeCardModifier()) } }
extension Calendar {
    var startOfMonth: Date { date(from: dateComponents([.year, .month], from: Date())) ?? Date() }
}
extension Dictionary where Key == String, Value == Any {
    var idString: String { self["id"] as? String ?? UUID().uuidString }
}
extension UIApplication {
    var topViewController: UIViewController? {
        let root = connectedScenes.compactMap { $0 as? UIWindowScene }.flatMap(\.windows).first { $0.isKeyWindow }?.rootViewController
        var current = root
        while let presented = current?.presentedViewController {
            current = presented
        }
        return current
    }
}
// Read Files app / iCloud Drive documents while their security-scoped access is active.
func readImportedBackup(from url: URL) throws -> Data {
    let didStartAccessing = url.startAccessingSecurityScopedResource()
    defer {
        if didStartAccessing { url.stopAccessingSecurityScopedResource() }
    }

    var coordinationError: NSError?
    var readError: Error?
    var fileData: Data?
    let coordinator = NSFileCoordinator()
    coordinator.coordinate(readingItemAt: url, options: .withoutChanges, error: &coordinationError) { coordinatedURL in
        do {
            fileData = try Data(contentsOf: coordinatedURL, options: .mappedIfSafe)
        } catch {
            readError = error
        }
    }

    if let coordinationError { throw coordinationError }
    if let readError { throw readError }
    guard let fileData, !fileData.isEmpty else {
        throw NSError(domain: "BudgetOS", code: 3, userInfo: [NSLocalizedDescriptionKey: "The selected file is empty or could not be accessed."])
    }
    return fileData
}

struct BudgetBackupDocument: FileDocument {
    static var readableContentTypes: [UTType] { [.json] }
    var data: Data
    init(data: Data) { self.data = data }
    init(configuration: ReadConfiguration) throws { data = configuration.file.regularFileContents ?? Data() }
    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper { FileWrapper(regularFileWithContents: data) }
}
enum AppPalette {
    static var isLightTheme: Bool {
        let mode = UserDefaults.standard.string(forKey: "budgetos.appearance.mode") ?? "dark"
        return mode == "light" || (mode == "system" && UserDefaults.standard.bool(forKey: "budgetos.systemIsLight"))
    }
    static var visualTheme: String { UserDefaults.standard.string(forKey: "budgetos.visualTheme") ?? "purple" }
    static var isPureBlackTheme: Bool { UserDefaults.standard.string(forKey: "budgetos.appearance.mode") == "black" }
    static var background: Color { isLightTheme ? Color(hex: 0xF8F1FC) : Color.black }
    static var card: Color { isLightTheme ? Color(hex: 0xF0E7F8) : (isPureBlackTheme ? Color(hex: 0x09090D) : Color(hex: 0x14151C)) }
    static var cardGradient: [Color] {
        let accent = purple
        if isPureBlackTheme { return [Color(hex: 0x08080C), Color(hex: 0x101016), Color(hex: 0x08080C)] }
        return isLightTheme
            ? [Color(hex: 0xF4EAFB), accent.opacity(0.075), Color(hex: 0xF7F0FC)]
            : [Color(hex: 0x1A1B23), accent.opacity(0.035), Color(hex: 0x111218)]
    }
    static var stroke: Color { isLightTheme ? Color(hex: 0xE1D2EF) : Color(hex: 0x272832) }
    static var purple: Color {
        switch visualTheme {
        case "blue": Color(hex: 0x1558C9)
        case "pink": Color(hex: 0xD94BCB)
        case "green": Color(hex: 0x18A878)
        case "orange": Color(hex: 0xE98A35)
        case "black": isLightTheme ? Color(hex: 0x08080B) : Color(hex: 0x858590)
        default: Color(hex: 0x823CFF)
        }
    }
    static var lavender: Color {
        switch visualTheme {
        case "blue": Color(hex: 0x38C8F4)
        case "pink": Color(hex: 0xF4A3E8)
        case "green": Color(hex: 0x97F1C7)
        case "orange": Color(hex: 0xFFD09C)
        case "black": isLightTheme ? Color(hex: 0x3A3A43) : Color(hex: 0xE0E0E8)
        default: isLightTheme ? Color(hex: 0xA52ACB) : Color(hex: 0xD7B9FF)
        }
    }
    static var pink: Color { isLightTheme ? Color(hex: 0xB12DB8) : Color(hex: 0xEF55C6) }
    static var green: Color { isLightTheme ? Color(hex: 0x07966B) : Color(hex: 0x10C878) }
    static var muted: Color { isLightTheme ? Color(hex: 0x71677D) : Color(hex: 0x9B91AE) }
    static var text: Color { isLightTheme ? Color(hex: 0x17121F) : Color(hex: 0xF7F2FF) }
    static var track: Color { isLightTheme ? Color(hex: 0xE5D9EF) : Color(hex: 0x343540) }
}
extension Color {
    init(hex: UInt) { self.init(red: Double((hex >> 16) & 0xff) / 255, green: Double((hex >> 8) & 0xff) / 255, blue: Double(hex & 0xff) / 255) }
}
func number(_ value: Any?) -> Double {
    if let value = value as? NSNumber { return value.doubleValue }
    if let value = value as? String { return Double(value) ?? 0 }
    return 0
}
private let boraCurrencyFormatter: NumberFormatter = {
    let formatter = NumberFormatter()
    formatter.numberStyle = .currency
    formatter.currencyCode = "INR"
    formatter.locale = Locale(identifier: "en_IN")
    formatter.maximumFractionDigits = 0
    return formatter
}()

func money(_ value: Double) -> String {
    guard value.isFinite else { return "₹0" }
    return boraCurrencyFormatter.string(from: NSNumber(value: value)) ?? "₹0"
}


// MARK: - BORA Bank SMS Shortcuts integration

extension Notification.Name {
    static let boraBankSMSImported = Notification.Name("bora.bankSMSImported")
}

private enum BoraBankSMSImporter {
    static func importMessage(_ rawMessage: String) -> String {
        let message = rawMessage.trimmingCharacters(in: .whitespacesAndNewlines)
        let lower = message.lowercased()
        guard !message.isEmpty else { return "No bank message was provided." }

        let blockedTerms = ["otp", "one time password", "verification code", "do not share", "promotional", "offer", "win a", "loan offer"]
        guard !blockedTerms.contains(where: { lower.contains($0) }) else {
            return "Ignored: this looks like an OTP or promotional message."
        }

        let normalizedForDirection = lower
            .replacingOccurrences(of: "credit card", with: "card")
            .replacingOccurrences(of: "debit card", with: "card")
        let expensePattern = #"\b(debited|debit|spent|purchase|withdrawn|withdrawal|paid|payment)\b"#
        let incomePattern = #"\b(credited|credit|deposited|received|refund)\b"#
        let isExpense = normalizedForDirection.range(of: expensePattern, options: .regularExpression) != nil
        let isIncome = normalizedForDirection.range(of: incomePattern, options: .regularExpression) != nil
        guard isExpense != isIncome else {
            return "Not imported: BORA could not confidently identify a debit or credit."
        }

        let amountPattern = #"(?i)(?:₹|rs\.?|inr)\s*([0-9,]+(?:\.[0-9]{1,2})?)"#
        guard let range = lower.range(of: amountPattern, options: .regularExpression),
              let amountMatch = lower[range].range(of: #"[0-9,]+(?:\.[0-9]{1,2})?"#, options: .regularExpression) else {
            return "Not imported: no clear transaction amount was found."
        }
        let amountText = lower[amountMatch].replacingOccurrences(of: ",", with: "")
        guard let amount = Double(amountText), amount > 0, amount.isFinite else {
            return "Not imported: the transaction amount is invalid."
        }

        let defaults = UserDefaults.standard
        guard defaults.data(forKey: "budgetos-local-v1") != nil,
              let data = defaults.data(forKey: "budgetos-local-v1"),
              var db = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            return "Open BORA once to finish setting up Bank SMS Import."
        }
        let settings = db["settings"] as? [String: Any] ?? [:]
        guard settings["bankSMSImportEnabled"] as? Bool == true else {
            return "Bank SMS Import is turned off in BORA Notifications."
        }
        guard settings["bankSMSAutoAdd"] as? Bool == true else {
            return "Automatic transaction creation is turned off in BORA Notifications."
        }

        let fingerprint = SHA256.hash(data: Data(lower.utf8)).map { String(format: "%02x", $0) }.joined()
        var entries = db["entries"] as? [[String: Any]] ?? []
        guard !entries.contains(where: { ($0["bankSMSFingerprint"] as? String) == fingerprint }) else {
            return "Duplicate ignored: this bank message was already imported."
        }

        let type = isExpense ? "expense" : "income"
        let category = suggestedCategory(from: lower, type: type)
        let formatter = DateFormatter()
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.dateFormat = "yyyy-MM-dd"
        formatter.locale = Locale(identifier: "en_US_POSIX")
        entries.append([
            "id": UUID().uuidString,
            "type": type,
            "amount": amount,
            "category": category,
            "date": formatter.string(from: Date()),
            "note": String(("Bank SMS · " + message).prefix(200)),
            "paymentMethod": "Bank SMS",
            "bankSMSFingerprint": fingerprint
        ])
        db["entries"] = entries
        guard JSONSerialization.isValidJSONObject(db),
              let updated = try? JSONSerialization.data(withJSONObject: db, options: [.sortedKeys]) else {
            return "Import failed: BORA could not save this transaction."
        }
        defaults.set(updated, forKey: "budgetos-local-v1")
        NotificationCenter.default.post(name: .boraBankSMSImported, object: nil)
        return "Imported \(type) of ₹\(String(format: "%.2f", amount)) into BORA · \(category)."
    }

    private static func suggestedCategory(from message: String, type: String) -> String {
        guard type == "expense" else { return "Other" }
        if ["fuel", "petrol", "diesel", "fastag"].contains(where: { message.contains($0) }) { return "Transport" }
        if ["swiggy", "zomato", "restaurant", "food", "cafe"].contains(where: { message.contains($0) }) { return "Food & Dining" }
        if ["amazon", "flipkart", "myntra", "shopping"].contains(where: { message.contains($0) }) { return "Shopping" }
        if ["electricity", "water bill", "recharge", "broadband", "mobile bill"].contains(where: { message.contains($0) }) { return "Bills & Utilities" }
        return "Other"
    }
}

struct ImportBoraBankSMSIntent: AppIntent {
    static var title: LocalizedStringResource = "Import Bank Message with BORA"
    static var description = IntentDescription("Read a bank transaction message supplied by an Apple Shortcuts automation and add the transaction to BORA.")
    static var openAppWhenRun = false

    @Parameter(title: "Bank Message", description: "The message text supplied by your Messages automation.")
    var bankMessage: String

    func perform() async throws -> some IntentResult & ProvidesDialog {
        let result = BoraBankSMSImporter.importMessage(bankMessage)
        if result.hasPrefix("Imported expense") || result.hasPrefix("Imported income") {
            let type = result.hasPrefix("Imported expense") ? "expense" : "income"
            let amount: Double = {
                guard let symbolRange = result.range(of: "₹") else { return 0 }
                let afterSymbol = result[symbolRange.upperBound...]
                let numeric = String(afterSymbol.prefix { $0.isNumber || $0 == "," || $0 == "." })
                    .replacingOccurrences(of: ",", with: "")
                return Double(numeric) ?? 0
            }()
            let settings: [String: Any] = await MainActor.run {
                let defaults = UserDefaults.standard
                guard let data = defaults.data(forKey: "budgetos-local-v1"),
                      let db = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return [:] }
                return db["settings"] as? [String: Any] ?? [:]
            }
            if amount > 0 {
                let category = result.components(separatedBy: " · ").last?.trimmingCharacters(in: CharacterSet(charactersIn: ". ")) ?? "Other"
                await BoraNotificationCenter.shared.postImportedBankTransaction(
                    type: type, amount: amount, category: category, settings: settings
                )
            }
        }
        return .result(dialog: IntentDialog(stringLiteral: result))
    }
}

struct BoraBankSMSShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: ImportBoraBankSMSIntent(),
            phrases: ["Import a bank SMS with \(.applicationName)", "Import a bank message with \(.applicationName)", "Add a bank transaction with \(.applicationName)"],
            shortTitle: "Import Bank SMS",
            systemImageName: "message.badge"
        )
    }
}
