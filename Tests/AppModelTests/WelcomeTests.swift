import Foundation
import Testing
@testable import PersonalBots

@Suite @MainActor struct WelcomeTests {
    @Test func `finishing the introduction survives relaunch without changing cached data`() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let local = LocalStore(directory: directory)
        local.content.drafts["fixture|bot"] = "Keep this draft"
        try local.save()
        let originalCache = try Data(contentsOf: directory.appendingPathComponent("presentation.json"))
        let progress = WelcomeProgress(directory: directory)
        #expect(!progress.completed)
        #expect(!WelcomeProgress(directory: directory).completed)
        try progress.finish()
        #expect(progress.completed)
        #expect(WelcomeProgress(directory: directory).completed)
        #expect(try Data(contentsOf: directory.appendingPathComponent("presentation.json")) == originalCache)
        // Sign-out clears this same local cache, independently of introduction progress.
        try local.clear()
        #expect(WelcomeProgress(directory: directory).completed)
        #expect(LocalStore(directory: directory).content.drafts.isEmpty)
    }

    @Test func `a failed completion write keeps the introduction available for retry`() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        try Data("blocks directory creation".utf8).write(to: directory)
        let progress = WelcomeProgress(directory: directory)
        #expect(throws: (any Error).self) { try progress.finish() }
        #expect(!progress.completed)
        try FileManager.default.removeItem(at: directory)
        try progress.finish()
        #expect(WelcomeProgress(directory: directory).completed)
    }

    @Test func `completion is local to this installation and invalid data does not skip it`() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try Data("invalid".utf8).write(to: directory.appendingPathComponent("welcome.json"))
        let progress = WelcomeProgress(directory: directory)
        #expect(!progress.completed)
        try progress.finish()
        #expect(!WelcomeProgress(directory: directory.appendingPathComponent("another-install")).completed)
    }
}
