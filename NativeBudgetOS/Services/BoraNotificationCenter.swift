import Foundation
import UserNotifications
import AVFoundation

// MARK: - Native notification delivery

@MainActor
final class BoraNotificationCenter: NSObject {
    static let shared = BoraNotificationCenter()
    private let center = UNUserNotificationCenter.current()
    private var upcomingTask: Task<Void, Never>?
    private var audioPlayer: AVAudioPlayer?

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
            var fullWav = Data()
            fullWav.append(contentsOf: Array("RIFF".utf8))
            var chunkSize = UInt32(36 + pcm.count).littleEndian; withUnsafeBytes(of: &chunkSize) { fullWav.append(contentsOf: $0) }
            fullWav.append(contentsOf: Array("WAVEfmt ".utf8))
            var subchunk1 = UInt32(16).littleEndian; withUnsafeBytes(of: &subchunk1) { fullWav.append(contentsOf: $0) }
            var audioFmt = UInt16(1).littleEndian; withUnsafeBytes(of: &audioFmt) { fullWav.append(contentsOf: $0) }
            var channels = UInt16(1).littleEndian; withUnsafeBytes(of: &channels) { fullWav.append(contentsOf: $0) }
            var sr = UInt32(sampleRate).littleEndian; withUnsafeBytes(of: &sr) { fullWav.append(contentsOf: $0) }
            var byteRate = UInt32(sampleRate * 2).littleEndian; withUnsafeBytes(of: &byteRate) { fullWav.append(contentsOf: $0) }
            var blockAlign = UInt16(2).littleEndian; withUnsafeBytes(of: &blockAlign) { fullWav.append(contentsOf: $0) }
            var bits = UInt16(16).littleEndian; withUnsafeBytes(of: &bits) { fullWav.append(contentsOf: $0) }
            fullWav.append(contentsOf: Array("data".utf8))
            var dataSize = UInt32(pcm.count).littleEndian; withUnsafeBytes(of: &dataSize) { fullWav.append(contentsOf: $0) }
            fullWav.append(pcm)
            try? fullWav.write(to: destination, options: .atomic)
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

        let calendar = BoraDateFormatters.gregorianCalendar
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

    func playStartupTingChime() {
        let sampleRate = 22050
        let duration = 0.52
        let count = Int(Double(sampleRate) * duration)
        var pcm = Data(capacity: count * 2)
        for i in 0..<count {
            let t = Double(i) / Double(sampleRate)
            let attack = min(1.0, t / 0.008)
            let env1 = exp(-t * 6.5)
            let env2 = exp(-t * 11.0)
            let env3 = exp(-t * 16.0)
            let sample = attack * (
                0.55 * env1 * sin(2.0 * .pi * 1760.0 * t) +
                0.28 * env2 * sin(2.0 * .pi * 3520.0 * t) +
                0.14 * env3 * sin(2.0 * .pi * 5280.0 * t)
            ) * 0.28
            var frame = Int16(max(-1, min(1, sample)) * Double(Int16.max)).littleEndian
            withUnsafeBytes(of: &frame) { pcm.append(contentsOf: $0) }
        }
        var header = Data()
        func appendLE(_ value: UInt32) { var v = value.littleEndian; withUnsafeBytes(of: &v) { header.append(contentsOf: $0) } }
        func appendLE16(_ value: UInt16) { var v = value.littleEndian; withUnsafeBytes(of: &v) { header.append(contentsOf: $0) } }
        header.append(contentsOf: "RIFF".utf8)
        appendLE(UInt32(36 + pcm.count))
        header.append(contentsOf: "WAVEfmt ".utf8)
        appendLE(16); appendLE16(1); appendLE16(1)
        appendLE(UInt32(sampleRate)); appendLE(UInt32(sampleRate * 2))
        appendLE16(2); appendLE16(16)
        header.append(contentsOf: "data".utf8)
        appendLE(UInt32(pcm.count))
        header.append(pcm)
        do {
            let session = AVAudioSession.sharedInstance()
            try? session.setCategory(.ambient, options: [.mixWithOthers])
            try? session.setActive(true)
            let player = try AVAudioPlayer(data: header)
            player.volume = 0.65
            player.prepareToPlay()
            player.play()
            audioPlayer = player
        } catch {
            // Keep launch seamless if audio session is unavailable.
        }
    }

    func playTransactionSound(type: String, settings: [String: Any]) {
        let alertSound = settings["alertSound"] as? String ?? "Default"
        guard alertSound != "None" else { return }
        guard type == "income" || type == "expense" else { return }
        let resourceName = type == "income" ? "Mony in" : "mony out"
        guard let url = Bundle.main.url(forResource: resourceName, withExtension: "mp3") else { return }
        do {
            let session = AVAudioSession.sharedInstance()
            try? session.setCategory(.ambient, options: [.mixWithOthers])
            try? session.setActive(true)
            let player = try AVAudioPlayer(contentsOf: url)
            player.volume = 0.9
            player.prepareToPlay()
            player.play()
            audioPlayer = player
        } catch {
            // Keep app flow resilient if audio session is interrupted.
        }
    }

    func sendTestNotification(settings: [String: Any]) async -> Bool {
        let granted = await requestAuthorization()
        guard granted else { return false }
        let content = UNMutableNotificationContent()
        content.title = "BORA Notifications Active"
        content.body = "Your alerts, EMI reminders, and budget updates are working!"
        prepareCustomSounds()
        content.sound = notificationSound(settings["alertSound"] as? String ?? "Default")
        let request = UNNotificationRequest(
            identifier: "bora.test.\(UUID().uuidString)",
            content: content,
            trigger: UNTimeIntervalNotificationTrigger(timeInterval: 1, repeats: false)
        )
        do {
            try await center.add(request)
            return true
        } catch {
            return false
        }
    }

    func fetchInboxItems() async -> [(id: String, title: String, body: String, tag: String)] {
        var rows: [(id: String, title: String, body: String, tag: String)] = []
        let delivered = await center.deliveredNotifications()
        for item in delivered.sorted(by: { $0.date > $1.date }) {
            let content = item.request.content
            rows.append((id: "del-\(item.request.identifier)", title: content.title, body: content.body, tag: "Received"))
        }
        let pending = await center.pendingNotificationRequests()
        for req in pending {
            let content = req.content
            rows.append((id: "pen-\(req.identifier)", title: content.title, body: content.body, tag: "Scheduled"))
        }
        return rows
    }

    func clearDeliveredNotifications() {
        center.removeAllDeliveredNotifications()
    }

    func postTransaction(type: String, amount: Double, category: String, settings: [String: Any]) {
        playTransactionSound(type: type, settings: settings)
        guard settings["notificationsEnabled"] as? Bool ?? true,
              settings["transactionAlerts"] as? Bool ?? true else { return }
        Task {
            let granted = await requestAuthorization()
            guard granted else { return }
            let content = UNMutableNotificationContent()
            content.title = type == "expense" ? "Expense recorded" : (type == "income" ? "Income recorded" : "Savings recorded")
            content.body = "\(category): \(money(amount))"
            prepareCustomSounds()
            content.sound = notificationSound(settings["alertSound"] as? String ?? "Default")
            let request = UNNotificationRequest(identifier: "bora.transaction.\(UUID().uuidString)",
                                                content: content, trigger: UNTimeIntervalNotificationTrigger(timeInterval: 1, repeats: false))
            try? await center.add(request)
        }
    }

    func postImportedBankTransaction(type: String, amount: Double, category: String, settings: [String: Any]) async {
        playTransactionSound(type: type, settings: settings)
        guard settings["notificationsEnabled"] as? Bool ?? true,
              settings["transactionAlerts"] as? Bool ?? true else { return }
        let granted = await requestAuthorization()
        guard granted else { return }
        let content = UNMutableNotificationContent()
        content.title = type == "expense" ? "Bank expense detected" : "Bank credit detected"
        content.body = "\(category): \(money(amount))"
        prepareCustomSounds()
        content.sound = notificationSound(settings["alertSound"] as? String ?? "Default")
        let request = UNNotificationRequest(
            identifier: "bora.bank.transaction.\(UUID().uuidString)",
            content: content,
            trigger: UNTimeIntervalNotificationTrigger(timeInterval: 1, repeats: false)
        )
        do { try await center.add(request) } catch { }
    }

    func postBudgetAlert(category: String, spent: Double, limit: Double, settings: [String: Any], monthKey: String? = nil) {
        guard settings["notificationsEnabled"] as? Bool ?? true,
              settings["budgetAlerts"] as? Bool ?? true, limit > 0, spent >= limit else { return }
        Task {
            let granted = await requestAuthorization()
            guard granted else { return }
            let content = UNMutableNotificationContent()
            content.title = "Budget limit reached"
            content.body = "\(category) has reached its budget of \(money(limit))."
            prepareCustomSounds()
            content.sound = notificationSound(settings["alertSound"] as? String ?? "Default")
            let gregorian = BoraDateFormatters.gregorianCalendar
            let now = Date()
            let monthSuffix = monthKey ?? String(format: "%04d-%02d", gregorian.component(.year, from: now), gregorian.component(.month, from: now))
            let request = UNNotificationRequest(identifier: "bora.budget.\(category).\(monthSuffix)",
                                                content: content, trigger: UNTimeIntervalNotificationTrigger(timeInterval: 1, repeats: false))
            try? await center.add(request)
        }
    }
}

extension BoraNotificationCenter: UNUserNotificationCenterDelegate {
    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter,
        willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        completionHandler([.banner, .list, .sound, .badge])
    }
}
