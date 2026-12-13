import VaultMedia
import XCTest

final class VaultMediaTests: XCTestCase {
    func testThumbnailRenditions() {
        XCTAssertEqual(ThumbnailRendition.allCases.map(\.rawValue), [64, 256, 512, 1_024])
        XCTAssertEqual(ThumbnailRendition.primary.maxPixelSize, 512)
        XCTAssertEqual(ThumbnailRendition(maxPixelSize: 256), .medium)
        XCTAssertNil(ThumbnailRendition(maxPixelSize: 128))
        // VaultCore ThumbnailRenditionSize와의 왕복 변환입니다.
        for rendition in ThumbnailRendition.allCases {
            XCTAssertEqual(rendition.coreSize.rawValue, rendition.rawValue)
            XCTAssertEqual(ThumbnailRendition(rendition.coreSize), rendition)
        }
    }

    func testModuleConstants() {
        XCTAssertEqual(VaultMediaModule.maximumImageByteCount, 48 * 1_024 * 1_024)
        XCTAssertEqual(VaultMediaModule.maximumImagePixelCount, 100_000_000)
        XCTAssertEqual(VaultMediaModule.streamBlockByteCount, 1_024 * 1_024)
        XCTAssertEqual(VaultMediaModule.streamURLScheme, "cloudvault-stream")
    }

    func testImageThumbnailLimits() {
        XCTAssertNoThrow(
            try ImageThumbnailLimits.validateByteCount(VaultMediaModule.maximumImageByteCount)
        )
        XCTAssertThrowsError(
            try ImageThumbnailLimits.validateByteCount(
                VaultMediaModule.maximumImageByteCount + 1
            )
        ) { error in
            XCTAssertEqual(
                error as? MediaThumbnailError,
                .sourceTooLarge(
                    byteCount: VaultMediaModule.maximumImageByteCount + 1,
                    limit: VaultMediaModule.maximumImageByteCount
                )
            )
        }
        XCTAssertNoThrow(try ImageThumbnailLimits.validatePixelSize(width: 10_000, height: 10_000))
        XCTAssertThrowsError(
            try ImageThumbnailLimits.validatePixelSize(width: 20_000, height: 10_000)
        )
        // 곱셈 오버플로도 제한 초과로 처리합니다.
        XCTAssertThrowsError(
            try ImageThumbnailLimits.validatePixelSize(width: Int.max, height: 2)
        )
    }

    func testVideoThumbnailPositionClamping() {
        XCTAssertEqual(VideoThumbnailPosition.defaultFraction, 0.1)
        XCTAssertEqual(VideoThumbnailPosition.clampedFraction(0.5), 0.5)
        XCTAssertEqual(VideoThumbnailPosition.clampedFraction(-1), 0)
        XCTAssertEqual(VideoThumbnailPosition.clampedFraction(2), 1)
        XCTAssertEqual(VideoThumbnailPosition.clampedFraction(.nan), 0.1)
    }

    func testContentTypeMapping() {
        XCTAssertEqual(MediaContentTypes.mimeType(forExtension: "MP4"), "video/mp4")
        XCTAssertEqual(MediaContentTypes.mimeType(forExtension: ".mkv"), "video/x-matroska")
        XCTAssertEqual(MediaContentTypes.mimeType(forExtension: "xyz"), "application/octet-stream")
        XCTAssertEqual(MediaContentTypes.uti(forExtension: "mp4"), "public.mpeg-4")
        XCTAssertEqual(MediaContentTypes.uti(forExtension: "mov"), "com.apple.quicktime-movie")
        XCTAssertEqual(MediaContentTypes.uti(forExtension: "xyz"), "public.data")
        XCTAssertEqual(MediaContentTypes.fileExtension(ofFileName: "영화.MKV"), "mkv")
        XCTAssertEqual(MediaContentTypes.fileExtension(ofFileName: "확장자없음"), "")
    }

    func testStreamURLRoundTrip() throws {
        let url = try XCTUnwrap(
            VaultStreamURL.make(itemID: "id/with space", fileName: "영화 파일.mp4")
        )
        XCTAssertEqual(url.scheme, "cloudvault-stream")
        let parsed = try XCTUnwrap(VaultStreamURL.parse(url))
        XCTAssertEqual(parsed.itemID, "id/with space")
        XCTAssertEqual(parsed.fileName, "영화 파일.mp4")
        XCTAssertNil(try VaultStreamURL.parse(XCTUnwrap(URL(string: "https://example.com/a/b"))))
    }

    func testErrorMessagesAreKorean() {
        XCTAssertEqual(
            MediaThumbnailError.undecodableSource.errorDescription,
            "이미지를 읽을 수 없어요."
        )
        XCTAssertEqual(
            PlaybackError.engineUnavailable(fileExtension: "mkv").errorDescription,
            "이 형식은 아직 재생할 수 없어요."
        )
        XCTAssertEqual(
            LoopbackStreamServerError.bindFailed.errorDescription,
            "재생 서버를 시작하지 못했어요."
        )
    }
}
