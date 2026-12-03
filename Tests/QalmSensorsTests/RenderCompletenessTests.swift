import QalmRenderKit
import Testing

/// Render completeness for this target (docs/UI-REDESIGN-PRD.md 10.2). Always on and pure data:
/// the registration list must name only surfaces this target owns, and must cover every required
/// state of each surface in `enforced`. During a render run it also writes the files the list
/// must produce, which scripts/render.sh then checks for. This target owns no surface (sensors have no UI); the files exist so every non-Autopilot target has the same seam.
@Suite struct RenderCompletenessTests {
    static let target = "QalmSensorsTests"
    /// Every state `RedesignRenders` renders, per surface. Empty in P0.
    static let registered: [SurfaceID: [String]] = [:]
    /// Surfaces whose required states must all be registered: add a surface when its phase lands.
    static let enforced: Set<SurfaceID> = []

    @Test func registrationCoversOwnedSurfaces() throws {
        #expect(RenderCompleteness.problems(target: Self.target, registered: Self.registered, enforced: Self.enforced) == [])
        try RenderCompleteness.writeManifest(target: Self.target, registered: Self.registered)
    }
}
