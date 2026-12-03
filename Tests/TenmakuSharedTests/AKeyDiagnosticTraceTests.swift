import CoreGraphics
import XCTest
@testable import TenmakuShared

final class AKeyDiagnosticTraceTests: XCTestCase {
    private let up = AKeyDiagnosticTrace.Snapshot(hidDown: false, sessionDown: false,
        secureInput: false, listenAllowed: true, tapEnabled: true)

    func testInitialDownAndChangedStateAreReportedWithoutInventingEvents() throws {
        var trace = AKeyDiagnosticTrace()
        var state = up
        state.hidDown = true
        let initial = try XCTUnwrap(trace.sample(state, now: 0))
        XCTAssertTrue(initial.contains("reason=initial"))
        XCTAssertTrue(initial.contains("hidDown=true sessionDown=false"))
        XCTAssertNil(trace.sample(state, now: 0.05))
        let released = try XCTUnwrap(trace.sample(up, now: 0.1))
        XCTAssertTrue(released.contains("reason=changed"))
        XCTAssertTrue(released.contains("hidDown=false"))
    }

    func testObservationGapsAndHealthChangesAreVisible() throws {
        var trace = AKeyDiagnosticTrace()
        _ = trace.sample(up, now: 0)
        XCTAssertTrue(try XCTUnwrap(trace.sample(up, now: 1)).contains("reason=sampling-gap"))
        var state = up
        state.secureInput = true
        state.listenAllowed = false
        state.tapEnabled = false
        let changed = try XCTUnwrap(trace.sample(state, now: 1.05))
        XCTAssertTrue(changed.contains("secureInput=true listenAllowed=false tapEnabled=false"))
    }

    func testOnlyAKeyEventsAreRecordedAndSyntheticSourceIsPreserved() throws {
        var trace = AKeyDiagnosticTrace()
        let event = try XCTUnwrap(CGEvent(source: nil))
        event.type = .keyDown
        event.setIntegerValueField(.keyboardEventKeycode, value: 1)
        XCTAssertNil(trace.event(type: .keyDown, event: event, snapshot: up))
        event.setIntegerValueField(.keyboardEventKeycode, value: 0)
        XCTAssertNil(trace.event(type: .mouseMoved, event: event, snapshot: up))
        XCTAssertNil(trace.event(type: .flagsChanged, event: event, snapshot: up))
        event.setIntegerValueField(.eventSourceUnixProcessID, value: 123)
        let line = try XCTUnwrap(trace.event(type: .keyDown, event: event, snapshot: up))
        XCTAssertTrue(line.contains("event=keyDown keyCode=0 sourcePID=123 sourceState=0"), line)
        XCTAssertTrue(try XCTUnwrap(trace.event(type: .keyUp, event: event, snapshot: up)).contains("event=keyUp"))
    }

    func testFirstRepeatIsReportedAndFurtherRepeatsAreSuppressedUntilRelease() throws {
        var trace = AKeyDiagnosticTrace()
        let event = try XCTUnwrap(CGEvent(source: nil))
        event.type = .keyDown
        event.setIntegerValueField(.keyboardEventKeycode, value: 0)
        event.setIntegerValueField(.keyboardEventAutorepeat, value: 1)
        XCTAssertTrue(try XCTUnwrap(trace.event(type: .keyDown, event: event, snapshot: up)).contains("repeat=true"))
        XCTAssertNil(trace.event(type: .keyDown, event: event, snapshot: up))
        event.setIntegerValueField(.eventSourceUnixProcessID, value: 124)
        XCTAssertNotNil(trace.event(type: .keyDown, event: event, snapshot: up))
        XCTAssertNotNil(trace.event(type: .keyUp, event: event, snapshot: up))
        XCTAssertNotNil(trace.event(type: .keyDown, event: event, snapshot: up))
    }
}
