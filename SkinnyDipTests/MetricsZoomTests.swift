import CoreGraphics
import Testing
@testable import SkinnyDip

/// Zoom is text-only (ui-shell §6a, #134): the Chrome stays at 100%.
@MainActor
struct MetricsZoomTests {
    /// Every Chrome metric, by name. `editorFont` is left out on purpose.
    private func chrome(_ m: Metrics) -> [String: CGFloat] {
        [
            "titleBar": m.titleBar, "stripHeight": m.stripHeight, "trafficLightInset": m.trafficLightInset,
            "tabHeight": m.tabHeight, "tabMaxWidth": m.tabMaxWidth, "tabMinWidth": m.tabMinWidth,
            "tabRadius": m.tabRadius, "tabFont": m.tabFont, "tabIcon": m.tabIcon, "editedDot": m.editedDot,
            "titleButton": m.titleButton, "titleButtonRadius": m.titleButtonRadius, "stripInset": m.stripInset,
            "stripRadius": m.stripRadius, "cardRadius": m.cardRadius, "cardPadding": m.cardPadding,
            "cardPaddingTop": m.cardPaddingTop, "cardGap": m.cardGap, "headerHeight": m.headerHeight,
            "headerLeading": m.headerLeading, "headerTrailing": m.headerTrailing, "footerHeight": m.footerHeight,
            "footerFont": m.footerFont, "titleFont": m.titleFont, "captionFont": m.captionFont,
            "iconButton": m.iconButton, "iconRadius": m.iconRadius, "editorPad": m.editorPad,
            "borderWidth": m.borderWidth, "copyHeight": m.copyHeight, "copyRadius": m.copyRadius,
            "detachDistance": m.detachDistance, "settingsWidth": m.settingsWidth,
            "settingsPadding": m.settingsPadding, "swatchWidth": m.swatchWidth, "swatchHeight": m.swatchHeight,
            "chipRadius": m.chipRadius, "chipPaddingH": m.chipPaddingH, "chipPaddingV": m.chipPaddingV,
        ]
    }

    @Test func chromeMetricsIgnoreZoom() {
        let hundred = chrome(Metrics(zoom: 1))
        #expect(chrome(Metrics(zoom: 0.5)) == hundred)
        #expect(chrome(Metrics(zoom: 2.0)) == hundred)
        #expect(hundred["tabHeight"] == 26)
        #expect(hundred["headerHeight"] == 40)
    }

    @Test func editorFontFollowsZoom() {
        #expect(Metrics(zoom: 0.5).editorFont == 6.5)
        #expect(Metrics(zoom: 1).editorFont == 13)
        #expect(Metrics(zoom: 2.0).editorFont == 26)
    }

    /// The Editor's padding and gutter spacing stay put; its font, line height
    /// and gutter digits grow.
    @Test func editorSpacingIgnoresZoomButTextScales() {
        func theme(_ zoom: Double) -> NativeEditorTheme {
            let metrics = Metrics(zoom: zoom)
            return NativeEditorTheme(vars: [
                "--zoom": String(zoom),
                "--editor-font-size": "\(metrics.editorFont)px",
                "--editor-inline-pad": "\(metrics.editorPad)px",
            ])
        }
        let small = theme(0.5), large = theme(2.0)
        #expect(small.insets == large.insets)
        #expect(large.fontSize == small.fontSize * 4)
        #expect(large.lineHeight > small.lineHeight * 3)
        let smallGutter = NativeEditorGutter(isVisible: true, theme: small)
        let largeGutter = NativeEditorGutter(isVisible: true, theme: large)
        #expect(smallGutter.gap == largeGutter.gap)
        #expect(smallGutter.margin == largeGutter.margin)
        #expect(largeGutter.digitWidth > smallGutter.digitWidth * 3)
    }
}
