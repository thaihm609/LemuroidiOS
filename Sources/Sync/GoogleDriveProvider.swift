import CryptoKit
import Foundation

/// Google Drive hidden app data folder, same layout as Lemuroid Android (folder "saves",
/// files typed application/x-binary with appProperties.localPath). The OAuth client must
/// belong to the same Google Cloud project as the Android app to see the same files.
/// Sign-in uses the device flow ("TVs and Limited Input devices" client).
final class GoogleDriveProvider: CloudProvider {
    let name = "Google Drive"

    /// Normally the hidden app data folder (shared with Lemuroid Android). If Google refuses that scope for
    /// the device flow, the provider falls back to `drive.file`: a visible "Lemuroid-saves" folder that
    /// only this app can see, so saves sync between iOS devices but not with the Android app.
    private static let appDataKey = "gdrive.useAppData"
    private var useAppData: Bool {
        get { UserDefaults.standard.object(forKey: Self.appDataKey) as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: Self.appDataKey) }
    }
    private var scope: String {
        useAppData ? "https://www.googleapis.com/auth/drive.appdata" : "https://www.googleapis.com/auth/drive.file"
    }
    private var space: String { useAppData ? "appDataFolder" : "drive" }
    private let tokenURL = "https://oauth2.googleapis.com/token"
    private let api = "https://www.googleapis.com/drive/v3"
    private let uploadAPI = "https://www.googleapis.com/upload/drive/v3"
    private let binaryType = "application/x-binary"
    private let folderType = "application/vnd.google-apps.folder"
    private let tokens = TokenStore(prefix: "gdrive")

    private var clientID: String { AppConfig.googleClientID }
    private var clientSecret: String { AppConfig.googleClientSecret }

    var isAvailable: Bool { !clientID.isEmpty && !clientSecret.isEmpty }
    var isSignedIn: Bool { tokens.refreshToken != nil }
    var accountName: String? { tokens.accountName }

    // MARK: Auth

    func requestDeviceCode() async throws -> DeviceCodeInfo {
        let json = try await HTTP.form("https://oauth2.googleapis.com/device/code", [
            "client_id": clientID,
            "scope": scope,
        ])
        if let error = json["error"] as? String {
            let description = (json["error_description"] as? String) ?? error
            if useAppData, description.localizedCaseInsensitiveContains("scope") {
                useAppData = false
                return try await requestDeviceCode()
            }
            throw SyncError.message(description)
        }
        guard let device = json["device_code"] as? String, let user = json["user_code"] as? String else {
            throw SyncError.message(L("Google trả về dữ liệu không hợp lệ"))
        }
        return DeviceCodeInfo(
            deviceCode: device,
            userCode: user,
            verificationURL: (json["verification_url"] as? String) ?? "https://www.google.com/device",
            expiresIn: json.int("expires_in") ?? 1800,
            interval: json.int("interval") ?? 5
        )
    }

    func poll(_ code: DeviceCodeInfo) async -> PollResult {
        let params = [
            "client_id": clientID,
            "client_secret": clientSecret,
            "device_code": code.deviceCode,
            "grant_type": "urn:ietf:params:oauth:grant-type:device_code",
        ]
        guard let json = try? await HTTP.form(tokenURL, params) else { return .pending }
        switch json["error"] as? String {
        case nil:
            tokens.store(json)
            await fetchAccountName()
            return .success
        case "authorization_pending"?:
            return .pending
        case "slow_down"?:
            return .slowDown
        case "expired_token"?:
            return .expired
        case "access_denied"?:
            return .failure(L("Bạn đã từ chối cấp quyền"))
        case let error?:
            return .failure((json["error_description"] as? String) ?? error)
        }
    }

    func signOut() {
        tokens.clear()
    }

    private func accessToken() async throws -> String {
        if let token = tokens.validAccessToken { return token }
        guard let refresh = tokens.refreshToken else { throw SyncError.notSignedIn }
        let json = try await HTTP.form(tokenURL, [
            "client_id": clientID,
            "client_secret": clientSecret,
            "refresh_token": refresh,
            "grant_type": "refresh_token",
        ])
        if let error = json["error"] as? String {
            if error == "invalid_grant" { signOut() }
            throw SyncError.message("Google Drive: \((json["error_description"] as? String) ?? error)")
        }
        tokens.store(json)
        guard let token = tokens.validAccessToken else { throw SyncError.notSignedIn }
        return token
    }

    private func fetchAccountName() async {
        guard let url = makeURL(api + "/about", ["fields": "user(emailAddress,displayName)"]),
              let result = try? await send(URLRequest(url: url)),
              result.1.statusCode == 200,
              let user = HTTP.json(result.0)["user"] as? [String: Any]
        else { return }
        tokens.accountName = (user["emailAddress"] as? String) ?? (user["displayName"] as? String)
    }

    private func makeURL(_ base: String, _ query: [String: String]) -> URL? {
        guard var components = URLComponents(string: base) else { return nil }
        components.queryItems = query.map { URLQueryItem(name: $0.key, value: $0.value) }
        // URLComponents leaves "+" unescaped, which servers read as a space.
        let encoded = components.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        components.percentEncodedQuery = encoded
        return components.url
    }

    private func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        var attempt = 0
        while true {
            var authorized = request
            authorized.setValue("Bearer \(try await accessToken())", forHTTPHeaderField: "Authorization")
            let (data, response) = try await HTTP.session.data(for: authorized)
            guard let http = response as? HTTPURLResponse else { throw SyncError.message(L("Không có phản hồi")) }
            if (http.statusCode == 429 || http.statusCode >= 500) && attempt < 3 {
                try await Task.sleep(nanoseconds: UInt64(2 << attempt) * 1_000_000_000)
                attempt += 1
                continue
            }
            return (data, http)
        }
    }

    private func check(_ data: Data, _ response: HTTPURLResponse, _ operation: String) throws {
        guard (200..<300).contains(response.statusCode) else {
            throw SyncError.http("Google Drive \(operation)", response.statusCode, data)
        }
    }

    // MARK: Files

    private struct RemoteItem {
        let id: String
        let size: Int64
        let modifiedMillis: Int64
        let md5: String?
    }

    private func folderID(_ name: String) async throws -> String {
        let folderName = useAppData ? name : "Lemuroid-\(name)"
        guard let url = makeURL(api + "/files", [
            "spaces": space,
            "q": "name = '\(folderName)' and mimeType = '\(folderType)' and trashed = false",
            "fields": "files(id)",
        ]) else { throw SyncError.message(L("URL không hợp lệ")) }
        let (data, response) = try await send(URLRequest(url: url))
        try check(data, response, "find folder")
        if let files = HTTP.json(data)["files"] as? [[String: Any]], let id = files.first?["id"] as? String {
            return id
        }

        guard let createURL = makeURL(api + "/files", ["fields": "id"]) else { throw SyncError.message(L("URL không hợp lệ")) }
        var request = URLRequest(url: createURL)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: [
            "name": folderName,
            "mimeType": folderType,
            "parents": [useAppData ? "appDataFolder" : "root"],
        ])
        let (created, createdResponse) = try await send(request)
        try check(created, createdResponse, "create folder")
        guard let id = HTTP.json(created)["id"] as? String else { throw SyncError.message(L("Google Drive: thiếu id")) }
        return id
    }

    private func list(folderID: String) async throws -> [String: RemoteItem] {
        var result: [String: RemoteItem] = [:]
        var pageToken: String?
        repeat {
            var query = [
                "spaces": space,
                "q": "'\(folderID)' in parents and trashed = false and mimeType = '\(binaryType)'",
                "fields": "nextPageToken, files(id, name, size, appProperties, modifiedTime, md5Checksum)",
                "pageSize": "500",
            ]
            if let pageToken { query["pageToken"] = pageToken }
            guard let url = makeURL(api + "/files", query) else { throw SyncError.message(L("URL không hợp lệ")) }
            let (data, response) = try await send(URLRequest(url: url))
            try check(data, response, "list")
            let json = HTTP.json(data)
            for file in json["files"] as? [[String: Any]] ?? [] {
                guard let id = file["id"] as? String,
                      let properties = file["appProperties"] as? [String: Any],
                      let path = properties["localPath"] as? String
                else { continue }
                let modified = CloudDates.parse(file["modifiedTime"] as? String)
                result[path] = RemoteItem(
                    id: id,
                    size: file.int64("size") ?? 0,
                    modifiedMillis: Int64(((modified?.timeIntervalSince1970 ?? 0) * 1000).rounded()),
                    md5: file["md5Checksum"] as? String
                )
            }
            pageToken = json["nextPageToken"] as? String
        } while pageToken != nil
        return result
    }

    private func multipart(_ metadata: [String: Any], _ content: Data) throws -> (Data, String) {
        let boundary = "lemuroid-\(UUID().uuidString)"
        var body = Data()
        body.append("--\(boundary)\r\nContent-Type: application/json; charset=UTF-8\r\n\r\n")
        body.append(try JSONSerialization.data(withJSONObject: metadata))
        body.append("\r\n--\(boundary)\r\nContent-Type: \(binaryType)\r\n\r\n")
        body.append(content)
        body.append("\r\n--\(boundary)--\r\n")
        return (body, "multipart/related; boundary=\(boundary)")
    }

    private func create(folderID: String, path: String, file: LocalFile) async throws {
        let metadata: [String: Any] = [
            "name": (path as NSString).lastPathComponent,
            "parents": [folderID],
            "mimeType": binaryType,
            "appProperties": ["localPath": path],
            "modifiedTime": CloudDates.millis(file.modifiedMillis),
        ]
        try await uploadMultipart(method: "POST", url: uploadAPI + "/files", metadata: metadata, file: file)
    }

    private func update(_ item: RemoteItem, file: LocalFile) async throws {
        let metadata: [String: Any] = ["modifiedTime": CloudDates.millis(file.modifiedMillis)]
        try await uploadMultipart(method: "PATCH", url: uploadAPI + "/files/\(item.id)", metadata: metadata, file: file)
    }

    private func uploadMultipart(method: String, url: String, metadata: [String: Any], file: LocalFile) async throws {
        guard let target = makeURL(url, ["uploadType": "multipart", "fields": "id"]) else {
            throw SyncError.message(L("URL không hợp lệ"))
        }
        let (body, contentType) = try multipart(metadata, try Data(contentsOf: file.url))
        var request = URLRequest(url: target)
        request.httpMethod = method
        request.setValue(contentType, forHTTPHeaderField: "Content-Type")
        request.httpBody = body
        let (data, response) = try await send(request)
        try check(data, response, "upload")
    }

    func delete(remoteFolder: String, paths: [String]) async throws {
        let remote = try await list(folderID: try await folderID(remoteFolder))
        for path in paths {
            guard let item = remote[path], let url = URL(string: api + "/files/\(item.id)") else { continue }
            var request = URLRequest(url: url)
            request.httpMethod = "DELETE"
            let (data, response) = try await send(request)
            if response.statusCode == 404 { continue }
            try check(data, response, "delete")
        }
    }

    private func download(_ item: RemoteItem, to destination: URL) async throws {
        guard item.size > 0 else { return }
        guard let url = makeURL(api + "/files/\(item.id)", ["alt": "media"]) else {
            throw SyncError.message(L("URL không hợp lệ"))
        }
        let (data, response) = try await send(URLRequest(url: url))
        try check(data, response, "download")
        try LocalFiles.writeDownloaded(
            data,
            to: destination,
            modified: Date(timeIntervalSince1970: TimeInterval(item.modifiedMillis) / 1000)
        )
    }

    private func md5(_ url: URL) -> String? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return Insecure.MD5.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    // MARK: Sync

    /// Files sit flat in one Drive folder, so only "saves" is synced here.
    let syncsStates = false

    func sync(
        localFolder: URL,
        remoteFolder: String,
        direction: SyncDirection,
        include: ((String) -> Bool)?
    ) async throws -> SyncStats {
        let folder = try await folderID(remoteFolder)
        let remote = try await list(folderID: folder)
        let local = LocalFiles.list(localFolder)
        var stats = SyncStats()

        for path in Set(remote.keys).union(local.keys).sorted() where include?(path) ?? true {
            do {
                switch (remote[path], local[path]) {
                case let (remoteItem?, nil):
                    try await download(remoteItem, to: localFolder.appendingPathComponent(path))
                    stats.downloaded += 1
                    stats.log.append("↓ \(remoteFolder)/\(path)")
                case let (nil, localFile?):
                    try await create(folderID: folder, path: path, file: localFile)
                    stats.uploaded += 1
                    stats.log.append("↑ \(remoteFolder)/\(path)")
                case let (remoteItem?, localFile?):
                    let localMillis = localFile.modifiedMillis
                    if localMillis == remoteItem.modifiedMillis { continue }
                    if remoteItem.size == localFile.size, let remoteMD5 = remoteItem.md5,
                       md5(localFile.url) == remoteMD5 {
                        continue  // same content
                    }
                    if direction.shouldUpload(local: localMillis, remote: remoteItem.modifiedMillis) {
                        try await update(remoteItem, file: localFile)
                        stats.uploaded += 1
                        stats.log.append("↑ \(remoteFolder)/\(path)")
                    } else if direction != .newest || remoteItem.modifiedMillis > localMillis {
                        try await download(remoteItem, to: localFile.url)
                        stats.downloaded += 1
                        stats.log.append("↓ \(remoteFolder)/\(path)")
                    }
                case (nil, nil):
                    break
                }
            } catch {
                stats.failed += 1
                if stats.firstError == nil { stats.firstError = error.localizedDescription }
            }
        }
        return stats
    }
}
