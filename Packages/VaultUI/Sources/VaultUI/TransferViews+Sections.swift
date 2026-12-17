import SwiftUI
import UIKit
import VaultCore

/// 전송 목록의 요약·설정·배치 섹션입니다.
extension TransferListView {
    var summarySection: some View {
        Section {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text(viewModel.summaryTitle)
                        .font(.headline)
                    if viewModel.hasActiveTransfers {
                        Spacer()
                        Text("\(Int((viewModel.overallProgress * 100).rounded()))%")
                            .font(.headline.monospacedDigit())
                            .foregroundStyle(CloudVaultDesignTokens.primaryAccent)
                    }
                }
                if viewModel.hasActiveTransfers {
                    ProgressView(value: viewModel.overallProgress)
                        .tint(CloudVaultDesignTokens.primaryAccent)
                        .accessibilityLabel("전체 전송 진행률")
                        .accessibilityValue(
                            "\(Int((viewModel.overallProgress * 100).rounded()))퍼센트"
                        )
                    HStack(spacing: 12) {
                        Label(viewModel.speedText, systemImage: "gauge.with.dots.needle.33percent")
                        Label(viewModel.etaText, systemImage: "clock")
                        Label("남은 \(viewModel.remainingItemCount)개", systemImage: "doc.on.doc")
                    }
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                }
                if viewModel.hasActiveTransfers || viewModel.snapshot.isPaused {
                    HStack(spacing: 12) {
                        if viewModel.snapshot.isPaused {
                            Button {
                                Task { await viewModel.resumeAll() }
                            } label: {
                                Label("모두 재개", systemImage: "play.fill")
                            }
                            .buttonStyle(.borderedProminent)
                            .foregroundStyle(CloudVaultDesignTokens.onAccent)
                        } else {
                            Button {
                                Task { await viewModel.pauseAll() }
                            } label: {
                                Label("모두 일시정지", systemImage: "pause.fill")
                            }
                            .buttonStyle(.bordered)
                        }
                    }
                }
            }
            .padding(.vertical, 4)
        }
    }

    var settingsSection: some View {
        Section("성능과 속도 제한") {
            Picker("성능 단계", selection: perfLevelIndex) {
                ForEach(TransferPerfLevel.allCasesForUI.indices, id: \.self) { index in
                    let level = TransferPerfLevel.allCasesForUI[index]
                    Text("\(level.koreanTitle) · 동시 \(level.maxConcurrentTransfers)개")
                        .tag(index)
                }
            }
            .accessibilityLabel("전송 성능 단계")
            rateLimitRow(
                title: "업로드 제한",
                text: $uploadLimitText,
                direction: .upload
            )
            rateLimitRow(
                title: "다운로드 제한",
                text: $downloadLimitText,
                direction: .download
            )
            Text("속도 제한을 비워 두면 제한 없이 전송해요.")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
    }

    /// 코어 열거형의 `Hashable`/`CaseIterable` 여부를 가정하지 않도록
    /// 인덱스 기반 선택을 씁니다.
    var perfLevelIndex: Binding<Int> {
        Binding(
            get: {
                TransferPerfLevel.allCasesForUI.firstIndex(of: viewModel.perfLevel) ?? 0
            },
            set: { index in
                let levels = TransferPerfLevel.allCasesForUI
                guard levels.indices.contains(index) else {
                    return
                }
                Task { await viewModel.setPerfLevel(levels[index]) }
            }
        )
    }

    func rateLimitRow(
        title: String,
        text: Binding<String>,
        direction: TransferDirection
    ) -> some View {
        HStack(spacing: 8) {
            Text(title)
            Spacer()
            TextField("제한 없음", text: text)
                .multilineTextAlignment(.trailing)
                .frame(maxWidth: 110)
            #if os(iOS)
                .keyboardType(.decimalPad)
            #endif
                .accessibilityLabel("\(title) MB/s, 비우면 제한 없음")
            Text("MB/s")
                .foregroundStyle(.secondary)
            Button("적용") {
                applyRateLimit(direction: direction, text: text.wrappedValue)
            }
            .accessibilityLabel("\(title) 적용")
        }
    }

    func applyRateLimit(direction: TransferDirection, text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        let value = trimmed.isEmpty ? nil : Double(trimmed.replacingOccurrences(of: ",", with: "."))
        if !trimmed.isEmpty, value == nil {
            Task {
                await viewModel.setRateLimit(direction: direction, megabytesPerSecond: -1)
            }
            return
        }
        Task {
            await viewModel.setRateLimit(direction: direction, megabytesPerSecond: value)
            syncLimitFields()
        }
    }

    func syncLimitFields() {
        uploadLimitText = viewModel.uploadLimitMegabytesPerSecond
            .map { Self.limitText($0) } ?? ""
        downloadLimitText = viewModel.downloadLimitMegabytesPerSecond
            .map { Self.limitText($0) } ?? ""
    }

    static func limitText(_ value: Double) -> String {
        value == value.rounded() ? String(Int(value)) : String(value)
    }

    /// 저장한 위치를 보여 주고, 누르면 그 폴더를 엽니다.
    @ViewBuilder
    private func locationRow(_ batch: TransferBatch) -> some View {
        if batch.direction == .download {
            // 위치 기록이 없는 배치는 0.2.7이 앱 문서 폴더에 받은 것입니다.
            locationButton("저장 위치", folder: batch.destinationDisplay ?? "나의 \(UIDevice.current.model) › CloudVault") {
                Task { await viewModel.openDestination(of: batch) }
            }
            .accessibilityHint("파일 앱에서 폴더를 열어요")
        } else if let destination = batch.destinationDisplay, let path = batch.uploadFolderPath {
            locationButton("올릴 위치", folder: destination) {
                onOpenVaultFolder(path)
            }
            .accessibilityHint("보관함에서 폴더를 열어요")
        }
    }

    private func locationButton(_ title: String, folder: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack {
                Label {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(title)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Text(folder)
                            .foregroundStyle(.primary)
                    }
                } icon: {
                    Image(systemName: "folder")
                }
                Spacer()
                Text("열기")
            }
        }
    }

    func batchSection(_ batch: TransferBatch) -> some View {
        Section {
            locationRow(batch)
            ForEach(batch.items) { item in
                TransferItemRow(viewModel: viewModel, item: item)
            }
        } header: {
            HStack(spacing: 8) {
                Image(systemName: batch.direction.systemImage)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(batch.title)
                        .font(.headline)
                        .foregroundStyle(.primary)
                    Text(
                        "\(batch.direction.koreanTitle) · \(batch.state.koreanTitle) · "
                            + "\(batch.completedCount)개 완료"
                            + (batch.failedCount > 0 ? " · \(batch.failedCount)개 실패" : "")
                    )
                    .font(.caption)
                    .foregroundStyle(.secondary)
                }
                Spacer()
                Text("\(Int((batch.progress * 100).rounded()))%")
                    .font(.subheadline.monospacedDigit())
                Menu {
                    Button {
                        Task { await viewModel.pause(batchID: batch.id) }
                    } label: {
                        Label("배치 일시정지", systemImage: "pause.fill")
                    }
                    Button {
                        Task { await viewModel.resume(batchID: batch.id) }
                    } label: {
                        Label("배치 재개", systemImage: "play.fill")
                    }
                    Button(role: .destructive) {
                        Task { await viewModel.cancel(batchID: batch.id) }
                    } label: {
                        Label("배치 취소", systemImage: "xmark.circle")
                    }
                } label: {
                    Image(systemName: "ellipsis.circle")
                }
                .accessibilityLabel("\(batch.title) 배치 동작")
            }
            .textCase(nil)
        }
    }
}
