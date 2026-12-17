import Foundation
import Observation
import SwiftUI
import VaultCore

/// 갑자기 생긴 문제에 앱이 스스로 대처한 상태입니다.
///
/// 켜자마자 꺼지는 일이 되풀이되면 꺼지게 할 만한 자동 작업을 쉬고 켭니다(안전 모드).
@MainActor
@Observable
final class AppRecovery {
    static let shared = AppRecovery()

    private(set) var isSafeMode = false
    /// 저절로 고친 것이 있을 때 한 번 보여 줄 안내입니다.
    private(set) var notice: String?

    private static let startsKey = "recovery.recentStarts"
    private static let damagedIndexKey = "recovery.nameIndexDamaged"

    /// 앱이 켜질 때 가장 먼저 부릅니다.
    func begin() {
        let previous = UserDefaults.standard.array(forKey: Self.startsKey) as? [Double] ?? []
        let starts = LaunchGuard.recording(Date().timeIntervalSince1970, after: previous)
        UserDefaults.standard.set(starts, forKey: Self.startsKey)
        isSafeMode = LaunchGuard.needsSafeMode(starts)
        if isSafeMode {
            AppActivityLog.log(category: .app, level: .warning, message: "연달아 꺼져 안전 모드로 켬")
        }
        Task {
            try? await Task.sleep(for: .seconds(LaunchGuard.stableSeconds))
            markStable()
        }
    }

    /// 잘 켜졌으므로 다음 시작은 새로 셉니다.
    func markStable() {
        UserDefaults.standard.removeObject(forKey: Self.startsKey)
    }

    func leaveSafeMode() {
        isSafeMode = false
        AppActivityLog.log(category: .app, message: "안전 모드 끝냄")
    }

    func report(_ text: String) {
        notice = [notice, text].compactMap(\.self).joined(separator: "\n\n")
        AppActivityLog.log(category: .app, level: .warning, message: "자동 복구: \(text)")
    }

    func dismissNotice() {
        notice = nil
    }

    // MARK: - 이름 색인

    /// 쓰는 중인 파일은 지울 수 없어, 깨진 색인은 다음에 켤 때 새로 만듭니다.
    func markIndexDamaged() {
        UserDefaults.standard.set(true, forKey: Self.damagedIndexKey)
        AppActivityLog.log(category: .index, level: .error, message: "이름 색인 파일이 깨짐, 다음에 켤 때 다시 만듦")
    }

    /// 깨진 색인 파일을 지웁니다. 색인은 Drive에서 다시 만들 수 있습니다.
    func removeIndexIfDamaged(at url: URL) {
        let header = (try? FileHandle(forReadingFrom: url)).flatMap { handle in
            defer { try? handle.close() }
            return try? handle.read(upToCount: 16)
        }
        let isFlagged = UserDefaults.standard.bool(forKey: Self.damagedIndexKey)
        let isBroken = header.map { checkStateFileHealth(name: url.lastPathComponent, data: $0) == .bad } ?? false
        guard isFlagged || isBroken else {
            return
        }
        for suffix in ["", "-wal", "-shm"] {
            try? FileManager.default.removeItem(atPath: url.path + suffix)
        }
        UserDefaults.standard.removeObject(forKey: Self.damagedIndexKey)
        report("검색 색인이 깨져 있어 다시 만들고 있어요. 다 만들 때까지 검색 결과가 빠질 수 있어요.")
    }
}

/// 안전 모드 안내입니다.
struct SafeModeBanner: View {
    let onLeave: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Label("안전 모드로 켰어요", systemImage: "lifepreserver")
                .font(.subheadline.bold())
            Text("앱이 연달아 꺼져서 전송, 미리보기, 검색 색인을 쉬고 있어요. 보관함의 파일은 그대로 있어요.")
                .font(.footnote)
            Button("원래대로 켜기", action: onLeave)
                .font(.subheadline.bold())
        }
        .padding(14)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16))
        .padding(.horizontal, 16)
    }
}
