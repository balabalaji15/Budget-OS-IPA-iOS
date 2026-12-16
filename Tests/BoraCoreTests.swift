import Foundation

@main
struct BoraCoreTestSuite {
    private static var passed = 0
    private static var failed = 0

    static func main() {
        testNumberHelper()
        testCategoryCodableAndCarryForward()
        testSyncConflictResolver()
        testBankSMSParser()
        testDateFormatters()
        testWidgetSnapshotCodable()

        print("BoraCoreTestSuite: \(passed) passed, \(failed) failed")
        if failed > 0 {
            exit(1)
        }
    }

    private static func expect(_ condition: Bool, _ label: String) {
        if condition {
            passed += 1
        } else {
            failed += 1
            fputs("FAIL: \(label)\n", stderr)
        }
    }

    private static func testNumberHelper() {
        expect(number(NSNumber(value: 42.5)) == 42.5, "number parses NSNumber")
        expect(number("1250.75") == 1250.75, "number parses numeric string")
        expect(number(nil) == 0, "number handles nil")
        expect(number("invalid") == 0, "number handles invalid string")
    }

    private static func testCategoryCodableAndCarryForward() {
        let categoryDict: [String: Any] = [
            "id": "cat-food",
            "name": "Food & Dining",
            "kind": "expense",
            "budget": 5000.0,
            "icon": "🍽️",
            "group": "living",
            "fixedEnabled": false,
            "dueDay": 1,
            "budgetFrequency": "monthly",
            "createdMonth": "2026-01",
            "carryForward": true,
            "monthlyBudgets": ["2026-02": 6000.0]
        ]

        let model = BoraCategory(from: categoryDict, fallbackMonthKey: "2026-01")
        let encoded = try? JSONEncoder().encode(model)
        let decoded = encoded.flatMap { try? JSONDecoder().decode(BoraCategory.self, from: $0) }
        expect(decoded == model, "BoraCategory Codable round-trip preserves fields")

        let entries: [[String: Any]] = [
            ["date": "2026-01-12", "category": "Food & Dining", "type": "expense", "amount": 3500.0],
            ["date": "2026-02-08", "category": "Food & Dining", "type": "expense", "amount": 2000.0]
        ]

        // Jan: 5000 - 3500 = 1500 carry; Feb: 6000 + 1500 - 2000 = 5500 carry; Mar: 5000 + 5500 = 10500
        let marchBudget = BoraCategoryBudgetCalculator.budgetAmount(
            for: model.toDictionary(),
            entries: entries,
            inMonthKey: "2026-03"
        )
        expect(abs(marchBudget - 10500.0) < 0.001, "Carry-forward computes monthlyOverrides cleanly across months")

        let preCreationBudget = BoraCategoryBudgetCalculator.budgetAmount(
            for: model.toDictionary(),
            entries: entries,
            inMonthKey: "2025-12"
        )
        expect(preCreationBudget == 0, "Category budget before createdMonth is 0")
    }

    private static func testSyncConflictResolver() {
        expect(
            BoraSyncResolver.shouldUploadLocal(
                localUpdatedAt: "2026-12-15T12:00:00Z",
                remoteUpdatedAt: "2026-12-15T11:00:00Z"
            ),
            "Newer local edit uploads over older remote backup"
        )
        expect(
            !BoraSyncResolver.shouldUploadLocal(
                localUpdatedAt: "2026-12-15T10:00:00Z",
                remoteUpdatedAt: "2026-12-15T11:00:00Z"
            ),
            "Older local edit yields to newer remote backup"
        )
        expect(
            BoraSyncResolver.shouldUploadLocal(
                localUpdatedAt: "2026-12-15T12:00:00Z",
                remoteUpdatedAt: nil
            ),
            "Local timestamp uploads when remote lacks updatedAt"
        )
        expect(
            !BoraSyncResolver.shouldUploadLocal(
                localUpdatedAt: nil,
                remoteUpdatedAt: "2026-12-15T12:00:00Z"
            ),
            "Missing local updatedAt does not block remote restore"
        )
        expect(
            !BoraSyncResolver.shouldUploadLocal(
                localUpdatedAt: "2026-12-15T12:00:00Z",
                remoteUpdatedAt: "2026-12-15T13:00:00.456Z"
            ),
            "Sync comparator parses Google Drive fractional-second RFC3339 timestamps cleanly"
        )
        expect(
            BoraSyncResolver.shouldUploadLocal(
                localUpdatedAt: "2026-12-16T08:00:00Z",
                remoteUpdatedAt: "2026-12-15T18:00:00Z"
            ),
            "Drive modifiedTime fallback string works identically to embedded updatedAt"
        )
    }

    private static func testBankSMSParser() {
        let debitCard = BoraBankSMSParser.parse("INR 450.00 debited from Credit Card XX4210 at Swiggy")
        if case .parsed(let type, let amount, let category, _, _) = debitCard {
            expect(type == "expense", "Credit Card spend parses as expense")
            expect(abs(amount - 450.0) < 0.001, "Parses INR decimal amount")
            expect(category == "Food & Dining", "Matches Swiggy to Food & Dining")
        } else {
            expect(false, "Credit Card debit message should parse")
        }

        let creditSalary = BoraBankSMSParser.parse("Rs. 12,500.50 credited to your a/c XX1234 via NEFT")
        if case .parsed(let type, let amount, _, _, _) = creditSalary {
            expect(type == "income", "Credited message parses as income")
            expect(abs(amount - 12500.50) < 0.001, "Parses comma-formatted Rs. amount")
        } else {
            expect(false, "Income message should parse")
        }

        let otp = BoraBankSMSParser.parse("Your OTP for INR 1,200 payment is 492103. Do not share.")
        if case .ignored = otp {
            expect(true, "OTP messages are safely ignored")
        } else {
            expect(false, "OTP message must be ignored")
        }
    }

    private static func testDateFormatters() {
        let day = BoraDateFormatters.dayKey.date(from: "2026-12-15")
        expect(day != nil, "dayKey formatter parses yyyy-MM-dd")
        if let day {
            expect(BoraDateFormatters.monthKey.string(from: day) == "2026-12", "monthKey formats yyyy-MM consistently")
        }
    }

    private static func testWidgetSnapshotCodable() {
        let data = try? JSONEncoder().encode(BoraWidgetSnapshot.placeholder)
        let decoded = data.flatMap { try? JSONDecoder().decode(BoraWidgetSnapshot.self, from: $0) }
        expect(decoded == BoraWidgetSnapshot.placeholder, "BoraWidgetSnapshot Codable round-trip preserves summary")
    }
}
