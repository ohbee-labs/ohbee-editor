import AppKit

/// Creates the monospaced fonts the editor draws with.
///
/// AppKit declares `NSFont.monospacedSystemFont` as never returning nil, but a crash report from a
/// build that had been running for hours shows it doing exactly that. Swift stores the nil without
/// complaint, and the app aborts later, when text drawing copies the attributes. Every editor font
/// goes through here so a failed lookup falls back instead. Main thread only.
enum EditorFont {
    private struct Key: Hashable {
        let size: CGFloat
        let weight: CGFloat
    }

    /// Fonts that were created successfully. Reusing them also keeps a later lookup failure from
    /// affecting text that is already on screen.
    private static var cache: [Key: NSFont] = [:]

    static func monospaced(ofSize size: CGFloat, weight: NSFont.Weight) -> NSFont {
        let key = Key(size: size, weight: weight.rawValue)
        if let cached = cache[key] {
            return cached
        }

        // The Optional annotation is what makes a nil from Objective-C visible to Swift.
        let systemFont: NSFont? = NSFont.monospacedSystemFont(ofSize: size, weight: weight)
        if let systemFont {
            cache[key] = systemFont
            return systemFont
        }

        // Not cached, so the preferred font is tried again next time.
        return NSFont.userFixedPitchFont(ofSize: size)
            ?? NSFont(name: "Menlo-Regular", size: size)
            ?? cache.values.first
            ?? NSFont.systemFont(ofSize: size)
    }
}
