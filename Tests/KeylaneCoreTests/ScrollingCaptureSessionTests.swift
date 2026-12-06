import XCTest
@testable import KeylaneCore

final class ScrollingCaptureSessionTests: XCTestCase {
    func testGlobalShortcutUsesLiveExternalAppAndLauncherUsesCachedApp() {
        XCTAssertEqual(ScrollingCaptureSession.target(current: 20, cached: 10, own: 1), 20)
        XCTAssertEqual(ScrollingCaptureSession.target(current: 1, cached: 10, own: 1), 10)
        XCTAssertNil(ScrollingCaptureSession.target(current: nil, cached: 10, own: 1))
        XCTAssertNil(ScrollingCaptureSession.target(current: 1, cached: 1, own: 1))
        XCTAssertNil(ScrollingCaptureSession.target(current: 1, cached: nil, own: 1))
    }

    func testExportFailurePreservesPollingGenerationAndCanCaptureAdditionalFrames() {
        var session = ScrollingCaptureSession()
        session.begin(target: 20); session.ready()
        let pollingToken = session.generation
        XCTAssertTrue(session.permitsSample(pollingToken, foreground: 20, targetAlive: true, permission: true))
        XCTAssertTrue(session.beginExport())
        XCTAssertTrue(session.isCurrent(pollingToken)) // Poll loop must survive both export and failure.
        XCTAssertFalse(session.permitsSample(pollingToken, foreground: 20, targetAlive: true, permission: true))
        session.resume() // Continue cannot race an in-flight export.
        XCTAssertEqual(session.phase, .exporting)
        session.exportFailed()
        XCTAssertEqual(session.phase, .paused)
        session.resume()
        XCTAssertTrue(session.permitsSample(pollingToken, foreground: 20, targetAlive: true, permission: true))
        XCTAssertTrue(session.beginExport()) // Retrying export is still supported.
        session.end()
        XCTAssertFalse(session.isCurrent(pollingToken))
    }

    func testForegroundSwitchPermissionLossAndTerminatedTargetRejectLateWork() {
        var session = ScrollingCaptureSession()
        session.begin(target: 20); session.ready()
        let token = session.generation
        XCTAssertFalse(session.permitsSample(token, foreground: 30, targetAlive: true, permission: true))
        XCTAssertFalse(session.permitsSample(token, foreground: nil, targetAlive: true, permission: true))
        XCTAssertFalse(session.permitsSample(token, foreground: 20, targetAlive: false, permission: true))
        XCTAssertFalse(session.permitsSample(token, foreground: 20, targetAlive: true, permission: false))
        let pendingFrame = session.sampleGeneration
        session.pause()
        XCTAssertFalse(session.permitsSample(token, foreground: 20, targetAlive: true, permission: true))
        session.resume() // Switching away and back cannot admit a frame started before the pause.
        XCTAssertNotEqual(session.sampleGeneration, pendingFrame)
        XCTAssertTrue(session.permitsSample(token, foreground: 20, targetAlive: true, permission: true))
        session.end(); session.begin(target: 30); session.ready()
        XCTAssertFalse(session.permitsSample(token, foreground: 30, targetAlive: true, permission: true))
    }

    func testStartupFailureOrClosingPanelEndsAndInvalidatesSession() {
        var session = ScrollingCaptureSession()
        session.begin(target: 20)
        let startupToken = session.generation
        XCTAssertFalse(session.permitsSample(startupToken, foreground: 20, targetAlive: true, permission: true))
        session.end()
        session.ready(); session.resume(); session.exportFailed()
        XCTAssertEqual(session.phase, .ended)
        XCTAssertFalse(session.isCurrent(startupToken))
        XCTAssertFalse(session.beginExport())
        session.begin(target: 30); session.ready()
        let captureToken = session.generation
        session.end(); session.end() // Closing after cancel is idempotent for late work.
        XCTAssertNil(session.targetPID)
        XCTAssertFalse(session.isCurrent(captureToken))
    }
}
