import Foundation
import Network

/// Theo dõi trạng thái kết nối mạng theo thời gian thực bằng `NWPathMonitor` (không polling, tiết kiệm pin).
@MainActor
final class NetworkMonitor: ObservableObject {
    @Published private(set) var isConnected: Bool = true

    private nonisolated(unsafe) let monitor = NWPathMonitor()
    private let queue = DispatchQueue(label: "com.personal.easilylisten.network-monitor")

    init() {
        monitor.pathUpdateHandler = { [weak self] path in
            let connected = path.status == .satisfied
            Task { @MainActor [weak self] in
                guard let self else { return }
                if self.isConnected != connected {
                    self.isConnected = connected
                }
            }
        }
        monitor.start(queue: queue)
    }

    deinit {
        monitor.cancel()
    }
}
