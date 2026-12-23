import Foundation
import SwiftCardanoCore
import Testing

@testable import SwiftCardanoChain

@Suite("Reference scripts read by hash")
struct ReferenceScriptsTests {
    /// Counts the reads, and how many were under way at once.
    private actor Source {
        struct Failure: Error {}
        private(set) var reads: [String: Int] = [:]
        private(set) var most = 0
        private var now = 0
        var broken: Set<String> = []

        func breaks(_ hashes: Set<String>) { broken = hashes }

        func read(_ hash: String) async throws -> ScriptType {
            reads[hash, default: 0] += 1
            now += 1
            most = max(most, now)
            defer { now -= 1 }
            try await Task.sleep(for: .milliseconds(5))
            if broken.contains(hash) { throw Failure() }
            return .plutusV3Script(PlutusV3Script(data: Data(hash.utf8)))
        }
    }

    @Test("Each script is read once, several at a time, and kept")
    func readOnce() async throws {
        let source = Source()
        let scripts = ReferenceScripts()
        let hashes = (0..<40).map { "script\($0)" }
        let found = try await scripts.read(hashes + hashes) { try await source.read($0) }
        #expect(found.count == 40)
        #expect(found["script7"] == .plutusV3Script(PlutusV3Script(data: Data("script7".utf8))))
        _ = try await scripts.read(hashes) { try await source.read($0) }
        #expect(await source.reads.values.allSatisfy { $0 == 1 })
        let most = await source.most
        #expect(most > 1 && most <= ReferenceScripts.workers)
    }

    @Test("A read that fails throws, and is tried again next time")
    func failure() async throws {
        let source = Source()
        let scripts = ReferenceScripts()
        await source.breaks(["bad"])
        await #expect(throws: Source.Failure.self) {
            _ = try await scripts.read(["bad"]) { try await source.read($0) }
        }
        await source.breaks([])
        #expect(try await scripts.read(["bad"]) { try await source.read($0) }.count == 1)
    }
}
