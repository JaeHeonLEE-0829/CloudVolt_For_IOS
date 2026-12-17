import Network
import Observation

/// 인터넷 연결 상태입니다. 앱 전체가 하나를 함께 봅니다.
@MainActor
@Observable
public final class NetworkStatus {
    public static let shared = NetworkStatus()

    public private(set) var isOnline = true
    /// 데이터 요금이 들지 않고 저데이터 모드도 아닌 연결인지입니다.
    private(set) var isUnmetered = false

    @ObservationIgnored
    private let monitor = NWPathMonitor()

    private init() {
        monitor.pathUpdateHandler = { [weak self] path in
            let isOnline = path.status != .unsatisfied
            let isUnmetered = !path.isExpensive && !path.isConstrained
            Task { @MainActor in
                self?.update(isOnline: isOnline, isUnmetered: isUnmetered)
            }
        }
        monitor.start(queue: .global(qos: .utility))
    }

    private func update(isOnline: Bool, isUnmetered: Bool) {
        self.isUnmetered = isUnmetered
        if self.isOnline != isOnline {
            self.isOnline = isOnline
        }
    }
}
