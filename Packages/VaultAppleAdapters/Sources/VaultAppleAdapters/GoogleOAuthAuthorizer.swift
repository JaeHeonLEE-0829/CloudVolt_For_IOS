import Foundation
#if canImport(AuthenticationServices)
    import AuthenticationServices
#endif
#if os(iOS) && canImport(UIKit)
    import UIKit
#endif
#if os(macOS) && canImport(AppKit)
    import AppKit
#endif

#if canImport(AuthenticationServices)
    /// 인증 화면 표시 앵커(iOS: `UIWindow`, macOS: `NSWindow`)입니다.
    public typealias OAuthPresentationAnchor = ASPresentationAnchor
#else
    /// Apple 플랫폼이 아닌 개발 환경용 자리표시자 타입입니다.
    public typealias OAuthPresentationAnchor = NSObject
#endif

/// OAuth 인증 경계입니다. 성공하면 새 토큰 묶음을 돌려줍니다.
/// 취소·실패 시 기존 연결(저장된 토큰) 보존은 호출자 몫입니다.
public protocol OAuthAuthorizing: Sendable {
    func authorize() async throws -> OAuthTokenSet
}

#if canImport(AuthenticationServices)
    /// 진행 중인 인증 세션을 붙잡는 박스입니다.
    /// 설정은 메인 액터에서, 해제는 완료 핸들러에서 일어나며
    /// 두 지점 모두 세션 수명 관리 목적이라 `@unchecked Sendable`로 둡니다.
    final class OAuthSessionBox: @unchecked Sendable {
        var session: ASWebAuthenticationSession?
    }

    /// 인증 화면을 표시할 창을 제공하는 객체입니다.
    ///
    /// 시스템이 메인 스레드에서 `presentationAnchor(for:)`를 호출하고,
    /// 앵커 설정도 메인 액터에서만 하므로 `@unchecked Sendable`로 둡니다.
    final class OAuthPresentationContextProvider: NSObject, ASWebAuthenticationPresentationContextProviding, @unchecked Sendable {
        var anchor: OAuthPresentationAnchor?

        func presentationAnchor(
            for _: ASWebAuthenticationSession
        ) -> ASPresentationAnchor {
            if let anchor {
                return anchor
            }
            #if os(iOS)
                return UIWindow(frame: .zero)
            #else
                return NSWindow()
            #endif
        }
    }
#endif

/// `ASWebAuthenticationSession` 기반 Google OAuth PKCE 인증기입니다.
///
/// AppAuth-iOS를 쓰지 않는 이유는 `VaultAppleAdaptersModule` 주석을 참고하세요.
@MainActor
public final class GoogleOAuthAuthorizer: OAuthAuthorizing {
    public let configuration: GoogleOAuthConfiguration
    private let tokenClient: GoogleOAuthTokenClient
    private let presentationAnchorProvider: (@MainActor @Sendable () -> OAuthPresentationAnchor?)?
    private var isAuthorizing = false

    #if canImport(AuthenticationServices)
        private let presentationContextProvider = OAuthPresentationContextProvider()
        private var activeSessionBox: OAuthSessionBox?
    #endif

    /// - Parameter presentationAnchorProvider: 인증 화면을 표시할 창을 돌려주는 클로저입니다.
    ///   nil이면 현재 키 윈도우를 자동으로 찾습니다.
    public init(
        configuration: GoogleOAuthConfiguration,
        tokenClient: GoogleOAuthTokenClient? = nil,
        presentationAnchorProvider: (@MainActor @Sendable () -> OAuthPresentationAnchor?)? = nil
    ) {
        self.configuration = configuration
        self.tokenClient = tokenClient
            ?? GoogleOAuthTokenClient(configuration: configuration)
        self.presentationAnchorProvider = presentationAnchorProvider
    }

    public func authorize() async throws -> OAuthTokenSet {
        guard !configuration.isPlaceholder else {
            throw GoogleOAuthError.placeholderClientID
        }
        guard !isAuthorizing else {
            throw GoogleOAuthError.authorizationInProgress
        }
        isAuthorizing = true
        defer { isAuthorizing = false }

        let pair = try PKCE.makePair()
        let state = try PKCE.makeState()
        let builder = GoogleOAuthRequestBuilder(configuration: configuration)
        guard let authorizationURL = builder.authorizationURL(
            codeChallenge: pair.codeChallenge,
            state: state
        ) else {
            throw GoogleOAuthError.invalidCallback
        }

        let callbackURL = try await presentAuthorizationSession(url: authorizationURL)
        let code = try builder.parseCallback(url: callbackURL, expectedState: state)
        return try await tokenClient.exchangeCode(code, codeVerifier: pair.codeVerifier)
    }

    /// 진행 중인 인증 화면을 취소합니다. 저장된 기존 연결은 건드리지 않습니다.
    public func cancelAuthorization() {
        #if canImport(AuthenticationServices)
            activeSessionBox?.session?.cancel()
        #endif
    }

    /// 기존 토큰 묶음을 갱신합니다(인증 화면 없이).
    public func refresh(_ current: OAuthTokenSet) async throws -> OAuthTokenSet {
        try await tokenClient.refresh(current)
    }

    private func presentAuthorizationSession(url: URL) async throws -> URL {
        #if canImport(AuthenticationServices)
            guard let anchor = presentationAnchorProvider?() ?? Self.currentPresentationAnchor() else {
                throw GoogleOAuthError.presentationUnavailable
            }
            presentationContextProvider.anchor = anchor
            let provider = presentationContextProvider
            let callbackScheme = configuration.callbackURLScheme
            // ASWebAuthenticationSession은 완료 핸들러가 호출될 때까지
            // 붙잡아 둬야 합니다. 핸들러가 박스를 캡처해 수명을 보장합니다.
            let sessionBox = OAuthSessionBox()
            activeSessionBox = sessionBox
            defer { activeSessionBox = nil }
            return try await withCheckedThrowingContinuation { continuation in
                let session = ASWebAuthenticationSession(
                    url: url,
                    callbackURLScheme: callbackScheme
                ) { callbackURL, error in
                    sessionBox.session = nil
                    if let callbackURL {
                        continuation.resume(returning: callbackURL)
                    } else if let error {
                        continuation.resume(throwing: Self.mapSessionError(error))
                    } else {
                        continuation.resume(throwing: GoogleOAuthError.invalidCallback)
                    }
                }
                sessionBox.session = session
                session.presentationContextProvider = provider
                // 기존 Google 로그인 세션을 재사용할 수 있게 임시 세션을 끕니다.
                session.prefersEphemeralWebBrowserSession = false
                if !session.start() {
                    sessionBox.session = nil
                    continuation.resume(throwing: GoogleOAuthError.presentationUnavailable)
                }
            }
        #else
            throw GoogleOAuthError.unsupportedPlatform
        #endif
    }

    #if canImport(AuthenticationServices)
        private nonisolated static func mapSessionError(_ error: Error) -> GoogleOAuthError {
            let nsError = error as NSError
            // ASWebAuthenticationSessionError.canceledLogin == 1
            if nsError.domain == ASWebAuthenticationSessionErrorDomain, nsError.code == 1 {
                return .cancelled
            }
            return .authorizationFailed("session_error_\(nsError.code)")
        }

        private static func currentPresentationAnchor() -> OAuthPresentationAnchor? {
            #if os(iOS)
                let scenes = UIApplication.shared.connectedScenes
                    .compactMap { $0 as? UIWindowScene }
                for scene in scenes {
                    if let keyWindow = scene.windows.first(where: \.isKeyWindow) {
                        return keyWindow
                    }
                }
                return scenes.first?.windows.first
            #elseif os(macOS)
                return NSApplication.shared.keyWindow
                    ?? NSApplication.shared.mainWindow
                    ?? NSApplication.shared.windows.first
            #else
                return nil
            #endif
        }
    #endif
}
