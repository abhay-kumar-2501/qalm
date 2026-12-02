import Foundation
import Testing

/// Every setting key name is spelled out in exactly one source file, so two definitions can never
/// drift apart in type or default. A key two targets need lives in `SharedSettingKeys.swift`.
@Suite struct SettingKeyUniquenessTests {
    private static var sourcesDirectory: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources")
    }

    /// Key name to the files that define it.
    static func definitions(in directory: URL) -> [String: Set<String>] {
        let pattern = try! NSRegularExpression(pattern: #"SettingKey(?:<[^\n(]*?>)?\(\s*"([A-Za-z0-9_.\-]+)""#)
        var found: [String: Set<String>] = [:]
        let files = FileManager.default.enumerator(at: directory, includingPropertiesForKeys: nil)
        while let url = files?.nextObject() as? URL {
            guard url.pathExtension == "swift", let text = try? String(contentsOf: url, encoding: .utf8) else { continue }
            let ns = text as NSString
            for match in pattern.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
                found[ns.substring(with: match.range(at: 1)), default: []].insert(url.lastPathComponent)
            }
        }
        return found
    }

    @Test func eachKeyIsDefinedInOneFile() {
        let found = Self.definitions(in: Self.sourcesDirectory)
        #expect(found.count > 50, "the scan found too few keys; did the pattern break?")
        let repeated = found.filter { $0.value.count > 1 }.mapValues { $0.sorted() }
        #expect(repeated.isEmpty, "keys defined in more than one file: \(repeated)")
        #expect(found["claude.model"] == ["SharedSettingKeys.swift"])
        #expect(found["claude.copyFallback"] == ["SharedSettingKeys.swift"])
    }

    @Test func theScanSeesGenericAndInferredForms() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("qalm-keys-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        try #"let a = SettingKey<Set<String>>("x.set", default: [])"#.write(to: dir.appendingPathComponent("A.swift"), atomically: true, encoding: .utf8)
        try #"let b = SettingKey("x.set", default: true); let c = SettingKey<[String: Int]>("x.map", default: [:])"#
            .write(to: dir.appendingPathComponent("B.swift"), atomically: true, encoding: .utf8)
        let found = Self.definitions(in: dir)
        #expect(found["x.set"] == ["A.swift", "B.swift"])
        #expect(found["x.map"] == ["B.swift"])
    }
}
