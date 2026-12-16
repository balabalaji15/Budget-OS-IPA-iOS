import Foundation
import CryptoKit
import AppIntents

// MARK: - BORA Bank SMS Shortcuts integration

extension Notification.Name {
    static let boraBankSMSImported = Notification.Name("bora.bankSMSImported")
}

enum BoraBankSMSImporter {
    static func importMessage(_ rawMessage: String) -> String {
        importMessage(
            rawMessage,
            now: Date(),
            readDatabase: {
                guard let data = BoraStorageManager.loadRawData() else { return nil }
                return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
            },
            writeDatabase: { updatedDB in
                guard JSONSerialization.isValidJSONObject(updatedDB),
                      let updated = try? JSONSerialization.data(withJSONObject: updatedDB, options: [.sortedKeys]) else {
                    return false
                }
                do {
                    try BoraStorageManager.writeRawData(updated)
                    NotificationCenter.default.post(name: .boraBankSMSImported, object: nil)
                    return true
                } catch {
                    return false
                }
            }
        ).message
    }

    static func importMessage(
        _ rawMessage: String,
        now: Date = Date(),
        readDatabase: () -> [String: Any]?,
        writeDatabase: ([String: Any]) -> Bool
    ) -> (message: String, imported: Bool) {
        let parsed = BoraBankSMSParser.parse(rawMessage)
        guard case .parsed(let type, let amount, let category, let message, let lower) = parsed else {
            if case .ignored(let reason) = parsed { return (reason, false) }
            return ("Not imported.", false)
        }

        guard var db = readDatabase() else {
            return ("Open BORA once to finish setting up Bank SMS Import.", false)
        }
        let settings = db["settings"] as? [String: Any] ?? [:]
        guard settings["bankSMSImportEnabled"] as? Bool == true else {
            return ("Bank SMS Import is turned off in BORA Notifications.", false)
        }
        guard settings["bankSMSAutoAdd"] as? Bool == true else {
            return ("Automatic transaction creation is turned off in BORA Notifications.", false)
        }

        let fingerprint = SHA256.hash(data: Data(lower.utf8)).map { String(format: "%02x", $0) }.joined()
        var entries = db["entries"] as? [[String: Any]] ?? []
        guard !entries.contains(where: { ($0["bankSMSFingerprint"] as? String) == fingerprint }) else {
            return ("Duplicate ignored: this bank message was already imported.", false)
        }

        entries.append([
            "id": UUID().uuidString,
            "type": type,
            "amount": amount,
            "category": category,
            "date": BoraDateFormatters.dayKey.string(from: now),
            "note": String(("Bank SMS · " + message).prefix(200)),
            "paymentMethod": "Bank SMS",
            "bankSMSFingerprint": fingerprint
        ])
        db["entries"] = entries
        db["updatedAt"] = BoraDateFormatters.iso8601.string(from: now)
        guard writeDatabase(db) else {
            return ("Import failed: BORA could not save this transaction.", false)
        }
        return ("Imported \(type) of ₹\(String(format: "%.2f", amount)) into BORA · \(category).", true)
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
                guard let data = BoraStorageManager.loadRawData(),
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
