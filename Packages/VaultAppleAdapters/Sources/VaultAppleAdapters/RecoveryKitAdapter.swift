import Foundation
import VaultCrypto

/// 복구 키트 어댑터 오류입니다.
public enum RecoveryKitAdapterError: Error, Equatable, Sendable, LocalizedError {
    /// 파일 데이터가 UTF-8 텍스트가 아닙니다.
    case invalidTextEncoding
    /// QR 페이로드가 너무 큽니다.
    case qrPayloadTooLarge
    /// QR 이미지 생성에 실패했습니다.
    case qrGenerationFailed
    /// 카메라 권한이 거부됐습니다.
    case cameraPermissionDenied
    /// 사용할 수 있는 카메라가 없습니다.
    case cameraUnavailable
    /// 스캔이 취소됐습니다.
    case scanCancelled
    /// 이 플랫폼에서는 QR 스캔을 지원하지 않습니다.
    case unsupportedPlatform

    public var errorDescription: String? {
        switch self {
        case .invalidTextEncoding:
            "복구 키트 파일을 텍스트로 읽을 수 없습니다."
        case .qrPayloadTooLarge:
            "복구 키트 내용이 QR 코드에 담기에는 너무 큽니다. 파일로 저장해 주세요."
        case .qrGenerationFailed:
            "복구 키트 QR 코드를 만들 수 없습니다."
        case .cameraPermissionDenied:
            "QR 코드를 스캔하려면 카메라 권한이 필요합니다. 설정에서 허용해 주세요."
        case .cameraUnavailable:
            "사용할 수 있는 카메라를 찾을 수 없습니다."
        case .scanCancelled:
            "QR 코드 스캔이 취소되었습니다."
        case .unsupportedPlatform:
            "이 플랫폼에서는 QR 코드 스캔을 지원하지 않습니다."
        }
    }
}

/// 복구 키트 텍스트·데이터·QR 페이로드 변환 어댑터입니다(PRD 2.3, 5.1).
///
/// 형식 자체는 `VaultCrypto.RecoveryKit`가 데스크톱과 호환되게 유지하고,
/// 이 어댑터는 파일명·인코딩·QR 경계만 담당합니다.
public enum RecoveryKitAdapter {
    /// 데스크톱과 동일한 복구 키트 파일명입니다.
    public static let fileName = "CloudVault-복구키트.txt"

    public static func text(for kit: RecoveryKit) -> String {
        kit.text()
    }

    /// 파일 저장·공유용 데이터입니다.
    ///
    /// 데스크톱 원본과 동일하게 UTF-8 BOM을 붙이고 CRLF로 줄바꿈합니다.
    public static func data(for kit: RecoveryKit) -> Data {
        var data = Data([0xEF, 0xBB, 0xBF])
        data.append(Data(kit.text().replacingOccurrences(of: "\n", with: "\r\n").utf8))
        return data
    }

    public static func kit(fromText text: String) throws -> RecoveryKit {
        try RecoveryKit.parse(text)
    }

    public static func kit(fromData data: Data) throws -> RecoveryKit {
        guard let text = String(data: data, encoding: .utf8) else {
            throw RecoveryKitAdapterError.invalidTextEncoding
        }
        return try RecoveryKit.parse(text)
    }

    /// QR 코드에 담을 페이로드입니다. 복구 키트 텍스트 그대로라
    /// 비밀번호가 평문으로 들어갑니다. 화면에 표시할 때 경고를 함께 보여야 합니다.
    public static func qrPayload(for kit: RecoveryKit) -> String {
        kit.text()
    }

    public static func kit(fromQRPayload payload: String) throws -> RecoveryKit {
        try RecoveryKit.parse(payload)
    }
}
