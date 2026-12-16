import Foundation

/// Sizes the menu-bar panel's window to its content. A MenuBarExtra window keeps the height it had
/// when its content was taller (for example a long account list before ~/.aws/config was emptied),
/// and SwiftUI then centers the shorter content in it, so an empty translucent frame shows around the
/// panel. The app measures the content and asks this pure helper for the window frame to use. Kept
/// free of AppKit so it is unit-tested on every platform.
public enum PanelWindowFit {
    /// A window frame in screen coordinates (origin at the bottom left, as AppKit uses).
    public struct Rect: Sendable, Equatable {
        public var x: Double
        public var y: Double
        public var width: Double
        public var height: Double
        public init(x: Double, y: Double, width: Double, height: Double) {
            self.x = x
            self.y = y
            self.width = width
            self.height = height
        }
    }

    /// The frame that makes the window's content area exactly contentHeight tall, keeping its top edge
    /// (just under the menu bar) and its width where they are. nil when no change is needed: the
    /// height already matches within tolerance, or the measurement is not usable yet.
    /// - Parameters:
    ///   - current: the window's current frame.
    ///   - currentContentHeight: the height of the window's current content area (frame minus chrome).
    ///   - contentHeight: the measured height of the SwiftUI content.
    public static func fittedFrame(current: Rect, currentContentHeight: Double, contentHeight: Double,
                                   tolerance: Double = 1) -> Rect? {
        guard contentHeight.isFinite, contentHeight > 1, currentContentHeight.isFinite else { return nil }
        guard abs(currentContentHeight - contentHeight) > tolerance else { return nil }
        let chrome = max(0, current.height - currentContentHeight)
        let height = contentHeight + chrome
        let top = current.y + current.height
        return Rect(x: current.x, y: top - height, width: current.width, height: height)
    }
}
