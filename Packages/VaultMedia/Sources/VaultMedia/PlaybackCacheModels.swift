import Foundation
import VaultCore

/// 재생 캐시 설정입니다. 상한(5/10/20/50GB/무제한)과 만료(1시간/1일/7일)
/// 선택지는 VaultCore의 `PlaybackCacheCapacity`/`PlaybackCacheExpiry`를
/// 재사용합니다. 기본값은 설정 화면과 같은 10GB·1일입니다.
public struct PlaybackCacheSettings: Codable, Equatable, Sendable {
    public var capacity: PlaybackCacheCapacity
    public var expiry: PlaybackCacheExpiry

    public init(
        capacity: PlaybackCacheCapacity = .gigabytes10,
        expiry: PlaybackCacheExpiry = .day
    ) {
        self.capacity = capacity
        self.expiry = expiry
    }

    public static let `default` = PlaybackCacheSettings()
}

/// 설정 화면에 표시할 재생 캐시 현재 상태입니다(위치/여유공간/사용량).
public struct PlaybackCacheStatus: Equatable, Sendable {
    /// 캐시 폴더의 실제 경로입니다.
    public let directoryPath: String
    /// 화면 표시용 위치 설명입니다(예: "App Group 캐시 · Caches/playback").
    public let locationText: String
    /// 캐시 항목 파일들의 실제 바이트 합계입니다.
    public let usedByteCount: Int64
    /// 캐시 항목 수입니다.
    public let entryCount: Int
    public let capacity: PlaybackCacheCapacity
    public let expiry: PlaybackCacheExpiry
    /// 바이트 단위 상한입니다. 무제한이면 `nil`입니다.
    public let capacityByteCount: Int64?
    /// 캐시가 있는 볼륨의 여유 공간입니다. 확인할 수 없으면 `nil`입니다.
    public let freeByteCount: Int64?
    /// 캐시가 있는 볼륨의 전체 공간입니다. 확인할 수 없으면 `nil`입니다.
    public let totalVolumeByteCount: Int64?

    /// 상한 대비 사용 비율(0.0~1.0)입니다. 무제한이면 `nil`입니다.
    public var usageFraction: Double? {
        guard let capacityByteCount, capacityByteCount > 0 else { return nil }
        return min(1, max(0, Double(usedByteCount) / Double(capacityByteCount)))
    }

    /// 상한까지 남은 바이트입니다. 무제한이면 `nil`입니다.
    public var remainingCapacityByteCount: Int64? {
        capacityByteCount.map { max(0, $0 - usedByteCount) }
    }

    /// "1.2GB / 10.0GB" 또는 "1.2GB / 무제한" 형태의 사용량 표시입니다.
    public var usedText: String {
        let used = Self.formattedByteCount(usedByteCount)
        guard let capacityByteCount else { return "\(used) / 무제한" }
        return "\(used) / \(Self.formattedByteCount(capacityByteCount))"
    }

    /// 여유 공간 표시입니다. 확인할 수 없으면 그렇게 표시합니다.
    public var freeSpaceText: String {
        guard let freeByteCount else { return "확인할 수 없어요" }
        return Self.formattedByteCount(freeByteCount)
    }

    /// 1024 단위 바이트 표시입니다(로캘에 흔들리지 않게 직접 포맷합니다).
    public static func formattedByteCount(_ byteCount: Int64) -> String {
        let units = ["B", "KB", "MB", "GB", "TB"]
        var value = Double(max(0, byteCount))
        var unitIndex = 0
        while value >= 1_024, unitIndex < units.count - 1 {
            value /= 1_024
            unitIndex += 1
        }
        if unitIndex == 0 {
            return "\(Int64(value))B"
        }
        return String(format: "%.1f", value) + units[unitIndex]
    }
}

/// `prune` 한 번으로 지운 결과입니다.
public struct PlaybackCachePruneResult: Equatable, Sendable {
    public let removedEntryCount: Int
    public let freedByteCount: Int64
    public let remainingByteCount: Int64
}
