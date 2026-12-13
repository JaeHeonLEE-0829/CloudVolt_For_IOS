import ActivityKit
import SwiftUI
import VaultAppleAdapters
import WidgetKit

/// CloudVault 위젯 익스텐션 진입점입니다.
///
/// 전송 Live Activity(잠금 화면·Dynamic Island)만 제공합니다.
/// 속성 타입은 메인 앱 어댑터와 같은
/// `CloudVaultTransferAttributes`를 써야 시스템이 짝을 맞춥니다.
/// 이 타깃은 `VaultAppleAdapters`만 링크하며 `VLCKit`/`librclone`을
/// 절대 포함하지 않습니다(메모리 상한 준수).
@main
struct CloudVaultWidgets: WidgetBundle {
    var body: some Widget {
        TransferLiveActivityWidget()
    }
}

/// 전송 진행률 Live Activity 위젯입니다.
struct TransferLiveActivityWidget: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: CloudVaultTransferAttributes.self) { context in
            TransferLockScreenView(state: context.state)
                .activityBackgroundTint(Color.black.opacity(0.65))
                .activitySystemActionForegroundColor(.white)
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    TransferDirectionIcon(state: context.state)
                        .font(.title3)
                        .padding(.leading, 4)
                }
                DynamicIslandExpandedRegion(.trailing) {
                    Text(context.state.progressPercentText)
                        .font(.title3.bold())
                        .monospacedDigit()
                        .padding(.trailing, 4)
                }
                DynamicIslandExpandedRegion(.center) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(context.state.batchTitle)
                            .font(.headline)
                            .lineLimit(1)
                        Text(TransferActivityText.summary(state: context.state))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
                DynamicIslandExpandedRegion(.bottom) {
                    VStack(spacing: 6) {
                        ProgressView(value: context.state.progress)
                            .progressViewStyle(.linear)
                        HStack {
                            Text(TransferActivityText.byteSummary(state: context.state))
                            Spacer()
                            if let etaText = TransferActivityText.etaText(state: context.state) {
                                Text(etaText)
                            }
                        }
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                    }
                }
            } compactLeading: {
                TransferDirectionIcon(state: context.state)
            } compactTrailing: {
                Text(context.state.progressPercentText)
                    .monospacedDigit()
            } minimal: {
                TransferDirectionIcon(state: context.state)
            }
            .keylineTint(.accentColor)
        }
    }
}

/// 업로드·다운로드 방향 아이콘입니다.
struct TransferDirectionIcon: View {
    var state: CloudVaultTransferAttributes.ContentState

    var body: some View {
        Image(systemName: state.isUpload ? "arrow.up.circle.fill" : "arrow.down.circle.fill")
            .foregroundStyle(.tint)
            .accessibilityLabel(state.directionTitle)
    }
}
