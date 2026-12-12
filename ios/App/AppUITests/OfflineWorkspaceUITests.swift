import XCTest

@MainActor
final class OfflineWorkspaceUITests: XCTestCase {
    private let app = XCUIApplication()
    private var web: XCUIElement { app.webViews.firstMatch }

    private func button(_ name: String) -> XCUIElement {
        web.descendants(matching: .any).matching(NSPredicate(format: "label BEGINSWITH %@ OR identifier == %@", name, name)).firstMatch
    }

    private func tap(_ element: XCUIElement, _ name: String) throws {
        guard element.waitForExistence(timeout: 15) else {
            throw NSError(domain: "OfflineWorkspaceUITests", code: 1,
                          userInfo: [NSLocalizedDescriptionKey: "Missing control: " + name + "\n" + web.debugDescription])
        }
        element.tap()
    }

    private func snapshot(_ name: String) {
        let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    private func connect(_ origin: String, offline: Bool) throws {
        let origins = web.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'http://' OR label BEGINSWITH 'https://'"))
        if let index = origins.allElementsBoundByIndex.firstIndex(where: { $0.label == origin }) {
            let name = offline ? "离线进入" : "进入工作区"
            let action = web.buttons.matching(NSPredicate(format: "label == %@", name)).element(boundBy: index)
            XCTAssertTrue(action.isEnabled, name)
            try tap(action, name)
        } else {
            XCTAssertFalse(offline, "The saved workspace is missing")
            try tap(button("添加工作区"), "add workspace")
            let name = web.textFields.firstMatch
            try tap(name, "workspace name")
            name.typeText("iOS")
            let address = web.textFields.element(boundBy: 1)
            let next = app.toolbars.buttons.matching(NSPredicate(format: "label IN %@", ["Next", "下一项"])).firstMatch
            if next.exists { try tap(next, "next input") } else { try tap(address, "server origin") }
            address.typeText(origin)
            let done = app.toolbars.buttons.matching(NSPredicate(format: "label IN %@", ["Done", "完成"])).firstMatch
            if done.exists { try tap(done, "dismiss keyboard") }
            try tap(button("保存并连接"), "save and connect")
        }
    }

    private func chapter() throws -> XCUIElement {
        try tap(button("打开 星海纪事"), "test book")
        try tap(button("查看目录"), "chapter directory")
        let first = button("第一章 · 风起星港")
        if !first.exists { try tap(button("第一卷 · 远航"), "test volume") }
        try tap(first, "first chapter")
        let body = web.textViews.firstMatch
        XCTAssertTrue(body.waitForExistence(timeout: 10), "The chapter editor is missing")
        return body
    }

    private func launch() throws {
        app.launch()
        XCTAssertTrue(button("添加工作区").waitForExistence(timeout: 15), app.debugDescription)
    }

    func testDeviceLineNumbersSurviveRelaunch() throws {
        continueAfterFailure = false
        try launch()
        try tap(button("更多"), "launcher settings")
        let toggle = button("显示行号")
        XCTAssertTrue(toggle.waitForExistence(timeout: 5), web.debugDescription)
        let initial = try XCTUnwrap(toggle.value as? String)
        try tap(toggle, "toggle local line numbers")
        let changed = try XCTUnwrap(toggle.value as? String)
        XCTAssertNotEqual(changed, initial)
        snapshot("line-number-setting")
        app.terminate()
        try launch()
        try tap(button("更多"), "reopen launcher settings")
        XCTAssertTrue(toggle.waitForExistence(timeout: 5))
        XCTAssertEqual(toggle.value as? String, changed)
        try tap(toggle, "restore local line numbers")
        XCTAssertEqual(toggle.value as? String, initial)
    }

    private func serverChapter(_ url: URL) async throws -> String {
        struct Response: Decodable {
            struct Chapter: Decodable { let title: String; let content: String }
            let data: Chapter
        }
        let (data, response) = try await URLSession.shared.data(for: URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 3))
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
        let chapter = try JSONDecoder().decode(Response.self, from: data).data
        guard chapter.title == "第一章 · 风起星港" else { throw URLError(.badServerResponse) }
        return chapter.content
    }

    func testOfflineEditSurvivesRelaunchAndSyncs() async throws {
        let env = ProcessInfo.processInfo.environment
        guard let origin = env["SCRIVERSE_TEST_ORIGIN"], let root = URL(string: origin),
              root.scheme == "http", ["127.0.0.1", "localhost"].contains(root.host), (root.port ?? 0) >= 10_000,
              let id = env["SCRIVERSE_TEST_CHAPTER_ID"], id.range(of: #"^chapter_[0-9a-f]+$"#, options: .regularExpression) != nil else {
            throw XCTSkip("Set the origin and chapter ID of the isolated mobile fixture")
        }
        continueAfterFailure = false
        let endpoint = root.appendingPathComponent("api/chapters").appendingPathComponent(id)
        let original = try await serverChapter(endpoint)
        let marker = "iOS-" + String(Int(Date().timeIntervalSince1970))

        try launch()
        try connect(origin, offline: false)
        let accept = button("立即离线全部")
        if accept.waitForExistence(timeout: 3) {
            snapshot("first-connection")
            try tap(accept, "download offline copy")
        }
        XCTAssertTrue(button("打开 星海纪事").waitForExistence(timeout: 15), web.debugDescription)
        try tap(button("更多"), "more commands")
        try tap(button("离线与同步："), "sync center")
        let refresh = button("刷新状态")
        let cached = web.descendants(matching: .any).matching(NSPredicate(format: "label BEGINSWITH %@", "1 部离线作品")).firstMatch
        let downloadDeadline = Date().addingTimeInterval(45)
        while !cached.waitForExistence(timeout: 2) && Date() < downloadDeadline {
            try tap(refresh, "refresh offline status")
        }
        guard cached.exists else {
            throw NSError(domain: "OfflineWorkspaceUITests", code: 2,
                          userInfo: [NSLocalizedDescriptionKey: "Offline download did not finish: " + web.debugDescription])
        }
        try tap(button("切换工作区"), "switch workspace")
        let ready = web.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "部作品可离线使用")).firstMatch
        guard ready.waitForExistence(timeout: 10) else {
            throw NSError(domain: "OfflineWorkspaceUITests", code: 3,
                          userInfo: [NSLocalizedDescriptionKey: "Launcher did not expose the offline workspace: " + web.debugDescription])
        }
        snapshot("workspaces")
        print("Offline workspace is ready")
        try connect(origin, offline: true)
        let editor = try chapter()
        XCTAssertEqual(editor.value as? String, original)
        let mode = web.descendants(matching: .any).matching(NSPredicate(format: "label == %@ OR identifier == %@", "切换到编辑模式", "chapter-edit-button")).firstMatch
        let overview = button("章节概览")
        let initialX = overview.frame.minX
        try tap(mode, "edit chapter")
        let save = button("保存正文")
        XCTAssertTrue(save.waitForExistence(timeout: 5))
        XCTAssertEqual(overview.frame.minX, initialX, accuracy: 1, "Editor focus shifted the viewport")
        XCTAssertEqual(overview.frame.midY, save.frame.midY, accuracy: 1, "Chapter actions must fit on one row")
        XCTAssertLessThanOrEqual(save.frame.maxX, web.frame.maxX)
        try tap(editor, "chapter text")
        editor.typeText("\n" + marker)
        try tap(button("保存"), "save offline chapter")
        XCTAssertTrue(web.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "正文已保存到本机")).firstMatch.waitForExistence(timeout: 10))
        app.terminate()

        try launch()
        try connect(origin, offline: true)
        let restored = try chapter()
        let saved = try XCTUnwrap(restored.value as? String)
        XCTAssertTrue(saved.contains(marker))
        snapshot("offline-chapter")
        print("Offline edit survived process restart")
        app.terminate()

        // 联网前先检查服务端仍是原内容，排除编辑期间意外写入服务端。
        let deadline = Date().addingTimeInterval(20)
        var beforeUpload: String?
        repeat {
            beforeUpload = try? await serverChapter(endpoint)
            if beforeUpload == nil { try await Task.sleep(nanoseconds: 250_000_000) }
        } while beforeUpload == nil && Date() < deadline
        XCTAssertEqual(beforeUpload, original)
        try launch()
        try connect(origin, offline: false)
        _ = try chapter()
        var remote = try await serverChapter(endpoint)
        let until = Date().addingTimeInterval(20)
        while remote != saved && Date() < until {
            try await Task.sleep(nanoseconds: 300_000_000)
            remote = try await serverChapter(endpoint)
        }
        XCTAssertEqual(remote, saved)
    }
}
