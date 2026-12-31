import AudioToolbox
import Combine
import CoreAudio
import Foundation

struct MicrophoneDevice: Identifiable, Equatable {
    let uid: String
    let name: String
    let deviceID: AudioDeviceID
    var id: String { uid }
}

struct MicrophoneInventory {
    var devices: [MicrophoneDevice]
    var defaultDeviceID: AudioDeviceID?
}

@MainActor
final class MicrophoneSelection: ObservableObject {
    static let shared = MicrophoneSelection()
    static let preferredUIDKey = "preferredMicrophoneUID"
    private static let preferredNameKey = "preferredMicrophoneName"

    enum SelectionError: LocalizedError {
        case unavailable(String)
        var errorDescription: String? {
            switch self {
            case .unavailable(let name):
                return "Microphone unavailable: \(name). Reconnect it or choose another input in Settings."
            }
        }
    }

    @Published var preferredUID: String {
        didSet {
            defaults.set(preferredUID, forKey: Self.preferredUIDKey)
            if let device = inventory.devices.first(where: { $0.uid == preferredUID }) {
                defaults.set(device.name, forKey: Self.preferredNameKey)
            }
        }
    }
    @Published private(set) var inventory: MicrophoneInventory
    @Published private(set) var recordingDevice: MicrophoneDevice?
    private let defaults: UserDefaults
    private let readInventory: () -> MicrophoneInventory
    private var poll: Timer?

    init(defaults: UserDefaults = .standard, readInventory: @escaping () -> MicrophoneInventory = { SystemMicrophones.read() }) {
        self.defaults = defaults
        self.readInventory = readInventory
        preferredUID = defaults.string(forKey: Self.preferredUIDKey) ?? ""
        inventory = readInventory()
    }

    var selectedDevice: MicrophoneDevice? {
        if preferredUID.isEmpty {
            return inventory.devices.first { $0.deviceID == inventory.defaultDeviceID }
        }
        return inventory.devices.first { $0.uid == preferredUID }
    }

    var unavailableName: String {
        preferredUID.isEmpty ? "System default" : defaults.string(forKey: Self.preferredNameKey) ?? "Selected microphone"
    }

    var status: String {
        if let recordingDevice { return "Recording with \(recordingDevice.name)" }
        if let selectedDevice { return "Active input: \(selectedDevice.name)" }
        return SelectionError.unavailable(unavailableName).localizedDescription
    }

    func refresh() { inventory = readInventory() }

    func startMonitoring() {
        guard poll == nil else { return }
        poll = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.refresh() }
        }
    }

    func deviceForRecording() throws -> MicrophoneDevice {
        refresh()
        guard let device = selectedDevice else { throw SelectionError.unavailable(unavailableName) }
        return device
    }

    func setRecordingDevice(_ device: MicrophoneDevice?) { recordingDevice = device }
}

private enum SystemMicrophones {
    static func read() -> MicrophoneInventory {
        var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDevices,
            mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size) == noErr else {
            return MicrophoneInventory(devices: [], defaultDeviceID: nil)
        }
        var ids = [AudioDeviceID](repeating: 0, count: Int(size) / MemoryLayout<AudioDeviceID>.size)
        guard !ids.isEmpty else { return MicrophoneInventory(devices: [], defaultDeviceID: nil) }
        let status = ids.withUnsafeMutableBytes {
            AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, $0.baseAddress!)
        }
        guard status == noErr else { return MicrophoneInventory(devices: [], defaultDeviceID: nil) }
        let devices = ids.compactMap { id -> MicrophoneDevice? in
            guard hasInput(id), let uid = stringProperty(kAudioDevicePropertyDeviceUID, device: id),
                  let name = stringProperty(kAudioObjectPropertyName, device: id) else { return nil }
            return MicrophoneDevice(uid: uid, name: name, deviceID: id)
        }.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        var defaultID = AudioDeviceID(kAudioObjectUnknown)
        size = UInt32(MemoryLayout<AudioDeviceID>.size)
        address.mSelector = kAudioHardwarePropertyDefaultInputDevice
        let defaultStatus = AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &defaultID)
        return MicrophoneInventory(devices: devices,
            defaultDeviceID: defaultStatus == noErr && defaultID != kAudioObjectUnknown ? defaultID : nil)
    }

    private static func stringProperty(_ selector: AudioObjectPropertySelector, device: AudioDeviceID) -> String? {
        var address = AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain)
        var value: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard AudioObjectGetPropertyData(device, &address, 0, nil, &size, &value) == noErr else { return nil }
        return value?.takeRetainedValue() as String?
    }

    private static func hasInput(_ device: AudioDeviceID) -> Bool {
        var address = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyStreamConfiguration,
            mScope: kAudioDevicePropertyScopeInput, mElement: kAudioObjectPropertyElementMain)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(device, &address, 0, nil, &size) == noErr,
              size >= MemoryLayout<AudioBufferList>.size else { return false }
        let storage = UnsafeMutableRawPointer.allocate(byteCount: Int(size), alignment: MemoryLayout<AudioBufferList>.alignment)
        defer { storage.deallocate() }
        guard AudioObjectGetPropertyData(device, &address, 0, nil, &size, storage) == noErr else { return false }
        return UnsafeMutableAudioBufferListPointer(storage.assumingMemoryBound(to: AudioBufferList.self))
            .contains { $0.mNumberChannels > 0 }
    }
}
