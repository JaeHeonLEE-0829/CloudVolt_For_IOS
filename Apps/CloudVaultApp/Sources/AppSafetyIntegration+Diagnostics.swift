import Foundation
import UIKit
import VaultCore
import VaultMedia

/// 진단 리포트에 넣을 색인과 캐시 상태입니다. 개수와 크기만 읽습니다.
extension AppServiceIntegration {
    func indexDiagnosticText() async -> String {
        guard let cachedNameIndex else {
            return "아직 불러오지 않음"
        }
        let isSyncing = await cachedIndexSynchronizer?.isSyncing ?? false
        return await cachedNameIndex.diagnosticText(isSyncing: isSyncing)
    }

    func cacheDiagnosticLines() async -> [String] {
        let thumbnails = await AppThumbnailCache.shared.diskUsage()
        let playback = try? await playbackCacheStore.status()
        let playbackText = playback.map { "\($0.entryCount)개, \($0.usedText)" } ?? "알 수 없음"
        return [
            "썸네일 캐시: \(thumbnails.count)개, \(PlaybackCacheStatus.formattedByteCount(thumbnails.bytes))",
            "재생 캐시: \(playbackText)",
        ]
    }
}

/// 진단 리포트와 새 버전 확인을 분리한 확장입니다(이슈 #6·#7).
extension AppSafetyIntegration {
    func makeDiagnosticReport() async -> String {
        let buildInfo = AppBuildInfo(infoDictionary: Bundle.main.infoDictionary)
        let indexState = await services.indexDiagnosticText()
        let transferText = await services.cachedTransferEngineBox?.diagnosticText() ?? "아직 불러오지 않음"
        let logLines = await AppActivityLog.store.recentLines(limit: ActivityLogStore.reportLineLimit)
        var extraLines = [
            "만든 시각: \(Date().formatted(.iso8601))",
            "기기: \(UIDevice.current.model)",
        ]
        extraLines.append(contentsOf: AppDiagnosticsEnvironment.reportLines())
        await extraLines.append(contentsOf: services.cacheDiagnosticLines())
        if logLines.isEmpty {
            extraLines.append("활동 로그: 아직 기록이 없어요")
        } else {
            extraLines.append("최근 활동 로그 \(logLines.count)줄:")
            extraLines.append(contentsOf: logLines)
        }
        let transferSummary = "\(transferText), 공유 업로드 대기 \(pendingShareCount)개"
        // 로그가 길면 마스킹에 시간이 걸려 화면 밖에서 만듭니다.
        return await Task.detached { [extraLines] in
            DiagnosticReportBuilder().makeReport(
                appVersion: buildInfo.displayText,
                osVersion: ProcessInfo.processInfo.operatingSystemVersionString,
                indexState: indexState,
                transferSummary: transferSummary,
                extraLines: extraLines
            )
        }.value
    }

    /// 최신 GitHub 릴리즈와 비교해 새 버전 안내 문구를 만듭니다(이슈 #6).
    ///
    /// 계정 정보 없이 공개 릴리즈만 읽고, 하루 한 번까지만
    /// 네트워크를 씁니다. 실패하면 조용히 안내 문구로 알립니다.
    func checkForUpdate() async -> String {
        let policy = UpdateCheckPolicy()
        let lastChecked = defaults.object(
            forKey: DefaultsKey.lastUpdateCheckAt
        ) as? Date
        if policy.shouldCheck(lastCheckedAt: lastChecked), await (try? loadReleases()) == nil {
            return "아직 공개 릴리즈가 없거나 새 버전을 확인하지 못했어요."
        }
        let latestTag = defaults.string(forKey: DefaultsKey.lastKnownReleaseTag)
        let current = AppBuildInfo(infoDictionary: Bundle.main.infoDictionary).releaseNumber
        let latest = latestTag.flatMap { AppReleaseNumber(tag: $0) }
        switch policy.evaluate(current: current, latest: latest) {
        case let .updateAvailable(number):
            AppActivityLog.log(
                category: .app,
                message: "새 버전 있음: \(number)"
            )
            return "새 버전이 있어요: \(number). 버전 고르기에서 설치해 주세요."
        case .upToDate:
            return "지금 버전이 최신이에요."
        case .unknown:
            return "아직 공개 릴리즈가 없거나 새 버전을 확인하지 못했어요."
        }
    }

    /// 설치할 수 있는 버전을 새것부터 읽습니다. 받을 버전 설정에 맞는 맨 위의 것은 하루 한 번 확인의 결과로도 남깁니다.
    func loadReleases() async throws -> [AppRelease] {
        guard let url = URL(
            string: "https://api.github.com/repos/"
                + "JaeHeonLEE-0829/CloudVolt_For_IOS/releases?per_page=50"
        ) else {
            throw AppSafetyError.releasesUnavailable
        }
        var request = URLRequest(url: url)
        request.setValue("CloudVault-iOS", forHTTPHeaderField: "User-Agent")
        request.timeoutInterval = 15
        guard let (data, response) = try? await URLSession.shared.data(
                  for: request
              ),
              let http = response as? HTTPURLResponse,
              http.statusCode == 200,
              let releases = AppRelease.parseGitHubReleases(data, includesTestReleases: true)
        else {
            throw AppSafetyError.releasesUnavailable
        }
        defaults.set(Date(), forKey: DefaultsKey.lastUpdateCheckAt)
        // 기다리는 동안 받을 버전을 바꿨을 수 있어 응답을 받은 뒤의 설정을 씁니다.
        let followed = releases.first { settings.receivesTestReleases || !$0.isTest }
        defaults.set(followed?.tagName, forKey: DefaultsKey.lastKnownReleaseTag)
        return releases
    }

    /// 지금 상태를 백업한 뒤에만 SideStore로 설치를 넘깁니다.
    /// SideStore를 열 수 없으면 릴리스 페이지를 열고 `false`를 돌려줍니다.
    func installRelease(_ release: AppRelease) async throws -> Bool {
        // 백업 이유를 새로 만들면 옛 버전이 그 백업을 읽지 못해 수동 백업으로 남깁니다.
        _ = try createSnapshot()
        AppActivityLog.log(category: .app, message: "SideStore로 설치: \(release.number)")
        if let url = release.sideStoreURL, await UIApplication.shared.open(url) {
            return true
        }
        _ = await UIApplication.shared.open(release.pageURL)
        return false
    }
}
