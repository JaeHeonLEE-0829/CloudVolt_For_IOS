import SwiftUI
import VaultCore

/// 설정 화면에 두는 "압축 비밀번호" 줄입니다.
struct ArchivePasswordsLink: View {
    let browserViewModel: BrowserViewModel

    var body: some View {
        if let vault = browserViewModel.actions.archiveExtract?.passwordVault {
            NavigationLink {
                ArchivePasswordsView(vault: vault, authenticate: browserViewModel.actions.authenticate)
            } label: {
                Label("압축 비밀번호", systemImage: "key")
            }
        }
    }
}

/// 저장한 압축 비밀번호를 관리하는 화면입니다. 비밀번호는 본인 확인 뒤에만 보여 줍니다.
struct ArchivePasswordsView: View {
    let vault: ArchivePasswordVault
    let authenticate: @Sendable (_ reason: String) async throws -> Bool

    /// 추가하거나 이름을 바꾸는 시트입니다.
    private struct EditTarget: Identifiable {
        /// 이름을 바꿀 비밀번호입니다. 새로 추가할 때는 `nil`입니다.
        var label: String?
        var id: String { label ?? "" }
    }

    private struct RevealedPassword {
        var label: String
        var password: String
    }

    @State private var labels: [String] = []
    @State private var hasLoaded = false
    @State private var editTarget: EditTarget?
    @State private var deleteTarget: String?
    @State private var revealed: RevealedPassword?
    @State private var errorMessage: String?
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        VaultList {
            Section {
                ForEach(labels, id: \.self) { label in
                    row(label)
                }
            } footer: {
                Text(footerText)
            }
        }
        .navigationTitle("압축 비밀번호")
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button("추가", systemImage: "plus") { editTarget = EditTarget() }
            }
        }
        .task { await reload() }
        .onChange(of: scenePhase) { _, phase in
            if phase != .active {
                revealed = nil
            }
        }
        .sheet(item: $editTarget, onDismiss: { Task { await reload() } }, content: { target in
            ArchivePasswordEditView(vault: vault, label: target.label)
        })
        .alert(
            "비밀번호를 지울까요?",
            isPresented: isPresented($deleteTarget),
            presenting: deleteTarget
        ) { label in
            Button("지우기", role: .destructive) {
                Task { await remove(label) }
            }
            Button("취소", role: .cancel) {}
        } message: { label in
            Text("‘\(label)’ 비밀번호를 이 기기에서 지워요. 되돌릴 수 없어요.")
        }
        .alert(
            revealed?.label ?? "",
            isPresented: isPresented($revealed),
            presenting: revealed
        ) { _ in
            Button("닫기", role: .cancel) {}
        } message: { revealed in
            Text(revealed.password)
        }
        .alert("문제가 생겼어요", isPresented: isPresented($errorMessage), presenting: errorMessage) { _ in
            Button("확인") {}
        } message: { message in
            Text(message)
        }
    }

    private var footerText: String {
        let explanation = "암호가 걸린 압축 파일을 열 때 최근에 쓴 비밀번호부터 자동으로 넣어 봐요. 이 기기에만 저장돼요."
        return hasLoaded && labels.isEmpty ? "저장한 비밀번호가 없어요. \(explanation)" : explanation
    }

    private func row(_ label: String) -> some View {
        Menu {
            Button("비밀번호 보기", systemImage: "eye") {
                Task { await reveal(label) }
            }
            Button("이름 바꾸기", systemImage: "pencil") { editTarget = EditTarget(label: label) }
            Button("지우기", systemImage: "trash", role: .destructive) { deleteTarget = label }
        } label: {
            HStack {
                Label(label, systemImage: "key.fill")
                Spacer()
                Image(systemName: "ellipsis")
                    .accessibilityHidden(true)
            }
            .contentShape(Rectangle())
        }
    }

    private func isPresented(_ value: Binding<(some Sendable)?>) -> Binding<Bool> {
        Binding(
            get: { value.wrappedValue != nil },
            set: { if !$0 { value.wrappedValue = nil } }
        )
    }

    private func reload() async {
        do {
            labels = try await vault.list()
            hasLoaded = true
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func remove(_ label: String) async {
        do {
            try await vault.remove(label: label)
        } catch {
            errorMessage = error.localizedDescription
        }
        await reload()
    }

    private func reveal(_ label: String) async {
        do {
            guard try await authenticate("저장한 비밀번호를 보려면 본인 확인이 필요해요.") else {
                errorMessage = "본인 확인에 실패했어요. 다시 시도해 주세요."
                return
            }
            if let password = try await vault.password(label: label) {
                revealed = RevealedPassword(label: label, password: password)
            }
        } catch is CancellationError {
            // 사용자가 직접 취소했으므로 알리지 않습니다.
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}

/// 비밀번호를 추가하거나 이름을 바꾸는 시트입니다.
private struct ArchivePasswordEditView: View {
    let vault: ArchivePasswordVault
    /// 이름을 바꿀 비밀번호입니다. 새로 추가할 때는 `nil`입니다.
    let label: String?

    @State private var name: String
    @State private var password = ""
    @State private var isSaving = false
    @State private var errorMessage: String?
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme

    init(vault: ArchivePasswordVault, label: String?) {
        self.vault = vault
        self.label = label
        _name = State(initialValue: label ?? "")
    }

    var body: some View {
        NavigationStack {
            VaultList {
                Section {
                    TextField("비밀번호 이름", text: $name)
                    if label == nil {
                        ArchivePasswordField(password: $password)
                    }
                    if let errorMessage {
                        Label(errorMessage, systemImage: "exclamationmark.triangle")
                            .foregroundStyle(CloudVaultDesignTokens.warning(for: colorScheme))
                    }
                }
            }
            .navigationTitle(label == nil ? "비밀번호 추가" : "이름 바꾸기")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("취소") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("저장") {
                        Task { await save() }
                    }
                    .disabled(isSaving || name.isEmpty || (label == nil && password.isEmpty))
                }
            }
        }
    }

    private func save() async {
        isSaving = true
        defer { isSaving = false }
        do {
            if let label {
                try await vault.rename(label: label, to: name)
            } else {
                try await vault.add(label: name, password: password)
            }
            dismiss()
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}

/// 압축 비밀번호 입력칸입니다. iOS는 가린 입력칸에서 한글 키보드를 막으므로 보이게 바꿀 수 있습니다.
struct ArchivePasswordField: View {
    @Binding var password: String
    @State private var isVisible = false

    var body: some View {
        HStack {
            Group {
                if isVisible {
                    TextField("압축 비밀번호", text: $password)
                } else {
                    SecureField("압축 비밀번호", text: $password)
                }
            }
            .setupPlainTextInput()
            Button(
                isVisible ? "비밀번호 가리기" : "비밀번호 표시",
                systemImage: isVisible ? "eye.slash" : "eye"
            ) {
                isVisible.toggle()
            }
            .labelStyle(.iconOnly)
            .buttonStyle(.borderless)
        }
    }
}
