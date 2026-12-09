import SwiftUI

/// Sizes from the UI Shell spec. Zoom (`uiZoom`, ui-shell §6a) is text-only:
/// the Chrome metrics are fixed at their 100% values and only the Editor font
/// (`editorFont`) follows `zoom`. The Preview follows it through `--zoom`.
struct Metrics: Equatable {
    var zoom: Double

    /// The compact unified toolbar keeps the traffic lights centred in a 38 pt
    /// title bar; a shorter bar would slide the Cards under them.
    var titleBar: CGFloat { 38 }
    /// The strip hugs its Tabs: one Tab plus the inset above and below.
    var stripHeight: CGFloat { tabHeight + stripInset * 2 }
    var trafficLightInset: CGFloat { 78 }
    var tabHeight: CGFloat { 26 }
    var tabMaxWidth: CGFloat { 210 }
    var tabMinWidth: CGFloat { 120 }
    var tabRadius: CGFloat { 8 }
    var tabFont: CGFloat { 12.5 }
    var tabIcon: CGFloat { 14 }
    var editedDot: CGFloat { 7 }
    var titleButton: CGFloat { 26 }
    var titleButtonRadius: CGFloat { 8 }
    var stripInset: CGFloat { 3 }
    var stripRadius: CGFloat { 10 }
    var cardRadius: CGFloat { 12 }
    var cardPadding: CGFloat { 12 }
    var cardPaddingTop: CGFloat { 2 }
    var cardGap: CGFloat { 10 }
    var headerHeight: CGFloat { 40 }
    var headerLeading: CGFloat { 14 }
    var headerTrailing: CGFloat { 8 }
    var footerHeight: CGFloat { 28 }
    var footerFont: CGFloat { 11.5 }
    var titleFont: CGFloat { 13 }
    var captionFont: CGFloat { 12 }
    var iconButton: CGFloat { 28 }
    var iconRadius: CGFloat { 7 }
    /// The only metric that follows Zoom.
    var editorFont: CGFloat { CGFloat(13 * zoom) }
    var editorPad: CGFloat { 22 }
    var borderWidth: CGFloat { 1 }
    var copyHeight: CGFloat { 28 }
    var copyRadius: CGFloat { 8 }
    var detachDistance: CGFloat { 30 }
    var settingsWidth: CGFloat { 460 }
    var settingsPadding: CGFloat { 20 }
    var swatchWidth: CGFloat { 28 }
    var swatchHeight: CGFloat { 16 }
    var chipRadius: CGFloat { 6 }
    var chipPaddingH: CGFloat { 8 }
    var chipPaddingV: CGFloat { 3 }
}

private struct MetricsKey: EnvironmentKey {
    static let defaultValue = Metrics(zoom: 1)
}

extension EnvironmentValues {
    var metrics: Metrics {
        get { self[MetricsKey.self] }
        set { self[MetricsKey.self] = newValue }
    }
}
