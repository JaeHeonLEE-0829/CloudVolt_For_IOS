import SwiftUI
import VaultCore

/// 파일 종류별 틴트와 SF Symbol입니다. (PRD 4.1)
public extension VaultFileKind {
    var tintHex: String {
        switch self {
        case .folder: "#2C62D6"
        case .image: "#1F8A4C"
        case .video: "#7A4FD0"
        case .audio: "#C2408B"
        case .document: "#2C62D6"
        case .text: "#5D6779"
        case .archive: "#A8690A"
        case .app: "#0E8A8A"
        case .unknown: "#7B8494"
        }
    }

    var tintColor: Color {
        switch self {
        case .folder, .document:
            Color(red: 44.0 / 255.0, green: 98.0 / 255.0, blue: 214.0 / 255.0)
        case .image:
            Color(red: 31.0 / 255.0, green: 138.0 / 255.0, blue: 76.0 / 255.0)
        case .video:
            Color(red: 122.0 / 255.0, green: 79.0 / 255.0, blue: 208.0 / 255.0)
        case .audio:
            Color(red: 194.0 / 255.0, green: 64.0 / 255.0, blue: 139.0 / 255.0)
        case .text:
            Color(red: 93.0 / 255.0, green: 103.0 / 255.0, blue: 121.0 / 255.0)
        case .archive:
            Color(red: 168.0 / 255.0, green: 105.0 / 255.0, blue: 10.0 / 255.0)
        case .app:
            Color(red: 14.0 / 255.0, green: 138.0 / 255.0, blue: 138.0 / 255.0)
        case .unknown:
            Color(red: 123.0 / 255.0, green: 132.0 / 255.0, blue: 148.0 / 255.0)
        }
    }

    var systemImage: String {
        switch self {
        case .folder: "folder.fill"
        case .image: "photo.fill"
        case .video: "film.fill"
        case .audio: "music.note"
        case .document: "doc.richtext.fill"
        case .text: "doc.text.fill"
        case .archive: "archivebox.fill"
        case .app: "app.fill"
        case .unknown: "doc.fill"
        }
    }
}

/// 즐겨찾기 별 틴트(`#D9912A`)입니다.
public extension CloudVaultDesignTokens {
    static let favoriteStar = Color(red: 217.0 / 255.0, green: 145.0 / 255.0, blue: 42.0 / 255.0)
}
