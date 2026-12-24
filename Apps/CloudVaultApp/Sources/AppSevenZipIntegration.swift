import Foundation
import os
import VaultArchiveNative
import VaultCore
import VaultUI

/// 받아 둔 7z 압축 파일입니다.
///
/// 비밀번호가 맞는지는 풀어 봐야 알 수 있어, 확인하며 푼 파일을 그대로 두었다가 올릴 사본으로 옮깁니다.
struct SevenZipFile: Sendable {
    let fileURL: URL
    /// 다 푼 파일을 두는 폴더입니다. 받은 압축 파일과 함께 지워집니다.
    let outputDirectory: URL

    /// 파일 이름까지 잠겨 있으면 비밀번호를 물을 수 있게 잠긴 항목 하나를 돌려줍니다.
    func entries(password: String?) throws -> [ArchiveEntrySummary] {
        do {
            return try NativeArchive.entries(of: fileURL, password: password).map { entry in
                ArchiveEntrySummary(
                    path: entry.path,
                    isDirectory: entry.isDirectory,
                    uncompressedSize: entry.size,
                    isSymlink: entry.isSymlink,
                    isEncrypted: entry.isEncrypted
                )
            }
        } catch NativeArchiveError.needsPassword {
            return [ArchiveEntrySummary(path: "이름까지 잠긴 압축 파일", uncompressedSize: 1, isEncrypted: true)]
        }
    }

    func unlock(password: String) throws -> Bool {
        do {
            try extract(password: password)
            return true
        } catch NativeArchiveError.wrongPassword {
            return false
        }
    }

    /// 전부 풉니다. 이미 풀었으면 아무 일도 하지 않습니다.
    func extract(password: String?, progress: @escaping @Sendable (Int64) -> Void = { _ in }) throws {
        let fileManager = FileManager.default
        guard !fileManager.fileExists(atPath: outputDirectory.path) else { return }
        let partial = outputDirectory.appendingPathExtension("partial")
        try? fileManager.removeItem(at: partial)
        try fileManager.createDirectory(at: partial, withIntermediateDirectories: true)
        let available = AppServiceIntegration.availableTemporaryByteCount() ?? .max
        do {
            try NativeArchive.extract(
                fileURL,
                password: password,
                to: partial,
                limit: min(
                    ArchiveExtractLimits.expandedByteCount,
                    max(0, available - ArchiveExtractLimits.freeSpaceMarginByteCount)
                ),
                progress: progress,
                isCancelled: { Task.isCancelled }
            )
            try fileManager.moveItem(at: partial, to: outputDirectory)
        } catch {
            try? fileManager.removeItem(at: partial)
            throw error
        }
    }

    /// 계획에 든 파일을 올릴 사본으로 옮깁니다. 실패하면 만든 사본을 모두 지웁니다.
    func stage(
        plan: ArchiveExtractPlan,
        in directory: URL,
        password: String?,
        progress: @escaping ArchiveExtractActions.ProgressHandler
    ) throws -> [String: StagedUploadFile] {
        let total = Double(max(1, plan.totalExpandedBytes))
        let reported = OSAllocatedUnfairLock(initialState: 0.0)
        try extract(password: password) { bytes in
            let fraction = Double(bytes) / total
            let isDue = reported.withLock { last in
                guard fraction - last >= 0.01 else { return false }
                last = fraction
                return true
            }
            if isDue {
                Task { await progress(ArchiveExtractProgress(step: .extracting, fraction: fraction)) }
            }
        }
        var staged: [String: StagedUploadFile] = [:]
        do {
            for target in plan.entries where target.action != .skip && !target.isDirectory {
                staged[target.outputPath] = try StagedUploadFile.stage(
                    outputDirectory.appendingPathComponent(target.originalPath),
                    name: (target.outputPath as NSString).lastPathComponent,
                    in: directory,
                    move: true
                )
            }
            // 옮긴 파일은 더 없으므로 다시 풀 때는 처음부터 풉니다.
            try? FileManager.default.removeItem(at: outputDirectory)
        } catch {
            StagedUploadFile.remove(staged.values, in: directory)
            try? FileManager.default.removeItem(at: outputDirectory)
            throw error
        }
        return staged
    }

    static func message(for error: NativeArchiveError) -> String {
        switch error {
        case .needsPassword:
            "비밀번호가 필요한 압축 파일이에요. 화면을 닫고 다시 열어 비밀번호를 입력해 주세요."
        case .wrongPassword:
            "비밀번호가 다른 파일이 섞여 있거나 압축 파일이 손상돼서 풀 수 없어요."
        case .unsupported:
            "아직 지원하지 않는 방식으로 만든 7z 압축 파일이라 풀 수 없어요."
        case .corrupt, .cancelled:
            "압축 파일이 손상돼서 풀 수 없어요."
        case .missingVolume:
            "여러 개로 나뉜 7z 압축 파일은 아직 풀 수 없어요."
        case .outOfSpace:
            "풀면 2GB보다 커지거나 기기 저장 공간이 부족해서 풀 수 없어요."
        }
    }
}
