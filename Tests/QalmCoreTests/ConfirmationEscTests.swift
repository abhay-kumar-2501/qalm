import AppKit
import Testing
@testable import QalmCore

@MainActor @Suite struct ConfirmationEscTests {
    private func alert(_ style: ConfirmationRequest.Style = .destructive) -> NSAlert {
        _ = NSApplication.shared
        return ConfirmationPresenter.makeAlert(
            ConfirmationRequest(title: "Delete?", message: "Gone.", confirmTitle: "Delete", style: style))
    }

    @Test func escInTheAlertWindowAnswersCancel() {
        let window = alert().window
        let response = ConfirmationPresenter.escapeResponse(keyCode: 53, eventWindow: window, alertWindow: window)
        #expect(response == .alertFirstButtonReturn)
        #expect(!ConfirmationPresenter.isConfirmed(.alertFirstButtonReturn))
    }

    @Test func otherKeysAndOtherWindowsAreLeftAlone() {
        let window = alert().window
        let other = NSWindow(contentRect: .zero, styleMask: [.titled], backing: .buffered, defer: true)
        #expect(ConfirmationPresenter.escapeResponse(keyCode: 36, eventWindow: window, alertWindow: window) == nil)
        #expect(ConfirmationPresenter.escapeResponse(keyCode: 53, eventWindow: other, alertWindow: window) == nil)
        #expect(ConfirmationPresenter.escapeResponse(keyCode: 53, eventWindow: nil, alertWindow: window) == nil)
    }

    @Test func returnIsCancelAndNoExtraButtonExists() {
        for style in [ConfirmationRequest.Style.destructive, .outward, .normal] {
            let buttons = alert(style).buttons
            #expect(buttons.count == 2)
            #expect(buttons[0].title == "Cancel")
            #expect(buttons[0].keyEquivalent == "\r")
            #expect(buttons[0].keyEquivalentModifierMask.isEmpty)
            #expect(buttons[1].title == "Delete")
        }
    }

    @Test func onlyTheConfirmButtonConfirms() {
        #expect(ConfirmationPresenter.isConfirmed(.alertSecondButtonReturn))
        #expect(!ConfirmationPresenter.isConfirmed(.alertFirstButtonReturn))
        #expect(!ConfirmationPresenter.isConfirmed(.alertThirdButtonReturn))
    }
}
