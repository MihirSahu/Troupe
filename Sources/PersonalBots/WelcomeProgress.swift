import Foundation
import Observation

/// Device-local introduction progress is independent of account and chat data.
@Observable @MainActor
final class WelcomeProgress {
    private(set) var completed: Bool
    private let url: URL

    init(directory: URL? = nil) {
        let directory = directory ?? FileManager.default.urls(for: .applicationSupportDirectory,
            in: .userDomainMask)[0].appendingPathComponent("PersonalBots", isDirectory: true)
        url = directory.appendingPathComponent("welcome.json")
        completed = (try? JSONDecoder().decode(Bool.self, from: Data(contentsOf: url))) == true
    }

    func finish() throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(),
            withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        #if os(iOS)
        try JSONEncoder().encode(true).write(to: url, options: [.atomic, .completeFileProtection])
        #else
        try JSONEncoder().encode(true).write(to: url, options: .atomic)
        #endif
        completed = true
    }
}
