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
            throw SyncError.message(L("OneDrive trả về dữ liệu không hợp lệ"))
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
            guard let http = response as? HTTPURLResponse else { throw SyncError.message(L("Không có phản hồi")) }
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
        /// Pre-authenticated link from the listing (valid about an hour), so a download is one request.
        let downloadURL: URL?
    }

    /// No $select: with it, personal OneDrive leaves out @microsoft.graph.downloadUrl.
    private static let childrenQuery = "children?$top=999"

    /// Lists every file under approot/folder. Sub folders that `include` rules out
    /// (e.g. states of cores this app does not have) are not walked.
    private func list(folder: String, include: ((String) -> Bool)?) async throws -> [String: RemoteItem] {
        var result: [String: RemoteItem] = [:]
        let first = "\(approot):/\(encodePath(folder)):/\(Self.childrenQuery)"
        try await walk(first, prefix: "", include: include, into: &result, allowMissing: true)
        return result
    }

    private func walk(
        _ firstURL: String,
        prefix: String,
        include: ((String) -> Bool)?,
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
                    // A folder is walked when a file directly inside it could be included.
                    if let include, !include("\(path)/_") { continue }
                    let children = "\(graph)/me/drive/items/\(id)/\(Self.childrenQuery)"
                    try await walk(children, prefix: path, include: include, into: &result, allowMissing: false)
                } else if let file = item["file"] as? [String: Any] {
                    let info = item["fileSystemInfo"] as? [String: Any]
                    let modified = CloudDates.parse(info?["lastModifiedDateTime"] as? String)
                    let hashes = file["hashes"] as? [String: Any]
                    result[path] = RemoteItem(
                        id: id,
                        size: item.int64("size") ?? 0,
                        modifiedSeconds: Int64((modified?.timeIntervalSince1970 ?? 0).rounded(.down)),
                        quickXorHash: hashes?["quickXorHash"] as? String,
                        downloadURL: (item["@microsoft.graph.downloadUrl"] as? String).flatMap(URL.init(string:))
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
            guard let url = URL(string: "\(target):/content") else { throw SyncError.message(L("URL không hợp lệ")) }
            var request = URLRequest(url: url)
            request.httpMethod = "PUT"
            request.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type")
            request.httpBody = data
            let (body, response) = try await send(request)
            try check(body, response, "upload")
            guard let id = HTTP.json(body)["id"] as? String else { throw SyncError.message(L("OneDrive upload: thiếu id")) }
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
        guard let url = URL(string: "\(target):/createUploadSession") else { throw SyncError.message(L("URL không hợp lệ")) }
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
        else { throw SyncError.message(L("OneDrive: thiếu uploadUrl")) }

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
            guard let http = chunkResponse as? HTTPURLResponse else { throw SyncError.message(L("Không có phản hồi")) }
            try check(chunkBody, http, "upload chunk")
            if http.statusCode == 200 || http.statusCode == 201 {
                itemID = HTTP.json(chunkBody)["id"] as? String
            }
            offset = end
        }
        guard let itemID else { throw SyncError.message(L("OneDrive upload: thiếu id")) }
        return itemID
    }

    func delete(remoteFolder: String, paths: [String]) async throws {
        for path in paths {
            guard let url = URL(string: "\(approot):/\(encodePath("\(remoteFolder)/\(path)")):") else { continue }
            var request = URLRequest(url: url)
            request.httpMethod = "DELETE"
            let (data, response) = try await send(request)
            if response.statusCode == 404 { continue }
            try check(data, response, "delete")
        }
    }

    private func download(_ item: RemoteItem, to destination: URL) async throws {
        if let link = item.downloadURL, let data = await fetch(link, expectedSize: item.size) {
            try LocalFiles.writeDownloaded(
                data,
                to: destination,
                modified: Date(timeIntervalSince1970: TimeInterval(item.modifiedSeconds))
            )
            return
        }
        try await downloadFresh(item, to: destination)
    }

    /// The body of a pre-authenticated link, or nil if it failed (e.g. the link expired).
    private func fetch(_ link: URL, expectedSize: Int64) async -> Data? {
        guard let result = try? await HTTP.session.data(from: link),
              let http = result.1 as? HTTPURLResponse, http.statusCode == 200,
              expectedSize <= 0 || Int64(result.0.count) == expectedSize
        else { return nil }
        return result.0
    }

    /// Asks for a new link (the one from the listing was missing or expired).
    private func downloadFresh(_ item: RemoteItem, to destination: URL) async throws {
        // Personal OneDrive often drops @microsoft.graph.downloadUrl when it is requested through
        // $select, so read the full item; if the link is still missing, use /content (the same
        // endpoint Lemuroid Android uses), which redirects to the file.
        guard let infoURL = URL(string: "\(graph)/me/drive/items/\(item.id)") else {
            throw SyncError.message(L("URL không hợp lệ"))
        }
        let (body, response) = try await send(URLRequest(url: infoURL))
        try check(body, response, "download info")

        let content: Data
        if let link = HTTP.json(body)["@microsoft.graph.downloadUrl"] as? String,
           let downloadURL = URL(string: link) {
            // Pre-authenticated link: no bearer token.
            let (data, contentResponse) = try await HTTP.session.data(from: downloadURL)
            guard let http = contentResponse as? HTTPURLResponse else { throw SyncError.message(L("Không có phản hồi")) }
            try check(data, http, "download")
            content = data
        } else {
            guard let contentURL = URL(string: "\(graph)/me/drive/items/\(item.id)/content") else {
                throw SyncError.message(L("URL không hợp lệ"))
            }
            let (data, contentResponse) = try await send(URLRequest(url: contentURL))
            try check(data, contentResponse, "download")
            content = data
        }
        if item.size > 0 && Int64(content.count) != item.size {
            throw SyncError.message(L("OneDrive: file tải về không đủ dung lượng"))
        }
        try LocalFiles.writeDownloaded(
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
        _ = try await accessToken()  // refresh once up front, not from several transfers at the same time
        let remote = try await list(folder: remoteFolder, include: include)
        let local = LocalFiles.list(localFolder)
        let paths = Set(remote.keys).union(local.keys).sorted().filter { include?($0) ?? true }
        var stats = SyncStats()

        let job = Job(
            remote: remote,
            local: local,
            localFolder: localFolder,
            remoteFolder: remoteFolder,
            direction: direction
        )

        // Several transfers at the same time, like Lemuroid Android.
        await withTaskGroup(of: (String, Outcome).self) { group in
            var queue = paths.makeIterator()
            for _ in 0..<Self.parallelTransfers {
                guard let path = queue.next() else { break }
                group.addTask { (path, await self.syncFile(path, job)) }
            }
            for await (path, outcome) in group {
                let name = "\(remoteFolder)/\(path)"
                switch outcome {
                case .uploaded:
                    stats.uploaded += 1
                    stats.log.append("↑ \(name)")
                case .downloaded:
                    stats.downloaded += 1
                    stats.log.append("↓ \(name)")
                case .unchanged: break
                case let .failed(message):
                    stats.failed += 1
                    stats.log.append("✗ \(name): \(message)")
                    if stats.firstError == nil { stats.firstError = message }
                }
                if let path = queue.next() {
                    group.addTask { (path, await self.syncFile(path, job)) }
                }
            }
        }
        return stats
    }

    private static let parallelTransfers = 4

    private struct Job {
        let remote: [String: RemoteItem]
        let local: [String: LocalFile]
        let localFolder: URL
        let remoteFolder: String
        let direction: SyncDirection
    }

    private enum Outcome {
        case uploaded, downloaded, unchanged
        case failed(String)
    }

    private func syncFile(_ path: String, _ job: Job) async -> Outcome {
        let remoteItem = job.remote[path]
        let localFile = job.local[path]
        let localFolder = job.localFolder
        let remoteFolder = job.remoteFolder
        let direction = job.direction
        do {
            switch (remoteItem, localFile) {
            case let (remoteItem?, nil):
                try await download(remoteItem, to: localFolder.appendingPathComponent(path))
                return .downloaded
            case let (nil, localFile?):
                try await upload(folder: remoteFolder, path: path, file: localFile)
                return .uploaded
            case let (remoteItem?, localFile?):
                let localSeconds = localFile.modifiedSeconds
                if direction == .newest && localSeconds == remoteItem.modifiedSeconds { return .unchanged }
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
                    return .unchanged
                }
                if direction.shouldUpload(local: localSeconds, remote: remoteItem.modifiedSeconds) {
                    try await upload(folder: remoteFolder, path: path, file: localFile)
                    return .uploaded
                } else {
                    try await download(remoteItem, to: localFile.url)
                    return .downloaded
                }
            case (nil, nil):
                return .unchanged
            }
        } catch {
            return .failed(error.localizedDescription)
        }
    }
}
