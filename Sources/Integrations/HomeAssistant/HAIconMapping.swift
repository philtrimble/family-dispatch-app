import Foundation

/// Maps Home Assistant iconography onto SF Symbols so tiles feel native. HA exposes two
/// hints: an explicit `icon` string (Material Design Icons, e.g. "mdi:thermometer") and a
/// semantic `device_class` (e.g. "temperature"). We prefer the explicit icon, fall back to
/// the device class, then to a generic circle.
enum HAIconMapping {
    /// Resolve the best SF Symbol name for a state.
    static func symbol(for state: HAState) -> String {
        if let icon = state.icon,
           let mapped = symbolForMDI(icon) {
            return mapped
        }
        if let deviceClass = state.deviceClass,
           let mapped = deviceClassSymbols[deviceClass] {
            return mapped
        }
        // Domain-based fallback (e.g. "light.kitchen" -> a lightbulb).
        if let domain = state.entityId.split(separator: ".").first.map(String.init),
           let mapped = domainSymbols[domain] {
            return mapped
        }
        return "circle"
    }

    /// Normalize "mdi:thermometer-lines" -> "thermometer" before lookup.
    private static func symbolForMDI(_ raw: String) -> String? {
        let name = raw
            .replacingOccurrences(of: "mdi:", with: "")
            .lowercased()
        if let exact = mdiSymbols[name] { return exact }
        // Try progressively shorter prefixes ("thermometer-lines" -> "thermometer").
        var parts = name.split(separator: "-").map(String.init)
        while parts.count > 1 {
            parts.removeLast()
            if let hit = mdiSymbols[parts.joined(separator: "-")] { return hit }
        }
        return nil
    }

    private static let mdiSymbols: [String: String] = [
        "dog": "pawprint.fill",
        "cat": "pawprint.fill",
        "paw": "pawprint.fill",
        "walk": "figure.walk",
        "run": "figure.run",
        "shoe-print": "shoeprints.fill",
        "thermometer": "thermometer.medium",
        "water-percent": "humidity.fill",
        "water": "drop.fill",
        "weather-sunny": "sun.max.fill",
        "weather-night": "moon.fill",
        "weather-cloudy": "cloud.fill",
        "weather-rainy": "cloud.rain.fill",
        "weather-pouring": "cloud.heavyrain.fill",
        "weather-snowy": "cloud.snow.fill",
        "lightbulb": "lightbulb.fill",
        "led-strip": "lightbulb.fill",
        "power": "power",
        "power-plug": "powerplug.fill",
        "flash": "bolt.fill",
        "lightning-bolt": "bolt.fill",
        "battery": "battery.100",
        "home": "house.fill",
        "door": "door.left.hand.closed",
        "door-open": "door.left.hand.open",
        "window-closed": "window.vertical.closed",
        "lock": "lock.fill",
        "lock-open": "lock.open.fill",
        "motion-sensor": "sensor.fill",
        "fan": "fanblades.fill",
        "thermostat": "thermometer.medium",
        "fridge": "refrigerator.fill",
        "gauge": "gauge.medium",
        "speedometer": "gauge.high",
        "calendar": "calendar",
        "clock": "clock.fill",
        "bell": "bell.fill",
        "wifi": "wifi",
        "server": "server.rack",
        "cpu-64-bit": "cpu.fill",
        "memory": "memorychip.fill",
        "harddisk": "internaldrive.fill",
        "car": "car.fill",
        "ev-station": "bolt.car.fill",
        "leaf": "leaf.fill",
        "flower": "camera.macro",
        "account": "person.fill",
        "map-marker": "mappin.and.ellipse",
    ]

    private static let deviceClassSymbols: [String: String] = [
        "temperature": "thermometer.medium",
        "humidity": "humidity.fill",
        "pressure": "gauge.medium",
        "battery": "battery.100",
        "power": "bolt.fill",
        "energy": "bolt.fill",
        "current": "bolt.fill",
        "voltage": "bolt.fill",
        "gas": "flame.fill",
        "carbon_dioxide": "aqi.medium",
        "pm25": "aqi.medium",
        "illuminance": "sun.max.fill",
        "motion": "sensor.fill",
        "occupancy": "person.fill",
        "door": "door.left.hand.closed",
        "window": "window.vertical.closed",
        "lock": "lock.fill",
        "moisture": "drop.fill",
        "signal_strength": "wifi",
        "timestamp": "clock.fill",
        "distance": "ruler",
        "speed": "gauge.high",
    ]

    private static let domainSymbols: [String: String] = [
        "light": "lightbulb.fill",
        "switch": "switch.2",
        "sensor": "gauge.medium",
        "binary_sensor": "sensor.fill",
        "climate": "thermometer.medium",
        "lock": "lock.fill",
        "cover": "window.vertical.closed",
        "fan": "fanblades.fill",
        "camera": "video.fill",
        "person": "person.fill",
        "device_tracker": "mappin.and.ellipse",
        "weather": "cloud.sun.fill",
        "media_player": "play.rectangle.fill",
        "vacuum": "sparkles",
        "sun": "sun.max.fill",
    ]
}
