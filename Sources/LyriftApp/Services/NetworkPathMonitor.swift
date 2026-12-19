import Foundation
import Network
import os

/// Injectable network connectivity observer used for auto-retrying failed lyrics fetches on reconnect.
public protocol NetworkPathMonitoring: AnyObject, Sendable {
    func start(onStatusChange: @escaping @Sendable (Bool) -> Void)
    func stop()
}

/// Live `NWPathMonitor` implementation on a dedicated utility queue.
public final class NWNetworkPathMonitor: NetworkPathMonitoring, @unchecked Sendable {
    private let queue = DispatchQueue(label: "com.lyrift.network.pathmonitor", qos: .utility)
    private let monitorLock = OSAllocatedUnfairLock<NWPathMonitor?>(initialState: nil)

    public init() {}

    public func start(onStatusChange: @escaping @Sendable (Bool) -> Void) {
        let newMonitor = NWPathMonitor()
        newMonitor.pathUpdateHandler = { path in
            onStatusChange(path.status == .satisfied)
        }

        let previous = monitorLock.withLock { current -> NWPathMonitor? in
            let old = current
            current = newMonitor
            return old
        }
        previous?.cancel()
        newMonitor.start(queue: queue)
    }

    public func stop() {
        let existing = monitorLock.withLock { current -> NWPathMonitor? in
            let old = current
            current = nil
            return old
        }
        existing?.cancel()
    }
}
