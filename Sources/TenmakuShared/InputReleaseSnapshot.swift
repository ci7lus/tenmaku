import CoreGraphics
import Foundation

/// A nonempty snapshot means input protection is still engaged, not that it failed.
public struct InputReleaseSnapshot: Codable, Equatable, Sendable {
    public let initialKeys: [CGKeyCode]
    public let observedKeys: [CGKeyCode]
    public let buttonCount: Int

    public init(initialKeys: [CGKeyCode], observedKeys: [CGKeyCode], buttonCount: Int) {
        self.initialKeys = initialKeys
        self.observedKeys = observedKeys
        self.buttonCount = buttonCount
    }

    public var keys: [CGKeyCode] { (initialKeys + observedKeys).sorted() }
    public var isReady: Bool { initialKeys.isEmpty && observedKeys.isEmpty && buttonCount == 0 }
}
