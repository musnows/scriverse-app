import CryptoKit
import Foundation

struct WorkspaceImage: Codable {
    let mime: String
    let data: Data
}

final class WorkspaceMedia {
    let http = WorkspaceHTTP()
    var profile: WorkspaceProfile?
    private let imageTypes = ["image/jpeg", "image/png", "image/webp", "image/gif", "image/avif"]
    private static let pathPattern = #"^/api/(?:attachments/[A-Za-z0-9_-]+/content|works/[A-Za-z0-9_-]+/cover|(?:users|characters)/[A-Za-z0-9_-]+/avatar)$"#

    static func isMediaPath(_ path: String) -> Bool {
        path.range(of: pathPattern, options: .regularExpression) != nil
    }

    func load(_ path: String, id: String, complete: @escaping (Result<WorkspaceImage, Error>) -> Void) {
        dispatchPrecondition(condition: .onQueue(http.queue))
        do {
            guard let profile, path.hasPrefix("/api/"), let parts = URLComponents(string: path),
                  parts.fragment == nil, Self.isMediaPath(parts.percentEncodedPath),
                  let url = URL(string: path, relativeTo: profile.origin)?.absoluteURL, profile.ownsAPI(url) else {
                throw WorkspaceError.invalidInput
            }
            let session = try profile.session()
            guard let user = session["user"] as? [String: Any], let userID = user["userId"] as? String, !userID.isEmpty else {
                throw WorkspaceError.credentialUnavailable
            }
            let digest = SHA256.hash(data: Data([profile.account, userID, parts.percentEncodedPath].joined(separator: "\n").utf8))
            let name = digest.map { String(format: "%02x", $0) }.joined()
            let directory = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                                        appropriateFor: nil, create: true).appendingPathComponent("WorkspaceMedia")
            let file = directory.appendingPathComponent(name)
            if profile.offline {
                let image = try PropertyListDecoder().decode(WorkspaceImage.self, from: Data(contentsOf: file))
                complete(.success(image))
                return
            }
            var request = URLRequest(url: url, timeoutInterval: 15)
            if let token = session["token"] as? String { request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization") }
            http.send(request, id: id, limit: 16_000_000) { result in
                complete(Result {
                    let (response, data) = try result.get()
                    guard response.statusCode == 200, let mime = response.mimeType?.lowercased(), self.imageTypes.contains(mime) else {
                        throw WorkspaceError.invalidResponse
                    }
                    let image = WorkspaceImage(mime: mime, data: data)
                    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                    try PropertyListEncoder().encode(image).write(to: file, options: [.atomic, .completeFileProtection])
                    return image
                })
            }
        } catch { complete(.failure(error)) }
    }
}
