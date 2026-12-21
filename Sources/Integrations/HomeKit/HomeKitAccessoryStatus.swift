#if canImport(HomeKit)
import HomeKit

/// The kinds of HomeKit service this board knows how to show a state for.
///
/// A closed set rather than "whatever HomeKit reports": each case has to earn an icon and
/// a phrasing, and a thermostat's state means nothing to a caller that only knows how to
/// draw a light bulb. Anything unrecognized falls to `.other`, which still shows the
/// accessory's name and reachability — degraded, not missing.
enum HKAccessoryKind: String, CaseIterable, Sendable {
    case lightbulb, outlet, powerSwitch, fan
    case lock, garageDoor, door, window, windowCovering
    case contactSensor, motionSensor, occupancySensor, leakSensor, smokeSensor
    case temperature, humidity
    case other

    static func from(serviceType: String) -> HKAccessoryKind {
        switch serviceType {
        case HMServiceTypeLightbulb: return .lightbulb
        case HMServiceTypeOutlet: return .outlet
        case HMServiceTypeSwitch: return .powerSwitch
        case HMServiceTypeFan: return .fan
        case HMServiceTypeLockMechanism: return .lock
        case HMServiceTypeGarageDoorOpener: return .garageDoor
        case HMServiceTypeDoor: return .door
        case HMServiceTypeWindow: return .window
        case HMServiceTypeWindowCovering: return .windowCovering
        case HMServiceTypeContactSensor: return .contactSensor
        case HMServiceTypeMotionSensor: return .motionSensor
        case HMServiceTypeOccupancySensor: return .occupancySensor
        case HMServiceTypeLeakSensor: return .leakSensor
        case HMServiceTypeSmokeSensor: return .smokeSensor
        case HMServiceTypeTemperatureSensor: return .temperature
        case HMServiceTypeHumiditySensor: return .humidity
        default: return .other
        }
    }

    /// The characteristic worth showing for this kind. Services carry several — a bulb has
    /// brightness and color as well as power — and the board wants the one that answers
    /// "what is it doing right now".
    var primaryCharacteristic: String? {
        switch self {
        case .lightbulb, .outlet, .powerSwitch, .fan:
            return HMCharacteristicTypePowerState
        case .lock:
            return HMCharacteristicTypeCurrentLockMechanismState
        case .garageDoor:
            return HMCharacteristicTypeCurrentDoorState
        case .door, .window, .windowCovering:
            return HMCharacteristicTypeCurrentPosition
        case .contactSensor:
            return HMCharacteristicTypeContactState
        case .motionSensor:
            return HMCharacteristicTypeMotionDetected
        case .occupancySensor:
            return HMCharacteristicTypeOccupancyDetected
        case .leakSensor:
            return HMCharacteristicTypeLeakDetected
        case .smokeSensor:
            return HMCharacteristicTypeSmokeDetected
        case .temperature:
            return HMCharacteristicTypeCurrentTemperature
        case .humidity:
            return HMCharacteristicTypeCurrentRelativeHumidity
        case .other:
            return nil
        }
    }
}

/// One HomeKit service and its current reading, flattened so the views hold no live
/// `HMAccessory` references.
struct AccessoryStatus: Identifiable, Equatable, Sendable {
    /// Stable across reloads: an accessory can expose several services, so the accessory's
    /// id alone would collide.
    let id: String
    let name: String
    let roomName: String?
    let kind: HKAccessoryKind
    let isReachable: Bool
    let reading: AccessoryReading
}

/// A characteristic value, reduced to what the board needs to draw.
enum AccessoryReading: Equatable, Sendable {
    case on(Bool)
    /// Percent open, for anything positional.
    case position(Int)
    /// Raw HomeKit enum value, interpreted per kind.
    case state(Int)
    case measurement(Double)
    case unknown
}

/// Icon and phrasing for a reading. Free functions on a namespace rather than methods on
/// the view, so the mapping is unit-testable without standing up SwiftUI or HomeKit
/// accessories.
enum AccessoryPresentation {
    /// Whether the reading counts as "active" — lit, open, detected. Drives the tint, so
    /// a glance across the board picks out anything on or triggered.
    static func isActive(kind: HKAccessoryKind, reading: AccessoryReading) -> Bool {
        switch reading {
        case .on(let value): return value
        case .position(let percent): return percent > 0
        case .state(let raw):
            switch kind {
            // 0 is unsecured for a lock, closed for a door: "not at rest" is what matters.
            case .lock: return raw != 1
            case .garageDoor: return raw != 1
            case .contactSensor: return raw != 0
            default: return raw != 0
            }
        case .measurement: return false
        case .unknown: return false
        }
    }

    static func stateText(kind: HKAccessoryKind, reading: AccessoryReading) -> String {
        switch reading {
        case .unknown:
            return "—"
        case .measurement(let value):
            switch kind {
            case .temperature: return "\(Int(value.rounded()))°"
            case .humidity: return "\(Int(value.rounded()))%"
            default: return String(Int(value.rounded()))
            }
        case .position(let percent):
            switch percent {
            case 0: return "Closed"
            case 100: return "Open"
            default: return "\(percent)% open"
            }
        case .on(let value):
            switch kind {
            case .motionSensor: return value ? "Motion" : "Clear"
            case .occupancySensor: return value ? "Occupied" : "Empty"
            case .leakSensor: return value ? "Leak" : "Dry"
            case .smokeSensor: return value ? "Smoke" : "Clear"
            default: return value ? "On" : "Off"
            }
        case .state(let raw):
            switch kind {
            case .lock:
                // HMCharacteristicValueLockMechanismState
                switch raw {
                case 0: return "Unlocked"
                case 1: return "Locked"
                case 2: return "Jammed"
                default: return "Unknown"
                }
            case .garageDoor:
                // HMCharacteristicValueDoorState
                switch raw {
                case 0: return "Open"
                case 1: return "Closed"
                case 2: return "Opening"
                case 3: return "Closing"
                default: return "Stopped"
                }
            case .contactSensor:
                return raw == 0 ? "Closed" : "Open"
            default:
                return raw == 0 ? "Off" : "On"
            }
        }
    }

    /// SF Symbol reflecting both the device and its state, so the icon itself carries the
    /// answer — an open door and a closed one should not look the same at a distance.
    static func symbol(kind: HKAccessoryKind, reading: AccessoryReading) -> String {
        let active = isActive(kind: kind, reading: reading)
        switch kind {
        case .lightbulb: return active ? "lightbulb.fill" : "lightbulb"
        case .outlet: return active ? "powerplug.fill" : "powerplug"
        case .powerSwitch: return active ? "switch.2" : "switch.2"
        case .fan: return active ? "fan.fill" : "fan"
        case .lock: return active ? "lock.open.fill" : "lock.fill"
        case .garageDoor: return active ? "door.garage.open" : "door.garage.closed"
        case .door: return active ? "door.left.hand.open" : "door.left.hand.closed"
        case .window: return active ? "window.vertical.open" : "window.vertical.closed"
        case .windowCovering: return active ? "blinds.horizontal.open" : "blinds.horizontal.closed"
        case .contactSensor: return active ? "door.left.hand.open" : "door.left.hand.closed"
        case .motionSensor: return active ? "figure.walk.motion" : "figure.stand"
        case .occupancySensor: return active ? "person.fill" : "person"
        case .leakSensor: return active ? "drop.fill" : "drop"
        case .smokeSensor: return active ? "smoke.fill" : "smoke"
        case .temperature: return "thermometer.medium"
        case .humidity: return "humidity"
        case .other: return "square.grid.2x2"
        }
    }
}
#endif
