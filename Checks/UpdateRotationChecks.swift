import Foundation
import os
import VibeWaveCore

extension RegressionChecks {
    /// На CI используется одноразовая тестовая пара. При приёмке выпуска
    /// то же приложение проверяется с ключом из реально собранного .app.
    static func checkUpdateKeyRotation(in support: URL) throws {
        let environment = ProcessInfo.processInfo.environment
        let legitimate: UpdateManifest
        let configuration: Updater.Configuration
        if let manifestPath = environment["VIBEWAVE_CHECK_FUTURE_MANIFEST"],
           let bundlePath = environment["VIBEWAVE_CHECK_UPDATE_BUNDLE"],
           let archivePath = environment["VIBEWAVE_CHECK_FUTURE_ARCHIVE"] {
            guard let bundle = Bundle(url: URL(fileURLWithPath: bundlePath)),
                  let packaged = Updater.Configuration.fromBundle(bundle) else {
                throw CocoaError(.fileReadCorruptFile)
            }
            legitimate = try JSONDecoder().decode(UpdateManifest.self,
                from: Data(contentsOf: URL(fileURLWithPath: manifestPath)))
            configuration = packaged
            // Распаковка и проверка настоящего архива выполняются в тестовом каталоге.
            _ = try UpdateInstaller.prepare(archive: URL(fileURLWithPath: archivePath), manifest: legitimate,
                                            publicKeys: configuration.publicKeys, bundleIdentifier: configuration.bundleIdentifier,
                                            workDirectory: support.appendingPathComponent("RotatedUpdate", isDirectory: true))
        } else {
            let trusted = UpdateSignature.generateKeyPair()
            let feed = URL(string: "https://update-test.invalid/update.json")!
            let future = UpdateManifest(version: "4.2.1", url: feed.appendingPathComponent("future.zip"),
                                        sha256: "", signature: "")
            legitimate = try UpdateSignature.signManifest(future, privateKey: trusted.privateKey)
            configuration = Updater.Configuration(feedURL: feed, publicKeys: [trusted.publicKey],
                                                   bundleURL: support, bundleIdentifier: "local.vibewave.player",
                                                   currentVersion: "4.2.0")
        }

        let model = PlayerModel(supportDirectory: support.appendingPathComponent("UpdateRotation"))
        let settings = URLSessionConfiguration.ephemeral
        settings.protocolClasses = [RotationFeedStub.self]
        let session = URLSession(configuration: settings)
        defer { session.invalidateAndCancel() }

        try RotationFeedStub.payload.withLock { $0 = try JSONEncoder().encode(legitimate) }
        var offeredVersion: String?
        let updater = Updater(model: model, configuration: configuration, session: session) { manifest in
            offeredVersion = manifest.version
            return false
        }
        updater.checkOnLaunch { true }
        waitFor { updater.status == .deferred || updater.status == .failed || updater.status == .noCompatibleUpdate }
        precondition(updater.status == .deferred && offeredVersion == legitimate.version,
                     "Подписанный более новый выпуск должен появиться при автопроверке")

        let unrelated = UpdateSignature.generateKeyPair()
        let untrusted = try UpdateSignature.signManifest(legitimate, privateKey: unrelated.privateKey)
        try RotationFeedStub.payload.withLock { $0 = try JSONEncoder().encode(untrusted) }
        offeredVersion = nil
        updater.checkNow()
        waitFor { updater.status == .failed || offeredVersion != nil }
        precondition(updater.status == .failed && offeredVersion == nil,
                     "Подпись другим ключом должна отклоняться до предложения обновления")
        print("PASS: automatic update prompt for a newer release with the new key; rejection of an untrusted key")
    }
}

/// В тест попадает только заданный JSON, сетевых обращений нет.
private final class RotationFeedStub: URLProtocol {
    static let payload = OSAllocatedUnfairLock(initialState: Data())

    override class func canInit(with request: URLRequest) -> Bool { request.url?.scheme == "https" }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let url = request.url,
              let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil) else {
            client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
            return
        }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Self.payload.withLock { $0 })
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}
