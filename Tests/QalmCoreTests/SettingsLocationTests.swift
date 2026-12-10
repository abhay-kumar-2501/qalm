import Foundation
import Testing
@testable import QalmCore

/// Only the production bundle id uses the real settings folder; every other build gets its own.
@Suite struct SettingsLocationTests {
    let support = URL(fileURLWithPath: "/tmp/support-for-test", isDirectory: true)

    func dir(_ id: String?, _ env: [String: String] = [:]) -> String {
        SettingsLocation.directory(bundleID: id, environment: env, applicationSupport: support).path
    }

    @Test func theProductionIDUsesTheRealFolderAndIgnoresTheOverride() {
        #expect(dir("dev.qalm.qalm") == "/tmp/support-for-test/qalm")
        #expect(dir("dev.qalm.qalm", ["QALM_SETTINGS_DIR": "/tmp/elsewhere"]) == "/tmp/support-for-test/qalm")
        // The real folder is the store's default.
        #expect(SettingsLocation.directory(bundleID: "dev.qalm.qalm", environment: [:]) == SettingsStore.defaultDirectory)
    }

    @Test func aReviewIDGetsAFolderOfItsOwnUnlessOverridden() {
        #expect(dir("dev.qalm.island.review") == "/tmp/support-for-test/dev.qalm.island.review")
        #expect(dir("dev.qalm.island.review", ["QALM_SETTINGS_DIR": "/tmp/review-settings"]) == "/tmp/review-settings")
    }

    @Test func noBundleIDNeverFallsBackToTheRealFolder() {
        #expect(dir(nil) == "/tmp/support-for-test/qalm-unbundled")
        #expect(dir("") == "/tmp/support-for-test/qalm-unbundled")
        #expect(dir(nil, ["QALM_SETTINGS_DIR": "/tmp/dev-settings"]) == "/tmp/dev-settings")
    }

    @Test func anEmptyOrBlankOverrideCountsAsUnset() {
        for blank in ["", "   ", "\n\t"] {
            #expect(dir("dev.qalm.island.review", ["QALM_SETTINGS_DIR": blank]) == "/tmp/support-for-test/dev.qalm.island.review")
            #expect(dir(nil, ["QALM_SETTINGS_DIR": blank]) == "/tmp/support-for-test/qalm-unbundled")
        }
    }

    @Test func aTildeOverrideIsExpanded() {
        #expect(!dir("dev.qalm.island.review", ["QALM_SETTINGS_DIR": "~/x"]).hasPrefix("~"))
    }
}
