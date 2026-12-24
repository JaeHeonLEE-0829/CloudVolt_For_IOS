import Foundation
import Testing
@testable import VaultArchiveNative

/// 시험 자료는 7-Zip 26으로 직접 만들었다. 비밀번호는 시험 전용이다.
private let password = "vault-테스트"

private func fixture(_ name: String) throws -> URL {
    try #require(Bundle.module.url(forResource: "Fixtures", withExtension: nil)).appendingPathComponent(name)
}

private func withDirectory<T>(_ body: (URL) throws -> T) throws -> T {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    return try body(directory)
}

private func expectEmpty(_ directory: URL) throws {
    let names = try FileManager.default.contentsOfDirectory(atPath: directory.path)
    #expect(names.isEmpty)
}

private func extract(
    _ url: URL,
    password: String? = nil,
    to directory: URL,
    limit: Int64 = 1 << 24,
    isCancelled: @escaping @Sendable () -> Bool = { false }
) throws {
    try NativeArchive.extract(
        url, password: password, to: directory, limit: limit, progress: { _ in }, isCancelled: isCancelled
    )
}

@Test(arguments: ["plain.7z", "content.7z", "header.7z", "lzma.7z", "split.7z.001"])
func extractsEveryFile(name: String) throws {
    let password = name == "plain.7z" ? nil : password
    let entries = try NativeArchive.entries(of: fixture(name), password: password)
    #expect(Set(entries.map(\.path)) == ["폴더", "폴더/한글 이름.txt", "text.txt", "noise.bin", "empty.txt", "emptydir"])
    #expect(Set(entries.filter(\.isDirectory).map(\.path)) == ["폴더", "emptydir"])
    #expect(entries.allSatisfy { $0.isEncrypted == (password != nil && $0.size > 0) })
    try withDirectory { directory in
        try extract(fixture(name), password: password, to: directory)
        for file in ["text.txt", "noise.bin"] {
            #expect(try Data(contentsOf: directory.appendingPathComponent(file)) == Data(contentsOf: fixture(file)))
        }
        let korean = try String(contentsOf: directory.appendingPathComponent("폴더/한글 이름.txt"), encoding: .utf8)
        #expect(korean == "안녕하세요 압축 시험이에요\n")
        #expect(try Data(contentsOf: directory.appendingPathComponent("empty.txt")).isEmpty)
    }
}

@Test(arguments: ["BCJ", "BCJ2", "ARM", "ARMT", "ARM64", "Delta", "lclp"])
func undoesFilters(name: String) throws {
    try withDirectory { directory in
        try extract(fixture(name + ".7z"), to: directory)
        for file in try FileManager.default.contentsOfDirectory(atPath: directory.path) {
            #expect(try Data(contentsOf: directory.appendingPathComponent(file)) == Data(contentsOf: fixture(file)))
        }
    }
}

@Test func reportsPasswordProblems() throws {
    #expect(throws: NativeArchiveError.needsPassword) { try NativeArchive.entries(of: fixture("header.7z"), password: nil) }
    #expect(throws: NativeArchiveError.needsPassword) { try NativeArchive.entries(of: fixture("header.7z"), password: "") }
    #expect(throws: NativeArchiveError.wrongPassword) { try NativeArchive.entries(of: fixture("header.7z"), password: "x") }
    try withDirectory { directory in
        for name in ["content.7z", "lzma.7z"] {
            #expect(throws: NativeArchiveError.needsPassword) { try extract(fixture(name), to: directory) }
            try expectEmpty(directory)
        }
        #expect(throws: NativeArchiveError.wrongPassword) {
            try extract(fixture("content.7z"), password: "x", to: directory)
        }
    }
}

@Test func stopsBeforeWritingTooMuchOrWhenCancelled() throws {
    try withDirectory { directory in
        #expect(throws: NativeArchiveError.outOfSpace) { try extract(fixture("plain.7z"), to: directory, limit: 1_000) }
        #expect(throws: NativeArchiveError.cancelled) {
            try extract(fixture("plain.7z"), to: directory, isCancelled: { true })
        }
        try expectEmpty(directory)
        #expect(throws: NativeArchiveError.unsupported) { try extract(fixture("ppmd.7z"), to: directory) }
        #expect(throws: NativeArchiveError.unsupported) { try extract(fixture("noise.bin"), to: directory) }
    }
}

@Test func findsMissingVolumes() throws {
    try withDirectory { directory in
        for part in ["split.7z.001", "split.7z.003"] {
            try FileManager.default.copyItem(at: fixture(part), to: directory.appendingPathComponent(part))
        }
        #expect(throws: NativeArchiveError.missingVolume) {
            try NativeArchive.entries(of: directory.appendingPathComponent("split.7z.001"), password: password)
        }
    }
}

@Test(arguments: ["../밖.txt", "/etc/x", "a/../../x", "..\\x", "C:\\x", "a\0b", "", "."])
func rejectsUnsafePaths(path: String) {
    #expect(throws: NativeArchiveError.corrupt) { try SevenZipExtractor.safeComponents(path) }
}

@Test func neverWritesThroughLinks() throws {
    try withDirectory { directory in
        let outside = directory.appendingPathComponent("outside")
        let target = directory.appendingPathComponent("target")
        for url in [outside, target] { try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true) }
        try FileManager.default.createSymbolicLink(at: target.appendingPathComponent("폴더"), withDestinationURL: outside)
        #expect(throws: NativeArchiveError.corrupt) { try extract(fixture("plain.7z"), to: target) }
        try expectEmpty(outside)
    }
}

private func headerRange(_ bytes: [UInt8]) -> Range<Int> {
    func number(_ offset: Int) -> Int { bytes[offset ..< offset + 8].reversed().reduce(0) { $0 << 8 | Int($1) } }
    return 32 + number(12) ..< 32 + number(12) + number(20)
}

private func repairChecksums(_ bytes: inout [UInt8]) {
    for (offset, range) in [(28, headerRange(bytes)), (8, 12 ..< 32)] {
        let value = CRC32.checksum(Array(bytes[range]))
        for index in 0 ..< 4 { bytes[offset + index] = UInt8(truncatingIfNeeded: value >> UInt32(8 * index)) }
    }
}

/// Data.write는 Linux에서 매번 fsync를 해서 느리다.
private func save(_ bytes: [UInt8], to url: URL) throws {
    _ = FileManager.default.createFile(atPath: url.path, contents: nil)
    let handle = try FileHandle(forWritingTo: url)
    try handle.write(contentsOf: bytes)
    try handle.close()
}

/// 압축하지 않은 머리글을 고쳐, 만들기 도구가 거부하는 악성 파일을 만든다.
private func patched(_ old: [UInt8], _ new: [UInt8]) throws -> [UInt8] {
    var bytes = try [UInt8](Data(contentsOf: fixture("copy.7z")))
    let header = headerRange(bytes)
    let match = header.first { bytes[$0...].starts(with: old) }
    let start = try #require(match)
    bytes.replaceSubrange(start ..< start + new.count, with: new)
    repairChecksums(&bytes)
    return bytes
}

@Test func writesNothingForEscapingPath() throws {
    func utf16(_ text: String) -> [UInt8] { text.utf16.flatMap { [UInt8($0 & 0xFF), UInt8($0 >> 8)] } }
    try withDirectory { directory in
        let url = directory.appendingPathComponent("x.7z")
        try save(patched(utf16("text.txt"), utf16("../t.txt")), to: url)
        #expect(throws: NativeArchiveError.corrupt) { try extract(url, to: directory.appendingPathComponent("out")) }
        let names = try FileManager.default.contentsOfDirectory(atPath: directory.path)
        #expect(names == ["x.7z"])
    }
}

@Test func skipsSymbolicLinks() throws {
    let link: [UInt8] = [0x20, 0x80, 0xFF, 0xA1]
    let property: [UInt8] = [0x15, 26, 1, 0]
    try withDirectory { directory in
        let url = directory.appendingPathComponent("x.7z")
        try save(patched(property, property + Array(repeatElement(link, count: 6).joined())), to: url)
        let entries = try NativeArchive.entries(of: url, password: nil)
        #expect(entries.count(where: \.isSymlink) == 6)
        let out = directory.appendingPathComponent("out")
        try extract(url, to: out)
        try expectEmpty(out)
    }
}

private struct Generator: RandomNumberGenerator {
    var state: UInt64
    mutating func next() -> UInt64 {
        state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
        return state ^ state >> 29
    }
}

/// 바이트를 뒤집거나 자르고, 검사값을 다시 맞춰 머리글 해석기 깊은 곳까지 들어가게 한다. 충돌만 없으면 된다.
@Test(arguments: ["plain", "BCJ", "BCJ2", "ARM64", "Delta", "lclp", "copy"])
func survivesDamagedFiles(name: String) throws {
    let rounds = Int(ProcessInfo.processInfo.environment["FUZZ_ROUNDS"] ?? "") ?? 40
    let original = try [UInt8](Data(contentsOf: fixture(name + ".7z")))
    let header = headerRange(original)
    var generator = Generator(state: 1)
    try withDirectory { directory in
        let url = directory.appendingPathComponent("x.7z")
        for round in 0 ..< rounds {
            var bytes = original
            let range = round % 2 == 0 ? header : 32 ..< bytes.count
            for _ in 0 ..< Int.random(in: 1 ... 4, using: &generator) {
                bytes[Int.random(in: range, using: &generator)] = UInt8.random(in: 0 ... 255, using: &generator)
            }
            repairChecksums(&bytes)
            if round % 10 == 9 { bytes.removeLast(Int.random(in: 1 ..< bytes.count, using: &generator)) }
            try save(bytes, to: url)
            let target = directory.appendingPathComponent("out")
            do { try extract(url, to: target) } catch is NativeArchiveError {} catch is POSIXError {}
            try? FileManager.default.removeItem(at: target)
        }
    }
}
