import Foundation
import VaultCrypto
#if canImport(CoreImage)
    import CoreImage
#endif
#if os(iOS) && canImport(UIKit)
    import UIKit
#endif
#if os(macOS) && canImport(AppKit)
    import AppKit
#endif

#if os(iOS) && canImport(UIKit)
    /// QR 이미지 타입(iOS)입니다.
    public typealias RecoveryKitQRPlatformImage = UIImage
#elseif os(macOS) && canImport(AppKit)
    /// QR 이미지 타입(macOS)입니다.
    public typealias RecoveryKitQRPlatformImage = NSImage
#endif

/// CoreImage 기반 복구 키트 QR 이미지 생성기입니다.
public enum RecoveryKitQRCode {
    /// QR에 담을 수 있는 페이로드 상한(바이트)입니다.
    /// 오류 정정 수준 M 기준 실제 용량보다 보수적으로 잡았습니다.
    public static let maximumPayloadByteCount = 2_000

    #if canImport(CoreImage)
        /// 페이로드로 QR `CGImage`를 만듭니다. `scale`은 모듈 확대 배율입니다.
        public static func cgImage(payload: String, scale: CGFloat = 8) throws -> CGImage {
            let data = Data(payload.utf8)
            guard data.count <= maximumPayloadByteCount else {
                throw RecoveryKitAdapterError.qrPayloadTooLarge
            }
            guard let filter = CIFilter(name: "CIQRCodeGenerator") else {
                throw RecoveryKitAdapterError.qrGenerationFailed
            }
            filter.setValue(data, forKey: "inputMessage")
            filter.setValue("M", forKey: "inputCorrectionLevel")
            guard let output = filter.outputImage else {
                throw RecoveryKitAdapterError.qrGenerationFailed
            }
            let scaled = output.transformed(
                by: CGAffineTransform(scaleX: scale, y: scale)
            )
            let context = CIContext()
            guard let image = context.createCGImage(scaled, from: scaled.extent) else {
                throw RecoveryKitAdapterError.qrGenerationFailed
            }
            return image
        }

        /// 복구 키트 QR `CGImage`를 만듭니다.
        public static func cgImage(for kit: RecoveryKit, scale: CGFloat = 8) throws -> CGImage {
            try cgImage(payload: RecoveryKitAdapter.qrPayload(for: kit), scale: scale)
        }
    #endif

    #if os(iOS) && canImport(UIKit) && canImport(CoreImage)
        /// 복구 키트 QR `UIImage`를 만듭니다.
        public static func image(for kit: RecoveryKit, scale: CGFloat = 8) throws -> UIImage {
            try UIImage(cgImage: cgImage(for: kit, scale: scale))
        }
    #elseif os(macOS) && canImport(AppKit) && canImport(CoreImage)
        /// 복구 키트 QR `NSImage`를 만듭니다.
        public static func image(for kit: RecoveryKit, scale: CGFloat = 8) throws -> NSImage {
            let cgImage = try cgImage(for: kit, scale: scale)
            let size = NSSize(width: cgImage.width, height: cgImage.height)
            return NSImage(cgImage: cgImage, size: size)
        }
    #endif
}
