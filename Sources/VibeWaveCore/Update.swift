import CryptoKit
import Foundation

/// Версия вида «2.0.0». Недостающие части равны нулю, суффиксы после «-» и «+» не учитываются.
public struct AppVersion: Comparable, CustomStringConvertible, Sendable {
    public let parts: [Int]

    public init?(_ string: String) {
        let trimmed = string.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty, !trimmed.contains("/"), !trimmed.contains("\\"), !trimmed.contains("..") else { return nil }
        let stripped = (trimmed.first == "v" || trimmed.first == "V") ? trimmed.dropFirst() : trimmed[...]
        let core = stripped.split(maxSplits: 1, omittingEmptySubsequences: false, whereSeparator: { $0 == "-" || $0 == "+" }).first.map(String.init) ?? ""
        let rawParts = core.split(separator: ".", omittingEmptySubsequences: false)
        guard !rawParts.isEmpty, rawParts.count <= 4 else { return nil }
        var parsed: [Int] = []
        parsed.reserveCapacity(rawParts.count)
        for part in rawParts {
            guard !part.isEmpty, part.allSatisfy({ $0 >= "0" && $0 <= "9" }), let value = Int(part) else { return nil }
            parsed.append(value)
        }
        parts = parsed
    }

    public var description: String { parts.map(String.init).joined(separator: ".") }

    public static func < (lhs: AppVersion, rhs: AppVersion) -> Bool {
        for index in 0..<max(lhs.parts.count, rhs.parts.count) {
            let left = index < lhs.parts.count ? lhs.parts[index] : 0
            let right = index < rhs.parts.count ? rhs.parts[index] : 0
            if left != right { return left < right }
        }
        return false
    }

    public static func == (lhs: AppVersion, rhs: AppVersion) -> Bool { !(lhs < rhs) && !(rhs < lhs) }
}

/// Описание обновления `update.json`, которое публикуется в каждом релизе.
/// Подпись Ed25519 ставится на байты архива: подменённый архив или чужая сборка не пройдут проверку.
public struct UpdateManifest: Codable, Equatable, Sendable {
    public var version: String
    /// Адрес ZIP-архива с VibeWave.app.
    public var url: URL
    /// SHA-256 архива в шестнадцатеричном виде.
    public var sha256: String
    /// Подпись архива Ed25519 в Base64.
    public var signature: String
    public var minimumSystemVersion: String
    /// Короткое описание изменений по кодам языков («ru», «en»).
    public var notes: [String: String]
    /// Подпись Ed25519 всех полей описания (`signedContent`) в Base64. Без неё нельзя было бы
    /// доверять тексту заметок и системным требованиям: подпись архива их не покрывает.
    public var manifestSignature: String?

    public init(version: String, url: URL, sha256: String, signature: String,
                minimumSystemVersion: String = "13.0", notes: [String: String] = [:], manifestSignature: String? = nil) {
        self.version = version
        self.url = url
        self.sha256 = sha256
        self.signature = signature
        self.minimumSystemVersion = minimumSystemVersion
        self.notes = notes
        self.manifestSignature = manifestSignature
    }

    private enum CodingKeys: String, CodingKey {
        case version, url, sha256, signature, minimumSystemVersion, notes, manifestSignature
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        version = try container.decode(String.self, forKey: .version)
        url = try container.decode(URL.self, forKey: .url)
        sha256 = try container.decode(String.self, forKey: .sha256)
        signature = try container.decode(String.self, forKey: .signature)
        minimumSystemVersion = try container.decodeIfPresent(String.self, forKey: .minimumSystemVersion) ?? "13.0"
        notes = try container.decodeIfPresent([String: String].self, forKey: .notes) ?? [:]
        manifestSignature = try container.decodeIfPresent(String.self, forKey: .manifestSignature)
    }

    /// Однозначная запись полей для подписи: каждое значение с длиной в байтах UTF-8,
    /// заметки по возрастанию кода языка. Не зависит от форматирования JSON.
    public var signedContent: Data {
        var result = Data("VibeWave update manifest v1\n".utf8)
        func field(_ value: String) {
            result.append(contentsOf: "\(value.utf8.count):".utf8)
            result.append(contentsOf: value.utf8)
            result.append(0x0A)
        }
        for value in [version, url.absoluteString, sha256.lowercased(), signature, minimumSystemVersion] { field(value) }
        field(String(notes.count))
        for key in notes.keys.sorted() {
            field(key)
            field(notes[key] ?? "")
        }
        return result
    }

    /// Обновление предлагается, только если версия новее текущей, система подходит,
    /// а архив скачивается по HTTPS (или из локального файла в проверках).
    public func isOffered(currentVersion: String, systemVersion: OperatingSystemVersion) -> Bool {
        let isHTTPS = url.scheme?.lowercased() == "https" && !(url.host?.isEmpty ?? true)
        guard let offered = AppVersion(version), let current = AppVersion(currentVersion), current < offered,
              let minimum = AppVersion(minimumSystemVersion),
              isHTTPS || url.isFileURL else { return false }
        let major = max(0, systemVersion.majorVersion)
        let minor = max(0, systemVersion.minorVersion)
        let patch = max(0, systemVersion.patchVersion)
        guard let system = AppVersion("\(major).\(minor).\(patch)") else { return false }
        return !(system < minimum)
    }

    public func notes(for language: AppLanguage) -> String? {
        notes[language.rawValue] ?? notes["en"]
    }
}

/// Подпись и проверка архивов обновления (Ed25519, CryptoKit).
public enum UpdateSignature {
    public enum Failure: Error, Equatable {
        case badPublicKey, badSignature, checksumMismatch, signatureMismatch
    }

    public static func sha256Hex(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    /// Проверяет контрольную сумму и подпись архива. Ключ — 32 байта открытого ключа в Base64.
    public static func verify(_ archive: Data, manifest: UpdateManifest, publicKey: String) throws {
        try verify(archive, manifest: manifest, publicKeys: [publicKey])
    }

    /// Подпись принимается, если её подтверждает любой из ключей: так приложение
    /// переходит на новый ключ, продолжая принимать обновления, подписанные прежним.
    public static func verify(_ archive: Data, manifest: UpdateManifest, publicKeys: [String]) throws {
        guard sha256Hex(archive) == manifest.sha256.lowercased() else { throw Failure.checksumMismatch }
        try check(Data(base64Encoded: manifest.signature), for: archive, publicKeys: publicKeys)
    }

    /// Проверяет подпись самого описания обновления. Описание без подписи отклоняется.
    public static func verifyManifest(_ manifest: UpdateManifest, publicKeys: [String]) throws {
        guard let signature = manifest.manifestSignature else { throw Failure.badSignature }
        try check(Data(base64Encoded: signature), for: manifest.signedContent, publicKeys: publicKeys)
    }

    /// Подписывает описание целиком; вызывается после заполнения всех остальных полей.
    public static func signManifest(_ manifest: UpdateManifest, privateKey: String) throws -> UpdateManifest {
        var signed = manifest
        signed.manifestSignature = try sign(manifest.signedContent, privateKey: privateKey)
        return signed
    }

    private static func check(_ signature: Data?, for message: Data, publicKeys: [String]) throws {
        let keys = publicKeys.compactMap { Data(base64Encoded: $0).flatMap { try? Curve25519.Signing.PublicKey(rawRepresentation: $0) } }
        guard !keys.isEmpty, keys.count == publicKeys.count else { throw Failure.badPublicKey }
        guard let signature = signature else { throw Failure.badSignature }
        guard keys.contains(where: { $0.isValidSignature(signature, for: message) }) else { throw Failure.signatureMismatch }
    }

    /// Подпись архива закрытым ключом (32 байта в Base64). Используется скриптом выпуска и проверками.
    public static func sign(_ archive: Data, privateKey: String) throws -> String {
        guard let keyData = Data(base64Encoded: privateKey),
              let key = try? Curve25519.Signing.PrivateKey(rawRepresentation: keyData) else { throw Failure.badPublicKey }
        return try key.signature(for: archive).base64EncodedString()
    }

    /// Новая пара ключей: (закрытый, открытый) в Base64.
    public static func generateKeyPair() -> (privateKey: String, publicKey: String) {
        let key = Curve25519.Signing.PrivateKey()
        return (key.rawRepresentation.base64EncodedString(), key.publicKey.rawRepresentation.base64EncodedString())
    }

    public static func publicKey(forPrivateKey privateKey: String) throws -> String {
        guard let keyData = Data(base64Encoded: privateKey),
              let key = try? Curve25519.Signing.PrivateKey(rawRepresentation: keyData) else { throw Failure.badPublicKey }
        return key.publicKey.rawRepresentation.base64EncodedString()
    }
}
