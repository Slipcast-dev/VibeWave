import Combine
import CoreAudio
import Foundation

/// Локальные выходы Core Audio и выбор для VibeWave. AudioDeviceID действителен
/// только до следующего подключения, поэтому в настройках сохраняется UID.
@MainActor
final class AudioOutputDevices: ObservableObject {
    struct Device: Equatable {
        let id: AudioDeviceID
        let uid: String
        let name: String
    }

    static let preferenceKey = "playback.outputDeviceUID"
    nonisolated private static let hardware = AudioObjectID(kAudioObjectSystemObject)

    @Published private(set) var available: [Device] = []
    @Published private(set) var preferredUID: String?
    @Published var usingSystemFallback = false
    var onRouteChange: (() -> Void)?

    private let defaults: UserDefaults
    private var listener: AudioObjectPropertyListenerBlock?
    private var observed: [AudioObjectPropertySelector] = []
    private var defaultID: AudioDeviceID?

    init(defaults: UserDefaults) {
        self.defaults = defaults
        preferredUID = defaults.string(forKey: Self.preferenceKey)
        refresh()
        let listener: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            DispatchQueue.main.async { self?.refresh() }
        }
        self.listener = listener
        for selector in [kAudioHardwarePropertyDevices, kAudioHardwarePropertyDefaultOutputDevice] {
            var address = Self.address(selector)
            if AudioObjectAddPropertyListenerBlock(Self.hardware, &address, .main, listener) == noErr {
                observed.append(selector)
            }
        }
    }

    deinit {
        guard let listener else { return }
        for selector in observed {
            var address = Self.address(selector)
            AudioObjectRemovePropertyListenerBlock(Self.hardware, &address, .main, listener)
        }
    }

    func id(for uid: String?) -> AudioDeviceID? {
        guard let uid else { return nil }
        return available.first { $0.uid == uid }?.id
    }

    func savePreference(_ uid: String?) {
        preferredUID = uid
        defaults.set(uid, forKey: Self.preferenceKey)
    }

    private func refresh() {
        let oldPreferred = id(for: preferredUID)
        let oldDefault = defaultID
        let devices = Self.devices()
        if available != devices { available = devices }
        defaultID = Self.systemDefaultID()
        if oldPreferred != id(for: preferredUID) || oldDefault != defaultID { onRouteChange?() }
    }

    nonisolated static func systemDefaultID() -> AudioDeviceID? {
        var address = address(kAudioHardwarePropertyDefaultOutputDevice)
        var id = AudioDeviceID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        let status = AudioObjectGetPropertyData(hardware, &address, 0, nil, &size, &id)
        return status == noErr && id != kAudioObjectUnknown ? id : nil
    }

    nonisolated private static func address(_ selector: AudioObjectPropertySelector,
                                            scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal)
        -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: kAudioObjectPropertyElementMain)
    }

    nonisolated private static func devices() -> [Device] {
        var address = address(kAudioHardwarePropertyDevices)
        var byteCount: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(hardware, &address, 0, nil, &byteCount) == noErr else { return [] }
        let idSize = MemoryLayout<AudioDeviceID>.size
        var ids = [AudioDeviceID](repeating: 0, count: Int(byteCount) / idSize)
        let status: OSStatus = ids.withUnsafeMutableBufferPointer { buffer in
            guard let data = buffer.baseAddress else { return noErr }
            return AudioObjectGetPropertyData(hardware, &address, 0, nil, &byteCount, data)
        }
        guard status == noErr else { return [] }
        var seen = Set<String>()
        return ids.prefix(Int(byteCount) / idSize).compactMap { id -> Device? in
            var output = Self.address(kAudioDevicePropertyStreams, scope: kAudioDevicePropertyScopeOutput)
            var size: UInt32 = 0
            guard AudioObjectGetPropertyDataSize(id, &output, 0, nil, &size) == noErr, size > 0,
                  let uid = string(kAudioDevicePropertyDeviceUID, from: id), seen.insert(uid).inserted,
                  let name = string(kAudioObjectPropertyName, from: id) else { return nil }
            return Device(id: id, uid: uid, name: name)
        }.sorted {
            let comparison = $0.name.localizedStandardCompare($1.name)
            return comparison == .orderedSame ? $0.uid < $1.uid : comparison == .orderedAscending
        }
    }

    nonisolated private static func string(_ property: AudioObjectPropertySelector, from id: AudioDeviceID) -> String? {
        var address = address(property)
        // HAL передаёт принадлежащую вызывающему ссылку CFString.
        var value: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout.size(ofValue: value))
        guard AudioObjectGetPropertyData(id, &address, 0, nil, &size, &value) == noErr else { return nil }
        return value?.takeRetainedValue() as String?
    }
}
