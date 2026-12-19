import Foundation

struct LightMismatch {
    enum Direction: Equatable { case tooDim, tooBright }

    let direction: Direction
    let message: String
}

enum LightFit {
    static func check(species: Species?, lightSource: LightSource?, lastLux: Double?) -> LightMismatch? {
        guard let light = species?.light.lowercased(), LightMeter.range(for: light) != nil else { return nil }

        let direction: LightMismatch.Direction
        let detail: String
        if let lux = lastLux {
            guard lux.isFinite, lux >= 0 else { return nil }
            switch LightMeter.level(lux: lux, for: light) {
            case .tooDim:
                direction = .tooDim
                detail = "its last reading was low"
            case .tooBright:
                direction = .tooBright
                detail = "its last reading was high"
            default: return nil
            }
        } else {
            guard let lightSource else { return nil }
            // Only flag clear differences. A grow light can supply bright light.
            switch (lightSource, light) {
            case (.northWindow, "bright, indirect"), (.awayFromWindows, "bright, indirect"),
                 (.northWindow, "bright, some direct sun"), (.awayFromWindows, "bright, some direct sun"),
                 (.northWindow, "full sun"), (.awayFromWindows, "full sun"), (.shade, "full sun"):
                direction = .tooDim
                detail = "this spot may be too dim"
            case (.fullSun, "low to medium, indirect"), (.fullSun, "medium, indirect"),
                 (.fullSun, "low to bright, indirect"), (.fullSun, "bright, indirect"),
                 (.fullSun, "shade to part shade"):
                direction = .tooBright
                detail = "this spot may be too bright"
            default: return nil
            }
        }

        let needs = light.replacingOccurrences(of: ", indirect", with: " indirect light")
            .replacingOccurrences(of: "bright, some direct sun", with: "bright light with some direct sun")
        return LightMismatch(direction: direction, message: "Wants \(needs), but \(detail).")
    }
}
