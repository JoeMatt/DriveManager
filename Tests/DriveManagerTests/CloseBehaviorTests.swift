import XCTest
@testable import DriveManager

final class CloseBehaviorTests: XCTestCase {
    private var allSettings: [CloseBehaviorSettings] {
        [false, true].flatMap { keepRunning in
            [false, true].flatMap { hideDockIcon in
                [false, true].map { answered in
                    CloseBehaviorSettings(keepRunningInMenuBar: keepRunning,
                                          hideDockIcon: hideDockIcon,
                                          hasAnsweredPrompt: answered)
                }
            }
        }
    }

    func testInitialSettingsAskBeforeKeepingTheAppInTheMenuBar() {
        XCTAssertEqual(CloseBehaviorSettings.initial,
                       CloseBehaviorSettings(keepRunningInMenuBar: true,
                                             hideDockIcon: true,
                                             hasAnsweredPrompt: false))
        XCTAssertEqual(CloseBehavior.afterLastWindowClosed(settings: .initial,
                                                          hasMenuBarItem: true, isBusy: false), .ask)
    }

    func testNoMenuBarItemAlwaysQuits() {
        for settings in allSettings {
            for busy in [false, true] {
                XCTAssertEqual(CloseBehavior.afterLastWindowClosed(settings: settings,
                                                                  hasMenuBarItem: false, isBusy: busy),
                               .quit, "\(settings), busy: \(busy)")
            }
        }
    }

    func testBusyRuleAlwaysQuits() {
        for settings in allSettings {
            XCTAssertEqual(CloseBehavior.afterLastWindowClosed(settings: settings,
                                                              hasMenuBarItem: true, isBusy: true),
                           .quit, "\(settings)")
        }
    }

    func testUnansweredSettingsAskRegardlessOfStoredChoices() {
        for settings in allSettings where !settings.hasAnsweredPrompt {
            XCTAssertEqual(CloseBehavior.afterLastWindowClosed(settings: settings,
                                                              hasMenuBarItem: true, isBusy: false),
                           .ask, "\(settings)")
        }
    }

    func testAnsweredSettingsRespectKeepRunningAndDockChoices() {
        for settings in allSettings where settings.hasAnsweredPrompt {
            let expected: LastWindowClosedAction = settings.keepRunningInMenuBar
                ? .stayInMenuBar(hideDockIcon: settings.hideDockIcon) : .quit
            XCTAssertEqual(CloseBehavior.afterLastWindowClosed(settings: settings,
                                                              hasMenuBarItem: true, isBusy: false),
                           expected, "\(settings)")
        }
    }

    func testKeepAnswerRecordsBothChoicesAndSuppressesThePrompt() {
        for original in allSettings {
            for hideDockIcon in [false, true] {
                let updated = CloseBehavior.settings(original, answering: .keepInMenuBar(hideDockIcon: hideDockIcon))
                XCTAssertEqual(updated, CloseBehaviorSettings(keepRunningInMenuBar: true,
                                                               hideDockIcon: hideDockIcon,
                                                               hasAnsweredPrompt: true))
                XCTAssertEqual(CloseBehavior.afterLastWindowClosed(settings: updated,
                                                                  hasMenuBarItem: true, isBusy: false),
                               .stayInMenuBar(hideDockIcon: hideDockIcon))
            }
        }
    }

    func testQuitAnswerPreservesDockChoiceAndSuppressesThePrompt() {
        for original in allSettings {
            let updated = CloseBehavior.settings(original, answering: .quit)
            XCTAssertEqual(updated, CloseBehaviorSettings(keepRunningInMenuBar: false,
                                                           hideDockIcon: original.hideDockIcon,
                                                           hasAnsweredPrompt: true))
            XCTAssertEqual(CloseBehavior.afterLastWindowClosed(settings: updated,
                                                              hasMenuBarItem: true, isBusy: false), .quit)
        }
    }

    func testAnyOpenWindowRestoresTheDockIcon() {
        for settings in allSettings {
            XCTAssertEqual(CloseBehavior.dockIconPolicy(hasWindow: true, settings: settings), .shown)
        }
    }

    func testWindowlessDockPolicyRequiresBothKeepRunningAndHideDockIcon() {
        // Prompt/alert and menu-bar availability guards belong to the AppKit adapter.
        for settings in allSettings {
            let expected: DockIconPolicy = settings.keepRunningInMenuBar && settings.hideDockIcon ? .hidden : .shown
            XCTAssertEqual(CloseBehavior.dockIconPolicy(hasWindow: false, settings: settings),
                           expected, "\(settings)")
        }
    }
}

final class CloseBehaviorStoreTests: XCTestCase {
    private var suiteName: String!
    private var defaults: UserDefaults!
    private var store: CloseBehaviorStore!

    override func setUpWithError() throws {
        try super.setUpWithError()
        suiteName = "DriveManagerTests.CloseBehavior.\(UUID().uuidString)"
        defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        store = CloseBehaviorStore(defaults: defaults, keyPrefix: "test.mac")
    }

    override func tearDownWithError() throws {
        defaults?.removePersistentDomain(forName: suiteName)
        store = nil
        defaults = nil
        suiteName = nil
        try super.tearDownWithError()
    }

    func testFreshStoreLoadsInitialSettingsWithoutWritingPreferences() {
        XCTAssertEqual(store.load(), .initial)
        for key in [store.keepRunningKey, store.hideDockIconKey, store.answeredPromptKey] {
            XCTAssertNil(defaults.object(forKey: key))
        }
    }

    func testEverySettingsCombinationSurvivesReloadingTheStore() {
        for keepRunning in [false, true] {
            for hideDockIcon in [false, true] {
                for answered in [false, true] {
                    let settings = CloseBehaviorSettings(keepRunningInMenuBar: keepRunning,
                                                         hideDockIcon: hideDockIcon,
                                                         hasAnsweredPrompt: answered)
                    store.save(settings)
                    let reloaded = CloseBehaviorStore(defaults: defaults, keyPrefix: "test.mac")
                    XCTAssertEqual(reloaded.load(), settings)
                }
            }
        }
    }

    func testLegacyKeepRunningChoiceIsRespectedWithoutHidingTheDock() {
        for keepRunning in [false, true] {
            defaults.set(keepRunning, forKey: store.keepRunningKey)
            XCTAssertEqual(store.load(), CloseBehaviorSettings(keepRunningInMenuBar: keepRunning,
                                                                hideDockIcon: false,
                                                                hasAnsweredPrompt: true))
        }
    }

    func testExplicitDockChoiceOverridesTheLegacyDefault() {
        defaults.set(true, forKey: store.keepRunningKey)
        defaults.set(true, forKey: store.hideDockIconKey)
        XCTAssertTrue(store.load().hideDockIcon)
    }

    func testExplicitUnansweredPreferenceOverridesLegacyDetection() {
        defaults.set(false, forKey: store.keepRunningKey)
        defaults.set(false, forKey: store.answeredPromptKey)
        XCTAssertEqual(store.load(), CloseBehaviorSettings(keepRunningInMenuBar: false,
                                                            hideDockIcon: true,
                                                            hasAnsweredPrompt: false))
        XCTAssertEqual(CloseBehavior.afterLastWindowClosed(settings: store.load(),
                                                          hasMenuBarItem: true, isBusy: false), .ask)
    }

    func testCustomLegacyKeyIsReused() {
        let migrated = CloseBehaviorStore(defaults: defaults, keyPrefix: "test.mac",
                                         keepRunningKey: "oldKeepRunning")
        defaults.set(false, forKey: "oldKeepRunning")
        XCTAssertEqual(migrated.load(), CloseBehaviorSettings(keepRunningInMenuBar: false,
                                                               hideDockIcon: false,
                                                               hasAnsweredPrompt: true))
        migrated.save(.initial)
        XCTAssertEqual(defaults.object(forKey: "oldKeepRunning") as? Bool, true)
        XCTAssertNil(defaults.object(forKey: store.keepRunningKey))
    }

    func testResetPromptPreservesEveryCurrentChoice() {
        for keepRunning in [false, true] {
            for hideDockIcon in [false, true] {
                store.save(CloseBehaviorSettings(keepRunningInMenuBar: keepRunning,
                                                  hideDockIcon: hideDockIcon,
                                                  hasAnsweredPrompt: true))
                store.resetPrompt()
                XCTAssertEqual(store.load(), CloseBehaviorSettings(keepRunningInMenuBar: keepRunning,
                                                                    hideDockIcon: hideDockIcon,
                                                                    hasAnsweredPrompt: false))
                XCTAssertEqual(CloseBehavior.afterLastWindowClosed(settings: store.load(),
                                                                  hasMenuBarItem: true, isBusy: false), .ask)
            }
        }
    }

    func testResetPromptPreservesCarriedOverLegacyDockChoice() {
        defaults.set(true, forKey: store.keepRunningKey)
        store.resetPrompt()
        store.resetPrompt()
        XCTAssertEqual(store.load(), CloseBehaviorSettings(keepRunningInMenuBar: true,
                                                            hideDockIcon: false,
                                                            hasAnsweredPrompt: false))
        XCTAssertEqual(defaults.object(forKey: store.hideDockIconKey) as? Bool, false)
    }

    func testAppPrefixesKeepPreferencesSeparate() {
        store.save(CloseBehavior.settings(.initial, answering: .quit))
        let otherApp = CloseBehaviorStore(defaults: defaults, keyPrefix: "other.mac")
        XCTAssertEqual(otherApp.load(), .initial)
    }
}
