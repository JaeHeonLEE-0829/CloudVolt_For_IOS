import Foundation
import UIKit
import VaultCore

/// 진단 리포트와 새 버전 확인을 분리한 확장입니다(이슈 #6·#7).
extension AppSafetyIntegration {
    func makeDiagnosticReport() async -> String {
        let shortVersion = Bundle.main.object(
            forInfoDictionaryKey: "CFBundleShortVersionString"
        ) as? String ?? "알 수 없음"
        let buildVersion = Bundle.main.object(
            forInfoDictionaryKey: "CFBundleVersion"
        ) as? String ?? "알 수 없음"
        let indexState = services.cachedNameIndex == nil
            ? "아직 불러오지 않음"
            : "연결됨"
        let logLines = await AppActivityLog.store.recentLines(limit: 200)
        var extraLines = ["기기: \(UIDevice.current.model)"]
        extraLines.append(contentsOf: AppDiagnosticsEnvironment.reportLines())
        if logLines.isEmpty {
            extraLines.append("활동 로그: 아직 기록이 없어요")
        } else {
            extraLines.append("최근 활동 로그 \(logLines.count)줄:")
            extraLines.append(contentsOf: logLines)
        }
        return DiagnosticReportBuilder().makeReport(
            appVersion: "\(shortVersion) (\(buildVersion))",
            osVersion: ProcessInfo.processInfo.operatingSystemVersionString,
            indexState: indexState,
            transferSummary: "공유 업로드 대기 \(pendingShareCount)개",
            extraLines: extraLines
        )
    }

    /// 최신 GitHub 릴리즈와 비교해 새 버전 안내 문구를 만듭니다(이슈 #6).
    ///
    /// 계정 정보 없이 공개 릴리즈만 읽고, 하루 한 번까지만
    /// 네트워크를 씁니다. 실패하면 조용히 안내 문구로 알립니다.
    /// 앱이 직접 내려받아 설치하지는 않습니다.
    func checkForUpdate() async -> String {
        let currentText = Bundle.main.object(
            forInfoDictionaryKey: "CFBundleShortVersionString"
        ) as? String
        let current = currentText.flatMap { AppVersion(parsing: $0) }
        let policy = UpdateCheckPolicy()
        let lastChecked = defaults.object(
            forKey: DefaultsKey.lastUpdateCheckAt
        ) as? Date
        var latest: LatestReleaseInfo?
        if policy.shouldCheck(lastCheckedAt: lastChecked) {
            latest = await Self.fetchLatestRelease()
            defaults.set(Date(), forKey: DefaultsKey.lastUpdateCheckAt)
            if let latest {
                defaults.set(
                    latest.tagName,
                    forKey: DefaultsKey.lastKnownReleaseTag
                )
            }
        } else if let tag = defaults.string(
            forKey: DefaultsKey.lastKnownReleaseTag
        ), let version = AppVersion(parsing: tag) {
            latest = LatestReleaseInfo(version: version, tagName: tag)
        }
        switch policy.evaluate(currentVersion: current, latest: latest) {
        case let .updateAvailable(release):
            AppActivityLog.log(
                category: .app,
                message: "새 버전 있음: \(release.tagName)"
            )
            return "새 버전 \(release.tagName)이 있어요. AltStore 같은 서명 도구로 업데이트해 주세요."
        case .upToDate:
            return "지금 버전이 최신이에요."
        case .unknown:
            return "아직 공개 릴리즈가 없거나 새 버전을 확인하지 못했어요."
        }
    }

    static func fetchLatestRelease() async -> LatestReleaseInfo? {
        guard let url = URL(
            string: "https://api.github.com/repos/"
                + "JaeHeonLEE-0829/CloudVolt_For_IOS/releases/latest"
        ) else {
            return nil
        }
        var request = URLRequest(url: url)
        request.setValue("CloudVault-iOS", forHTTPHeaderField: "User-Agent")
        request.timeoutInterval = 15
        guard let (data, response) = try? await URLSession.shared.data(
                  for: request
              ),
              let http = response as? HTTPURLResponse,
              http.statusCode == 200
        else {
            return nil
        }
        return LatestReleaseInfo.parseGitHubReleaseJSON(data)
    }
}
