import SwiftUI

/// 실제 보관함에 연결되지 않은 화면임을 알리는 배너입니다.
///
/// 목(샘플) 데이터가 실제 보관함 내용으로 오인되지 않도록, 실연동
/// 액션이 주입되지 않은 탐색기·전송·검색·휴지통 화면 상단에
/// 표시합니다.
struct SampleDataBannerView: View {
    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)
                .accessibilityHidden(true)
            Text("샘플 데이터예요. 실제 보관함 내용이 아니에요.")
                .font(.subheadline.bold())
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(Color.orange.opacity(0.15))
        .accessibilityElement(children: .combine)
        .accessibilityLabel("샘플 데이터입니다. 실제 보관함 내용이 아닙니다.")
    }
}
