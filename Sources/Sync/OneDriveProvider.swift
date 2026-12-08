import Foundation

/// OneDrive app folder (Apps/<app name>/saves), same Azure app and layout as Lemuroid Android,
/// so both apps share the same battery saves. Sign-in uses the device code flow.
final class OneDriveProvider: CloudProvider {
    let name = "OneDrive"

    private let authority = "https://login.microsoftonline.com/common/oauth2/v2.0"
    private let graph = "https://graph.microsoft.com/v1.0"
    private let scopes = "Files.ReadWrite.AppFolder User.Read offline_access"
    private let tokens = TokenStore(prefix: "onedrive")

    private var clientID: String { AppConfig.oneDriveClientID }
    private var tokenURL: String { "\(authority)/token" }
    private var approot: String { "\(graph)/me/drive/special/approot" }

    var isAvailable: Bool { !clientID.isEmpty }
    let syncsStates = true
    var isSignedIn: Bool { tokens.refreshToken != nil }
    var accountName: String? { tokens.accountName }

    // MARK: Auth

    func requestDeviceCode() async throws -> DeviceCodeInfo {
        let json = try await HTTP.form("\(authority)/devicecode", ["client_id": clientID, "scope": scopes])
        if let error = json["error"] as? String {
            throw SyncError.message((json["error_description"] as? String) ?? error)
        }
        guard let device = json["device_code"] as? String, let user = json["user_code"] as? String else {
            throw SyncError.message("OneDrive trả về dữ liệu không hợp lệ")
        }
        return DeviceCodeInfo(
            deviceCode: device,
            userCode: user,
            verificationURL: (json["verification_uri"] as? String) ?? "https://microsoft.com/devicelogin",
            expiresIn: json.int("expires_in") ?? 900,
            interval: json.int("interval") ?? 5
        )
    }

    func poll(_ code: DeviceCodeInfo) async -> PollResult {
        let params = [
            "grant_type": "urn:ietf:params:oauth:grant-type:device_code",
            "client_id": clientID,
            "device_code": code.deviceCode,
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
        case "expired_token"?, "code_expired"?:
            return .expired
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
            "grant_type": "refresh_token",
            "client_id": clientID,
            "refresh_token": refresh,
            "scope": scopes,
        ])
        if let error = json["error"] as? String {
            if error == "invalid_grant" { signOut() }
            throw SyncError.message("OneDrive: \((json["error_description"] as? String) ?? error)")
        }
        tokens.store(json)
        guard let token = tokens.validAccessToken else { throw SyncError.notSignedIn }
        return token
    }

    private func fetchAccountName() async {
        guard let url = URL(string: "\(graph)/me?$select=displayName,userPrincipalName,mail"),
              let result = try? await send(URLRequest(url: url)),
              result.1.statusCode == 200
        else { return }
        let json = HTTP.json(result.0)
        let candidates = [json["mail"], json["userPrincipalName"], json["displayName"]]
        tokens.accountName = candidates.compactMap { $0 as? String }.first { !$0.isEmpty }
    }

    /// Sends a Graph request with the bearer token, retrying when throttled.
    private func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        var attempt = 0
        while true {
            var authorized = request
            authorized.setValue("Bearer \(try await accessToken())", forHTTPHeaderField: "Authorization")
            let (data, response) = try await HTTP.session.data(for: authorized)
            guard let http = response as? HTTPURLResponse else { throw SyncError.message("Không có phản hồi") }
            if (http.statusCode == 429 || http.statusCode == 503) && attempt < 3 {
                let wait = Double(http.value(forHTTPHeaderField: "Retry-After") ?? "") ?? 5
                try await Task.sleep(nanoseconds: UInt64(min(max(wait, 1), 60) * 1_000_000_000))
                attempt += 1
                continue
            }
            return (data, http)
        }
    }

    private func check(_ data: Data, _ response: HTTPURLResponse, _ operation: String) throws {
        guard (200..<300).contains(response.statusCode) else {
            throw SyncError.http("OneDrive \(operation)", response.statusCode, data)
        }
    }

    private func encodePath(_ path: String) -> String {
        path.split(separator: "/").map { HTTP.encode(String($0)) }.joined(separator: "/")
    }

    // MARK: Files

    private struct RemoteItem {
        let id: String
        let size: Int64
        let modifiedSeconds: Int64
        let quickXorHash: String?
    }

    private static let select = "$select=id,name,size,file,folder,fileSystemInfo"

    private func list(folder: String) async throws -> [String: RemoteItem] {
        var result: [String: RemoteItem] = [:]
        let first = "\(approot):/\(encodePath(folder)):/children?$top=999&\(Self.select)"
        try await walk(first, prefix: "", into: &result, allowMissing: true)
        return result
    }

    private func walk(
        _ firstURL: String,
        prefix: String,
        into result: inout [String: RemoteItem],
        allowMissing: Bool
    ) async throws {
        var next: String? = firstURL
        while let current = next, let url = URL(string: current) {
            let (data, response) = try await send(URLRequest(url: url))
            if response.statusCode == 404 && allowMissing { return }
            try check(data, response, "list")
            let json = HTTP.json(data)
            for item in json["value"] as? [[String: Any]] ?? [] {
                guard let name = item["name"] as? String, let id = item["id"] as? String else { continue }
                let path = prefix.isEmpty ? name : "\(prefix)/\(name)"
                if item["folder"] != nil {
                    let children = "\(graph)/me/drive/items/\(id)/children?$top=999&\(Self.select)"
                    try await walk(children, prefix: path, into: &result, allowMissing: false)
                } else if let file = item["file"] as? [String: Any] {
                    let info = item["fileSystemInfo"] as? [String: Any]
                    let modified = CloudDates.parse(info?["lastModifiedDateTime"] as? String)
                    let hashes = file["hashes"] as? [String: Any]
                    result[path] = RemoteItem(
                        id: id,
                        size: item.int64("size") ?? 0,
                        modifiedSeconds: Int64((modified?.timeIntervalSince1970 ?? 0).rounded(.down)),
                        quickXorHash: hashes?["quickXorHash"] as? String
                    )
                }
            }
            next = json["@odata.nextLink"] as? String
        }
    }

    private func upload(folder: String, path: String, file: LocalFile) async throws {
        let data = try Data(contentsOf: file.url)
        let target = "\(approot):/\(encodePath("\(folder)/\(path)"))"
        let itemID: String

        if data.count <= 4 * 1024 * 1024 {
            guard let url = URL(string: "\(target):/content") else { throw SyncError.message("URL không hợp lệ") }
            var request = URLRequest(url: url)
            request.httpMethod = "PUT"
            request.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type")
            request.httpBody = data
            let (body, response) = try await send(request)
            try check(body, response, "upload")
            guard let id = HTTP.json(body)["id"] as? String else { throw SyncError.message("OneDrive upload: thiếu id") }
            itemID = id
        } else {
            itemID = try await uploadLarge(target: target, data: data)
        }

        // Keep the device modification time on the cloud copy so the next sync sees no change.
        guard let url = URL(string: "\(graph)/me/drive/items/\(itemID)") else { return }
        var patch = URLRequest(url: url)
        patch.httpMethod = "PATCH"
        patch.setValue("application/json", forHTTPHeaderField: "Content-Type")
        patch.httpBody = try JSONSerialization.data(withJSONObject: [
            "fileSystemInfo": ["lastModifiedDateTime": CloudDates.seconds(file.modifiedSeconds)],
        ])
        let (body, response) = try await send(patch)
        try check(body, response, "set time")
    }

    private func uploadLarge(target: String, data: Data) async throws -> String {
        guard let url = URL(string: "\(target):/createUploadSession") else { throw SyncError.message("URL không hợp lệ") }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: [
            "item": ["@microsoft.graph.conflictBehavior": "replace"],
        ])
        let (body, response) = try await send(request)
        try check(body, response, "upload session")
        guard let uploadString = HTTP.json(body)["uploadUrl"] as? String,
              let uploadURL = URL(string: uploadString)
        else { throw SyncError.message("OneDrive: thiếu uploadUrl") }

        let chunkSize = 320 * 1024 * 12  // multiple of 320 KiB
        var offset = 0
        var itemID: String?
        while offset < data.count {
            let end = min(offset + chunkSize, data.count)
            var chunk = URLRequest(url: uploadURL)  // pre-authenticated: no bearer token
            chunk.httpMethod = "PUT"
            chunk.setValue("bytes \(offset)-\(end - 1)/\(data.count)", forHTTPHeaderField: "Content-Range")
            chunk.httpBody = data.subdata(in: offset..<end)
            let (chunkBody, chunkResponse) = try await HTTP.session.data(for: chunk)
            guard let http = chunkResponse as? HTTPURLResponse else { throw SyncError.message("Không có phản hồi") }
            try check(chunkBody, http, "upload chunk")
            if http.statusCode == 200 || http.statusCode == 201 {
                itemID = HTTP.json(chunkBody)["id"] as? String
            }
            offset = end
        }
        guard let itemID else { throw SyncError.message("OneDrive upload: thiếu id") }
        return itemID
    }

    private func download(_ item: RemoteItem, to destination: URL) async throws {
        // Personal OneDrive often drops @microsoft.graph.downloadUrl when it is requested through
        // $select, so read the full item; if the link is still missing, use /content (the same
        // endpoint Lemuroid Android uses), which redirects to the file.
        guard let infoURL = URL(string: "\(graph)/me/drive/items/\(item.id)") else {
            throw SyncError.message("URL không hợp lệ")
        }
        let (body, response) = try await send(URLRequest(url: infoURL))
        try check(body, response, "download info")

        let content: Data
        if let link = HTTP.json(body)["@microsoft.graph.downloadUrl"] as? String,
           let downloadURL = URL(string: link) {
            // Pre-authenticated link: no bearer token.
            let (data, contentResponse) = try await HTTP.session.data(from: downloadURL)
            guard let http = contentResponse as? HTTPURLResponse else { throw SyncError.message("Không có phản hồi") }
            try check(data, http, "download")
            content = data
        } else {
            guard let contentURL = URL(string: "\(graph)/me/drive/items/\(item.id)/content") else {
                throw SyncError.message("URL không hợp lệ")
            }
            let (data, contentResponse) = try await send(URLRequest(url: contentURL))
            try check(data, contentResponse, "download")
            content = data
        }
        if item.size > 0 && Int64(content.count) != item.size {
            throw SyncError.message("OneDrive: file tải về không đủ dung lượng")
        }
        try LocalFiles.write(
            content,
            to: destination,
            modified: Date(timeIntervalSince1970: TimeInterval(item.modifiedSeconds))
        )
    }

    // MARK: Sync

    func sync(
        localFolder: URL,
        remoteFolder: String,
        direction: SyncDirection,
        include: ((String) -> Bool)?
    ) async throws -> SyncStats {
        let remote = try await list(folder: remoteFolder)
        let local = LocalFiles.list(localFolder)
        var stats = SyncStats()

        for path in Set(remote.keys).union(local.keys).sorted() where include?(path) ?? true {
            do {
                switch (remote[path], local[path]) {
                case let (remoteItem?, nil):
                    try await download(remoteItem, to: localFolder.appendingPathComponent(path))
                    stats.downloaded += 1
                case let (nil, localFile?):
                    try await upload(folder: remoteFolder, path: path, file: localFile)
                    stats.uploaded += 1
                case let (remoteItem?, localFile?):
                    let localSeconds = localFile.modifiedSeconds
                    if direction == .newest && localSeconds == remoteItem.modifiedSeconds { continue }
                    if let remoteHash = remoteItem.quickXorHash,
                       remoteItem.size == localFile.size,
                       QuickXorHash.of(localFile.url) == remoteHash {
                        // Same content, only the time differs: align it, nothing to transfer.
                        if localSeconds != remoteItem.modifiedSeconds {
                            LocalFiles.setModified(
                                localFile.url,
                                Date(timeIntervalSince1970: TimeInterval(remoteItem.modifiedSeconds))
                            )
                        }
                        continue
                    }
                    if direction.shouldUpload(local: localSeconds, remote: remoteItem.modifiedSeconds) {
                        try await upload(folder: remoteFolder, path: path, file: localFile)
                        stats.uploaded += 1
                    } else {
                        try await download(remoteItem, to: localFile.url)
                        stats.downloaded += 1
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
