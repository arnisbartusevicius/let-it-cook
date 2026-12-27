import Darwin
import Foundation
import LetItCookCore
import Testing
@testable import LetItCook

@Suite struct ClaudeIntegrationTests {
    private let fm = FileManager.default

    private func withHome(_ test: (ClaudeIntegration) throws -> Void) throws {
        let home = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let integration = ClaudeIntegration(home: home)
        try fm.createDirectory(at: integration.settingsURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: home) }
        try test(integration)
    }

    @Test func privateBackupRetainsOriginalBytesAcrossReinstalls() throws {
        try withHome { app in
            let dotfiles = app.home.appendingPathComponent("dotfiles")
            try fm.createDirectory(at: dotfiles, withIntermediateDirectories: false)
            let target = dotfiles.appendingPathComponent("claude.json")
            let original = Data(#"{"theme":"dark", "n":1.20}"#.utf8)
            try original.write(to: target)
            try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: target.path)
            try fm.createSymbolicLink(at: app.settingsURL, withDestinationURL: target)
            try app.install()
            let installed = try JSONValue.parse(String(contentsOf: target, encoding: .utf8))
            #expect(ClaudeHooks.isInstalled(in: installed, scriptPath: app.scriptURL.path))
            #expect(try fm.destinationOfSymbolicLink(atPath: app.settingsURL.path) == target.path)
            #expect(try fm.contentsOfDirectory(atPath: dotfiles.path) == ["claude.json"])
            #expect(app.backupURL.deletingLastPathComponent().path == app.supportURL.path)
            for url in [app.backupURL, target] {
                let attrs = try fm.attributesOfItem(atPath: url.path)
                #expect(attrs[.posixPermissions] as? Int == 0o600)
            }
            let unrelated = app.sessionsURL.appendingPathComponent("notes.txt")
            try Data("fixture".utf8).write(to: unrelated)
            try app.uninstall()
            let restored = try JSONValue.parse(String(contentsOf: target, encoding: .utf8))
            #expect(try restored == JSONValue.parse(String(decoding: original, as: UTF8.self)))
            #expect(try String(contentsOf: unrelated, encoding: .utf8) == "fixture")
            try app.install()
            #expect(try Data(contentsOf: app.backupURL) == original)
        }
    }

    @Test func refusesRedirectedBackup() throws {
        try withHome { app in
            try fm.createDirectory(at: app.supportURL, withIntermediateDirectories: true)
            let original = Data("{}".utf8)
            try original.write(to: app.settingsURL)
            try fm.createSymbolicLink(at: app.backupURL, withDestinationURL: app.settingsURL)
            #expect(throws: ClaudeIntegration.Failure.self) { try app.install() }
            #expect(try Data(contentsOf: app.settingsURL) == original)
        }
    }

    @Test(arguments: ["fifo", "dangling", "directory", "oversize", "invalidJSON"])
    func rejectsUnsupportedSettingsBeforeInstalling(_ kind: String) throws {
        try withHome { app in
            let url = app.settingsURL
            switch kind {
            case "fifo": try #require(mkfifo(url.path, 0o600) == 0)
            case "dangling": try fm.createSymbolicLink(at: url, withDestinationURL: app.home.appendingPathComponent("missing"))
            case "directory": try fm.createDirectory(at: url, withIntermediateDirectories: false)
            case "oversize": try Data(repeating: 32, count: ClaudeIntegration.maxBytes + 1).write(to: url)
            default: try Data("{".utf8).write(to: url)
            }
            #expect(throws: ClaudeIntegration.Failure.self) { try app.install() }
            #expect(!fm.fileExists(atPath: app.supportURL.path))
        }
    }

    @Test func newSettingsArePrivate() throws {
        try withHome { app in
            try app.install()
            let attrs = try fm.attributesOfItem(atPath: app.settingsURL.path)
            #expect(attrs[.posixPermissions] as? Int == 0o600)
            #expect(!fm.fileExists(atPath: app.backupURL.path))
        }
    }

    @Test func reinstallDoesNotRestartAnOldTurn() throws {
        try withHome { app in
            try fm.createDirectory(at: app.sessionsURL, withIntermediateDirectories: true)
            let marker = app.sessionsURL.appendingPathComponent("session")
            try Data("42\n".utf8).write(to: marker)
            try fm.setAttributes([.modificationDate: Date() - 20], ofItemAtPath: marker.path)
            try app.install()
            #expect(app.sessions().isEmpty)
            try Data("43\n".utf8).write(to: marker, options: .atomic)
            try app.install()
            #expect(app.sessions().map(\.pid) == [43])
        }
    }

    @Test func installPreservesUnrecognizedScript() throws {
        try withHome { app in
            try fm.createDirectory(at: app.supportURL, withIntermediateDirectories: true)
            let other = Data("#!/bin/sh\necho custom".utf8)
            try other.write(to: app.scriptURL)
            #expect(throws: ClaudeIntegration.Failure.self) { try app.install() }
            #expect(try Data(contentsOf: app.scriptURL) == other)
            #expect(!fm.fileExists(atPath: app.settingsURL.path))
        }
    }
}
