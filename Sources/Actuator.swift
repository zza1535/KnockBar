import AppKit
import Darwin
import IOKit

enum HapticStrength: Int, CaseIterable, Sendable {
    case light = 0, medium = 1, strong = 2

    // Firmware presets, not linear percentages. In the framework's
    // __tpad_act_plist these three IDs have increasing base amplitudes.
    fileprivate var preset: Int32 {
        switch self {
        case .light: 1
        case .medium: 2
        case .strong: 6
        }
    }
}

// This optional channel owns an independent handle to the SAME built-in
// device used for touch events. It never reconfigures the system actuator.
final class TrackpadActuator {
    private typealias Handle = UnsafeRawPointer

    struct API {
        fileprivate let supported: @convention(c) (UnsafeRawPointer) -> Bool
        fileprivate let getID: @convention(c) (UnsafeRawPointer, UnsafeMutablePointer<UInt64>) -> Int32
        fileprivate let create: @convention(c) (UInt64) -> Unmanaged<CFTypeRef>?
        fileprivate let open: @convention(c) (UnsafeRawPointer) -> IOReturn
        fileprivate let isOpen: @convention(c) (UnsafeRawPointer) -> Bool
        fileprivate let actuate: @convention(c) (UnsafeRawPointer, Int32, UInt32, Float, Float) -> IOReturn
        fileprivate let close: @convention(c) (UnsafeRawPointer) -> IOReturn

        init?(_ library: UnsafeMutableRawPointer) {
            struct MissingSymbol: Error {}
            func load<T>(_ name: String) throws -> T {
                guard let address = dlsym(library, name) else { throw MissingSymbol() }
                return unsafeBitCast(address, to: T.self)
            }
            do {
                supported = try load("MTDeviceSupportsActuation")
                getID = try load("MTDeviceGetDeviceID")
                create = try load("MTActuatorCreateFromDeviceID")
                open = try load("MTActuatorOpen")
                isOpen = try load("MTActuatorIsOpen")
                actuate = try load("MTActuatorActuate")
                close = try load("MTActuatorClose")
            } catch { return nil }
        }
    }

    private let api: API
    private let owner: CFTypeRef
    private let service: io_service_t
    private var handle: Handle { Handle(Unmanaged.passUnretained(owner).toOpaque()) }

    init?(device: UnsafeRawPointer, api: API?) {
        var id: UInt64 = 0
        guard let api, api.supported(device), api.getID(device, &id) == 0, id != 0,
              let instance = api.create(id)?.takeRetainedValue() else { return nil }
        let ref = Handle(Unmanaged.passUnretained(instance).toOpaque())
        guard !api.isOpen(ref), api.open(ref) == kIOReturnSuccess else { return nil }
        guard api.isOpen(ref), let service = Self.matchingService(id) else {
            _ = api.close(ref)
            return nil
        }
        self.api = api
        self.owner = instance
        self.service = service
    }

    deinit {
        _ = api.close(handle)
        IOObjectRelease(service)
    }

    private static func matchingService(_ id: UInt64) -> io_service_t? {
        var iterator: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("AppleMultitouchDevice"),
                                           &iterator) == kIOReturnSuccess else { return nil }
        defer { IOObjectRelease(iterator) }
        while true {
            let service = IOIteratorNext(iterator)
            guard service != 0 else { return nil }
            let number = IORegistryEntryCreateCFProperty(service, "Multitouch ID" as CFString,
                                                         nil, 0)?.takeRetainedValue() as? NSNumber
            if number?.uint64Value == id { return service }
            IOObjectRelease(service)
        }
    }

    // Consult the live trackpad setting on each tick. If the expected
    // preferences are absent or disabled, defer to the normal AppKit policy.
    var available: Bool {
        guard api.isOpen(handle),
              let prefs = IORegistryEntryCreateCFProperty(service, "MultitouchPreferences" as CFString,
                                                           nil, 0)?.takeRetainedValue() as? NSDictionary,
              let enabled = prefs["ActuateDetents"] as? NSNumber else { return false }
        return enabled.boolValue && (prefs["ForceSuppressed"] as? NSNumber)?.boolValue != true
    }

    func play(_ strength: HapticStrength) -> Bool {
        api.actuate(handle, strength.preset, 0, 0, 0) == kIOReturnSuccess
    }

    @MainActor static func fallback() {
        NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
    }
}
