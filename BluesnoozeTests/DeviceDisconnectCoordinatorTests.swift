//
//  DeviceDisconnectCoordinatorTests.swift
//  BluesnoozeTests
//

import IOBluetooth
import XCTest
@testable import Bluesnooze

final class DeviceDisconnectCoordinatorTests: XCTestCase {
    func testEmptyAndDisconnectedInputsDoNothing() {
        let runtime = TestRuntime()
        let disconnected = TestDevice(address: "disconnected", connected: false)
        let coordinator = DeviceDisconnectCoordinator(runtime: runtime.value)

        XCTAssertEqual(
            coordinator.disconnectAndWait(devices: [disconnected], timeout: 5),
            []
        )
        XCTAssertEqual(disconnected.registerCallCount, 0)
        XCTAssertEqual(disconnected.closeCallCount, 0)
        XCTAssertEqual(runtime.runCallCount, 0)
        XCTAssertEqual(coordinator.disconnectAndWait(devices: [], timeout: 5), [])
    }

    func testRegistersEveryDeviceBeforeClosingAndDeduplicatesAddresses() {
        let events = EventRecorder()
        let first = TestDevice(address: "first", events: events)
        let duplicate = TestDevice(address: "first", events: events)
        let second = TestDevice(address: "second", events: events)
        let runtime = TestRuntime()
        runtime.onRun = { _ in
            first.notifyDisconnected()
            second.notifyDisconnected()
        }

        let results = DeviceDisconnectCoordinator(runtime: runtime.value).disconnectAndWait(
            devices: [first, duplicate, second],
            timeout: 5
        )

        XCTAssertEqual(
            events.values,
            ["register:first", "register:second", "close:first", "close:second"]
        )
        XCTAssertEqual(results.map(\.address), ["first", "second"])
        XCTAssertEqual(duplicate.registerCallCount, 0)
        XCTAssertEqual(duplicate.closeCallCount, 0)
    }

    func testNotificationsCompleteMultipleDisconnectsEarly() {
        let first = TestDevice(address: "first")
        let second = TestDevice(address: "second")
        let runtime = TestRuntime()
        runtime.onRun = { _ in
            first.notifyDisconnected()
            second.notifyDisconnected()
        }

        let results = DeviceDisconnectCoordinator(runtime: runtime.value).disconnectAndWait(
            devices: [first, second],
            timeout: 5
        )

        XCTAssertEqual(
            results,
            [
                DisconnectResult(address: "first", outcome: .disconnected),
                DisconnectResult(address: "second", outcome: .disconnected),
            ]
        )
        XCTAssertEqual(runtime.runCallCount, 1)
        XCTAssertEqual(first.registration.unregisterCallCount, 1)
        XCTAssertEqual(second.registration.unregisterCallCount, 1)
    }

    func testCloseFailureDoesNotHoldSessionOpen() {
        let failed = TestDevice(address: "failed", closeStatus: 42)
        let successful = TestDevice(address: "successful")
        let runtime = TestRuntime()
        runtime.onRun = { _ in successful.notifyDisconnected() }

        let results = DeviceDisconnectCoordinator(runtime: runtime.value).disconnectAndWait(
            devices: [failed, successful],
            timeout: 5
        )

        XCTAssertEqual(
            results,
            [
                DisconnectResult(address: "failed", outcome: .closeRequestFailed(42)),
                DisconnectResult(address: "successful", outcome: .disconnected),
            ]
        )
        XCTAssertEqual(runtime.runCallCount, 1)
        XCTAssertEqual(failed.registration.unregisterCallCount, 1)
        XCTAssertEqual(successful.registration.unregisterCallCount, 1)
    }

    func testPartialCompletionUsesSharedTimeout() {
        let completed = TestDevice(address: "completed")
        let timedOut = TestDevice(address: "timed-out")
        let runtime = TestRuntime()
        runtime.onRun = { timeout in
            if runtime.runCallCount == 1 {
                runtime.now += 1
                completed.notifyDisconnected()
            } else {
                runtime.now += timeout
            }
        }

        let results = DeviceDisconnectCoordinator(runtime: runtime.value).disconnectAndWait(
            devices: [completed, timedOut],
            timeout: 5
        )

        XCTAssertEqual(
            results,
            [
                DisconnectResult(address: "completed", outcome: .disconnected),
                DisconnectResult(address: "timed-out", outcome: .timedOut),
            ]
        )
        XCTAssertEqual(runtime.runCallCount, 2)
        XCTAssertEqual(runtime.requestedTimeouts, [5, 4])
        XCTAssertEqual(completed.registration.unregisterCallCount, 1)
        XCTAssertEqual(timedOut.registration.unregisterCallCount, 1)
    }

    func testMissingRegistrationsWaitForDeadlineAndUseFinalState() {
        let disconnected = TestDevice(address: "disconnected", registrationAvailable: false)
        let timedOut = TestDevice(address: "timed-out", registrationAvailable: false)
        let runtime = TestRuntime()
        runtime.onRun = { timeout in
            disconnected.connected = false
            runtime.now += timeout
        }

        let results = DeviceDisconnectCoordinator(runtime: runtime.value).disconnectAndWait(
            devices: [disconnected, timedOut],
            timeout: 5
        )

        XCTAssertEqual(
            results,
            [
                DisconnectResult(address: "disconnected", outcome: .disconnected),
                DisconnectResult(address: "timed-out", outcome: .timedOut),
            ]
        )
        XCTAssertEqual(runtime.runCallCount, 1)
        XCTAssertEqual(disconnected.closeCallCount, 1)
        XCTAssertEqual(timedOut.closeCallCount, 1)
        XCTAssertEqual(disconnected.registration.unregisterCallCount, 0)
        XCTAssertEqual(timedOut.registration.unregisterCallCount, 0)
    }

    func testDisconnectDuringRegistrationAvoidsRedundantClose() {
        let device = TestDevice(address: "racing")
        device.onRegister = { device.notifyDisconnected() }
        let runtime = TestRuntime()

        let results = DeviceDisconnectCoordinator(runtime: runtime.value).disconnectAndWait(
            devices: [device],
            timeout: 5
        )

        XCTAssertEqual(
            results,
            [DisconnectResult(address: "racing", outcome: .disconnected)]
        )
        XCTAssertEqual(device.closeCallCount, 0)
        XCTAssertEqual(runtime.runCallCount, 0)
        XCTAssertEqual(device.registration.unregisterCallCount, 1)
    }

    func testNotificationDoesNotCompleteWhileDeviceStillReportsConnected() {
        let device = TestDevice(address: "connected")
        let runtime = TestRuntime()
        runtime.onRun = { timeout in
            device.sendNotification()
            runtime.now += timeout
        }

        let results = DeviceDisconnectCoordinator(runtime: runtime.value).disconnectAndWait(
            devices: [device],
            timeout: 5
        )

        XCTAssertEqual(
            results,
            [DisconnectResult(address: "connected", outcome: .timedOut)]
        )
        XCTAssertEqual(device.registration.unregisterCallCount, 1)
    }
}

private final class TestRegistration: DisconnectRegistration {
    var unregisterCallCount = 0

    func unregister() {
        unregisterCallCount += 1
    }
}

private final class TestDevice: DisconnectDevice {
    let address: String
    var connected: Bool
    let registration = TestRegistration()
    var onRegister: (() -> Void)?

    private let closeStatus: IOReturn
    private let registrationAvailable: Bool
    private let recordEvent: (String) -> Void
    private var disconnectHandler: (() -> Void)?

    private(set) var registerCallCount = 0
    private(set) var closeCallCount = 0

    init(
        address: String,
        connected: Bool = true,
        closeStatus: IOReturn = kIOReturnSuccess,
        registrationAvailable: Bool = true,
        events: EventRecorder? = nil
    ) {
        self.address = address
        self.connected = connected
        self.closeStatus = closeStatus
        self.registrationAvailable = registrationAvailable
        recordEvent = { event in events?.values.append(event) }
    }

    func isConnected() -> Bool {
        connected
    }

    func registerForDisconnect(_ handler: @escaping () -> Void) -> DisconnectRegistration? {
        registerCallCount += 1
        recordEvent("register:\(address)")
        disconnectHandler = handler
        onRegister?()
        return registrationAvailable ? registration : nil
    }

    func closeConnection() -> IOReturn {
        closeCallCount += 1
        recordEvent("close:\(address)")
        return closeStatus
    }

    func sendNotification() {
        disconnectHandler?()
    }

    func notifyDisconnected() {
        connected = false
        sendNotification()
    }
}

private final class EventRecorder {
    var values: [String] = []
}

private final class TestRuntime {
    var now: TimeInterval = 0
    var onRun: ((TimeInterval) -> Void)?
    private(set) var requestedTimeouts: [TimeInterval] = []

    var runCallCount: Int {
        requestedTimeouts.count
    }

    var value: DisconnectRuntime {
        DisconnectRuntime(
            monotonicNow: { [weak self] in self?.now ?? 0 },
            runLoopOnce: { [weak self] timeout in
                guard let self else { return }
                self.requestedTimeouts.append(timeout)
                self.onRun?(timeout)
            }
        )
    }
}
