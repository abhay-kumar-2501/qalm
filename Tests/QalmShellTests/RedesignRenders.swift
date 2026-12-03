import Foundation
import QalmRenderKit
import SwiftUI
import Testing
@testable import qalm

/// Redesign renders for this target (docs/UI-REDESIGN-PRD.md section 10). Surfaces this target owns: menu, settings, onboarding, cheat, whatsNew.
/// Empty in P0: the owner of each surface adds one test per state listed in
/// `RenderCompletenessTests.registered`, each calling `Render.png(_:id:state:size:)`. Skips
/// unless QALM_RENDER_DIR is set (scripts/render.sh), so plain test runs and CI stay fast.
@MainActor @Suite(.enabled(if: Render.isEnabled), .serialized)
struct RedesignRenders {}
