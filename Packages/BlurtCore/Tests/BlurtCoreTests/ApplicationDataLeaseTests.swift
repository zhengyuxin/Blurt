import Foundation
import Testing
@testable import BlurtCore

@Suite("Application data ownership")
struct ApplicationDataLeaseTests {
    @Test func twoInstancesCannotWriteTheSameDataDirectory() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        var first: ApplicationDataLease? = try ApplicationDataLease(directory: directory)
        #expect(first != nil)
        #expect(throws: ApplicationDataLeaseError.busy) {
            _ = try ApplicationDataLease(directory: directory)
        }
        first = nil
        let second = try ApplicationDataLease(directory: directory)
        withExtendedLifetime(second) {}
    }

    @Test func linkedLockFilesAreNotFollowed() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let other = directory.appendingPathComponent("unrelated")
        try Data("unchanged".utf8).write(to: other)
        try FileManager.default.createSymbolicLink(
            at: directory.appendingPathComponent(".blurt-data.lock"), withDestinationURL: other
        )
        #expect(throws: ApplicationDataLeaseError.unavailable) {
            _ = try ApplicationDataLease(directory: directory)
        }
        #expect(try String(contentsOf: other, encoding: .utf8) == "unchanged")
    }

    @Test func localBuildReusesAnExistingContainerWithoutCopyingData() throws {
        let container = URL(fileURLWithPath: "/fixture/container")
        let local = URL(fileURLWithPath: "/fixture/local")
        #expect(try LocalDataLocation.resolve(
            container: container, local: local, exists: { $0 == container }, hasData: { $0 == container }
        ) == container)
        #expect(try LocalDataLocation.resolve(
            container: container, local: local, exists: { _ in false }, hasData: { _ in false }
        ) == local)
        #expect(throws: ApplicationDataLeaseError.conflictingLocations) {
            try LocalDataLocation.resolve(
                container: container, local: local, exists: { _ in true }, hasData: { _ in true }
            )
        }
    }
}
