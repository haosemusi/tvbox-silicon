#if os(tvOS)
import XCTest

/// Apple TV navigation with the Siri Remote against Scripts/qa-server.py (Scripts/test-tv-ui.sh).
final class TVNavigationUITests: XCTestCase {
    override func setUp() { continueAfterFailure = false }

    func testSettingsCategoriesKeepPlaybackAndPrivacyWithinReach() {
        let app = XCUIApplication()
        app.launchArguments = ["-qaSection", "settings", "-qaIsolatedData", "1", "-qaVersion", "999.0",
                               "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()

        let remote = XCUIRemote.shared
        let playback = app.buttons["settings.playback"]
        let privacy = app.buttons["settings.privacy"]
        let quality = app.buttons["settings.qualityDefault"]
        XCTAssertTrue(playback.waitForExistence(timeout: 30))
        XCTAssertFalse(quality.exists, "Playback controls should be inside their category")

        remote.press(.right)
        for _ in 0..<3 where !playback.hasFocus { remote.press(.down) }
        XCTAssertTrue(playback.hasFocus, "Playback should be near the top of Settings")
        remote.press(.select)
        let general = app.buttons["settings.playback.general"]
        XCTAssertTrue(general.waitForExistence(timeout: 5))
        XCTAssertTrue(general.hasFocus)
        remote.press(.select)
        XCTAssertTrue(quality.waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["settings.skipAds"].exists)

        remote.press(.menu)
        XCTAssertTrue(general.waitForExistence(timeout: 5))
        remote.press(.menu)
        XCTAssertTrue(playback.waitForExistence(timeout: 5))
        for _ in 0..<6 where !privacy.hasFocus { remote.press(.down) }
        XCTAssertTrue(privacy.hasFocus, "Privacy should be reachable from the Settings categories")
        remote.press(.select)
        XCTAssertTrue(app.buttons["settings.tmdbLookup"].waitForExistence(timeout: 5))
    }

    /// Back on a video page whose details are still loading returns to the source. With nothing
    /// focusable on the page, tvOS used to hand the press to the system, which left the app.
    func testBackWhileDetailsLoadReturnsToTheSource() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-qaSection", "sites", "-qaPage", "open-detail:qa-stall:1", "-qaIsolatedData", "1",
                               "-qaSubscription", "http://127.0.0.1:8776/stall-config.json",
                               "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
        let remote = XCUIRemote.shared
        let open = app.buttons["qa.open-detail"]
        XCTAssertTrue(open.waitForExistence(timeout: 60), "The QA page did not appear")
        // Focus starts in the tab sidebar on the left; move right into the page until Select opens the video.
        // The page's skeleton: the placeholder where Play will be holds focus while the details load.
        let loading = app.descendants(matching: .any)["detail.loading"]
        for _ in 0..<4 where !loading.exists {
            remote.press(.right); sleep(1)
            remote.press(.select)
            _ = loading.waitForExistence(timeout: 5)
        }
        XCTAssertTrue(loading.exists, "The video page did not open")
        sleep(3)
        remote.press(.menu)
        sleep(3)
        XCTAssertEqual(app.state, .runningForeground, "Back left the app")
        XCTAssertFalse(loading.exists, "Back did not leave the loading video page")
        XCTAssertTrue(open.waitForExistence(timeout: 10), "Back did not return to the previous page")
    }

    /// Back once a video page has given up returns to the source. When the details failed, the error card's buttons
    /// sat below the full-screen hero, and with no episodes there was no Play: nothing on the page took focus, and
    /// Back did nothing.
    func testBackAfterDetailsFailReturnsToTheSource() throws { try backAfterTheVideoPageGivesUp(source: "qa-broken", focused: "detail.retry") }
    func testBackFromAVideoWithoutEpisodesReturnsToTheSource() throws { try backAfterTheVideoPageGivesUp(source: "qa-no-episodes", focused: "detail.goBack") }

    private func backAfterTheVideoPageGivesUp(source: String, focused identifier: String) throws {
        let app = XCUIApplication()
        app.launchArguments = ["-qaSection", "sites", "-qaPage", "open-detail:\(source):1", "-qaIsolatedData", "1",
                               "-qaSubscription", "http://127.0.0.1:8776/stall-config.json",
                               "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
        let remote = XCUIRemote.shared
        let open = app.buttons["qa.open-detail"]
        XCTAssertTrue(open.waitForExistence(timeout: 60), "The QA page did not appear")
        let action = app.buttons[identifier]
        for _ in 0..<4 where !action.exists {
            remote.press(.right); sleep(1)
            remote.press(.select)
            _ = action.waitForExistence(timeout: 10)
        }
        XCTAssertTrue(action.exists, "The video page did not offer \(identifier)")
        sleep(2)
        XCTAssertTrue(action.hasFocus, "\(identifier) did not take focus")
        remote.press(.menu)
        sleep(3)
        XCTAssertEqual(app.state, .runningForeground, "Back left the app")
        XCTAssertTrue(open.waitForExistence(timeout: 10), "Back did not return to the previous page")
    }

    /// Back while a live stream is still loading closes the player. AVKit's player kept the press to itself
    /// until the picture started, so a stream that never loaded could only be left by quitting the app (#22).
    func testBackWhileLiveLoadsClosesThePlayer() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-qaSection", "live", "-qaPage", "player-stall", "-qaIsolatedData", "1",
                               "-qaSubscription", "http://127.0.0.1:8776/stall-config.json",
                               "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
        let waiting = app.descendants(matching: .any)["player.waiting"]
        XCTAssertTrue(waiting.waitForExistence(timeout: 60), "The player did not open")
        sleep(3)
        XCUIRemote.shared.press(.menu)
        sleep(3)
        XCTAssertEqual(app.state, .runningForeground, "Back left the app")
        XCTAssertFalse(waiting.exists, "Back did not close the loading player")
        XCTAssertFalse(app.staticTexts["Can't play this right now"].exists, "The stream failed before Back was pressed")
    }

    @MainActor func testLiveSearchClosesWhenFocusLeavesSearchControls() {
        let app = XCUIApplication()
        let feed = "http://127.0.0.1:8776/watch-now-cache/feed"
        app.launchArguments = ["-qaSection", "live", "-qaIsolatedData", "1",
                               "-qaSubscription", "http://127.0.0.1:8776/config.json",
                               "-qaReleaseFeed", feed,
                               "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
        let remote = XCUIRemote.shared
        if app.alerts.buttons["OK"].exists { remote.press(.select) }

        let search = app.buttons["live.search"]
        XCTAssertTrue(search.waitForExistence(timeout: 20))
        let refresh = app.buttons["live.refresh"]
        let edit = app.buttons["live.edit"]
        XCTAssertTrue(refresh.exists)
        XCTAssertTrue(edit.exists)
        XCTAssertEqual(refresh.frame.midY, search.frame.midY, accuracy: 4)
        XCTAssertEqual(edit.frame.midY, search.frame.midY, accuracy: 4)

        if sidebarIsExpanded(in: app) { remote.press(.right) }
        for _ in 0..<4 where !search.hasFocus && !edit.hasFocus && !refresh.hasFocus {
            remote.press(.up)
        }
        if refresh.hasFocus { remote.press(.right); XCTAssertTrue(edit.hasFocus) }
        if edit.hasFocus { remote.press(.right) }
        let screenshot = XCTAttachment(screenshot: app.screenshot())
        screenshot.name = "Live TV action row"
        screenshot.lifetime = .keepAlways
        add(screenshot)
        XCTAssertTrue(search.hasFocus, "The Live TV search button was unreachable")
        remote.press(.left)
        XCTAssertTrue(edit.hasFocus, "Left from Search should reach Hide or Show Live TV")
        remote.press(.right)
        XCTAssertTrue(search.hasFocus)
        remote.press(.select)

        let field = app.textFields["live.search.field"]
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        remote.press(.right)
        XCTAssertTrue(app.buttons["Cancel"].hasFocus)
        XCTAssertTrue(field.exists, "Moving within the search controls should keep the field open")

        remote.press(.left)
        XCTAssertTrue(field.hasFocus)
        remote.press(.down)
        XCTAssertTrue(search.waitForExistence(timeout: 5), "Moving into the page should close the search field")
        XCTAssertFalse(field.exists)
        XCTAssertFalse(search.hasFocus, "Closing search should keep focus on the page")
    }

    @MainActor func testDiscoverSearchMovesAcrossFieldAndFilters() {
        let app = XCUIApplication()
        let base = "http://127.0.0.1:8776"
        let feed = base + "/watch-now-cache/feed"
        app.launchArguments = ["-qaSection", "discover", "-qaDiscoverOpen", "search", "-qaIsolatedData", "1",
                               "-qaReleaseFeed", feed, "-qaTMDB", base + "/",
                               "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
        let remote = XCUIRemote.shared
        let notice = app.alerts.buttons["OK"].firstMatch
        if notice.exists {
            remote.press(.select)
            XCTAssertTrue(notice.waitForNonExistence(timeout: 5))
        }
        let field = app.textFields["discover.search.field"]
        let type = app.buttons["discover.filter.section.type"]
        XCTAssertTrue(field.waitForExistence(timeout: 20))
        if !field.hasFocus, sidebarIsExpanded(in: app) { remote.press(.right) }
        XCTAssertTrue(type.exists)
        XCTAssertEqual(field.frame.midY, type.frame.midY, accuracy: 4)
        XCTAssertTrue(field.hasFocus)
        remote.press(.right)
        let screenshot = XCTAttachment(screenshot: app.screenshot())
        screenshot.name = "Catalog search action row"
        screenshot.lifetime = .keepAlways
        add(screenshot)
        // SwiftUI's menu label reports its geometry but not the UIKit menu button's focus.
        remote.press(.select)
        let movies = app.descendants(matching: .any).matching(NSPredicate(format: "label == %@", "Movies")).firstMatch
        XCTAssertTrue(movies.waitForExistence(timeout: 5), "Right and Select from the field should open the Type menu")
        remote.press(.menu)
        XCTAssertTrue(movies.waitForNonExistence(timeout: 5))
        for _ in 0..<2 where !field.hasFocus { remote.press(.left) }
        XCTAssertTrue(field.hasFocus, "Left should return to the search field")
        for _ in 0..<5 { remote.press(.right) }
        remote.press(.select)
        let moreScreenshot = XCTAttachment(screenshot: app.screenshot())
        moreScreenshot.name = "Catalog search More menu"
        moreScreenshot.lifetime = .keepAlways
        add(moreScreenshot)
        let keywords = app.descendants(matching: .any).matching(NSPredicate(format: "label BEGINSWITH %@", "Keywords")).firstMatch
        XCTAssertTrue(keywords.waitForExistence(timeout: 5), "The More menu should offer Keywords")
        remote.press(.menu)
        XCTAssertTrue(keywords.waitForNonExistence(timeout: 5))
        for _ in 0..<5 where !field.hasFocus { remote.press(.left) }
        XCTAssertTrue(field.hasFocus, "Left should return to the search field")
    }

    @MainActor func testLiveGuideFollowsRapidChannelNavigation() {
        let app = XCUIApplication()
        app.launchArguments = ["-qaSection", "live", "-qaPage", "channels:0", "-qaIsolatedData", "1",
                               "-qaSubscription", "http://127.0.0.1:8776/config.json",
                               "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
        let remote = XCUIRemote.shared
        if app.alerts.buttons["OK"].exists { remote.press(.select) }

        func channel(_ number: String) -> XCUIElement {
            app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "测试频道 \(number),")).firstMatch
        }
        let first = channel("01")
        XCTAssertTrue(first.waitForExistence(timeout: 30))
        let focused = app.descendants(matching: .any).matching(NSPredicate(format: "hasFocus == true")).firstMatch
        for _ in 0..<8 where !first.hasFocus {
            if sidebarIsExpanded(in: app) { remote.press(.right) }
            else if focused.exists && focused.label.hasPrefix("测试频道 ") { remote.press(.up) }
            else { remote.press(.down) }
        }
        XCTAssertTrue(first.hasFocus, "The first channel was unreachable. Focus: \(focused.label)")

        for _ in 0..<7 { remote.press(.down) }
        XCTAssertTrue(channel("08").hasFocus)
        for _ in 0..<3 { remote.press(.up) }
        XCTAssertTrue(channel("05").hasFocus)
        let highlight = app.staticTexts["live.guide.highlight"]
        let settled = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label == %@", "测试频道 05"), object: highlight)
        XCTAssertEqual(XCTWaiter.wait(for: [settled], timeout: 5), .completed)
    }

    /// Back still closes a loading episode once the transport bar has taken focus: it shows the episode
    /// buttons, focus moves onto one, and AVKit then kept the press to itself until the picture started.
    func testBackWhileAnEpisodeLoadsClosesThePlayerFromTheTransportBar() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-qaSection", "sites", "-qaPage", "play-source:qa-stream-stall", "-qaIsolatedData", "1",
                               "-qaSubscription", "http://127.0.0.1:8776/stall-config.json",
                               "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
        let waiting = app.descendants(matching: .any)["player.waiting"]
        XCTAssertTrue(waiting.waitForExistence(timeout: 60), "The player did not open")
        sleep(3)
        let remote = XCUIRemote.shared
        remote.press(.select)
        sleep(2)
        remote.press(.down)
        sleep(2)
        remote.press(.menu)
        sleep(3)
        XCTAssertEqual(app.state, .runningForeground, "Back left the app")
        XCTAssertFalse(waiting.exists, "Back did not close the loading player")
        XCTAssertFalse(app.staticTexts["Can't play this right now"].exists, "The stream failed before Back was pressed")
    }

    /// Back with the picture bare closes the player at once while Press Back Twice to Stop is off. The player answers
    /// AVKit's question before it closes, and closes itself: AVKit's own close left it on screen.
    @MainActor func testRemoteHoldRestoresSpeed() {
        let app = XCUIApplication()
        app.launchArguments = ["-qaSection", "home", "-qaPlayURL", "http://127.0.0.1:8776/clip.mp4",
                               "-qaIsolatedData", "1", "-qaPlaybackProbe", "YES", "-tv.remote.boost", "2"]
        app.launch()
        let boost = app.descendants(matching: .any)["player.qa.boost"]
        XCTAssertTrue(boost.waitForExistence(timeout: 25))
        sleep(6)
        XCUIRemote.shared.press(.right, forDuration: 1.2)
        let restored = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", "2.0 / 0.0"), object: boost)
        XCTAssertEqual(XCTWaiter.wait(for: [restored], timeout: 5), .completed, "Peak and released rates: \(String(describing: boost.value))")
    }

    @MainActor func testResetRemoteTips() {
        let app = XCUIApplication()
        app.launchArguments = ["-qaSection", "settings", "-qaIsolatedData", "1", "-qaVersion", "999.0",
                               "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
        let remote = XCUIRemote.shared
        let playback = app.buttons["settings.playback"]
        XCTAssertTrue(playback.waitForExistence(timeout: 25))
        remote.press(.right)
        for _ in 0..<4 where !playback.hasFocus { remote.press(.down) }
        XCTAssertTrue(playback.hasFocus)
        remote.press(.select)
        let settings = app.buttons["settings.remote"]
        XCTAssertTrue(settings.waitForExistence(timeout: 8))
        for _ in 0..<4 where !settings.hasFocus { remote.press(.down) }
        XCTAssertTrue(settings.hasFocus)
        remote.press(.select)
        let reset = app.buttons["remote.resetTips"]
        XCTAssertTrue(reset.waitForExistence(timeout: 8))
        if !reset.hasFocus { remote.press(.down) }
        XCTAssertTrue(reset.hasFocus)
        remote.press(.select)
        XCTAssertTrue(reset.label.contains("Done") || app.staticTexts["Done"].exists)
    }

    @MainActor func testQuickRemoteControlsCloseBeforePlayer() {
        let app = XCUIApplication()
        app.launchArguments = ["-qaSection", "home", "-qaPlayURL", "http://127.0.0.1:8776/clip.mp4",
                               "-qaIsolatedData", "1", "-qaPlaybackProbe", "YES", "-AppleLanguages", "(en)"]
        app.launch()
        let player = app.descendants(matching: .any)["player.qa.position"]
        XCTAssertTrue(player.waitForExistence(timeout: 25))
        sleep(6)
        let remote = XCUIRemote.shared
        remote.press(.select, forDuration: 0.9)
        let quick = app.staticTexts["Quick Controls"]
        XCTAssertTrue(quick.waitForExistence(timeout: 5))
        remote.press(.menu)
        XCTAssertTrue(quick.waitForNonExistence(timeout: 5))
        XCTAssertTrue(player.exists)
    }

    @MainActor func testLiveRemoteTunesNextChannel() {
        let app = XCUIApplication()
        app.launchArguments = ["-qaSection", "live", "-qaPage", "channels:0", "-qaIsolatedData", "1",
                               "-qaSubscription", "http://127.0.0.1:8776/config.json", "-tv.remote.banner", "8",
                               "-qaPlaybackProbe", "YES", "-AppleLanguages", "(en)"]
        app.launch()
        let remote = XCUIRemote.shared
        let first = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "测试频道 01,")).firstMatch
        XCTAssertTrue(first.waitForExistence(timeout: 30))
        for _ in 0..<8 where !first.hasFocus {
            if sidebarIsExpanded(in: app) { remote.press(.right) } else { remote.press(.down) }
        }
        XCTAssertTrue(first.hasFocus)
        remote.press(.playPause)
        let banner = app.staticTexts["remote.channel"]
        XCTAssertTrue(banner.waitForExistence(timeout: 20))
        sleep(5)
        remote.press(.down)
        let next = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label == %@", "测试频道 02"), object: banner)
        XCTAssertEqual(XCTWaiter.wait(for: [next], timeout: 10), .completed)
    }

    func testBackClosesThePlayingPicture() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-qaSection", "home", "-qaPlayURL", "http://127.0.0.1:8776/clip.mp4", "-qaIsolatedData", "1",
                               "-tv.backTwiceToStop", "NO", "-qaPlaybackProbe", "YES", "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
        let waiting = app.descendants(matching: .any)["player.waiting"]
        let player = app.descendants(matching: .any)["player.qa.position"]
        _ = waiting.waitForExistence(timeout: 15)
        for _ in 0..<30 where waiting.exists { sleep(1) }
        sleep(6)
        XCTAssertTrue(player.exists, "The player is not open")
        XCUIRemote.shared.press(.menu)
        sleep(3)
        XCTAssertFalse(app.descendants(matching: .any)["player.backAgain"].exists)
        XCTAssertFalse(player.exists, "Back did not close the player")
        XCTAssertEqual(app.state, .runningForeground, "Back left the app")
    }

    /// Press Back Twice to Stop (#1907, #2456): with the picture bare, the first Back only says so; a Back that hides
    /// the transport bar does just that; a second Back soon after the first closes the player.
    func testBackTwiceToStopKeepsTheFirstBack() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-qaSection", "home", "-qaPlayURL", "http://127.0.0.1:8776/clip.mp4", "-qaIsolatedData", "1",
                               "-tv.backTwiceToStop", "YES", "-qaPlaybackProbe", "YES", "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
        let remote = XCUIRemote.shared
        func snap(_ name: String) { let shot = XCTAttachment(screenshot: app.screenshot()); shot.name = name; shot.lifetime = .keepAlways; add(shot) }
        let waiting = app.descendants(matching: .any)["player.waiting"]
        let hint = app.descendants(matching: .any)["player.backAgain"]
        // In the player only (`-qaPlaybackProbe`): gone once it closes.
        let player = app.descendants(matching: .any)["player.qa.position"]
        _ = waiting.waitForExistence(timeout: 15)
        for _ in 0..<30 where waiting.exists { sleep(1) }
        // The transport bar shows as the picture starts; let it go.
        sleep(6)
        snap("before-back")
        XCTAssertTrue(player.exists, "The player is not open")
        remote.press(.menu)
        let said = hint.waitForExistence(timeout: 2)
        snap("first-back")
        XCTAssertTrue(said, "The first Back did not say a second one stops (player open: \(player.exists))")
        XCTAssertTrue(player.exists, "The first Back closed the player")
        // Past the window, the next Back only says it again.
        sleep(4)
        XCTAssertFalse(hint.exists, "The note stayed")
        // With the transport bar up, Back hides it and nothing more.
        remote.press(.select); sleep(2)
        remote.press(.menu); sleep(1)
        snap("bar-back")
        XCTAssertFalse(hint.exists, "Back that hid the transport bar was held as a first Back")
        XCTAssertTrue(player.exists, "Back that hid the transport bar closed the player")
        sleep(3)
        remote.press(.menu)
        XCTAssertTrue(hint.waitForExistence(timeout: 2), "Back after the window did not say so again")
        remote.press(.menu); sleep(3)
        snap("second-back")
        XCTAssertFalse(hint.exists)
        XCTAssertEqual(app.state, .runningForeground, "Back left the app")
        XCTAssertFalse(player.exists, "The second Back did not close the player")
    }

    /// Subtitle Files lists files only; it says where the video's own subtitles are, which people looked for here (#1524).
    func testSubtitleFilesSaysWhereTheVideosOwnSubtitlesAre() throws {
        let app = XCUIApplication()
        // A stream with subtitle tracks of its own, served on port 8777 (an HLS stream from the remuxer, say); the plain QA
        // clip has none, and then there is no note.
        let stream = "http://127.0.0.1:8777/master.m3u8"
        guard (try? Data(contentsOf: URL(string: stream)!)) != nil else { throw XCTSkip("Serve a stream with subtitle tracks at \(stream)") }
        app.launchArguments = ["-qaSection", "home", "-qaPlayURL", stream, "-qaIsolatedData", "1",
                               "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
        let remote = XCUIRemote.shared
        let focused = app.descendants(matching: .any).matching(NSPredicate(format: "hasFocus == true")).firstMatch
        func focus() -> String { focused.exists ? focused.label : "none" }
        func snap(_ name: String) { let shot = XCTAttachment(screenshot: app.screenshot()); shot.name = name; shot.lifetime = .keepAlways; add(shot) }
        let waiting = app.descendants(matching: .any)["player.waiting"]
        _ = waiting.waitForExistence(timeout: 15)
        for _ in 0..<30 where waiting.exists { sleep(1) }
        sleep(2)
        // The bar's buttons are above the timeline: Up reaches them, Right walks along them. Subtitle Files is
        // behind More now, so open that first.
        remote.press(.up); sleep(2)
        var trail = [focus()]
        for _ in 0..<12 where !focus().hasPrefix("More") { remote.press(.right); sleep(1); trail.append(focus()) }
        XCTAssertTrue(focus().hasPrefix("More"), "More was not reached: \(trail)")
        let focusedName = app.descendants(matching: .any)["player.controlName"]
        XCTAssertTrue(focusedName.waitForExistence(timeout: 2), "The focused control's name did not appear")
        XCTAssertTrue(focusedName.label.contains("More"), "The control's name was \(focusedName.label)")
        snap("bar")
        remote.press(.select); sleep(2)
        for _ in 0..<12 where !focus().hasPrefix("Subtitle Files") { remote.press(.down); sleep(1); trail.append(focus()) }
        XCTAssertTrue(focus().hasPrefix("Subtitle Files"), "Subtitle Files was not reached: \(trail)")
        remote.press(.select); sleep(2)
        snap("subtitle-files")
        let note = "The video's own subtitles are under the speech bubble button."
        XCTAssertTrue(app.descendants(matching: .any)[note].exists || app.staticTexts.containing(NSPredicate(format: "label == %@", note)).count > 0,
                      "The note is missing")
    }

    /// A control's name appears once it has held focus for a second, without needing VoiceOver.
    func testFocusedTransportControlShowsItsName() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-qaSection", "home", "-qaPlayURL", "http://127.0.0.1:8776/clip.mp4", "-qaIsolatedData", "1",
                               "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
        let remote = XCUIRemote.shared
        func snap(_ name: String) { let shot = XCTAttachment(screenshot: app.screenshot()); shot.name = name; shot.lifetime = .keepAlways; add(shot) }
        let waiting = app.descendants(matching: .any)["player.waiting"]
        _ = waiting.waitForExistence(timeout: 15)
        for _ in 0..<30 where waiting.exists { sleep(1) }
        sleep(6)
        remote.press(.up); sleep(2)
        let focusedName = app.descendants(matching: .any)["player.controlName"]
        XCTAssertTrue(focusedName.waitForExistence(timeout: 2), "The focused control's name did not appear")
        XCTAssertFalse(focusedName.label.isEmpty)
        snap("focused control name")
    }

    /// The replay bar, which AVKit has no timeline for, takes the remote with the transport bar: Left and Right move it
    /// by a share of the programme, and the frame at its point shows while it moves.
    func testReplayProgressMovesWithTheRemote() throws {
        let app = XCUIApplication()
        let start = Int(Date().addingTimeInterval(-3600).timeIntervalSince1970)
        app.launchArguments = ["-qaSection", "home", "-qaReplayLive", "http://127.0.0.1:8776/replay",
                               "-qaReplaySource", "?start={utc}",
                               "-qaReplayStart", "\(start)", "-qaReplayLength", "3600",
                               "-qaIsolatedData", "1", "-qaPlaybackProbe", "YES",
                               "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
        let remote = XCUIRemote.shared
        func snap(_ name: String) { let shot = XCTAttachment(screenshot: app.screenshot()); shot.name = name; shot.lifetime = .keepAlways; add(shot) }
        let waiting = app.descendants(matching: .any)["player.waiting"]
        let player = app.descendants(matching: .any)["player.qa.position"]
        _ = waiting.waitForExistence(timeout: 15)
        for _ in 0..<30 where waiting.exists { sleep(1) }
        XCTAssertTrue(player.waitForExistence(timeout: 15), "The replay did not open")
        sleep(4)
        // The transport bar has gone by itself; Up brings it back with the replay progress bar above its row.
        remote.press(.up)
        sleep(1)
        let progress = app.progressIndicators["player.replayProgress"]
        let bar = app.descendants(matching: .any)
            .matching(NSPredicate(format: "identifier == %@ AND hasFocus == true", "player.replayProgress")).firstMatch
        XCTAssertTrue(progress.waitForExistence(timeout: 10), "The replay progress bar did not show")
        let focused = app.descendants(matching: .any).matching(NSPredicate(format: "hasFocus == true")).firstMatch
        func focus() -> String { focused.exists ? focused.label : "none" }
        var trail = [focus()]
        for _ in 0..<4 where !bar.hasFocus {
            remote.press(.up); sleep(2)
            trail.append(focus())
        }
        XCTAssertTrue(bar.hasFocus, "Up never reached the replay progress bar: \(trail)")
        let step = app.descendants(matching: .any)["player.qa.replayStep"]
        let target = app.descendants(matching: .any)["player.qa.replayTarget"]
        remote.press(.right); Thread.sleep(forTimeInterval: 0.6)
        XCTAssertEqual(Double(step.value as? String ?? "") ?? 0, 10, accuracy: 0.5,
                       "A short press should fine-tune by ten seconds")
        XCTAssertGreaterThan(Double(target.value as? String ?? "") ?? -1, 9,
                             "Right did not move the replay target")
        // Fine-tune while the first move is still pending, without moving focus off the timeline.
        remote.press(.left)
        XCTAssertTrue(bar.hasFocus)
        XCTAssertEqual(Double(step.value as? String ?? "") ?? 0, 10, accuracy: 0.5)
        XCTAssertTrue(app.descendants(matching: .any)["player.replayPreview"].waitForExistence(timeout: 5),
                      "The frame preview did not show while the bar moved")
        snap("replay progress moved")
    }

    /// The files, the picture and the audio tracks wait behind More; only the controls used while watching stay out.
    func testMoreHoldsSubtitleFilesPictureAndAudio() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-qaSection", "home", "-qaPlayURL", "http://127.0.0.1:8776/clip.mp4", "-qaIsolatedData", "1",
                               "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
        let remote = XCUIRemote.shared
        func snap(_ name: String) { let shot = XCTAttachment(screenshot: app.screenshot()); shot.name = name; shot.lifetime = .keepAlways; add(shot) }
        let waiting = app.descendants(matching: .any)["player.waiting"]
        _ = waiting.waitForExistence(timeout: 15)
        for _ in 0..<30 where waiting.exists { sleep(1) }
        sleep(2)
        remote.press(.up); sleep(2)
        let focused = app.descendants(matching: .any).matching(NSPredicate(format: "hasFocus == true")).firstMatch
        func focus() -> String { focused.exists ? focused.label : "none" }
        var trail = [focus()]
        for _ in 0..<12 where !focus().hasPrefix("More") { remote.press(.right); sleep(1); trail.append(focus()) }
        XCTAssertTrue(focus().hasPrefix("More"), "More was not reached: \(trail)")
        remote.press(.select); sleep(2)
        snap("more")
        XCTAssertTrue(app.cells.matching(NSPredicate(format: "label BEGINSWITH 'Subtitle Files'")).firstMatch.waitForExistence(timeout: 3),
                      "Subtitle Files is not behind More")
        XCTAssertTrue(app.cells.matching(NSPredicate(format: "label BEGINSWITH 'Picture'")).firstMatch.exists, "Picture is not behind More")
        XCTAssertTrue(app.cells.matching(NSPredicate(format: "label BEGINSWITH 'Audio · '")).firstMatch.exists,
                      "Audio is not behind More")
    }

    func testPlayerMarksIntroAndOutroFromTheTransportBar() throws {
        let app = XCUIApplication()
        let feed = "http://127.0.0.1:8776/watch-now-cache/feed"
        app.launchArguments = ["-qaSection", "home", "-qaIsolatedData", "1", "-qaResetPlayerSettings", "1",
                               "-qaSubscription", "http://127.0.0.1:8776/config.json", "-qaPlay", "qa-standard:1:1",
                               "-qaPlaybackProbe", "YES", "-autoPlayNextEpisode", "NO",
                               "-qaReleaseFeed", feed,
                               "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()

        let remote = XCUIRemote.shared
        let position = app.descendants(matching: .any)["player.qa.position"]
        XCTAssertTrue(position.waitForExistence(timeout: 15))
        func seconds() -> Double { Double(position.value as? String ?? "") ?? 0 }
        for _ in 0..<15 where seconds() < 2 { sleep(1) }
        XCTAssertGreaterThanOrEqual(seconds(), 2, "The video did not start")

        let focusedControl = app.cells.matching(NSPredicate(format: "hasFocus == true")).firstMatch
        let more = app.cells["More"]
        let intro = app.cells["Intro"]
        let outro = app.cells["Outro"]
        func focusMore() {
            // On a hidden bar the first Up can land on the scrubber instead of the controls above it.
            for _ in 0..<3 where !focusedControl.exists { remote.press(.up) }
            for _ in 0..<12 where !more.hasFocus { remote.press(.right) }
            for _ in 0..<12 where !more.hasFocus { remote.press(.left) }
            XCTAssertTrue(more.hasFocus, "More did not take focus")
        }
        focusMore()

        remote.press(.right)
        XCTAssertTrue(intro.hasFocus)
        let introPosition = seconds()
        remote.press(.select)
        remote.press(.right)
        XCTAssertTrue(outro.hasFocus)
        for _ in 0..<6 where seconds() < introPosition + 2 { sleep(1) }
        remote.press(.playPause)
        focusMore()
        remote.press(.right)
        remote.press(.right)
        XCTAssertTrue(outro.hasFocus)
        remote.press(.select)

        remote.press(.left)
        remote.press(.left)
        XCTAssertTrue(more.hasFocus)
        remote.press(.select)
        let settings = app.cells.matching(NSPredicate(format: "label BEGINSWITH %@", "Skip intro / outro")).firstMatch
        XCTAssertTrue(settings.waitForExistence(timeout: 5), "Skip settings are missing from More")
        XCTAssertTrue(settings.label.contains("Intro ") && settings.label.contains("Outro "),
                      "The quick controls did not save both marks: \(settings.label)")
    }

    /// Subtitle Style in the transport bar changes the look on the playing video (#3734, #3560): it used to open
    /// Settings' editor over the player, which took the player off screen, so the video stopped and loaded again.
    func testSubtitleStyleChangesWithoutReloading() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-qaSection", "home", "-qaPlayURL", "http://127.0.0.1:8776/clip.mp4", "-qaIsolatedData", "1",
                               "-autoPlayNextEpisode", "NO", "-qaPlaybackProbe", "YES", "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
        let remote = XCUIRemote.shared
        let focused = app.descendants(matching: .any).matching(NSPredicate(format: "hasFocus == true")).firstMatch
        func focus() -> String { focused.exists ? focused.label : "none" }
        func snap(_ name: String) { let shot = XCTAttachment(screenshot: app.screenshot()); shot.name = name; shot.lifetime = .keepAlways; add(shot) }
        let waiting = app.descendants(matching: .any)["player.waiting"]
        let player = app.descendants(matching: .any)["player.qa.position"]
        _ = waiting.waitForExistence(timeout: 15)
        for _ in 0..<30 where waiting.exists { sleep(1) }
        sleep(1)
        remote.press(.up); sleep(2)
        var trail = [focus()]
        for _ in 0..<16 where !focus().hasPrefix("Subtitle Style") { remote.press(.right); sleep(1); trail.append(focus()) }
        snap("bar")
        XCTAssertTrue(focus().hasPrefix("Subtitle Style"), "Subtitle Style was not reached: \(trail)")
        remote.press(.select); sleep(2)
        snap("menu")
        trail = [focus()]
        for _ in 0..<6 where !focus().hasPrefix("Size") { remote.press(.down); sleep(1); trail.append(focus()) }
        XCTAssertTrue(focus().hasPrefix("Size"), "Size was not reached: \(trail)")
        remote.press(.select); sleep(2)
        trail = [focus()]
        for _ in 0..<10 where !focus().hasPrefix("160%") { remote.press(.down); sleep(1); trail.append(focus()) }
        snap("sizes")
        XCTAssertTrue(focus().hasPrefix("160%"), "160% was not reached: \(trail)")
        let before = Double(player.value as? String ?? "") ?? -1
        remote.press(.select)
        // The player stays: no waiting screen, and the position keeps going on from where it was.
        var reloaded = false
        for _ in 0..<6 { if waiting.exists || !player.exists { reloaded = true }; sleep(1) }
        snap("after")
        let after = Double(player.value as? String ?? "") ?? -1
        XCTAssertFalse(reloaded, "The video loaded again")
        XCTAssertGreaterThan(after, before, "Playback did not go on (\(before) -> \(after))")
        XCTAssertEqual(app.state, .runningForeground)
    }

    /// A danmaku server's page with two or more servers: the remote reaches Move to Top, Move Up and Remove (#3644,
    /// #3973). The whole page used to be one focusable view around its rows, so none of them could be selected.
    func testDanmakuServerPageRowsTakeFocus() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-qaSection", "settings", "-qaPage", "danmaku-style", "-qaIsolatedData", "1",
                               "-danmakuServers", "(\"https://one.example\", \"https://two.example\", \"https://three.example\")",
                               "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
        let remote = XCUIRemote.shared
        let focused = app.descendants(matching: .any).matching(NSPredicate(format: "hasFocus == true")).firstMatch
        func focus() -> String { focused.exists ? focused.label : "none" }
        func snap(_ name: String) { let shot = XCTAttachment(screenshot: app.screenshot()); shot.name = name; shot.lifetime = .keepAlways; add(shot) }
        sleep(4)
        // A notice about a newer version can cover the page at launch, with its OK in focus.
        if app.buttons["OK"].exists { remote.press(.select); sleep(2) }
        var trail = [focus()]
        for _ in 0..<30 where !focus().hasPrefix("Danmaku Servers") { remote.press(.down); sleep(1); trail.append(focus()) }
        XCTAssertTrue(focus().hasPrefix("Danmaku Servers"), "Danmaku Servers was not reached: \(trail)")
        remote.press(.select); sleep(2)
        trail = [focus()]
        for _ in 0..<8 where !focus().contains("three.example") { remote.press(.down); sleep(1); trail.append(focus()) }
        snap("servers")
        XCTAssertTrue(focus().contains("three.example"), "The third server was not reached: \(trail)")
        remote.press(.select); sleep(2)
        let first = focus()
        snap("server page")
        XCTAssertTrue(first.hasPrefix("Move to Top"), "Focus is not on Move to Top: \(first)")
        remote.press(.down); sleep(1)
        let second = focus()
        remote.press(.down); sleep(1)
        let third = focus()
        snap("remove focused")
        XCTAssertTrue(second.hasPrefix("Move Up"), "Down from Move to Top did not reach Move Up: \(second)")
        XCTAssertTrue(third.hasPrefix("Remove"), "Down from Move Up did not reach Remove: \(third)")
        // Back still goes back, not out of the app.
        remote.press(.menu); sleep(2)
        XCTAssertEqual(app.state, .runningForeground)
        XCTAssertTrue(focus().contains("three.example"), "Back did not return to the servers: \(focus())")
    }

    func testRemoteMovesBetweenSourceCategoriesAndPosters() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-qaSection", "sites", "-qaIsolatedData", "1",
                               "-qaSubscription", "http://127.0.0.1:8776/config.json",
                               "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()

        let remote = XCUIRemote.shared
        let browse = app.buttons["sources.browseAll"]
        if app.alerts.buttons["OK"].waitForExistence(timeout: 5) { remote.press(.select) }
        XCTAssertTrue(browse.waitForExistence(timeout: 30))
        let focused = app.descendants(matching: .any).matching(NSPredicate(format: "hasFocus == true")).firstMatch
        for _ in 0..<5 where !browse.hasFocus {
            remote.press(sidebarIsExpanded(in: app) ? .right : .down)
        }
        XCTAssertTrue(browse.hasFocus, "Browse All Sources was unreachable. Focus: \(focused.label)")
        remote.press(.select)

        let source = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "标准视频")).firstMatch
        XCTAssertTrue(app.buttons["page.search"].waitForExistence(timeout: 10))
        for _ in 0..<20 where !source.hasFocus {
            if sidebarIsExpanded(in: app) { remote.press(.right) }
            else if source.exists && abs(source.frame.midY - focused.frame.midY) < 50 {
                remote.press(source.frame.midX > focused.frame.midX ? .right : .left)
            } else { remote.press(.down) }
        }
        XCTAssertTrue(source.hasFocus, "The standard source was unreachable. Focus: \(focused.label)")
        remote.press(.select)

        let movies = app.buttons["电影"]
        let series = app.buttons["电视剧"]
        let firstPoster = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "测试影片 01")).firstMatch
        let secondPoster = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "测试影片 02")).firstMatch
        XCTAssertTrue(firstPoster.waitForExistence(timeout: 15))
        XCTAssertTrue(movies.hasFocus, "The first category did not take focus. Focus: \(focused.label)")
        remote.press(.right)
        XCTAssertTrue(series.hasFocus)
        remote.press(.left)
        XCTAssertTrue(movies.hasFocus)
        remote.press(.down)
        XCTAssertTrue(firstPoster.hasFocus)
        remote.press(.right)
        XCTAssertTrue(secondPoster.hasFocus)
        remote.press(.left)
        XCTAssertTrue(firstPoster.hasFocus)
        remote.press(.up)
        XCTAssertTrue(movies.hasFocus)
    }

    /// A source page searches from the remote: the search keyboard has no return key, so a Search
    /// button below it runs the query that was typed, and typing alone does not search.
    func testSourcePageSearchesWithTheSearchButton() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-qaSection", "sites", "-qaPage", "site:qa-standard", "-qaSearchDraft", "hello", "-qaIsolatedData", "1",
                               "-qaSubscription", "http://127.0.0.1:8776/config.json",
                               "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
        let remote = XCUIRemote.shared
        XCTAssertTrue(shown("测试影片 01", in: app).waitForExistence(timeout: 60), "The source page did not load")
        // `-qaSearchDraft` stands in for typing (UI tests cannot type into the tvOS search keyboard).
        let submit = app.buttons["site.search.submit"]
        XCTAssertTrue(submit.waitForExistence(timeout: 10), "A typed query did not show the Search button")
        // Focus starts in the tab sidebar; right moves it into the search keyboard.
        remote.press(.right); sleep(1)
        XCTAssertFalse(shown("hello 01", in: app).exists, "The search ran before it was submitted")
        // Down from the keyboard lands on the Search button.
        remote.press(.down); sleep(1)
        remote.press(.select)
        XCTAssertTrue(shown("hello 01", in: app).waitForExistence(timeout: 20), "Pressing Search did not show results")
        XCTAssertFalse(submit.exists, "The Search button stayed after its query ran")
    }
    @MainActor func testDetailEpisodesUseFourColumnsAndScrollLongFocusedTitles() {
        let app = XCUIApplication()
        app.launchArguments = ["-qaSection", "sites", "-qaPage", "open-detail:qa-standard:qa-episode-grid", "-qaIsolatedData", "1",
                               "-qaSubscription", "http://127.0.0.1:8776/config.json", "-episodesReversed", "NO", "-tmdbLookups", "NO",
                               "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
        let remote = XCUIRemote.shared
        if app.alerts.buttons["OK"].exists { remote.press(.select) }

        let open = app.buttons["qa.open-detail"]
        XCTAssertTrue(open.waitForExistence(timeout: 30))
        for _ in 0..<4 where !open.hasFocus { remote.press(.right) }
        XCTAssertTrue(open.hasFocus)
        remote.press(.select)

        let play = app.buttons["Play"]
        XCTAssertTrue(play.waitForExistence(timeout: 20))
        let longTitle = "A midnight broadcast follows the last train across the mountains to its final destination"
        let first = app.buttons[longTitle]
        let fourth = app.buttons["Part D"]
        let fifth = app.buttons["Part E"]
        for _ in 0..<6 where !first.exists || !first.hasFocus {
            remote.press(.down)
            usleep(500_000)
        }
        XCTAssertTrue(first.hasFocus)
        XCTAssertEqual(first.frame.midY, fourth.frame.midY, accuracy: 8)
        XCTAssertGreaterThan(fifth.frame.midY, fourth.frame.midY)
        XCTAssertLessThan(fifth.frame.minX, first.frame.midX)

        let start = first.screenshot()
        sleep(2)
        let scrolled = first.screenshot()
        XCTAssertTrue(first.hasFocus)
        XCTAssertNotEqual(start.pngRepresentation, scrolled.pngRepresentation, "The long episode title did not scroll")
        for (name, screenshot) in [("Episode title at start", start), ("Episode title scrolled", scrolled)] {
            let attachment = XCTAttachment(screenshot: screenshot)
            attachment.name = name
            attachment.lifetime = .keepAlways
            add(attachment)
        }
    }

    /// A video with several sources and one file each: the rail ends above Play, so Right from the
    /// Play row once found nothing and the source chips were unreachable with the remote.
    func testRemoteReachesTheSourceChips() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-qaSection", "sites", "-qaPage", "open-detail:qa-standard:drive", "-qaIsolatedData", "1",
                               "-qaSubscription", "http://127.0.0.1:8776/config.json",
                               "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
        let remote = XCUIRemote.shared
        let open = app.buttons["qa.open-detail"]
        XCTAssertTrue(open.waitForExistence(timeout: 60), "The QA page did not appear")
        let chips = ["夸父原1", "夸父智1", "嘟嘟无限2"].map { app.buttons[$0] }
        let second = chips[1]
        for _ in 0..<4 where !second.exists {
            remote.press(.right); sleep(1); remote.press(.select)
            _ = second.waitForExistence(timeout: 8)
        }
        XCTAssertTrue(second.exists, "The video page did not open")
        sleep(2)
        // Play takes focus once the details load; Download is under it, as on the Bilibili page, and the episodes are
        // under the hero.
        XCTAssertTrue(app.buttons["Play"].hasFocus, "Play did not take focus when the details loaded")
        let file = app.buttons["[18.35GB] 玩-居-宗 01.mkv"]
        remote.press(.down); sleep(1)
        XCTAssertTrue(app.buttons["detail.download"].hasFocus || app.buttons["detail.favorite"].hasFocus, "Down from Play did not reach Download or Favorite")
        // The rows under the hero are lazy: the file's row exists only once it is on screen.
        func inRail() -> Bool { (file.exists && file.hasFocus) || chips.contains { $0.exists && $0.hasFocus } }
        for _ in 0..<4 where !inRail() { remote.press(.down); sleep(1) }
        XCTAssertTrue(inRail(), "Down from Download did not reach the episode rail")
        if file.exists && file.hasFocus { remote.press(.up); sleep(1) }
        XCTAssertTrue(chips.contains { $0.hasFocus }, "Up from the file did not reach the source chips")
        for _ in 0..<3 where !second.hasFocus {
            remote.press(chips[0].hasFocus ? .right : .left); sleep(1)
        }
        remote.press(.select); sleep(1)
        XCTAssertTrue(second.isSelected, "Select did not switch the source")
        // Left from the chips goes back to the left column.
        for _ in 0..<3 where chips.contains(where: { $0.hasFocus }) { remote.press(.left); sleep(1) }
        XCTAssertFalse(chips.contains { $0.hasFocus } || file.hasFocus, "Left did not leave the episode rail")
    }
    /// The Bilibili source's home rows are Discover's: Left from a row's first cover opens See All, which lists the row
    /// (the home's rows give way to it).
    func testBilibiliRowSeeAllOpensFromTheLeft() throws {
        let app = XCUIApplication()
        // A version no release is newer than: the What's New screen would cover the page.
        app.launchArguments = ["-qaSection", "sites", "-qaPage", "site:builtin.bilibili", "-qaIsolatedData", "1", "-qaVersion", "99",
                               "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
        let remote = XCUIRemote.shared
        func snap(_ name: String) { let shot = XCTAttachment(screenshot: app.screenshot()); shot.name = name; shot.lifetime = .keepAlways; add(shot) }
        // See All is a hidden sliver until Left reveals it: wait for the rows.
        let mores = app.buttons.matching(identifier: "watchnow.more")
        let popular = app.staticTexts["Popular"]
        XCTAssertTrue(popular.waitForExistence(timeout: 90), "The home has no Popular row")
        sleep(3)
        let focused = app.descendants(matching: .any).matching(NSPredicate(format: "hasFocus == true")).firstMatch
        // Focus starts in the tab sidebar: Right into the page, then Down past the search keyboard, the sign-in card and
        // the chips to a cover, taller than any control.
        remote.press(.right); sleep(2)
        for _ in 0..<8 where !(focused.exists && focused.frame.height > 150) { remote.press(.down); sleep(1) }
        XCTAssertTrue(focused.frame.height > 150, "Down did not reach a row of covers: \(focused.identifier) \(focused.frame)")
        snap("cover")
        let seeAll = mores.matching(NSPredicate(format: "hasFocus == true")).firstMatch
        for _ in 0..<4 where !seeAll.exists { remote.press(.left); sleep(1) }
        snap("see all")
        XCTAssertTrue(seeAll.exists, "Left from the row's first cover did not reach See All")
        remote.press(.select); sleep(5)
        snap("listed")
        XCTAssertFalse(popular.exists, "See All did not open the row's list")
    }

    /// The address row on Add Subscription opens its alert and the app keeps answering the remote. On tvOS 27 any
    /// alert or sheet over a page pushed in a tab froze the app: `openRoute` was a new closure on every update, so
    /// the stack never settled (#272).
    func testAddSubscriptionAddressOpensWithoutFreezing() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-qaSection", "settings", "-qaIsolatedData", "1",
                               "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
        let remote = XCUIRemote.shared
        let add = app.buttons["Add Subscription"].firstMatch
        XCTAssertTrue(add.waitForExistence(timeout: 60), "Settings did not appear")
        sleep(3)
        // A notice about a newer version can cover the page at launch, with its OK in focus.
        if app.buttons["OK"].exists { remote.press(.select); sleep(2) }
        remote.press(.right); sleep(1)
        for _ in 0..<20 where !add.hasFocus { remote.press(.down); usleep(600_000) }
        XCTAssertTrue(add.hasFocus, "Add Subscription did not take focus")
        remote.press(.select)
        let address = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Subscription URL'")).firstMatch
        XCTAssertTrue(address.waitForExistence(timeout: 10), "Add Subscription did not open")
        sleep(2)
        for _ in 0..<4 where !address.hasFocus { remote.press(.up); usleep(600_000) }
        remote.press(.select)
        XCTAssertTrue(app.alerts.firstMatch.waitForExistence(timeout: 10), "The address alert did not appear")
        remote.press(.menu); sleep(2)
        XCTAssertFalse(app.alerts.firstMatch.exists, "Back did not close the address alert")
        XCTAssertTrue(address.exists, "Back from the alert left Add Subscription")
        remote.press(.menu); sleep(2)
        XCTAssertTrue(add.waitForExistence(timeout: 10), "Back did not return to Settings")
        XCTAssertEqual(app.state, .runningForeground)
    }
    /// A typed address stays when the alert closes by anything but Cancel. tvOS 18 also shows the alert's text field
    /// as a button under it, the first one Down reaches; selecting it closed the alert and dropped the address (#291).
    func testAddSubscriptionKeepsTheTypedAddress() throws {
        let typed = "http://127.0.0.1:8776/config.json"
        let app = XCUIApplication()
        // On tvOS 18, XCTest's runtime-issue hook crashed the app on a UIKit log fault when the text field took focus.
        app.launchEnvironment = ["OS_ACTIVITY_MODE": "disable"]
        app.launchArguments = ["-qaSection", "settings", "-qaIsolatedData", "1",
                               "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
        let remote = XCUIRemote.shared
        let add = app.buttons["Add Subscription"].firstMatch
        XCTAssertTrue(add.waitForExistence(timeout: 60), "Settings did not appear")
        sleep(3)
        if app.buttons["OK"].exists { remote.press(.select); sleep(2) }
        remote.press(.right); sleep(1)
        for _ in 0..<20 where !add.hasFocus { remote.press(.down); usleep(600_000) }
        remote.press(.select)
        let address = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Subscription URL'")).firstMatch
        XCTAssertTrue(address.waitForExistence(timeout: 10), "Add Subscription did not open")
        sleep(2)
        for _ in 0..<4 where !address.hasFocus { remote.press(.up); usleep(600_000) }
        remote.press(.select)
        let alert = app.alerts.firstMatch
        XCTAssertTrue(alert.waitForExistence(timeout: 10), "The address alert did not appear")
        sleep(1)
        // Select opens the keyboard on the focused text field; Menu returns to the alert with the text kept.
        remote.press(.select); sleep(3)
        app.typeText(typed); sleep(1)
        remote.press(.menu); sleep(2)
        XCTAssertTrue(alert.exists, "Leaving the keyboard closed the alert")
        let fieldButton = alert.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Subscription URL'")).firstMatch
        let close = fieldButton.exists ? fieldButton : alert.buttons["Done"].firstMatch
        for _ in 0..<3 where !close.hasFocus { remote.press(.down); usleep(700_000) }
        for _ in 0..<2 where !close.hasFocus { remote.press(.right); usleep(700_000) }
        XCTAssertTrue(close.hasFocus, "\(close.label) did not take focus")
        remote.press(.select); sleep(2)
        XCTAssertFalse(alert.exists, "\(close.label) did not close the alert")
        XCTAssertTrue(address.label.hasSuffix(typed), "The typed address was not kept: \(address.label)")
    }

    /// Down from the download queue reaches the finished episodes under it while other episodes are still downloading.
    func testRemoteReachesDownloadedEpisodesWhileOthersDownload() throws {
        let app = XCUIApplication()
        // Episodes 1 and 2 arrive at once, 3 and 4 take minutes (Scripts/qa-server.py).
        app.launchArguments = ["-qaSection", "downloads", "-qaIsolatedData", "1", "-qaDownload", "qa-downloads:1:4", "-downloadsSimultaneous", "4",
                               "-qaSubscription", "http://127.0.0.1:8776/downloads-config.json",
                               "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
        let remote = XCUIRemote.shared
        // What's New covers the page on a fresh install.
        if app.buttons["OK"].waitForExistence(timeout: 20) { remote.press(.select); sleep(2) }
        let episodes = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Play 第'"))
        XCTAssertTrue(app.buttons["Pause"].firstMatch.waitForExistence(timeout: 60), "Nothing was downloading")
        // Episodes 1 and 2 finish in a moment. Below a queue as tall as the screen, a lazy list never built them.
        sleep(10)
        XCTAssertTrue(app.buttons["Pause"].firstMatch.exists, "Nothing was still downloading")
        let focused = app.descendants(matching: .any).matching(NSPredicate(format: "hasFocus == true")).firstMatch
        remote.press(.right); sleep(1)
        var trail: [String] = []
        for _ in 0..<14 where !episodes.allElementsBoundByIndex.contains(where: { $0.hasFocus }) {
            trail.append(focused.exists ? focused.label : "-")
            remote.press(.down); usleep(800_000)
        }
        let shot = XCTAttachment(screenshot: app.screenshot()); shot.lifetime = .keepAlways; add(shot)
        XCTAssertTrue(episodes.allElementsBoundByIndex.contains(where: { $0.hasFocus }),
                      "Down never reached the downloaded episodes; focus went \(trail.joined(separator: " > "))")
    }

    /// Down from the storage card reaches a show when fewer are cached than fit in a row (#1324). It moved to the sort
    /// buttons at the right and stopped there, with no show under them; Up still goes back the same way.
    func testRemoteReachesASingleCachedShow() throws {
        let app = XCUIApplication()
        // Episode 1 arrives at once (Scripts/qa-server.py): one film, one card at the left.
        app.launchArguments = ["-qaSection", "downloads", "-qaIsolatedData", "1", "-qaDownload", "qa-downloads:1:1",
                               "-qaSubscription", "http://127.0.0.1:8776/downloads-config.json",
                               "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
        let remote = XCUIRemote.shared
        if app.buttons["OK"].waitForExistence(timeout: 20) { remote.press(.select); sleep(2) }
        let card = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Play '")).firstMatch
        XCTAssertTrue(card.waitForExistence(timeout: 60), "The episode was never cached")
        sleep(3)
        let focused = app.descendants(matching: .any).matching(NSPredicate(format: "hasFocus == true")).firstMatch
        remote.press(.right); sleep(1)
        var trail: [String] = []
        for _ in 0..<4 where !card.hasFocus {
            remote.press(.down); usleep(800_000)
            trail.append(focused.exists ? focused.label : "-")
        }
        let shot = XCTAttachment(screenshot: app.screenshot()); shot.lifetime = .keepAlways; add(shot)
        XCTAssertTrue(card.hasFocus, "Down never reached the cached show; focus went \(trail.joined(separator: " > "))")
        // Up goes to the sort buttons above the shows, then to the storage card.
        let top = card.frame.minY
        remote.press(.up); sleep(1)
        XCTAssertTrue(!card.hasFocus && focused.frame.maxY <= top && !focused.label.hasPrefix("Storage"),
                      "Up from the show did not reach the sort buttons: \(focused.label)")
        remote.press(.up); sleep(1)
        XCTAssertTrue(focused.label.hasPrefix("Storage"), "Up from the sort buttons did not reach the storage card: \(focused.label)")
    }

    /// Delete All on Apple TV asks for a second press instead of a dialog, which hangs a pushed tvOS page (#272). Moving
    /// off the button takes the question back; the second press empties the cache (#1704).
    func testDeleteAllAsksForASecondPress() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-qaSection", "downloads", "-qaIsolatedData", "1", "-qaDownload", "qa-downloads:1:1",
                               "-qaSubscription", "http://127.0.0.1:8776/downloads-config.json",
                               "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
        let remote = XCUIRemote.shared
        if app.buttons["OK"].waitForExistence(timeout: 20) { remote.press(.select); sleep(2) }
        let card = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Play '")).firstMatch
        XCTAssertTrue(card.waitForExistence(timeout: 60), "The episode was never cached")
        sleep(3)
        let deleteAll = app.buttons["downloads.deleteAll"]
        let focused = app.descendants(matching: .any).matching(NSPredicate(format: "hasFocus == true")).firstMatch
        remote.press(.right); sleep(1)
        for _ in 0..<4 where !card.hasFocus { remote.press(.down); usleep(800_000) }
        XCTAssertTrue(card.hasFocus, "Down never reached the cached show")
        // Up to the header's buttons, then right to Delete All, the last of them.
        remote.press(.up); sleep(1)
        var trail: [String] = []
        for _ in 0..<4 where !deleteAll.hasFocus {
            trail.append(focused.exists ? focused.label : "-")
            remote.press(.right); usleep(800_000)
        }
        XCTAssertTrue(deleteAll.hasFocus, "Right along the header never reached Delete All; focus went \(trail.joined(separator: " > "))")
        XCTAssertEqual(deleteAll.label, "Delete All")
        remote.press(.select); sleep(1)
        XCTAssertEqual(deleteAll.label, "Press Again to Delete All", "The first press did not ask again")
        XCTAssertTrue(card.exists, "The first press already deleted the show")
        let asking = XCTAttachment(screenshot: app.screenshot()); asking.lifetime = .keepAlways; add(asking)
        remote.press(.left); sleep(1)
        remote.press(.right); sleep(1)
        XCTAssertTrue(deleteAll.hasFocus, "Right did not come back to Delete All")
        XCTAssertEqual(deleteAll.label, "Delete All", "Moving off the button did not take the question back")
        remote.press(.select); sleep(1)
        remote.press(.select); sleep(3)
        let shot = XCTAttachment(screenshot: app.screenshot()); shot.lifetime = .keepAlways; add(shot)
        XCTAssertFalse(card.exists, "The second press did not delete the cached show")
    }

    @MainActor func testGlobalSearchShowsTwoGridsBeforeOpeningTheKeyboard() {
        let app = XCUIApplication()
        app.launchArguments = ["-qaSection", "search", "-qaIsolatedData", "1", "-qaNoCloudSources", "1",
                               "-qaSubscription", "http://127.0.0.1:8776/config.json",
                               "-qaSearchHistory", "History A|History B|History C|History D|History E|History F",
                               "-qaSearchTrending", "Trending A|Trending B|Trending C|Trending D|few|Trending F",
                               "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
        let remote = XCUIRemote.shared
        if app.alerts.buttons["OK"].exists { remote.press(.select) }

        let field = app.buttons["search.field"]
        let recent = app.buttons["search.history.0"]
        let nextRecentRow = app.buttons["search.history.4"]
        let trending = app.buttons["search.trending.0"]
        let nextTrendingRow = app.buttons["search.trending.4"]
        XCTAssertTrue(nextTrendingRow.waitForExistence(timeout: 30))
        XCTAssertTrue(field.exists)
        XCTAssertFalse(app.searchFields.firstMatch.exists)
        XCTAssertGreaterThan(recent.frame.minY, field.frame.maxY)
        XCTAssertGreaterThanOrEqual(recent.frame.minX, field.frame.minX)
        XCTAssertGreaterThan(nextRecentRow.frame.minY, recent.frame.maxY)
        XCTAssertGreaterThan(trending.frame.minY, nextRecentRow.frame.maxY)
        XCTAssertGreaterThan(nextTrendingRow.frame.minY, trending.frame.maxY)

        let focused = app.descendants(matching: .any).matching(NSPredicate(format: "hasFocus == true")).firstMatch
        for _ in 0..<14 where !nextTrendingRow.hasFocus {
            if sidebarIsExpanded(in: app) || !focused.exists {
                remote.press(.right)
            } else {
                let frame = focused.frame
                let target = nextTrendingRow.frame
                let inGrid = focused.identifier.hasPrefix("search.history.") || focused.identifier.hasPrefix("search.trending.")
                if inGrid && abs(frame.midX - target.midX) > 35 {
                    remote.press(frame.midX < target.midX ? .right : .left)
                } else {
                    remote.press(frame.midY < target.midY ? .down : .up)
                }
            }
        }
        XCTAssertTrue(nextTrendingRow.hasFocus, "The remote could not reach the second trending row. Focus: \(focused.label)")
        remote.press(.select)
        XCTAssertTrue(shown("few 01", in: app).waitForExistence(timeout: 45))
        XCTAssertFalse(app.searchFields.firstMatch.exists)
    }

    /// Up from anywhere in Global Search's results reaches the search field beside the sidebar button. The field was
    /// 560 points wide at the left, nothing sat above most of the results, and once a search had run the field could
    /// not be reached to search again.
    func testUpFromSearchResultsReachesTheSearchField() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-qaSection", "search", "-qaQuery", "hello", "-qaIsolatedData", "1",
                               "-qaSubscription", "http://127.0.0.1:8776/config.json",
                               "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
        let remote = XCUIRemote.shared
        if app.buttons["OK"].waitForExistence(timeout: 20) { remote.press(.select); sleep(2) }
        let field = app.buttons["search.field"]
        let results = shown("hello 01", in: app).waitForExistence(timeout: 60)
        if !results { let shot = XCTAttachment(screenshot: app.screenshot()); shot.lifetime = .keepAlways; add(shot) }
        XCTAssertTrue(results, "The search showed no results")
        sleep(3)
        let focused = app.descendants(matching: .any).matching(NSPredicate(format: "hasFocus == true")).firstMatch
        // Into the results, out to their right end and down a row: the posters furthest from the field.
        // Focus may start in the tab sidebar; right moves it into the page.
        remote.press(.right); sleep(1)
        var down: [String] = []
        for _ in 0..<6 where !focused.label.contains("hello") {
            down.append("\(focused.elementType.rawValue):\(focused.identifier):\(focused.label)")
            remote.press(.down); sleep(1)
        }
        let near = XCTAttachment(screenshot: app.screenshot()); near.lifetime = .keepAlways; add(near)
        XCTAssertTrue(focused.label.contains("hello"), "Focus did not reach the results; went \(down.joined(separator: " > ")) then \(focused.debugDescription.prefix(600))")
        for _ in 0..<8 { remote.press(.right); usleep(600_000) }
        remote.press(.down); sleep(1)
        if !focused.label.contains("hello") { remote.press(.up); sleep(1) }
        let far = XCTAttachment(screenshot: app.screenshot()); far.lifetime = .keepAlways; add(far)
        XCTAssertTrue(focused.label.contains("hello"), "Focus left the results; it is on \(focused.label)")
        var trail: [String] = []
        for _ in 0..<10 where !field.hasFocus {
            trail.append(focused.exists ? focused.label : "-")
            remote.press(.up); usleep(800_000)
        }
        let shot = XCTAttachment(screenshot: app.screenshot()); shot.lifetime = .keepAlways; add(shot)
        XCTAssertTrue(field.hasFocus, "Up never reached the search field; focus went \(trail.joined(separator: " > "))")
        remote.press(.select)
        XCTAssertTrue(app.searchFields.firstMatch.waitForExistence(timeout: 10), "Selecting the field did not open the keyboard")
    }

    /// A search whose results fit in one row (#481): Down from the search field, and from the far end of the rows
    /// above the results, reaches them. Without Yingxia's own sources, which
    /// would add more results.
    func testDownReachesASingleRowOfSearchResults() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-qaSection", "search", "-qaQuery", "few", "-qaIsolatedData", "1", "-qaNoCloudSources", "1",
                               "-qaSubscription", "http://127.0.0.1:8776/config.json",
                               "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
        let remote = XCUIRemote.shared
        if app.buttons["OK"].waitForExistence(timeout: 20) { remote.press(.select); sleep(2) }
        let field = app.buttons["search.field"]
        let results = shown("few 01", in: app).waitForExistence(timeout: 60)
        let first = XCTAttachment(screenshot: app.screenshot()); first.lifetime = .keepAlways; add(first)
        XCTAssertTrue(results, "The search showed no results")
        XCTAssertFalse(shown("few 03", in: app).exists, "The fixture should give two results per source")
        // Wait for the slow source too, so the rows above the results stop changing.
        sleep(5)
        let focused = app.descendants(matching: .any).matching(NSPredicate(format: "hasFocus == true")).firstMatch
        remote.press(.right); sleep(1)
        for _ in 0..<8 where !field.hasFocus { remote.press(.up); usleep(800_000) }
        XCTAssertTrue(field.hasFocus, "Up never reached the search field")
        var trail: [String] = []
        for _ in 0..<8 where !focused.label.contains("few") {
            trail.append("\(focused.identifier):\(focused.label)")
            remote.press(.down); sleep(1)
        }
        let down = XCTAttachment(screenshot: app.screenshot()); down.lifetime = .keepAlways; add(down)
        XCTAssertTrue(focused.label.contains("few"), "Down from the field never reached the results; went \(trail.joined(separator: " > "))")
        // Now from the far right of each row above the results.
        for _ in 0..<8 where !field.hasFocus { remote.press(.up); usleep(800_000) }
        remote.press(.down); sleep(1)
        for _ in 0..<8 { remote.press(.right); usleep(600_000) }
        trail = []
        for _ in 0..<8 where !focused.label.contains("few") {
            trail.append("\(focused.identifier):\(focused.label)")
            remote.press(.down); sleep(1)
        }
        let far = XCTAttachment(screenshot: app.screenshot()); far.lifetime = .keepAlways; add(far)
        XCTAssertTrue(focused.label.contains("few"), "Down from the right end never reached the results; went \(trail.joined(separator: " > "))")
    }

    func testWatchNowFailureActionsTakeRemoteFocus() throws {
        let app = XCUIApplication()
        let feed = "http://127.0.0.1:8776/watch-now-cache/feed"
        app.launchArguments = ["-qaSection", "home", "-qaIsolatedData", "1",
                               "-qaSubscription", "http://127.0.0.1:8776/watch-now-failure.json",
                               "-qaReleaseFeed", feed,
                               "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()

        let remote = XCUIRemote.shared
        let source = app.buttons["recommendations.source"]
        let history = app.buttons["watchnow.history"]
        let posterSize = app.buttons["home.posterSize"]
        let retry = app.buttons["Retry"]
        XCTAssertTrue(retry.waitForExistence(timeout: 30), "Watch Now did not show the source failure")
        let notice = app.alerts.buttons["OK"].firstMatch
        if notice.exists {
            remote.press(.select)
            XCTAssertTrue(notice.waitForNonExistence(timeout: 5))
        }
        if sidebarIsExpanded(in: app) { remote.press(.right) }
        if !source.hasFocus && !retry.hasFocus { remote.press(.up) }
        if retry.hasFocus { remote.press(.up) }
        let focused = app.descendants(matching: .any).matching(NSPredicate(format: "hasFocus == true")).firstMatch
        XCTAssertTrue(source.hasFocus, "The source button was unreachable; focus is \(focused.label)")

        remote.press(.down)
        XCTAssertTrue(retry.hasFocus, "The retry button was unreachable; focus is \(focused.label)")
        remote.press(.up)
        let restoredSource = NSPredicate(format: "hasFocus == true")
        let returned = XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: restoredSource, object: source)], timeout: 2)
        if returned != .completed { add(XCTAttachment(screenshot: app.screenshot())) }
        XCTAssertEqual(returned, .completed, "Up from Retry did not return to the source button. Focus: \(focused.label)")
        remote.press(.right)
        XCTAssertTrue(posterSize.hasFocus, "Right from the source button did not reach Poster Size")
        remote.press(.right)
        XCTAssertTrue(history.hasFocus, "Right from Poster Size did not reach Playback History")
        remote.press(.left)
        XCTAssertTrue(posterSize.hasFocus, "Left from Playback History did not return to Poster Size")
        remote.press(.down)
        XCTAssertTrue(retry.hasFocus, "Down from Poster Size did not reach Retry")
        remote.press(.select)
        XCTAssertTrue(retry.waitForNonExistence(timeout: 5), "Selecting Retry did not start a new request")
        XCTAssertTrue(retry.waitForExistence(timeout: 10), "The retry failed without showing the recovery actions again")
        if retry.hasFocus { remote.press(.up) }
        XCTAssertTrue(source.hasFocus, "The source button did not regain focus after retrying")
        remote.press(.select)
        XCTAssertTrue(app.staticTexts["Recommendation Source"].waitForExistence(timeout: 10),
                      "Select did not open the source picker")
    }

    func testRecommendationSourcePickerShowsSelectedSourceInTwoColumns() throws {
        let app = XCUIApplication()
        let address = "http://127.0.0.1:8776/watch-now-picker.json"
        let feed = "http://127.0.0.1:8776/watch-now-cache/feed"
        app.launchArguments = ["-qaSection", "home", "-qaIsolatedData", "1", "-qaSubscription", address,
                               "-recommendationSource", "qa-picker-39",
                               "-qaReleaseFeed", feed,
                               "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]

        let remote = XCUIRemote.shared
        let picker = app.buttons["recommendations.source"]
        let layout = app.buttons["recommendations.layout"]
        let visibility = app.buttons["sources.hidden.open"]
        let group = app.buttons["recommendations.group." + address]
        func openPicker() {
            XCTAssertTrue(picker.waitForExistence(timeout: 30))
            XCTAssertTrue(app.buttons["Retry"].waitForExistence(timeout: 15))
            if sidebarIsExpanded(in: app) { remote.press(.right) }
            XCTAssertTrue(picker.hasFocus)
            remote.press(.select)
            XCTAssertTrue(layout.waitForExistence(timeout: 10))
        }
        func focusLayout() {
            for _ in 0..<41 where !layout.hasFocus && !visibility.hasFocus && !group.hasFocus { remote.press(.up) }
            for _ in 0..<3 where !layout.hasFocus { remote.press(.right) }
            XCTAssertTrue(layout.hasFocus, "The layout button should be reachable from the list")
        }
        app.launch()
        openPicker()
        if layout.label == "Show in Two Columns" {
            focusLayout()
            remote.press(.select)
            XCTAssertEqual(layout.label, "Show in One Column")
            remote.press(.menu)
            openPicker()
        }
        XCTAssertEqual(layout.label, "Show in One Column")
        let source = app.buttons["recommendations.pick.qa-picker-39"]
        for _ in 0..<5 where !source.exists || !source.hasFocus { sleep(1) }
        XCTAssertTrue(source.exists && source.hasFocus, "The selected source should be visible and focused")
        XCTAssertTrue(source.isSelected)
        XCTAssertGreaterThan(source.frame.maxY, app.frame.maxY - 160, "The last source left a blank area below it")

        let previous = app.buttons["recommendations.pick.qa-picker-38"]
        let neighbor = app.buttons["recommendations.pick.qa-picker-37"]
        XCTAssertEqual(previous.frame.midY, neighbor.frame.midY, accuracy: 4)
        XCTAssertGreaterThan(previous.frame.midX, neighbor.frame.midX)
        XCTAssertEqual(visibility.frame.midY, layout.frame.midY, accuracy: 4)
        XCTAssertEqual(group.frame.midY, layout.frame.midY, accuracy: 4)
        let screenshot = XCTAttachment(screenshot: app.screenshot())
        screenshot.name = "Recommendation Source in two columns"
        screenshot.lifetime = .keepAlways
        add(screenshot)

        focusLayout()
        remote.press(.select)
        XCTAssertEqual(layout.label, "Show in Two Columns")
        func sourceIsVisible() -> Bool {
            source.exists && source.frame.minY >= layout.frame.maxY && source.frame.maxY <= app.frame.maxY
        }
        for _ in 0..<5 where !sourceIsVisible() { sleep(1) }
        XCTAssertTrue(sourceIsVisible(), "Switching columns should keep the selected source visible")
        XCTAssertEqual(previous.frame.midX, source.frame.midX, accuracy: 4)

        remote.press(.left)
        XCTAssertTrue(visibility.hasFocus, "Source visibility should be beside the layout button")
        remote.press(.select)
        XCTAssertTrue(app.buttons["Hide All Sources"].waitForExistence(timeout: 5))
    }

    @MainActor func testWatchNowCyclesPosterSizeBesideSource() throws {
        let app = XCUIApplication()
        let feed = "http://127.0.0.1:8776/watch-now-cache/feed"
        app.launchArguments = ["-qaSection", "home", "-qaIsolatedData", "1",
                               "-qaSubscription", "http://127.0.0.1:8776/watch-now-cache.json",
                               "-qaReleaseFeed", feed,
                               "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()

        let remote = XCUIRemote.shared
        let source = app.buttons["recommendations.source"]
        let history = app.buttons["watchnow.history"]
        let size = app.buttons["home.posterSize"]
        let search = app.buttons["watchnow.search"]
        XCTAssertTrue(source.waitForExistence(timeout: 30))
        XCTAssertTrue(history.exists)
        XCTAssertTrue(size.exists)
        XCTAssertTrue(search.exists)
        XCTAssertEqual(history.frame.midY, source.frame.midY, accuracy: 4)
        XCTAssertEqual(size.frame.midY, source.frame.midY, accuracy: 4)
        XCTAssertEqual(search.frame.midY, source.frame.midY, accuracy: 4)
        XCTAssertGreaterThan(history.frame.minX, source.frame.maxX)
        XCTAssertGreaterThan(size.frame.minX, source.frame.maxX)
        XCTAssertGreaterThan(history.frame.minX, size.frame.maxX)
        XCTAssertGreaterThan(search.frame.minX, history.frame.maxX)

        let focused = app.descendants(matching: .any).matching(NSPredicate(format: "hasFocus == true")).firstMatch
        func isInTopRow() -> Bool { source.hasFocus || history.hasFocus || size.hasFocus || search.hasFocus }
        for _ in 0..<5 where !isInTopRow() {
            remote.press(sidebarIsExpanded(in: app) ? .right : .up)
        }
        func move(_ direction: XCUIRemote.Button, to button: XCUIElement, line: UInt = #line) {
            remote.press(direction)
            let reached = XCTNSPredicateExpectation(predicate: NSPredicate(format: "hasFocus == true"), object: button)
            XCTAssertEqual(XCTWaiter.wait(for: [reached], timeout: 2), .completed,
                           "Expected \(button.identifier), focus is \(focused.identifier):\(focused.label)", line: line)
        }
        if search.hasFocus { move(.left, to: history) }
        if history.hasFocus { move(.left, to: size) }
        if size.hasFocus { move(.left, to: source) }
        XCTAssertTrue(source.hasFocus, "Did not reach the source selector. Focus: \(focused.label)")
        move(.right, to: size)
        move(.right, to: history)
        move(.left, to: size)
        move(.right, to: history)
        move(.right, to: search)
        move(.left, to: history)
        move(.left, to: size)

        let sizes = ["Small", "Medium", "Large"]
        let initial = try XCTUnwrap(sizes.firstIndex(of: try XCTUnwrap(size.value as? String)))
        for step in 1...sizes.count {
            remote.press(.select)
            XCTAssertEqual(size.value as? String, sizes[(initial + step) % sizes.count])
            XCTAssertTrue(size.hasFocus)
        }

        remote.press(.right)
        XCTAssertTrue(history.hasFocus)
        remote.press(.right)
        XCTAssertTrue(search.hasFocus)
        remote.press(.select)
        XCTAssertTrue(app.buttons["search.field"].waitForExistence(timeout: 10))
        remote.press(.menu)
        XCTAssertTrue(source.waitForExistence(timeout: 10))

        if #available(tvOS 26, *) {
            for _ in 0..<5 where !sidebarIsExpanded(in: app) { remote.press(.left) }
            XCTAssertTrue(sidebarIsExpanded(in: app), "Left did not open the sidebar")
            let sidebar = app.collectionViews.matching(NSPredicate(format: "label == %@", "Sidebar")).firstMatch
            XCTAssertTrue(sidebar.descendants(matching: .any).matching(NSPredicate(format: "label == %@", "Watch Now")).firstMatch.exists)
            XCTAssertFalse(sidebar.descendants(matching: .any).matching(NSPredicate(format: "label == %@", "Global Search")).firstMatch.exists)
        }
    }

    @MainActor func testWatchNowHistoryOpensFilmFavorites() {
        let app = XCUIApplication()
        let feed = "http://127.0.0.1:8776/watch-now-cache/feed"
        app.launchArguments = ["-qaSection", "home", "-qaIsolatedData", "1", "-incognitoMode", "0",
                               "-qaSubscription", "http://127.0.0.1:8776/config.json", "-recommendationSource", "qa-standard",
                               "-qaReleaseFeed", feed, "-qaNoCloudSources", "1",
                               "-qaResetHistory", "1", "-qaSeedHistory", "qa-standard:1",
                               "-qaResetFavorites", "1", "-qaSeedFavorites", "qa-standard:2", "-qaSeedMixedFavorites", "1",
                               "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
        let remote = XCUIRemote.shared
        let history = app.buttons["watchnow.history"]
        let source = app.buttons["recommendations.source"]
        XCTAssertTrue(source.waitForExistence(timeout: 30))
        for _ in 0..<6 where !history.hasFocus {
            remote.press(source.hasFocus || sidebarIsExpanded(in: app) ? .right : .up)
        }
        XCTAssertTrue(history.hasFocus)
        remote.press(.select)
        let favorites = app.buttons["history.favorites"]
        XCTAssertTrue(favorites.waitForExistence(timeout: 10))
        XCTAssertEqual(favorites.label, "Film Favorites")
        let card = app.buttons["history.resume.1"]
        XCTAssertTrue(card.waitForExistence(timeout: 10))
        for _ in 0..<6 where !favorites.hasFocus {
            remote.press(card.hasFocus ? .up : .right)
        }
        XCTAssertTrue(favorites.hasFocus)
        remote.press(.select)
        XCTAssertTrue(app.staticTexts["Film Favorites"].waitForExistence(timeout: 10))
        XCTAssertTrue(shown("标准视频 / Movies", in: app).exists)
        XCTAssertFalse(app.buttons["favorites.filter.live"].exists)
        XCTAssertFalse(app.buttons["favorites.filter.music"].exists)
        remote.press(.menu)
        XCTAssertTrue(favorites.waitForExistence(timeout: 10))
    }

    func testBackClosesTheWatchNowSidebar() throws {
        try backClosesSidebar(section: "home", contentButton: "recommendations.source")
    }

    func testBackClosesTheSourcesSidebar() throws {
        try backClosesSidebar(section: "sites", contentButton: "sources.browseAll")
    }

    private func backClosesSidebar(section: String, contentButton: String) throws {
        let app = XCUIApplication()
        app.launchArguments = ["-qaSection", section, "-qaIsolatedData", "1", "-qaResetHistory", "1", "-qaSeedHistory", "qa-standard:1",
                               "-qaSubscription", "http://127.0.0.1:8776/config.json",
                               "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
        let remote = XCUIRemote.shared
        if app.buttons["OK"].waitForExistence(timeout: 5) { remote.press(.select) }
        let content = app.buttons[contentButton]
        XCTAssertTrue(content.waitForExistence(timeout: 45))
        if !sidebarIsExpanded(in: app) { remote.press(.menu); sleep(1) }
        XCTAssertTrue(sidebarIsExpanded(in: app))

        remote.press(.menu)
        sleep(1)
        XCTAssertEqual(app.state, .runningForeground)
        XCTAssertFalse(sidebarIsExpanded(in: app), "Back should close the sidebar")
        XCTAssertTrue(content.exists, "Back should leave the current section visible")
    }

    /// 选集 in the player: the info panel (down from the transport bar) has an Episodes tab with the lines and the line's
    /// episodes, the one playing focused; choosing another episode plays it in the same player.
    func testPlayerEpisodesTabPlaysAnotherEpisode() throws {
        let app = XCUIApplication()
        let feed = "http://127.0.0.1:8776/watch-now-cache/feed"
        app.launchArguments = ["-qaSection", "sites", "-qaPage", "play-source:qa-standard", "-qaIsolatedData", "1",
                               "-qaSubscription", "http://127.0.0.1:8776/config.json", "-autoPlayNextEpisode", "NO",
                               "-qaReleaseFeed", feed,
                               "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
        let remote = XCUIRemote.shared
        let focused = app.descendants(matching: .any).matching(NSPredicate(format: "hasFocus == true")).firstMatch
        func focus() -> String { focused.exists ? "\(focused.elementType.rawValue):\(focused.identifier):\(focused.label)" : "none" }
        func snap(_ name: String) { let shot = XCTAttachment(screenshot: app.screenshot()); shot.name = name; shot.lifetime = .keepAlways; add(shot) }
        let waiting = app.descendants(matching: .any)["player.waiting"]
        // The fixture clip starts at once: the wait may be over before it is looked for.
        _ = waiting.waitForExistence(timeout: 15)
        for _ in 0..<30 where waiting.exists { sleep(1) }
        XCTAssertFalse(waiting.exists, "The picture did not start")
        sleep(2)
        remote.press(.select); sleep(2)
        snap("transport bar")
        let panel = app.descendants(matching: .any)["player.episodes.panel"]
        var trail: [String] = []
        for _ in 0..<4 where !panel.exists {
            remote.press(.down); sleep(2); trail.append(focus()); snap("down \(trail.count)")
            if !panel.exists, focused.label == "Episodes" { remote.press(.select); sleep(2); snap("selected Episodes") }
        }
        XCTAssertTrue(panel.exists, "No Episodes tab: \(trail)")
        XCTAssertFalse(app.descendants(matching: .any)["Find Danmaku"].exists, "Find Danmaku should be removed from the player panel")
        sleep(1)
        let first = focus()
        snap("episodes tab")
        XCTAssertTrue(first.contains("1"), "Focus did not start on the episode playing: \(first)")
        remote.press(.right); sleep(1)
        let second = focus()
        XCTAssertTrue(second.contains("2"), "Right did not reach episode 2: \(second)")
        // Up reaches the lines; the other line's episodes show once it is chosen.
        remote.press(.up); sleep(1)
        remote.press(.right); sleep(1)
        let line = focus()
        remote.press(.select); sleep(2)
        snap("other line")
        XCTAssertTrue(line.contains("线路二"), "Up and Right did not reach the second line: \(line)")
        remote.press(.down); sleep(1)
        let alternate = focus()
        XCTAssertTrue(alternate.contains("备用"), "Down did not reach the other line's episode: \(alternate)")
        // Choosing it plays it: the player stays and the panel closes.
        remote.press(.select); sleep(6)
        snap("after choosing")
        XCTAssertEqual(app.state, .runningForeground)
        XCTAssertFalse(panel.exists, "The Episodes tab stayed open after choosing an episode")
    }

    /// Close the sidebar over a title page, then Back from the page itself to Discover.
    func testBackClosesTheSidebarOverATitlePage() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-qaSection", "discover", "-qaIsolatedData", "1", "-qaDiscoverOpen", "movie:1400940",
                               "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
        let remote = XCUIRemote.shared
        if app.buttons["OK"].waitForExistence(timeout: 5) { remote.press(.select) }
        let find = app.buttons["discover.findSources"]
        XCTAssertTrue(find.waitForExistence(timeout: 60), "The title page did not open")
        if sidebarIsExpanded(in: app) { remote.press(.right); sleep(1) }
        XCTAssertFalse(sidebarIsExpanded(in: app), "Move into the title page before opening the sidebar")

        for _ in 0..<2 {
            for _ in 0..<4 where !sidebarIsExpanded(in: app) { remote.press(.left); sleep(1) }
            XCTAssertTrue(sidebarIsExpanded(in: app))

            remote.press(.menu)
            sleep(1)
            XCTAssertEqual(app.state, .runningForeground)
            XCTAssertFalse(sidebarIsExpanded(in: app), "Back should close the sidebar each time it is opened")
            XCTAssertTrue(find.exists, "Closing the sidebar should keep the title page open")
        }

        remote.press(.menu)
        XCTAssertTrue(find.waitForNonExistence(timeout: 10), "Back from the title page should return to Discover")
        XCTAssertTrue(app.buttons["discover.home.search"].exists)
    }

    private func sidebarIsExpanded(in app: XCUIApplication) -> Bool {
        let sidebar = app.collectionViews.matching(NSPredicate(format: "label == %@", "Sidebar")).firstMatch
        return sidebar.exists && !sidebar.frame.isEmpty
    }

    /// Poster titles are part of their card's label, so look for the text anywhere in a label.
    private func shown(_ text: String, in app: XCUIApplication) -> XCUIElement {
        app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", text)).firstMatch
    }
}
#endif
