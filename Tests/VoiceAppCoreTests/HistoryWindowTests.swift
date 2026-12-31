import AppKit
import SwiftUI
@testable import VoiceApp
@testable import VoiceAppCore
import XCTest

@MainActor
final class HistoryWindowTests: XCTestCase {
    func testDeleteConfirmationDoesNotAttachATerminationBlockingSheet() async throws {
        _ = NSApplication.shared
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let history = DictationHistory(repository: SQLiteHistoryRepository(directory: directory),
                                       notifications: FakeNotifications())
        await history.start().value
        let host = NSHostingController(rootView: HistoryView().environmentObject(history))
        let window = NSWindow(contentViewController: host)
        window.isReleasedWhenClosed = false
        defer {
            if let sheet = window.attachedSheet { window.endSheet(sheet) }
            window.close()
        }
        window.orderBack(nil)
        history.requestDeleteAll()
        host.view.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(350))
        XCTAssertTrue(history.isDeleteConfirmationPresented)
        XCTAssertNil(window.attachedSheet, "AppKit blocks termination while a sheet is attached")
    }
}
