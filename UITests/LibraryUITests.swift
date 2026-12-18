import AVKit
import XCTest

final class LibraryUITests: XCTestCase {
    #if os(iOS)
    @MainActor func testMyPlaylistsHidesSignedOutPlatformsAndKeepsCacheShortcut() {
        continueAfterFailure = false
        let app = launch("music", page: nil, extra: ["-qaVersion", "999.0", "-updates.announcedVersion", "999.0"])
        let playlists = app.buttons["music.playlists"]
        XCTAssertTrue(playlists.waitForExistence(timeout: 30))
        XCTAssertFalse(app.buttons["music.platform.all"].exists)
        XCTAssertFalse(app.buttons["music.platform.kugou"].exists)
        playlists.tap()

        let header = app.navigationBars["我的歌单"]
        let cache = header.buttons["music.downloads"]
        XCTAssertTrue(cache.waitForExistence(timeout: 10))
        XCTAssertTrue(app.buttons["music.playlists.platform.default"].exists)
        for platform in ["kugou", "qq", "netease", "qishui", "bodian"] {
            XCTAssertFalse(app.buttons["music.playlists.platform.\(platform)"].exists)
        }
        XCTAssertTrue(app.buttons["新建歌单"].exists)
        cache.tap()
        XCTAssertTrue(app.navigationBars["已缓存的歌曲"].waitForExistence(timeout: 10))
    }

    @MainActor func testHardwareKeyboardPlaybackControls() {
        continueAfterFailure = false
        let app = launch(extra: ["-qaResetHistory", "1", "-qaResetPlayerSettings", "1", "-qaStartAt", "90", "-qaPlayerControls", "0"])
        let position = app.staticTexts["player.qa.position"]
        let paused = app.staticTexts["player.qa.paused"]
        let muted = app.staticTexts["player.qa.muted"]
        wait(position, "value.doubleValue >= %@.doubleValue", "90")
        app.typeKey(.space, modifierFlags: [])
        wait(paused, "value == %@", "true")
        app.buttons["player.lock"].tap()
        app.typeKey(.space, modifierFlags: [])
        XCTAssertEqual(paused.value as? String, "true")
        app.buttons["player.lock"].tap()
        let start = Double(position.value as? String ?? "") ?? 0
        app.typeKey(.rightArrow, modifierFlags: [])
        wait(position, "value.doubleValue >= %@.doubleValue", String(start + 9))
        app.typeKey(.leftArrow, modifierFlags: [.shift])
        wait(position, "value.doubleValue <= %@.doubleValue", String(start - 49))
        app.typeKey("m", modifierFlags: [])
        wait(muted, "value == %@", "true")
        app.typeKey("m", modifierFlags: [])
        wait(muted, "value == %@", "false")
        app.typeKey(.space, modifierFlags: [])
        wait(paused, "value == %@", "false")
    }

    @MainActor func testHardwareKeyboardLeavesSheetTextEntryAlone() {
        continueAfterFailure = false
        let app = launch(extra: ["-qaResetHistory", "1", "-qaResetPlayerSettings", "1", "-qaStartAt", "90"])
        let paused = app.staticTexts["player.qa.paused"]
        let muted = app.staticTexts["player.qa.muted"]
        wait(app.staticTexts["player.qa.position"], "value.doubleValue >= %@.doubleValue", "90")
        app.typeKey(.space, modifierFlags: [])
        wait(paused, "value == %@", "true")
        openSkipSettings(app)
        let intro = app.textFields["player.skip.intro"]
        XCTAssertTrue(intro.waitForExistence(timeout: 10))
        intro.tap()
        intro.typeText("01:30 m")
        app.typeKey(.leftArrow, modifierFlags: [])
        XCTAssertEqual(intro.value as? String, "01:30 m")
        app.buttons["取消"].tap()
        wait(paused, "value == %@", "true")
        wait(muted, "value == %@", "false")
        app.typeKey(.space, modifierFlags: [])
        wait(paused, "value == %@", "false")
    }

    @MainActor func testWatchPageShowsPreparingWhileAutoplayGetsTheLink() throws {
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .phone)
        continueAfterFailure = false
        let app = launch("sites", page: "open-detail:qa-standard:qa-autoplay", extra: [
            "-watchPage.autoPlay", "1", "-qaResetHistory", "1", "-qaNoCloudSources", "1"
        ])
        let open = app.buttons["qa.open-detail"]
        XCTAssertTrue(open.waitForExistence(timeout: 20))
        open.tap()

        let preparing = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "正在准备播放")).firstMatch
        let position = app.staticTexts["player.qa.position"]
        XCTAssertTrue(preparing.waitForExistence(timeout: 2))
        XCTAssertFalse(position.exists)
        wait(position, "value.doubleValue >= %@.doubleValue", "1")
        XCTAssertFalse(preparing.exists)
    }

    @MainActor func testWatchPageSwipeCancelsThenReturnsAndReopens() throws {
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .phone)
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .portrait
        let app = launch("sites", page: "open-detail:qa-standard:qa-share-roots", extra: [
            "-watchPage.autoPlay", "0", "-qaNoCloudSources", "1"
        ])
        let open = app.buttons["qa.open-detail"]
        let detail = app.buttons["detail.searchOtherSources"]
        XCTAssertTrue(open.waitForExistence(timeout: 20))
        open.tap()
        XCTAssertTrue(detail.waitForExistence(timeout: 10))
        let edge = app.coordinate(withNormalizedOffset: CGVector(dx: 0.002, dy: 0.55))
        edge.press(forDuration: 0.1, thenDragTo: edge.withOffset(CGVector(dx: 44, dy: 0)),
                   withVelocity: .slow, thenHoldForDuration: 0.4)
        XCTAssertTrue(detail.isHittable)
        edge.press(forDuration: 0.1, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.85, dy: 0.55)))
        XCTAssertTrue(open.waitForExistence(timeout: 5))
        XCTAssertTrue(detail.waitForNonExistence(timeout: 5))
        open.tap()
        XCTAssertTrue(detail.waitForExistence(timeout: 10))
        XCTAssertTrue(detail.isHittable)
    }

    @MainActor func testWatchPageCopiesDriveRootsAfterChangeSource() throws {
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .phone)
        continueAfterFailure = false
        let app = launch("sites", page: "open-detail:qa-standard:qa-share-roots", extra: [
            "-watchPage.autoPlay", "0", "-qaResetHistory", "1", "-qaNoCloudSources", "1"
        ])
        let open = app.buttons["qa.open-detail"]
        XCTAssertTrue(open.waitForExistence(timeout: 20))
        open.tap()

        let copy = app.buttons["detail.cloudLinks"]
        XCTAssertTrue(copy.waitForExistence(timeout: 10))
        XCTAssertEqual(copy.label, "复制链接")
        XCTAssertGreaterThan(copy.frame.minX, app.buttons["detail.searchOtherSources"].frame.maxX)
        for provider in ["夸克", "百度网盘"] {
            copy.tap()
            let item = app.buttons[provider].firstMatch
            XCTAssertTrue(item.waitForExistence(timeout: 5))
            // Reading the string from the test runner would trigger iOS's cross-app paste prompt.
            let before = UIPasteboard.general.changeCount
            item.tap()
            XCTAssertNotEqual(UIPasteboard.general.changeCount, before)
        }
    }

    @MainActor func testWatchPageKeepsLinkButtonWhenSourceHasNoShare() throws {
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .phone)
        continueAfterFailure = false
        let app = launch("sites", page: "open-detail:qa-standard:qa-line-fallback", extra: [
            "-watchPage.autoPlay", "0", "-qaResetHistory", "1", "-qaNoCloudSources", "1"
        ])
        let open = app.buttons["qa.open-detail"]
        XCTAssertTrue(open.waitForExistence(timeout: 20))
        open.tap()
        XCTAssertTrue(app.buttons["Primary Line"].waitForExistence(timeout: 10))
        let copy = app.buttons["detail.cloudLinks"]
        XCTAssertTrue(copy.isHittable)
        XCTAssertGreaterThan(copy.frame.minX, app.buttons["detail.searchOtherSources"].frame.maxX)
        copy.tap()
        XCTAssertTrue(app.alerts["网盘链接"].waitForExistence(timeout: 5))
    }

    @MainActor func testWatchPageFollowsAutomaticLineSwitch() throws {
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .phone)
        continueAfterFailure = false
        let app = launch("sites", page: "open-detail:qa-standard:qa-line-fallback", extra: [
            "-watchPage.autoPlay", "0", "-watchPage.startsFullScreen", "0", "-qaResetHistory", "1", "-qaNoCloudSources", "1"
        ])
        let open = app.buttons["qa.open-detail"]
        XCTAssertTrue(open.waitForExistence(timeout: 20))
        open.tap()

        let primary = app.buttons["Primary Line"]
        let backup = app.buttons["Backup Line"]
        XCTAssertTrue(primary.waitForExistence(timeout: 10))
        XCTAssertTrue(primary.isSelected)
        app.buttons["watch.play"].tap()

        wait(app.staticTexts["player.qa.position"], "value.doubleValue >= %@.doubleValue", "1")
        XCTAssertTrue(backup.isSelected)
        XCTAssertFalse(primary.isSelected)
        XCTAssertTrue(app.buttons["Backup Two"].exists)
        XCTAssertFalse(app.buttons["Primary Two"].exists)
    }

    @MainActor func testPortraitSeriesStartsFullScreenWithoutShortDramaTags() throws {
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .phone)
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .portrait
        let app = launch("sites", page: "open-detail:qa-standard:qa-portrait-series", extra: [
            "-watchPage.autoPlay", "0", "-watchPage.startsFullScreen", "0",
            "-qaResetHistory", "1", "-qaNoCloudSources", "1"
        ])
        let open = app.buttons["qa.open-detail"]
        XCTAssertTrue(open.waitForExistence(timeout: 20))
        open.tap()
        let play = app.buttons["watch.play"]
        XCTAssertTrue(play.waitForExistence(timeout: 15))
        play.tap()
        let full = app.buttons["player.fullScreen"]
        wait(full, "label == %@", "退出全屏")
        wait(app.staticTexts["player.qa.position"], "value.doubleValue >= %@.doubleValue", "1")
        XCTAssertGreaterThan(app.frame.height, app.frame.width)
        XCTAssertGreaterThan(full.frame.midY, app.frame.height * 0.75)
        let second = app.buttons["第二集"]
        XCTAssertFalse(second.exists)
        full.tap()
        wait(full, "label == %@", "全屏")
        XCTAssertTrue(second.waitForExistence(timeout: 5))
        second.tap()
        XCTAssertTrue(second.wait(for: \.isSelected, toEqual: true, timeout: 10))
        wait(app.staticTexts["player.qa.position"], "value.doubleValue >= %@.doubleValue", "1")
        XCTAssertEqual(full.label, "全屏")
    }

    @MainActor func testWatchPageKeepsResolutionBesideSourceDuringPortraitPlayback() throws {
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .phone)
        continueAfterFailure = false
        let app = launch("sites", page: "open-detail:qa-standard:qa-watch-portrait", extra: [
            "-qaTMDB", "http://127.0.0.1:8776/v1/", "-showsMediaBadges", "1",
            "-player.doubleTap", "fullScreen", "-player.skipSeconds", "10",
            "-watchPage.autoPlay", "0", "-watchPage.startsFullScreen", "0",
            "-qaResetHistory", "1", "-qaNoCloudSources", "1"
        ])
        let open = app.buttons["qa.open-detail"]
        XCTAssertTrue(open.waitForExistence(timeout: 20))
        open.tap()

        let badge = app.staticTexts["detail.resolution"]
        let source = app.staticTexts["标准视频 / Movies"]
        let douban = app.buttons["detail.douban"]
        XCTAssertTrue(badge.waitForExistence(timeout: 10))
        XCTAssertTrue(douban.waitForExistence(timeout: 20))
        XCTAssertEqual(badge.label, "1080P")
        XCTAssertEqual(badge.frame.midY, source.frame.midY, accuracy: 3)
        XCTAssertEqual(badge.frame.minX - source.frame.maxX, 4, accuracy: 1)
        XCTAssertLessThan(badge.frame.midY, douban.frame.minY)

        let before = badge.frame.midY
        app.buttons["watch.play"].tap()
        wait(app.staticTexts["player.qa.position"], "value.doubleValue >= %@.doubleValue", "1")
        XCTAssertEqual(badge.frame.midY, before, accuracy: 1)

        let back = app.buttons["后退 10 秒"]
        let forward = app.buttons["前进 10 秒"]
        XCTAssertTrue(app.buttons["player.playPause"].isHittable)
        XCTAssertFalse(back.exists)
        XCTAssertFalse(forward.exists)
        app.buttons["player.fullScreen"].tap()
        XCTAssertTrue(back.waitForExistence(timeout: 5))
        XCTAssertTrue(forward.exists)
    }

    /// Douban comments open below the picture on the phone watch page, and the video keeps playing underneath.
    @MainActor func testWatchPageDoubanCommentsStayInlineWhilePlaying() throws {
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .phone)
        continueAfterFailure = false
        let app = launch("sites", page: "open-detail:qa-standard:qa-douban", extra: [
            "-qaTMDB", "http://127.0.0.1:8776/v1/",
            "-watchPage.autoPlay", "1", "-watchPage.startsFullScreen", "0",
            "-qaResetHistory", "1", "-qaNoCloudSources", "1"
        ])
        let open = app.buttons["qa.open-detail"]
        XCTAssertTrue(open.waitForExistence(timeout: 20))
        open.tap()

        let position = app.staticTexts["player.qa.position"]
        wait(position, "value.doubleValue >= %@.doubleValue", "1")
        let douban = app.buttons["detail.douban"]
        XCTAssertTrue(douban.waitForExistence(timeout: 20))
        XCTAssertEqual(douban.label, "豆瓣 8.6")
        douban.tap()

        let comments = app.buttons["detail.douban.comments"].firstMatch
        XCTAssertTrue(comments.waitForExistence(timeout: 10))
        comments.tap()
        XCTAssertTrue(app.staticTexts["这是一条用于检查观看页内嵌评论的测试短评"].waitForExistence(timeout: 10))

        let back = app.buttons["watch.douban.back"]
        XCTAssertTrue(back.exists)
        let before = Double(position.value as? String ?? "") ?? 0
        wait(position, "value.doubleValue >= %@.doubleValue", String(before + 1))
        XCTAssertEqual(app.staticTexts["player.qa.paused"].value as? String, "false")

        back.tap()
        XCTAssertTrue(app.buttons["detail.favorite"].waitForExistence(timeout: 5))
        XCTAssertFalse(back.exists)
        let after = Double(position.value as? String ?? "") ?? 0
        XCTAssertGreaterThan(after, before)
    }
    #endif

    @MainActor private func launch(_ section: String = "history", page: String? = "play-source:qa-standard",
                                   subscription: String = "config.json", extra: [String] = []) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-qaSection", section, "-qaSubscription", "http://127.0.0.1:8776/\(subscription)", "-qaIsolatedData", "1",
            "-qaPlaybackProbe", "1", "-qaPlayerControls", "1", "-autoPlayNextEpisode", "0", "-danmakuOfficialLookup", "0",
            "-danmakuServer", "http://127.0.0.1:8776", "-danmakuDmkuServer", "http://127.0.0.1:8776/failure/",
            "-danmakuEnabled", "1", "-danmakuAutoMatch", "1", "-AppleLanguages", "(zh-Hans)"]
        if let page { app.launchArguments += ["-qaPage", page] }
        app.launchArguments += extra; app.launch(); return app
    }
    @MainActor private func wait(_ element: XCUIElement, _ format: String, _ value: String, timeout: Double = 30) {
        XCTAssertTrue(element.waitForExistence(timeout: timeout))
        expectation(for: NSPredicate(format: format, value), evaluatedWith: element)
        waitForExpectations(timeout: timeout)
    }
    @MainActor private func openSkipSettings(_ app: XCUIApplication) {
        app.buttons["player.skipButton"].tap()
        app.buttons["player.skip.more"].tap()
    }
    @MainActor private func options(_ app: XCUIApplication) {
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.2, dy: 0.3)).tap()
        app.buttons["player.options"].tap()
    }
    @MainActor private func close(_ app: XCUIApplication) {
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.2, dy: 0.3)).tap()
        app.buttons["player.close"].tap()
        expectation(for: NSPredicate(format: "exists == false"), evaluatedWith: app.buttons["player.close"])
        waitForExpectations(timeout: 10)
    }
    @MainActor func testDanmakuMenuOpensSearchWithoutACommentTrack() {
        continueAfterFailure = false
        let app = launch(extra: ["-qaResetCache", "1", "-qaEpisodeName", "第 3 集", "-player.button.danmaku", "1"])
        wait(app.staticTexts["player.qa.danmaku"], "label == %@", "unmatched")
        let menu = app.buttons["player.danmakuMenu"]
        XCTAssertTrue(menu.waitForExistence(timeout: 5))
        menu.tap()
        let find = app.buttons["player.danmakuSearch"]
        XCTAssertTrue(find.waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["player.danmakuSettings"].exists)
        XCTAssertFalse(app.buttons["player.danmakuList"].exists)
        XCTAssertFalse(app.buttons["danmaku.fontSize"].exists)
        find.tap()
        XCTAssertTrue(app.textFields["danmaku.keyword"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["danmaku.search"].isHittable)
        XCTAssertFalse(app.switches["danmaku.automatic"].exists)
    }

    @MainActor func testAutomaticDanmakuAndSilentAbsenceOrFailure() {
        continueAfterFailure = false
        var app = launch(extra: ["-qaResetCache", "1"])
        wait(app.staticTexts["player.qa.danmaku"], "label == %@", "loaded")
        XCTAssertEqual(app.staticTexts["player.qa.danmaku"].value as? String, "3")
        XCTAssertEqual(app.alerts.count, 0); app.terminate()
        app = launch(extra: ["-qaResetCache", "1", "-qaEpisodeName", "第 3 集"])
        wait(app.staticTexts["player.qa.danmaku"], "label == %@", "unmatched")
        XCTAssertEqual(app.staticTexts["player.qa.danmaku"].value as? String, "0")
        XCTAssertEqual(app.alerts.count, 0); app.terminate()
        app = launch(extra: ["-qaResetCache", "1", "-danmakuServer", "http://127.0.0.1:8776/failure"])
        wait(app.staticTexts["player.qa.danmaku"], "label == %@", "unavailable")
        XCTAssertEqual(app.staticTexts["player.qa.danmaku"].value as? String, "0")
        wait(app.staticTexts["player.qa.position"], "value != %@", "0.0")
        XCTAssertEqual(app.alerts.count, 0)
    }
    @MainActor func testPlayerButtonsMoveBetweenToolbarAndSettings() {
        continueAfterFailure = false
        for enabled in [true, false] {
            let value = enabled ? "1" : "0"
            // Exercise the default toolbar placement, then an explicit opt-out.
            let skipPreference = enabled ? [] : ["-player.button.skipTimes", "0"]
            let app = launch(extra: skipPreference + [
                "-player.button.pictureSize", value, "-player.button.pictureAspect", value, "-player.button.saveFrame", value
            ])
            wait(app.staticTexts["player.qa.position"], "value.doubleValue >= %@.doubleValue", "1")
            app.buttons["player.playPause"].tap()
            wait(app.staticTexts["player.qa.paused"], "value == %@", "true")
            for id in ["skipButton", "videoFillButton", "pictureAspectButton", "saveFrameButton"] {
                XCTAssertEqual(app.buttons["player." + id].exists, enabled, id)
            }
            app.buttons["player.options"].tap()
            XCTAssertTrue(app.buttons["sleepTimer.menu"].waitForExistence(timeout: 5))
            for id in ["skip", "videoFill", "pictureAspect", "saveFrame"] {
                XCTAssertEqual(app.buttons["player." + id].exists, !enabled, id)
            }
            if enabled {
                app.coordinate(withNormalizedOffset: CGVector(dx: 0.05, dy: 0.9)).tap()
                app.buttons["player.skipButton"].tap()
            } else {
                app.buttons["player.skip"].tap()
            }
            XCTAssertTrue(app.buttons["player.skip.markIntro"].waitForExistence(timeout: 5))
            XCTAssertTrue(app.buttons["player.skip.markOutro"].exists)
            XCTAssertTrue(app.buttons["player.skip.more"].exists)
            app.terminate()
        }
    }

    @MainActor func testSeriesSkipHistoryDeletionAndCacheClearing() throws {
        continueAfterFailure = false
        var app = launch(extra: ["-qaResetHistory", "1", "-qaResetPlayerSettings", "1", "-qaResetCache", "1", "-qaStartAt", "30"])
        wait(app.staticTexts["player.qa.danmaku"], "label == %@", "loaded")
        wait(app.staticTexts["player.qa.position"], "value != %@", "0.0")
        openSkipSettings(app)
        XCTAssertTrue(app.buttons["player.skip.markIntro"].waitForExistence(timeout: 10))
        app.buttons["player.skip.markIntro"].tap(); app.buttons["player.skip.save"].tap()
        close(app)
        XCTAssertTrue(app.buttons["history.resume.1"].waitForExistence(timeout: 15)); app.terminate()
        app = launch(extra: ["-qaEpisodeName", "第 2 集"])
        wait(app.staticTexts["player.qa.danmaku"], "label == %@", "loaded")
        openSkipSettings(app)
        let intro = app.textFields["player.skip.intro"]
        XCTAssertTrue(intro.waitForExistence(timeout: 10))
        XCTAssertFalse(try XCTUnwrap(intro.value as? String).isEmpty)
        app.buttons["取消"].tap(); close(app); app.terminate()
        app = launch(extra: ["-qaVideoID", "2"])
        wait(app.staticTexts["player.qa.position"], "value != %@", "0.0")
        openSkipSettings(app)
        XCTAssertTrue(intro.waitForExistence(timeout: 10))
        XCTAssertEqual(intro.value as? String, intro.placeholderValue)
        app.buttons["取消"].tap(); close(app)
        XCTAssertTrue(app.buttons["history.resume.2"].waitForExistence(timeout: 15))
        app.buttons["history.manage"].tap(); app.buttons["history.select.1"].tap()
        app.buttons["history.deleteSelected"].tap()
        // A confirmation dialog: an action sheet on iPhone, a popover on iPad, so not under `alerts`.
        let confirm = app.buttons["history.confirmDelete"].firstMatch
        XCTAssertTrue(confirm.waitForExistence(timeout: 10))
        confirm.tap()
        expectation(for: NSPredicate(format: "exists == false"), evaluatedWith: app.buttons["history.resume.1"])
        waitForExpectations(timeout: 10)
        // Deleting keeps the page in manage mode, where the remaining title is a selection button.
        XCTAssertTrue(app.buttons["history.select.2"].exists || app.buttons["history.resume.2"].exists); app.terminate()
        app = launch("settings", page: "cache")
        XCTAssertTrue(app.buttons["cache.clear"].waitForExistence(timeout: 20))
        app.buttons["cache.clear"].tap(); app.buttons["cache.confirmClear"].firstMatch.tap()
        XCTAssertTrue(app.staticTexts["单集弹幕：0"].waitForExistence(timeout: 10))
    }
    #if os(iOS)
    @MainActor func testHiddenSourcesStayInTheirGroupInTwoColumns() {
        continueAfterFailure = false
        let app = launch("sites", page: nil, extra: ["-qaSourcesFilter", "subscriptions", "-qaNoCloudSources", "1",
                                                    "-qaSourceGroup", "测试分组=qa-standard,qa-slow,qa-empty"])
        let edit = app.buttons["sources.hiddenSources"]
        XCTAssertTrue(edit.waitForExistence(timeout: 30))
        edit.tap()

        let left = app.buttons["sources.hidden.row.qa-standard"]
        let right = app.buttons["sources.hidden.row.qa-slow"]
        let last = app.buttons["sources.hidden.row.qa-empty"]
        XCTAssertTrue(left.waitForExistence(timeout: 10))
        XCTAssertEqual(left.frame.midY, right.frame.midY, accuracy: 2)
        XCTAssertLessThan(left.frame.maxX, right.frame.minX)
        XCTAssertEqual(left.frame.width, right.frame.width, accuracy: 2)
        XCTAssertGreaterThan(last.frame.midY, left.frame.midY)
        // A List row with just one button can have a full-width accessibility frame.
        // Tap the empty half to check the actual hit target.
        let lastShown = last.isSelected
        right.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
            .withOffset(CGVector(dx: 0, dy: last.frame.midY - right.frame.midY)).tap()
        XCTAssertEqual(last.isSelected, lastShown)
        XCTAssertTrue(left.label.contains("标准视频 / Movies"))
        if !left.isSelected { left.tap() }
        let neighborShown = right.isSelected
        left.tap()
        XCTAssertFalse(left.isSelected)
        XCTAssertEqual(right.isSelected, neighborShown)
        XCTAssertFalse(app.buttons["sources.hidden.onlyRow.qa-standard"].exists)
        XCTAssertEqual(left.frame.midY, right.frame.midY, accuracy: 2)
        left.tap()
        XCTAssertTrue(left.isSelected)
    }

    @MainActor func testSourceGroupChecksFromBrowseAndRecommendations() {
        continueAfterFailure = false
        let address = "http://127.0.0.1:8776/config.json"
        for recommendations in [false, true] {
            let app = recommendations
                ? launch("home", page: nil, extra: ["-recommendationSource", "qa-standard", "-homeShows.recommendations", "1"])
                : launch("sites", page: nil, extra: ["-qaBrowseSources", "1"])
            if recommendations {
                let picker = app.buttons["recommendations.source"]
                XCTAssertTrue(picker.waitForExistence(timeout: 20))
                picker.tap()
            }
            let tab = app.buttons[(recommendations ? "recommendations.group." : "sources.group.") + address]
            XCTAssertTrue(tab.waitForExistence(timeout: 20))
            XCTAssertTrue(app.buttons["sources.edit"].exists)
            let check = app.buttons["sources.checkAll"]
            XCTAssertFalse(check.exists)
            tab.press(forDuration: 0.8)
            XCTAssertTrue(check.waitForExistence(timeout: 5))
            XCTAssertEqual(check.label, "全部测速")
            check.tap()
            XCTAssertTrue(check.waitForNonExistence(timeout: 5))
            tab.press(forDuration: 0.8)
            XCTAssertTrue(app.buttons["sources.checkResults"].waitForExistence(timeout: 5))
            app.terminate()
        }
    }
    #endif

    @MainActor func testWatchNowOpensPinnedSourcesFromSourcePicker() {
        continueAfterFailure = false
        var app = launch("sites", page: "site:qa-standard")
        let pin = app.buttons["source.pin.qa-standard"]
        XCTAssertTrue(pin.waitForExistence(timeout: 20))
        if pin.label == "取消置顶" { pin.tap() }
        pin.tap(); app.terminate()
        app = launch("home", page: nil, extra: ["-recommendationSource", "qa-slow", "-homeShows.recommendations", "1"])
        let picker = app.buttons["recommendations.source"]
        XCTAssertTrue(picker.waitForExistence(timeout: 20))
        XCTAssertFalse(app.buttons["recommendations.pinned"].exists)
        picker.tap()
        let group = app.buttons["recommendations.group.pinned"]
        XCTAssertTrue(group.waitForExistence(timeout: 20))
        group.tap()
        let source = app.buttons["recommendations.pick.qa-standard"]
        XCTAssertTrue(source.waitForExistence(timeout: 20))
        source.tap()
        XCTAssertTrue(app.buttons["recommendations.source"].waitForExistence(timeout: 20))
    }

    #if os(iOS)
    @MainActor func testLiveSearchOpensFromToolbar() {
        continueAfterFailure = false
        let app = launch("live", page: nil)
        let search = app.buttons["live.search"]
        let field = app.textFields["live.search.field"]
        XCTAssertTrue(search.waitForExistence(timeout: 20))
        XCTAssertTrue(app.buttons["live.edit"].exists)
        XCTAssertFalse(field.exists)
        search.tap()
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        field.tap()
        field.typeText("01")
        let channel = app.descendants(matching: .any).matching(NSPredicate(format: "label BEGINSWITH %@", "测试频道 01")).firstMatch
        XCTAssertTrue(channel.waitForExistence(timeout: 15))
    }

    @MainActor func testLongChannelListFavoritesAndScrolling() throws {
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .phone)
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .portrait
        let app = launch("live", page: "channels:0", subscription: "long-live.json")
        let all = app.buttons["live.channels.all"]
        let favorites = app.buttons["live.channels.favorites"]
        let add = app.buttons["收藏 测试频道 01"]
        let remove = app.buttons["取消收藏 测试频道 01"]
        XCTAssertTrue(all.waitForExistence(timeout: 20))
        if !remove.exists { add.tap() }
        XCTAssertTrue(favorites.waitForExistence(timeout: 5))
        favorites.tap()
        XCTAssertTrue(remove.waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["收藏 测试频道 02"].exists)
        remove.tap()
        XCTAssertTrue(add.waitForExistence(timeout: 5))
        app.swipeUp(velocity: .fast)
        XCTAssertFalse(add.isHittable)
        app.swipeDown(velocity: .fast)
        XCTAssertTrue(all.waitForExistence(timeout: 5))
        XCTAssertTrue(add.isHittable)
    }

    @MainActor func testLivePlaybackShowsTitleAndChannelsWithoutVODControls() {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .portrait
        let app = launch("live", page: nil, extra: ["-qaPlayChannel", "0"])
        let back = app.buttons["player.close"]
        let title = app.staticTexts["player.liveTitle"]
        let options = app.buttons["player.options"]
        let playPause = app.buttons["player.playPause"]
        XCTAssertTrue(options.waitForExistence(timeout: 20))
        XCTAssertTrue(playPause.waitForExistence(timeout: 10))
        XCTAssertTrue(back.isHittable)
        XCTAssertTrue(title.exists)
        XCTAssertEqual(app.buttons["player.livePip"].exists, AVPictureInPictureController.isPictureInPictureSupported())
        // One live panel below the picture carries the groups, channels, programs and lines as four tabs.
        let panel = app.descendants(matching: .any)["player.livePanel"]
        XCTAssertTrue(panel.waitForExistence(timeout: 8))
        XCTAssertFalse(app.descendants(matching: .any)["player.liveChannelList"].exists)
        XCTAssertFalse(app.buttons["player.channels"].exists)
        let groupsTab = app.buttons["player.livePanel.tab.groups"]
        let channelsTab = app.buttons["player.livePanel.tab.channels"]
        let programsTab = app.buttons["player.livePanel.tab.programs"]
        let linesTab = app.buttons["player.livePanel.tab.lines"]
        XCTAssertTrue(groupsTab.waitForExistence(timeout: 5))
        XCTAssertTrue(channelsTab.exists)
        XCTAssertTrue(programsTab.exists)
        XCTAssertTrue(linesTab.exists)
        // No guide in this playlist: the panel opens on the playing channel's group.
        let channels = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "player.liveChannel."))
        XCTAssertTrue(channels.firstMatch.waitForExistence(timeout: 5))
        XCTAssertGreaterThanOrEqual(channels.count, 2)
        XCTAssertFalse(app.buttons["player.previousChannel"].exists)
        XCTAssertFalse(app.buttons["player.nextChannel"].exists)
        // Groups: the first tab lists the playlist's groups.
        groupsTab.tap()
        let groups = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "player.liveGroup."))
        XCTAssertTrue(groups.firstMatch.waitForExistence(timeout: 5))
        XCTAssertGreaterThanOrEqual(groups.count, 3)
        groups.element(boundBy: 1).tap()
        XCTAssertTrue(channels.firstMatch.waitForExistence(timeout: 5))
        // Lines: the fourth tab lists the channel's lines.
        linesTab.tap()
        XCTAssertTrue(app.descendants(matching: .any)["player.livePanel.lines"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.descendants(matching: .any)["player.livePanel.line.0"].waitForExistence(timeout: 5))
        // Programs: without a guide the third tab says there is nothing to show.
        programsTab.tap()
        XCTAssertTrue(app.descendants(matching: .any)["player.livePanel.channels"].waitForNonExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["没有节目"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["player.danmakuMenu"].exists)
        XCTAssertFalse(app.buttons["player.subtitlesMenu"].exists)
        XCTAssertFalse(app.buttons["player.liveMore"].exists)

        let videoTop = back.frame.midY - 38
        XCTAssertEqual(playPause.frame.midY, videoTop + app.frame.width * 9 / 16 - 38, accuracy: 4)
        XCTAssertLessThan(playPause.frame.midX, app.buttons["player.liveRefresh"].frame.midX)
        XCTAssertGreaterThan(app.buttons["player.fullScreen"].frame.midX, app.frame.midX)
        XCTAssertGreaterThan(title.frame.minY, videoTop + app.frame.width * 9 / 16)

        // Full screen: channel switching and the program guide are one button opening the same four-tab panel.
        app.buttons["player.fullScreen"].tap()
        let merged = app.buttons["player.livePanelButton"]
        XCTAssertTrue(merged.waitForExistence(timeout: 8))
        XCTAssertFalse(app.buttons["player.channels"].exists)
        XCTAssertFalse(app.buttons["player.guide"].exists)
        merged.tap()
        XCTAssertTrue(app.buttons["player.livePanel.tab.groups"].waitForExistence(timeout: 8))
        XCTAssertTrue(app.buttons["player.livePanel.tab.channels"].exists)
        XCTAssertTrue(app.buttons["player.livePanel.tab.programs"].exists)
        let sheetLines = app.buttons["player.livePanel.tab.lines"]
        XCTAssertTrue(sheetLines.exists)
        sheetLines.tap()
        XCTAssertTrue(app.descendants(matching: .any)["player.livePanel.lines"].waitForExistence(timeout: 5))
        // Leave the sheet and full screen, so the app is back in portrait for the next test.
        app.buttons["完成"].tap()
        XCTAssertTrue(app.buttons["player.livePanel.tab.lines"].waitForNonExistence(timeout: 5))
        let exit = app.buttons["player.fullScreen"]
        XCTAssertTrue(exit.waitForExistence(timeout: 5))
        exit.tap()
        XCTAssertTrue(app.descendants(matching: .any)["player.livePanel"].waitForExistence(timeout: 8))
        XCUIDevice.shared.orientation = .portrait
    }

    @MainActor func testLiveChatIsBoundedAndIndependentOfOverlay() {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .portrait
        let app = launch("live", page: nil, extra: ["-qaPlayChannel", "0", "-qaFakeChat", "60"])
        let chat = app.otherElements["player.liveChat"]
        wait(chat, "value == %@", "100")
        let toggle = app.buttons["player.liveDanmaku"]
        XCTAssertTrue(toggle.isHittable)
        toggle.tap()
        XCTAssertTrue(chat.exists)
        XCTAssertEqual(chat.value as? String, "100")
        XCTAssertGreaterThan(chat.frame.minY, app.staticTexts["player.liveTitle"].frame.maxY)
        chat.swipeDown()
        let latest = app.buttons["player.liveChatLatest"]
        XCTAssertTrue(latest.waitForExistence(timeout: 5))
        latest.tap()
        XCTAssertTrue(latest.waitForNonExistence(timeout: 5))
        XCTAssertEqual(chat.value as? String, "100")
        let full = app.buttons["player.fullScreen"]
        full.tap()
        XCTAssertTrue(chat.waitForNonExistence(timeout: 5))
        full.tap()
        XCTAssertTrue(chat.waitForExistence(timeout: 8))
    }

    @MainActor func testICloudSyncRetryAndLocalSelection() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-qaSection", "settings", "-qaIsolatedData", "1", "-qaCloudSync", "1",
                               "-AppleLanguages", "(zh-Hans)", "-qaVersion", "999.0", "-updates.announcedVersion", "999.0"]
        app.launch()
        let tile = app.buttons["settings.iCloud"]
        XCTAssertTrue(tile.waitForExistence(timeout: 20))
        tile.tap()
        let action = app.buttons["settings.iCloudSyncNow"]
        XCTAssertTrue(action.waitForExistence(timeout: 10))
        XCTAssertTrue(action.label.contains("重试"))
        action.tap()
        let update = app.descendants(matching: .any)["settings.iCloudLastUpdate"]
        XCTAssertTrue(update.waitForExistence(timeout: 8))
        wait(action, "label CONTAINS %@", "立即同步", timeout: 5)
        let overview = XCTAttachment(screenshot: app.screenshot())
        overview.name = "icloud-overview"
        overview.lifetime = .keepAlways
        add(overview)
        // XCTest exposes the whole form row as a switch. Tap the control at its trailing edge.
        let knob = CGVector(dx: 0.89, dy: 0.5)
        let master = app.switches["settings.iCloudSwitch"].firstMatch
        let history = app.switches["settings.iCloud.history"].firstMatch
        XCTAssertEqual(history.value as? String, "1")
        master.coordinate(withNormalizedOffset: knob).tap()
        XCTAssertTrue(action.waitForNonExistence(timeout: 5))
        XCTAssertFalse(update.exists)
        history.coordinate(withNormalizedOffset: knob).tap()
        let summary = app.staticTexts.matching(NSPredicate(format: "label CONTAINS '8/9'")).firstMatch
        XCTAssertTrue(summary.waitForExistence(timeout: 5))
        let selection = XCTAttachment(screenshot: app.screenshot())
        selection.name = "icloud-selection"
        selection.lifetime = .keepAlways
        add(selection)
        master.coordinate(withNormalizedOffset: knob).tap()
        XCTAssertTrue(action.waitForExistence(timeout: 5))
        XCTAssertTrue(summary.exists)
        wait(history, "value == %@", "0", timeout: 5)
    }

    @MainActor func testAppearanceHasNoAngelLiveThemeAndKeepsIconStyle() {
        continueAfterFailure = false
        let app = launch("settings", page: "appearance")
        XCTAssertTrue(app.descendants(matching: .any)["settings.iconStyle"].waitForExistence(timeout: 20))
        XCTAssertFalse(app.buttons["settings.theme.AngelLive"].exists)
        XCTAssertFalse(app.buttons["settings.theme.JustSee"].exists)
    }

    @MainActor func testLivePlayerEdgeSwipeCancelsThenDismisses() {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .portrait
        let app = launch("live", page: nil, extra: ["-qaPlayChannel", "0"])
        let title = app.staticTexts["player.liveTitle"]
        XCTAssertTrue(title.waitForExistence(timeout: 20))
        let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.998, dy: 0.55))
        start.press(forDuration: 0.1, thenDragTo: start.withOffset(CGVector(dx: -42, dy: 0)),
                    withVelocity: .slow, thenHoldForDuration: 0.4)
        XCTAssertTrue(title.isHittable)
        start.press(forDuration: 0.1, thenDragTo: start.withOffset(CGVector(dx: -220, dy: 0)))
        XCTAssertTrue(title.waitForNonExistence(timeout: 5))
        XCTAssertTrue(app.buttons["live.search"].waitForExistence(timeout: 5))
    }

    @MainActor func testDoubleTappingWatchNowTabScrollsToTop() throws {
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .phone)
        continueAfterFailure = false
        let app = launch("home", page: nil, extra: [
            "-qaNoCloudSources", "1", "-homeShows.recommendations", "1", "-recommendationSource", "qa-standard",
            "-phoneTabBarCollapses", "1"
        ])
        let picker = app.buttons["recommendations.source"]
        let tab = app.tabBars.buttons["现在观看"]
        XCTAssertTrue(app.buttons["recommendations.category.movies"].waitForExistence(timeout: 20))
        XCTAssertTrue(picker.isHittable)
        XCTAssertTrue(tab.isHittable)
        app.swipeUp()
        XCTAssertFalse(picker.isHittable)

        tab.doubleTap()
        XCTAssertTrue(picker.wait(for: \.isHittable, toEqual: true, timeout: 5))
    }

    @MainActor func testWatchNowLeavesBatchDeletionToHistoryManagement() {
        continueAfterFailure = false
        let app = launch("home", page: nil, extra: [
            "-qaNoCloudSources", "1", "-homeShows.recommendations", "1", "-recommendationSource", "qa-standard",
            "-qaResetHistory", "1", "-qaSeedHistory", "qa-standard:1,qa-standard:2"
        ])
        let picker = app.buttons["recommendations.source"]
        let history = app.buttons["watchnow.history"]
        XCTAssertTrue(picker.waitForExistence(timeout: 20))
        XCTAssertTrue(history.exists)
        XCTAssertFalse(app.buttons["recommendations.search"].exists)
        XCTAssertFalse(app.buttons["home.clearHistory"].exists)
        history.tap()

        XCTAssertTrue(app.buttons["history.resume.1"].waitForExistence(timeout: 15))
        XCTAssertTrue(app.buttons["history.resume.2"].waitForExistence(timeout: 15))
        XCTAssertFalse(app.buttons["page.search"].exists)
        XCTAssertFalse(app.navigationBars.buttons["更多"].exists)
        app.buttons["history.manage"].tap()
        app.buttons["history.selectAll"].tap()
        app.buttons["history.deleteSelected"].tap()
        let confirm = app.buttons["history.confirmDelete"].firstMatch
        XCTAssertTrue(confirm.waitForExistence(timeout: 10))
        confirm.tap()
        XCTAssertTrue(app.buttons["history.manage"].waitForNonExistence(timeout: 10))
        XCTAssertFalse(app.buttons["history.resume.1"].exists)
        XCTAssertFalse(app.buttons["history.resume.2"].exists)
    }

    @MainActor func testWatchNowSearchOpensGlobalSearch() {
        continueAfterFailure = false
        let app = launch("home", page: nil, extra: [
            "-qaNoCloudSources", "1", "-homeShows.recommendations", "1", "-recommendationSource", "qa-standard",
            "-phoneTabOrder", "Watch Now,Global Search,Discover,Live TV|Music,Playback History,Favorites"
        ])
        let picker = app.buttons["recommendations.source"]
        let history = app.buttons["watchnow.history"]
        let search = app.buttons["watchnow.search"]
        XCTAssertTrue(search.waitForExistence(timeout: 20))
        XCTAssertTrue(picker.waitForExistence(timeout: 20))
        XCTAssertTrue(history.exists)
        XCTAssertEqual(search.label, "全局搜索")
        XCTAssertEqual(history.label, "播放历史")
        XCTAssertLessThan(history.frame.midX, search.frame.midX)
        XCTAssertEqual(history.frame.midY, search.frame.midY, accuracy: 4)
        XCTAssertGreaterThan(search.frame.midX, app.frame.midX)
        XCTAssertLessThan(search.frame.midY, picker.frame.midY)
        XCTAssertFalse(app.tabBars.buttons["全局搜索"].exists)
        XCTAssertFalse(app.buttons["recommendations.search"].exists)
        search.tap()
        XCTAssertTrue(app.textFields["search.field"].waitForExistence(timeout: 10))
        app.navigationBars["全局搜索"].buttons.firstMatch.tap()
        XCTAssertTrue(history.waitForExistence(timeout: 10))
        XCTAssertTrue(picker.isHittable)
    }

    @MainActor func testFavoritesOpenedFromHistoryReturnsToHistory() {
        continueAfterFailure = false
        let app = launch(page: nil, extra: ["-qaResetFavorites", "1", "-qaSeedMixedFavorites", "1"])
        let favorites = app.buttons["history.favorites"]
        let history = app.buttons["favorites.history"]
        let back = app.navigationBars["影片收藏"].buttons.matching(NSPredicate(
            format: "identifier != %@ AND label IN %@", "favorites.history", ["播放历史", "返回", "Back"]
        )).firstMatch

        XCTAssertTrue(favorites.waitForExistence(timeout: 10))
        XCTAssertEqual(favorites.label, "影片收藏")
        favorites.tap()
        XCTAssertTrue(history.waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts["还没有影片收藏"].waitForExistence(timeout: 10))
        XCTAssertFalse(app.buttons["favorites.filter.live"].exists)
        XCTAssertFalse(app.buttons["favorites.filter.music"].exists)
        XCTAssertFalse(app.buttons["favorites.filter.cloud"].exists)
        XCTAssertTrue(back.waitForExistence(timeout: 10))
        back.tap()
        XCTAssertTrue(favorites.waitForExistence(timeout: 10))

        favorites.tap()
        XCTAssertTrue(history.waitForExistence(timeout: 10))
        history.tap()
        XCTAssertTrue(favorites.waitForExistence(timeout: 10))
    }

    @MainActor func testHistoryFilmFavoritesShowsOnlyFilmsWithSource() {
        continueAfterFailure = false
        let app = launch("history", page: nil, extra: [
            "-qaResetFavorites", "1", "-qaSeedFavorites", "qa-standard:1", "-qaSeedMixedFavorites", "1",
            "-qaSeedFavoriteEpisodes", "1", "-favoritesFilter", "music"
        ])
        let favorites = app.buttons["history.favorites"]
        XCTAssertTrue(favorites.waitForExistence(timeout: 10))
        XCTAssertEqual(favorites.label, "影片收藏")
        favorites.tap()

        let source = app.descendants(matching: .any)
            .matching(NSPredicate(format: "label CONTAINS %@", "标准视频 / Movies")).firstMatch
        XCTAssertTrue(source.waitForExistence(timeout: 20), "The saved film did not show its source platform")
        XCTAssertTrue(app.navigationBars["影片收藏"].exists)
        XCTAssertTrue(app.descendants(matching: .any)
            .matching(NSPredicate(format: "label CONTAINS %@", "第 1 集 · 标准视频 / Movies")).firstMatch.exists)
        XCTAssertFalse(app.buttons["favorites.filter.live"].exists)
        XCTAssertFalse(app.buttons["favorites.filter.music"].exists)
        XCTAssertFalse(app.descendants(matching: .any)
            .matching(NSPredicate(format: "label CONTAINS %@", "QA Song Favorite")).firstMatch.exists)
        XCTAssertFalse(app.descendants(matching: .any)
            .matching(NSPredicate(format: "label CONTAINS %@", "QA Live Favorite")).firstMatch.exists)
    }

    @MainActor func testRegularFavoritesKeepsOtherKinds() {
        continueAfterFailure = false
        let app = launch("favorites", page: nil, extra: [
            "-qaResetFavorites", "1", "-qaSeedFavorites", "qa-standard:1", "-qaSeedMixedFavorites", "1", "-favoritesFilter", "music"
        ])
        XCTAssertTrue(app.buttons["favorites.filter.live"].waitForExistence(timeout: 15))
        XCTAssertTrue(app.buttons["favorites.filter.video"].exists)
        XCTAssertTrue(app.buttons["favorites.filter.music"].exists)
        XCTAssertTrue(app.descendants(matching: .any)
            .matching(NSPredicate(format: "label CONTAINS %@", "QA Song Favorite")).firstMatch.exists)
    }

    @MainActor func testSiteSearchWidensToGlobalSearch() async throws {
        continueAfterFailure = false
        let app = launch("sites", page: "site:qa-standard", extra: [
            "-qaNoCloudSources", "1", "-searchSource", "qa-standard", "-searchRestrictsToSource", "1"
        ])
        let search = app.buttons["site.search"]
        XCTAssertTrue(search.waitForExistence(timeout: 20))
        search.tap()

        let field = app.textFields["site.search.field"]
        XCTAssertTrue(field.waitForExistence(timeout: 10))
        let countsURL = URL(string: "http://127.0.0.1:8776/counts")!
        func counts() async throws -> [String: Int] {
            let (data, _) = try await URLSession.shared.data(from: countsURL)
            return try JSONDecoder().decode([String: Int].self, from: data)
        }
        let before = try await counts()
        field.tap()
        field.typeText("few-source\n")
        XCTAssertTrue(app.staticTexts["few-source 01"].firstMatch.waitForExistence(timeout: 15))
        let local = try await counts()
        XCTAssertGreaterThan(local["/api", default: 0], before["/api", default: 0])
        XCTAssertEqual(local["/slow", default: 0], before["/slow", default: 0])

        app.buttons["site.search.global"].tap()
        let global = app.textFields["search.field"]
        XCTAssertTrue(global.waitForExistence(timeout: 10))
        XCTAssertEqual(global.value as? String, "few-source")
        for _ in 0..<20 {
            if try await counts()["/slow", default: 0] > local["/slow", default: 0] { return }
            try await Task.sleep(for: .milliseconds(250))
        }
        XCTFail("Global Search did not ask the second source")
    }

    @MainActor func testGlobalSearchFiltersVisibleVideoSources() async throws {
        continueAfterFailure = false
        let app = launch("search", page: nil, extra: ["-qaNoCloudSources", "1", "-searchRestrictsToSource", "0"])
        let field = app.textFields["search.field"]
        let layout = app.buttons["search.layout"]
        let sources = app.buttons["search.sources.open"]
        let slow = app.buttons["search.sources.row.qa-slow"]
        let standard = app.buttons["search.sources.row.qa-standard"]
        let done = app.buttons["search.sources.done"]

        XCTAssertTrue(field.waitForExistence(timeout: 20))
        XCTAssertFalse(app.buttons["search.sources.filter"].exists)

        let countsURL = URL(string: "http://127.0.0.1:8776/counts")!
        func counts() async throws -> [String: Int] {
            let (data, _) = try await URLSession.shared.data(from: countsURL)
            return try JSONDecoder().decode([String: Int].self, from: data)
        }
        let before = try await counts()
        field.tap()
        field.typeText("few\n")
        XCTAssertTrue(app.staticTexts["few 01"].firstMatch.waitForExistence(timeout: 15))
        let stop = app.buttons["停止"]
        for _ in 0..<80 where stop.exists { try await Task.sleep(for: .milliseconds(250)) }
        XCTAssertFalse(stop.exists, "The first search never finished")
        let searchedAll = try await counts()
        XCTAssertGreaterThan(searchedAll["/api", default: 0], before["/api", default: 0])
        XCTAssertGreaterThan(searchedAll["/slow", default: 0], before["/slow", default: 0])

        XCTAssertTrue(layout.waitForExistence(timeout: 10))
        layout.tap()
        XCTAssertTrue(sources.waitForExistence(timeout: 10))
        sources.tap()
        XCTAssertTrue(slow.waitForExistence(timeout: 10))
        XCTAssertTrue(standard.isSelected)
        XCTAssertTrue(slow.isSelected)
        XCTAssertFalse(app.staticTexts["测试频道 / Channels"].exists)
        slow.tap()
        XCTAssertFalse(slow.isSelected)
        done.tap()
        for _ in 0..<40 {
            if try await counts()["/api", default: 0] > searchedAll["/api", default: 0] { break }
            try await Task.sleep(for: .milliseconds(250))
        }
        let filtered = try await counts()
        XCTAssertEqual(filtered["/slow", default: 0], searchedAll["/slow", default: 0])
        XCTAssertEqual(filtered["/live.m3u", default: 0], searchedAll["/live.m3u", default: 0])

        layout.tap()
        XCTAssertTrue(sources.waitForExistence(timeout: 10))
        sources.tap()
        XCTAssertTrue(slow.waitForExistence(timeout: 10))
        slow.tap()
        done.tap()
        for _ in 0..<20 {
            if try await counts()["/slow", default: 0] > filtered["/slow", default: 0] { return }
            try await Task.sleep(for: .milliseconds(250))
        }
        XCTFail("Re-enabling the source did not refresh the current search")
    }
    #endif

    @MainActor func testWatchNowReusesSourcesUntilManuallyRefreshed() async throws {
        continueAfterFailure = false
        let base = "http://127.0.0.1:8776"
        let app = XCUIApplication()
        app.launchArguments = ["-qaSection", "home", "-qaIsolatedData", "1",
                               "-qaSubscription", base + "/watch-now-cache.json",
                               "-qaReleaseFeed", base + "/watch-now-cache/feed",
                               "-qaVersion", "99.0.0", "-updates.lastVersion", "99.0.0",
                               "-homeShows.recommendations", "1", "-AppleLanguages", "(en)"]
        app.launch()

        let sourceButton = app.buttons["recommendations.source"]
        func select(_ source: String) {
            sourceButton.tap()
            let choice = app.buttons["recommendations.pick.qa-watch-" + source]
            XCTAssertTrue(choice.waitForExistence(timeout: 10))
            choice.coordinate(withNormalizedOffset: CGVector(dx: 0.30, dy: 0.50)).tap()
            XCTAssertTrue(app.staticTexts["Source \(source) list 2"].waitForExistence(timeout: 10))
        }
        func counts() async throws -> [String: Int] {
            let url = try XCTUnwrap(URL(string: base + "/counts"))
            let (data, _) = try await URLSession.shared.data(from: url)
            return try JSONDecoder().decode([String: Int].self, from: data)
        }

        XCTAssertTrue(sourceButton.waitForExistence(timeout: 20))
        let first = sourceButton.label == "Source B" ? "B" : "A"
        let second = first == "A" ? "B" : "A"
        XCTAssertTrue(app.staticTexts["Source \(first) list 2"].waitForExistence(timeout: 10))
        select(second)
        select(first)
        select(second)
        let reused = try await counts()
        XCTAssertEqual(reused["/watch-now-cache/A"], 2)
        XCTAssertEqual(reused["/watch-now-cache/B"], 2)

        let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.49, dy: 0.42))
        let end = app.coordinate(withNormalizedOffset: CGVector(dx: 0.49, dy: 0.82))
        start.press(forDuration: 0.08, thenDragTo: end, withVelocity: .slow, thenHoldForDuration: 0.15)
        let titles = ["Source \(second) list 3", "Source \(second) list 4"]
        let refreshed = app.staticTexts.matching(NSPredicate(format: "label IN %@", titles)).firstMatch
        XCTAssertTrue(refreshed.waitForExistence(timeout: 10))
        let afterRefresh = try await counts()
        XCTAssertEqual(afterRefresh["/watch-now-cache/" + first], 2)
        XCTAssertEqual(afterRefresh["/watch-now-cache/" + second], 4)
    }
    /// Change Source in the player lists the other sources with the title and plays the chosen one in the same player,
    /// from the same place (#3981), where it used to close the player for Search's results.
    @MainActor func testChangeSourcePlaysTheOtherSourceInTheSamePlayer() {
        continueAfterFailure = false
        let app = launch(extra: ["-qaResetHistory", "1", "-qaResetPlayerSettings", "1", "-qaStartAt", "35"])
        let position = app.staticTexts["player.qa.position"]
        wait(position, "value.doubleValue >= %@.doubleValue", "35")
        options(app)
        // A menu item keeps its label, not its identifier.
        app.buttons["换源"].firstMatch.tap()
        let option = app.buttons["player.sources.option"].firstMatch
        XCTAssertTrue(option.waitForExistence(timeout: 30), "No other source was listed")
        XCTAssertTrue(option.label.contains("慢速加载"), "Unexpected source: \(option.label)")
        let list = XCTAttachment(screenshot: app.screenshot()); list.name = "sources"; list.lifetime = .keepAlways; add(list)
        option.tap()
        // The sheet closes once the other source plays, and the player is still there, past where it was.
        expectation(for: NSPredicate(format: "exists == false"), evaluatedWith: option)
        waitForExpectations(timeout: 30)
        XCTAssertTrue(app.buttons["player.close"].exists || position.exists)
        wait(position, "value.doubleValue >= %@.doubleValue", "38")
        let after = XCTAttachment(screenshot: app.screenshot()); after.name = "switched"; after.lifetime = .keepAlways; add(after)
        XCTAssertEqual(app.alerts.count, 0)
    }
    @MainActor func testHistoryResumesAtSavedPosition() {
        continueAfterFailure = false
        let app = launch(extra: ["-qaResetHistory", "1", "-qaResetPlayerSettings", "1", "-qaStartAt", "35"])
        wait(app.staticTexts["player.qa.position"], "value.doubleValue >= %@.doubleValue", "35")
        close(app)
        XCTAssertTrue(app.buttons["history.resume.1"].waitForExistence(timeout: 15))
        app.buttons["history.resume.1"].tap()
        wait(app.staticTexts["player.qa.position"], "value.doubleValue >= %@.doubleValue", "35")
        XCTAssertEqual(app.alerts.count, 0)
    }
    @MainActor func testHoldingThePicturePlaysFasterAndSlidingDownKeepsIt() {
        continueAfterFailure = false
        let app = launch(extra: ["-qaResetHistory", "1", "-qaResetPlayerSettings", "1"])
        let position = app.staticTexts["player.qa.position"]
        wait(position, "value.doubleValue >= %@.doubleValue", "1")
        let picture = app.coordinate(withNormalizedOffset: CGVector(dx: 0.2, dy: 0.55))
        let boost = app.buttons["player.boost"]
        // Letting go goes back to the chosen speed.
        picture.press(forDuration: 1)
        XCTAssertFalse(boost.waitForExistence(timeout: 1))
        // Sliding down keeps it.
        picture.press(forDuration: 1, thenDragTo: picture.withOffset(CGVector(dx: 0, dy: 120)))
        XCTAssertTrue(boost.waitForExistence(timeout: 5))
        XCTAssertEqual(boost.value as? String, "2×")
        let start = Double(position.value as? String ?? "") ?? 0
        sleep(4)
        let end = Double(position.value as? String ?? "") ?? 0
        XCTAssertGreaterThan(end - start, 6)
        boost.tap()
        expectation(for: NSPredicate(format: "exists == false"), evaluatedWith: boost)
        waitForExpectations(timeout: 5)
    }
    @MainActor func testDoubleTappingASideSkipsAndSlidingAcrossSeeks() {
        continueAfterFailure = false
        let app = launch(extra: ["-qaResetHistory", "1", "-qaResetPlayerSettings", "1", "-qaStartAt", "60"])
        let position = app.staticTexts["player.qa.position"]
        wait(position, "value.doubleValue >= %@.doubleValue", "60")
        func now() -> Double { Double(position.value as? String ?? "") ?? 0 }
        let before = now()
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.1, dy: 0.55)).doubleTap()
        wait(position, "value.doubleValue <= %@.doubleValue", String(before - 5), timeout: 5)
        // Half the picture's width is 90 seconds of this five-minute video.
        let from = now()
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.3, dy: 0.55))
            .press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.8, dy: 0.55)))
        wait(position, "value.doubleValue >= %@.doubleValue", String(from + 80))
        XCTAssertFalse(app.descendants(matching: .any)["player.swipeSeek"].exists)
    }
    @MainActor func testSlidingUpOrDownSetsTheBrightnessOrTheVolume() {
        continueAfterFailure = false
        let app = launch(extra: ["-qaResetHistory", "1", "-qaResetPlayerSettings", "1"])
        wait(app.staticTexts["player.qa.position"], "value.doubleValue >= %@.doubleValue", "1")
        // The level shows for under a second after the finger lifts, less than a query takes to arrive: read the
        // hierarchy captured at once instead.
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.15, dy: 0.7))
            .press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.15, dy: 0.45)))
        XCTAssertTrue(app.debugDescription.contains("identifier: 'player.level', label: '亮度'"))
        sleep(2)
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.85, dy: 0.45))
            .press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.85, dy: 0.7)))
        XCTAssertTrue(app.debugDescription.contains("identifier: 'player.level', label: '音量'"))
    }
    @MainActor func testNativePlayerAutomaticallyAdvancesToNextEpisode() {
        continueAfterFailure = false
        let app = launch(extra: ["-qaResetHistory", "1", "-qaResetPlayerSettings", "1", "-qaStartAt", "296", "-autoPlayNextEpisode", "1"])
        XCTAssertTrue(app.staticTexts["测试影片 1 · 第 2 集"].waitForExistence(timeout: 45))
        wait(app.staticTexts["player.qa.position"], "value != %@", "0.0")
        XCTAssertEqual(app.alerts.count, 0)
    }
}
