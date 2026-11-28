import Foundation
import Network
import Combine

@MainActor final class ConnectivityMonitor: ObservableObject {
    @Published private(set) var isConnected = true
    private let monitor = NWPathMonitor()
    private let queue = DispatchQueue(label: "connectivity")

    init() {
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("--offline") {
            isConnected = false
            return
        }
        #endif
        // El monitor avisa en su propia cola; el estado se publica en el actor principal.
        monitor.pathUpdateHandler = { @Sendable [weak self] path in
            let connected = path.status == .satisfied
            Task { @MainActor in self?.isConnected = connected }
        }
        monitor.start(queue: queue)
    }

    deinit { monitor.cancel() }
}
