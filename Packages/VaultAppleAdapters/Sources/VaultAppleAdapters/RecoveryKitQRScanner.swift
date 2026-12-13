import Foundation
import VaultCrypto
#if os(iOS) && canImport(AVFoundation)
    import AVFoundation
#endif

/// 카메라 권한 상태입니다.
public enum CameraAuthorizationStatus: Equatable, Sendable {
    case authorized
    case denied
    case restricted
    case notDetermined
    case unsupported
}

/// 카메라 권한 확인 경계입니다.
public protocol CameraPermissionChecking: Sendable {
    func authorizationStatus() -> CameraAuthorizationStatus
    /// 권한을 요청하고 허용 여부를 돌려줍니다.
    func requestAuthorization() async -> Bool
}

/// 복구 키트 QR 스캔 경계입니다. UI는 이 프로토콜만 의존합니다.
public protocol RecoveryKitQRScanning: Sendable {
    /// QR 코드를 스캔해 복구 키트로 파싱합니다.
    func scanRecoveryKit() async throws -> RecoveryKit
}

#if os(iOS) && canImport(AVFoundation)
    /// AVFoundation 기반 카메라 권한 확인기입니다.
    /// 앱 `Info.plist`에 `NSCameraUsageDescription`이 필요합니다.
    public struct AVCameraPermissionChecker: CameraPermissionChecking {
        public init() {}

        public func authorizationStatus() -> CameraAuthorizationStatus {
            switch AVCaptureDevice.authorizationStatus(for: .video) {
            case .authorized:
                .authorized
            case .denied:
                .denied
            case .restricted:
                .restricted
            case .notDetermined:
                .notDetermined
            @unknown default:
                .unsupported
            }
        }

        public func requestAuthorization() async -> Bool {
            await AVCaptureDevice.requestAccess(for: .video)
        }
    }

    /// 메타데이터 델리게이트입니다. 콜백 큐와 메인 액터 양쪽에서
    /// continuation에 접근하므로 잠금으로 보호합니다.
    final class QRMetadataDelegate: NSObject, AVCaptureMetadataOutputObjectsDelegate, @unchecked Sendable {
        private let lock = NSLock()
        private var continuation: CheckedContinuation<String, Error>?

        func setContinuation(_ continuation: CheckedContinuation<String, Error>) {
            lock.withLock { self.continuation = continuation }
        }

        func resume(with result: Result<String, Error>) {
            let pending = lock.withLock { () -> CheckedContinuation<String, Error>? in
                let current = continuation
                continuation = nil
                return current
            }
            pending?.resume(with: result)
        }

        func captureOutput(
            _: AVCaptureMetadataOutput,
            didOutput metadataObjects: [AVMetadataObject],
            from _: AVCaptureConnection
        ) {
            for object in metadataObjects {
                guard let codeObject = object as? AVMetadataMachineReadableCodeObject,
                      codeObject.type == .qr,
                      let payload = codeObject.stringValue,
                      !payload.isEmpty
                else {
                    continue
                }
                resume(with: .success(payload))
                return
            }
        }
    }

    /// 캡처 세션을 세션 큐로 넘기기 위한 박스입니다.
    /// 세션 시작·중지는 전용 큐에서만 수행합니다.
    final class CaptureSessionBox: @unchecked Sendable {
        let session: AVCaptureSession

        init(session: AVCaptureSession) {
            self.session = session
        }
    }

    /// AVFoundation 기반 복구 키트 QR 스캐너(iOS 전용)입니다.
    ///
    /// UI는 `previewLayer`를 화면에 붙이고 `scanRecoveryKit()`를 기다립니다.
    /// 취소하려면 `stopScanning()`을 호출하세요.
    @MainActor
    public final class RecoveryKitQRScanner: RecoveryKitQRScanning {
        /// 카메라 미리보기 레이어입니다. 스캔 시작 후 생성됩니다.
        public private(set) var previewLayer: AVCaptureVideoPreviewLayer?

        private let permissionChecker: any CameraPermissionChecking
        private let metadataDelegate = QRMetadataDelegate()
        private let sessionQueue = DispatchQueue(
            label: "local.cloudvault.qr-scanner.session"
        )
        private var captureSessionBox: CaptureSessionBox?
        private var isScanning = false

        public init(
            permissionChecker: any CameraPermissionChecking = AVCameraPermissionChecker()
        ) {
            self.permissionChecker = permissionChecker
        }

        public func scanRecoveryKit() async throws -> RecoveryKit {
            guard !isScanning else {
                throw RecoveryKitAdapterError.scanCancelled
            }
            try await ensureCameraPermission()
            let session = try makeCaptureSession()
            let sessionBox = CaptureSessionBox(session: session)
            captureSessionBox = sessionBox
            previewLayer = AVCaptureVideoPreviewLayer(session: session)
            isScanning = true
            defer {
                isScanning = false
                stopSession(sessionBox)
            }
            let payload = try await withCheckedThrowingContinuation { continuation in
                metadataDelegate.setContinuation(continuation)
                sessionQueue.async {
                    sessionBox.session.startRunning()
                }
            }
            return try RecoveryKitAdapter.kit(fromQRPayload: payload)
        }

        /// 진행 중인 스캔을 취소합니다.
        public func stopScanning() {
            metadataDelegate.resume(
                with: .failure(RecoveryKitAdapterError.scanCancelled)
            )
            if let captureSessionBox {
                stopSession(captureSessionBox)
            }
        }

        private func ensureCameraPermission() async throws {
            switch permissionChecker.authorizationStatus() {
            case .authorized:
                return
            case .notDetermined:
                guard await permissionChecker.requestAuthorization() else {
                    throw RecoveryKitAdapterError.cameraPermissionDenied
                }
            case .denied, .restricted:
                throw RecoveryKitAdapterError.cameraPermissionDenied
            case .unsupported:
                throw RecoveryKitAdapterError.unsupportedPlatform
            }
        }

        private func makeCaptureSession() throws -> AVCaptureSession {
            guard let device = AVCaptureDevice.default(for: .video) else {
                throw RecoveryKitAdapterError.cameraUnavailable
            }
            let input: AVCaptureDeviceInput
            do {
                input = try AVCaptureDeviceInput(device: device)
            } catch {
                throw RecoveryKitAdapterError.cameraUnavailable
            }
            let session = AVCaptureSession()
            guard session.canAddInput(input) else {
                throw RecoveryKitAdapterError.cameraUnavailable
            }
            session.addInput(input)
            let output = AVCaptureMetadataOutput()
            guard session.canAddOutput(output) else {
                throw RecoveryKitAdapterError.cameraUnavailable
            }
            session.addOutput(output)
            output.setMetadataObjectsDelegate(metadataDelegate, queue: sessionQueue)
            guard output.availableMetadataObjectTypes.contains(.qr) else {
                throw RecoveryKitAdapterError.cameraUnavailable
            }
            output.metadataObjectTypes = [.qr]
            return session
        }

        private func stopSession(_ sessionBox: CaptureSessionBox) {
            sessionQueue.async {
                if sessionBox.session.isRunning {
                    sessionBox.session.stopRunning()
                }
            }
        }
    }
#else
    /// iOS가 아닌 플랫폼용 카메라 권한 확인기입니다. 항상 미지원을 돌려줍니다.
    public struct AVCameraPermissionChecker: CameraPermissionChecking {
        public init() {}

        public func authorizationStatus() -> CameraAuthorizationStatus {
            .unsupported
        }

        public func requestAuthorization() async -> Bool {
            false
        }
    }
#endif
