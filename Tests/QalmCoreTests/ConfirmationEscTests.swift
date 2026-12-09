import AppKit
import Testing
@testable import QalmCore

@MainActor @Suite struct ConfirmationEscTests {
    private func alert(_ style: ConfirmationRequest.Style = .destructive) -> NSAlert {
        _ = NSApplication.shared
        return ConfirmationPresenter.makeAlert(
            ConfirmationRequest(title: "Delete?", message: "Gone.", confirmTitle: "Delete", style: style))
    }

    @Test func returnAndEscBothAnswerCancel() {
        for style in [ConfirmationRequest.Style.destructive, .outward, .normal] {
            let buttons = alert(style).buttons
            #expect(buttons.count == 3)
            // Cancel is the Return button.
            #expect(buttons[0].title == "Cancel")
            #expect(buttons[0].keyEquivalent == "\r")
            #expect(buttons[0].keyEquivalentModifierMask.isEmpty)
            // Esc has its own, hidden, button; it is not the confirm button.
            #expect(buttons[2].keyEquivalent == "\u{1b}")
            #expect(buttons[2].isHidden)
        }
    }

    @Test func onlyCommandReturnConfirms() {
        let buttons = alert().buttons
        #expect(buttons[1].title == "Delete")
        #expect(buttons[1].keyEquivalent == "\r")
        #expect(buttons[1].keyEquivalentModifierMask == [.command])
        #expect(ConfirmationPresenter.isConfirmed(.alertSecondButtonReturn))
        #expect(!ConfirmationPresenter.isConfirmed(.alertFirstButtonReturn))
        #expect(!ConfirmationPresenter.isConfirmed(.alertThirdButtonReturn))
    }
}
