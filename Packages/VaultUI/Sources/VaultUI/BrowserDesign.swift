import SwiftUI
import VaultCore

/// 파일 종류별 틴트와 SF Symbol입니다. (PRD 4.1)
public extension VaultFileKind {
    var tintHex: String {
        switch self {
        case .folder: "#2C55C8"
        case .image: "#1F8A4C"
        case .video: "#7A4FD0"
        case .audio: "#C2408B"
        case .document: "#2C55C8"
        case .text: "#5D6779"
        case .archive: "#A8690A"
        case .app: "#0E8A8A"
        case .unknown: "#6B7486"
        }
    }

    var tintColor: Color {
        switch self {
        case .folder, .document: CloudVaultDesignTokens.primaryAccent
        case .image: CloudVaultDesignTokens.dynamic(light: 0x1F8A4C, dark: 0x6FCF97)
        case .video: CloudVaultDesignTokens.dynamic(light: 0x7A4FD0, dark: 0xB9A3F5)
        case .audio: CloudVaultDesignTokens.dynamic(light: 0xC2408B, dark: 0xF09AC7)
        case .text: CloudVaultDesignTokens.dynamic(light: 0x5D6779, dark: 0xA9B4C9)
        case .archive: CloudVaultDesignTokens.dynamic(light: 0xA8690A, dark: 0xDCB96F)
        case .app: CloudVaultDesignTokens.dynamic(light: 0x0E8A8A, dark: 0x6BCBCB)
        case .unknown: CloudVaultDesignTokens.dynamic(light: 0x6B7486, dark: 0xA9B4C9)
        }
    }

    var systemImage: String {
        switch self {
        case .folder: "folder"
        case .image: "photo"
        case .video: "film"
        case .audio: "music.note"
        case .document: "doc.richtext"
        case .text: "doc.text"
        case .archive: "archivebox"
        case .app: "app"
        case .unknown: "doc"
        }
    }
}
