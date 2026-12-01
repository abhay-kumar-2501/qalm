import Foundation
import QalmCore
import Testing

/// D1: `ForceFrame.touches` is additive; every existing call site keeps compiling and comparing.
@MainActor @Suite struct ForceContactTests {
    @Test func defaultInitHasNoTouchesAndStaysEqual() {
        let old = ForceFrame(grams: 40, normalized: 0.08, contacts: 1, timestamp: 2)
        #expect(old.touches.isEmpty)
        #expect(old == ForceFrame(grams: 40, normalized: 0.08, contacts: 1, timestamp: 2, touches: []))
        #expect(ForceFrame(grams: nil, normalized: 0.2, contacts: 0, timestamp: 0).grams == nil)
    }

    @Test func touchesTakePartInEquality() {
        let touch = ForceContact(id: 2, x: 0.1, y: 0.2, pressure: 40, majorAxis: 8, minorAxis: 7, angle: 1.5)
        let a = ForceFrame(grams: 40, normalized: 0.08, contacts: 1, timestamp: 2, touches: [touch])
        #expect(a != ForceFrame(grams: 40, normalized: 0.08, contacts: 1, timestamp: 2))
        #expect(a.touches.first == touch)
        // Axes and angle default to zero.
        #expect(ForceContact(id: 1, x: 0, y: 0, pressure: 1).majorAxis == 0)
    }

    @Test func fakeForceEmitsTouchesAsTheContactPathWould() {
        let force = FakeTrackpadForce()
        var frames: [ForceFrame] = []
        let token = force.start { frames.append($0) }
        force.emit(touches: [ForceContact(id: 1, x: 0.1, y: 0.1, pressure: 35),
                             ForceContact(id: 2, x: 0.5, y: 0.5, pressure: 15)], timestamp: 3)
        token.cancel()
        #expect(frames.count == 1)
        #expect(frames.first?.grams == 50)
        #expect(frames.first?.contacts == 2)
        #expect(frames.first?.normalized == 0.1)
        #expect(frames.first?.touches.map(\.id) == [1, 2])
    }
}
