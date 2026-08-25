//
//  DeviceDisconnectCoordinator.swift
//  Bluesnooze
//

import Foundation
import IOBluetooth

protocol DisconnectRegistration: AnyObject {
    func unregister()
}

protocol DisconnectDevice: AnyObject {
    var address: String { get }

    func isConnected() -> Bool
    func registerForDisconnect(_ handler: @escaping () -> Void) -> DisconnectRegistration?
    func closeConnection() -> IOReturn
}

enum DisconnectOutcome: Equatable {
    case disconnected
    case closeRequestFailed(IOReturn)
    case timedOut
}

struct DisconnectResult: Equatable {
    let address: String
    let outcome: DisconnectOutcome
}

struct DisconnectRuntime {
    let monotonicNow: () -> TimeInterval
    let runLoopOnce: (_ timeout: TimeInterval) -> Void

    static let live = DisconnectRuntime(
        monotonicNow: { ProcessInfo.processInfo.systemUptime },
        runLoopOnce: { timeout in
            guard timeout > 0 else { return }

            let deadlineTimer = Timer(timeInterval: timeout, repeats: false) { _ in }
            RunLoop.current.add(deadlineTimer, forMode: .default)
            defer { deadlineTimer.invalidate() }

            CFRunLoopRunInMode(.defaultMode, timeout, true)
        }
    )
}

final class DeviceDisconnectCoordinator {
    private final class PendingDisconnects {
        var addresses: Set<String>

        init(addresses: Set<String>) {
            self.addresses = addresses
        }
    }

    private let runtime: DisconnectRuntime

    init(runtime: DisconnectRuntime = .live) {
        self.runtime = runtime
    }

    func disconnectAndWait(
        devices: [any DisconnectDevice],
        timeout: TimeInterval
    ) -> [DisconnectResult] {
        let deadline = runtime.monotonicNow() + max(0, timeout)
        let (devicesByAddress, orderedAddresses) = uniqueConnectedDevices(devices)
        guard !orderedAddresses.isEmpty else { return [] }

        let pending = PendingDisconnects(addresses: Set(orderedAddresses))
        let registrations = registerForDisconnects(
            addresses: orderedAddresses,
            devicesByAddress: devicesByAddress,
            pending: pending
        )
        defer { registrations.forEach { $0.unregister() } }

        let closeFailures = requestDisconnects(
            addresses: orderedAddresses,
            devicesByAddress: devicesByAddress,
            pending: pending
        )
        waitForNotifications(pending: pending, deadline: deadline)

        return makeResults(
            addresses: orderedAddresses,
            devicesByAddress: devicesByAddress,
            closeFailures: closeFailures
        )
    }

    private func uniqueConnectedDevices(
        _ devices: [any DisconnectDevice]
    ) -> ([String: any DisconnectDevice], [String]) {
        var devicesByAddress: [String: any DisconnectDevice] = [:]
        var orderedAddresses: [String] = []

        for device in devices where device.isConnected() {
            guard devicesByAddress[device.address] == nil else { continue }
            devicesByAddress[device.address] = device
            orderedAddresses.append(device.address)
        }

        return (devicesByAddress, orderedAddresses)
    }

    private func registerForDisconnects(
        addresses: [String],
        devicesByAddress: [String: any DisconnectDevice],
        pending: PendingDisconnects
    ) -> [any DisconnectRegistration] {
        var registrations: [any DisconnectRegistration] = []

        for address in addresses {
            guard let device = devicesByAddress[address] else { continue }
            let registration = device.registerForDisconnect { [weak device, weak pending] in
                guard let device, !device.isConnected() else { return }
                pending?.addresses.remove(address)
            }
            if let registration {
                registrations.append(registration)
            }
        }

        return registrations
    }

    private func requestDisconnects(
        addresses: [String],
        devicesByAddress: [String: any DisconnectDevice],
        pending: PendingDisconnects
    ) -> [String: IOReturn] {
        var closeFailures: [String: IOReturn] = [:]
        for address in addresses where pending.addresses.contains(address) {
            guard let device = devicesByAddress[address] else { continue }
            guard device.isConnected() else {
                pending.addresses.remove(address)
                continue
            }

            let status = device.closeConnection()
            if status != kIOReturnSuccess {
                closeFailures[address] = status
                pending.addresses.remove(address)
            }
        }

        return closeFailures
    }

    private func waitForNotifications(
        pending: PendingDisconnects,
        deadline: TimeInterval
    ) {
        while !pending.addresses.isEmpty {
            let remaining = deadline - runtime.monotonicNow()
            guard remaining > 0 else { break }
            runtime.runLoopOnce(remaining)
        }
    }

    private func makeResults(
        addresses: [String],
        devicesByAddress: [String: any DisconnectDevice],
        closeFailures: [String: IOReturn]
    ) -> [DisconnectResult] {
        addresses.compactMap { address in
            guard let device = devicesByAddress[address] else { return nil }
            if let status = closeFailures[address] {
                return DisconnectResult(
                    address: address,
                    outcome: .closeRequestFailed(status)
                )
            }
            return DisconnectResult(
                address: address,
                outcome: device.isConnected() ? .timedOut : .disconnected
            )
        }
    }
}
