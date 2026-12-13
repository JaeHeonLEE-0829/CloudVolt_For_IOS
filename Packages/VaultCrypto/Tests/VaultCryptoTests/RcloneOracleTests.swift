// swiftlint:disable function_body_length
// 오라클 양방향 대조 절차를 한 테스트에 순서대로 담습니다.
import Foundation
@testable import VaultCrypto
import XCTest

/// 실제 rclone CLI와의 양방향 바이트 대조 테스트입니다.
/// rclone이 없는 환경(macOS CI 등)에서는 skip됩니다. 더미 비밀번호만 사용합니다.
final class RcloneOracleTests: XCTestCase {
    private let password = "test-password-1234"
    private let password2 = "test-salt-123456"

    private func rclonePath() -> String? {
        let candidates = ["/usr/bin/rclone", "/usr/local/bin/rclone", "/opt/homebrew/bin/rclone"]
        for candidate in candidates where FileManager.default.isExecutableFile(atPath: candidate) {
            return candidate
        }
        if let path = ProcessInfo.processInfo.environment["PATH"] {
            for directory in path.split(separator: ":") {
                let candidate = "\(directory)/rclone"
                if FileManager.default.isExecutableFile(atPath: candidate) { return candidate }
            }
        }
        return nil
    }

    @discardableResult
    private func run(_ executable: String, _ arguments: [String], configPath: String) throws -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        var environment = ProcessInfo.processInfo.environment
        environment["RCLONE_CONFIG"] = configPath
        process.environment = environment
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        try process.run()
        process.waitUntilExit()
        let output = String(data: pipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
        guard process.terminationStatus == 0 else {
            throw NSError(
                domain: "RcloneOracle",
                code: Int(process.terminationStatus),
                userInfo: [NSLocalizedDescriptionKey: output]
            )
        }
        return output
    }

    func testBidirectionalOracleCompatibility() throws {
        guard let rclone = rclonePath() else {
            throw XCTSkip("rclone CLI가 없어 오라클 테스트를 건너뜁니다.")
        }
        let fileManager = FileManager.default
        let root = fileManager.temporaryDirectory
            .appendingPathComponent("vaultcrypto-oracle-\(UUID().uuidString)")
        let underlying = root.appendingPathComponent("underlying")
        let plainDir = root.appendingPathComponent("plain")
        let restoredDir = root.appendingPathComponent("restored")
        try fileManager.createDirectory(at: underlying, withIntermediateDirectories: true)
        try fileManager.createDirectory(at: plainDir, withIntermediateDirectories: true)
        defer { try? fileManager.removeItem(at: root) }

        let configPath = root.appendingPathComponent("rclone.conf").path
        let config = try """
        [local]
        type = local
        [crypttest]
        type = crypt
        remote = local:\(underlying.path)
        filename_encryption = standard
        directory_name_encryption = true
        password = \(RcloneObscure.obscure(password))
        password2 = \(RcloneObscure.obscure(password2))
        """
        try config.write(toFile: configPath, atomically: true, encoding: .utf8)

        let crypt = VaultCrypt(password: password, password2: password2)
        let samples: [(name: String, data: Data)] = [
            ("한글 파일.txt", Data("hello vault".utf8)),
            ("empty.bin", Data()),
            ("one.bin", Data([0xAB])),
            ("boundary.bin", Data((0 ..< 65_537).map { UInt8($0 % 251) })),
            ("이모지😀.bin", Data((0 ..< 200_000).map { UInt8(($0 * 3) % 251) })),
        ]

        // Swift 암호화 → rclone 복호화
        for sample in samples {
            let encryptedName = try crypt.encryptName(sample.name)
            try crypt.encrypt(sample.data).write(to: underlying.appendingPathComponent(encryptedName))
        }
        try run(rclone, ["copy", "crypttest:", restoredDir.path], configPath: configPath)
        for sample in samples {
            let restored = try Data(contentsOf: restoredDir.appendingPathComponent(sample.name))
            XCTAssertEqual(restored, sample.data, "Swift→rclone \(sample.name)")
        }

        // rclone 암호화 → Swift 복호화
        for item in try fileManager.contentsOfDirectory(atPath: underlying.path) {
            try fileManager.removeItem(at: underlying.appendingPathComponent(item))
        }
        for sample in samples {
            try sample.data.write(to: plainDir.appendingPathComponent(sample.name))
        }
        try run(rclone, ["copy", plainDir.path, "crypttest:"], configPath: configPath)
        let encryptedNames = try fileManager.contentsOfDirectory(atPath: underlying.path)
        XCTAssertEqual(encryptedNames.count, samples.count)
        for encryptedName in encryptedNames {
            let plainName = try crypt.decryptName(encryptedName)
            let sample = try XCTUnwrap(samples.first { $0.name == plainName })
            let cipher = try Data(contentsOf: underlying.appendingPathComponent(encryptedName))
            XCTAssertEqual(try crypt.decrypt(cipher), sample.data, "rclone→Swift \(plainName)")
            // Range Seek 대조
            if sample.data.count > 70_000 {
                let slice = try crypt.decryptRange(cipher, plainOffset: 65_530, plainLength: 20)
                XCTAssertEqual(slice, sample.data.subdata(in: 65_530 ..< 65_550))
            }
        }

        // rclone obscure 명령 결과 대조
        let obscured = try run(rclone, ["obscure", "oracle-obscure-test"], configPath: configPath)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        XCTAssertEqual(try RcloneObscure.reveal(obscured), "oracle-obscure-test")
    }
}

// swiftlint:enable function_body_length
