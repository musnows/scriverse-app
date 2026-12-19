import UIKit
import WebKit
import XCTest
@testable import App

final class WorkspaceTests: XCTestCase {
    func testWorkspaceNegotiatesCompressionExceptForStreamsAndRanges() throws {
        let profile = try WorkspaceProfile(id: UUID().uuidString, origin: "https://first.example", version: "1.2.2", offline: false)
        func encoding(_ url: String, _ headers: [String: String]) throws -> String? {
            let job = try WorkspaceRequest(url: WorkspaceProfile.networkURL(url), method: "GET", headers: headers,
                                           body: Data(), timeout: 1000, active: profile, deviceID: "test-device")
            return job.request.value(forHTTPHeaderField: "Accept-Encoding")
        }
        let url = "https://first.example/api/works"
        XCTAssertNil(try encoding(url, ["accept-encoding": "identity"]))
        XCTAssertEqual(try encoding(url, ["Accept": "text/event-stream"]), "identity")
        XCTAssertEqual(try encoding(url, ["Range": "bytes=0-10"]), "identity")
        XCTAssertEqual(try encoding("https://other.example/api/works", [:]), "identity")
    }

    func testInvalidEndpointsAndMediaPathsAreRejected() throws {
        let id = UUID().uuidString
        for value in ["file:///private/test", "data:text/plain,test", "https://test@example.org", "https://example.org/#fragment"] {
            XCTAssertThrowsError(try WorkspaceProfile.networkURL(value))
        }
        for value in ["https://example.org/path", "https://example.org/?query=1"] {
            XCTAssertThrowsError(try WorkspaceProfile(id: id, origin: value, version: "1.2.2", offline: false))
        }
        XCTAssertTrue(WorkspaceMedia.isMediaPath("/api/works/work_1/cover"))
        XCTAssertFalse(WorkspaceMedia.isMediaPath("/api/works/../cover"))
        XCTAssertFalse(WorkspaceMedia.isMediaPath("/api/attachments/a%2Fb/content"))
    }

    func testLoginScopesCredentialsToProfileAndOrigin() throws {
        let id = UUID().uuidString
        let profile = try WorkspaceProfile(id: id, origin: "https://first.example", version: "1.2.2", offline: false)
        defer { try? profile.save([:]) }
        func request(_ url: String, _ method: String = "GET", _ body: String = "", active: WorkspaceProfile? = nil) throws -> WorkspaceRequest {
            try WorkspaceRequest(url: WorkspaceProfile.networkURL(url), method: method,
                                 headers: ["Authorization": "external", "Cookie": "ignored"], body: Data(body.utf8),
                                 timeout: 1000, active: active ?? profile, deviceID: "test-device")
        }
        let login = try request("https://first.example/api/auth/login", "POST", "{}")
        XCTAssertEqual(login.request.url?.path, "/api/desktop/auth/login")
        XCTAssertNil(login.request.value(forHTTPHeaderField: "Authorization"))
        let payload = #"{"data":{"token":"test-only","user":{"userId":"test-author"},"authenticated":true}}"#
        let returned = try login.finish(Data(payload.utf8), status: 200)
        let data = try XCTUnwrap((JSONSerialization.jsonObject(with: returned) as? [String: [String: Any]])?["data"])
        XCTAssertNil(data["token"])
        let api = try request("https://first.example:443/api/works").request
        XCTAssertEqual(api.value(forHTTPHeaderField: "Authorization"), "Bearer test-only")
        XCTAssertNil(api.value(forHTTPHeaderField: "Cookie"))
        XCTAssertEqual(try request("https://second.example/api/works").request.value(forHTTPHeaderField: "Authorization"), "external")
        let changed = try WorkspaceProfile(id: id, origin: "https://second.example", version: "1.2.2", offline: false)
        XCTAssertNil(try request("https://second.example/api/works", active: changed).request.value(forHTTPHeaderField: "Authorization"))
        let offline = try WorkspaceProfile(id: id, origin: "https://first.example", version: "1.2.2", offline: true)
        XCTAssertThrowsError(try request("https://first.example/api/works", active: offline))
        _ = try request("https://first.example/api/auth/session", "DELETE").finish(Data(), status: 204)
        XCTAssertNil(try profile.session()["token"])
    }

    @MainActor private func wait(_ condition: String, in web: WKWebView) async throws {
        let until = Date().addingTimeInterval(20)
        while Date() < until {
            if let value = try? await web.evaluateJavaScript(condition) as? Bool, value { return }
            try await Task.sleep(nanoseconds: 100_000_000)
        }
        throw NSError(domain: "WorkspaceTests", code: 1, userInfo: [NSLocalizedDescriptionKey: "Timed out waiting for " + condition])
    }

    @MainActor private func launcher() async throws -> WKWebView {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let controller = try XCTUnwrap(scene.windows.compactMap { $0.rootViewController as? WorkspaceViewController }.first)
        let web = try XCTUnwrap(controller.webView)
        let root = try XCTUnwrap(controller.bridge?.config.localURL)
        web.load(URLRequest(url: root.appendingPathComponent("index.html")))
        try await wait("document.readyState === 'complete' && !!document.querySelector('#add-server')", in: web)
        return web
    }

    @MainActor func testEdgeToEdgeWorkspace() async throws {
        let web = try await connectedWorkspace()
        let window = try XCTUnwrap(web.window)
        let frame = web.convert(web.bounds, to: window)
        XCTAssertEqual(frame.minY, 0, accuracy: 1)
        XCTAssertEqual(frame.maxY, window.bounds.maxY, accuracy: 1)
        let safe = window.safeAreaLayoutGuide.layoutFrame
        let result = try await web.evaluateJavaScript("""
            ({
                top: document.querySelector('.shelf-header').getBoundingClientRect().top,
                bottom: document.querySelector('#mobile-bottom-nav button').getBoundingClientRect().bottom,
                edge: document.querySelector('#mobile-bottom-nav').getBoundingClientRect().bottom
            })
            """)
        let bounds = try XCTUnwrap(result as? [String: Double])
        XCTAssertGreaterThanOrEqual(try XCTUnwrap(bounds["top"]), safe.minY - 1)
        if window.bounds.width <= 800 {
            XCTAssertEqual(try XCTUnwrap(bounds["edge"]), window.bounds.maxY, accuracy: 1)
            XCTAssertLessThanOrEqual(try XCTUnwrap(bounds["bottom"]), safe.maxY + 1)
        }
    }

    @MainActor func testInstalledLauncherAndLocalAIKeychain() async throws {
        let web = try await launcher()
        _ = try await web.evaluateJavaScript("document.querySelector('#app-more-button').click(); document.querySelector('#local-ai-open').click()")
        try await wait("location.pathname === '/local-ai/index.html' && !!window.scriverseNative?.native", in: web)
        let value = try await web.callAsyncJavaScript("""
            const plugin = window.scriverseNative.native;
            const id = crypto.randomUUID();
            await plugin.secretSet({ id, value: "simulator-only" });
            const { value } = await plugin.secretGet({ id });
            await plugin.secretSet({ id, value: "" });
            return value;
            """, arguments: [:], in: nil, contentWorld: .page)
        XCTAssertEqual(value as? String, "simulator-only")
    }

    @MainActor func testOfflineLauncherReadsCommittedWorksForTheMatchingAccount() async throws {
        let launcherView = try await launcher()
        let configuration = launcherView.configuration
        configuration.websiteDataStore = .nonPersistent()
        let web = WKWebView(frame: launcherView.bounds, configuration: configuration)
        let url = try XCTUnwrap(launcherView.url)
        web.load(URLRequest(url: url))
        try await wait("document.readyState === 'complete' && !!document.querySelector('#server-list')", in: web)
        _ = try await web.callAsyncJavaScript("""
            const { DesktopSyncStore } = await import('/desktop-sync-store.js');
            const id = crypto.randomUUID(), userId = crypto.randomUUID(), origin = 'https://fixture.example';
            localStorage.setItem('scriverse.mobile.server-profiles.v1', JSON.stringify([{id, origin, name: 'Fixture'}]));
            localStorage.setItem('scriverse.mobile.profile-user.' + id, JSON.stringify({origin, user: {userId}}));
            localStorage.setItem('scriverse.mobile.offline-summary.' + id, JSON.stringify({userId, works: 0}));
            const store = new DesktopSyncStore({profileId: id, userId});
            try {
              await store.replaceSnapshot({workId: 'work-test', cutoffCursor: 1, items: [
                {entityType: 'work', entityId: 'work-test', data: {id: 'work-test', title: 'Fixture'}}
              ]});
            } finally { store.close(); }
            """, arguments: [:], in: nil, contentWorld: .page)
        web.reload()
        try await wait("!!document.querySelector('[data-action=offline]:enabled')", in: web)
        let count = try await web.evaluateJavaScript("document.querySelector('.workspace-cache-status').textContent")
        XCTAssertEqual(count as? String, "1 部作品可离线使用")

        _ = try await web.evaluateJavaScript("""
            const key = 'scriverse.mobile.server-profiles.v1';
            const [profile] = JSON.parse(localStorage.getItem(key));
            profile.origin = 'https://other.example';
            localStorage.setItem(key, JSON.stringify([profile]));
            """)
        web.reload()
        try await wait("document.querySelector('.server-origin')?.textContent === 'https://other.example' && !!document.querySelector('[data-ready=false]')", in: web)
        let disabled = try await web.evaluateJavaScript("document.querySelector('[data-action=offline]').disabled")
        XCTAssertEqual(disabled as? Bool, true)
    }

    @MainActor private func landscapeWorkspace() async throws -> WKWebView {
        let launcherView = try await launcher()
        let configuration = launcherView.configuration
        configuration.websiteDataStore = .nonPersistent()
        let web = WKWebView(frame: CGRect(x: 0, y: 0, width: 844, height: 390), configuration: configuration)
        let root = try XCTUnwrap(launcherView.url?.deletingLastPathComponent())
        web.load(URLRequest(url: root.appendingPathComponent("workspace.html")))
        try await wait("document.readyState === 'complete' && !!document.querySelector('#reader-close')", in: web)
        return web
    }

    @MainActor func testLandscapeModuleButtonStaysInHeader() async throws {
        let web = try await landscapeWorkspace()
        let result = try await web.evaluateJavaScript("""
            document.querySelector('#app').classList.remove('shelf-mode');
            const header = document.querySelector('.topbar').getBoundingClientRect();
            const tab = document.querySelector('#mobile-module-tab').getBoundingClientRect();
            const actions = document.querySelector('.top-actions').getBoundingClientRect();
            tab.width > 0 && tab.bottom <= header.bottom && tab.right <= actions.left
            """)
        XCTAssertEqual(result as? Bool, true)
    }

    @MainActor func testReaderBackLabelFitsLandscapePhone() async throws {
        let web = try await landscapeWorkspace()
        let result = try await web.evaluateJavaScript("""
            document.querySelector('#reader-view').classList.remove('hidden');
            const back = document.querySelector('#reader-close');
            innerWidth === 844 && back.clientWidth > 0 && back.scrollWidth <= back.clientWidth
            """)
        XCTAssertEqual(result as? Bool, true)
    }

    @MainActor func testWorkspaceConfirmationFitsTheWebView() async throws {
        let web = try await launcher()
        let root = try XCTUnwrap(web.url?.deletingLastPathComponent())
        web.load(URLRequest(url: root.appendingPathComponent("workspace.html")))
        try await wait("document.readyState === 'complete' && !!document.querySelector('#toast-region')", in: web)
        let result = try await web.callAsyncJavaScript("""
            const region = document.querySelector('#toast-region');
            const toast = document.createElement('section');
            toast.className = 'toast toast-confirmation';
            toast.innerHTML = '<strong>首次连接 Server</strong><p>是否将可离线作品保存到本机？</p><div class="toast-confirmation-actions"><button class="primary-button">立即离线全部</button></div>';
            region.replaceChildren(toast);
            region.showPopover();
            await new Promise(requestAnimationFrame);
            const bounds = toast.getBoundingClientRect();
            const sizes = {top: bounds.top, height: bounds.height, button: toast.querySelector('button').getBoundingClientRect().height};
            region.hidePopover();
            toast.remove();
            return sizes;
            """, arguments: [:], in: nil, contentWorld: .page)
        let sizes = try XCTUnwrap(result as? [String: Double])
        XCTAssertGreaterThanOrEqual(try XCTUnwrap(sizes["top"]), 0)
        XCTAssertLessThan(try XCTUnwrap(sizes["height"]), 240)
        XCTAssertLessThan(try XCTUnwrap(sizes["button"]), 72)
    }

    @MainActor private func connectedWorkspace() async throws -> WKWebView {
        guard let origin = ProcessInfo.processInfo.environment["SCRIVERSE_TEST_ORIGIN"],
              let url = URL(string: origin), url.scheme == "http", url.host == "127.0.0.1",
              let port = url.port, port >= 10_000 else { throw XCTSkip("Set SCRIVERSE_TEST_ORIGIN to the isolated mobile fixture") }
        let web = try await launcher()
        _ = try await web.callAsyncJavaScript("""
            const saved = [...document.querySelectorAll('.server-card')].find(card => card.querySelector('.server-origin')?.textContent === origin);
            if (saved) { saved.querySelector('[data-action="connect"]').click(); return; }
            document.querySelector('#add-server').click();
            document.querySelector('#server-name').value = "模拟器验收";
            document.querySelector('#server-origin').value = origin;
            document.querySelector('#server-form').requestSubmit();
            """, arguments: ["origin": origin], in: nil, contentWorld: .page)
        try await wait("!!document.querySelector('#book-shelf .book-card') && document.querySelector('#book-shelf').textContent.includes('星海纪事')", in: web)
        return web
    }

    @MainActor func testConnectToIsolatedWorkspaceAndStream() async throws {
        let web = try await connectedWorkspace()
        let result = try await web.callAsyncJavaScript("""
            const response = await fetch('/api/__e2e/stream', { headers: { Accept: 'text/event-stream' } });
            return await response.text();
            """, arguments: [:], in: nil, contentWorld: .page)
        XCTAssertTrue((result as? String)?.contains("中文流式内容") == true)
        XCTAssertTrue((result as? String)?.contains("[DONE]") == true)
    }

    @MainActor private func openChapterEditor() async throws -> WKWebView {
        let web = try await connectedWorkspace()
        _ = try await web.evaluateJavaScript("document.querySelector('[aria-label=\"打开 星海纪事\"]').click()")
        try await wait("document.querySelector('#welcome-directory-button')?.offsetWidth > 0", in: web)
        _ = try await web.evaluateJavaScript("document.querySelector('#welcome-directory-button').click(); document.querySelector('#novel-tree [data-volume-toggle][aria-expanded=false]')?.click()")
        try await wait("!!document.querySelector('#novel-tree [data-chapter-id]')", in: web)
        _ = try await web.evaluateJavaScript("document.querySelector('#novel-tree [data-chapter-id]').click()")
        try await wait("document.querySelector('#chapter-content')?.value.length > 0 && document.querySelector('#chapter-content').offsetWidth > 0", in: web)
        return web
    }

    @MainActor func testEditingKeepsVisibleRowsAndTouchSelection() async throws {
        let web = try await openChapterEditor()
        let result = try await web.callAsyncJavaScript("""
            const input = document.querySelector('#chapter-content');
            const edit = document.querySelector('#chapter-edit-button');
            const original = input.value;
            const frame = () => new Promise(requestAnimationFrame);
            try {
                input.value = '远处的路灯亮了起来。'.repeat(400);
                window.dispatchEvent(new Event('resize'));
                await frame();
                input.scrollTop = Math.floor(input.scrollHeight / 2);
                await frame();
                const before = input.scrollTop;
                edit.click();
                const caret = input.selectionEnd;
                const selected = [caret, caret + 3];
                input.setSelectionRange(...selected);
                // 某些手机会把触摸长按上报成鼠标事件，正文区应始终交给系统。
                const nativeMenu = ['touch', 'mouse', 'pen', ''].every(pointerType => {
                    const event = new PointerEvent('contextmenu', { pointerType, bubbles: true, cancelable: true });
                    return input.dispatchEvent(event) && document.querySelector('#line-citation-menu').classList.contains('hidden');
                });
                const checks = {
                    scrollable: before > 0 && input.clientHeight <= document.querySelector('#chapter-editor-scroll').clientHeight,
                    anchored: Math.abs(input.scrollTop - before) < 2 && caret > 0 && caret < input.value.length,
                    selection: nativeMenu && input.selectionStart === selected[0] && input.selectionEnd === selected[1]
                };
                // 模拟将粘贴报告为普通输入的 WebView，并在插入点之后保留足够长的正文。
                const paste = '河边的石桥亮起了灯。'.repeat(160);
                input.setRangeText(paste, caret, caret + 3, 'end');
                input.dispatchEvent(new InputEvent('input', { bubbles: true, inputType: 'insertText', data: paste }));
                await frame();
                const probe = input.cloneNode(false);
                probe.removeAttribute('id');
                probe.style.cssText = 'position:fixed; visibility:hidden; min-height:0; height:0';
                const style = getComputedStyle(input);
                for (const key of ['width', 'padding', 'fontSize', 'lineHeight', 'letterSpacing']) probe.style[key] = style[key];
                probe.value = input.value.slice(0, input.selectionEnd);
                input.parentElement.append(probe);
                const bottom = probe.scrollHeight - parseFloat(style.paddingBottom) - input.scrollTop;
                probe.remove();
                checks.paste = input.selectionEnd === caret + paste.length && bottom > 0 && bottom <= input.clientHeight + 1;
                return checks;
            } finally {
                input.value = original;
                if (!input.readOnly) edit.click();
            }
            """, arguments: [:], in: nil, contentWorld: .page)
        let checks = try XCTUnwrap(result as? [String: Bool])
        XCTAssertEqual(checks["scrollable"], true)
        XCTAssertEqual(checks["anchored"], true)
        XCTAssertEqual(checks["selection"], true)
        XCTAssertEqual(checks["paste"], true)
    }

    @MainActor func testChapterGutterFollowsWrappedTextAndEmptyLines() async throws {
        let web = try await openChapterEditor()
        let boundary = "　　" + String(repeating: "帆", count: 14) + "\u{00a0}"
        let lines = ["", "林舟", "", "星港", String(repeating: "Starlight", count: 12),
                     String(repeating: "窗外的飞船点亮了信号灯。", count: 6), boundary, boundary, "下一行", ""]
        _ = try await web.callAsyncJavaScript("""
            const input = document.querySelector('#chapter-content');
            Object.assign(input.style, {width: '358px', maxWidth: 'none', fontSize: '20px', lineHeight: '1.6'});
            input.value = content;
            window.dispatchEvent(new Event('resize'));
            """, arguments: ["content": lines.joined(separator: "\n")], in: nil, contentWorld: .page)
        try await wait("document.querySelector('#chapter-line-numbers-inner').dataset.lineCount === '\(lines.count)'", in: web)
        let result = try await web.evaluateJavaScript("""
            (() => {
              const input = document.querySelector('#chapter-content');
              const style = getComputedStyle(input);
              const probe = input.cloneNode(false);
              probe.removeAttribute('id');
              probe.removeAttribute('placeholder');
              probe.style.cssText = 'position:fixed; visibility:hidden; min-height:0; height:0; max-width:none';
              for (const property of ['width', 'fontSize', 'lineHeight', 'letterSpacing', 'padding']) probe.style[property] = style[property];
              input.parentElement.append(probe);
              // 用输入框自身的排版测量每个段落起点，独立于行号的测量层。
              const lines = input.value.split(String.fromCharCode(10));
              probe.value = '星';
              const first = probe.scrollHeight;
              const expected = lines.map((_, index) => {
                probe.value = lines.slice(0, index).concat('星').join(String.fromCharCode(10));
                return probe.scrollHeight - first;
              });
              probe.remove();
              const rows = [...document.querySelectorAll('.chapter-line-number')];
              const origin = input.getBoundingClientRect().top + parseFloat(style.paddingTop);
              const bounded = rows.every(row => row.querySelector('.chapter-line-number-select').offsetHeight <= row.offsetHeight);
              return {tops: rows.map(row => row.getBoundingClientRect().top - origin), expected, bounded};
            })()
            """)
        let metrics = try XCTUnwrap(result as? [String: Any])
        let tops = try XCTUnwrap(metrics["tops"] as? [Double])
        let expected = try XCTUnwrap(metrics["expected"] as? [Double])
        XCTAssertEqual(metrics["bounded"] as? Bool, true)
        XCTAssertEqual(tops.count, lines.count)
        for (actual, target) in zip(tops, expected) {
            XCTAssertEqual(actual, target, accuracy: 1)
        }
    }
}
