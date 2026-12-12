import Foundation
import VaultCore

/// 썸네일 렌디션 단계입니다. AVFoundation과 VLCKit 폴백 구현은 M6에서 추가합니다.
public enum ThumbnailRendition: Int, CaseIterable, Equatable, Sendable {
    case small = 64
    case medium = 256
    case primary = 512
    case largePreview = 1_024
}

public enum VaultMediaModule {
    public static let appGroupIdentifier = VaultCoreModule.appGroupIdentifier
    public static let maximumImageByteCount = 48 * 1_024 * 1_024
    public static let maximumImagePixelCount = 100_000_000
    public static let streamBlockByteCount = 1_024 * 1_024
}
