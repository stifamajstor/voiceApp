import XCTest
@testable import VoiceApp

@MainActor
final class MicrophoneSelectionTests: XCTestCase {
    func testPinSurvivesDefaultChangesDisconnectAndRelaunchWithoutFallback() throws {
        let suite = "MicrophoneSelection.\(UUID())"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let builtIn = MicrophoneDevice(uid: "built-in", name: "Built-in microphone", deviceID: 10)
        let headset = MicrophoneDevice(uid: "headset", name: "Headset microphone", deviceID: 20)
        var inventory = MicrophoneInventory(devices: [builtIn, headset], defaultDeviceID: 10)
        let selection = MicrophoneSelection(defaults: defaults, readInventory: { inventory })
        XCTAssertEqual(try selection.deviceForRecording(), builtIn)
        selection.preferredUID = builtIn.uid
        inventory.defaultDeviceID = 20
        XCTAssertEqual(try selection.deviceForRecording(), builtIn, "A new system default cannot replace the pin")
        selection.setRecordingDevice(builtIn)
        selection.preferredUID = headset.uid
        XCTAssertEqual(selection.status, "Recording with Built-in microphone", "A setting change applies to the next capture")
        selection.setRecordingDevice(nil)
        XCTAssertEqual(try selection.deviceForRecording(), headset)
        inventory.devices = [builtIn]
        selection.refresh()
        XCTAssertThrowsError(try selection.deviceForRecording()) {
            XCTAssertTrue($0 is MicrophoneSelection.SelectionError)
        }
        XCTAssertEqual(selection.preferredUID, "headset")
        XCTAssertTrue(selection.status.contains("Headset microphone"))
        XCTAssertTrue(selection.status.contains("unavailable"))
        let relaunched = MicrophoneSelection(defaults: defaults, readInventory: { inventory })
        XCTAssertEqual(relaunched.preferredUID, "headset")
        XCTAssertThrowsError(try relaunched.deviceForRecording())
        let reconnected = MicrophoneDevice(uid: "headset", name: "Headset microphone", deviceID: 99)
        inventory.devices.append(reconnected)
        XCTAssertEqual(try relaunched.deviceForRecording(), reconnected, "Reconnection resolves the stable UID to the new device ID")
        relaunched.preferredUID = ""
        inventory.defaultDeviceID = 10
        XCTAssertEqual(try relaunched.deviceForRecording(), builtIn)
        inventory.defaultDeviceID = 99
        XCTAssertEqual(try relaunched.deviceForRecording(), reconnected)
    }

    func testMissingSystemDefaultDoesNotPickAnArbitraryDevice() {
        let suite = "MicrophoneSelection.\(UUID())"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let selection = MicrophoneSelection(defaults: defaults, readInventory: {
            MicrophoneInventory(devices: [.init(uid: "connected", name: "Connected", deviceID: 10)], defaultDeviceID: nil)
        })
        XCTAssertThrowsError(try selection.deviceForRecording())
        XCTAssertTrue(selection.status.contains("System default"))
    }
}
