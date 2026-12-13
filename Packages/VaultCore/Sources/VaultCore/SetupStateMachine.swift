import Foundation
import VaultCrypto

/// 초기 설정 4단계 + 완료 상태입니다. (PRD 5.1)
public enum SetupStep: Int, CaseIterable, Equatable, Sendable {
    case googleLogin
    case vaultChoice
    case recoveryKitSave
    case megaOptional
    case completed

    public var koreanTitle: String {
        switch self {
        case .googleLogin:
            "Google Drive 로그인"
        case .vaultChoice:
            "암호화 보관함 설정"
        case .recoveryKitSave:
            "복구 키트 저장"
        case .megaOptional:
            "MEGA 연결 (선택)"
        case .completed:
            "설정 완료"
        }
    }
}

/// 보관함 연결 방식입니다.
public enum SetupVaultMode: String, CaseIterable, Equatable, Sendable {
    case newVault
    case existingVault
    case recoveryKit

    public var koreanTitle: String {
        switch self {
        case .newVault:
            "새 보관함 만들기"
        case .existingVault:
            "기존 보관함 연결"
        case .recoveryKit:
            "복구 키트로 복원"
        }
    }
}

/// 초기 설정 위저드의 상태 머신입니다. UI는 이 값 타입을 소유하고 메서드로 전이합니다.
///
/// 비밀번호·복구 키트 텍스트가 들어 있으므로 로그나 진단 리포트에 기록하지 마세요.
public struct SetupStateMachine: Equatable, Sendable {
    public var step: SetupStep
    public var mode: SetupVaultMode
    public var clientID: String
    public var isDriveConnected: Bool
    public var isLoginInProgress: Bool
    public var password: String
    public var password2: String
    public var recoveryKitText: String
    public var recoveryKitSaved: Bool
    public var wantsMega: Bool
    public var megaEmail: String
    public var megaTwoFactorCode: String

    public init() {
        step = .googleLogin
        mode = .newVault
        clientID = ""
        isDriveConnected = false
        isLoginInProgress = false
        password = ""
        password2 = ""
        recoveryKitText = ""
        recoveryKitSaved = false
        wantsMega = false
        megaEmail = ""
        megaTwoFactorCode = ""
    }

    // MARK: - 로그인

    public mutating func beginLogin() {
        isLoginInProgress = true
    }

    /// 진행 중 로그인을 취소합니다. 기존 연결 상태와 Client ID는 보존합니다.
    public mutating func cancelLogin() {
        isLoginInProgress = false
    }

    public mutating func completeLogin(clientID: String) {
        self.clientID = clientID
        isDriveConnected = true
        isLoginInProgress = false
    }

    // MARK: - 보관함/복구 키트/MEGA

    public mutating func selectMode(_ mode: SetupVaultMode) {
        self.mode = mode
    }

    public mutating func markRecoveryKitSaved() {
        recoveryKitSaved = true
    }

    /// MEGA 연결을 건너뜁니다. MEGA 단계에 있으면 설정 완료로 전이합니다.
    public mutating func skipMega() {
        wantsMega = false
        if step == .megaOptional {
            step = .completed
        }
    }

    /// MEGA 연결을 마칩니다. 검증이 통과한 경우에만 설정 완료로 전이합니다.
    public mutating func completeMega() {
        if step == .megaOptional, canProceed {
            step = .completed
        }
    }

    // MARK: - 단계 전이

    /// 검증이 통과했을 때만 다음 단계로 전이하고 `true`를 돌려줍니다.
    @discardableResult
    public mutating func advance() -> Bool {
        guard canProceed, let next = SetupStep(rawValue: step.rawValue + 1) else {
            return false
        }
        step = next
        return true
    }

    public mutating func goBack() {
        if let previous = SetupStep(rawValue: step.rawValue - 1) {
            step = previous
        }
    }

    // MARK: - 검증

    public var canProceed: Bool {
        validationMessage == nil && step != .completed
    }

    /// 현재 단계를 진행할 수 없는 이유입니다. 진행 가능하면 `nil`입니다.
    public var validationMessage: String? {
        switch step {
        case .googleLogin:
            if isLoginInProgress {
                return "Google Drive 로그인이 진행 중입니다."
            }
            if !isDriveConnected {
                return "Google Drive 로그인을 완료해 주세요."
            }
            return nil
        case .vaultChoice:
            return vaultChoiceValidationMessage
        case .recoveryKitSave:
            return recoveryKitSaved ? nil : "복구 키트를 저장한 뒤 완료를 표시해 주세요."
        case .megaOptional:
            guard wantsMega else {
                return nil
            }
            if !Self.isValidEmail(megaEmail) {
                return "MEGA 이메일 주소를 올바르게 입력해 주세요."
            }
            if megaTwoFactorCode.trimmingCharacters(in: .whitespaces).isEmpty {
                return "MEGA 2단계 인증 코드를 입력해 주세요."
            }
            return nil
        case .completed:
            return nil
        }
    }

    private var vaultChoiceValidationMessage: String? {
        switch mode {
        case .newVault:
            if password.count < 12 {
                return "비밀번호는 12자 이상이어야 합니다."
            }
            if password2.count < 12 {
                return "보조 비밀번호는 12자 이상이어야 합니다."
            }
            return nil
        case .existingVault:
            if password.count < 12 {
                return "비밀번호는 12자 이상이어야 합니다."
            }
            if !password2.isEmpty, password2.count < 12 {
                return "보조 비밀번호는 비워 두거나 12자 이상이어야 합니다."
            }
            return nil
        case .recoveryKit:
            if recoveryKitText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return "복구 키트 내용을 입력해 주세요."
            }
            if (try? RecoveryKit.parse(recoveryKitText)) == nil {
                return "복구 키트 형식을 확인할 수 없습니다. 내용을 다시 확인해 주세요."
            }
            return nil
        }
    }

    static func isValidEmail(_ email: String) -> Bool {
        let trimmed = email.trimmingCharacters(in: .whitespaces)
        guard !trimmed.contains(where: \.isWhitespace) else {
            return false
        }
        let parts = trimmed.split(separator: "@", omittingEmptySubsequences: false)
        guard parts.count == 2, !parts[0].isEmpty else {
            return false
        }
        let domainParts = parts[1].split(separator: ".", omittingEmptySubsequences: false)
        guard domainParts.count >= 2,
              domainParts.allSatisfy({ !$0.isEmpty }),
              let topLevel = domainParts.last, topLevel.count >= 2
        else {
            return false
        }
        return true
    }

    // MARK: - Client ID 마스킹

    public var maskedClientID: String {
        Self.maskClientID(clientID)
    }

    /// 앞 6자와 뒤 4자만 남기고 가운데를 가립니다. 10자 이하는 전체를 가립니다.
    public static func maskClientID(_ clientID: String) -> String {
        guard clientID.count > 10 else {
            return String(repeating: "•", count: clientID.count)
        }
        return "\(clientID.prefix(6))…\(clientID.suffix(4))"
    }
}

/// 보관함 비밀번호 자동 생성 도우미입니다. (PRD 5.1: 32B base64url)
public enum SetupPasswordGenerator {
    /// 패딩 없는 base64url 인코딩입니다.
    public static func base64URL(bytes: [UInt8]) -> String {
        Data(bytes).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    /// 시스템 난수로 비밀번호를 생성합니다. 기본 32바이트(43자)입니다.
    public static func generate(byteCount: Int = 32) -> String {
        var generator = SystemRandomNumberGenerator()
        let bytes = (0 ..< max(0, byteCount)).map { _ in UInt8.random(in: .min ... .max, using: &generator) }
        return base64URL(bytes: bytes)
    }
}
