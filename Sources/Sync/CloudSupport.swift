import Foundation
import Security

/// Values injected at build time (GitHub secrets -> build settings -> Info.plist).
enum AppConfig {
    private static func value(_ key: String) -> String {
        let raw = (Bundle.main.object(forInfoDictionaryKey: key) as? String) ?? ""
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.hasPrefix("$(") ? "" : trimmed
    }

    static var oneDriveClientID: String { value("LROneDriveClientID") }
    static var googleClientID: String { value("LRGoogleClientID") }
    static var googleClientSecret: String { value("LRGoogleClientSecret") }
}

enum SyncError: LocalizedError {
    case notSignedIn
    case message(String)
    case http(String, Int, Data)

    var errorDescription: String? {
        switch self {
        case .notSignedIn:
            return L("Chưa đăng nhập")
        case let .message(text):
            return text
        case let .http(operation, code, data):
            let body = String(data: data.prefix(300), encoding: .utf8) ?? ""
            return L("%@ lỗi %lld %@", operation, code, body)
        }
    }
}

/// Which copy wins when the device copy and the cloud copy differ.
enum SyncDirection {
    /// The most recently modified copy wins (automatic sync).
    case newest
    /// Always keep the copy on this device.
    case preferLocal
    /// Always keep the cloud copy.
    case preferRemote

    func shouldUpload(local: Int64, remote: Int64) -> Bool {
        switch self {
        case .newest: return local > remote
        case .preferLocal: return true
        case .preferRemote: return false
        }
    }
}

struct SyncStats {
    var uploaded = 0
    var downloaded = 0
    var failed = 0
    var firstError: String?
    /// "↑ saves/Game.srm", "↓ …", "✗ … (error)": what this sync did, file by file.
    var log: [String] = []

    mutating func add(_ other: SyncStats) {
        uploaded += other.uploaded
        downloaded += other.downloaded
        failed += other.failed
        if firstError == nil { firstError = other.firstError }
        log += other.log
    }
}

struct DeviceCodeInfo {
    let deviceCode: String
    let userCode: String
    let verificationURL: String
    let expiresIn: Int
    let interval: Int
}

enum PollResult {
    case pending
    case slowDown
    case success
    case expired
    case failure(String)
}

protocol CloudProvider: AnyObject {
    var name: String { get }
    /// False when the build has no client id for this service.
    var isAvailable: Bool { get }
    var isSignedIn: Bool { get }
    var accountName: String? { get }
    func requestDeviceCode() async throws -> DeviceCodeInfo
    func poll(_ code: DeviceCodeInfo) async -> PollResult
    func signOut()
    /// True when the provider keeps sub folders, which states/<core>/... needs.
    var syncsStates: Bool { get }
    /// Syncs localFolder with remoteFolder. `include` limits the relative paths taken into account.
    func sync(
        localFolder: URL,
        remoteFolder: String,
        direction: SyncDirection,
        include: ((String) -> Bool)?
    ) async throws -> SyncStats
    /// Deletes files (relative to remoteFolder) from the cloud. Files that are not there are ignored.
    func delete(remoteFolder: String, paths: [String]) async throws
}

// MARK: - HTTP

enum HTTP {
    static let session: URLSession = {
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 60
        config.timeoutIntervalForResource = 300
        return URLSession(configuration: config)
    }()

    static func encode(_ value: String) -> String {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        return value.addingPercentEncoding(withAllowedCharacters: allowed) ?? value
    }

    /// POST application/x-www-form-urlencoded, returns the JSON body (whatever the status).
    static func form(_ url: String, _ params: [String: String]) async throws -> [String: Any] {
        guard let target = URL(string: url) else { throw SyncError.message(L("URL không hợp lệ")) }
        var request = URLRequest(url: target)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.httpBody = params
            .map { "\(encode($0.key))=\(encode($0.value))" }
            .joined(separator: "&")
            .data(using: .utf8)
        let (data, _) = try await session.data(for: request)
        return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
    }

    static func json(_ data: Data) -> [String: Any] {
        (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
    }
}

extension Dictionary where Key == String, Value == Any {
    func int(_ key: String) -> Int? {
        if let number = self[key] as? NSNumber { return number.intValue }
        if let text = self[key] as? String { return Int(text) }
        return nil
    }

    func int64(_ key: String) -> Int64? {
        if let number = self[key] as? NSNumber { return number.int64Value }
        if let text = self[key] as? String { return Int64(text) }
        return nil
    }
}

extension Data {
    mutating func append(_ text: String) {
        append(Data(text.utf8))
    }
}

// MARK: - Secure storage (Keychain, falls back to UserDefaults if the keychain is unavailable)

enum SecureStore {
    private static let service = "LemuroidiOS"

    private static func query(_ key: String) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: key,
        ]
    }

    static func set(_ value: String?, for key: String) {
        SecItemDelete(query(key) as CFDictionary)
        UserDefaults.standard.removeObject(forKey: "secure.\(key)")
        guard let value else { return }
        var item = query(key)
        item[kSecValueData as String] = Data(value.utf8)
        item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
        if SecItemAdd(item as CFDictionary, nil) != errSecSuccess {
            UserDefaults.standard.set(value, forKey: "secure.\(key)")
        }
    }

    static func get(_ key: String) -> String? {
        var request = query(key)
        request[kSecReturnData as String] = true
        request[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        if SecItemCopyMatching(request as CFDictionary, &result) == errSecSuccess,
           let data = result as? Data,
           let text = String(data: data, encoding: .utf8) {
            return text
        }
        return UserDefaults.standard.string(forKey: "secure.\(key)")
    }
}

/// OAuth tokens of one provider.
final class TokenStore {
    private let prefix: String

    init(prefix: String) { self.prefix = prefix }

    var refreshToken: String? { SecureStore.get("\(prefix).refresh") }

    var accountName: String? {
        get { UserDefaults.standard.string(forKey: "\(prefix).account") }
        set { UserDefaults.standard.set(newValue, forKey: "\(prefix).account") }
    }

    /// Access token if it is still valid for at least 5 minutes.
    var validAccessToken: String? {
        let expiresAt = UserDefaults.standard.double(forKey: "\(prefix).expires")
        guard Date().timeIntervalSince1970 < expiresAt - 300 else { return nil }
        return SecureStore.get("\(prefix).access")
    }

    func store(_ json: [String: Any]) {
        if let access = json["access_token"] as? String {
            SecureStore.set(access, for: "\(prefix).access")
            let expiresIn = Double(json.int("expires_in") ?? 3600)
            UserDefaults.standard.set(Date().timeIntervalSince1970 + expiresIn, forKey: "\(prefix).expires")
        }
        if let refresh = json["refresh_token"] as? String, !refresh.isEmpty {
            SecureStore.set(refresh, for: "\(prefix).refresh")
        }
    }

    func clear() {
        SecureStore.set(nil, for: "\(prefix).access")
        SecureStore.set(nil, for: "\(prefix).refresh")
        UserDefaults.standard.removeObject(forKey: "\(prefix).expires")
        UserDefaults.standard.removeObject(forKey: "\(prefix).account")
    }
}

// MARK: - Local files

struct LocalFile {
    let url: URL
    let size: Int64
    let modified: Date

    var modifiedMillis: Int64 { Int64((modified.timeIntervalSince1970 * 1000).rounded()) }
    var modifiedSeconds: Int64 { Int64(modified.timeIntervalSince1970.rounded(.down)) }
}

enum LocalFiles {
    /// Regular, non-empty files under `folder`, keyed by relative path with "/" separators.
    static func list(_ folder: URL) -> [String: LocalFile] {
        var result: [String: LocalFile] = [:]
        let fm = FileManager.default
        guard let enumerator = fm.enumerator(atPath: folder.path) else { return result }
        while let relative = enumerator.nextObject() as? String {
            let name = (relative as NSString).lastPathComponent
            if name.hasPrefix(".") || name.hasSuffix(".tmp") { continue }
            let url = folder.appendingPathComponent(relative)
            guard let attributes = try? fm.attributesOfItem(atPath: url.path),
                  (attributes[.type] as? FileAttributeType) == .typeRegular,
                  let size = (attributes[.size] as? NSNumber)?.int64Value, size > 0,
                  let modified = attributes[.modificationDate] as? Date
            else { continue }
            result[relative] = LocalFile(url: url, size: size, modified: modified)
        }
        return result
    }

    static func write(_ data: Data, to url: URL, modified: Date) throws {
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try data.write(to: url, options: .atomic)
        setModified(url, modified)
    }

    /// Writes a file that came from the cloud, unless the game being played owns it: a sync that runs
    /// during a game never replaces that game's save or states (the next sync settles them).
    static func writeDownloaded(_ data: Data, to url: URL, modified: Date) throws {
        guard !PlayingGameFiles.shared.contains(url) else { return }
        try write(data, to: url, modified: modified)
    }

    static func setModified(_ url: URL, _ date: Date) {
        try? FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: url.path)
    }
}

enum CloudDates {
    private static let plain: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        return formatter
    }()

    private static let fractional: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter
    }()

    static func parse(_ text: String?) -> Date? {
        guard let text else { return nil }
        return fractional.date(from: text) ?? plain.date(from: text)
    }

    /// "2026-12-04T10:00:00Z"
    static func seconds(_ epochSeconds: Int64) -> String {
        plain.string(from: Date(timeIntervalSince1970: TimeInterval(epochSeconds)))
    }

    /// "2026-12-04T10:00:00.123Z"
    static func millis(_ epochMillis: Int64) -> String {
        fractional.string(from: Date(timeIntervalSince1970: TimeInterval(epochMillis) / 1000))
    }
}
