import SwiftUI
import VaultAppleAdapters

/// 잠금 화면·배너에 표시되는 전송 Live Activity 화면입니다.
struct TransferLockScreenView: View {
    var state: CloudVaultTransferAttributes.ContentState

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                TransferDirectionIcon(state: state)
                    .font(.title2)
                VStack(alignment: .leading, spacing: 2) {
                    Text(state.batchTitle)
                        .font(.headline)
                        .lineLimit(1)
                    Text(TransferActivityText.summary(state: state))
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer()
                Text(state.progressPercentText)
                    .font(.title3.bold())
                    .monospacedDigit()
            }
            ProgressView(value: state.progress)
                .progressViewStyle(.linear)
            HStack {
                Text(TransferActivityText.byteSummary(state: state))
                Spacer()
                if let etaText = TransferActivityText.etaText(state: state) {
                    Text(etaText)
                }
            }
            .font(.caption)
            .foregroundStyle(.secondary)
            .monospacedDigit()
        }
        .padding(16)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(
            "\(state.batchTitle), \(TransferActivityText.summary(state: state)), "
                + "\(state.progressPercentText) 진행됨"
        )
    }
}

/// Live Activity 표시 문자열을 만드는 도우미입니다.
enum TransferActivityText {
    /// 예: `업로드 중 · 남은 파일 3개`
    static func summary(state: CloudVaultTransferAttributes.ContentState) -> String {
        guard state.hasRemainingWork else {
            return "\(state.directionTitle) 완료"
        }
        if state.activeFileCount > 0 {
            return "\(state.directionTitle) 중 · 남은 파일 \(state.remainingFileCount)개"
        }
        return "\(state.directionTitle) 대기 중 · 남은 파일 \(state.remainingFileCount)개"
    }

    /// 예: `12.3MB / 45.6MB`
    static func byteSummary(state: CloudVaultTransferAttributes.ContentState) -> String {
        "\(byteText(state.transferredBytes)) / \(byteText(state.totalBytes))"
    }

    /// 예: `약 3분 남음`. 추정값이 없으면 `nil`입니다.
    static func etaText(state: CloudVaultTransferAttributes.ContentState) -> String? {
        guard let etaSeconds = state.etaSeconds, etaSeconds > 0 else {
            return nil
        }
        if etaSeconds < 60 {
            return "약 \(max(Int(etaSeconds.rounded()), 1))초 남음"
        }
        if etaSeconds < 3_600 {
            return "약 \(Int((etaSeconds / 60).rounded()))분 남음"
        }
        let hours = Int(etaSeconds / 3_600)
        let minutes = Int((etaSeconds.truncatingRemainder(dividingBy: 3_600) / 60).rounded())
        return minutes > 0 ? "약 \(hours)시간 \(minutes)분 남음" : "약 \(hours)시간 남음"
    }

    private static func byteText(_ bytes: Int64) -> String {
        let formatter = ByteCountFormatter()
        formatter.countStyle = .file
        formatter.allowedUnits = [.useKB, .useMB, .useGB, .useTB]
        formatter.includesUnit = true
        formatter.isAdaptive = true
        return formatter.string(fromByteCount: max(bytes, 0))
    }
}

#Preview {
    TransferLockScreenView(
        state: CloudVaultTransferAttributes.ContentState(
            state: TransferLiveActivityState(
                batchTitle: "사진 올리기",
                direction: .upload,
                progress: 0.42,
                transferredBytes: 12_300_000,
                totalBytes: 29_300_000,
                activeFileCount: 2,
                remainingFileCount: 3,
                etaSeconds: 180
            )
        )
    )
    .background(.black)
    .foregroundStyle(.white)
}
