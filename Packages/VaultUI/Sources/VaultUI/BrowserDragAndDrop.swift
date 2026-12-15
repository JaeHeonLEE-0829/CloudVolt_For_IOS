import SwiftUI

extension View {
    /// 탐색기 항목의 끌어서 옮기기입니다. 선택 모드처럼 꺼야 할 때는
    /// 끌기·놓기를 모두 붙이지 않습니다(이슈 #24).
    @ViewBuilder
    func browserDragAndDrop(
        itemID: String,
        isEnabled: Bool,
        onDrop: @escaping ([String]) -> Bool
    ) -> some View {
        if isEnabled {
            draggable(itemID)
                .dropDestination(for: String.self) { ids, _ in
                    onDrop(ids)
                }
        } else {
            self
        }
    }
}
