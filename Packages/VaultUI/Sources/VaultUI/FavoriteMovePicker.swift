import SwiftUI
import VaultCore

/// 옮길 칸들입니다.
struct FavoriteMoveRequest: Identifiable {
    let entries: [FavoriteEntry]

    var id: [String] {
        entries.map(\.id)
    }
}

/// 옮겨 갈 즐겨찾기 폴더를 고르는 시트입니다.
struct FavoriteMovePicker: View {
    let viewModel: BrowserViewModel
    let entries: [FavoriteEntry]
    let currentFolderID: String?
    let onMoved: () -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let options = viewModel.favorites.folderOptions(moving: Set(entries.compactMap(\.folderID)))
        NavigationStack {
            VaultList {
                destination("맨 위", systemImage: "star", folderID: nil, depth: 0)
                ForEach(options) { option in
                    destination(option.folder.name, systemImage: "folder.fill", folderID: option.id, depth: option.depth)
                }
            }
            .navigationTitle("\(entries.count)개 옮기기")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("취소") { dismiss() }
                }
            }
        }
        .presentationDetents([.medium, .large])
    }

    private func destination(_ title: String, systemImage: String, folderID: String?, depth: Int) -> some View {
        Button {
            viewModel.moveFavorites(entries, toFolder: folderID)
            dismiss()
            onMoved()
        } label: {
            HStack {
                Label(title, systemImage: systemImage)
                    .foregroundStyle(folderID == currentFolderID ? .secondary : .primary)
                    .padding(.leading, CGFloat(depth) * 16)
                Spacer()
                if folderID == currentFolderID {
                    Text("지금 위치")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .disabled(folderID == currentFolderID)
    }
}
