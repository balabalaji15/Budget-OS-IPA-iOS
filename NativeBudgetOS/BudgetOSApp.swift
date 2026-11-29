import SwiftUI
import Combine

@main
struct BudgetOSNativeApp: App {
    @StateObject private var store = BudgetStore()
    var body: some Scene {
        WindowGroup {
            AppRootView()
                .environmentObject(store)
                .preferredColorScheme(store.theme == "Light" ? .light : .dark)
        }
    }
}

final class BudgetStore: ObservableObject {
    @Published var transactions: [BudgetTransaction] = [] { didSet { save() } }
    @Published var categories: [BudgetCategory] = BudgetCategory.samples { didSet { save() } }
    @Published var loans: [BudgetLoan] = BudgetLoan.samples { didSet { save() } }
    @Published var accounts: [FinanceAccount] = FinanceAccount.samples { didSet { save() } }
    @Published var theme = "Dark" { didSet { save() } }
    @Published var uiScale = 1.0 { didSet { save() } }
    @Published var textScale = 1.0 { didSet { save() } }
    @Published var accessChosen = false { didSet { save() } }
    @Published var onboardingComplete = false { didSet { save() } }

    private let storageKey = "budgetos.native.experiment.v1"
    private var isLoading = true

    init() {
        if let data = UserDefaults.standard.data(forKey: storageKey),
           let snapshot = try? JSONDecoder().decode(StoreSnapshot.self, from: data) {
            transactions = snapshot.transactions
            categories = snapshot.categories
            loans = snapshot.loans
            accounts = snapshot.accounts
            theme = snapshot.theme
            uiScale = snapshot.uiScale
            textScale = snapshot.textScale
            accessChosen = snapshot.accessChosen
            onboardingComplete = snapshot.onboardingComplete
        }
        isLoading = false
    }

    private func save() {
        guard !isLoading else { return }
        let snapshot = StoreSnapshot(
            transactions: transactions, categories: categories, loans: loans,
            accounts: accounts, theme: theme, uiScale: uiScale,
            textScale: textScale, accessChosen: accessChosen,
            onboardingComplete: onboardingComplete
        )
        if let data = try? JSONEncoder().encode(snapshot) {
            UserDefaults.standard.set(data, forKey: storageKey)
        }
    }

    var income: Double { transactions.filter { $0.kind == .income }.reduce(50000) { $0 + $1.amount } }
    var spent: Double { transactions.filter { $0.kind == .expense }.reduce(18400) { $0 + $1.amount } }
    var remaining: Double { max(0, income - spent) }
    var netWorth: Double {
        accounts.reduce(0) { $0 + $1.balance } - loans.filter { $0.active }.reduce(0) { $0 + $1.remaining }
    }

    func add(_ transaction: BudgetTransaction) { transactions.insert(transaction, at: 0) }
    func addCategory(name: String, budget: Double) {
        categories.append(BudgetCategory(name: name, budget: budget, spent: 0, symbol: "square.grid.2x2.fill", kind: "Expense"))
    }
    func addLoan(name: String, emi: Double, remaining: Double) {
        loans.append(BudgetLoan(name: name, emi: emi, remaining: remaining, paid: 0, total: 12, active: true))
    }
}

struct StoreSnapshot: Codable {
    var transactions: [BudgetTransaction]
    var categories: [BudgetCategory]
    var loans: [BudgetLoan]
    var accounts: [FinanceAccount]
    var theme: String
    var uiScale: Double
    var textScale: Double
    var accessChosen: Bool
    var onboardingComplete: Bool
}

enum EntryKind: String, Codable, CaseIterable, Identifiable {
    case expense = "Expense"
    case income = "Income"
    case transfer = "Transfer"
    var id: String { rawValue }
}

struct BudgetTransaction: Identifiable, Codable {
    var id = UUID()
    var title: String
    var amount: Double
    var kind: EntryKind
    var category: String
    var date = Date()
}

struct BudgetCategory: Identifiable, Codable {
    var id = UUID()
    var name: String
    var budget: Double
    var spent: Double
    var symbol: String
    var kind: String

    static let samples = [
        BudgetCategory(name: "Housing", budget: 15000, spent: 8400, symbol: "house.fill", kind: "Expense"),
        BudgetCategory(name: "Groceries", budget: 7000, spent: 4200, symbol: "cart.fill", kind: "Expense"),
        BudgetCategory(name: "Transport", budget: 4000, spent: 2200, symbol: "bicycle", kind: "Expense"),
        BudgetCategory(name: "Utilities", budget: 3000, spent: 1700, symbol: "bolt.fill", kind: "Expense"),
        BudgetCategory(name: "Dining & Leisure", budget: 3500, spent: 2000, symbol: "fork.knife", kind: "Expense"),
        BudgetCategory(name: "Health", budget: 2000, spent: 600, symbol: "heart.fill", kind: "Expense"),
        BudgetCategory(name: "Savings", budget: 10000, spent: 6000, symbol: "sparkles", kind: "Saving")
    ]
}

struct BudgetLoan: Identifiable, Codable {
    var id = UUID()
    var name: String
    var emi: Double
    var remaining: Double
    var paid: Int
    var total: Int
    var active: Bool

    static let samples = [
        BudgetLoan(name: "Bike EMI", emi: 8000, remaining: 48000, paid: 6, total: 12, active: true),
        BudgetLoan(name: "Camera EMI", emi: 5000, remaining: 45000, paid: 9, total: 18, active: true),
        BudgetLoan(name: "Personal Loan", emi: 2000, remaining: 0, paid: 12, total: 12, active: false)
    ]
}

struct FinanceAccount: Identifiable, Codable {
    var id = UUID()
    var name: String
    var balance: Double
    var symbol: String

    static let samples = [
        FinanceAccount(name: "Accounts", balance: 45000, symbol: "building.columns.fill"),
        FinanceAccount(name: "Investments", balance: 30000, symbol: "chart.line.uptrend.xyaxis"),
        FinanceAccount(name: "Gold & Assets", balance: 15000, symbol: "crown.fill")
    ]
}

extension Double {
    var inr: String {
        formatted(.currency(code: "INR").locale(Locale(identifier: "en_IN")).precision(.fractionLength(0)))
    }
}

enum BudgetPalette {
    static let background = Color(red: 0.035, green: 0.018, blue: 0.075)
    static let panel = Color(red: 0.105, green: 0.055, blue: 0.17)
    static let purple = Color(red: 0.51, green: 0.24, blue: 1)
    static let lavender = Color(red: 0.84, green: 0.73, blue: 1)
    static let green = Color(red: 0.06, green: 0.78, blue: 0.47)
    static let muted = Color(red: 0.69, green: 0.64, blue: 0.78)
}

struct AppRootView: View {
    @EnvironmentObject private var store: BudgetStore
    var body: some View {
        Group {
            if !store.accessChosen {
                GoogleEntryView()
            } else if !store.onboardingComplete {
                OnboardingView()
            } else {
                MainTabsView()
            }
        }
        .tint(BudgetPalette.purple)
    }
}

struct GoogleEntryView: View {
    @EnvironmentObject private var store: BudgetStore
    @State private var showGoogleSetup = false

    var body: some View {
        ZStack {
            BudgetPalette.background.ignoresSafeArea()
            RadialGradient(colors: [BudgetPalette.purple.opacity(0.35), .clear], center: .top, startRadius: 10, endRadius: 430)
                .ignoresSafeArea()
            VStack(spacing: 18) {
                Spacer()
                Image(systemName: "b.circle.fill")
                    .font(.system(size: 76, weight: .bold))
                    .foregroundStyle(.white)
                    .padding(20)
                    .background(BudgetPalette.purple, in: RoundedRectangle(cornerRadius: 26))
                Text("BudgetOS").font(.system(size: 34, weight: .bold, design: .rounded)).foregroundStyle(.white)
                Text("PLAN · TRACK · GROW").font(.caption.bold()).tracking(2).foregroundStyle(BudgetPalette.lavender)
                Text("Your money, in sync.").font(.title3.bold()).foregroundStyle(.white).padding(.top, 12)
                Text("Sign in with Google to sync budgets, transactions and settings across devices.")
                    .font(.subheadline).foregroundStyle(BudgetPalette.muted).multilineTextAlignment(.center).frame(maxWidth: 300)
                Button { showGoogleSetup = true } label: {
                    Label("Continue with Google", systemImage: "g.circle.fill")
                        .font(.headline).foregroundStyle(.black)
                        .frame(maxWidth: .infinity, minHeight: 54)
                        .background(.white, in: RoundedRectangle(cornerRadius: 15))
                }
                .padding(.top, 10)
                Button { store.accessChosen = true } label: {
                    Text("Continue on this device").font(.headline).foregroundStyle(.white)
                        .frame(maxWidth: .infinity, minHeight: 52)
                        .background(BudgetPalette.panel, in: RoundedRectangle(cornerRadius: 15))
                        .overlay(RoundedRectangle(cornerRadius: 15).stroke(BudgetPalette.purple))
                }
                Text("Device-only mode keeps your data on this iPhone. Google cloud sync needs Firebase and OAuth setup.")
                    .font(.caption2).foregroundStyle(BudgetPalette.muted).multilineTextAlignment(.center)
                Spacer()
            }
            .padding(26)
            .frame(maxWidth: 440)
        }
        .alert("Google sign-in setup required", isPresented: $showGoogleSetup) {
            Button("OK", role: .cancel) { }
        } message: {
            Text("Add the Firebase iOS project file, Google OAuth client ID and URL scheme to enable secure Google authentication and cloud sync. You can continue locally for now.")
        }
    }
}

struct OnboardingView: View {
    @EnvironmentObject private var store: BudgetStore
    @State private var page = 0
    private let pages = [
        ("Welcome to BudgetOS", "A calmer way to plan, track and grow.", "sparkles"),
        ("Set your monthly income", "Start with a simple monthly overview.", "indianrupeesign.circle"),
        ("Choose your priorities", "Organize budgets, savings and payments.", "square.grid.2x2"),
        ("You’re all set", "Your financial workspace is ready.", "checkmark.seal.fill")
    ]

    var body: some View {
        ZStack {
            BudgetPalette.background.ignoresSafeArea()
            VStack(spacing: 22) {
                Spacer()
                Image(systemName: pages[page].2).font(.system(size: 54)).foregroundStyle(BudgetPalette.lavender)
                    .frame(width: 112, height: 112).background(BudgetPalette.panel, in: RoundedRectangle(cornerRadius: 28))
                Text(pages[page].0).font(.system(size: 27, weight: .bold, design: .rounded))
                    .foregroundStyle(.white).multilineTextAlignment(.center)
                Text(pages[page].1).font(.subheadline).foregroundStyle(BudgetPalette.muted)
                    .multilineTextAlignment(.center).frame(maxWidth: 290)
                HStack {
                    ForEach(0..<pages.count, id: \.self) { index in
                        Capsule().fill(index == page ? BudgetPalette.purple : BudgetPalette.muted.opacity(0.3))
                            .frame(width: index == page ? 25 : 7, height: 7)
                    }
                }
                Button {
                    if page < pages.count - 1 { page += 1 } else { store.onboardingComplete = true }
                } label: {
                    Text(page == pages.count - 1 ? "Get Started" : "Continue")
                        .font(.headline).foregroundStyle(.white).frame(maxWidth: 320, minHeight: 54)
                        .background(BudgetPalette.purple, in: RoundedRectangle(cornerRadius: 15))
                }
                Button("Skip") { store.onboardingComplete = true }.font(.caption).foregroundStyle(BudgetPalette.muted)
                Spacer()
            }
            .padding(24)
            .frame(maxWidth: 440)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}

struct MainTabsView: View {
    @State private var selectedTab = 0
    @State private var showAddEntry = false
    var body: some View {
        TabView(selection: $selectedTab) {
            HomeView(selectedTab: $selectedTab).tabItem { Label("Home", systemImage: "house.fill") }.tag(0)
            BudgetView().tabItem { Label("Budget", systemImage: "square.grid.2x2.fill") }.tag(1)
            Color.clear.tabItem { Label("Add", systemImage: "plus.circle.fill") }.tag(2)
            SpendingView().tabItem { Label("Spending", systemImage: "chart.pie.fill") }.tag(3)
            NetWorthView().tabItem { Label("Net Worth", systemImage: "diamond.fill") }.tag(4)
        }
        .sheet(isPresented: $showAddEntry) { AddEntryView() }
        .onChange(of: selectedTab) { _, value in
            if value == 2 { showAddEntry = true; selectedTab = 0 }
        }
        .toolbarBackground(BudgetPalette.background, for: .tabBar)
        .toolbarBackground(.visible, for: .tabBar)
    }
}

struct ScreenPage<Content: View>: View {
    let title: String
    @ViewBuilder var content: Content
    var body: some View {
        NavigationStack {
            ScrollView { VStack(alignment: .leading, spacing: 16) { content }.padding(18) }
                .background(BudgetPalette.background.ignoresSafeArea())
                .navigationTitle(title).navigationBarTitleDisplayMode(.large)
        }
    }
}

struct GlassCard<Content: View>: View {
    @ViewBuilder var content: Content
    var body: some View {
        VStack(alignment: .leading, spacing: 12) { content }
            .padding(16).frame(maxWidth: .infinity, alignment: .leading)
            .background(BudgetPalette.panel, in: RoundedRectangle(cornerRadius: 19))
            .overlay(RoundedRectangle(cornerRadius: 19).stroke(BudgetPalette.purple.opacity(0.35)))
    }
}

struct MetricTile: View {
    let title: String; let value: String; let symbol: String
    var body: some View {
        GlassCard {
            Label(title, systemImage: symbol).font(.caption).foregroundStyle(BudgetPalette.muted)
            Text(value).font(.title3.bold()).foregroundStyle(.white)
        }
    }
}

struct HomeView: View {
    @EnvironmentObject private var store: BudgetStore
    @Binding var selectedTab: Int
    var body: some View {
        ScreenPage(title: "BudgetOS") {
            Text("PLAN · TRACK · GROW").font(.caption2.bold()).tracking(2).foregroundStyle(BudgetPalette.lavender)
            Text("Good evening, Buddy 👋").font(.title2.bold()).foregroundStyle(.white)
            Text("Your financial snapshot").foregroundStyle(BudgetPalette.muted)
            GlassCard {
                HStack {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("MONTHLY INCOME").font(.caption.bold()).foregroundStyle(BudgetPalette.muted)
                        Text(store.income.inr).font(.largeTitle.bold()).foregroundStyle(.white)
                        Text("Spent \(store.spent.inr)").foregroundStyle(BudgetPalette.muted)
                        Text("Remaining \(store.remaining.inr)").font(.subheadline.bold()).foregroundStyle(BudgetPalette.green)
                    }
                    Spacer()
                    Text("\(Int(store.spent / max(store.income, 1) * 100))%").font(.title2.bold()).foregroundStyle(BudgetPalette.lavender)
                }
            }
            LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())]) {
                MetricTile(title: "Budget Usage", value: "37%", symbol: "chart.bar.fill")
                MetricTile(title: "Savings Progress", value: "60%", symbol: "leaf.fill")
                MetricTile(title: "EMIs & Loans", value: "\(store.loans.filter { $0.active }.count) Active", symbol: "calendar")
                MetricTile(title: "Upcoming Bills", value: "3 Bills", symbol: "bell.fill")
            }
            HStack {
                Text("Category Budgets").font(.headline).foregroundStyle(.white)
                Spacer()
                Button("See all") { selectedTab = 1 }
            }
            ForEach(store.categories.prefix(6)) { category in
                NavigationLink { CategoryDetailView(category: category) } label: { CategoryRow(category: category) }.buttonStyle(.plain)
            }
            GlassCard {
                NavigationLink("EMIs & Loans") { LoansView() }
                NavigationLink("JARVIS Assistant") { JarvisView() }
                NavigationLink("Settings") { SettingsView() }
            }
        }
    }
}

struct CategoryRow: View {
    let category: BudgetCategory
    var body: some View {
        GlassCard {
            HStack {
                Image(systemName: category.symbol).foregroundStyle(BudgetPalette.lavender)
                VStack(alignment: .leading) {
                    Text(category.name).foregroundStyle(.white)
                    ProgressView(value: min(category.spent / max(category.budget, 1), 1)).tint(BudgetPalette.purple)
                }
                Spacer()
                Text(category.budget.inr).font(.caption.bold()).foregroundStyle(.white)
            }
        }
    }
}

struct BudgetView: View {
    @EnvironmentObject private var store: BudgetStore
    @State private var showAdd = false
    @State private var filter = "All"
    var body: some View {
        ScreenPage(title: "Budget") {
            Picker("Type", selection: $filter) {
                ForEach(["All", "Expense", "Saving"], id: \.self) { Text($0) }
            }.pickerStyle(.segmented)
            ForEach(store.categories.filter { filter == "All" || $0.kind == filter }) { category in
                NavigationLink { CategoryDetailView(category: category) } label: { CategoryRow(category: category) }
                    .buttonStyle(.plain)
                    .contextMenu { Button("Delete", role: .destructive) { store.categories.removeAll { $0.id == category.id } } }
            }
            Button { showAdd = true } label: { Label("Add Category", systemImage: "plus").frame(maxWidth: .infinity, minHeight: 48) }
                .buttonStyle(.borderedProminent)
        }
        .sheet(isPresented: $showAdd) { AddCategoryView() }
    }
}

struct CategoryDetailView: View {
    let category: BudgetCategory
    var body: some View {
        ScreenPage(title: category.name) {
            GlassCard {
                Text("Budget").foregroundStyle(BudgetPalette.muted)
                Text(category.budget.inr).font(.largeTitle.bold()).foregroundStyle(.white)
                Text("Spent \(category.spent.inr)").foregroundStyle(BudgetPalette.green)
                ProgressView(value: min(category.spent / max(category.budget, 1), 1)).tint(BudgetPalette.purple)
            }
            Text("Transactions").foregroundStyle(.white)
            Text("New entries in this category appear here.").foregroundStyle(BudgetPalette.muted)
        }
    }
}

struct SpendingView: View {
    @EnvironmentObject private var store: BudgetStore
    var body: some View {
        ScreenPage(title: "Spending") {
            GlassCard {
                Text("Total Spending").foregroundStyle(BudgetPalette.muted)
                Text(store.spent.inr).font(.largeTitle.bold()).foregroundStyle(.white)
                ForEach(store.categories.filter { $0.spent > 0 }) { category in
                    VStack(alignment: .leading) {
                        HStack { Text(category.name).foregroundStyle(.white); Spacer(); Text(category.spent.inr).foregroundStyle(BudgetPalette.muted) }
                        ProgressView(value: min(category.spent / max(store.spent, 1), 1)).tint(BudgetPalette.purple)
                    }
                }
            }
        }
    }
}

struct NetWorthView: View {
    @EnvironmentObject private var store: BudgetStore
    var body: some View {
        ScreenPage(title: "Net Worth") {
            GlassCard {
                Text("TOTAL NET WORTH").font(.caption.bold()).foregroundStyle(BudgetPalette.muted)
                Text(store.netWorth.inr).font(.largeTitle.bold()).foregroundStyle(.white)
                Text("Assets minus active liabilities").foregroundStyle(BudgetPalette.green)
            }
            ForEach(store.accounts) { account in
                GlassCard {
                    Label(account.name, systemImage: account.symbol).foregroundStyle(BudgetPalette.muted)
                    Text(account.balance.inr).font(.title2.bold()).foregroundStyle(.white)
                }
            }
            NavigationLink("EMIs & Loans") { LoansView() }
        }
    }
}

struct LoansView: View {
    @EnvironmentObject private var store: BudgetStore
    @State private var showAdd = false
    var body: some View {
        ScreenPage(title: "EMIs & Loans") {
            GlassCard {
                Text("Monthly EMI").foregroundStyle(BudgetPalette.muted)
                Text(store.loans.filter { $0.active }.reduce(0) { $0 + $1.emi }.inr).font(.largeTitle.bold()).foregroundStyle(.white)
            }
            ForEach(store.loans) { loan in
                GlassCard {
                    HStack {
                        Text(loan.name).font(.headline).foregroundStyle(.white)
                        Spacer()
                        Text(loan.active ? "Active" : "Closed").foregroundStyle(loan.active ? BudgetPalette.green : BudgetPalette.muted)
                    }
                    Text("\(loan.emi.inr) / month").foregroundStyle(BudgetPalette.lavender)
                    ProgressView(value: Double(loan.paid) / Double(max(loan.total, 1))).tint(BudgetPalette.purple)
                    Text("Remaining \(loan.remaining.inr)").foregroundStyle(BudgetPalette.muted)
                    if loan.active {
                        Button("Mark EMI Paid") {
                            if let index = store.loans.firstIndex(where: { $0.id == loan.id }) {
                                store.loans[index].paid = min(store.loans[index].total, store.loans[index].paid + 1)
                                store.loans[index].remaining = max(0, store.loans[index].remaining - store.loans[index].emi)
                                if store.loans[index].paid == store.loans[index].total { store.loans[index].active = false }
                            }
                        }
                    }
                }
            }
            Button { showAdd = true } label: { Label("Add Loan", systemImage: "plus") }.buttonStyle(.borderedProminent)
        }
        .sheet(isPresented: $showAdd) { AddLoanView() }
    }
}

struct JarvisView: View {
    @State private var prompt = ""
    @State private var messages = ["Hello! I’m JARVIS. I can help review your budget and plan savings."]
    var body: some View {
        ScreenPage(title: "JARVIS") {
            GlassCard {
                Image(systemName: "sparkles").font(.system(size: 54)).foregroundStyle(BudgetPalette.lavender).frame(maxWidth: .infinity)
                Text("Your AI Financial Assistant").foregroundStyle(.white).frame(maxWidth: .infinity)
            }
            ForEach(["Plan next month's budget", "How can I save more?", "Analyze my spending", "Check EMI status", "Create a savings plan"], id: \.self) { promptText in
                Button(promptText) {
                    messages.append("You: " + promptText)
                    messages.append("JARVIS: Review your budget and confirm suggestions before saving.")
                }.buttonStyle(.bordered).tint(BudgetPalette.lavender)
            }
            ForEach(messages, id: \.self) { message in
                Text(message).foregroundStyle(.white).padding(10).frame(maxWidth: .infinity, alignment: .leading)
                    .background(BudgetPalette.panel, in: RoundedRectangle(cornerRadius: 12))
            }
            HStack {
                TextField("Ask JARVIS…", text: $prompt).textFieldStyle(.roundedBorder)
                Button("Send") {
                    guard !prompt.isEmpty else { return }
                    messages.append("You: " + prompt)
                    messages.append("JARVIS: Noted. Review your numbers before making changes.")
                    prompt = ""
                }
            }
        }
    }
}

struct AddEntryView: View {
    @EnvironmentObject private var store: BudgetStore
    @Environment(\.dismiss) private var dismiss
    @State private var title = ""
    @State private var amount = ""
    @State private var kind: EntryKind = .expense
    @State private var category = "Groceries"
    var body: some View {
        NavigationStack {
            Form {
                Picker("Type", selection: $kind) { ForEach(EntryKind.allCases) { Text($0.rawValue).tag($0) } }
                TextField("Description", text: $title)
                TextField("Amount", text: $amount).keyboardType(.decimalPad)
                Picker("Category", selection: $category) { ForEach(store.categories) { Text($0.name).tag($0.name) } }
            }
            .navigationTitle("Add Entry")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        if let value = Double(amount), value > 0 {
                            store.add(BudgetTransaction(title: title.isEmpty ? category : title, amount: value, kind: kind, category: category))
                            dismiss()
                        }
                    }
                }
            }
        }
    }
}

struct AddCategoryView: View {
    @EnvironmentObject private var store: BudgetStore
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var amount = ""
    var body: some View {
        NavigationStack {
            Form {
                TextField("Category name", text: $name)
                TextField("Monthly budget", text: $amount).keyboardType(.decimalPad)
            }
            .navigationTitle("New Category")
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        if let value = Double(amount), !name.isEmpty {
                            store.addCategory(name: name, budget: value)
                            dismiss()
                        }
                    }
                }
            }
        }
    }
}

struct AddLoanView: View {
    @EnvironmentObject private var store: BudgetStore
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var emi = ""
    @State private var balance = ""
    var body: some View {
        NavigationStack {
            Form {
                TextField("Loan name", text: $name)
                TextField("Monthly EMI", text: $emi).keyboardType(.decimalPad)
                TextField("Remaining balance", text: $balance).keyboardType(.decimalPad)
            }
            .navigationTitle("Add Loan")
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        if let monthly = Double(emi), let remaining = Double(balance), !name.isEmpty {
                            store.addLoan(name: name, emi: monthly, remaining: remaining)
                            dismiss()
                        }
                    }
                }
            }
        }
    }
}

struct SettingsView: View {
    @EnvironmentObject private var store: BudgetStore
    var body: some View {
        ScreenPage(title: "Settings") {
            GlassCard {
                Text("Appearance").font(.headline).foregroundStyle(.white)
                Picker("Theme", selection: $store.theme) {
                    Text("Dark").tag("Dark"); Text("Light").tag("Light"); Text("Glass").tag("Glass")
                }.pickerStyle(.segmented)
            }
            GlassCard {
                Text("Display Scaling").foregroundStyle(.white)
                Text("UI Size · \(Int(store.uiScale * 100))%").foregroundStyle(BudgetPalette.muted)
                Slider(value: $store.uiScale, in: 0.85...1.15)
                Text("Text Size · \(Int(store.textScale * 100))%").foregroundStyle(BudgetPalette.muted)
                Slider(value: $store.textScale, in: 0.85...1.25)
            }
            NavigationLink("Manage EMIs & Loans") { LoansView() }
            NavigationLink("JARVIS Assistant") { JarvisView() }
            Button("Restart onboarding") { store.onboardingComplete = false }
            Button("Sign out / Reset access") { store.accessChosen = false; store.onboardingComplete = false }.foregroundStyle(.red)
        }
    }
}
