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
            Color(red: 0.09, green: 0.09, blue: 0.12),
            Color(red: 0.04, green: 0.04, blue: 0.06)
        ],
        startPoint: .topLeading,
        endPoint: .bottomTrailing
    )
    @ViewBuilder
    static var smokyGlassBackground: some View {
        ZStack {
            LinearGradient(
                colors: [
                    Color(red: 0.11, green: 0.11, blue: 0.14),
                    Color(red: 0.05, green: 0.05, blue: 0.07)
                ],
                startPoint: .top,
                endPoint: .bottom
            )
            RadialGradient(
                colors: [
                    Color(red: 1.0, green: 0.56, blue: 0.16).opacity(0.42),
                    Color(red: 0.92, green: 0.36, blue: 0.08).opacity(0.16),
                    Color.clear
                ],
                center: .bottom,
                startRadius: 4,
                endRadius: 120
            )
            RoundedRectangle(cornerRadius: 22, style: .continuous)
                .stroke(
                    LinearGradient(
                        colors: [Color.white.opacity(0.32), Color.white.opacity(0.06), Color(red: 1.0, green: 0.62, blue: 0.22).opacity(0.28)],
                        startPoint: .top,
                        endPoint: .bottom
                    ),
                    lineWidth: 1
                )
                .padding(0.5)
        }
    }

    @ViewBuilder
    static var neonBorderBackground: some View {
        ZStack {
            LinearGradient(
                colors: [
                    Color(red: 0.07, green: 0.07, blue: 0.10),
                    Color(red: 0.03, green: 0.03, blue: 0.05)
                ],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
            RoundedRectangle(cornerRadius: 22, style: .continuous)
                .stroke(
                    LinearGradient(
                        colors: [Self.cyan.opacity(0.75), Self.purple.opacity(0.65), Self.emberOrange.opacity(0.85)],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    ),
                    lineWidth: 1.25
                )
                .padding(0.75)
        }
    }
    static let purple = Color(red: 0.51, green: 0.24, blue: 1.0)
    static let lavender = Color(red: 0.84, green: 0.73, blue: 1.0)
    static let green = Color(red: 0.06, green: 0.78, blue: 0.47)
    static let pink = Color(red: 0.94, green: 0.33, blue: 0.78)
    static let cyan = Color(red: 0.15, green: 0.78, blue: 0.96)
    static let amber = Color(red: 1.0, green: 0.68, blue: 0.22)
    static let gold = Color(red: 0.96, green: 0.82, blue: 0.26)
    static let emberOrange = Color(red: 1.0, green: 0.37, blue: 0.23)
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
                    BoraWidgetPalette.smokyGlassBackground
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
        VStack(alignment: .leading, spacing: 5) {
            HStack {
                Text("BORA")
                    .font(.system(size: 10, weight: .heavy, design: .rounded))
                    .tracking(1.1)
                    .foregroundStyle(BoraWidgetPalette.amber)
                Spacer()
                Text(entry.snapshot.monthTitle.prefix(3).uppercased())
                    .font(.system(size: 9, weight: .bold, design: .rounded))
                    .foregroundStyle(.white.opacity(0.65))
            }

            BoraWidgetTickArc(progress: spendRatio)
                .frame(height: 36)

            Spacer(minLength: 0)

            Text(widgetMoney(entry.snapshot.remainingBalance))
                .font(.system(size: 25, weight: .bold, design: .rounded))
                .foregroundStyle(entry.snapshot.remainingBalance < 0 ? BoraWidgetPalette.emberOrange : .white)
                .lineLimit(1)
                .minimumScaleFactor(0.60)
                .shadow(color: BoraWidgetPalette.amber.opacity(0.35), radius: 6, y: 2)

            Text("Left · Spent \(widgetMoney(entry.snapshot.expenses))")
                .font(.system(size: 9.5, weight: .semibold))
                .foregroundStyle(.white.opacity(0.74))
                .lineLimit(1)
        }
        .padding(2)
    }

    private var mediumBody: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(alignment: .center, spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("BORA · \(entry.snapshot.monthTitle.uppercased())")
                        .font(.system(size: 10, weight: .bold, design: .rounded))
                        .tracking(0.8)
                        .foregroundStyle(BoraWidgetPalette.amber)
                    Text(widgetMoney(entry.snapshot.remainingBalance))
                        .font(.system(size: 28, weight: .bold, design: .rounded))
                        .foregroundStyle(entry.snapshot.remainingBalance < 0 ? BoraWidgetPalette.emberOrange : .white)
                        .lineLimit(1)
                        .minimumScaleFactor(0.65)
                        .shadow(color: BoraWidgetPalette.amber.opacity(0.3), radius: 8, y: 2)
                    Text(entry.isSynced ? "Remaining balance" : "Open BORA once to sync live data")
                        .font(.system(size: 9.5))
                        .foregroundStyle(.white.opacity(0.62))
                }
                Spacer()
                VStack(alignment: .trailing, spacing: 4) {
                    BoraWidgetTickArc(progress: spendRatio)
                        .frame(width: 72, height: 34)
                    Text("NW \(widgetMoney(entry.snapshot.netWorth))")
                        .font(.system(size: 10.5, weight: .bold, design: .rounded))
                        .foregroundStyle(BoraWidgetPalette.cyan)
                        .lineLimit(1)
                }
            }

            HStack(spacing: 8) {
                metricPill(title: "Income", value: widgetMoney(entry.snapshot.monthlyIncome), tint: BoraWidgetPalette.green)
                metricPill(title: "Expense", value: widgetMoney(entry.snapshot.expenses), tint: BoraWidgetPalette.emberOrange)
                metricPill(title: "Savings", value: widgetMoney(entry.snapshot.savings), tint: BoraWidgetPalette.amber)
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
                    BoraWidgetPalette.neonBorderBackground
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
                    .font(.system(size: 9.5, weight: .heavy, design: .rounded))
                    .tracking(0.8)
                    .foregroundStyle(BoraWidgetPalette.cyan)
                Spacer()
                Text(entry.snapshot.totalBudget > 0 ? "\(Int(budgetUsedRatio * 100))% USED" : "NO LIMIT")
                    .font(.system(size: 9.5, weight: .bold, design: .rounded))
                    .foregroundStyle(budgetUsedRatio >= 0.85 ? BoraWidgetPalette.emberOrange : BoraWidgetPalette.amber)
            }

            if family == .systemSmall {
                HStack(spacing: 10) {
                    ZStack {
                        Circle().stroke(BoraWidgetPalette.track, lineWidth: 7)
                        Circle()
                            .trim(from: 0, to: budgetUsedRatio)
                            .stroke(
                                AngularGradient(
                                    colors: [BoraWidgetPalette.gold, BoraWidgetPalette.amber, BoraWidgetPalette.emberOrange, BoraWidgetPalette.gold],
                                    center: .center
                                ),
                                style: StrokeStyle(lineWidth: 7, lineCap: .round)
                            )
                            .rotationEffect(.degrees(-90))
                        Text("\(Int(budgetUsedRatio * 100))%")
                            .font(.system(size: 13, weight: .heavy, design: .rounded))
                            .foregroundStyle(.white)
                    }
                    .frame(width: 56, height: 56)

                    VStack(alignment: .leading, spacing: 2) {
                        Text(widgetMoney(max(0, entry.snapshot.totalBudget - entry.snapshot.expenses)))
                            .font(.system(size: 16, weight: .bold, design: .rounded))
                            .foregroundStyle(.white)
                            .lineLimit(1)
                            .minimumScaleFactor(0.6)
                        Text("left of \(widgetMoney(entry.snapshot.totalBudget))")
                            .font(.system(size: 9))
                            .foregroundStyle(.white.opacity(0.65))
                            .lineLimit(2)
                    }
                }
                Spacer(minLength: 0)
                GeometryReader { proxy in
                    let fillWidth = max(CGFloat(8), proxy.size.width * CGFloat(budgetUsedRatio))
                    let thumbX = max(CGFloat(4), min(proxy.size.width - CGFloat(4), fillWidth - CGFloat(1.5)))
                    ZStack(alignment: .leading) {
                        Capsule().fill(BoraWidgetPalette.track)
                        Capsule()
                            .fill(LinearGradient(colors: [BoraWidgetPalette.amber, BoraWidgetPalette.emberOrange], startPoint: .leading, endPoint: .trailing))
                            .frame(width: fillWidth)
                        RoundedRectangle(cornerRadius: 2)
                            .fill(Color.white)
                            .frame(width: 3, height: 9)
                            .offset(x: thumbX)
                    }
                }
                .frame(height: 6)
            } else {
                HStack(spacing: 12) {
                    ZStack {
                        Circle().stroke(BoraWidgetPalette.track, lineWidth: 8)
                        Circle()
                            .trim(from: 0, to: budgetUsedRatio)
                            .stroke(
                                AngularGradient(
                                    colors: [BoraWidgetPalette.gold, BoraWidgetPalette.amber, BoraWidgetPalette.emberOrange, BoraWidgetPalette.gold],
                                    center: .center
                                ),
                                style: StrokeStyle(lineWidth: 8, lineCap: .round)
                            )
                            .rotationEffect(.degrees(-90))
                        VStack(spacing: 0) {
                            Text("\(Int(budgetUsedRatio * 100))%")
                                .font(.system(size: 14, weight: .heavy, design: .rounded))
                                .foregroundStyle(.white)
                            Text("USED")
                                .font(.system(size: 7, weight: .bold))
                                .foregroundStyle(.white.opacity(0.55))
                        }
                    }
                    .frame(width: 62, height: 62)

                    VStack(spacing: 5) {
                        ForEach(entry.snapshot.topCategories.prefix(2)) { cat in
                            HStack(spacing: 6) {
                                Text("\(cat.icon) \(cat.name)")
                                    .font(.system(size: 10.5, weight: .semibold))
                                    .foregroundStyle(.white)
                                    .lineLimit(1)
                                    .frame(width: 78, alignment: .leading)
                                GeometryReader { proxy in
                                    ZStack(alignment: .leading) {
                                        Capsule().fill(BoraWidgetPalette.track)
                                        Capsule()
                                            .fill(LinearGradient(colors: [BoraWidgetPalette.amber, BoraWidgetPalette.emberOrange], startPoint: .leading, endPoint: .trailing))
                                            .frame(width: max(CGFloat(4), proxy.size.width * CGFloat(cat.ratio)))
                                    }
                                }
                                .frame(height: 5)
                                Text(widgetMoney(cat.spent))
                                    .font(.system(size: 10, weight: .bold, design: .rounded))
                                    .foregroundStyle(.white.opacity(0.9))
                                    .lineLimit(1)
                            }
                        }
                    }
                }

                HStack(spacing: 0) {
                    widgetFooterCol("LEFT", widgetMoney(max(0, entry.snapshot.totalBudget - entry.snapshot.expenses)), BoraWidgetPalette.green)
                    Divider().frame(height: 18).overlay(Color.white.opacity(0.14))
                    widgetFooterCol("SPENT", widgetMoney(entry.snapshot.expenses), BoraWidgetPalette.emberOrange)
                    Divider().frame(height: 18).overlay(Color.white.opacity(0.14))
                    widgetFooterCol("BUDGET", widgetMoney(entry.snapshot.totalBudget), BoraWidgetPalette.amber)
                }
                .padding(.vertical, 5)
                .background(Color.black.opacity(0.35), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            }
        }
        .padding(2)
    }

    private func widgetFooterCol(_ title: String, _ value: String, _ tint: Color) -> some View {
        VStack(spacing: 1) {
            Text(title)
                .font(.system(size: 7.5, weight: .bold))
                .foregroundStyle(.white.opacity(0.55))
            Text(value)
                .font(.system(size: 10, weight: .bold, design: .rounded))
                .foregroundStyle(tint)
                .lineLimit(1)
                .minimumScaleFactor(0.65)
        }
        .frame(maxWidth: .infinity)
    }
}

private struct BoraWidgetTickArc: View {
    let progress: Double

    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width
            let h = geo.size.height
            let center = CGPoint(x: w / 2, y: h * 0.92)
            let radius = min(w * 0.42, h * 0.85)
            let tickCount = 19
            let clamped = min(max(progress, 0), 1)
            let activeTicks = Int((Double(tickCount) * clamped).rounded())

            ZStack {
                ForEach(0..<tickCount, id: \.self) { idx in
                    let frac = Double(idx) / Double(tickCount - 1)
                    let angle = Double.pi + frac * Double.pi
                    let innerR = radius * 0.72
                    let outerR = radius
                    Path { p in
                        p.move(to: CGPoint(x: center.x + CGFloat(cos(angle)) * innerR, y: center.y + CGFloat(sin(angle)) * innerR))
                        p.addLine(to: CGPoint(x: center.x + CGFloat(cos(angle)) * outerR, y: center.y + CGFloat(sin(angle)) * outerR))
                    }
                    .stroke(
                        idx <= activeTicks ? BoraWidgetPalette.amber : Color.white.opacity(0.20),
                        style: StrokeStyle(lineWidth: idx == activeTicks ? 2.4 : 1.5, lineCap: .round)
                    )
                }

                let needleAngle = Double.pi + clamped * Double.pi
                Path { p in
                    p.move(to: center)
                    p.addLine(to: CGPoint(x: center.x + CGFloat(cos(needleAngle)) * (radius * 0.86), y: center.y + CGFloat(sin(needleAngle)) * (radius * 0.86)))
                }
                .stroke(Color.white, style: StrokeStyle(lineWidth: 2, lineCap: .round))
                Circle()
                    .fill(BoraWidgetPalette.amber)
                    .frame(width: 5, height: 5)
                    .position(center)
            }
        }
    }
}

// MARK: - 3. EMI Tracker & Countdown Widget

struct BoraEMITrackerWidget: Widget {
    let kind = "BoraEMITrackerWidget"

    var body: some WidgetConfiguration {
        StaticConfiguration(kind: kind, provider: BoraWidgetProvider()) { entry in
            BoraEMITrackerWidgetView(entry: entry)
                .containerBackground(for: .widget) {
                    BoraWidgetPalette.smokyGlassBackground
                }
        }
        .configurationDisplayName("BORA EMI Tracker")
        .description("Track upcoming loan EMIs with live due-date countdown and payment reminders.")
        .supportedFamilies([.systemSmall, .systemMedium])
    }
}

private struct BoraEMITrackerWidgetView: View {
    @Environment(\.widgetFamily) private var family
    let entry: BoraWidgetEntry

    private var items: [BoraWidgetEMIItem] {
        (entry.snapshot.upcomingEMIs ?? []).sorted { daysUntil(dueDay: $0.dueDay) < daysUntil(dueDay: $1.dueDay) }
    }

    private var primaryEMI: BoraWidgetEMIItem? { items.first }

    private var totalMonthlyEMI: Double {
        entry.snapshot.totalMonthlyEMI ?? items.reduce(0.0) { $0 + $1.emi }
    }

    private func daysUntil(dueDay: Int) -> Int {
        let cal = Calendar.current
        let today = cal.startOfDay(for: Date())
        let comps = cal.dateComponents([.year, .month], from: today)
        guard let monthStart = cal.date(from: comps),
              let dayRange = cal.range(of: .day, in: .month, for: monthStart) else { return 0 }
        let clampedDay = min(max(dueDay, 1), dayRange.count)
        var target = cal.date(bySetting: .day, value: clampedDay, of: monthStart) ?? today
        if target < today, let nextMonth = cal.date(byAdding: .month, value: 1, to: monthStart),
           let nextRange = cal.range(of: .day, in: .month, for: nextMonth) {
            let nextClamped = min(max(dueDay, 1), nextRange.count)
            target = cal.date(bySetting: .day, value: nextClamped, of: nextMonth) ?? target
        }
        return max(0, cal.dateComponents([.day], from: today, to: target).day ?? 0)
    }

    private func countdownBadge(days: Int) -> (text: String, tint: Color) {
        switch days {
        case 0: return ("DUE TODAY", BoraWidgetPalette.emberOrange)
        case 1: return ("TOMORROW", BoraWidgetPalette.amber)
        case 2...5: return ("IN \(days) DAYS", BoraWidgetPalette.amber)
        default: return ("IN \(days)D", BoraWidgetPalette.cyan)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("EMI TRACKER")
                    .font(.system(size: 9.5, weight: .heavy, design: .rounded))
                    .tracking(0.8)
                    .foregroundStyle(BoraWidgetPalette.amber)
                Spacer()
                if let primary = primaryEMI {
                    let badge = countdownBadge(days: daysUntil(dueDay: primary.dueDay))
                    Text(badge.text)
                        .font(.system(size: 8.5, weight: .heavy, design: .rounded))
                        .foregroundStyle(badge.tint)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2.5)
                        .background(badge.tint.opacity(0.18), in: Capsule())
                }
            }

            if let primary = primaryEMI {
                let ratio = primary.totalMonths > 0 ? min(1.0, max(0.0, Double(primary.paidMonths) / Double(primary.totalMonths))) : 0.0
                if family == .systemSmall {
                    Spacer(minLength: 0)
                    Text(primary.name)
                        .font(.system(size: 12, weight: .bold))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                    Text(widgetMoney(primary.emi))
                        .font(.system(size: 22, weight: .heavy, design: .rounded))
                        .foregroundStyle(BoraWidgetPalette.amber)
                        .lineLimit(1)
                        .minimumScaleFactor(0.65)
                    Text("Due day \(primary.dueDay) · \(primary.paidMonths)/\(primary.totalMonths) paid")
                        .font(.system(size: 9, weight: .medium))
                        .foregroundStyle(.white.opacity(0.72))
                        .lineLimit(1)
                    GeometryReader { proxy in
                        ZStack(alignment: .leading) {
                            Capsule().fill(BoraWidgetPalette.track)
                            Capsule()
                                .fill(LinearGradient(colors: [BoraWidgetPalette.amber, BoraWidgetPalette.emberOrange], startPoint: .leading, endPoint: .trailing))
                                .frame(width: max(CGFloat(6), proxy.size.width * CGFloat(ratio)))
                        }
                    }
                    .frame(height: 5)
                } else {
                    HStack(spacing: 10) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(primary.name)
                                .font(.system(size: 13, weight: .bold))
                                .foregroundStyle(.white)
                                .lineLimit(1)
                            Text(widgetMoney(primary.emi))
                                .font(.system(size: 24, weight: .heavy, design: .rounded))
                                .foregroundStyle(.white)
                                .lineLimit(1)
                                .minimumScaleFactor(0.65)
                            Text("Reminder: Keep \(widgetMoney(primary.emi)) ready by day \(primary.dueDay)")
                                .font(.system(size: 9.5, weight: .medium))
                                .foregroundStyle(BoraWidgetPalette.amber)
                                .lineLimit(1)
                        }
                        Spacer(minLength: 4)
                        VStack(alignment: .trailing, spacing: 2) {
                            Text("\(daysUntil(dueDay: primary.dueDay))")
                                .font(.system(size: 24, weight: .heavy, design: .rounded))
                                .foregroundStyle(BoraWidgetPalette.emberOrange)
                            Text("DAYS LEFT")
                                .font(.system(size: 7.5, weight: .bold))
                                .foregroundStyle(.white.opacity(0.65))
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(Color.black.opacity(0.32), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    }

                    Spacer(minLength: 0)

                    HStack(spacing: 0) {
                        emiFooterCol("MONTHLY EMI", widgetMoney(totalMonthlyEMI), BoraWidgetPalette.amber)
                        Divider().frame(height: 18).overlay(Color.white.opacity(0.14))
                        emiFooterCol("PROGRESS", "\(primary.paidMonths)/\(primary.totalMonths)", BoraWidgetPalette.green)
                        Divider().frame(height: 18).overlay(Color.white.opacity(0.14))
                        emiFooterCol("ACTIVE LOANS", "\(items.count)", BoraWidgetPalette.cyan)
                    }
                    .padding(.vertical, 5)
                    .background(Color.black.opacity(0.35), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                }
            } else {
                Spacer(minLength: 0)
                Text("No active EMIs")
                    .font(.system(size: 14, weight: .bold, design: .rounded))
                    .foregroundStyle(.white)
                Text("Add a loan in Net Worth to track EMI countdowns.")
                    .font(.system(size: 10))
                    .foregroundStyle(.white.opacity(0.65))
                    .lineLimit(2)
                Spacer(minLength: 0)
            }
        }
        .padding(2)
    }

    private func emiFooterCol(_ title: String, _ value: String, _ tint: Color) -> some View {
        VStack(spacing: 1) {
            Text(title)
                .font(.system(size: 7.5, weight: .bold))
                .foregroundStyle(.white.opacity(0.55))
            Text(value)
                .font(.system(size: 10, weight: .bold, design: .rounded))
                .foregroundStyle(tint)
                .lineLimit(1)
                .minimumScaleFactor(0.65)
        }
        .frame(maxWidth: .infinity)
    }
}

// MARK: - 4. All-in-One Countdowns Widget (Income, Bills, EMI, Final EMI Payoff)

struct BoraCountdownsWidget: Widget {
    let kind = "BoraCountdownsWidget"

    var body: some WidgetConfiguration {
        StaticConfiguration(kind: kind, provider: BoraWidgetProvider()) { entry in
            BoraCountdownsWidgetView(entry: entry)
                .containerBackground(for: .widget) {
                    BoraWidgetPalette.smokyGlassBackground
                }
        }
        .configurationDisplayName("BORA Countdowns")
        .description("Live countdowns for your next income, monthly bills, next EMI, and final EMI payoff date.")
        .supportedFamilies([.systemSmall, .systemMedium, .systemLarge])
    }
}

private struct BoraCountdownsWidgetView: View {
    @Environment(\.widgetFamily) private var family
    let entry: BoraWidgetEntry

    private func daysUntil(day: Int) -> Int {
        let cal = Calendar.current
        let today = cal.startOfDay(for: Date())
        let comps = cal.dateComponents([.year, .month], from: today)
        guard let monthStart = cal.date(from: comps),
              let dayRange = cal.range(of: .day, in: .month, for: monthStart) else { return 0 }
        let clamped = min(max(day, 1), dayRange.count)
        var target = cal.date(bySetting: .day, value: clamped, of: monthStart) ?? today
        if target < today, let nextMonth = cal.date(byAdding: .month, value: 1, to: monthStart),
           let nextRange = cal.range(of: .day, in: .month, for: nextMonth) {
            target = cal.date(bySetting: .day, value: min(max(day, 1), nextRange.count), of: nextMonth) ?? target
        }
        return max(0, cal.dateComponents([.day], from: today, to: target).day ?? 0)
    }

    private var monthEndDaysLeft: Int {
        let cal = Calendar.current
        let today = cal.startOfDay(for: Date())
        let comps = cal.dateComponents([.year, .month], from: today)
        guard let monthStart = cal.date(from: comps),
              let dayRange = cal.range(of: .day, in: .month, for: monthStart) else { return 0 }
        return max(0, dayRange.count - cal.component(.day, from: today))
    }

    private var nextEMI: BoraWidgetEMIItem? {
        (entry.snapshot.upcomingEMIs ?? []).sorted { daysUntil(day: $0.dueDay) < daysUntil(day: $1.dueDay) }.first
    }

    var body: some View {
        let incomeDays = entry.snapshot.nextIncomeDay.map { daysUntil(day: $0) }
        let billDays = entry.snapshot.nextBillDueDay.map { daysUntil(day: $0) }
        let emiDays = nextEMI.map { daysUntil(day: $0.dueDay) }
        let lastMonths = entry.snapshot.lastEMIMonthsLeft

        VStack(alignment: .leading, spacing: 7) {
            HStack {
                Text("BORA COUNTDOWNS")
                    .font(.system(size: 9.5, weight: .heavy, design: .rounded))
                    .tracking(0.8)
                    .foregroundStyle(BoraWidgetPalette.cyan)
                Spacer()
                Text("MONTH: \(monthEndDaysLeft)D")
                    .font(.system(size: 8.5, weight: .bold, design: .rounded))
                    .foregroundStyle(.white.opacity(0.62))
            }

            if family == .systemSmall {
                Spacer(minLength: 0)
                if let emi = nextEMI, let d = emiDays {
                    countdownRowSmall(label: "NEXT EMI", title: emi.name, value: d == 0 ? "TODAY" : "\(d)d", tint: BoraWidgetPalette.amber)
                } else if let d = incomeDays {
                    countdownRowSmall(label: "PAYDAY", title: "Monthly Income", value: d == 0 ? "TODAY" : "\(d)d", tint: BoraWidgetPalette.green)
                } else {
                    countdownRowSmall(label: "MONTH END", title: entry.snapshot.monthTitle, value: "\(monthEndDaysLeft)d", tint: BoraWidgetPalette.cyan)
                }
                if let m = lastMonths {
                    Text("EMI payoff: \(m) mo left")
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.70))
                        .lineLimit(1)
                }
            } else {
                LazyVGrid(columns: [GridItem(.flexible(), spacing: 8), GridItem(.flexible(), spacing: 8)], spacing: 7) {
                    countdownTile(
                        title: "INCOME",
                        subtitle: entry.snapshot.nextIncomeDay.map { "Day \($0)" } ?? "Set salary day",
                        value: incomeDays.map { $0 == 0 ? "TODAY" : "\($0)d" } ?? "—",
                        tint: BoraWidgetPalette.green
                    )
                    countdownTile(
                        title: "MONTHLY BILL",
                        subtitle: entry.snapshot.nextBillName ?? "Month End",
                        value: billDays.map { $0 == 0 ? "TODAY" : "\($0)d" } ?? "\(monthEndDaysLeft)d",
                        tint: BoraWidgetPalette.cyan
                    )
                    countdownTile(
                        title: "NEXT EMI",
                        subtitle: nextEMI?.name ?? "No active EMI",
                        value: emiDays.map { $0 == 0 ? "TODAY" : "\($0)d" } ?? "—",
                        tint: BoraWidgetPalette.amber
                    )
                    countdownTile(
                        title: "EMI PAYOFF",
                        subtitle: entry.snapshot.lastEMIName ?? "Debt free",
                        value: lastMonths.map { "\($0) mo" } ?? "0 mo",
                        tint: BoraWidgetPalette.emberOrange
                    )
                }
                if family == .systemLarge {
                    Divider().overlay(Color.white.opacity(0.12))
                    Text("Month-end resets in \(monthEndDaysLeft) days · Total Monthly EMI: \(widgetMoney(entry.snapshot.totalMonthlyEMI ?? 0))")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.74))
                    if let end = entry.snapshot.lastEMIEndDate, !end.isEmpty, let name = entry.snapshot.lastEMIName {
                        Text("Final payoff target (\(name)): \(end)")
                            .font(.system(size: 10))
                            .foregroundStyle(BoraWidgetPalette.amber)
                    }
                    Spacer(minLength: 0)
                }
            }
        }
        .padding(2)
    }

    private func countdownRowSmall(label: String, title: String, value: String, tint: Color) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label)
                .font(.system(size: 8.5, weight: .bold))
                .foregroundStyle(tint)
            Text(value)
                .font(.system(size: 28, weight: .heavy, design: .rounded))
                .foregroundStyle(.white)
            Text(title)
                .font(.system(size: 10.5, weight: .semibold))
                .foregroundStyle(.white.opacity(0.78))
                .lineLimit(1)
        }
    }

    private func countdownTile(title: String, subtitle: String, value: String, tint: Color) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .font(.system(size: 8, weight: .bold))
                .foregroundStyle(tint)
            Text(value)
                .font(.system(size: 16, weight: .heavy, design: .rounded))
                .foregroundStyle(.white)
                .lineLimit(1)
                .minimumScaleFactor(0.65)
            Text(subtitle)
                .font(.system(size: 8.5, weight: .medium))
                .foregroundStyle(.white.opacity(0.68))
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .background(Color.black.opacity(0.30), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }
}

// MARK: - Widget Bundle Entry Point

@main
struct BoraWidgetBundle: WidgetBundle {
    var body: some Widget {
        BoraBalanceWidget()
        BoraBudgetProgressWidget()
        BoraEMITrackerWidget()
        BoraCountdownsWidget()
    }
}
