// swiftlint:disable function_body_length
import Foundation
import VaultCore

/// 목 미디어 액션입니다. 실제 복호화·스트리밍 없이 화면 흐름만 검증합니다.
///
/// 텍스트와 PDF는 빈 데이터, 썸네일과 스트리밍 URL은 `nil`을 돌려주므로
/// 뷰는 자리 표시 UI를 보여줍니다. 실연동은 부모 통합 단계에서
/// `VaultMedia` 어댑터가 같은 클로저들을 채워 넣습니다.
public extension MediaActions {
    /// 프리뷰와 테스트용 목 액션입니다.
    static var mock: MediaActions {
        MediaActions(
            loadText: { _ in "" },
            loadPDFData: { _ in Data() },
            streamURL: { _ in nil },
            thumbnailData: { _, _ in nil },
            saveToPhotos: { _, _ in },
            localFileURL: { _ in nil }
        )
    }
}

/// 목 미디어 항목입니다. 종류별 뷰어 분기를 프리뷰에서 확인할 수 있습니다.
enum MediaMockData {
    /// 사진·동영상·오디오·PDF·텍스트를 담은 샘플입니다.
    static func items(now: Date = Date()) -> [VaultBrowserItem] {
        [
            VaultBrowserItem(
                id: "mock-media-photo-1",
                name: "여행 사진.jpg",
                isDirectory: false,
                size: 4_200_000,
                modifiedAt: now,
                path: "/사진/여행 사진.jpg"
            ),
            VaultBrowserItem(
                id: "mock-media-photo-2",
                name: "바다 사진.jpg",
                isDirectory: false,
                size: 3_800_000,
                modifiedAt: now,
                path: "/사진/바다 사진.jpg"
            ),
            VaultBrowserItem(
                id: "mock-media-video",
                name: "기록 영상.mp4",
                isDirectory: false,
                size: 128_000_000,
                modifiedAt: now,
                path: "/사진/기록 영상.mp4"
            ),
            VaultBrowserItem(
                id: "mock-media-audio",
                name: "녹음 파일.m4a",
                isDirectory: false,
                size: 6_400_000,
                modifiedAt: now,
                path: "/소리/녹음 파일.m4a"
            ),
            VaultBrowserItem(
                id: "mock-media-pdf",
                name: "보고서.pdf",
                isDirectory: false,
                size: 860_000,
                modifiedAt: now,
                path: "/문서/보고서.pdf"
            ),
            VaultBrowserItem(
                id: "mock-media-text",
                name: "메모.txt",
                isDirectory: false,
                size: 2_400,
                modifiedAt: now,
                path: "/메모.txt"
            ),
            VaultBrowserItem(
                id: "mock-media-archive",
                name: "백업.zip",
                isDirectory: false,
                size: 52_000_000,
                modifiedAt: now,
                path: "/백업.zip"
            ),
        ]
    }

    /// 목 자막·오디오 트랙 선택지입니다.
    static var subtitleOptions: [MediaTrackOption] {
        [
            MediaTrackOption(id: "mock-subtitle-ko", title: "한국어"),
            MediaTrackOption(id: "mock-subtitle-en", title: "영어"),
        ]
    }

    /// 목 오디오 트랙 선택지입니다.
    static var audioOptions: [MediaTrackOption] {
        [
            MediaTrackOption(id: "mock-audio-ko", title: "한국어"),
            MediaTrackOption(id: "mock-audio-en", title: "영어"),
        ]
    }

    /// 샘플 항목을 연 목 뷰 모델입니다.
    @MainActor
    static func viewModel(opening index: Int = 0) -> MediaViewModel {
        let items = items()
        let viewModel = MediaViewModel(
            subtitleOptions: subtitleOptions,
            audioOptions: audioOptions
        )
        if items.indices.contains(index) {
            viewModel.open(item: items[index], in: items)
        }
        return viewModel
    }
}

// swiftlint:enable function_body_length
