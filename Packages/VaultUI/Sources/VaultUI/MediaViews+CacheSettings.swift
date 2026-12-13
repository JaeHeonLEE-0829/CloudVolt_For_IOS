import SwiftUI
import VaultCore

/// 재생 캐시 실상태의 표시 스냅샷입니다.
///
/// 앱 계층이 `PlaybackCacheStore.status()` 결과를 이 값으로 바꿔
/// 넘깁니다. VaultUI는 VaultMedia에 의존하지 않습니다.
public struct PlaybackCacheSettingsSnapshot: Equatable, Sendable {
    public var capacity: PlaybackCacheCapacity
    public var expiry: PlaybackCacheExpiry
    public var usedBytes: Int64
    public var locationText: String
    public var freeSpaceText: String

    public init(
        capacity: PlaybackCacheCapacity,
        expiry: PlaybackCacheExpiry,
        usedBytes: Int64,
        locationText: String,
        freeSpaceText: String
    ) {
        self.capacity = capacity
        self.expiry = expiry
        self.usedBytes = max(usedBytes, 0)
        self.locationText = locationText
        self.freeSpaceText = freeSpaceText
    }
}

/// 재생 캐시 설정 화면이 실제 저장소와 닿는 경계입니다.
///
/// 각 액션은 변경 뒤 최신 스냅샷을 돌려줘 화면이 실값으로 갱신됩니다.
/// 앱 계층은 `PlaybackCacheStore`의 `status()`·`updateCapacity(_:)`·
/// `updateExpiry(_:)`·`clear()`를 연결하세요.
public struct PlaybackCacheSettingsActions: Sendable {
    public var loadStatus: @Sendable () async throws -> PlaybackCacheSettingsSnapshot
    public var updateCapacity: @Sendable (
        PlaybackCacheCapacity
    ) async throws -> PlaybackCacheSettingsSnapshot
    public var updateExpiry: @Sendable (
        PlaybackCacheExpiry
    ) async throws -> PlaybackCacheSettingsSnapshot
    public var clear: @Sendable () async throws -> PlaybackCacheSettingsSnapshot

    public init(
        loadStatus: @escaping @Sendable () async throws -> PlaybackCacheSettingsSnapshot,
        updateCapacity: @escaping @Sendable (
            PlaybackCacheCapacity
        ) async throws -> PlaybackCacheSettingsSnapshot,
        updateExpiry: @escaping @Sendable (
            PlaybackCacheExpiry
        ) async throws -> PlaybackCacheSettingsSnapshot,
        clear: @escaping @Sendable () async throws -> PlaybackCacheSettingsSnapshot
    ) {
        self.loadStatus = loadStatus
        self.updateCapacity = updateCapacity
        self.updateExpiry = updateExpiry
        self.clear = clear
    }
}

/// 재생 캐시 설정 화면입니다. 용량(5/10/20/50GB/무제한)과 만료(1시간/1일/7일)를
/// 고르고, 사용량을 확인하고, 캐시를 비울 수 있습니다.
///
/// `actions`를 주입하면 실제 캐시 저장소의 실값을 표시·변경합니다.
/// 주입하지 않으면 표시 값과 콜백만으로 동작합니다(프리뷰·테스트).
public struct PlaybackCacheSettingsView: View {
    @State private var capacity: PlaybackCacheCapacity
    @State private var expiry: PlaybackCacheExpiry
    @State private var usedBytes: Int64
    @State private var locationText: String
    @State private var freeSpaceText: String
    @State private var showsClearConfirmation = false
    @State private var isClearing = false
    @State private var isLoadingStatus = false
    @State private var errorMessage: String?
    /// 마지막으로 반영한 실값입니다. 스냅샷 반영으로 생긴 용량·만료
    /// 변경은 사용자 입력이 아니므로 저장소에 되돌리지 않습니다.
    @State private var appliedCapacity: PlaybackCacheCapacity?
    @State private var appliedExpiry: PlaybackCacheExpiry?

    var onCapacityChange: ((PlaybackCacheCapacity) -> Void)?
    var onExpiryChange: ((PlaybackCacheExpiry) -> Void)?
    var onClear: (() async -> Void)?
    var actions: PlaybackCacheSettingsActions?

    @Environment(\.horizontalSizeClass) private var horizontalSizeClass

    public init(
        capacity: PlaybackCacheCapacity? = nil,
        expiry: PlaybackCacheExpiry? = nil,
        usedBytes: Int64 = 0,
        locationText: String = "App Group 캐시 (연결 후 표시)",
        freeSpaceText: String = "연결 후 표시",
        onCapacityChange: ((PlaybackCacheCapacity) -> Void)? = nil,
        onExpiryChange: ((PlaybackCacheExpiry) -> Void)? = nil,
        onClear: (() async -> Void)? = nil,
        actions: PlaybackCacheSettingsActions? = nil
    ) {
        _capacity = State(initialValue: capacity ?? Self.defaultCapacity)
        _expiry = State(initialValue: expiry ?? Self.defaultExpiry)
        _usedBytes = State(initialValue: usedBytes)
        _locationText = State(initialValue: locationText)
        _freeSpaceText = State(initialValue: freeSpaceText)
        self.onCapacityChange = onCapacityChange
        self.onExpiryChange = onExpiryChange
        self.onClear = onClear
        self.actions = actions
    }

    /// 기본 용량은 10GB입니다.
    private static var defaultCapacity: PlaybackCacheCapacity {
        .gigabytes10
    }

    /// 기본 만료는 1일입니다.
    private static var defaultExpiry: PlaybackCacheExpiry {
        .day
    }

    public var body: some View {
        Form {
            if let errorMessage {
                Section {
                    Label(errorMessage, systemImage: "exclamationmark.octagon.fill")
                        .foregroundStyle(.red)
                        .font(.subheadline)
                }
            }
            Section {
                if isLoadingStatus {
                    HStack(spacing: 12) {
                        ProgressView()
                        Text("캐시 상태를 확인하고 있어요.")
                            .foregroundStyle(.secondary)
                    }
                }
                LabeledContent("사용량", value: usedText)
                if let fraction = usageFraction {
                    ProgressView(value: fraction) {
                        Text("캐시 사용 비율")
                    }
                    .accessibilityLabel("캐시 사용 비율")
                    .accessibilityValue("\(Int((fraction * 100).rounded()))퍼센트")
                }
                LabeledContent("저장 위치", value: locationText)
                LabeledContent("기기 여유 공간", value: freeSpaceText)
            } header: {
                Text("현재 상태")
            } footer: {
                Text("재생 캐시는 이 기기에만 저장되며, 보관함의 원본 파일은 바뀌지 않아요.")
            }

            Section {
                Picker("최대 용량", selection: $capacity) {
                    ForEach(PlaybackCacheCapacity.allCases, id: \.koreanTitle) { option in
                        Text(option.koreanTitle).tag(option)
                    }
                }
                .accessibilityLabel("재생 캐시 최대 용량")

                Picker("만료 기간", selection: $expiry) {
                    ForEach(PlaybackCacheExpiry.allCases, id: \.koreanTitle) { option in
                        Text(option.koreanTitle).tag(option)
                    }
                }
                .accessibilityLabel("재생 캐시 만료 기간")
            } header: {
                Text("설정")
            } footer: {
                Text("용량을 넘거나 만료 기간이 지난 캐시는 오래된 것부터 자동으로 지워져요.")
            }

            Section {
                Button(role: .destructive) {
                    showsClearConfirmation = true
                } label: {
                    if isClearing {
                        HStack(spacing: 8) {
                            ProgressView()
                            Text("비우는 중…")
                        }
                    } else {
                        Label("재생 캐시 비우기", systemImage: "trash")
                    }
                }
                .disabled(isClearing || usedBytes == 0)
                .accessibilityLabel("재생 캐시 비우기")
            }
        }
        .frame(maxWidth: horizontalSizeClass == .regular ? 640 : .infinity)
        .frame(maxWidth: .infinity)
        .navigationTitle("재생 캐시")
        #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
        #endif
            .task {
                await loadStatus()
            }
            .onChange(of: capacity) { _, newValue in
                guard newValue != appliedCapacity else { return }
                onCapacityChange?(newValue)
                guard let actions else { return }
                Task { await apply { try await actions.updateCapacity(newValue) } }
            }
            .onChange(of: expiry) { _, newValue in
                guard newValue != appliedExpiry else { return }
                onExpiryChange?(newValue)
                guard let actions else { return }
                Task { await apply { try await actions.updateExpiry(newValue) } }
            }
            .confirmationDialog(
                "재생 캐시를 비울까요?",
                isPresented: $showsClearConfirmation,
                titleVisibility: .visible
            ) {
                Button("비우기", role: .destructive) {
                    Task { await clearCache() }
                }
                Button("취소", role: .cancel) {}
            } message: {
                Text("내려받아 둔 재생 데이터만 지워져요. 보관함의 원본 파일은 그대로예요.")
            }
    }

    /// 실제 저장소 상태를 불러와 화면에 반영합니다.
    private func loadStatus() async {
        guard let actions, !isLoadingStatus else { return }
        isLoadingStatus = true
        defer { isLoadingStatus = false }
        await apply { try await actions.loadStatus() }
    }

    private func clearCache() async {
        isClearing = true
        defer { isClearing = false }
        if let actions {
            await apply { try await actions.clear() }
        } else {
            await onClear?()
            usedBytes = 0
        }
    }

    /// 액션 결과 스냅샷을 반영합니다. 실패하면 한국어 오류를 보여줍니다.
    private func apply(
        _ operation: () async throws -> PlaybackCacheSettingsSnapshot
    ) async {
        do {
            let snapshot = try await operation()
            appliedCapacity = snapshot.capacity
            appliedExpiry = snapshot.expiry
            capacity = snapshot.capacity
            expiry = snapshot.expiry
            usedBytes = snapshot.usedBytes
            locationText = snapshot.locationText
            freeSpaceText = snapshot.freeSpaceText
            errorMessage = nil
        } catch {
            errorMessage = "재생 캐시 상태를 바꾸지 못했어요. 잠시 후 다시 시도해 주세요."
        }
    }

    private var usedText: String {
        let used = ByteCountFormatter.string(fromByteCount: usedBytes, countStyle: .file)
        if let byteCount = capacity.byteCount {
            let total = ByteCountFormatter.string(fromByteCount: byteCount, countStyle: .file)
            return "\(used) / \(total)"
        }
        return "\(used) / 무제한"
    }

    private var usageFraction: Double? {
        guard let byteCount = capacity.byteCount, byteCount > 0 else {
            return nil
        }
        return min(1, max(0, Double(usedBytes) / Double(byteCount)))
    }
}

/// 더보기 화면에 재생 캐시 진입 행을 얹은 래퍼입니다.
///
/// `VaultMoreView` 본체는 `SearchTrashViews.swift`에 있어 이 작업의 소유
/// 범위 밖이므로, `BrowserViews.swift` 연결 지점에서 이 래퍼로 감싸
/// 진입 행을 추가합니다. 통합 단계에서 목록 안으로 옮길 수 있습니다.
struct VaultMoreWithPlaybackCacheView: View {
    @Bindable var searchViewModel: SearchViewModel
    @Bindable var trashViewModel: TrashViewModel
    var onJump: (SearchJumpTarget) -> Void
    var playbackCacheActions: PlaybackCacheSettingsActions?

    var body: some View {
        VaultMoreView(
            searchViewModel: searchViewModel,
            trashViewModel: trashViewModel,
            onJump: onJump
        )
        .safeAreaInset(edge: .bottom) {
            VStack(spacing: 8) {
                moreLink(title: "압축 해제", systemImage: "archivebox") {
                    ArchiveExtractView()
                }
                moreLink(title: "무결성 검증", systemImage: "checkmark.shield") {
                    IntegrityVerifyView()
                }
                moreLink(title: "MEGA 마이그레이션", systemImage: "arrow.triangle.2.circlepath") {
                    MegaMigrationView()
                }
                moreLink(title: "재생 캐시", systemImage: "play.rectangle.on.rectangle") {
                    PlaybackCacheSettingsView(actions: playbackCacheActions)
                }
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 12)
        }
    }

    private func moreLink(
        title: String,
        systemImage: String,
        @ViewBuilder destination: () -> some View
    ) -> some View {
        NavigationLink {
            destination()
        } label: {
            HStack(spacing: 12) {
                Label(title, systemImage: systemImage)
                Spacer()
                Image(systemName: "chevron.right")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 14)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(title) 열기")
    }
}
