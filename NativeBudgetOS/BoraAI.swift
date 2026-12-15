import SwiftUI
import LiteRTLM
import AVFoundation
import Speech
import AudioToolbox
import Security
import UIKit

// MARK: - Bora AI local model manager

@MainActor
final class BoraModelManager: ObservableObject {
    static let shared = BoraModelManager()

    @Published private(set) var isInstalled = false
    @Published private(set) var isDownloading = false
    @Published private(set) var downloadProgress = 0.0
    @Published private(set) var status = "Gemma 3 1B is not downloaded."
    @Published private(set) var hasSavedToken = false

    private let modelFileName = "gemma3-1b-it-int4.litertlm"
    private let keychainService = "com.balabalaji.boraai"
    private let keychainAccount = "huggingface-read-token"
    private var engine: Engine?
    private var conversation: Conversation?
    private var conversationSetupTask: Task<Conversation, Error>?
    private var modelGenerationID = 0

    private init() {
        refreshModelStatus()
        hasSavedToken = readAccessToken() != nil
    }

    private var modelURL: URL {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        return support.appendingPathComponent("BoraAI", isDirectory: true).appendingPathComponent(modelFileName)
    }

    private var cacheURL: URL {
        modelURL.deletingLastPathComponent().appendingPathComponent("RuntimeCache", isDirectory: true)
    }

    func refreshModelStatus() {
        isInstalled = FileManager.default.fileExists(atPath: modelURL.path)
        if isInstalled { status = "Gemma 3 1B INT4 is downloaded and ready on this iPhone." }
    }

    func saveAccessToken(_ rawToken: String) throws {
        let token = rawToken.trimmingCharacters(in: .whitespacesAndNewlines)
        guard token.hasPrefix("hf_"), token.count > 12 else {
            throw NSError(domain: "BoraAI", code: 1, userInfo: [NSLocalizedDescriptionKey: "Enter a valid Hugging Face read token beginning with hf_."])
        }
        let data = Data(token.utf8)
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: keychainService,
            kSecAttrAccount as String: keychainAccount
        ]
        SecItemDelete(query as CFDictionary)
        var item = query
        item[kSecValueData as String] = data
        item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        let result = SecItemAdd(item as CFDictionary, nil)
        guard result == errSecSuccess else {
            throw NSError(domain: "BoraAI", code: Int(result), userInfo: [NSLocalizedDescriptionKey: "The token could not be saved securely in iPhone Keychain."])
        }
        hasSavedToken = true
        status = "Hugging Face token saved securely in Keychain."
    }

    func clearAccessToken() {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: keychainService,
            kSecAttrAccount as String: keychainAccount
        ]
        SecItemDelete(query as CFDictionary)
        hasSavedToken = false
        status = "Hugging Face token removed from this iPhone."
    }

    private func readAccessToken() -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: keychainService,
            kSecAttrAccount as String: keychainAccount,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var result: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    func downloadModel() async {
        guard !isDownloading else { return }
        guard let token = readAccessToken(), !token.isEmpty else {
            status = "Save a Hugging Face read token first. Accept the Gemma licence on the model page before downloading."
            return
        }
        isDownloading = true
        downloadProgress = 0
        status = "Connecting to Hugging Face…"
        defer { isDownloading = false }

        do {
            let directory = modelURL.deletingLastPathComponent()
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try FileManager.default.createDirectory(at: cacheURL, withIntermediateDirectories: true)

            var request = URLRequest(url: URL(string: "https://huggingface.co/litert-community/Gemma3-1B-IT/resolve/main/gemma3-1b-it-int4.litertlm?download=true")!)
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
            request.setValue("application/octet-stream", forHTTPHeaderField: "Accept")

            let delegate = BoraModelDownloadDelegate { [weak self] fraction in
                Task { @MainActor in self?.downloadProgress = fraction }
            }
            status = "Downloading Gemma 3 1B INT4 (~584 MB)…"
            let (temporaryURL, response) = try await URLSession.shared.download(for: request, delegate: delegate)
            guard let http = response as? HTTPURLResponse else {
                throw NSError(domain: "BoraAI", code: 2, userInfo: [NSLocalizedDescriptionKey: "Hugging Face returned an invalid download response."])
            }
            guard http.statusCode == 200 else {
                let message: String
                if http.statusCode == 401 || http.statusCode == 403 {
                    message = "Model access denied. Sign in to Hugging Face, accept the Gemma licence on the model page, create a read token, and save it here."
                } else {
                    message = "Model download failed (HTTP \(http.statusCode)). Please try again."
                }
                throw NSError(domain: "BoraAI", code: http.statusCode, userInfo: [NSLocalizedDescriptionKey: message])
            }
            let attributes = try FileManager.default.attributesOfItem(atPath: temporaryURL.path)
            let size = (attributes[.size] as? NSNumber)?.intValue ?? 0
            guard size > 100_000_000 else {
                throw NSError(domain: "BoraAI", code: 3, userInfo: [NSLocalizedDescriptionKey: "The downloaded file is too small to be the Gemma model. Check model access and try again."])
            }
            do {
                if FileManager.default.fileExists(atPath: modelURL.path) {
                    try FileManager.default.removeItem(at: modelURL)
                }
                try FileManager.default.moveItem(at: temporaryURL, to: modelURL)
                var resourceValues = URLResourceValues()
                resourceValues.isExcludedFromBackup = true
                var mutableURL = modelURL
                try? mutableURL.setResourceValues(resourceValues)
            } catch {
                try? FileManager.default.removeItem(at: temporaryURL)
                throw error
            }
            modelGenerationID += 1
            downloadProgress = 1
            isInstalled = true
            conversationSetupTask?.cancel()
            conversationSetupTask = nil
            engine = nil
            conversation = nil
            status = "Gemma 3 1B INT4 downloaded successfully. Bora AI can now run offline."
        } catch {
            status = error.localizedDescription
            downloadProgress = 0
        }
    }

    func removeModel() {
        modelGenerationID += 1
        conversationSetupTask?.cancel()
        conversationSetupTask = nil
        do {
            if FileManager.default.fileExists(atPath: modelURL.path) {
                try FileManager.default.removeItem(at: modelURL)
            }
            engine = nil
            conversation = nil
            isInstalled = false
            downloadProgress = 0
            status = "Gemma model removed from this iPhone. Your BORA financial data was not changed."
        } catch {
            status = "Couldn't remove model: \(error.localizedDescription)"
        }
    }

    func generate(question: String, financeContext: String, memories: String,
                  responseLanguage: String, speakingStyle: String) async throws -> String {
        guard isInstalled else {
            throw NSError(domain: "BoraAI", code: 4, userInfo: [NSLocalizedDescriptionKey: "Download Gemma 3 1B in Manage Data to enable full offline AI."])
        }
        let expectedGeneration = modelGenerationID
        let activeConversation: Conversation
        if let existing = conversation {
            activeConversation = existing
        } else if let setupTask = conversationSetupTask {
            activeConversation = try await setupTask.value
        } else {
            let setupTask = Task<Conversation, Error> { @MainActor in
                try FileManager.default.createDirectory(at: cacheURL, withIntermediateDirectories: true)
                let configuration = try EngineConfig(
                    modelPath: modelURL.path,
                    backend: .gpu,
                    maxNumTokens: 1024,
                    cacheDir: cacheURL.path
                )
                let localEngine = Engine(engineConfig: configuration)
                status = "Starting local Gemma model…"
                try await localEngine.initialize()
                guard expectedGeneration == modelGenerationID, isInstalled else {
                    throw CancellationError()
                }
                let sampler = try SamplerConfig(topK: 40, topP: 0.92, temperature: 0.35)
                let systemPrompt = """
                You are Bora AI, a private on-device personal finance assistant inside BORA.
                Use only the financial context and memories supplied with each user turn. Never invent balances, transactions, dates, or income.
                Follow the response language and speaking style supplied with each user turn; support both natural Indian English and conversational Tamil.
                Use Indian rupees (₹). Distinguish planned income from recorded income.
                You may suggest actions, but never claim that you changed app data unless the user explicitly asked and the app confirms it.
                Keep all financial data on this device. Do not ask for bank passwords, UPI PINs, or OTPs.
                """
                let conversationConfiguration = ConversationConfig(
                    systemMessage: Message(systemPrompt),
                    samplerConfig: sampler
                )
                let createdConversation = try await localEngine.createConversation(with: conversationConfiguration)
                guard expectedGeneration == modelGenerationID, isInstalled else {
                    throw CancellationError()
                }
                self.engine = localEngine
                self.conversation = createdConversation
                self.status = "Gemma 3 1B is running locally."
                return createdConversation
            }
            conversationSetupTask = setupTask
            defer { conversationSetupTask = nil }
            activeConversation = try await setupTask.value
        }

        let currentPrompt = """
        RESPONSE LANGUAGE: \(responseLanguage)
        SPEAKING STYLE: \(speakingStyle)
        Reply in the selected language and style, even if the question is spoken in another language.

        CURRENT LOCAL FINANCE DATA:
        \(financeContext)

        CURRENT LOCAL MEMORY:
        \(memories)

        USER QUESTION:
        \(question)
        """
        do {
            let response = try await activeConversation.sendMessage(Message(currentPrompt))
            return response.toString.trimmingCharacters(in: .whitespacesAndNewlines)
        } catch {
            // Reset the conversation on context/token overflow or engine error so the next turn recovers.
            self.conversation = nil
            throw error
        }
    }
}

private final class BoraModelDownloadDelegate: NSObject, URLSessionDownloadDelegate {
    private let onProgress: (Double) -> Void
    init(onProgress: @escaping (Double) -> Void) { self.onProgress = onProgress }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                    didWriteData bytesWritten: Int64, totalBytesWritten: Int64,
                    totalBytesExpectedToWrite: Int64) {
        guard totalBytesExpectedToWrite > 0 else { return }
        onProgress(min(1, max(0, Double(totalBytesWritten) / Double(totalBytesExpectedToWrite))))
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                    didFinishDownloadingTo location: URL) {
        // URLSession's async download API returns the temporary file URL to the caller.
    }
}

// MARK: - Secure model controls shown in Manage Data and Bora AI

struct BoraModelSettingsCard: View {
    @ObservedObject private var manager = BoraModelManager.shared
    @State private var token = ""
    @State private var tokenMessage = ""
    @State private var tokenIsError = false
    @State private var showRemoveConfirmation = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                Image(systemName: "sparkles.rectangle.stack.fill")
                    .font(.system(size: 23))
                    .foregroundStyle(AppPalette.lavender)
                    .frame(width: 46, height: 46)
                    .background(AppPalette.purple.opacity(0.2), in: RoundedRectangle(cornerRadius: 13))
                VStack(alignment: .leading, spacing: 3) {
                    Text("Bora AI · Local model").font(.system(size: 15, weight: .bold))
                    Text("Gemma 3 1B · INT4 · On-device").font(.system(size: 10)).foregroundStyle(AppPalette.muted)
                }
                Spacer()
                Circle().fill(manager.isInstalled ? AppPalette.green : AppPalette.muted)
                    .frame(width: 8, height: 8)
            }
            Text(manager.isInstalled ? "The model is stored privately on this iPhone and can answer offline." :
                 "Download the lightweight Gemma 3 1B model to enable full offline Bora AI conversations.")
                .font(.system(size: 11)).foregroundStyle(AppPalette.muted)

            Link(destination: URL(string: "https://huggingface.co/litert-community/Gemma3-1B-IT")!) {
                Label("Open Gemma model page and accept licence", systemImage: "arrow.up.right.square")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(AppPalette.lavender)
            }
            Text("The model is gated by its Gemma licence. After accepting the terms while signed in to Hugging Face, create a read token and paste it below. The token is saved in iPhone Keychain only.")
                .font(.system(size: 10)).foregroundStyle(AppPalette.muted)
                .fixedSize(horizontal: false, vertical: true)

            SecureField("Hugging Face read token (hf_…)", text: $token)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .font(.system(size: 12))
                .padding(12)
                .background(AppPalette.background, in: RoundedRectangle(cornerRadius: 12))
                .overlay(RoundedRectangle(cornerRadius: 12).stroke(AppPalette.stroke, lineWidth: 1))

            HStack(spacing: 9) {
                Button {
                    do {
                        try manager.saveAccessToken(token)
                        token = ""
                        tokenIsError = false
                        tokenMessage = "Token saved securely."
                    } catch {
                        tokenIsError = true
                        tokenMessage = error.localizedDescription
                    }
                } label: {
                    Label("Save token", systemImage: "lock.fill")
                        .font(.system(size: 11, weight: .bold))
                        .frame(maxWidth: .infinity).padding(.vertical, 11)
                        .background(AppPalette.card, in: Capsule())
                        .overlay(Capsule().stroke(AppPalette.stroke, lineWidth: 1))
                }
                .disabled(token.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

                Button {
                    Task { await manager.downloadModel() }
                } label: {
                    HStack(spacing: 6) {
                        if manager.isDownloading { ProgressView().tint(.white).scaleEffect(0.8) }
                        else { Image(systemName: manager.isInstalled ? "checkmark.circle.fill" : "arrow.down.circle.fill") }
                        Text(manager.isInstalled ? "Downloaded" : "Download AI")
                    }
                    .font(.system(size: 11, weight: .bold))
                    .frame(maxWidth: .infinity).padding(.vertical, 11)
                    .foregroundStyle(.white)
                    .background(LinearGradient(colors: [AppPalette.purple, Color(hex: 0x9A45D8)], startPoint: .leading, endPoint: .trailing), in: Capsule())
                }
                .disabled(manager.isDownloading || manager.isInstalled || !manager.hasSavedToken)
            }
            if manager.isDownloading {
                ProgressView(value: manager.downloadProgress)
                    .tint(AppPalette.purple)
                Text("\(Int(manager.downloadProgress * 100))% downloaded")
                    .font(.system(size: 10, weight: .semibold, design: .rounded))
                    .foregroundStyle(AppPalette.lavender)
            }
            if manager.isInstalled {
                Button(role: .destructive) { showRemoveConfirmation = true } label: {
                    Label("Remove Download", systemImage: "trash")
                        .font(.system(size: 11, weight: .semibold))
                }
            }
            if manager.hasSavedToken {
                Button(role: .destructive) {
                    manager.clearAccessToken()
                    tokenIsError = false
                    tokenMessage = "Token removed from Keychain."
                } label: {
                    Label("Remove Saved Token", systemImage: "key.slash")
                        .font(.system(size: 11, weight: .semibold))
                }
            }
            if !tokenMessage.isEmpty {
                Text(tokenMessage).font(.system(size: 10)).foregroundStyle(tokenIsError ? AppPalette.pink : AppPalette.green)
            }
            Text(manager.status).font(.system(size: 10)).foregroundStyle(AppPalette.muted)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(15)
        .background(AppPalette.card, in: RoundedRectangle(cornerRadius: 20))
        .overlay(RoundedRectangle(cornerRadius: 20).stroke(AppPalette.stroke, lineWidth: 1))
        .onAppear { manager.refreshModelStatus() }
        .confirmationDialog("Remove Gemma from this iPhone?", isPresented: $showRemoveConfirmation, titleVisibility: .visible) {
            Button("Remove Download", role: .destructive) { manager.removeModel() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This removes only the local AI model. Your budgets, transactions, chat history and backups remain unchanged.")
        }
    }
}

struct BoraModelSettingsScreen: View {
    var body: some View {
        ScrollView {
            BoraModelSettingsCard().padding(16)
        }
        .background(AppPalette.background)
        .navigationTitle("Bora AI · Local model")
        .navigationBarTitleDisplayMode(.inline)
    }
}

// MARK: - Bora AI speech input

@MainActor
final class BoraSpeechCapture: ObservableObject {
    // Only one view in BORA may own the microphone at a time.
    private static var activeCapture: BoraSpeechCapture?

    private static var hasRequiredPermissionUsageDescriptions: Bool {
        let info = Bundle.main.infoDictionary ?? [:]
        let microphoneDescription = (info["NSMicrophoneUsageDescription"] as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let speechDescription = (info["NSSpeechRecognitionUsageDescription"] as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return !microphoneDescription.isEmpty && !speechDescription.isEmpty
    }

    @Published private(set) var isListening = false
    @Published private(set) var isRequestingPermissions = false
    @Published private(set) var transcript = ""
    @Published private(set) var audioLevel: Double = 0
    @Published var errorMessage: String?

    private var audioEngine: AVAudioEngine?
    private var recognitionRequest: SFSpeechAudioBufferRecognitionRequest?
    private var recognitionTask: SFSpeechRecognitionTask?
    private var speechRecognizer: SFSpeechRecognizer?
    private var onFinalTranscript: ((String) -> Void)?
    private var onPartialTranscript: ((String) -> Void)?
    private var tapInstalled = false
    private var isRequestingPermission = false
    private var isStartingCapture = false
    private var audioSessionIsActive = false
    private var inputHasEnded = false
    private var ignoreSilenceTimeout = false
    private var permissionGeneration = 0
    private var captureGeneration = 0
    private var silenceTimer: Timer?
    private var finalizationTimer: Timer?
    private var captureStartedAt: Date?
    private var lastVoiceActivityAt: Date?
    private var lastLevelPublishAt: Date = .distantPast
    private var hasDetectedSpeech = false
    private var interruptionObserver: NSObjectProtocol?
    private var routeChangeObserver: NSObjectProtocol?

    init() {
        interruptionObserver = NotificationCenter.default.addObserver(
            forName: AVAudioSession.interruptionNotification,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            guard let info = notification.userInfo,
                  let rawType = info[AVAudioSessionInterruptionTypeKey] as? UInt,
                  let type = AVAudioSession.InterruptionType(rawValue: rawType),
                  type == .began else { return }
            Task { @MainActor [weak self] in
                self?.finishCapture(deliverTranscript: false)
            }
        }
        routeChangeObserver = NotificationCenter.default.addObserver(
            forName: AVAudioSession.routeChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            guard let info = notification.userInfo,
                  let rawReason = info[AVAudioSessionRouteChangeReasonKey] as? UInt,
                  let reason = AVAudioSession.RouteChangeReason(rawValue: rawReason),
                  reason == .oldDeviceUnavailable else { return }
            Task { @MainActor [weak self] in
                guard let self, self.isListening else { return }
                self.finishCapture(deliverTranscript: false)
            }
        }
    }

    deinit {
        if let interruptionObserver { NotificationCenter.default.removeObserver(interruptionObserver) }
        if let routeChangeObserver { NotificationCenter.default.removeObserver(routeChangeObserver) }
        silenceTimer?.invalidate()
        finalizationTimer?.invalidate()
    }

    func start(
        language: String,
        ignoreSilenceTimeout: Bool = false,
        onPartial: ((String) -> Void)? = nil,
        onFinal: @escaping (String) -> Void
    ) {
        guard !isListening, !isRequestingPermission, !isStartingCapture else { return }
        guard Self.hasRequiredPermissionUsageDescriptions else {
            errorMessage = "This BORA build is missing microphone or speech permission descriptions. Install the corrected build before enabling voice."
            return
        }

        if let active = Self.activeCapture, active !== self {
            active.stop()
        }
        Self.activeCapture = self

        permissionGeneration += 1
        let requestID = permissionGeneration
        isRequestingPermission = true
        isRequestingPermissions = true
        self.ignoreSilenceTimeout = ignoreSilenceTimeout
        errorMessage = nil
        transcript = ""
        onPartialTranscript = onPartial
        onFinalTranscript = onFinal
        hasDetectedSpeech = false
        captureStartedAt = nil
        lastVoiceActivityAt = nil
        inputHasEnded = false

        let authorization = SFSpeechRecognizer.authorizationStatus()
        if authorization == .authorized {
            requestMicrophonePermission(requestID: requestID, language: language)
        } else if authorization == .notDetermined {
            SFSpeechRecognizer.requestAuthorization { [weak self] status in
                Task { @MainActor [weak self] in
                    guard let self, requestID == self.permissionGeneration else { return }
                    guard status == .authorized else {
                        self.isRequestingPermission = false
                        self.isRequestingPermissions = false
                        self.errorMessage = "Allow Speech Recognition in iPhone Settings to use Bora voice input."
                        self.finishCapture(deliverTranscript: false)
                        return
                    }
                    self.requestMicrophonePermission(requestID: requestID, language: language)
                }
            }
        } else {
            isRequestingPermission = false
            isRequestingPermissions = false
            errorMessage = "Speech Recognition is disabled for BORA. Enable it in iPhone Settings to use voice input."
            finishCapture(deliverTranscript: false)
        }
    }

    private func requestMicrophonePermission(requestID: Int, language: String) {
        let completion: (Bool) -> Void = { [weak self] permitted in
            Task { @MainActor [weak self] in
                guard let self, requestID == self.permissionGeneration else { return }
                self.isRequestingPermission = false
                self.isRequestingPermissions = false
                guard permitted else {
                    self.errorMessage = "Allow Microphone access in iPhone Settings to use Bora voice input."
                    self.finishCapture(deliverTranscript: false)
                    return
                }
                guard !self.isListening, !self.isStartingCapture else { return }
                self.beginCapture(language: language)
            }
        }

        if #available(iOS 17.0, *) {
            AVAudioApplication.requestRecordPermission(completionHandler: completion)
        } else {
            AVAudioSession.sharedInstance().requestRecordPermission(completion)
        }
    }

    private func beginCapture(language: String) {
        guard !isListening, !isStartingCapture else { return }
        isStartingCapture = true
        defer { isStartingCapture = false }

        captureGeneration += 1
        let generation = captureGeneration

        do {
            let locale = language == "Tamil" ? Locale(identifier: "ta-IN") : Locale(identifier: "en-IN")
            guard let recognizer = SFSpeechRecognizer(locale: locale), recognizer.isAvailable else {
                errorMessage = "Speech recognition is not available for the selected language right now."
                finishCapture(deliverTranscript: false)
                return
            }

            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.playAndRecord, mode: .measurement, options: [.duckOthers, .defaultToSpeaker])
            try session.setActive(true, options: .notifyOthersOnDeactivation)
            audioSessionIsActive = true

            let request = SFSpeechAudioBufferRecognitionRequest()
            request.shouldReportPartialResults = true
            request.requiresOnDeviceRecognition = recognizer.supportsOnDeviceRecognition
            recognitionRequest = request

            let engine = AVAudioEngine()
            audioEngine = engine
            let input = engine.inputNode
            let inputFormat = input.outputFormat(forBus: 0)
            guard inputFormat.channelCount > 0, inputFormat.sampleRate > 0 else {
                throw NSError(
                    domain: "BoraSpeechCapture",
                    code: 1,
                    userInfo: [NSLocalizedDescriptionKey: "The microphone is not available on this device."]
                )
            }

            input.installTap(onBus: 0, bufferSize: 1024, format: inputFormat) { [weak self, weak request] buffer, _ in
                request?.append(buffer)
                guard let channel = buffer.floatChannelData?.pointee else { return }
                let sampleCount = Int(buffer.frameLength)
                guard sampleCount > 0 else { return }

                var energy: Float = 0
                for sampleIndex in 0..<sampleCount {
                    let sample = channel[sampleIndex]
                    energy += sample * sample
                }
                let rms = sqrt(energy / Float(sampleCount))
                let normalizedLevel = min(1.0, max(0.0, Double(rms) * 9.0))

                Task { @MainActor [weak self] in
                    guard let self, generation == self.captureGeneration else { return }
                    let now = Date()
                    if now.timeIntervalSince(self.lastLevelPublishAt) >= 0.065 {
                        self.lastLevelPublishAt = now
                        self.audioLevel = normalizedLevel
                    }
                    if normalizedLevel > 0.075 {
                        self.hasDetectedSpeech = true
                        self.lastVoiceActivityAt = now
                    }
                }
            }

            tapInstalled = true
            engine.prepare()
            try engine.start()
            speechRecognizer = recognizer
            isListening = true
            captureStartedAt = Date()

            // The audio buffer request is streaming. End audio after a spoken pause,
            // then wait briefly for Speech to return its final transcript.
            silenceTimer?.invalidate()
            silenceTimer = Timer.scheduledTimer(withTimeInterval: 0.20, repeats: true) { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.checkForEndOfUtterance(generation: generation)
                }
            }

            recognitionTask = recognizer.recognitionTask(with: request) { [weak self] result, error in
                Task { @MainActor [weak self] in
                    guard let self, generation == self.captureGeneration else { return }
                    if let result {
                        self.transcript = result.bestTranscription.formattedString
                        self.onPartialTranscript?(self.transcript)
                        if result.isFinal {
                            self.finishCapture(deliverTranscript: true)
                            return
                        }
                    }
                    if let error, self.isListening {
                        let detail = error.localizedDescription
                        let hasText = !self.transcript.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                        if !hasText && !self.inputHasEnded && !self.ignoreSilenceTimeout {
                            self.errorMessage = "Voice recognition stopped: \(detail)"
                        }
                        self.finishCapture(deliverTranscript: true)
                    }
                }
            }
        } catch {
            errorMessage = "Couldn't start the microphone: \(error.localizedDescription)"
            finishCapture(deliverTranscript: false)
        }
    }

    private func checkForEndOfUtterance(generation: Int) {
        guard isListening, generation == captureGeneration, !inputHasEnded else { return }
        if hasDetectedSpeech, let lastVoiceActivityAt,
           Date().timeIntervalSince(lastVoiceActivityAt) >= 1.25 {
            endAudioInput(generation: generation)
            return
        }
        if !hasDetectedSpeech, let captureStartedAt,
           Date().timeIntervalSince(captureStartedAt) >= 9 {
            endAudioInput(generation: generation)
            return
        }
        if let captureStartedAt, Date().timeIntervalSince(captureStartedAt) >= 35 {
            endAudioInput(generation: generation)
        }
    }

    private func endAudioInput(generation: Int) {
        guard isListening, generation == captureGeneration, !inputHasEnded else { return }
        inputHasEnded = true
        silenceTimer?.invalidate()
        silenceTimer = nil

        if let engine = audioEngine {
            if tapInstalled {
                engine.inputNode.removeTap(onBus: 0)
                tapInstalled = false
            }
            if engine.isRunning { engine.stop() }
        }
        audioEngine = nil

        recognitionRequest?.endAudio()
        deactivateAudioSession()

        finalizationTimer?.invalidate()
        finalizationTimer = Timer.scheduledTimer(withTimeInterval: 2.2, repeats: false) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, generation == self.captureGeneration else { return }
                self.finishCapture(deliverTranscript: true)
            }
        }
    }

    func stop() {
        permissionGeneration += 1
        isRequestingPermission = false
        isRequestingPermissions = false
        finishCapture(deliverTranscript: false)
    }

    private func deactivateAudioSession() {
        guard audioSessionIsActive else { return }
        do {
            try AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        } catch {
            // An interruption can prevent deactivation; keep the app usable.
        }
        audioSessionIsActive = false
    }

    private func finishCapture(deliverTranscript: Bool) {
        captureGeneration += 1
        silenceTimer?.invalidate()
        silenceTimer = nil
        finalizationTimer?.invalidate()
        finalizationTimer = nil

        if let engine = audioEngine {
            if tapInstalled {
                engine.inputNode.removeTap(onBus: 0)
                tapInstalled = false
            }
            if engine.isRunning { engine.stop() }
        }
        audioEngine = nil

        recognitionRequest?.endAudio()
        recognitionRequest = nil
        recognitionTask?.cancel()
        recognitionTask = nil
        speechRecognizer = nil
        deactivateAudioSession()

        let finalText = transcript.trimmingCharacters(in: .whitespacesAndNewlines)
        let callback = onFinalTranscript
        onFinalTranscript = nil
        onPartialTranscript = nil
        isListening = false
        inputHasEnded = false
        hasDetectedSpeech = false
        captureStartedAt = nil
        lastVoiceActivityAt = nil
        withAnimation(.easeOut(duration: 0.22)) { audioLevel = 0 }

        if Self.activeCapture === self {
            Self.activeCapture = nil
        }
        if deliverTranscript {
            callback?(finalText)
        }
    }
}

// MARK: - Shared speech synthesis with delegate completion

@MainActor
private final class BoraSpeechSpeaker: NSObject, ObservableObject, AVSpeechSynthesizerDelegate {
    private let synthesizer = AVSpeechSynthesizer()
    private var completion: CheckedContinuation<Void, Never>?

    override init() {
        super.init()
        synthesizer.delegate = self
    }

    func stop() {
        synthesizer.stopSpeaking(at: .immediate)
        resumeCompletion()
    }

    func speak(_ text: String, language: String, voiceGender: String, speakingStyle: String) async {
        stop()
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }

        let session = AVAudioSession.sharedInstance()
        try? session.setCategory(.playback, mode: .spokenAudio, options: [.duckOthers])
        try? session.setActive(true)

        let utterance = AVSpeechUtterance(string: trimmed)
        let locale = language == "Tamil" ? "ta-IN" : "en-IN"
        let preferredGender: AVSpeechSynthesisVoiceGender = voiceGender == "Male" ? .male : .female
        let availableVoices = AVSpeechSynthesisVoice.speechVoices().filter { $0.language == locale }
        let matchingGender = availableVoices.filter { $0.gender == preferredGender }
        utterance.voice = matchingGender.first(where: { $0.quality == .premium })
            ?? matchingGender.first(where: { $0.quality == .enhanced })
            ?? matchingGender.first
            ?? availableVoices.first
            ?? AVSpeechSynthesisVoice(language: locale)

        switch speakingStyle {
        case "Tamil conversational":
            utterance.rate = AVSpeechUtteranceDefaultSpeechRate * 0.90
            utterance.pitchMultiplier = 1.04
        case "Calm":
            utterance.rate = AVSpeechUtteranceDefaultSpeechRate * 0.88
            utterance.pitchMultiplier = 0.96
        case "Professional":
            utterance.rate = AVSpeechUtteranceDefaultSpeechRate * 0.96
            utterance.pitchMultiplier = 1.0
        case "Concise":
            utterance.rate = AVSpeechUtteranceDefaultSpeechRate * 1.04
            utterance.pitchMultiplier = 1.0
        default:
            utterance.rate = AVSpeechUtteranceDefaultSpeechRate * 0.94
            utterance.pitchMultiplier = 1.02
        }

        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            completion = continuation
            synthesizer.speak(utterance)
        }
        try? session.setActive(false, options: .notifyOthersOnDeactivation)
    }

    private func resumeCompletion() {
        guard let continuation = completion else { return }
        completion = nil
        continuation.resume()
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        Task { @MainActor in self.resumeCompletion() }
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) {
        Task { @MainActor in self.resumeCompletion() }
    }
}

// MARK: - Bora ambient voice field embedded in the dashboard balance card

struct BoraCardAmbientVoice: View {
    @EnvironmentObject private var store: BudgetStore
    @Environment(\.scenePhase) private var scenePhase
    @StateObject private var speech = BoraSpeechCapture()
    @StateObject private var speaker = BoraSpeechSpeaker()
    @ObservedObject private var model = BoraModelManager.shared
    @AppStorage("bora.voice.wakeWordEnabled") private var wakeWordEnabled = false
    @AppStorage("bora.voice.language") private var language = "English"
    @AppStorage("bora.voice.speakReplies") private var speakReplies = true
    @AppStorage("bora.voice.gender") private var voiceGender = "Female"
    @AppStorage("bora.voice.speakingStyle") private var speakingStyle = "Friendly"
    @AppStorage("bora.voice.manualActivationNonce") private var manualActivationNonce = 0
    @AppStorage("bora.voice.permissionRecovery141Applied") private var permissionRecovery141Applied = false
    @State private var isDashboardVisible = false
    @State private var wakePhraseDetected = false
    @State private var isActive = false
    @State private var listeningGeneration = 0
    @State private var interactionGeneration = 0

    private let cyan = Color(hex: 0x26C8F5)
    private let violet = Color(hex: 0x6954FF)
    private let pink = Color(hex: 0xEA43D5)

    var body: some View {
        GeometryReader { proxy in
            TimelineView(.animation(minimumInterval: 1.0 / 30.0, paused: !isActive)) { timeline in
                let time = timeline.date.timeIntervalSinceReferenceDate
                let level = min(max(speech.audioLevel, 0), 1)
                let speed = 0.24 + level * 1.65
                ZStack {
                    Ellipse()
                        .fill(cyan.opacity(isActive ? 0.34 + level * 0.24 : 0.055))
                        .frame(width: proxy.size.width * 0.57, height: proxy.size.height * 0.88)
                        .blur(radius: isActive ? 34 : 48)
                        .position(
                            x: proxy.size.width * (0.18 + 0.055 * sin(time * speed + 0.2)),
                            y: proxy.size.height * (0.62 + 0.12 * cos(time * speed + 0.4))
                        )
                    Ellipse()
                        .fill(violet.opacity(isActive ? 0.38 + level * 0.25 : 0.075))
                        .frame(width: proxy.size.width * 0.66, height: proxy.size.height * 0.94)
                        .blur(radius: isActive ? 38 : 52)
                        .position(
                            x: proxy.size.width * (0.52 + 0.10 * sin(time * speed * 0.82 + 2.0)),
                            y: proxy.size.height * (0.42 + 0.16 * cos(time * speed + 1.4))
                        )
                    Ellipse()
                        .fill(pink.opacity(isActive ? 0.34 + level * 0.25 : 0.055))
                        .frame(width: proxy.size.width * 0.56, height: proxy.size.height * 0.88)
                        .blur(radius: isActive ? 35 : 48)
                        .position(
                            x: proxy.size.width * (0.84 + 0.06 * sin(time * speed * 0.94 + 4.0)),
                            y: proxy.size.height * (0.62 + 0.13 * cos(time * speed * 0.88 + 3.0))
                        )
                }
                .frame(width: proxy.size.width, height: proxy.size.height)
                .opacity(isActive ? 1 : 0.72)
                .animation(.easeInOut(duration: 0.28), value: isActive)
            }
        }
        .onAppear {
            isDashboardVisible = true

            // Versioned recovery: older builds may have persisted Hey Bora as ON
            // before the corrected privacy descriptions were shipped. Reset that
            // preference once for build 141 before any automatic audio startup.
            if !permissionRecovery141Applied {
                permissionRecovery141Applied = true
                wakeWordEnabled = false
                speech.stop()
            } else {
                armIfEnabled()
            }
        }
        .onDisappear {
            isDashboardVisible = false
            listeningGeneration += 1
            interactionGeneration += 1
            speech.stop()
            speaker.stop()
            isActive = false
            wakePhraseDetected = false
        }
        .onChange(of: wakeWordEnabled) { _, enabled in
            listeningGeneration += 1
            interactionGeneration += 1
            speech.stop()
            speaker.stop()
            wakePhraseDetected = false
            isActive = false

            // Changing the preference in Settings must never start the audio
            // engine underneath that screen. Listening is armed only when the
            // dashboard becomes visible again.
            if !enabled {
                isActive = false
            }
        }
        .onChange(of: language) { _, _ in
            if wakeWordEnabled && isDashboardVisible && scenePhase == .active {
                listeningGeneration += 1
                speech.stop()
                armIfEnabled()
            }
        }
        .onChange(of: scenePhase) { _, phase in
            listeningGeneration += 1
            interactionGeneration += 1
            speech.stop()
            if phase == .active && isDashboardVisible && wakeWordEnabled {
                armIfEnabled()
            } else {
                speaker.stop()
                isActive = false
                wakePhraseDetected = false
            }
        }
        .onChange(of: manualActivationNonce) { _, _ in
            guard isDashboardVisible, scenePhase == .active else { return }
            listeningGeneration += 1
            speech.stop()
            wakePhraseDetected = true
            isActive = true
            listenForCommand(generation: listeningGeneration)
        }
        .onChange(of: speech.errorMessage) { _, error in
            if error != nil {
                // Do not persist a broken Hey Bora state and re-enter a launch crash loop.
                if wakeWordEnabled { wakeWordEnabled = false }
                speech.stop()
                isActive = false
                wakePhraseDetected = false
            }
        }
    }

    private func armIfEnabled() {
        guard wakeWordEnabled, isDashboardVisible, scenePhase == .active, !speech.isListening else { return }
        listeningGeneration += 1
        let generation = listeningGeneration
        speech.start(language: language, ignoreSilenceTimeout: true, onPartial: { partialText in
            guard wakeWordEnabled, isDashboardVisible, scenePhase == .active, generation == listeningGeneration else { return }
            if commandAfterWakePhrase(in: partialText) != nil {
                wakePhraseDetected = true
                isActive = true
            }
        }) { finalText in
            guard wakeWordEnabled, isDashboardVisible, scenePhase == .active, generation == listeningGeneration else { return }
            guard let command = commandAfterWakePhrase(in: finalText) else {
                wakePhraseDetected = false
                isActive = false
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
                    guard generation == listeningGeneration, wakeWordEnabled, isDashboardVisible, scenePhase == .active else { return }
                    armIfEnabled()
                }
                return
            }
            wakePhraseDetected = true
            isActive = true
            if command.isEmpty {
                listenForCommand(generation: generation)
            } else {
                processVoiceQuestion(command)
            }
        }
    }

    private func listenForCommand(generation: Int) {
        guard isDashboardVisible, scenePhase == .active, generation == listeningGeneration else { return }
        speech.start(language: language, ignoreSilenceTimeout: true, onPartial: { partialText in
            guard isDashboardVisible, scenePhase == .active, generation == listeningGeneration else { return }
            if !partialText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                isActive = true
            }
        }) { commandText in
            guard isDashboardVisible, scenePhase == .active, generation == listeningGeneration else { return }
            let command = commandText.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !command.isEmpty else {
                wakePhraseDetected = false
                isActive = false
                if wakeWordEnabled { armIfEnabled() }
                return
            }
            processVoiceQuestion(command)
        }
    }

    private func commandAfterWakePhrase(in text: String) -> String? {
        let phrases = ["hey bora", "hey, bora", "hey borah", "hey, borah", "ஹே போரா", "ஹே போறா"]
        for phrase in phrases {
            if let range = text.range(of: phrase, options: [.caseInsensitive, .diacriticInsensitive]) {
                return String(text[range.upperBound...]).trimmingCharacters(
                    in: .whitespacesAndNewlines.union(.punctuationCharacters)
                )
            }
        }
        return nil
    }

    private func processVoiceQuestion(_ rawText: String) {
        let question = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !question.isEmpty else {
            wakePhraseDetected = false
            isActive = false
            if wakeWordEnabled { armIfEnabled() }
            return
        }

        interactionGeneration += 1
        let generation = interactionGeneration
        speech.stop()
        isActive = true
        appendChatLine(role: "user", text: question)

        Task { @MainActor in
            let answer: String
            let lower = question.lowercased()
            if lower.hasPrefix("remember ") || lower.hasPrefix("remember that ") {
                let prefix = lower.hasPrefix("remember that ") ? 14 : 9
                store.remember(String(question.dropFirst(prefix)))
                answer = language == "Tamil"
                    ? "சரி, அதை Bora-வின் தனிப்பட்ட நினைவகத்தில் சேமித்துவிட்டேன்."
                    : "Got it. I've saved that in Bora's private on-device memory."
            } else if model.isInstalled {
                do {
                    answer = try await model.generate(
                        question: question,
                        financeContext: financeContext(),
                        memories: memoryContext(),
                        responseLanguage: language == "Tamil"
                            ? "Tamil (தமிழ்). Reply fully in Tamil whenever the user's message is Tamil; preserve English technical terms only when necessary."
                            : "English, but mirror Tamil if the user's spoken message is Tamil.",
                        speakingStyle: speakingStyle
                    )
                } catch {
                    answer = localFinanceAnswer(for: question)
                }
            } else {
                answer = localFinanceAnswer(for: question)
            }

            guard generation == interactionGeneration, isDashboardVisible, scenePhase == .active else { return }
            appendChatLine(role: "assistant", text: answer)
            isActive = true
            if speakReplies {
                await speaker.speak(answer, language: language, voiceGender: voiceGender, speakingStyle: speakingStyle)
            } else {
                try? await Task.sleep(for: .seconds(0.8))
            }
            guard generation == interactionGeneration, isDashboardVisible, scenePhase == .active else { return }
            wakePhraseDetected = false
            isActive = false
            if wakeWordEnabled { armIfEnabled() }
        }
    }

    private func financeContext() -> String {
        let categoryLines = store.categories
            .filter { ($0["kind"] as? String ?? "expense") == "expense" }
            .map { category -> String in
                let name = category["name"] as? String ?? "Other"
                let budget = store.budgetAmount(for: category)
                let spent = store.monthEntries
                    .filter { ($0["category"] as? String) == name && ($0["type"] as? String) == "expense" }
                    .reduce(0.0) { $0 + number($1["amount"]) }
                return "\(name): budget \(money(budget)), spent \(money(spent)), remaining \(money(budget - spent))"
            }
        let loanLines = store.loans.map {
            "\(($0["name"] as? String) ?? "Loan"): outstanding \(money(number($0["balance"] ?? $0["amount"]))), monthly EMI \(money(number($0["emi"])))"
        }
        return """
        Selected month: \(store.monthKey)
        Recorded income: \(money(store.recordedIncome))
        Expenses: \(money(store.expenses))
        Savings entries: \(money(store.savings))
        Assets: \(money(store.assetsTotal))
        Liabilities and loans: \(money(store.liabilitiesTotal))
        Budget categories:
        \(categoryLines.joined(separator: "\n"))
        Loans:
        \(loanLines.joined(separator: "\n"))
        Savings goals: \(store.goals.count)
        """
    }

    private func memoryContext() -> String {
        let rows = store.db["boraMemory"] as? [[String: Any]] ?? []
        return rows.suffix(20).compactMap { $0["text"] as? String }.joined(separator: "\n")
    }

    private func appendChatLine(role: String, text: String) {
        var stored = store.db["chatHistory"] as? [[String: Any]] ?? []
        stored.append([
            "id": UUID().uuidString,
            "source": "boraAI",
            "role": role,
            "text": text,
            "date": Date().ISO8601Format()
        ])
        store.db["chatHistory"] = Array(stored.suffix(120))
        store.persist()
    }

    private func localFinanceAnswer(for question: String) -> String {
        let lower = question.lowercased()
        if lower.contains("debt") || lower.contains("loan") || lower.contains("emi") {
            let total = store.loans.reduce(0.0) { $0 + number($1["balance"] ?? $1["amount"]) }
            let emi = store.loans.reduce(0.0) { $0 + number($1["emi"]) }
            if language == "Tamil" {
                return "உங்கள் BORA பதிவுகளில் \(store.loans.count) கடன் / EMI பதிவுகள் உள்ளன. மீதமுள்ள கடன் \(money(total)); மாத EMI மொத்தம் \(money(emi)). இது உங்கள் சாதனத்தில் உள்ள பதிவுகளின் அடிப்படையிலான கணக்கு."
            }
            return "Your BORA records show \(store.loans.count) loan/EMI items, with \(money(total)) outstanding and \(money(emi)) in monthly EMIs. This is a calculation from your on-device data."
        }
        if lower.contains("spend") || lower.contains("expense") || lower.contains("analysis") {
            let top = store.categories.filter { ($0["kind"] as? String ?? "expense") == "expense" }.map { item -> (String, Double) in
                let name = item["name"] as? String ?? "Other"
                let amount = store.monthEntries.filter { ($0["category"] as? String) == name && ($0["type"] as? String) == "expense" }
                    .reduce(0.0) { $0 + number($1["amount"]) }
                return (name, amount)
            }.filter { $0.1 > 0 }.sorted { $0.1 > $1.1 }.prefix(4)
            let listing = top.map { "\($0.0): \(money($0.1))" }.joined(separator: "\n")
            if language == "Tamil" {
                return "\(store.monthKey) மாதத்திற்கான பதிவான செலவு \(money(store.expenses)); பதிவான வருமானம் \(money(store.recordedIncome)).\nமுக்கிய செலவு வகைகள்:\n\(listing.isEmpty ? "இன்னும் செலவுகள் பதிவு செய்யப்படவில்லை." : listing)\n\nஇது உங்கள் சாதனத்தில் உள்ள BORA தரவின் சுருக்கம்."
            }
            return "For \(store.monthKey), recorded expenses are \(money(store.expenses)) and recorded income is \(money(store.recordedIncome)).\nTop categories:\n\(listing.isEmpty ? "No category expenses recorded yet." : listing)\n\nThis is a summary from your on-device BORA data."
        }
        if lower.contains("save") || lower.contains("plan") || lower.contains("budget") {
            let remaining = store.recordedIncome - store.expenses - store.savings
            if language == "Tamil" {
                return "\(store.monthKey) மாதத்தில் பதிவான வருமானம் \(money(store.recordedIncome)), செலவுகள் \(money(store.expenses)), சேமிப்பு பதிவுகள் \(money(store.savings)). பதிவுகளின் அடிப்படையிலான மீதித் தொகை \(money(remaining)). புதிய செலவுகளைத் திட்டமிடும் முன் ஒவ்வொரு வகையின் மீதமுள்ள பட்ஜெட்டையும் சரிபார்க்கவும்."
            }
            return "For \(store.monthKey), recorded income is \(money(store.recordedIncome)), expenses are \(money(store.expenses)), and savings entries are \(money(store.savings)). The recorded balance is \(money(remaining)). Check each category's remaining budget before planning new spending."
        }
        return language == "Tamil"
            ? "உங்கள் BORA தரவிலிருந்து செலவு, பட்ஜெட், சேமிப்பு மற்றும் EMI பற்றிய அடிப்படை கணக்குகளைச் சொல்ல முடியும். என்ன தெரிந்துகொள்ள வேண்டும்?"
            : "I can calculate summaries from your on-device BORA data. Ask about spending, your budget, savings, or EMIs."
    }

}

// MARK: - Bora voice and activation settings

struct BoraVoiceSettingsScreen: View {
    @AppStorage("bora.voice.speakReplies") private var speakReplies = true
    @AppStorage("bora.voice.language") private var language = "English"
    @AppStorage("bora.voice.gender") private var voiceGender = "Female"
    @AppStorage("bora.voice.speakingStyle") private var speakingStyle = "Friendly"
    @AppStorage("bora.voice.wakeWordEnabled") private var wakeWordEnabled = false

    @Environment(\.scenePhase) private var scenePhase
    @State private var speechAuthorization: SFSpeechRecognizerAuthorizationStatus = .notDetermined
    @State private var speechStatusText = "Not requested"
    @State private var microphoneGranted = false
    @State private var microphoneStatusText = "Not requested"
    @State private var isRequestingPermissions = false
    @State private var permissionMessage = ""

    private var hasRequiredUsageDescriptions: Bool {
        let info = Bundle.main.infoDictionary ?? [:]
        let microphoneDescription = (info["NSMicrophoneUsageDescription"] as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let speechDescription = (info["NSSpeechRecognitionUsageDescription"] as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return !microphoneDescription.isEmpty && !speechDescription.isEmpty
    }

    private var shouldOfferOpenSettings: Bool {
        speechAuthorization == .denied ||
        speechAuthorization == .restricted ||
        microphoneStatusText == "Denied"
    }

    var body: some View {
        ScrollView(showsIndicators: false) {
            VStack(alignment: .leading, spacing: 14) {
                VStack(alignment: .leading, spacing: 8) {
                    Label("HEY BORA", systemImage: "waveform")
                        .font(.system(size: 12, weight: .bold))
                        .foregroundStyle(AppPalette.lavender)

                    Toggle("Enable Hey Bora", isOn: Binding(
                        get: { wakeWordEnabled },
                        set: { requestedValue in
                            if requestedValue {
                                Task { await requestPermissionsAndEnable() }
                            } else {
                                wakeWordEnabled = false
                                permissionMessage = "Hey Bora is turned off."
                            }
                        }
                    ))
                    .font(.system(size: 14, weight: .semibold))
                    .tint(AppPalette.purple)
                    .disabled(isRequestingPermissions)

                    if isRequestingPermissions {
                        HStack(spacing: 8) {
                            ProgressView().tint(AppPalette.lavender)
                            Text("Requesting iPhone permissions…")
                                .font(.system(size: 10, weight: .medium))
                                .foregroundStyle(AppPalette.muted)
                        }
                    } else {
                        Text("When you enable this, iPhone will ask for Speech Recognition and Microphone access. Hey Bora listens only while the dashboard is visible. Hold the Remaining Balance card to start voice manually.")
                            .font(.system(size: 11))
                            .foregroundStyle(AppPalette.muted)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .padding(15)
                .background(AppPalette.card, in: RoundedRectangle(cornerRadius: 18))
                .overlay(RoundedRectangle(cornerRadius: 18).stroke(AppPalette.stroke, lineWidth: 1))

                VStack(alignment: .leading, spacing: 12) {
                    Text("IPHONE PERMISSIONS")
                        .font(.system(size: 11, weight: .bold))
                        .foregroundStyle(AppPalette.lavender)

                    permissionRow(
                        title: "Speech Recognition",
                        subtitle: "Recognise the Hey Bora phrase and transcribe commands",
                        status: speechStatusText,
                        granted: speechAuthorization == .authorized,
                        symbol: "waveform"
                    )
                    Divider().overlay(AppPalette.stroke).padding(.leading, 42)
                    permissionRow(
                        title: "Microphone",
                        subtitle: "Capture your spoken commands",
                        status: microphoneStatusText,
                        granted: microphoneGranted,
                        symbol: "mic"
                    )

                    if !permissionMessage.isEmpty {
                        Text(permissionMessage)
                            .font(.system(size: 10, weight: .medium))
                            .foregroundStyle(shouldOfferOpenSettings ? AppPalette.pink : AppPalette.muted)
                            .fixedSize(horizontal: false, vertical: true)
                    }

                    if shouldOfferOpenSettings {
                        Button(action: openBORASettings) {
                            Label("Open BORA in iPhone Settings", systemImage: "gearshape")
                                .font(.system(size: 11, weight: .bold))
                                .foregroundStyle(AppPalette.lavender)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 11)
                                .background(AppPalette.purple.opacity(0.12), in: Capsule())
                        }
                        .buttonStyle(.plain)
                    }

                    Text("To change access later, open iPhone Settings → Privacy & Security → Microphone or Speech Recognition. BORA can also open its app settings page, but iOS controls where each privacy switch appears.")
                        .font(.system(size: 10))
                        .foregroundStyle(AppPalette.muted)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(15)
                .background(AppPalette.card, in: RoundedRectangle(cornerRadius: 18))
                .overlay(RoundedRectangle(cornerRadius: 18).stroke(AppPalette.stroke, lineWidth: 1))

                VStack(alignment: .leading, spacing: 13) {
                    Text("VOICE PREFERENCES")
                        .font(.system(size: 11, weight: .bold))
                        .foregroundStyle(AppPalette.lavender)

                    Toggle("Speak replies aloud", isOn: $speakReplies)
                        .font(.system(size: 13, weight: .medium))
                        .tint(AppPalette.purple)

                    Divider().overlay(AppPalette.stroke)

                    Picker("Response language", selection: $language) {
                        Text("English").tag("English")
                        Text("Tamil").tag("Tamil")
                    }
                    .font(.system(size: 13, weight: .medium))
                    .tint(AppPalette.lavender)

                    Divider().overlay(AppPalette.stroke)

                    Picker("Voice", selection: $voiceGender) {
                        Text("Female").tag("Female")
                        Text("Male").tag("Male")
                    }
                    .font(.system(size: 13, weight: .medium))
                    .tint(AppPalette.lavender)

                    Divider().overlay(AppPalette.stroke)

                    Picker("Speaking style", selection: $speakingStyle) {
                        Text("Friendly").tag("Friendly")
                        Text("Professional").tag("Professional")
                        Text("Concise").tag("Concise")
                    }
                    .font(.system(size: 13, weight: .medium))
                    .tint(AppPalette.lavender)
                }
                .padding(15)
                .background(AppPalette.card, in: RoundedRectangle(cornerRadius: 18))
                .overlay(RoundedRectangle(cornerRadius: 18).stroke(AppPalette.stroke, lineWidth: 1))
            }
            .padding(16)
        }
        .background(AppPalette.background)
        .navigationTitle("Bora Settings")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { refreshPermissionStatus() }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { refreshPermissionStatus() }
        }
    }

    private func permissionRow(
        title: String,
        subtitle: String,
        status: String,
        granted: Bool,
        symbol: String
    ) -> some View {
        HStack(spacing: 10) {
            Image(systemName: symbol)
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(AppPalette.lavender)
                .frame(width: 30)
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.system(size: 12, weight: .semibold))
                Text(subtitle).font(.system(size: 10)).foregroundStyle(AppPalette.muted)
            }
            Spacer(minLength: 8)
            Text(status)
                .font(.system(size: 10, weight: .bold))
                .foregroundStyle(granted ? AppPalette.green : AppPalette.muted)
        }
        .padding(.vertical, 5)
    }

    private func refreshPermissionStatus() {
        speechAuthorization = SFSpeechRecognizer.authorizationStatus()
        speechStatusText = speechStatusDescription(speechAuthorization)

        if #available(iOS 17.0, *) {
            let permission = AVAudioApplication.shared.recordPermission
            microphoneGranted = permission == .granted
            switch permission {
            case .granted: microphoneStatusText = "Allowed"
            case .denied: microphoneStatusText = "Denied"
            case .undetermined: microphoneStatusText = "Not requested"
            @unknown default: microphoneStatusText = "Unavailable"
            }
        } else {
            let permission = AVAudioSession.sharedInstance().recordPermission
            microphoneGranted = permission == .granted
            switch permission {
            case .granted: microphoneStatusText = "Allowed"
            case .denied: microphoneStatusText = "Denied"
            case .undetermined: microphoneStatusText = "Not requested"
            @unknown default: microphoneStatusText = "Unavailable"
            }
        }
    }

    private func speechStatusDescription(_ status: SFSpeechRecognizerAuthorizationStatus) -> String {
        switch status {
        case .authorized: "Allowed"
        case .denied: "Denied"
        case .restricted: "Restricted"
        case .notDetermined: "Not requested"
        @unknown default: "Unavailable"
        }
    }

    private func requestSpeechPermission() async -> SFSpeechRecognizerAuthorizationStatus {
        let current = SFSpeechRecognizer.authorizationStatus()
        guard current == .notDetermined else { return current }

        return await withCheckedContinuation { continuation in
            SFSpeechRecognizer.requestAuthorization { status in
                continuation.resume(returning: status)
            }
        }
    }

    private func requestMicrophonePermission() async -> Bool {
        if #available(iOS 17.0, *) {
            let current = AVAudioApplication.shared.recordPermission
            guard current == .undetermined else { return current == .granted }
            return await AVAudioApplication.requestRecordPermission()
        } else {
            let current = AVAudioSession.sharedInstance().recordPermission
            guard current == .undetermined else { return current == .granted }
            return await withCheckedContinuation { continuation in
                AVAudioSession.sharedInstance().requestRecordPermission { granted in
                    continuation.resume(returning: granted)
                }
            }
        }
    }

    @MainActor
    private func requestPermissionsAndEnable() async {
        guard !isRequestingPermissions else { return }
        isRequestingPermissions = true
        permissionMessage = ""
        defer {
            isRequestingPermissions = false
            refreshPermissionStatus()
        }

        guard hasRequiredUsageDescriptions else {
            wakeWordEnabled = false
            permissionMessage = "This installed BORA build is missing the microphone or speech permission descriptions. Install the corrected build before enabling Hey Bora."
            return
        }

        let speechStatus = await requestSpeechPermission()
        speechAuthorization = speechStatus

        // Request microphone permission as well, even if Speech Recognition was
        // previously denied, so iOS can present and register both permissions.
        let microphoneIsGranted = await requestMicrophonePermission()
        microphoneGranted = microphoneIsGranted

        guard speechStatus == .authorized && microphoneIsGranted else {
            wakeWordEnabled = false
            permissionMessage = "Both permissions are required. Allow Speech Recognition and Microphone for BORA in iPhone Settings, then try again."
            return
        }

        wakeWordEnabled = true
        permissionMessage = "Both permissions are allowed. Return to the dashboard to use Hey Bora."
    }

    private func openBORASettings() {
        guard let url = URL(string: UIApplication.openSettingsURLString) else { return }
        UIApplication.shared.open(url)
    }
}

// MARK: - Bora AI chat and animated orb

private enum BoraOrbMode: String {
    case idle = "Ready"
    case listening = "Listening…"
    case thinking = "Thinking…"
    case speaking = "Speaking…"
}

private struct BoraChatLine: Identifiable {
    let id: String
    let role: String
    let text: String
}

struct BoraAIChatScreen: View {
    @EnvironmentObject private var store: BudgetStore
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @ObservedObject private var model = BoraModelManager.shared
    @StateObject private var speech = BoraSpeechCapture()
    @State private var lines: [BoraChatLine] = []
    @State private var draft = ""
    @State private var mode: BoraOrbMode = .idle

    @AppStorage("bora.voice.speakReplies") private var voiceEnabled = true
    @AppStorage("bora.voice.language") private var language = "English"
    @AppStorage("bora.voice.gender") private var voiceGender = "Female"
    @AppStorage("bora.voice.speakingStyle") private var speakingStyle = "Friendly"
    @AppStorage("bora.voice.wakeWordEnabled") private var wakeWordEnabled = false
    @State private var showModelSettings = false
    @State private var showVoiceSettings = false
    @StateObject private var speaker = BoraSpeechSpeaker()
    @State private var sendTask: Task<Void, Never>?
    @State private var isScreenVisible = false
    @FocusState private var inputFocused: Bool

    private let suggestions = ["Plan my budget", "Analyze my spending", "Save more money", "Clear my debts"]

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Image(systemName: "square.stack.3d.up.fill")
                    .font(.system(size: 17, weight: .bold))
                    .foregroundStyle(AppPalette.lavender)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Bora AI").font(.system(size: 15, weight: .bold))
                    Text("Your personal finance assistant").font(.system(size: 10)).foregroundStyle(AppPalette.muted)
                }
                Spacer()
                Button { showVoiceSettings = true } label: {
                    Image(systemName: "waveform").font(.system(size: 17)).foregroundStyle(AppPalette.lavender)
                        .frame(width: 38, height: 38).background(AppPalette.card, in: Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Bora voice settings")
                Button { showModelSettings = true } label: {
                    Image(systemName: "cpu").font(.system(size: 16)).foregroundStyle(AppPalette.lavender)
                        .frame(width: 38, height: 38).background(AppPalette.card, in: Circle())
                }
            }
            .padding(.horizontal, 16).padding(.vertical, 10)

            VStack(spacing: 5) {
                Button {
                    UIImpactFeedbackGenerator(style: .soft).impactOccurred()
                    AudioServicesPlaySystemSound(1104)
                    if speech.isListening || speech.isRequestingPermissions {
                        speech.stop()
                        mode = .idle
                    } else {
                        speech.errorMessage = nil
                        mode = .listening
                        speech.start(language: language) { text in
                            let clean = text.trimmingCharacters(in: .whitespacesAndNewlines)
                            if !clean.isEmpty {
                                draft = clean
                                send(clean)
                            } else if mode == .listening {
                                mode = .idle
                            }
                        }
                    }
                } label: {
                    BoraAnimatedOrb(mode: mode, voiceLevel: speech.audioLevel)
                }
                .buttonStyle(.plain)
                Text(mode.rawValue)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(AppPalette.lavender)
                BoraWaveform(active: mode != .idle)
                    .frame(height: 24)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 6)

            if !model.isInstalled {
                HStack(spacing: 8) {
                    Image(systemName: "cpu").foregroundStyle(AppPalette.lavender)
                    Text("Bora is ready · Optional local AI model adds advanced offline responses")
                        .font(.system(size: 10, weight: .medium)).foregroundStyle(AppPalette.muted)
                    Spacer()
                    Button("Get model") { showModelSettings = true }
                        .font(.system(size: 10, weight: .bold)).foregroundStyle(AppPalette.lavender)
                }
                .padding(.horizontal, 13).padding(.vertical, 9)
                .background(AppPalette.card, in: Capsule())
                .padding(.horizontal, 14).padding(.bottom, 7)
            } else {
                HStack(spacing: 6) {
                    Circle().fill(AppPalette.green).frame(width: 6, height: 6)
                    Text("Gemma 3 1B · Running on this iPhone · Offline")
                        .font(.system(size: 10, weight: .medium)).foregroundStyle(AppPalette.green)
                }
                .padding(.bottom, 7)
            }

            ScrollViewReader { proxy in
                ScrollView(showsIndicators: false) {
                    VStack(alignment: .leading, spacing: 11) {
                        if lines.isEmpty {
                            VStack(alignment: .leading, spacing: 9) {
                                Text("Hey there! 👋").font(.system(size: 18, weight: .bold))
                                Text("I'm Bora, your private finance assistant. Ask about your budget, spending, savings or EMIs.")
                                    .font(.system(size: 12)).foregroundStyle(AppPalette.muted)
                                LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 8) {
                                    ForEach(suggestions, id: \.self) { item in
                                        Button { send(item) } label: {
                                            HStack(spacing: 6) {
                                                Image(systemName: suggestionIcon(item)).font(.system(size: 11))
                                                Text(item).font(.system(size: 10, weight: .semibold))
                                                Spacer(minLength: 0)
                                            }
                                            .padding(.horizontal, 10).padding(.vertical, 11)
                                            .foregroundStyle(AppPalette.lavender)
                                            .background(AppPalette.card, in: Capsule())
                                            .overlay(Capsule().stroke(AppPalette.stroke, lineWidth: 1))
                                        }
                                        .buttonStyle(.plain)
                                    }
                                }
                            }
                            .padding(13).nativeCard()
                        }

                        ForEach(lines) { line in
                            HStack(alignment: .top, spacing: 8) {
                                if line.role == "assistant" {
                                    Image(systemName: "square.stack.3d.up.fill")
                                        .font(.system(size: 13, weight: .bold))
                                        .foregroundStyle(AppPalette.lavender)
                                        .frame(width: 28, height: 28)
                                        .background(AppPalette.purple.opacity(0.2), in: Circle())
                                } else {
                                    Spacer(minLength: 34)
                                }
                                Text(line.text)
                                    .font(.system(size: 12))
                                    .foregroundStyle(AppPalette.text)
                                    .textSelection(.enabled)
                                    .padding(12)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .background(line.role == "user" ? AppPalette.purple.opacity(0.24) : AppPalette.card,
                                                in: RoundedRectangle(cornerRadius: 16))
                                    .overlay(RoundedRectangle(cornerRadius: 16).stroke(AppPalette.stroke, lineWidth: 1))
                                if line.role == "user" {
                                    Image(systemName: "person.fill")
                                        .font(.system(size: 12))
                                        .foregroundStyle(AppPalette.lavender)
                                        .frame(width: 28, height: 28)
                                        .background(AppPalette.purple.opacity(0.2), in: Circle())
                                }
                            }
                            .id(line.id)
                        }
                    }
                    .padding(.horizontal, 14).padding(.vertical, 8)
                }
                .onChange(of: lines.count) { _, _ in
                    if let last = lines.last { withAnimation(.easeOut(duration: 0.2)) { proxy.scrollTo(last.id, anchor: .bottom) } }
                }
            }

            if let error = speech.errorMessage {
                Text(error).font(.system(size: 10)).foregroundStyle(AppPalette.pink)
                    .padding(.horizontal, 14).padding(.bottom, 5)
            }

            HStack(spacing: 9) {
                TextField("Ask Bora AI…", text: $draft, axis: .vertical)
                    .font(.system(size: 13))
                    .lineLimit(1...4)
                    .focused($inputFocused)
                    .padding(.horizontal, 14).padding(.vertical, 10)
                    .background(AppPalette.card, in: Capsule())
                    .overlay(Capsule().stroke(AppPalette.stroke, lineWidth: 1))
                    .onSubmit { sendDraft() }
                Button {
                    if speech.isListening || speech.isRequestingPermissions {
                        speech.stop()
                        mode = .idle
                    } else {
                        inputFocused = false
                        speech.errorMessage = nil
                        mode = .listening
                        speech.start(language: language) { text in
                            let clean = text.trimmingCharacters(in: .whitespacesAndNewlines)
                            if !clean.isEmpty {
                                draft = clean
                                send(clean)
                            } else if mode == .listening {
                                mode = .idle
                            }
                        }
                    }
                } label: {
                    Image(systemName: speech.isListening ? "stop.fill" : "mic.fill")
                        .font(.system(size: 15, weight: .bold))
                        .foregroundStyle(.white)
                        .frame(width: 42, height: 42)
                        .background(speech.isListening ? AppPalette.pink : AppPalette.purple, in: Circle())
                }
                .buttonStyle(.plain)
                Button(action: sendDraft) {
                    Image(systemName: "arrow.up")
                        .font(.system(size: 16, weight: .bold))
                        .foregroundStyle(.white)
                        .frame(width: 42, height: 42)
                        .background(LinearGradient(colors: [AppPalette.purple, AppPalette.pink], startPoint: .topLeading, endPoint: .bottomTrailing), in: Circle())
                }
                .buttonStyle(.plain)
                .disabled(draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || mode == .thinking)
            }
            .padding(.horizontal, 13).padding(.vertical, 10)
            .background(AppPalette.background)
        }
        .background(AppPalette.background.ignoresSafeArea())
        .navigationTitle("Bora AI")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            isScreenVisible = true
            loadHistory()
        }
        .onDisappear {
            isScreenVisible = false
            sendTask?.cancel()
            sendTask = nil
            speech.stop()
            speaker.stop()
            mode = .idle
        }
        .sheet(isPresented: $showModelSettings) {
            NavigationStack {
                BoraModelSettingsScreen()
            }
            .presentationDetents([.large])
            .presentationDragIndicator(.visible)
            .presentationBackground(AppPalette.background)
        }
        .sheet(isPresented: $showVoiceSettings) {
            NavigationStack {
                BoraVoiceSettingsScreen()
            }
            .presentationDetents([.large])
            .presentationDragIndicator(.visible)
            .presentationBackground(AppPalette.background)
        }
        .onChange(of: wakeWordEnabled) { _, enabled in
            if !enabled {
                speech.stop()
                if mode == .listening { mode = .idle }
            }
        }
        .onChange(of: showVoiceSettings) { _, showing in
            if showing {
                speech.stop()
                if mode == .listening { mode = .idle }
            }
        }
        .onChange(of: showModelSettings) { _, showing in
            if showing {
                speech.stop()
                if mode == .listening { mode = .idle }
            }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase != .active {
                sendTask?.cancel()
                sendTask = nil
                speech.stop()
                speaker.stop()
                mode = .idle
            }
        }
        .onChange(of: speech.isListening) { _, listening in
            if listening { mode = .listening }
            else if mode == .listening { mode = .idle }
        }
        .onChange(of: speech.errorMessage) { _, error in
            if error != nil, mode == .listening { mode = .idle }
        }
    }

    private func sendDraft() {
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        draft = ""
        inputFocused = false
        send(text)
    }

    private func send(_ rawText: String) {
        let question = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !question.isEmpty, mode != .thinking else { return }
        draft = ""
        appendLine(role: "user", text: question)
        mode = .thinking
        UIImpactFeedbackGenerator(style: .soft).impactOccurred()
        AudioServicesPlaySystemSound(1104)

        sendTask?.cancel()
        sendTask = Task { @MainActor in
            let answer: String
            let lower = question.lowercased()
            if lower.hasPrefix("remember ") || lower.hasPrefix("remember that ") {
                let prefix = lower.hasPrefix("remember that ") ? 14 : 9
                store.remember(String(question.dropFirst(prefix)))
                answer = "Got it. I've saved that in Bora's private on-device memory."
            } else if model.isInstalled {
                do {
                    answer = try await model.generate(
                        question: question,
                        financeContext: financeContext(),
                        memories: memoryContext(),
                        responseLanguage: language == "Tamil" ? "Tamil (தமிழ்). Reply fully in Tamil whenever the user's message is Tamil; preserve English technical terms only when necessary." : "English, but mirror Tamil if the user's spoken message is Tamil.",
                        speakingStyle: speakingStyle
                    )
                } catch {
                    answer = localFinanceAnswer(for: question)
                }
            } else {
                answer = localFinanceAnswer(for: question)
            }

            guard !Task.isCancelled, isScreenVisible, scenePhase == .active else { return }
            appendLine(role: "assistant", text: answer)
            mode = .speaking
            if voiceEnabled {
                await speaker.speak(answer, language: language, voiceGender: voiceGender, speakingStyle: speakingStyle)
            } else {
                try? await Task.sleep(for: .seconds(0.8))
            }
            if mode == .speaking { mode = .idle }
        }
    }

    private func loadHistory() {
        let stored = store.db["chatHistory"] as? [[String: Any]] ?? []
        lines = stored.filter { ($0["source"] as? String) == "boraAI" }.suffix(60).map {
            BoraChatLine(id: $0["id"] as? String ?? UUID().uuidString,
                         role: $0["role"] as? String ?? "assistant",
                         text: $0["text"] as? String ?? "")
        }
    }

    private func appendLine(role: String, text: String) {
        lines.append(BoraChatLine(id: UUID().uuidString, role: role, text: text))
        var stored = store.db["chatHistory"] as? [[String: Any]] ?? []
        stored.append(["id": lines.last!.id, "source": "boraAI", "role": role, "text": text, "date": Date().ISO8601Format()])
        store.db["chatHistory"] = Array(stored.suffix(120))
        store.persist()
    }

    private func financeContext() -> String {
        let month = store.monthKey
        let categoryLines = store.categories.filter { ($0["kind"] as? String ?? "expense") == "expense" }.map { category -> String in
            let name = category["name"] as? String ?? "Other"
            let budget = store.budgetAmount(for: category)
            let spent = store.monthEntries.filter { ($0["category"] as? String) == name && ($0["type"] as? String) == "expense" }
                .reduce(0.0) { $0 + number($1["amount"]) }
            return "\(name): budget \(money(budget)), spent \(money(spent)), remaining \(money(budget - spent))"
        }
        let loanLines = store.loans.map {
            "\(($0["name"] as? String) ?? "Loan"): outstanding \(money(number($0["balance"] ?? $0["amount"]))), monthly EMI \(money(number($0["emi"])))"
        }
        return """
        Selected month: \(month)
        Recorded income: \(money(store.recordedIncome))
        Expenses: \(money(store.expenses))
        Savings entries: \(money(store.savings))
        Assets: \(money(store.assetsTotal))
        Liabilities and loans: \(money(store.liabilitiesTotal))
        Budget categories:
        \(categoryLines.joined(separator: "\n"))
        Loans:
        \(loanLines.joined(separator: "\n"))
        Savings goals: \(store.goals.count)
        """
    }

    private func memoryContext() -> String {
        let rows = store.db["boraMemory"] as? [[String: Any]] ?? []
        return rows.suffix(20).compactMap { $0["text"] as? String }.joined(separator: "\n")
    }

    private func localFinanceAnswer(for question: String) -> String {
        let lower = question.lowercased()
        if lower.contains("debt") || lower.contains("loan") || lower.contains("emi") {
            let total = store.loans.reduce(0.0) { $0 + number($1["balance"] ?? $1["amount"]) }
            let emi = store.loans.reduce(0.0) { $0 + number($1["emi"]) }
            if language == "Tamil" {
                return "உங்கள் BORA பதிவுகளில் \(store.loans.count) கடன் / EMI பதிவுகள் உள்ளன. மீதமுள்ள கடன் \(money(total)); மாத EMI மொத்தம் \(money(emi)). இது உங்கள் சாதனத்தில் உள்ள பதிவுகளின் அடிப்படையிலான கணக்கு."
            }
            return "Your BORA records show \(store.loans.count) loan/EMI items, with \(money(total)) outstanding and \(money(emi)) in monthly EMIs. This is a calculation from your on-device data."
        }
        if lower.contains("spend") || lower.contains("expense") || lower.contains("analysis") {
            let top = store.categories.filter { ($0["kind"] as? String ?? "expense") == "expense" }.map { item -> (String, Double) in
                let name = item["name"] as? String ?? "Other"
                let amount = store.monthEntries.filter { ($0["category"] as? String) == name && ($0["type"] as? String) == "expense" }
                    .reduce(0.0) { $0 + number($1["amount"]) }
                return (name, amount)
            }.filter { $0.1 > 0 }.sorted { $0.1 > $1.1 }.prefix(4)
            let listing = top.map { "\($0.0): \(money($0.1))" }.joined(separator: "\n")
            if language == "Tamil" {
                return "\(store.monthKey) மாதத்திற்கான பதிவான செலவு \(money(store.expenses)); பதிவான வருமானம் \(money(store.recordedIncome)).\nமுக்கிய செலவு வகைகள்:\n\(listing.isEmpty ? "இன்னும் செலவுகள் பதிவு செய்யப்படவில்லை." : listing)\n\nஇது உங்கள் சாதனத்தில் உள்ள BORA தரவின் சுருக்கம்."
            }
            return "For \(store.monthKey), recorded expenses are \(money(store.expenses)) and recorded income is \(money(store.recordedIncome)).\nTop categories:\n\(listing.isEmpty ? "No category expenses recorded yet." : listing)\n\nThis is a summary from your on-device BORA data."
        }
        if lower.contains("save") || lower.contains("plan") || lower.contains("budget") {
            let remaining = store.recordedIncome - store.expenses - store.savings
            if language == "Tamil" {
                return "\(store.monthKey) மாதத்தில் பதிவான வருமானம் \(money(store.recordedIncome)), செலவுகள் \(money(store.expenses)), சேமிப்பு பதிவுகள் \(money(store.savings)). பதிவுகளின் அடிப்படையிலான மீதித் தொகை \(money(remaining)). புதிய செலவுகளைத் திட்டமிடும் முன் ஒவ்வொரு வகையின் மீதமுள்ள பட்ஜெட்டையும் சரிபார்க்கவும்."
            }
            return "For \(store.monthKey), recorded income is \(money(store.recordedIncome)), expenses are \(money(store.expenses)), and savings entries are \(money(store.savings)). The recorded balance is \(money(remaining)). Check each category's remaining budget before planning new spending."
        }
        return language == "Tamil"
            ? "உங்கள் BORA தரவிலிருந்து செலவு, பட்ஜெட், சேமிப்பு மற்றும் EMI பற்றிய அடிப்படை கணக்குகளைச் சொல்ல முடியும். என்ன தெரிந்துகொள்ள வேண்டும்?"
            : "I can calculate summaries from your on-device BORA data. Ask about spending, your budget, savings, or EMIs."
    }

    private func suggestionIcon(_ title: String) -> String {
        if title.contains("Plan") { return "calendar" }
        if title.contains("Analyze") { return "chart.pie.fill" }
        if title.contains("Save") { return "sparkles" }
        return "creditcard"
    }

}

private struct BoraAnimatedOrb: View {
    let mode: BoraOrbMode
    var voiceLevel: Double = 0

    @State private var rotates = false
    @State private var pulses = false

    private let activeColours = [
        Color(hex: 0x26C8F5),
        Color(hex: 0x6954FF),
        Color(hex: 0xEA43D5)
    ]

    private var isActive: Bool { mode != .idle }
    private var pulseDuration: Double {
        switch mode {
        case .thinking: 0.72
        case .speaking: 0.48
        case .listening: voiceLevel > 0.12 ? 0.42 : 0.95
        case .idle: 2.25
        }
    }

    private var orbGlow: some View {
        Circle()
            .fill(
                RadialGradient(
                    colors: isActive
                        ? [Color(hex: 0x26C8F5).opacity(0.34), Color(hex: 0x6954FF).opacity(0.22), Color(hex: 0xEA43D5).opacity(0.15), .clear]
                        : [Color(hex: 0x6954FF).opacity(0.28), Color(hex: 0x6954FF).opacity(0.08), .clear],
                    center: .center,
                    startRadius: 14,
                    endRadius: 100
                )
            )
            .frame(width: 205, height: 205)
            .blur(radius: 12)
            .scaleEffect(pulses ? 1.08 : 0.91)
    }

    private var orbitRings: some View {
        ForEach(0..<3, id: \.self) { index in
            Circle()
                .trim(from: index == 0 ? 0.03 : 0.22, to: index == 1 ? 0.78 : 0.94)
                .stroke(
                    AngularGradient(
                        colors: isActive
                            ? [activeColours[0], activeColours[1], activeColours[2], activeColours[0]]
                            : [Color(hex: 0x76619A), Color(hex: 0x76619A), Color(hex: 0x76619A)],
                        center: .center
                    ),
                    style: StrokeStyle(lineWidth: index == 0 ? 3.4 : 1.5, lineCap: .round)
                )
                .frame(width: CGFloat(138 - index * 16), height: CGFloat(138 - index * 16))
                .rotationEffect(.degrees(rotates ? Double(360 + index * 60) : Double(index * 60)))
                .opacity(isActive ? 0.92 : 0.30)
                .blur(radius: index == 0 ? 0 : 0.4)
                .shadow(color: (isActive ? activeColours[index] : Color(hex: 0x76619A)).opacity(0.62), radius: 9)
        }
    }

    private var movingNodes: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30.0, paused: !isActive)) { timeline in
            let time = timeline.date.timeIntervalSinceReferenceDate
            let level = min(max(voiceLevel, 0), 1)
            let pace = mode == .listening ? 1.25 + level * 5.0 : mode == .speaking ? 2.25 : mode == .thinking ? 1.0 : 0.5

            ForEach(0..<3, id: \.self) { index in
                let phase = Double(index) * (2.0 * Double.pi / 3.0)
                let angle = phase + sin(time * pace + Double(index) * 1.8) * 0.72 + time * (mode == .speaking ? 0.24 : 0.10)
                let radius = 62.0 + level * 20.0 + sin(time * pace * 0.8 + Double(index)) * 7.0
                Circle()
                    .fill(activeColours[index])
                    .frame(width: 9 + CGFloat(level) * 8, height: 9 + CGFloat(level) * 8)
                    .shadow(color: activeColours[index].opacity(0.92), radius: 12 + CGFloat(level) * 5)
                    .offset(x: CGFloat(cos(angle) * radius), y: CGFloat(sin(angle) * radius))
                    .opacity(isActive ? 1 : 0)
            }
        }
    }

    private var orbCore: some View {
        Circle()
            .fill(
                RadialGradient(
                    colors: isActive
                        ? [Color(hex: 0xC5A6FF), Color(hex: 0x563091), Color(hex: 0x10091E)]
                        : [Color(hex: 0xA78BDA), Color(hex: 0x49306F), Color(hex: 0x10091E)],
                    center: .init(x: 0.34, y: 0.28),
                    startRadius: 4,
                    endRadius: 75
                )
            )
            .frame(width: 104, height: 104)
            .overlay { Circle().stroke(.white.opacity(0.45), lineWidth: 1) }
            .shadow(color: Color(hex: 0x6954FF).opacity(0.72), radius: 18)
            .scaleEffect(pulses ? 1.045 + CGFloat(voiceLevel) * 0.025 : 0.96)
    }

    private var orbSymbol: some View {
        Image(systemName: mode == .listening ? "waveform" : mode == .thinking ? "sparkles" : mode == .speaking ? "waveform.circle.fill" : "sparkle")
            .font(.system(size: 39, weight: .light))
            .foregroundStyle(
                isActive
                    ? LinearGradient(colors: [.white, activeColours[0], activeColours[2]], startPoint: .topLeading, endPoint: .bottomTrailing)
                    : LinearGradient(colors: [.white, Color(hex: 0xC7B5F1)], startPoint: .topLeading, endPoint: .bottomTrailing)
            )
            .shadow(color: isActive ? activeColours[2] : Color(hex: 0x6954FF), radius: 12)
            .contentTransition(.symbolEffect(.replace))
    }

    var body: some View {
        ZStack {
            orbGlow
            orbitRings
            movingNodes
            orbCore
            orbSymbol
        }
        .frame(width: 205, height: 205)
        .onAppear {
            withAnimation(.linear(duration: 13).repeatForever(autoreverses: false)) { rotates = true }
            withAnimation(.easeInOut(duration: pulseDuration).repeatForever(autoreverses: true)) { pulses = true }
        }
    }
}

private struct BoraWaveform: View {
    let active: Bool
    @State private var animate = false
    private let heights: [CGFloat] = [5, 9, 14, 8, 18, 11, 21, 10, 15, 7, 17, 9, 5]

    var body: some View {
        HStack(spacing: 4) {
            ForEach(Array(heights.enumerated()), id: \.offset) { index, height in
                Capsule()
                    .fill(LinearGradient(colors: [AppPalette.pink, AppPalette.lavender, Color(hex: 0x49CFFF)],
                                         startPoint: .top, endPoint: .bottom))
                    .frame(width: 3, height: active ? (animate ? height : max(3, height * 0.32)) : 3)
                    .animation(
                        active
                            ? .easeInOut(duration: 0.28 + Double(index % 4) * 0.08).repeatForever(autoreverses: true)
                                .delay(Double(index) * 0.035)
                            : .easeOut(duration: 0.2),
                        value: animate
                    )
            }
        }
        .onAppear { animate = active }
        .onChange(of: active) { _, value in animate = value }
    }
}

// MARK: - Editable dashboard and account sheet

struct DashboardCustomizationSheet: View {
    @EnvironmentObject private var store: BudgetStore
    @Environment(\.dismiss) private var dismiss
    @State private var tab = "Layout"
    @State private var order = ["balance", "metrics", "assistants", "fixed", "monthlyOut", "budgetBalance"]
    @State private var hidden: Set<String> = []
    @State private var widgets: [String: Bool] = ["income": true, "spent": true, "gemini": true, "boraAI": true]

    private let sections: [(String, String, String)] = [
        ("balance", "Remaining balance", "indianrupeesign.circle"),
        ("metrics", "Income and spent", "chart.bar"),
        ("assistants", "AI assistants", "sparkles"),
        ("fixed", "Fixed commitments", "calendar"),
        ("monthlyOut", "Monthly out", "chart.pie"),
        ("budgetBalance", "Budget balance", "wallet.pass"),
        ("insights", "Insights", "lightbulb")
    ]

    var body: some View {
        VStack(spacing: 12) {
            HStack {
                Button { dismiss() } label: {
                    Image(systemName: "xmark").font(.system(size: 13, weight: .bold))
                        .foregroundStyle(AppPalette.lavender).frame(width: 36, height: 36).background(AppPalette.card, in: Circle())
                }
                Spacer()
                VStack(spacing: 2) {
                    Text("Edit Dashboard").font(.system(size: 16, weight: .bold))
                    Text("Reorder, show/hide, or customize sections").font(.system(size: 10)).foregroundStyle(AppPalette.muted)
                }
                Spacer()
                Button("Done") { save() }
                    .font(.system(size: 12, weight: .bold)).foregroundStyle(.white)
                    .padding(.horizontal, 14).padding(.vertical, 9)
                    .background(AppPalette.purple, in: Capsule())
            }
            .padding(.horizontal, 15).padding(.top, 12)

            Picker("Dashboard editor", selection: $tab) {
                Text("Layout").tag("Layout")
                Text("Sections").tag("Sections")
                Text("Widgets").tag("Widgets")
            }
            .pickerStyle(.segmented)
            .padding(.horizontal, 15)

            ScrollView {
                VStack(spacing: 9) {
                    if tab == "Layout" {
                        ForEach(Array(order.enumerated()), id: \.element) { index, key in
                            let item = sectionInfo(key)
                            HStack(spacing: 10) {
                                Image(systemName: item.2).foregroundStyle(AppPalette.lavender).frame(width: 28)
                                Text(item.1).font(.system(size: 12, weight: .semibold))
                                Spacer()
                                Button { move(key, by: -1) } label: { Image(systemName: "chevron.up") }
                                    .disabled(index == 0)
                                Button { move(key, by: 1) } label: { Image(systemName: "chevron.down") }
                                    .disabled(index == order.count - 1)
                                Toggle("Visible", isOn: visibilityBinding(key))
                                    .labelsHidden().tint(AppPalette.purple).frame(width: 48)
                            }
                            .font(.system(size: 12)).foregroundStyle(AppPalette.text)
                            .padding(12).nativeCard()
                        }
                        Button {
                            if !order.contains("insights") { order.append("insights") }
                            hidden.remove("insights")
                        } label: {
                            Label("Add Section", systemImage: "plus.circle")
                                .font(.system(size: 12, weight: .bold)).foregroundStyle(AppPalette.lavender)
                                .frame(maxWidth: .infinity).padding(13)
                                .overlay(RoundedRectangle(cornerRadius: 14).stroke(AppPalette.purple, style: StrokeStyle(lineWidth: 1, dash: [5, 4])))
                        }
                    } else if tab == "Sections" {
                        ForEach(sections.map { $0.0 }, id: \.self) { key in
                            let item = sectionInfo(key)
                            HStack {
                                Image(systemName: item.2).foregroundStyle(AppPalette.lavender).frame(width: 30)
                                Text(item.1).font(.system(size: 12, weight: .semibold))
                                Spacer()
                                Toggle(item.1, isOn: visibilityBinding(item.0)).labelsHidden().tint(AppPalette.purple)
                            }.padding(12).nativeCard()
                        }
                    } else {
                        ForEach(["income", "spent", "gemini", "boraAI"], id: \.self) { key in
                            let item = widgetInfo(key)
                            HStack {
                                Image(systemName: item.1).foregroundStyle(AppPalette.lavender).frame(width: 30)
                                Text(item.0).font(.system(size: 12, weight: .semibold))
                                Spacer()
                                Toggle(item.0, isOn: widgetBinding(key)).labelsHidden().tint(AppPalette.purple)
                            }.padding(12).nativeCard()
                        }
                    }
                }
                .padding(.horizontal, 15).padding(.vertical, 8)
            }

            HStack(spacing: 10) {
                Button("Reset Layout") {
                    order = ["balance", "metrics", "assistants", "fixed", "monthlyOut", "budgetBalance"]
                    hidden = []
                    widgets = ["income": true, "spent": true, "gemini": true, "boraAI": true]
                }
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(AppPalette.text)
                .frame(maxWidth: .infinity).padding(.vertical, 13)
                .background(AppPalette.card, in: Capsule())
                Button("Save Changes") { save() }
                    .font(.system(size: 12, weight: .bold)).foregroundStyle(.white)
                    .frame(maxWidth: .infinity).padding(.vertical, 13)
                    .background(LinearGradient(colors: [AppPalette.purple, AppPalette.pink], startPoint: .leading, endPoint: .trailing), in: Capsule())
            }
            .padding(.horizontal, 15).padding(.bottom, 15)
        }
        .background(AppPalette.background.ignoresSafeArea())
        .onAppear(perform: load)
    }

    private func load() {
        let settings = store.db["settings"] as? [String: Any] ?? [:]
        if let saved = settings["dashboardOrder"] as? [String], !saved.isEmpty { order = saved }
        hidden = Set(settings["dashboardHiddenSections"] as? [String] ?? [])
        if let savedWidgets = settings["dashboardWidgets"] as? [String: Bool] {
            widgets.merge(savedWidgets) { _, new in new }
        }
    }

    private func save() {
        var settings = store.db["settings"] as? [String: Any] ?? [:]
        settings["dashboardOrder"] = order
        settings["dashboardHiddenSections"] = Array(hidden)
        settings["dashboardWidgets"] = widgets
        store.db["settings"] = settings
        store.persist()
        dismiss()
    }

    private func sectionInfo(_ key: String) -> (String, String, String) {
        sections.first(where: { $0.0 == key }) ?? ("insights", "Insights", "lightbulb")
    }

    private func widgetInfo(_ key: String) -> (String, String) {
        switch key {
        case "income": ("Income", "arrow.down.left")
        case "spent": ("Spent", "arrow.up.right")
        case "gemini": ("Budget with Gemini", "sparkles")
        default: ("Bora AI (Local AI)", "cpu")
        }
    }

    private func visibilityBinding(_ key: String) -> Binding<Bool> {
        Binding(get: { !hidden.contains(key) }, set: { visible in
            if visible { hidden.remove(key) } else { hidden.insert(key) }
        })
    }

    private func widgetBinding(_ key: String) -> Binding<Bool> {
        Binding(get: { widgets[key] ?? true }, set: { widgets[key] = $0 })
    }

    private func move(_ key: String, by delta: Int) {
        guard let index = order.firstIndex(of: key) else { return }
        let next = index + delta
        guard order.indices.contains(next) else { return }
        withAnimation(.spring(response: 0.28, dampingFraction: 0.84)) {
            order.swapAt(index, next)
        }
    }
}

struct BoraAccountSheet: View {
    @EnvironmentObject private var store: BudgetStore
    @EnvironmentObject private var drive: GoogleDriveService
    @Environment(\.dismiss) private var dismiss

    private var displayName: String {
        let profile = store.db["profile"] as? [String: Any] ?? [:]
        let name = (profile["name"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        return name.isEmpty ? "BORA User" : name
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 12) {
                    VStack(spacing: 7) {
                        Group {
                            if let photoURL = drive.photoURL {
                                AsyncImage(url: photoURL) { image in
                                    image.resizable().scaledToFill()
                                } placeholder: {
                                    Image(systemName: "person.crop.circle.fill").resizable().scaledToFit()
                                        .foregroundStyle(AppPalette.lavender)
                                }
                                .frame(width: 68, height: 68).clipShape(Circle())
                            } else {
                                Image(systemName: "person.crop.circle.fill")
                                    .font(.system(size: 62)).foregroundStyle(AppPalette.lavender)
                            }
                        }
                        Text(displayName).font(.system(size: 19, weight: .bold))
                        Text(drive.isSignedIn ? drive.email : "Local account")
                            .font(.system(size: 12)).foregroundStyle(AppPalette.muted)
                        Label(drive.isSignedIn ? "Signed in with Google" : "Local data on this iPhone",
                              systemImage: drive.isSignedIn ? "g.circle.fill" : "iphone")
                            .font(.system(size: 10, weight: .semibold))
                            .padding(.horizontal, 12).padding(.vertical, 7)
                            .background(AppPalette.card, in: Capsule())
                    }
                    .frame(maxWidth: .infinity).padding(18).nativeCard()

                    if drive.isSignedIn {
                        Link(destination: URL(string: "https://myaccount.google.com/")!) {
                            accountRow("Manage Google Account", subtitle: "Update your Google profile and security", icon: "g.circle.fill")
                        }
                    }

                    if !drive.signedInAccounts.isEmpty {
                        VStack(alignment: .leading, spacing: 8) {
                            Text("GOOGLE ACCOUNTS")
                                .font(.system(size: 10, weight: .bold))
                                .foregroundStyle(AppPalette.muted)
                                .padding(.horizontal, 4)
                            ForEach(drive.signedInAccounts) { account in
                                Button {
                                    guard account.email.caseInsensitiveCompare(drive.email) != .orderedSame else { return }
                                    Task { await drive.switchAccount(to: account.email) }
                                } label: {
                                    HStack(spacing: 11) {
                                        if let rawURL = account.photoURL, let url = URL(string: rawURL) {
                                            AsyncImage(url: url) { image in
                                                image.resizable().scaledToFill()
                                            } placeholder: {
                                                Image(systemName: "person.crop.circle.fill")
                                                    .resizable().scaledToFit().foregroundStyle(AppPalette.lavender)
                                            }
                                            .frame(width: 38, height: 38).clipShape(Circle())
                                        } else {
                                            Image(systemName: "person.crop.circle.fill")
                                                .font(.system(size: 34)).foregroundStyle(AppPalette.lavender)
                                        }
                                        VStack(alignment: .leading, spacing: 3) {
                                            Text(account.email)
                                                .font(.system(size: 12, weight: .semibold))
                                                .foregroundStyle(AppPalette.text)
                                                .lineLimit(1)
                                            Text(account.email.caseInsensitiveCompare(drive.email) == .orderedSame ? "Currently active" : "Tap to switch")
                                                .font(.system(size: 10)).foregroundStyle(AppPalette.muted)
                                        }
                                        Spacer()
                                        Image(systemName: account.email.caseInsensitiveCompare(drive.email) == .orderedSame ? "checkmark.circle.fill" : "arrow.left.arrow.right")
                                            .foregroundStyle(account.email.caseInsensitiveCompare(drive.email) == .orderedSame ? AppPalette.green : AppPalette.lavender)
                                    }
                                    .padding(12).nativeCard()
                                }
                                .buttonStyle(.plain)
                                .disabled(drive.isBusy || account.email.caseInsensitiveCompare(drive.email) == .orderedSame)
                            }
                        }
                    }

                    NavigationLink { GoogleDriveSettingsScreen() } label: {
                        accountRow("Sync & Backup", subtitle: "Keep your BORA data across devices", icon: "icloud")
                    }
                    NavigationLink { ProfileSettingsScreen() } label: {
                        accountRow("Account Settings", subtitle: "Profile, data and app preferences", icon: "gearshape")
                    }
                    NavigationLink { ManageDataSettingsScreen() } label: {
                        accountRow("Manage Data", subtitle: "Export, import and control local data", icon: "externaldrive")
                    }

                    Button {
                        Task { await drive.signIn() }
                    } label: {
                        accountRow("Add Another Google Account", subtitle: "Sign in with another Gmail account", icon: "person.badge.plus")
                    }
                    .buttonStyle(.plain)
                    .disabled(drive.isBusy)

                    if drive.isSignedIn {
                        Button(role: .destructive) { drive.disconnect(store: store) } label: {
                            Label("Sign Out This Account", systemImage: "rectangle.portrait.and.arrow.right")
                                .font(.system(size: 13, weight: .bold))
                                .frame(maxWidth: .infinity).padding(.vertical, 14)
                                .background(AppPalette.pink.opacity(0.1), in: Capsule())
                        }
                    } else if drive.signedInAccounts.isEmpty {
                        Text("No Google account connected. You can continue using BORA locally.")
                            .font(.system(size: 11)).foregroundStyle(AppPalette.muted)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                .padding(16)
            }
            .background(AppPalette.background)
            .navigationTitle("Account")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Done") { dismiss() }.foregroundStyle(AppPalette.lavender)
                }
            }
        }
    }

    private func accountRow(_ title: String, subtitle: String, icon: String) -> some View {
        HStack(spacing: 12) {
            Image(systemName: icon).font(.system(size: 21)).foregroundStyle(AppPalette.lavender).frame(width: 36)
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.system(size: 13, weight: .semibold)).foregroundStyle(AppPalette.text)
                Text(subtitle).font(.system(size: 10)).foregroundStyle(AppPalette.muted)
            }
            Spacer()
            Image(systemName: "chevron.right").font(.system(size: 10, weight: .bold)).foregroundStyle(AppPalette.muted)
        }
        .padding(13).nativeCard()
    }
}
