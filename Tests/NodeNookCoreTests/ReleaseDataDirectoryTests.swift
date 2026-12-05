import Darwin
import Foundation
import Testing
@testable import NodeNookCore

struct ReleaseDataDirectoryTests {
    private func home() throws -> URL {
        let url = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
            .appendingPathComponent("nn-home-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        return url
    }

    @Test func independentDirectoryPersistsAndRejectsSecondWriter() throws {
        let home = try home()
        defer { try? FileManager.default.removeItem(at: home) }
        let old = home.appendingPathComponent(".local")
        try Data("preserve".utf8).write(to: old)
        let expected = home.appendingPathComponent("Library/Application Support/NodeNookPublic", isDirectory: true)
        do {
            let first = try ReleaseDataDirectory.open(in: home)
            #expect(first.url.path == expected.path)
            let path = first.url.appendingPathComponent("fixture.json")
            try Data("persisted".utf8).write(to: path)
            #expect(throws: NodeNookError.self) { try ReleaseDataDirectory.open(in: home) }
            withExtendedLifetime(first) {}
        }
        let second = try ReleaseDataDirectory.open(in: home)
        #expect(try String(contentsOf: second.url.appendingPathComponent("fixture.json"), encoding: .utf8) == "persisted")
        #expect(try String(contentsOf: old, encoding: .utf8) == "preserve")
    }

    @Test func rejectsSymbolicLinkAndInsecureExistingDirectoryWithoutRepairingIt() throws {
        let home = try home()
        defer { try? FileManager.default.removeItem(at: home) }
        let library = home.appendingPathComponent("Library")
        let substitute = home.appendingPathComponent("other")
        try FileManager.default.createDirectory(at: substitute, withIntermediateDirectories: false)
        try FileManager.default.createSymbolicLink(at: library, withDestinationURL: substitute)
        #expect(throws: NodeNookError.self) { try ReleaseDataDirectory.open(in: home) }
        #expect(!FileManager.default.fileExists(atPath: substitute.appendingPathComponent("Application Support").path))
        try FileManager.default.removeItem(at: library)
        let directory = home.appendingPathComponent("Library/Application Support/NodeNookPublic")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try #require(chmod(directory.path, 0o755) == 0)
        #expect(throws: NodeNookError.self) { try ReleaseDataDirectory.open(in: home) }
        let attrs = try FileManager.default.attributesOfItem(atPath: directory.path)
        #expect((attrs[.posixPermissions] as? NSNumber)?.intValue == 0o755)
    }
}
