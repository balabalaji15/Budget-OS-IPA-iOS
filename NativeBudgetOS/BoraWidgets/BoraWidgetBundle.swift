import SwiftUI
import WidgetKit

// MARK: - Widget Timeline Entry & Provider

struct BoraWidgetEntry: TimelineEntry {
    let date: Date
    let snapshot: BoraWidgetSnapshot
    let isSynced: Bool
}

struct BoraWidgetProvider: TimelineProvider {
    func placeholder(in context: Context) -> BoraWidgetEntry {
        BoraWidgetEntry(date: Date(), snapshot: .placeholder, isSynced: true)
    }

    func getSnapshot(in context: Context, completion: @escaping (BoraWidgetEntry) -> Void) {
        let loaded = BoraWidgetSnapshotStore.load()
        completion(BoraWidgetEntry(
            date: Date(),
            snapshot: loaded ?? .placeholder,
            isSynced: loaded != nil
        ))
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<BoraWidgetEntry>) -> Void) {
        let loaded = BoraWidgetSnapshotStore.load()
        let entry = BoraWidgetEntry(
            date: Date(),
            snapshot: loaded ?? .placeholder,
            isSynced: loaded != nil
        )
        let nextRefresh = Calendar.current.date(byAdding: .minute, value: 30, to: Date()) ?? Date().addingTimeInterval(1800)
        completion(Timeline(entries: [entry], policy: .after(nextRefresh)))
    }
}

// MARK: - Widget Styling Helpers

private enum BoraWidgetPalette {
    static let background = LinearGradient(
        colors: [
            Color(red: 0.08, green: 0.06, blue: 0.14),
            Color(red: 0.04, green: 0.04, blue: 0.08)
        ],
        startPoint: .topLeading,
        endPoint: .bottomTrailing
    )
    static let purple = Color(red: 0.51, green: 0.24, blue: 1.0)
    static let lavender = Color(red: 0.84, green: 0.73, blue: 1.0)
    static let green = Color(red: 0.06, green: 0.78, blue: 0.47)
    static let pink = Color(red: 0.94, green: 0.33, blue: 0.78)
    static let cyan = Color(red: 0.15, green: 0.78, blue: 0.96)
    static let track = Color.white.opacity(0.12)
}

private let boraWidgetCurrencyFormatter: NumberFormatter = {
    let formatter = NumberFormatter()
    formatter.numberStyle = .currency
    formatter.currencyCode = "INR"
    formatter.locale = Locale(identifier: "en_IN")
    formatter.maximumFractionDigits = 0
    return formatter
}()

private func widgetMoney(_ value: Double) -> String {
    guard value.isFinite else { return "₹0" }
    return boraWidgetCurrencyFormatter.string(from: NSNumber(value: value)) ?? "₹0"
}

// MARK: - 1. Monthly Balance & Cashflow Widget

struct BoraBalanceWidget: Widget {
    let kind = "BoraBalanceWidget"

    var body: some WidgetConfiguration {
        StaticConfiguration(kind: kind, provider: BoraWidgetProvider()) { entry in
            BoraBalanceWidgetView(entry: entry)
                .containerBackground(for: .widget) {
                    BoraWidgetPalette.background
                }
        }
        .configurationDisplayName("BORA Monthly Balance")
        .description("View your remaining monthly balance, income, expenses, and savings right on your Home Screen.")
        .supportedFamilies([.systemSmall, .systemMedium, .systemLarge])
    }
}

private struct BoraBalanceWidgetView: View {
    @Environment(\.widgetFamily) private var family
    let entry: BoraWidgetEntry

    private var spendRatio: Double {
        let base = max(entry.snapshot.totalBudget, entry.snapshot.monthlyIncome)
        guard base > 0 else { return 0 }
        return min(max(entry.snapshot.expenses / base, 0), 1)
    }

    var body: some View {
        switch family {
        case .systemSmall:
            smallBody
        case .systemLarge:
            largeBody
        default:
            mediumBody
        }
    }

    private var smallBody: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("BORA")
                    .font(.system(size: 10, weight: .heavy, design: .rounded))
                    .tracking(1.1)
                    .foregroundStyle(BoraWidgetPalette.lavender)
                Spacer()
                Circle()
                    .fill(BoraWidgetPalette.purple)
                    .frame(width: 7, height: 7)
            }

            Spacer(minLength: 0)

            Text(entry.snapshot.monthTitle)
                .font(.system(size: 10, weight: .medium))
                .foregroundStyle(.white.opacity(0.68))
                .lineLimit(1)

            Text(widgetMoney(entry.snapshot.remainingBalance))
                .font(.system(size: 22, weight: .bold, design: .rounded))
                .foregroundStyle(entry.snapshot.remainingBalance < 0 ? BoraWidgetPalette.pink : .white)
                .lineLimit(1)
                .minimumScaleFactor(0.65)

            VStack(alignment: .leading, spacing: 4) {
                GeometryReader { proxy in
                    ZStack(alignment: .leading) {
                        Capsule().fill(BoraWidgetPalette.track)
                        Capsule()
                            .fill(LinearGradient(colors: [BoraWidgetPalette.cyan, BoraWidgetPalette.purple, BoraWidgetPalette.pink], startPoint: .leading, endPoint: .trailing))
                            .frame(width: proxy.size.width * spendRatio)
                    }
                }
                .frame(height: 5)

                Text("Spent \(widgetMoney(entry.snapshot.expenses))")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.72))
                    .lineLimit(1)
            }
        }
        .padding(2)
    }

    private var mediumBody: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("BORA · \(entry.snapshot.monthTitle.uppercased())")
                        .font(.system(size: 10, weight: .bold, design: .rounded))
                        .tracking(0.8)
                        .foregroundStyle(BoraWidgetPalette.lavender)
                    Text(widgetMoney(entry.snapshot.remainingBalance))
                        .font(.system(size: 26, weight: .bold, design: .rounded))
                        .foregroundStyle(entry.snapshot.remainingBalance < 0 ? BoraWidgetPalette.pink : .white)
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                    Text(entry.isSynced ? "Remaining balance" : "Open BORA once to sync live data")
                        .font(.system(size: 10))
                        .foregroundStyle(.white.opacity(0.62))
                }
                Spacer()
                VStack(alignment: .trailing, spacing: 2) {
                    Text("Net Worth")
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.55))
                    Text(widgetMoney(entry.snapshot.netWorth))
                        .font(.system(size: 13, weight: .bold, design: .rounded))
                        .foregroundStyle(BoraWidgetPalette.cyan)
                }
            }

            HStack(spacing: 8) {
                metricPill(title: "Income", value: widgetMoney(entry.snapshot.monthlyIncome), tint: BoraWidgetPalette.green)
                metricPill(title: "Expense", value: widgetMoney(entry.snapshot.expenses), tint: BoraWidgetPalette.pink)
                metricPill(title: "Savings", value: widgetMoney(entry.snapshot.savings), tint: BoraWidgetPalette.lavender)
            }
        }
        .padding(2)
    }

    private var largeBody: some View {
        VStack(alignment: .leading, spacing: 12) {
            mediumBody

            Divider().overlay(Color.white.opacity(0.12))

            Text("Top Spending Categories")
                .font(.system(size: 11, weight: .bold))
                .foregroundStyle(.white.opacity(0.85))

            if entry.snapshot.topCategories.isEmpty {
                Text("Add expenses inside BORA to track your top categories here.")
                    .font(.system(size: 11))
                    .foregroundStyle(.white.opacity(0.6))
            } else {
                VStack(spacing: 9) {
                    ForEach(entry.snapshot.topCategories.prefix(3)) { cat in
                        VStack(alignment: .leading, spacing: 4) {
                            HStack {
                                Text("\(cat.icon) \(cat.name)")
                                    .font(.system(size: 12, weight: .semibold))
                                    .foregroundStyle(.white)
                                    .lineLimit(1)
                                Spacer()
                                Text(cat.budget > 0 ? "\(widgetMoney(cat.spent)) / \(widgetMoney(cat.budget))" : widgetMoney(cat.spent))
                                    .font(.system(size: 11, weight: .semibold, design: .rounded))
                                    .foregroundStyle(cat.budget > 0 && cat.spent > cat.budget ? BoraWidgetPalette.pink : BoraWidgetPalette.lavender)
                            }
                            GeometryReader { proxy in
                                ZStack(alignment: .leading) {
                                    Capsule().fill(BoraWidgetPalette.track)
                                    Capsule()
                                        .fill(LinearGradient(colors: [BoraWidgetPalette.purple, BoraWidgetPalette.pink], startPoint: .leading, endPoint: .trailing))
                                        .frame(width: proxy.size.width * cat.ratio)
                                }
                            }
                            .frame(height: 6)
                        }
                    }
                }
            }

            Spacer(minLength: 0)
        }
        .padding(2)
    }

    private func metricPill(title: String, value: String, tint: Color) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .font(.system(size: 9, weight: .semibold))
                .foregroundStyle(tint)
            Text(value)
                .font(.system(size: 12, weight: .bold, design: .rounded))
                .foregroundStyle(.white)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 9)
        .padding(.vertical, 7)
        .background(Color.white.opacity(0.07), in: RoundedRectangle(cornerRadius: 11, style: .continuous))
    }
}

// MARK: - 2. Budget Health Progress Widget

struct BoraBudgetProgressWidget: Widget {
    let kind = "BoraBudgetProgressWidget"

    var body: some WidgetConfiguration {
        StaticConfiguration(kind: kind, provider: BoraWidgetProvider()) { entry in
            BoraBudgetProgressWidgetView(entry: entry)
                .containerBackground(for: .widget) {
                    BoraWidgetPalette.background
                }
        }
        .configurationDisplayName("BORA Budget Tracker")
        .description("Track your monthly budget categories and remaining headroom at a glance.")
        .supportedFamilies([.systemSmall, .systemMedium])
    }
}

private struct BoraBudgetProgressWidgetView: View {
    @Environment(\.widgetFamily) private var family
    let entry: BoraWidgetEntry

    private var budgetUsedRatio: Double {
        guard entry.snapshot.totalBudget > 0 else { return 0 }
        return min(max(entry.snapshot.expenses / entry.snapshot.totalBudget, 0), 1)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("BUDGET HEALTH")
                    .font(.system(size: 10, weight: .heavy, design: .rounded))
                    .tracking(0.8)
                    .foregroundStyle(BoraWidgetPalette.lavender)
                Spacer()
                Text(entry.snapshot.totalBudget > 0 ? "\(Int(budgetUsedRatio * 100))%" : "—")
                    .font(.system(size: 11, weight: .bold, design: .rounded))
                    .foregroundStyle(budgetUsedRatio >= 0.9 ? BoraWidgetPalette.pink : BoraWidgetPalette.green)
            }

            if family == .systemSmall {
                Spacer(minLength: 0)
                Text(widgetMoney(max(0, entry.snapshot.totalBudget - entry.snapshot.expenses)))
                    .font(.system(size: 21, weight: .bold, design: .rounded))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                    .minimumScaleFactor(0.65)
                Text("Budget left of \(widgetMoney(entry.snapshot.totalBudget))")
                    .font(.system(size: 10))
                    .foregroundStyle(.white.opacity(0.65))
                    .lineLimit(2)
                GeometryReader { proxy in
                    ZStack(alignment: .leading) {
                        Capsule().fill(BoraWidgetPalette.track)
                        Capsule()
                            .fill(LinearGradient(colors: [BoraWidgetPalette.green, BoraWidgetPalette.purple, BoraWidgetPalette.pink], startPoint: .leading, endPoint: .trailing))
                            .frame(width: proxy.size.width * budgetUsedRatio)
                    }
                }
                .frame(height: 6)
            } else {
                ForEach(entry.snapshot.topCategories.prefix(3)) { cat in
                    HStack(spacing: 8) {
                        Text(cat.icon)
                            .font(.system(size: 13))
                        Text(cat.name)
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(.white)
                            .lineLimit(1)
                            .frame(width: 82, alignment: .leading)
                        GeometryReader { proxy in
                            ZStack(alignment: .leading) {
                                Capsule().fill(BoraWidgetPalette.track)
                                Capsule()
                                    .fill(LinearGradient(colors: [BoraWidgetPalette.purple, BoraWidgetPalette.pink], startPoint: .leading, endPoint: .trailing))
                                    .frame(width: proxy.size.width * cat.ratio)
                            }
                        }
                        .frame(height: 6)
                        Text(widgetMoney(cat.spent))
                            .font(.system(size: 11, weight: .bold, design: .rounded))
                            .foregroundStyle(.white.opacity(0.9))
                            .lineLimit(1)
                    }
                }
                Spacer(minLength: 0)
            }
        }
        .padding(2)
    }
}

// MARK: - Widget Bundle Entry Point

@main
struct BoraWidgetBundle: WidgetBundle {
    var body: some Widget {
        BoraBalanceWidget()
        BoraBudgetProgressWidget()
    }
}
