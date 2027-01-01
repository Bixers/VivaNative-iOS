import XCTest

final class CommunityUITests: XCTestCase {
    var app: XCUIApplication!
    override func setUpWithError() throws {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .portrait
        app = XCUIApplication()
        app.launchArguments = ["--ui-testing", "-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN"]
        app.launch()
    }
    override func tearDownWithError() throws {
        XCUIDevice.shared.orientation = .portrait
        app?.terminate()
    }
    func capture(_ name: String) {
        let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot()); attachment.name = name; attachment.lifetime = .keepAlways; add(attachment)
    }
    func testReadingPaginationBookmarksAndTabs() {
        let title = app.staticTexts["欢迎来到原生社区客户端"]
        XCTAssertTrue(title.waitForExistence(timeout: 15)); Thread.sleep(forTimeInterval: 1); capture("phone-light-discussions")
        title.tap()
        XCTAssertTrue(app.staticTexts["粗体内容与普通文字都支持系统字体缩放。"].waitForExistence(timeout: 5))
        capture("phone-light-detail")
        app.buttons["收藏讨论"].tap()
        XCTAssertTrue(app.buttons["取消收藏"].exists)
        app.buttons["楼层"].tap()
        XCTAssertTrue(app.navigationBars["楼层"].waitForExistence(timeout: 3)); capture("phone-floor-picker")
        app.buttons["完成"].tap()
        app.navigationBars.buttons.element(boundBy: 0).tap()
        app.buttons["tab-3"].tap(); app.descendants(matching: .any)["my-bookmarks"].firstMatch.tap()
        XCTAssertTrue(title.waitForExistence(timeout: 3)); capture("phone-bookmarks")
        app.navigationBars.buttons.element(boundBy: 0).tap()
        app.buttons["tab-1"].tap()
        XCTAssertTrue(app.staticTexts["社区交流"].waitForExistence(timeout: 3)); capture("phone-tags")
        app.buttons["tab-0"].tap()
        let second = app.staticTexts["第二页的讨论"]
        for _ in 0..<5 where !second.isHittable { app.swipeUp() }
        XCTAssertFalse(app.buttons["加载更多讨论"].exists)
        XCTAssertTrue(app.staticTexts["第二页的讨论"].waitForExistence(timeout: 5))
    }
    func login() {
        app.buttons["tab-3"].tap(); app.buttons["登录论坛"].tap()
        fillLogin()
        XCTAssertTrue(app.staticTexts["夏日读者"].firstMatch.waitForExistence(timeout: 10))
    }
    func fillLogin(username: String = "reader") {
        let identity = app.textFields["loginIdentity"]
        XCTAssertTrue(identity.waitForExistence(timeout: 5)); identity.tap(); identity.typeText(username)
        let password = app.secureTextFields["loginPassword"]; password.tap(); password.typeText("fixture")
        app.buttons["loginSubmit"].tap()
    }
    func testGuestLoginKeepsReplyIntent() {
        let topic = app.staticTexts["欢迎来到原生社区客户端"]
        XCTAssertTrue(topic.waitForExistence(timeout: 10)); topic.tap()
        app.buttons["登录后回复"].tap(); fillLogin()
        XCTAssertTrue(app.navigationBars["写回复"].waitForExistence(timeout: 10))
        XCTAssertFalse(app.textFields["composerTitle"].exists)
        XCTAssertTrue(app.textViews["composerContent"].exists)
    }
    func testLoginReplyValidationAndDraftRecovery() {
        login(); capture("phone-account")
        app.buttons["tab-0"].tap(); app.staticTexts["欢迎来到原生社区客户端"].tap()
        app.buttons["回复讨论"].tap()
        let editor = app.textViews["composerContent"]
        XCTAssertTrue(editor.waitForExistence(timeout: 5)); editor.tap(); editor.typeText("REJECT")
        app.buttons["publish"].tap()
        app.swipeUp()
        XCTAssertTrue(app.staticTexts["测试校验失败，草稿应当保留。"].waitForExistence(timeout: 5)); capture("phone-reply-validation")
        app.buttons["存草稿"].tap()
        app.buttons["回复讨论"].tap()
        XCTAssertTrue(editor.waitForExistence(timeout: 5)); XCTAssertEqual(editor.value as? String, "REJECT")
        let clear = app.buttons["清空草稿"]
        for _ in 0..<4 where !clear.isHittable { app.swipeUp() }
        clear.tap(); app.buttons["清空"].tap()
        for _ in 0..<4 where !editor.isHittable { app.swipeDown() }
        editor.tap(); editor.typeText("A native reply")
        app.buttons["publish"].tap()
        XCTAssertTrue(app.buttons["回复讨论"].waitForExistence(timeout: 8))
        app.swipeUp(); app.swipeUp()
        XCTAssertTrue(app.staticTexts["A native reply"].waitForExistence(timeout: 5))
    }
    func testReplyAttachmentUploadInsertsServerMarkup() {
        login(); app.buttons["tab-0"].tap(); app.staticTexts["欢迎来到原生社区客户端"].tap(); app.buttons["回复讨论"].tap()
        let editor = app.textViews["composerContent"]
        XCTAssertTrue(editor.waitForExistence(timeout: 5))
        app.swipeUp()
        let upload = app.buttons["fixtureUpload"]
        if !upload.isHittable { app.swipeUp() }
        upload.tap()
        XCTAssertTrue(app.staticTexts["test-photo.jpg"].waitForExistence(timeout: 8))
        let inserted = NSPredicate(format: "value CONTAINS %@", "[upl-image-preview")
        expectation(for: inserted, evaluatedWith: editor)
        waitForExpectations(timeout: 10)
        capture("phone-attachment-uploaded")
    }
    func testDarkLargeTypeAndLandscape() {
        app.terminate()
        app.launchArguments += ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL", "--dark"]
        app.launch()
        XCTAssertTrue(app.staticTexts["欢迎来到原生社区客户端"].waitForExistence(timeout: 10)); capture("phone-dark-large-type")
        app.buttons["搜索讨论"].tap()
        XCTAssertTrue(app.textFields["forum-search"].waitForExistence(timeout: 5))
        app.navigationBars.buttons.element(boundBy: 0).tap()
        app.buttons["通知"].tap()
        XCTAssertTrue(app.staticTexts["论坛通知"].waitForExistence(timeout: 5))
        app.buttons["tab-0"].tap()
        XCUIDevice.shared.orientation = .landscapeLeft
        let landscape = NSPredicate { _, _ in self.app.windows.firstMatch.frame.width > self.app.windows.firstMatch.frame.height }
        expectation(for: landscape, evaluatedWith: app)
        waitForExpectations(timeout: 10)
        // Device rotation finishes after the window bounds change; capture only after its animation settles.
        Thread.sleep(forTimeInterval: 2)
        XCTAssertTrue(app.buttons["tab-0"].isHittable)
        capture("phone-landscape-large-type")
        let firstTopic = app.staticTexts["欢迎来到原生社区客户端"]
        XCTAssertTrue(firstTopic.isHittable)
        app.buttons["compact-sort"].tap(); app.buttons["热门"].tap()
        XCTAssertTrue(firstTopic.waitForExistence(timeout: 5)); capture("phone-landscape-filtered")
        firstTopic.tap()
        XCTAssertTrue(app.buttons["楼层"].waitForExistence(timeout: 5))
        capture("phone-landscape-detail")
        let body = app.staticTexts["粗体内容与普通文字都支持系统字体缩放。"]
        for _ in 0..<8 where !body.isHittable {
            // Start above the fixed reply bar; an application-wide swipe hits
            // that bar instead of the reading list on a short landscape screen.
            let top = app.navigationBars.firstMatch.frame.maxY + 16
            let bottom = min(app.buttons["楼层"].frame.minY, app.buttons["登录后回复"].frame.minY) - 32
            let x = app.windows.firstMatch.frame.midX
            let origin = app.coordinate(withNormalizedOffset: .zero)
            origin.withOffset(CGVector(dx: x, dy: bottom)).press(forDuration: 0.05, thenDragTo: origin.withOffset(CGVector(dx: x, dy: top)))
        }
        XCTAssertTrue(body.isHittable); capture("phone-landscape-reading")
        XCUIDevice.shared.orientation = .portrait
    }
    func testProfileHistorySettingsAndMessages() {
        let topic = app.staticTexts["欢迎来到原生社区客户端"]
        XCTAssertTrue(topic.waitForExistence(timeout: 10)); topic.tap()
        XCTAssertTrue(app.buttons["收藏讨论"].waitForExistence(timeout: 5))
        app.navigationBars.buttons.element(boundBy: 0).tap()
        login()
        XCTAssertTrue(app.buttons["my-posts"].waitForExistence(timeout: 5)); capture("phone-profile")
        app.buttons["my-posts"].tap()
        XCTAssertTrue(app.staticTexts["这是当前账号在别人主题下的回复。"].waitForExistence(timeout: 5))
        app.descendants(matching: .any)["my-settings"].firstMatch.tap()
        XCTAssertTrue(app.staticTexts["下载与保存"].waitForExistence(timeout: 5)); capture("phone-settings")
        app.navigationBars.buttons.element(boundBy: 0).tap()
        app.buttons["tab-2"].tap()
        XCTAssertTrue(app.staticTexts["暂时没有通知"].waitForExistence(timeout: 5)); capture("phone-notifications")
        app.buttons["tab-0"].tap(); topic.tap()
        XCTAssertTrue(app.buttons["收藏讨论"].waitForExistence(timeout: 5))
        app.navigationBars.buttons.element(boundBy: 0).tap()
        app.buttons["tab-3"].tap(); app.descendants(matching: .any)["my-history"].firstMatch.tap()
        XCTAssertTrue(app.navigationBars["浏览历史"].waitForExistence(timeout: 5))
        XCTAssertTrue(topic.waitForExistence(timeout: 5)); capture("phone-history")
        app.buttons["清空"].tap(); app.buttons["清空历史"].tap()
        XCTAssertTrue(app.staticTexts["还没有浏览记录"].waitForExistence(timeout: 5))
        app.navigationBars.buttons.element(boundBy: 0).tap()
        app.buttons["my-following"].tap()
        XCTAssertTrue(app.navigationBars["关注的讨论"].waitForExistence(timeout: 5)); capture("phone-following")
    }
    func testReplyContextInDiscussion() {
        app.terminate()
        app.launchArguments += ["--reply-context", "--dark"]
        app.launch()
        let title = app.staticTexts["欢迎来到原生社区客户端"]
        XCTAssertTrue(title.waitForExistence(timeout: 8))
        title.tap()
        let reference = app.buttons["回复 @另一位成员 · 2 楼"]
        XCTAssertTrue(reference.waitForExistence(timeout: 6))
        app.swipeUp()
        XCTAssertTrue(reference.isHittable)
        capture("phone-reply-context")
        reference.tap()
        XCTAssertTrue(app.staticTexts["喜欢湖面上的倒影，早上拍的吗？"].waitForExistence(timeout: 5))
    }
    func testImageOnlyReplyOpensAndReturnsToProfile() {
        app.terminate()
        app.launchArguments.append("--image-replies")
        app.launch()
        login()
        XCTAssertLessThan(app.buttons["my-posts"].frame.midX, app.buttons["my-topics"].frame.midX)
        let row = app.staticTexts["#503"].firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 8))
        XCTAssertTrue(app.staticTexts["这是当前账号在别人主题下的回复。"].waitForExistence(timeout: 5))
        app.swipeUp()
        capture("phone-reply-images")
        row.tap()
        XCTAssertTrue(app.navigationBars["发言详情"].waitForExistence(timeout: 5))
        let photo = app.buttons["湖景照片"]
        XCTAssertTrue(photo.waitForExistence(timeout: 5))
        capture("phone-reply-detail")
        photo.tap()
        XCTAssertTrue(app.navigationBars["图片"].waitForExistence(timeout: 5))
        app.buttons["完成"].tap()
        app.navigationBars.buttons.element(boundBy: 0).tap()
        XCTAssertTrue(row.waitForExistence(timeout: 5))
    }
    func testOwnProfileFilteringSelectedReplyAndAccountSwitch() {
        login()
        app.buttons["my-topics"].tap()
        XCTAssertTrue(app.staticTexts["夏日读者自己的主题"].waitForExistence(timeout: 8))
        XCTAssertFalse(app.staticTexts["其他账号的主题"].exists)
        app.buttons["my-posts"].tap()
        let reply = app.staticTexts["这是当前账号在别人主题下的回复。"]
        XCTAssertTrue(reply.waitForExistence(timeout: 8)); reply.tap()
        XCTAssertTrue(app.navigationBars["发言详情"].waitForExistence(timeout: 5))
        XCTAssertTrue(reply.waitForExistence(timeout: 5))
        XCTAssertFalse(app.staticTexts["这是另一个账号的回复。"].exists)
        capture("phone-selected-own-reply")
        app.navigationBars.buttons.element(boundBy: 0).tap()
        app.descendants(matching: .any)["my-settings"].firstMatch.tap()
        let logout = app.buttons["退出此设备的登录"]
        for _ in 0..<5 where !logout.isHittable { app.swipeUp() }
        logout.tap(); app.buttons["退出登录"].tap()
        XCTAssertTrue(app.buttons["登录论坛"].waitForExistence(timeout: 5)); app.buttons["登录论坛"].tap()
        fillLogin(username: "second")
        XCTAssertTrue(app.staticTexts["另一位成员"].firstMatch.waitForExistence(timeout: 8))
        XCTAssertTrue(app.staticTexts["这是另一个账号的回复。"].waitForExistence(timeout: 8))
        app.buttons["my-topics"].tap()
        XCTAssertTrue(app.staticTexts["其他账号的主题"].waitForExistence(timeout: 8))
        XCTAssertFalse(app.staticTexts["夏日读者自己的主题"].exists)
        app.buttons["my-posts"].tap()
        XCTAssertTrue(app.staticTexts["这是另一个账号的回复。"].waitForExistence(timeout: 8))
        XCTAssertFalse(reply.exists)
        capture("phone-second-account-content")
    }
    func testGuestCentralComposeKeepsNewTopicIntent() {
        XCTAssertTrue(app.buttons["compose"].waitForExistence(timeout: 10))
        app.buttons["compose"].tap(); fillLogin()
        XCTAssertTrue(app.navigationBars["发布讨论"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.textFields["composerTitle"].exists || app.textViews["composerTitle"].exists)
    }
    func testComposeAndPublishDiscussion() {
        login()
        app.buttons["tab-0"].tap()
        let button = app.buttons["compose"]
        let ready = XCTNSPredicateExpectation(predicate: NSPredicate(format: "hittable == true"), object: button)
        XCTAssertEqual(XCTWaiter.wait(for: [ready], timeout: 12), .completed)
        button.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        XCTAssertTrue(app.navigationBars["发布讨论"].waitForExistence(timeout: 10))
        let title = app.descendants(matching: .any).matching(identifier: "composerTitle").firstMatch
        XCTAssertTrue(title.waitForExistence(timeout: 8)); title.tap(); title.typeText("Native test topic")
        app.buttons["composerTag"].tap()
        app.buttons["社区交流"].tap()
        let editor = app.textViews["composerContent"]
        XCTAssertTrue(editor.waitForExistence(timeout: 5))
        // A scrolled UITextView can extend underneath the sheet navigation bar.
        // Tap only its visible intersection, never an offscreen normalized point.
        var visibleEditor = CGRect.zero
        for _ in 0..<6 {
            let window = app.windows.firstMatch.frame
            let top = app.navigationBars.firstMatch.frame.maxY + 12
            let bottom = app.keyboards.firstMatch.exists ? app.keyboards.firstMatch.frame.minY - 12 : window.maxY - 40
            let usable = CGRect(x: window.minX, y: top, width: window.width, height: max(0, bottom - top))
            visibleEditor = editor.frame.intersection(usable)
            if !visibleEditor.isNull && visibleEditor.height >= 60 { break }
            let origin = app.coordinate(withNormalizedOffset: .zero)
            let startY = top + (bottom - top) * 0.5
            let delta: CGFloat = editor.frame.maxY < top + 60 ? 180 : -180
            origin.withOffset(CGVector(dx: window.maxX - 8, dy: startY)).press(forDuration: 0.05, thenDragTo: origin.withOffset(CGVector(dx: window.maxX - 8, dy: startY + delta)))
        }
        XCTAssertFalse(visibleEditor.isNull)
        XCTAssertGreaterThan(visibleEditor.height, 40)
        app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: visibleEditor.midX, dy: visibleEditor.midY)).tap()
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5))
        editor.typeText("Native test body")
        capture("phone-compose")
        app.buttons["publish"].tap()
        XCTAssertTrue(app.staticTexts["Native test topic"].waitForExistence(timeout: 10))
    }
    func testReadingPrivacyAndAccountEditor() {
        login(); app.buttons["my-settings"].tap()
        app.buttons["reading-settings"].tap()
        XCTAssertTrue(app.navigationBars["阅读与隐私"].waitForExistence(timeout: 5))
        capture("phone-reading-settings")
        let blur = app.switches["blur-images"]
        for _ in 0..<4 where !blur.isHittable { app.swipeUp() }
        blur.coordinate(withNormalizedOffset: CGVector(dx: 0.93, dy: 0.5)).tap()
        expectation(for: NSPredicate(format: "value == %@", "1"), evaluatedWith: blur)
        waitForExpectations(timeout: 3)
        app.navigationBars.buttons.element(boundBy: 0).tap()
        app.buttons["account-settings"].tap()
        XCTAssertTrue(app.navigationBars["账号资料"].waitForExistence(timeout: 5)); capture("phone-account-editor")
        let save = app.buttons["save-account"]
        for _ in 0..<5 where !save.isHittable { app.swipeUp() }
        XCTAssertTrue(save.isHittable); capture("phone-account-security")
    }
    func testBackFromMemberKeepsSearchAndNestedTopic() {
        XCTAssertTrue(app.buttons["搜索讨论"].waitForExistence(timeout: 10))
        app.buttons["搜索讨论"].tap()
        let search = app.textFields["forum-search"]
        XCTAssertTrue(search.waitForExistence(timeout: 5))
        search.tap()
        search.typeText("native\n")
        let title = app.staticTexts["欢迎来到原生社区客户端"]
        XCTAssertTrue(title.waitForExistence(timeout: 5))
        title.tap()
        let avatar = app.buttons["查看夏日读者的资料"].firstMatch
        XCTAssertTrue(avatar.waitForExistence(timeout: 5))
        avatar.tap()
        XCTAssertTrue(app.staticTexts["这是当前账号在别人主题下的回复。"].waitForExistence(timeout: 8))
        app.buttons["my-topics"].tap()
        let own = app.staticTexts["夏日读者自己的主题"]
        XCTAssertTrue(own.waitForExistence(timeout: 6))
        own.tap()
        XCTAssertTrue(app.buttons["楼层"].waitForExistence(timeout: 5))
        app.navigationBars.buttons.element(boundBy: 0).tap()
        XCTAssertTrue(own.waitForExistence(timeout: 5))
        app.navigationBars.buttons.element(boundBy: 0).tap()
        XCTAssertTrue(app.buttons["楼层"].waitForExistence(timeout: 5))
        XCTAssertTrue(title.exists)
        capture("phone-back-topic")
        app.navigationBars.buttons.element(boundBy: 0).tap()
        XCTAssertTrue(search.waitForExistence(timeout: 5))
        XCTAssertEqual(search.value as? String, "native")
        XCTAssertTrue(title.waitForExistence(timeout: 5))
        capture("phone-back-search")
    }
    func testSearchScopesSortAndDeepFloor() {
        XCTAssertTrue(app.buttons["搜索讨论"].waitForExistence(timeout: 10))
        app.buttons["搜索讨论"].tap()
        let field = app.textFields["forum-search"]
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        field.tap(); field.typeText("swift\n")
        let match = app.staticTexts["现在用 Swift 写了一个离线阅读器，地铁里也能看文章了。"].firstMatch
        XCTAssertTrue(match.waitForExistence(timeout: 8))
        capture("phone-search-combined")
        app.buttons["search-order"].tap()
        app.buttons["最新发布"].tap()
        app.segmentedControls.buttons["标题"].tap()
        XCTAssertTrue(app.staticTexts["我的 Swift 学习笔记"].firstMatch.waitForExistence(timeout: 6))
        XCTAssertFalse(match.exists)
        app.segmentedControls.buttons["内容"].tap()
        XCTAssertTrue(app.staticTexts["推荐从 Swift 的官方教程开始。"].waitForExistence(timeout: 6))
        capture("phone-search-content")
        match.tap()
        XCTAssertTrue(app.buttons["楼层"].waitForExistence(timeout: 8))
        let visible = XCTNSPredicateExpectation(predicate: NSPredicate(format: "hittable == true"), object: match)
        XCTAssertEqual(XCTWaiter.wait(for: [visible], timeout: 10), .completed)
        capture("phone-search-floor")
        app.navigationBars.buttons.element(boundBy: 0).tap()
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        XCTAssertTrue(app.segmentedControls.buttons["内容"].isSelected)
        XCTAssertEqual(field.value as? String, "swift")
    }

    func testProfileInlineVideo() {
        app.terminate(); app.launchArguments.append("--profile-video"); app.launch()
        login()
        let play = app.buttons["video-play"].firstMatch
        XCTAssertTrue(play.waitForExistence(timeout: 8))
        app.swipeUp()
        capture("phone-profile-video")
        play.tap()
        let gone = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: play)
        XCTAssertEqual(XCTWaiter.wait(for: [gone], timeout: 12), .completed)
        XCTAssertFalse(app.navigationBars["发言详情"].exists)
        XCTAssertTrue(app.buttons["my-posts"].exists)
        capture("phone-profile-playing")
    }

    func testSearchAndFloorBeyondFirstPage() {
        XCTAssertTrue(app.buttons["搜索讨论"].waitForExistence(timeout: 10)); app.buttons["搜索讨论"].tap()
        let search = app.textFields["forum-search"]; XCTAssertTrue(search.waitForExistence(timeout: 5)); search.tap(); search.typeText("no-results")
        XCTAssertTrue(app.staticTexts["没有找到结果"].waitForExistence(timeout: 8)); capture("phone-search-empty")
        app.navigationBars.buttons.element(boundBy: 0).tap()
        app.staticTexts["欢迎来到原生社区客户端"].tap(); app.buttons["楼层"].tap()
        let input = app.textFields["floor-number"]; XCTAssertTrue(input.waitForExistence(timeout: 5)); input.tap(); input.typeText("3")
        app.buttons["floor-jump"].tap()
        XCTAssertTrue(app.staticTexts["这是后续楼层。"].waitForExistence(timeout: 8)); capture("phone-floor-three")
    }
    func testNotificationRoutesToSpecificFloor() {
        app.terminate(); app.launchArguments += ["--notification-fixture"]; app.launch(); login()
        app.buttons["tab-2"].tap()
        XCTAssertTrue(app.staticTexts["点击跳转到第 3 楼"].waitForExistence(timeout: 8)); capture("phone-notification-preview")
        app.staticTexts["点击跳转到第 3 楼"].tap()
        XCTAssertTrue(app.staticTexts["这是后续楼层。"].waitForExistence(timeout: 8))
        capture("phone-notification-floor")
    }
    func testPollAndPostEditing() {
        app.terminate(); app.launchArguments += ["--poll-fixture"]; app.launch(); login()
        app.buttons["tab-0"].tap(); app.staticTexts["欢迎来到原生社区客户端"].tap()
        let poll = app.staticTexts["你更喜欢哪种阅读方式？"]
        for _ in 0..<5 where !poll.isHittable { app.swipeUp() }
        XCTAssertTrue(poll.waitForExistence(timeout: 5)); capture("phone-poll")
        app.buttons.containing(.staticText, identifier: "清爽浅色").firstMatch.tap()
        app.buttons["投票"].tap()
        let menu = app.buttons["内容操作"].firstMatch
        for _ in 0..<4 where !menu.isHittable { app.swipeUp() }
        menu.tap(); app.buttons["编辑内容"].tap()
        XCTAssertTrue(app.navigationBars["编辑内容"].waitForExistence(timeout: 5))
        XCTAssertEqual(app.textViews["composerContent"].value as? String, "可编辑的原始正文"); capture("phone-edit-post")
    }
    func testRegistrationVerificationIsExplicit() {
        app.terminate(); app.launchArguments += ["--signup-verification"]; app.launch()
        app.buttons["tab-3"].tap(); app.buttons["登录论坛"].tap()
        app.buttons["创建论坛账号"].tap()
        XCTAssertTrue(app.staticTexts["完成论坛安全验证"].waitForExistence(timeout: 5)); capture("phone-register-verification")
    }

    func testForumAttachmentPlaybackAndDownload() {
        app.terminate()
        app.launchArguments.append("--attachment-video")
        app.launch()
        login()
        app.buttons["tab-0"].tap()
        let topic = app.staticTexts["欢迎来到原生社区客户端"]
        XCTAssertTrue(topic.waitForExistence(timeout: 10))
        topic.tap()
        let play = app.buttons["video-play"]
        let download = app.buttons["video-download"]
        XCTAssertTrue(play.waitForExistence(timeout: 8))
        XCTAssertTrue(download.exists)
        XCTAssertTrue(app.staticTexts["sample-attachment.mp4"].exists)
        XCTAssertTrue(app.staticTexts["29MB"].exists)
        capture("phone-attachment-controls")
        play.tap()
        let gone = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: play)
        XCTAssertEqual(XCTWaiter.wait(for: [gone], timeout: 12), .completed)
        capture("phone-attachment-playing")
        download.tap()
        XCTAssertTrue(app.buttons["保存到文件"].waitForExistence(timeout: 12))
        capture("phone-attachment-saved")
    }

    func testInlineVideoAndDownload() {
        app.terminate()
        app.launchArguments.append("--video-fixture")
        app.launch()
        let title = app.staticTexts["欢迎来到原生社区客户端"]
        XCTAssertTrue(title.waitForExistence(timeout: 12))
        title.tap()
        let play = app.buttons["video-play"]
        XCTAssertTrue(play.waitForExistence(timeout: 5))
        play.tap()
        let download = app.buttons["video-download"]
        XCTAssertTrue(download.waitForExistence(timeout: 6))
        let gone = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: play)
        XCTAssertEqual(XCTWaiter.wait(for: [gone], timeout: 8), .completed)
        download.tap()
        XCTAssertTrue(app.buttons["保存到文件"].waitForExistence(timeout: 12))
        capture("phone-video-player")
        app.navigationBars.buttons.element(boundBy: 0).tap()
        app.buttons["tab-3"].tap()
        app.buttons["my-settings"].tap()
        app.buttons["my-videos"].tap()
        XCTAssertTrue(app.staticTexts["test-pattern.mp4"].waitForExistence(timeout: 6))
        capture("phone-video-library")
    }
    func testNetworkImportAutomaticAndManual() {
        app.buttons["tab-3"].tap()
        app.buttons["my-settings"].tap()
        app.buttons["network-settings"].tap()
        XCTAssertTrue(app.navigationBars["网络设置"].waitForExistence(timeout: 5))
        capture("phone-network-direct")
        app.buttons["import-fixture"].tap()
        let fastest = app.buttons["network-node-1"]
        XCTAssertTrue(fastest.waitForExistence(timeout: 6))
        XCTAssertTrue(fastest.isSelected)
        capture("phone-network-auto")
        app.buttons["network-node-0"].tap()
        XCTAssertTrue(app.buttons["network-node-0"].isSelected)
        XCTAssertEqual(app.switches["proxy-auto"].value as? String, "0")
        capture("phone-network-manual")
    }
}
