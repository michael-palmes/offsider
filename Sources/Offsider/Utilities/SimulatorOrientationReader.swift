import Foundation
import FBSimulatorControl
import OffsiderCore

@MainActor
struct SimulatorOrientationReader {
    static func currentOrientation(
        simulatorUDID: String,
        screenID: Int = 1,
        logger: OffsiderLogger
    ) async -> SimulatorOrientation? {
        do {
            guard let simulator = try await cachedSimulator(udid: simulatorUDID, logger: logger) else {
                logger.info().log("Orientation probe: simulator \(simulatorUDID) not found")
                return nil
            }
            return await currentOrientation(of: simulator, screenID: screenID, logger: logger)
        } catch {
            logger.info().log("Orientation probe failed: \(error)")
            return nil
        }
    }

    /// Readings one scope shares, such as a gesture preset sizing itself to the screen and then mapping its points; nil reads every time.
    @TaskLocal static var sharedReadings: SharedReadings?

    @MainActor
    final class SharedReadings {
        fileprivate var values: [String: SimulatorOrientation] = [:]
    }

    /// `screenID` is the active display's, from the device type profile; 1 on a device with one display.
    static func currentOrientation(of simulator: FBSimulator, screenID: Int = 1, logger: OffsiderLogger) async -> SimulatorOrientation? {
        let key = "\(simulator.udid)#\(screenID)"
        if let known = sharedReadings?.values[key] {
            return known
        }
        let read = await probeOrientation(of: simulator, screenID: screenID, logger: logger)
        if let read {
            sharedReadings?.values[key] = read
        }
        return read
    }

    private static func probeOrientation(of simulator: FBSimulator, screenID: Int, logger: OffsiderLogger) async -> SimulatorOrientation? {
        await Timings.measure("orientation") {
            guard let id = UInt32(exactly: screenID) else { return nil }
            let udid = simulator.udid
            if !servesOrientation, (try? IOSBackend.keepsInputWarm()) == true,
               let raw = await HIDBroker.offMain({ askBroker(simulatorUDID: udid, screenID: id) }) {
                logger.info().log("Orientation probe: screen \(id) uiOrientation=\(raw) from the input broker")
                return mapUIOrientation(raw)
            }
            return await readRawOrientation(of: simulator, screenID: id, logger: logger).flatMap(mapUIOrientation)
        }
    }

    /// Set in the HID broker, which answers other commands' reads and so never asks itself.
    static var servesOrientation = false

    /// The broker's answer to an `orientation` request: a read through the screen this process keeps.
    static func rawOrientation(simulatorUDID: String, screenID: UInt32, logger: OffsiderLogger) async -> UInt32? {
        guard let simulator = try? await cachedSimulator(udid: simulatorUDID, logger: logger) else { return nil }
        return await readRawOrientation(of: simulator, screenID: screenID, logger: logger)
    }

    /// The simulator's render server keeps memory for each process that opens a `SimDeviceScreen` until it shuts down, so a process opens one per display and reads through it for its whole life.
    private static var heldScreens: [String: AnyObject] = [:]

    private static func readRawOrientation(of simulator: FBSimulator, screenID: UInt32, logger: OffsiderLogger) async -> UInt32? {
        do {
            try FBSimulatorControlFrameworkLoader.xcodeFrameworks.loadPrivateFrameworks(logger)
        } catch {
            logger.info().log("Orientation probe failed: \(error)")
            return nil
        }
        guard let device = sendObject(simulator, selector: "device") else {
            logger.info().log("Orientation probe: simulator device unavailable")
            return nil
        }
        let key = "\(simulator.udid)#\(screenID)"
        guard let screenDevice = heldScreens[key] ?? makeScreen(for: device, screenID: screenID, logger: logger) else { return nil }
        heldScreens[key] = screenDevice
        let raw = await retryingRead(attempts: screenReadAttempts, delay: screenReadRetryDelay) {
            readOrientation(from: screenDevice, screenID: screenID, logger: logger)
        }
        if raw == nil { heldScreens[key] = nil }
        return raw
    }

    /// SimulatorKit's screen can be briefly unavailable or unsettled on a busy Mac: a mappable read wins, else the last read, else nil, which means the screen never answered.
    static func retryingRead(attempts: Int, delay: Duration, read: () -> UInt32?) async -> UInt32? {
        var lastRead: UInt32?
        for attempt in 1...attempts {
            if let raw = read() {
                if mapUIOrientation(raw) != nil { return raw }
                lastRead = raw
            }
            if attempt < attempts {
                try? await Task.sleep(for: delay)
            }
        }
        return lastRead
    }

    private static let screenReadAttempts = 4
    private static let screenReadRetryDelay: Duration = .milliseconds(200)
    nonisolated static let askMilliseconds = 1_500

    /// One `orientation` request to a running broker: no broker started, none replaced, and any failure is nil.
    nonisolated static func askBroker(simulatorUDID: String, screenID: UInt32) -> UInt32? {
        guard let endpoint = try? HIDBroker.endpointPath(simulatorUDID: simulatorUDID), HIDBroker.liveness(endpoint: endpoint) == .alive else { return nil }
        return askBroker(endpoint: endpoint, screenID: screenID)
    }

    nonisolated static func askBroker(endpoint: String, screenID: UInt32, connector: (String) throws -> Int32 = HIDBroker.connect(to:)) -> UInt32? {
        var request = HIDBrokerRequest(op: .orientation)
        request.screenID = screenID
        guard var data = try? JSONEncoder().encode(request),
              let descriptor = try? connector(endpoint) else { return nil }
        defer { Darwin.close(descriptor) }
        data.append(0x0A)
        guard (try? HIDBroker.configureReceiveTimeout(descriptor, milliseconds: askMilliseconds)) != nil,
              let handshake = try? HIDBroker.readMessage(from: descriptor, withinMilliseconds: askMilliseconds),
              (try? JSONDecoder().decode(HIDBrokerHandshake.self, from: handshake))?.ready == true,
              let reply = try? HIDBroker.exchange(data, on: descriptor, timeoutMilliseconds: askMilliseconds) else { return nil }
        return reply.orientation
    }

    private static func makeScreen(for device: AnyObject, screenID: UInt32, logger: OffsiderLogger) -> AnyObject? {
        guard let screenClass = NSClassFromString("SimulatorKit.SimDeviceScreen") as? NSObject.Type else {
            logger.info().log("Orientation probe: SimulatorKit.SimDeviceScreen unavailable")
            return nil
        }

        let initSelector = NSSelectorFromString("initWithDevice:screenID:")
        do {
            try PrivateAPIGuard.requireMethod(object_getClass(screenClass)!, NSSelectorFromString("alloc"), encoding: Encodings.alloc, framework: "SimulatorKit")
            try PrivateAPIGuard.requireMethod(screenClass, initSelector, encoding: Encodings.initWithDeviceScreenID, framework: "SimulatorKit")
            try PrivateAPIGuard.requireMethod(screenClass, NSSelectorFromString("screen"), encoding: Encodings.screen, framework: "SimulatorKit")
        } catch {
            logger.info().log("Orientation probe: \(error.localizedDescription)")
            return nil
        }
        guard let screenDevice = makeScreen(screenClass, device: device, screenID: screenID, selector: initSelector) else {
            logger.info().log("Orientation probe: SimDeviceScreen could not be made for screen \(screenID)")
            return nil
        }
        Timings.record("orientation-screen-made", seconds: 0)
        return screenDevice
    }

    private static func readOrientation(from screenDevice: AnyObject, screenID: UInt32, logger: OffsiderLogger) -> UInt32? {
        guard let screen = sendObject(screenDevice, selector: "screen") else {
            logger.info().log("Orientation probe: screen unavailable")
            return nil
        }

        do {
            try PrivateAPIGuard.requireMessage(to: screen, NSSelectorFromString("screenProperties"), encoding: Encodings.screenProperties, protocol: Encodings.screenProtocol, framework: "SimulatorKit")
        } catch {
            logger.info().log("Orientation probe: \(error.localizedDescription)")
            return nil
        }
        guard let properties = sendObject(screen, selector: "screenProperties") else {
            logger.info().log("Orientation probe: screenProperties unavailable")
            return nil
        }

        do {
            try PrivateAPIGuard.requireMessage(to: properties, NSSelectorFromString("uiOrientation"), encoding: Encodings.uiOrientation, protocol: Encodings.screenPropertiesProtocol, framework: "SimulatorKit")
        } catch {
            logger.info().log("Orientation probe: \(error.localizedDescription)")
            return nil
        }
        guard let rawOrientation = sendUInt32(properties, selector: "uiOrientation") else {
            logger.info().log("Orientation probe: uiOrientation unavailable")
            return nil
        }

        logger.info().log("Orientation probe: screen \(screenID) uiOrientation=\(rawOrientation)")
        return rawOrientation
    }

    /// The type encodings (offsets stripped) SimulatorKit has with Xcode 27; checked before each cast below.
    enum Encodings {
        static let alloc = "@@:"
        static let initWithDeviceScreenID = "@@:@I"
        static let screen = "@@:"
        /// Declared by the `SimScreen` protocol, so a proxy for the screen is checked too.
        static let screenProperties = "@@:"
        /// Declared `unsigned int` by `SimScreenProperties`.
        static let uiOrientation = "I@:"
        static let screenProtocol = "SimScreen"
        static let screenPropertiesProtocol = "SimScreenProperties"

        /// Every guarded call as (class or protocol, selector, encoding), for `doctor` to check against the installed frameworks.
        static let recorded: [(owner: String, isProtocol: Bool, selector: String, encoding: String)] = [
            ("SimulatorKit.SimDeviceScreen", false, "initWithDevice:screenID:", initWithDeviceScreenID),
            ("SimulatorKit.SimDeviceScreen", false, "screen", screen),
            (screenProtocol, true, "screenProperties", screenProperties),
            (screenPropertiesProtocol, true, "uiOrientation", uiOrientation),
        ]
    }

    /// `[[SimDeviceScreen alloc] initWithDevice:screenID:]` with ownership balanced: `alloc` hands over +1, `init` consumes it and returns +1, or nil having released it.
    private static func makeScreen(_ screenClass: NSObject.Type, device: AnyObject, screenID: UInt32, selector: Selector) -> AnyObject? {
        let allocSelector = NSSelectorFromString("alloc")
        guard let allocMethod = class_getClassMethod(screenClass, allocSelector), let initMethod = class_getInstanceMethod(screenClass, selector) else {
            return nil
        }
        typealias Alloc = @convention(c) (AnyClass, Selector) -> UnsafeMutableRawPointer?
        typealias Initialise = @convention(c) (UnsafeMutableRawPointer, Selector, AnyObject, UInt32) -> UnsafeMutableRawPointer?
        guard let allocated = unsafeBitCast(method_getImplementation(allocMethod), to: Alloc.self)(screenClass, allocSelector) else { return nil }
        let initialised = unsafeBitCast(method_getImplementation(initMethod), to: Initialise.self)(allocated, selector, device, screenID)
        return initialised.map { Unmanaged<AnyObject>.fromOpaque($0).takeRetainedValue() }
    }

    private static func sendObject(_ target: AnyObject, selector selectorName: String) -> AnyObject? {
        let selector = NSSelectorFromString(selectorName)
        guard let object = target as? NSObject,
              object.responds(to: selector),
              let method = object.method(for: selector) else {
            return nil
        }

        typealias Function = @convention(c) (AnyObject, Selector) -> AnyObject?
        let function = unsafeBitCast(method, to: Function.self)
        return function(target, selector)
    }

    private static func sendUInt32(_ target: AnyObject, selector selectorName: String) -> UInt32? {
        let selector = NSSelectorFromString(selectorName)
        guard let object = target as? NSObject,
              object.responds(to: selector),
              let method = object.method(for: selector) else {
            return nil
        }

        typealias Function = @convention(c) (AnyObject, Selector) -> UInt32
        let function = unsafeBitCast(method, to: Function.self)
        return function(target, selector)
    }

    static func mapUIOrientation(_ rawOrientation: UInt32) -> SimulatorOrientation? {
        switch rawOrientation {
        case 1:
            return .portrait
        case 2:
            return .portraitUpsideDown
        case 3:
            return .landscape
        case 4:
            return .landscapeFlipped
        default:
            return nil
        }
    }
}
