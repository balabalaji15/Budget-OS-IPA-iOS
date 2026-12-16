import SwiftUI
import UIKit
import Network
import AuthenticationServices
import CryptoKit
import Security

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
        isWiFiAvailable = networkMonitor.currentPath.usesInterfaceType(.wifi)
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

    private func shouldBlockForWiFiOnly(settings: [String: Any]) -> Bool {
        let wifiOnly = settings["syncWifiOnly"] as? Bool ?? false
        guard wifiOnly else { return false }
        let path = networkMonitor.currentPath
        if path.status == .satisfied {
            return !path.usesInterfaceType(.wifi)
        }
        return !isWiFiAvailable
    }

    @discardableResult
    func backup(store: BudgetStore) async -> Bool {
        let settings = store.db["settings"] as? [String: Any] ?? [:]
        if shouldBlockForWiFiOnly(settings: settings) {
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
            if snapshot["updatedAt"] == nil {
                snapshot["updatedAt"] = BoraDateFormatters.iso8601.string(from: Date())
            }
            let data = try JSONSerialization.data(withJSONObject: snapshot, options: [.prettyPrinted, .sortedKeys])
            let existingMain = try await findMainAppDataFile(token: tokens.accessToken)
            let rootID: String
            if let existingParent = existingMain.parentID {
                rootID = existingParent
            } else {
                rootID = try await ensureFolder(rootFolderName, parentID: nil, token: tokens.accessToken)
            }
            let main = try await uploadJSON(data, name: mainDataName, parentID: rootID,
                                            existingID: existingMain.file?["id"] as? String,
                                            token: tokens.accessToken)

            updateAuthMetadata([
                "mode": "google-drive", "localOnly": false, "email": email,
                "lastDriveSyncAt": BoraDateFormatters.iso8601.string(from: Date()),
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

    /// Timestamp-aware bidirectional sync: downloads Drive data when empty locally or newer on Drive,
    /// and uploads local data when local edits are newer or no cloud file exists yet.
    func syncNow(store: BudgetStore) async {
        guard isSignedIn else {
            statusMessage = "Connect Google Drive in Settings to sync your data."
            return
        }
        var waited = 0
        while isBusy && waited < 20 {
            try? await Task.sleep(for: .milliseconds(150))
            waited += 1
        }
        if !store.hasMeaningfulData {
            UserDefaults.standard.set(false, forKey: "bora.pendingLocalChanges")
            await syncFromCloud(store: store)
            return
        }
        await syncFromCloud(store: store)
    }

    // Timestamp-aware cloud sync: avoids overwriting newer local edits with older Drive snapshots.
    func syncFromCloud(store: BudgetStore) async {
        guard isSignedIn else {
            statusMessage = "Connect Google Drive in Settings to sync your data."
            return
        }
        let settings = store.db["settings"] as? [String: Any] ?? [:]
        if shouldBlockForWiFiOnly(settings: settings) {
            statusMessage = "Waiting for Wi-Fi. Wi-Fi-only sync is enabled in Settings."
            return
        }
        var waited = 0
        while isBusy && waited < 20 {
            try? await Task.sleep(for: .milliseconds(150))
            waited += 1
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
            let found = try await findMainAppDataFile(token: tokens.accessToken)
            guard let file = found.file, let fileID = file["id"] as? String else {
                try? await loadBackupHistory(token: tokens.accessToken)
                if store.hasMeaningfulData {
                    statusMessage = "No BORA main file found yet. Creating it from this iPhone…"
                    isBusy = false
                    await backup(store: store)
                } else if let latestBackupID = backupHistory.first?["id"] as? String {
                    let backupURL = try driveFileURL(fileID: latestBackupID, query: "alt=media")
                    var backupRequest = URLRequest(url: backupURL)
                    backupRequest.setValue("Bearer \(tokens.accessToken)", forHTTPHeaderField: "Authorization")
                    let backupData = try await performData(backupRequest)
                    try store.restore(backupData, syncable: false)
                    updateAuthMetadata([
                        "mode": "google-drive", "localOnly": false, "email": email,
                        "lastDriveSyncAt": BoraDateFormatters.iso8601.string(from: Date())
                    ], in: store)
                    store.persist(syncable: false)
                    UserDefaults.standard.set(false, forKey: "bora.pendingLocalChanges")
                    isBusy = false
                    await backup(store: store)
                    statusMessage = "Sync complete. Restored BORA data from your latest Drive backup."
                } else {
                    _ = try await ensureFolder(rootFolderName, parentID: nil, token: tokens.accessToken)
                    statusMessage = "Google Drive connected. No existing BORA backup was found yet."
                }
                return
            }
            let url = try driveFileURL(fileID: fileID, query: "alt=media")
            var authorized = URLRequest(url: url)
            authorized.setValue("Bearer \(tokens.accessToken)", forHTTPHeaderField: "Authorization")
            let data = try await performData(authorized)

            if store.hasMeaningfulData,
               let localUpdatedAtStr = store.db["updatedAt"] as? String,
               let remoteObj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] {
                let unwrapped = (remoteObj["data"] as? [String: Any]) ?? remoteObj
                let remoteUpdatedAtStr = (unwrapped["updatedAt"] as? String) ?? (file["modifiedTime"] as? String)
                if BoraSyncResolver.shouldUploadLocal(localUpdatedAt: localUpdatedAtStr, remoteUpdatedAt: remoteUpdatedAtStr) {
                    statusMessage = "Local BORA data is newer. Uploading to Google Drive…"
                    isBusy = false
                    await backup(store: store)
                    return
                }
            }

            try store.restore(data, syncable: false)
            updateAuthMetadata([
                "mode": "google-drive", "localOnly": false, "email": email,
                "driveFileId": fileID,
                "lastDriveSyncAt": BoraDateFormatters.iso8601.string(from: Date())
            ], in: store)
            store.persist(syncable: false)
            UserDefaults.standard.set(false, forKey: "bora.pendingLocalChanges")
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
            let dateFolderID = try await ensureFolder(BoraDateFormatters.dayKey.string(from: now), parentID: backupsID, token: tokens.accessToken)
            let fileName = "Backup_\(BoraDateFormatters.dayKey.string(from: now))_\(BoraDateFormatters.backupTime.string(from: now)).json"
            _ = try await uploadJSON(data, name: fileName, parentID: dateFolderID, existingID: nil, token: tokens.accessToken)
            try await loadBackupHistory(token: tokens.accessToken)
            if backupHistory.count > 5 {
                for old in backupHistory.dropFirst(5) {
                    if let oldID = old["id"] as? String { try await deleteDriveFile(oldID, token: tokens.accessToken) }
                }
                try await loadBackupHistory(token: tokens.accessToken)
            }
            updateAuthMetadata([
                "mode": "google-drive", "localOnly": false, "email": email,
                "lastDriveBackupAt": BoraDateFormatters.iso8601.string(from: now),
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
            let synced = await backup(store: store)
            if synced {
                updateAuthMetadata(["lastDriveRestoreAt": BoraDateFormatters.iso8601.string(from: Date())], in: store)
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
                "driveFileId": fileID, "lastDriveRestoreAt": BoraDateFormatters.iso8601.string(from: Date())
            ], in: store)
            store.persist(syncable: false)
            statusMessage = "Existing BORA data was read from Google Drive. No Drive files were changed."
        } catch {
            statusMessage = "Restore failed: \(error.localizedDescription)"
        }
    }

    private func findMainAppDataFile(token: String) async throws -> (file: [String: Any]?, parentID: String?) {
        var components = URLComponents(string: "https://www.googleapis.com/drive/v3/files")!
        let query = "name = '\(rootFolderName)' and mimeType = 'application/vnd.google-apps.folder' and 'root' in parents and trashed = false"
        components.queryItems = [
            URLQueryItem(name: "q", value: query),
            URLQueryItem(name: "spaces", value: "drive"),
            URLQueryItem(name: "pageSize", value: "20"),
            URLQueryItem(name: "fields", value: "files(id,name)")
        ]
        let foundFolders = (try await getJSON(components.url!, token: token)["files"] as? [[String: Any]]) ?? []
        var bestFile: [String: Any]?
        var bestParentID: String?
        for folder in foundFolders {
            guard let folderID = folder["id"] as? String else { continue }
            if let file = try await findFile(named: mainDataName, parentID: folderID, token: token) {
                let currentModified = (file["modifiedTime"] as? String) ?? ""
                let bestModified = (bestFile?["modifiedTime"] as? String) ?? ""
                if bestFile == nil || currentModified > bestModified {
                    bestFile = file
                    bestParentID = folderID
                }
            }
        }
        if let bestFile { return (bestFile, bestParentID) }
        return (nil, foundFolders.first?["id"] as? String)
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
        updateAuthMetadata(["mode": "local", "localOnly": true, "disconnectedAt": BoraDateFormatters.iso8601.string(from: Date())], in: store)
        store.persist(syncable: false)
        statusMessage = "Google account disconnected from this iPhone. Local BORA data and Drive files were not deleted."
    }

    private func restoreSavedSession() async {
        signedInAccounts = loadAccountProfiles()
        let selectedEmail = UserDefaults.standard.string(forKey: activeAccountKey)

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
            } catch { }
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
            case .backupNotFound: "No BORA backup file was found in Google Drive."
            case .unsupportedBackup: "The file in Google Drive is not a supported BORA backup."
            case .invalidResponse: "Google Drive returned an unexpected response."
            case .http(let message): message
            }
        }
    }
}
