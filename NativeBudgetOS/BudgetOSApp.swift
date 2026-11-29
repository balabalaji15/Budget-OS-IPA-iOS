import SwiftUI
import Charts
import UniformTypeIdentifiers
import UIKit
import AuthenticationServices
import CryptoKit
import Security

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
                .preferredColorScheme(store.isLight ? .light : .dark)
                .background(AppPalette.background.ignoresSafeArea())
        }
    }
}

// MARK: - Local-first data store

@MainActor
final class BudgetStore: ObservableObject {
    @Published var db: [String: Any] = [:]
    @Published var selectedMonth = Calendar.current.startOfMonth
    @Published var alertMessage: String?
    @Published var showingAlert = false

    private let key = "budgetos-local-v1"
    private let legacyKey = "budgetos-webview-v3"

    init() { load() }

    private func load() {
        let defaults = UserDefaults.standard
        if let data = defaults.data(forKey: key),
           let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            db = object
        } else if let legacy = defaults.data(forKey: legacyKey),
                  let object = try? JSONSerialization.jsonObject(with: legacy) as? [String: Any] {
            db = object
            persist()
        } else {
            db = ["income": 0.0, "categories": [], "entries": [], "loans": [],
                  "assets": [], "liabilities": [], "goals": [], "recurringPayments": [],
                  "paymentCards": [], "bankAccounts": [], "chatHistory": [], "jarvisMemory": [],
                  "settings": ["animations": true, "glow": true, "smooth": true],
                  "profile": [:], "theme": "purple", "onboarding": ["completed": false]]
            persist()
        }
        normalize()
    }

    private func normalize() {
        for name in ["categories", "entries", "loans", "assets", "liabilities", "goals",
                     "recurringPayments", "paymentCards", "bankAccounts", "chatHistory", "jarvisMemory"] {
            if !(db[name] is [[String: Any]]) { db[name] = [[String: Any]]() }
        }
        if !(db["settings"] is [String: Any]) { db["settings"] = [:] }
        if !(db["profile"] is [String: Any]) { db["profile"] = [:] }
    }

    func persist() {
        guard JSONSerialization.isValidJSONObject(db),
              let data = try? JSONSerialization.data(withJSONObject: db, options: [.sortedKeys]) else { return }
        UserDefaults.standard.set(data, forKey: key)
        objectWillChange.send()
    }

    var categories: [[String: Any]] { db["categories"] as? [[String: Any]] ?? [] }
    var entries: [[String: Any]] { db["entries"] as? [[String: Any]] ?? [] }
    var loans: [[String: Any]] { db["loans"] as? [[String: Any]] ?? [] }
    var assets: [[String: Any]] { db["assets"] as? [[String: Any]] ?? [] }
    var liabilities: [[String: Any]] { db["liabilities"] as? [[String: Any]] ?? [] }
    var goals: [[String: Any]] { db["goals"] as? [[String: Any]] ?? [] }
    var recurring: [[String: Any]] { db["recurringPayments"] as? [[String: Any]] ?? [] }
    var isLight: Bool { (db["settings"] as? [String: Any])?["mode"] as? String == "light" }
    var onboardingComplete: Bool {
        if (db["onboarding"] as? [String: Any])?["completed"] as? Bool == true { return true }
        let profile = db["profile"] as? [String: Any] ?? [:]
        return !categories.isEmpty || !entries.isEmpty || number(db["income"]) > 0 ||
            !(profile["name"] as? String ?? "").isEmpty
    }

    var monthKey: String { selectedMonth.formatted(.iso8601.year().month().dateSeparator(.dash)) }
    var monthEntries: [[String: Any]] { entries.filter { (($0["date"] as? String) ?? "").hasPrefix(monthKey) } }
    var monthlyIncome: Double { number(db["income"]) + monthEntries.filter { ($0["type"] as? String) == "income" }.reduce(0) { $0 + number($1["amount"]) } }
    var expenses: Double { monthEntries.filter { ($0["type"] as? String) == "expense" }.reduce(0) { $0 + number($1["amount"]) } }
    var savings: Double { monthEntries.filter { ($0["type"] as? String) == "saving" }.reduce(0) { $0 + number($1["amount"]) } }
    var assetsTotal: Double { assets.reduce(0) { $0 + number($1["amount"]) } }
    var liabilitiesTotal: Double { liabilities.reduce(0) { $0 + number($1["amount"]) } + loans.reduce(0) { $0 + number($1["balance"] ?? $1["amount"]) } }

    func addEntry(type: String, amount: Double, category: String, date: Date, note: String, method: String) {
        var rows = entries
        rows.append(["id": UUID().uuidString, "type": type, "amount": amount, "category": category,
                     "date": date.formatted(.iso8601.year().month().day().dateSeparator(.dash)),
                     "note": note, "paymentMethod": method])
        db["entries"] = rows
        persist()
    }

    func addCategory(name: String, kind: String, budget: Double, icon: String, group: String, fixed: Bool, dueDay: Int) {
        var rows = categories
        rows.append(["id": UUID().uuidString, "name": name, "kind": kind, "budget": budget,
                     "icon": icon, "group": group, "fixedEnabled": fixed, "dueDay": dueDay])
        db["categories"] = rows
        persist()
    }

    func deleteCategory(_ id: String) {
        db["categories"] = categories.filter { ($0["id"] as? String) != id }
        persist()
    }

    func addLoan(name: String, principal: Double, balance: Double, emi: Double, paid: Int, total: Int, rate: Double, start: String, end: String) {
        var rows = loans
        rows.append(["id": UUID().uuidString, "name": name, "amount": principal, "balance": balance,
                     "emi": emi, "paid": paid, "total": total, "interestRate": rate,
                     "startDate": start, "endDate": end])
        db["loans"] = rows
        persist()
    }

    func deleteLoan(_ id: String) {
        db["loans"] = loans.filter { ($0["id"] as? String) != id }
        persist()
    }

    func addAsset(name: String, amount: Double, kind: String) {
        var rows = assets
        rows.append(["id": UUID().uuidString, "name": name, "amount": amount, "kind": kind])
        db["assets"] = rows
        persist()
    }

    func addLiability(name: String, amount: Double) {
        var rows = liabilities
        rows.append(["id": UUID().uuidString, "name": name, "amount": amount])
        db["liabilities"] = rows
        persist()
    }

    func remember(_ text: String) {
        var rows = db["jarvisMemory"] as? [[String: Any]] ?? []
        rows.append(["id": UUID().uuidString, "text": text, "date": Date().ISO8601Format()])
        db["jarvisMemory"] = Array(rows.suffix(50))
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

    func restore(_ data: Data) throws {
        guard let object = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              object["categories"] is [[String: Any]], object["entries"] is [[String: Any]] else {
            throw NSError(domain: "BudgetOS", code: 1, userInfo: [NSLocalizedDescriptionKey: "This backup is not a supported BudgetOS backup."])
        }
        db = object
        normalize()
        persist()
    }

    func jarvisAnswer(_ prompt: String) -> String {
        let q = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        let low = q.lowercased()
        if low.hasPrefix("remember ") {
            let note = String(q.dropFirst(9))
            remember(note)
            return "I saved that note in local JARVIS memory on this device."
        }
        if low.contains("emi") || low.contains("loan") {
            return "You have \(loans.count) tracked loans. Outstanding balance: \(money(liabilitiesTotal)). Open EMI Tracker to review each repayment."
        }
        if low.contains("goal") { return "You have \(goals.count) savings goals recorded. Your recorded savings this month are \(money(savings))." }
        if low.contains("spend") || low.contains("expense") || low.contains("report") {
            return "For \(monthKey), recorded income is \(money(monthlyIncome)), expenses are \(money(expenses)), and savings entries are \(money(savings))."
        }
        if low.contains("budget") { return "There are \(categories.count) budget categories. Your recorded expenses this month are \(money(expenses))." }
        return "I can summarize your locally stored BudgetOS data. Try asking about spending, your budget, loans, savings goals, or say “remember …” to save a note."
    }
}

// MARK: - Navigation and edge-to-edge layout

enum BudgetTab: String, CaseIterable {
    case home = "Home", budget = "Budget", spending = "Spending", netWorth = "Net Worth"
    var symbol: String {
        switch self {
        case .home: "house.fill"
        case .budget: "square.grid.2x2.fill"
        case .spending: "chart.pie.fill"
        case .netWorth: "diamond.fill"
        }
    }
}

struct BudgetOSRootView: View {
    @EnvironmentObject private var store: BudgetStore
    @State private var tab: BudgetTab = .home
    @State private var sheet: NativeSheet?
    @State private var showMore = false
    @State private var backupDocument: BudgetBackupDocument?
    @State private var showingImporter = false
    @State private var showingExporter = false

    @EnvironmentObject private var drive: GoogleDriveService

    var body: some View {
        Group {
            if store.onboardingComplete {
                ZStack {
                    AppPalette.background.ignoresSafeArea()
                    VStack(spacing: 0) {
                        HStack {
                            BrandMark()
                            Spacer()
                            Button { open(.jarvis) } label: { Image(systemName: "sparkles") }
                            Button { open(.emi) } label: { Image(systemName: "calendar.badge.clock") }
                            Button { open(.settings) } label: { Image(systemName: "gearshape.fill") }
                            Button { showMore = true } label: { Image(systemName: "ellipsis.circle") }
                        }
                        .font(.system(size: 17, weight: .semibold))
                        .foregroundStyle(AppPalette.lavender)
                        .padding(.horizontal, 18)
                        .padding(.top, 8)
                        .padding(.bottom, 9)
                        .background { Rectangle().fill(.ultraThinMaterial).ignoresSafeArea(edges: .top) }

                        HStack(spacing: 16) {
                            Button {
                                store.selectedMonth = Calendar.current.date(byAdding: .month, value: -1, to: store.selectedMonth) ?? store.selectedMonth
                            } label: { Image(systemName: "chevron.left").font(.system(size: 12, weight: .bold)) }
                            Spacer()
                            Text(store.selectedMonth.formatted(.dateTime.month(.abbreviated).year()))
                                .font(.system(size: 12, weight: .semibold))
                            Spacer()
                            Button {
                                store.selectedMonth = Calendar.current.date(byAdding: .month, value: 1, to: store.selectedMonth) ?? store.selectedMonth
                            } label: { Image(systemName: "chevron.right").font(.system(size: 12, weight: .bold)) }
                        }
                        .foregroundStyle(AppPalette.lavender)
                        .padding(.horizontal, 16).padding(.vertical, 10)
                        .background(AppPalette.card.opacity(0.7))

                        Group {
                            switch tab {
                            case .home: DashboardScreen(onOpen: open)
                            case .budget: BudgetScreen(onAdd: { sheet = .category })
                            case .spending: SpendingScreen()
                            case .netWorth: NetWorthScreen(onAddAsset: { sheet = .asset }, onAddLiability: { sheet = .liability })
                            }
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity)

                        bottomDock
                            .background { Rectangle().fill(.ultraThinMaterial).ignoresSafeArea(edges: .bottom) }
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
                .presentationDetents(item == .transaction || item == .income || item == .expense ? [.large] : [.medium, .large])
                .presentationDragIndicator(.visible)
        }
        .sheet(isPresented: $showMore) {
            MoreFeaturesScreen(onOpen: open, onImport: { showingImporter = true }, onExport: { showingExporter = true })
                .environmentObject(store)
                .environmentObject(drive)
                .presentationDetents([.large])
        }
        .fileImporter(isPresented: $showingImporter, allowedContentTypes: [.json]) { result in
            do { let url = try result.get(); let data = try Data(contentsOf: url); try store.restore(data) }
            catch { store.alertMessage = error.localizedDescription; store.showingAlert = true }
        }
        .fileExporter(isPresented: $showingExporter, document: backupDocument ?? BudgetBackupDocument(data: store.backupData() ?? Data()), contentType: .json, defaultFilename: "BudgetOS-Backup") { _ in }
        .alert("BudgetOS", isPresented: $store.showingAlert) { Button("OK", role: .cancel) {} } message: { Text(store.alertMessage ?? "") }
    }

    private var bottomDock: some View {
        HStack(spacing: 0) {
            dockButton(.home)
            dockButton(.budget)
            Button { sheet = .transaction } label: {
                Image(systemName: "plus")
                    .font(.system(size: 25, weight: .bold))
                    .foregroundStyle(.white)
                    .frame(width: 56, height: 56)
                    .background(LinearGradient(colors: [AppPalette.purple, AppPalette.pink], startPoint: .topLeading, endPoint: .bottomTrailing), in: Circle())
                    .shadow(color: AppPalette.purple.opacity(0.4), radius: 14, y: 5)
            }
            .frame(maxWidth: .infinity)
            dockButton(.spending)
            dockButton(.netWorth)
        }
        .padding(.horizontal, 11)
        .padding(.top, 9)
        .padding(.bottom, 5)
        .overlay(alignment: .top) { Rectangle().fill(.white.opacity(0.08)).frame(height: 1) }
    }

    private func dockButton(_ value: BudgetTab) -> some View {
        Button { tab = value } label: {
            VStack(spacing: 4) {
                Image(systemName: value.symbol).font(.system(size: 18, weight: .semibold))
                Text(value.rawValue).font(.system(size: 10, weight: .medium)).lineLimit(1)
            }
            .foregroundStyle(tab == value ? AppPalette.lavender : AppPalette.muted)
            .frame(maxWidth: .infinity)
            .frame(height: 52)
        }
    }

    private func open(_ destination: NativeDestination) {
        showMore = false
        switch destination {
        case .home: tab = .home
        case .budget: tab = .budget
        case .spending: tab = .spending
        case .netWorth: tab = .netWorth
        default: sheet = .destination(destination)
        }
    }
}

enum NativeDestination: String, CaseIterable, Identifiable {
    case home = "Home", budget = "Budget", spending = "Spending", netWorth = "Net Worth"
    case emi = "EMI Tracker", jarvis = "JARVIS", insights = "Insights", settings = "Settings", appearance = "Appearance", goals = "Savings Goals", recurring = "Recurring Payments", cards = "Payment Cards", coach = "Budget Coach"
    var id: String { rawValue }
    var symbol: String {
        switch self {
        case .home: "house.fill"
        case .budget: "square.grid.2x2.fill"
        case .spending: "chart.pie.fill"
        case .netWorth: "diamond.fill"
        case .emi: "calendar.badge.clock"
        case .jarvis: "sparkles"
        case .insights: "lightbulb"
        case .settings: "gearshape"
        case .appearance: "paintpalette"
        case .goals: "target"
        case .recurring: "repeat"
        case .cards: "creditcard"
        case .coach: "chart.bar.doc.horizontal"
        }
    }
}

enum NativeSheet: Identifiable, Equatable {
    case transaction, income, expense, category, loan, bill, asset, liability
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
        case .destination(let d): d.rawValue
        }
    }
}

struct DashboardScreen: View {
    @EnvironmentObject private var store: BudgetStore
    let onOpen: (NativeDestination) -> Void
    var body: some View {
        ScrollView(showsIndicators: false) {
            VStack(alignment: .leading, spacing: 16) {
                HStack {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("Good day").font(.system(size: 13)).foregroundStyle(AppPalette.muted)
                        Text("Your finances").font(.system(size: 27, weight: .bold, design: .rounded)).foregroundStyle(AppPalette.text)
                    }
                    Spacer()
                }
                balanceCard
                HStack(spacing: 10) {
                    MetricCard(title: "Income", amount: money(store.monthlyIncome), symbol: "arrow.down.left", tint: AppPalette.green)
                    MetricCard(title: "Spent", amount: money(store.expenses), symbol: "arrow.up.right", tint: AppPalette.pink)
                }
                sectionHeader("Budget overview", action: "View all") { onOpen(.budget) }
                let plan = store.categories.filter { ($0["kind"] as? String) == "expense" }.reduce(0) { $0 + number($1["budget"]) }
                ProgressCard(title: "Monthly budget used", amount: store.expenses, target: plan)
                sectionHeader("Fixed commitments", action: "EMI tracker") { onOpen(.emi) }
                let fixed = store.categories.filter { ($0["fixedEnabled"] as? Bool) == true }
                if fixed.isEmpty { EmptyCard(text: "No fixed commitments added yet.") }
                else { ForEach(fixed.indices, id: \.self) { i in CategoryRow(category: fixed[i]) } }
                sectionHeader("Quick access", action: "More") { onOpen(.settings) }
                LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 10) {
                    QuickLink(title: "EMI Tracker", symbol: "calendar.badge.clock") { onOpen(.emi) }
                    QuickLink(title: "JARVIS AI", symbol: "sparkles") { onOpen(.jarvis) }
                    QuickLink(title: "Insights", symbol: "lightbulb") { onOpen(.insights) }
                    QuickLink(title: "Savings Goals", symbol: "target") { onOpen(.goals) }
                }
            }
            .padding(.horizontal, 18)
            .padding(.top, 18)
            .padding(.bottom, 24)
        }
    }
    private func sectionHeader(_ title: String, action: String, onTap: @escaping () -> Void) -> some View {
        HStack {
            Text(title).font(.system(size: 17, weight: .bold)).foregroundStyle(AppPalette.text)
            Spacer()
            Button(action, action: onTap).font(.system(size: 11, weight: .semibold)).foregroundStyle(AppPalette.lavender)
        }
    }
    private var monthPicker: some View {
        HStack(spacing: 8) {
            Button { store.selectedMonth = Calendar.current.date(byAdding: .month, value: -1, to: store.selectedMonth) ?? store.selectedMonth } label: { Image(systemName: "chevron.left") }
            Text(store.selectedMonth.formatted(.dateTime.month(.abbreviated).year())).font(.system(size: 12, weight: .semibold))
            Button { store.selectedMonth = Calendar.current.date(byAdding: .month, value: 1, to: store.selectedMonth) ?? store.selectedMonth } label: { Image(systemName: "chevron.right") }
        }
        .foregroundStyle(AppPalette.lavender)
        .padding(9)
        .background(AppPalette.card, in: Capsule())
    }
    private var balanceCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("AVAILABLE BALANCE").font(.system(size: 10, weight: .bold)).tracking(1.1).foregroundStyle(.white.opacity(0.75))
            Text(money(store.monthlyIncome - store.expenses)).font(.system(size: 33, weight: .bold, design: .rounded)).foregroundStyle(.white).minimumScaleFactor(0.7).lineLimit(1)
            HStack {
                Label("Income \(money(store.monthlyIncome))", systemImage: "arrow.down.left")
                Spacer()
                Label("Spent \(money(store.expenses))", systemImage: "arrow.up.right")
            }.font(.system(size: 11, weight: .medium)).foregroundStyle(.white.opacity(0.83))
        }
        .padding(19)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(LinearGradient(colors: [Color(hex: 0x5424C8), Color(hex: 0xA04BFF), Color(hex: 0x36166C)], startPoint: .topLeading, endPoint: .bottomTrailing), in: RoundedRectangle(cornerRadius: 24, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 24).stroke(.white.opacity(0.22), lineWidth: 1))
        .shadow(color: AppPalette.purple.opacity(0.25), radius: 18, y: 8)
    }
}

struct BudgetScreen: View {
    @EnvironmentObject private var store: BudgetStore
    let onAdd: () -> Void
    @State private var filter = "all"
    var rows: [[String: Any]] { store.categories.filter { filter == "all" || ($0["kind"] as? String) == filter } }
    var body: some View {
        ScrollView(showsIndicators: false) {
            VStack(alignment: .leading, spacing: 15) {
                HStack { ScreenTitle(title: "Budget", subtitle: "Plan and manage categories"); Spacer(); Button(action: onAdd) { Image(systemName: "plus").font(.system(size: 16, weight: .bold)).padding(12).background(AppPalette.purple, in: Circle()) } }
                Picker("Category type", selection: $filter) {
                    Text("All").tag("all"); Text("Expenses").tag("expense"); Text("Savings").tag("saving")
                }.pickerStyle(.segmented)
                if rows.isEmpty { EmptyCard(text: "No categories yet. Add your first budget category.") }
                ForEach(rows.indices, id: \.self) { index in
                    let item = rows[index]
                    VStack(alignment: .leading, spacing: 10) {
                        HStack {
                            Text((item["icon"] as? String) ?? "•").font(.system(size: 22))
                            VStack(alignment: .leading, spacing: 2) {
                                Text((item["name"] as? String) ?? "Category").font(.system(size: 15, weight: .semibold))
                                Text((item["kind"] as? String) == "saving" ? "Savings" : "Expense").font(.system(size: 11)).foregroundStyle(AppPalette.muted)
                            }
                            Spacer()
                            Text(money(number(item["budget"]))).font(.system(size: 15, weight: .bold)).foregroundStyle(AppPalette.lavender)
                        }
                        let used = store.monthEntries.filter { ($0["category"] as? String) == (item["name"] as? String) && ($0["type"] as? String) == "expense" }.reduce(0) { $0 + number($1["amount"]) }
                        ProgressCard(title: "Spent \(money(used))", amount: used, target: number(item["budget"]))
                        HStack {
                            if (item["fixedEnabled"] as? Bool) == true { Label("Fixed", systemImage: "checkmark.circle.fill").font(.system(size: 10)).foregroundStyle(AppPalette.green) }
                            Spacer()
                            Button(role: .destructive) { store.deleteCategory((item["id"] as? String) ?? "") } label: { Label("Delete", systemImage: "trash").font(.system(size: 11)) }
                        }
                    }.padding(15).nativeCard()
                }
            }.padding(.horizontal, 18).padding(.top, 18).padding(.bottom, 24)
        }
    }
}

struct SpendingScreen: View {
    @EnvironmentObject private var store: BudgetStore
    var categoryTotals: [(String, Double)] {
        Dictionary(grouping: store.monthEntries.filter { ($0["type"] as? String) == "expense" }, by: { ($0["category"] as? String) ?? "Other" })
            .map { ($0.key, $0.value.reduce(0) { $0 + number($1["amount"]) }) }.sorted { $0.1 > $1.1 }
    }
    var body: some View {
        ScrollView(showsIndicators: false) {
            VStack(alignment: .leading, spacing: 15) {
                ScreenTitle(title: "Spending", subtitle: "Understand where your money goes")
                HStack {
                    Button { store.selectedMonth = Calendar.current.date(byAdding: .month, value: -1, to: store.selectedMonth) ?? store.selectedMonth } label: { Image(systemName: "chevron.left") }
                    Spacer()
                    Text(store.selectedMonth.formatted(.dateTime.month(.wide).year())).font(.system(size: 14, weight: .semibold))
                    Spacer()
                    Button { store.selectedMonth = Calendar.current.date(byAdding: .month, value: 1, to: store.selectedMonth) ?? store.selectedMonth } label: { Image(systemName: "chevron.right") }
                }.padding(13).nativeCard()
                HStack(spacing: 10) {
                    MetricCard(title: "Expenses", amount: money(store.expenses), symbol: "arrow.up.right", tint: AppPalette.pink)
                    MetricCard(title: "Savings", amount: money(store.savings), symbol: "banknote", tint: AppPalette.green)
                }
                Text("Category breakdown").font(.system(size: 18, weight: .bold))
                if categoryTotals.isEmpty { EmptyCard(text: "Transactions will appear here when you record spending.") }
                else {
                    Chart(categoryTotals, id: \.0) { item in
                        SectorMark(angle: .value("Amount", item.1), innerRadius: .ratio(0.62), angularInset: 3)
                            .foregroundStyle(by: .value("Category", item.0))
                    }
                    .frame(height: 210)
                    .padding(12).nativeCard()
                    ForEach(categoryTotals, id: \.0) { item in HStack { Circle().fill(AppPalette.purple).frame(width: 8, height: 8); Text(item.0); Spacer(); Text(money(item.1)).fontWeight(.semibold) }.font(.system(size: 12)).padding(.vertical, 4) }
                }
                Text("Transactions").font(.system(size: 18, weight: .bold))
                ForEach(store.monthEntries.indices.reversed(), id: \.self) { i in
                    let entry = store.monthEntries[i]
                    HStack {
                        VStack(alignment: .leading, spacing: 3) {
                            Text((entry["category"] as? String) ?? "Transaction").font(.system(size: 13, weight: .semibold))
                            Text((entry["date"] as? String) ?? "").font(.system(size: 10)).foregroundStyle(AppPalette.muted)
                        }
                        Spacer()
                        Text(money(number(entry["amount"]))).font(.system(size: 13, weight: .semibold)).foregroundStyle((entry["type"] as? String) == "income" ? AppPalette.green : AppPalette.text)
                    }.padding(12).nativeCard()
                }
            }.padding(.horizontal, 18).padding(.top, 72).padding(.bottom, 24)
        }
    }
}

struct NetWorthScreen: View {
    @EnvironmentObject private var store: BudgetStore
    let onAddAsset: () -> Void
    let onAddLiability: () -> Void
    var body: some View {
        ScrollView(showsIndicators: false) {
            VStack(alignment: .leading, spacing: 15) {
                ScreenTitle(title: "Net Worth", subtitle: "Your overall financial position")
                VStack(alignment: .leading, spacing: 7) {
                    Text("TOTAL NET WORTH").font(.system(size: 10, weight: .bold)).tracking(1).foregroundStyle(.white.opacity(0.7))
                    Text(money(store.assetsTotal - store.liabilitiesTotal)).font(.system(size: 32, weight: .bold, design: .rounded)).foregroundStyle(.white)
                    HStack { Text("Assets  \(money(store.assetsTotal))"); Spacer(); Text("Liabilities  \(money(store.liabilitiesTotal))") }.font(.system(size: 11)).foregroundStyle(.white.opacity(0.8))
                }.padding(18).frame(maxWidth: .infinity, alignment: .leading).background(LinearGradient(colors: [AppPalette.purple, Color(hex: 0x35105E)], startPoint: .topLeading, endPoint: .bottomTrailing), in: RoundedRectangle(cornerRadius: 22))
                HStack { Text("Assets").font(.system(size: 18, weight: .bold)); Spacer(); Button(action: onAddAsset) { Label("Add", systemImage: "plus").font(.system(size: 12, weight: .semibold)) } }
                ForEach(store.assets.indices, id: \.self) { i in AssetRow(item: store.assets[i]) }
                HStack { Text("Liabilities").font(.system(size: 18, weight: .bold)); Spacer(); Button(action: onAddLiability) { Label("Add", systemImage: "plus").font(.system(size: 12, weight: .semibold)) } }
                ForEach(store.liabilities.indices, id: \.self) { i in AssetRow(item: store.liabilities[i]) }
                HStack { Text("Loans and EMIs").font(.system(size: 18, weight: .bold)); Spacer(); Text(money(store.loans.reduce(0) { $0 + number($1["balance"]) })).foregroundStyle(AppPalette.pink) }
                ForEach(store.loans.indices, id: \.self) { i in AssetRow(item: store.loans[i], amountKey: "balance") }
            }.padding(.horizontal, 18).padding(.top, 72).padding(.bottom, 24)
        }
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
    @State private var icon = "•"
    @State private var group = "living"
    @State private var fixed = false
    @State private var dueDay = "1"
    @State private var balance = ""
    @State private var emi = ""
    @State private var paid = "0"
    @State private var total = "12"
    @State private var rate = ""
    @State private var startDate = ""
    @State private var endDate = ""
    @State private var kindChoice = "account"

    var title: String {
        switch kind {
        case .transaction: "Add Transaction"
        case .income: "Add Income"
        case .expense: "Add Expense"
        case .category: "New Category"
        case .loan: "Add Loan / EMI"
        case .bill: "Add Fixed Bill"
        case .asset: "Add Asset"
        case .liability: "Add Liability"
        case .destination(let d): d.rawValue
        }
    }

    var body: some View {
        NavigationStack {
            Form {
                switch kind {
                case .transaction, .income, .expense:
                    Picker("Type", selection: $type) { Text("Expense").tag("expense"); Text("Income").tag("income"); Text("Savings").tag("saving") }
                    field("Amount (₹)", text: $amount, numeric: true)
                    Picker("Category", selection: $category) {
                        Text("Uncategorized").tag("")
                        ForEach(store.categories, id: \.idString) { Text(($0["name"] as? String) ?? "Category").tag(($0["name"] as? String) ?? "") }
                    }
                    DatePicker("Date", selection: .constant(Date()), displayedComponents: .date)
                    field("Payment method", text: $kindChoice)
                    field("Note", text: $note)
                case .category, .bill:
                    field(kind == .bill ? "Bill name" : "Category name", text: $name)
                    field("Monthly budget / amount (₹)", text: $amount, numeric: true)
                    field("Icon (emoji)", text: $icon)
                    Picker("Type", selection: $type) { Text("Expense").tag("expense"); Text("Savings").tag("saving") }
                    Picker("Group", selection: $group) { Text("Living").tag("living"); Text("Fixed").tag("fixed"); Text("Savings").tag("savings") }
                    Toggle("Fixed monthly commitment", isOn: $fixed)
                    field("Due day (1–31)", text: $dueDay, numeric: true)
                case .loan:
                    field("Loan name", text: $name)
                    field("Original principal (₹)", text: $amount, numeric: true)
                    field("Outstanding balance (₹)", text: $balance, numeric: true)
                    field("Monthly EMI (₹)", text: $emi, numeric: true)
                    field("Interest rate (%)", text: $rate, numeric: true)
                    field("EMIs paid", text: $paid, numeric: true)
                    field("Total EMIs", text: $total, numeric: true)
                    field("Loan start date", text: $startDate)
                    field("Last EMI / end date", text: $endDate)
                case .asset, .liability:
                    field("Name", text: $name)
                    field("Amount (₹)", text: $amount, numeric: true)
                    if kind == .asset { Picker("Type", selection: $kindChoice) { Text("Account").tag("account"); Text("Investment").tag("investment"); Text("Other").tag("other") } }
                case .destination(let destination):
                    DestinationDetailScreen(destination: destination)
                }
            }
            .scrollContentBackground(.hidden)
            .background(AppPalette.background)
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) { if !isDestination { Button("Save") { save() }.disabled(!canSave) } }
            }
        }
        .tint(AppPalette.purple)
    }

    private var isDestination: Bool { if case .destination = kind { return true }; return false }
    private var canSave: Bool { !amount.isEmpty || !name.isEmpty }
    @ViewBuilder private func field(_ title: String, text: Binding<String>, numeric: Bool = false) -> some View {
        TextField(title, text: text).keyboardType(numeric ? .decimalPad : .default)
    }
    private func save() {
        let value = Double(amount) ?? 0
        switch kind {
        case .transaction, .income, .expense:
            let selected = kind == .income ? "income" : kind == .expense ? "expense" : type
            store.addEntry(type: selected, amount: value, category: category.isEmpty ? "Other" : category, date: Date(), note: note, method: kindChoice)
        case .category, .bill:
            store.addCategory(name: name, kind: type, budget: value, icon: icon, group: group, fixed: fixed || kind == .bill, dueDay: Int(dueDay) ?? 1)
        case .loan:
            store.addLoan(name: name, principal: value, balance: Double(balance) ?? value, emi: Double(emi) ?? 0, paid: Int(paid) ?? 0, total: Int(total) ?? 0, rate: Double(rate) ?? 0, start: startDate, end: endDate)
        case .asset: store.addAsset(name: name, amount: value, kind: kindChoice)
        case .liability: store.addLiability(name: name, amount: value)
        case .destination: break
        }
        dismiss()
    }
}

struct DestinationDetailScreen: View {
    @EnvironmentObject private var store: BudgetStore
    let destination: NativeDestination
    @State private var prompt = ""
    @State private var response = "Hello! I’m JARVIS. Ask about your budget, spending, savings or EMIs."
    @State private var filter = "all"
    @State private var newGoal = ""
    @State private var goalTarget = ""
    @State private var recurringName = ""
    @State private var recurringAmount = ""
    @State private var cardName = ""
    @State private var cardLast4 = ""
    @State private var profileName = ""
    @State private var profileIncome = ""
    var body: some View {
        Group {
            switch destination {
            case .home, .budget, .spending, .netWorth: Text("Open this section from the main navigation.")
            case .emi: emiView
            case .jarvis: jarvisView
            case .insights: insightsView
            case .settings: settingsView
            case .appearance: appearanceView
            case .goals: goalsView
            case .recurring: recurringView
            case .cards: cardsView
            case .coach: coachView
            }
        }
        .padding(.horizontal, 4)
    }

    private var emiView: some View {
        VStack(alignment: .leading, spacing: 12) {
            Picker("Loans", selection: $filter) { Text("All").tag("all"); Text("Active").tag("active"); Text("Closed").tag("closed") }.pickerStyle(.segmented)
            ForEach(store.loans.indices, id: \.self) { i in
                let loan = store.loans[i]
                let closed = number(loan["balance"]) <= 0
                if filter == "all" || (filter == "active" && !closed) || (filter == "closed" && closed) {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack { Text((loan["name"] as? String) ?? "Loan").fontWeight(.semibold); Spacer(); Text(money(number(loan["balance"]))).foregroundStyle(AppPalette.pink) }
                        Text("EMI \(money(number(loan["emi"]))) · \(loan["paid"] ?? 0)/\(loan["total"] ?? 0) paid").font(.system(size: 11)).foregroundStyle(AppPalette.muted)
                        ProgressCard(title: "Repayment progress", amount: number(loan["paid"]), target: number(loan["total"]))
                        Button(role: .destructive) { store.deleteLoan((loan["id"] as? String) ?? "") } label: { Label("Remove loan", systemImage: "trash") }.font(.system(size: 11))
                    }.padding(13).nativeCard()
                }
            }
            if store.loans.isEmpty { EmptyCard(text: "No loans yet. Use Quick Add to record a loan or EMI.") }
        }
    }
    private var jarvisView: some View {
        VStack(spacing: 12) {
            Image(systemName: "sparkles").font(.system(size: 40)).foregroundStyle(AppPalette.lavender).frame(maxWidth: .infinity).padding(18).background(AppPalette.card, in: RoundedRectangle(cornerRadius: 20))
            Text(response).font(.system(size: 14)).frame(maxWidth: .infinity, alignment: .leading).padding(14).nativeCard()
            HStack {
                TextField("Ask JARVIS anything…", text: $prompt).textFieldStyle(.roundedBorder)
                Button { response = store.jarvisAnswer(prompt); prompt = "" } label: { Image(systemName: "paperplane.fill").padding(12).background(AppPalette.purple, in: Circle()) }
            }
            ForEach(["Plan next month", "Analyze my spending", "Check EMI status", "How can I save more?"], id: \.self) { item in Button(item) { prompt = item; response = store.jarvisAnswer(item) }.font(.system(size: 12)).frame(maxWidth: .infinity, alignment: .leading).padding(10).nativeCard() }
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
    private var appearanceView: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Theme mode").fontWeight(.bold)
            Button("Dark theme") { store.setSetting("mode", value: "dark") }.buttonStyle(.borderedProminent)
            Button("Light theme") { store.setSetting("mode", value: "light") }.buttonStyle(.bordered)
            Text("Accent color").fontWeight(.bold).padding(.top, 8)
            ForEach(["purple", "blue", "green"], id: \.self) { value in Button(value.capitalized) { store.db["theme"] = value; store.persist() }.buttonStyle(.bordered) }
        }
    }
    private var goalsView: some View {
        VStack(alignment: .leading, spacing: 10) {
            TextField("Goal name", text: $newGoal).textFieldStyle(.roundedBorder)
            TextField("Target amount (₹)", text: $goalTarget).keyboardType(.decimalPad).textFieldStyle(.roundedBorder)
            Button("Add savings goal") {
                var rows = store.goals
                rows.append(["id": UUID().uuidString, "name": newGoal, "target": Double(goalTarget) ?? 0, "saved": 0.0])
                store.db["goals"] = rows; store.persist(); newGoal = ""; goalTarget = ""
            }.buttonStyle(.borderedProminent)
            ForEach(store.goals.indices, id: \.self) { i in let goal = store.goals[i]; VStack(alignment: .leading) { Text((goal["name"] as? String) ?? "Goal"); ProgressCard(title: "Saved \(money(number(goal["saved"])))", amount: number(goal["saved"]), target: number(goal["target"])) }.padding(12).nativeCard() }
        }
    }
    private var recurringView: some View {
        VStack(alignment: .leading, spacing: 10) {
            TextField("Payment name", text: $recurringName).textFieldStyle(.roundedBorder)
            TextField("Amount (₹)", text: $recurringAmount).keyboardType(.decimalPad).textFieldStyle(.roundedBorder)
            Button("Add recurring payment") { var rows = store.recurring; rows.append(["id": UUID().uuidString, "name": recurringName, "amount": Double(recurringAmount) ?? 0, "day": 1, "frequency": "monthly", "active": true]); store.db["recurringPayments"] = rows; store.persist(); recurringName = ""; recurringAmount = "" }.buttonStyle(.borderedProminent)
            ForEach(store.recurring.indices, id: \.self) { i in Text("\((store.recurring[i]["name"] as? String) ?? "Payment") · \(money(number(store.recurring[i]["amount"])))").padding(12).frame(maxWidth: .infinity, alignment: .leading).nativeCard() }
        }
    }
    private var cardsView: some View {
        VStack(alignment: .leading, spacing: 10) {
            TextField("Card nickname", text: $cardName).textFieldStyle(.roundedBorder)
            TextField("Last four digits only", text: $cardLast4).keyboardType(.numberPad).textFieldStyle(.roundedBorder)
            Button("Save card reference") { var rows = store.db["paymentCards"] as? [[String: Any]] ?? []; rows.append(["id": UUID().uuidString, "name": cardName, "last4": String(cardLast4.suffix(4))]); store.db["paymentCards"] = rows; store.persist(); cardName = ""; cardLast4 = "" }.buttonStyle(.borderedProminent)
            Text("Never store a full card number, CVV or PIN.").font(.system(size: 11)).foregroundStyle(AppPalette.muted)
        }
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
            Text("Your BudgetOS data is stored locally on this device.")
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
                    ForEach([NativeDestination.emi, .jarvis, .insights, .goals, .recurring, .cards, .coach], id: \.self) { destination in
                        Button { onOpen(destination) } label: { Label(destination.rawValue, systemImage: destination.symbol) }
                    }
                }
                Section("App") {
                    ForEach([NativeDestination.settings, .appearance], id: \.self) { destination in Button { onOpen(destination) } label: { Label(destination.rawValue, systemImage: destination.symbol) } }
                }
                Section("Data") {
                    Button(action: onExport) { Label("Export BudgetOS backup", systemImage: "square.and.arrow.up") }
                    Button(action: onImport) { Label("Restore BudgetOS backup", systemImage: "square.and.arrow.down") }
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
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("BudgetOS-Transactions.csv")
        try? csv.data(using: .utf8)?.write(to: url)
        let activity = UIActivityViewController(activityItems: [url], applicationActivities: nil)
        UIApplication.shared.topViewController?.present(activity, animated: true)
    }
}

// MARK: - Reusable native components

struct BrandMark: View {
    var body: some View {
        HStack(spacing: 8) {
            Image("BudgetOSLogo").resizable().scaledToFit().frame(width: 34, height: 34)
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            VStack(alignment: .leading, spacing: 1) {
                Text("BUDGET OS").font(.system(size: 11, weight: .heavy, design: .rounded)).tracking(0.7)
                Text("PLAN · TRACK · GROW").font(.system(size: 7, weight: .medium)).tracking(0.8).foregroundStyle(AppPalette.muted)
            }
        }
        .foregroundStyle(AppPalette.text)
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
            Text(amount).font(.system(size: 20, weight: .bold, design: .rounded)).foregroundStyle(AppPalette.text).lineLimit(1).minimumScaleFactor(0.7)
        }.frame(maxWidth: .infinity, alignment: .leading).padding(14).nativeCard()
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
            Text(money(number(category["budget"]))).font(.system(size: 13, weight: .semibold))
        }.padding(12).nativeCard()
    }
}
struct AssetRow: View {
    let item: [String: Any]; var amountKey = "amount"
    var body: some View {
        HStack { Text((item["name"] as? String) ?? "Item"); Spacer(); Text(money(number(item[amountKey]))).fontWeight(.semibold) }.font(.system(size: 13)).padding(12).nativeCard()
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
        content.background(AppPalette.card, in: RoundedRectangle(cornerRadius: 17, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 17, style: .continuous).stroke(AppPalette.stroke, lineWidth: 1))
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
        connectedScenes.compactMap { $0 as? UIWindowScene }.flatMap(\.windows).first { $0.isKeyWindow }?.rootViewController
    }
}
struct BudgetBackupDocument: FileDocument {
    static var readableContentTypes: [UTType] { [.json] }
    var data: Data
    init(data: Data) { self.data = data }
    init(configuration: ReadConfiguration) throws { data = configuration.file.regularFileContents ?? Data() }
    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper { FileWrapper(regularFileWithContents: data) }
}
enum AppPalette {
    static let background = Color(hex: 0x090414)
    static let card = Color(hex: 0x19122A)
    static let stroke = Color(hex: 0x3B2856)
    static let purple = Color(hex: 0x823CFF)
    static let pink = Color(hex: 0xA04BFF)
    static let lavender = Color(hex: 0xD7B9FF)
    static let green = Color(hex: 0x10C878)
    static let muted = Color(hex: 0x9B91AE)
    static let text = Color(hex: 0xF7F2FF)
    static let track = Color(hex: 0x34264B)
}
extension Color {
    init(hex: UInt) { self.init(red: Double((hex >> 16) & 0xff) / 255, green: Double((hex >> 8) & 0xff) / 255, blue: Double(hex & 0xff) / 255) }
}
func number(_ value: Any?) -> Double {
    if let value = value as? NSNumber { return value.doubleValue }
    if let value = value as? String { return Double(value) ?? 0 }
    return 0
}
func money(_ value: Double) -> String {
    let formatter = NumberFormatter()
    formatter.numberStyle = .currency
    formatter.currencyCode = "INR"
    formatter.locale = Locale(identifier: "en_IN")
    formatter.maximumFractionDigits = 0
    return formatter.string(from: NSNumber(value: value)) ?? "₹0"
}
