import AppKit
import QalmCore
import SwiftUI
import Testing
@testable import QalmTime

/// The calendar switch as its own section, for hosts that show no other Time settings.
@MainActor @Suite struct CalendarSectionTests {
    private func fits(_ view: some View) -> Bool {
        let host = NSHostingView(rootView: view)
        host.frame = CGRect(x: 0, y: 0, width: 480, height: 600)
        host.layoutSubtreeIfNeeded()
        return host.fittingSize.height > 0
    }

    @Test func theSectionRendersInAForm() {
        let h = TimeHarness(start: false)
        let section = TimeFeature.calendarSettingsSection(context: h.context)
        #expect(fits(Form { section }.formStyle(.grouped)))
        // Building and showing it reads nothing and starts nothing.
        #expect(!h.calendar.wasTouched)
        #expect(h.settings.observerCount("time.calendarActivity") == 0)
    }

    /// The public key a host links to the Island is the one switch the section and the controller use,
    /// and the Island-only app's IslandFeature test refers to it by this name.
    @Test func theCalendarKeyIsTheSwitchTheSectionWrites() {
        #expect(TimeFeature.calendarActivityKey.name == "time.calendarActivity")
        #expect(TimeFeature.calendarActivityKey.defaultValue == false)
        #expect(TimeFeature.calendarActivityKey.name == SettingKey<Bool>.timeCalendarActivity.name)
    }

    @Test func theTimePaneStillRendersWithItsCalendarSection() throws {
        let h = TimeHarness(start: false)
        #expect(fits(try #require(h.feature.makeSettingsView())))
    }
}
