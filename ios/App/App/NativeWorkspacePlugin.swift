import Capacitor
import Foundation

@objc(NativeWorkspacePlugin)
final class NativeWorkspacePlugin: CAPPlugin, CAPBridgedPlugin {
    let identifier = "NativeWorkspacePlugin"
    let jsName = "NativeWorkspace"
    let pluginMethods: [CAPPluginMethod] = [
        "configure", "request", "cancelRequest", "secretGet", "secretSet", "cacheMedia", "saveFile", "setGraphPresentation"
    ].map { CAPPluginMethod(name: $0, returnType: CAPPluginReturnPromise) }
    let media = WorkspaceMedia()
    private var http: WorkspaceHTTP { media.http }
    private lazy var deviceID: String = {
        let key = "scriverse.device-id"
        if let id = UserDefaults.standard.string(forKey: key) { return id }
        let id = UUID().uuidString
        UserDefaults.standard.set(id, forKey: key)
        return id
    }()

    @objc func configure(_ call: CAPPluginCall) {
        http.queue.async {
            do {
                let profile = try WorkspaceProfile(id: call.getString("profileId") ?? "", origin: call.getString("origin") ?? "",
                                                   version: call.getString("clientVersion") ?? "", offline: call.getBool("offline") ?? false)
                let session = try profile.session()
                self.media.profile = profile
                call.resolve(["user": session["user"] ?? NSNull(), "expiresAt": session["expiresAt"] ?? ""])
            } catch {
                self.media.profile = nil
                call.reject("工作区配置或本地凭据不可用", "WORKSPACE_CONFIGURATION_INVALID")
            }
        }
    }

    @objc func secretGet(_ call: CAPPluginCall) {
        http.queue.async {
            do {
                guard let id = call.getString("id"), UUID(uuidString: id) != nil else { throw WorkspaceError.invalidInput }
                let data = try WorkspaceKeychain.read("ai:" + id)
                call.resolve(["value": data.flatMap { String(data: $0, encoding: .utf8) } as Any? ?? NSNull()])
            } catch { call.reject("无法读取本机 AI 密钥", "LOCAL_SECRET_UNAVAILABLE") }
        }
    }

    @objc func secretSet(_ call: CAPPluginCall) {
        http.queue.async {
            do {
                guard let id = call.getString("id"), UUID(uuidString: id) != nil, let value = call.getString("value"),
                      value.utf16.count <= 50_000 else { throw WorkspaceError.invalidInput }
                try WorkspaceKeychain.write(Data(value.utf8), account: "ai:" + id)
                call.resolve()
            } catch { call.reject("无法保存本机 AI 密钥", "LOCAL_SECRET_UNAVAILABLE") }
        }
    }

    private func metadata(_ response: HTTPURLResponse) -> [String: Any] {
        var headers: [String: String] = [:]
        for (key, value) in response.allHeaderFields {
            guard let name = (key as? String)?.lowercased(), !["set-cookie", "set-cookie2"].contains(name) else { continue }
            headers[name] = String(describing: value)
        }
        return ["status": response.statusCode, "headers": headers]
    }

    @objc func request(_ call: CAPPluginCall) {
        http.queue.async {
            do {
                guard let id = call.getString("requestId"), UUID(uuidString: id) != nil,
                      let url = call.getString("url"), let body = Data(base64Encoded: call.getString("body") ?? "") else {
                    throw WorkspaceError.invalidInput
                }
                let job = try WorkspaceRequest(url: WorkspaceProfile.networkURL(url), method: call.getString("method") ?? "GET",
                                               headers: call.getObject("headers") as? [String: String] ?? [:], body: body,
                                               timeout: call.getInt("timeoutMs") ?? 180_000, active: self.media.profile, deviceID: self.deviceID)
                let stream = call.getBool("stream") == true && !job.login
                var deliveredHeaders = false
                self.http.send(job.request, id: id, headers: stream ? { response in
                    deliveredHeaders = true
                    call.resolve(self.metadata(response))
                } : nil, chunk: stream ? { data in
                    self.notifyListeners("httpStream", data: ["requestId": id, "chunk": data.base64EncodedString()])
                } : nil, progress: { loaded, total in
                    self.notifyListeners("httpUploadProgress", data: ["requestId": id, "loaded": loaded, "total": total])
                }) { result in
                    do {
                        let (response, data) = try result.get()
                        if stream {
                            self.notifyListeners("httpStream", data: ["requestId": id, "done": true])
                        } else {
                            var payload = self.metadata(response)
                            payload["body"] = try job.finish(data, status: response.statusCode).base64EncodedString()
                            call.resolve(payload)
                        }
                    } catch {
                        if deliveredHeaders {
                            self.notifyListeners("httpStream", data: ["requestId": id, "error": "网络请求中断，请重试"])
                        } else { call.reject("无法连接目标地址，请检查网络与配置", "NETWORK_REQUEST_FAILED") }
                    }
                }
            } catch { call.reject("无法发送此请求，请检查工作区和网络配置", "NETWORK_REQUEST_INVALID") }
        }
    }

    @objc func cancelRequest(_ call: CAPPluginCall) {
        http.queue.async {
            if let id = call.getString("requestId") { self.http.cancel(id) }
            call.resolve()
        }
    }

    @objc func cacheMedia(_ call: CAPPluginCall) {
        http.queue.async {
            guard let paths = call.getArray("paths") as? [String], paths.count <= 2000 else {
                call.reject("图片列表无效", "MEDIA_CACHE_FAILED")
                return
            }
            let profile = self.media.profile
            func next(_ index: Int) {
                guard index < paths.count, self.media.profile == profile else { call.resolve(); return }
                self.media.load(paths[index], id: UUID().uuidString) { _ in
                    self.http.queue.async { next(index + 1) }
                }
            }
            next(0)
        }
    }

    @objc func saveFile(_ call: CAPPluginCall) {
        http.queue.async {
            do {
                let name = (call.getString("name") ?? "scriverse-export.json")
                    .replacingOccurrences(of: #"[^\p{L}\p{N}._ -]"#, with: "-", options: .regularExpression)
                guard !name.isEmpty, !name.hasPrefix("."), name.utf8.count <= 180,
                      let bytes = Data(base64Encoded: call.getString("body") ?? ""), bytes.count <= WorkspaceHTTP.responseLimit else {
                    throw WorkspaceError.invalidInput
                }
                let directory = try FileManager.default.url(for: .documentDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
                var file = directory.appendingPathComponent(name)
                if FileManager.default.fileExists(atPath: file.path) {
                    file = directory.appendingPathComponent(UUID().uuidString + "-" + name)
                }
                try bytes.write(to: file, options: [.withoutOverwriting, .completeFileProtection])
                call.resolve(["uri": file.absoluteString])
            } catch { call.reject("文件保存失败，请检查设备存储空间", "FILE_SAVE_FAILED") }
        }
    }

    @objc func setGraphPresentation(_ call: CAPPluginCall) {
        DispatchQueue.main.async {
            guard let active = call.getBool("active"), let controller = self.bridge?.viewController as? WorkspaceViewController else {
                call.reject("无效的图谱显示状态", "GRAPH_PRESENTATION_INVALID")
                return
            }
            controller.setGraphPresentation(active)
            call.resolve()
        }
    }
}
