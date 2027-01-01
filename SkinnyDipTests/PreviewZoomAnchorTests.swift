#if os(macOS)
import AppKit
import Foundation
import MarkdownCore
import Testing
import WebKit
@testable import SkinnyDip

/// Text Zoom keeps the Markdown block and fractional reading position visible when
/// Scroll Sync is off. Geometry comes from the real page in a hosted WKWebView.
@MainActor
@Suite(.serialized)
struct PreviewZoomAnchorTests {
    @Test func scrollSyncOffZoomPreservesBlockAndFraction() async throws {
        let markdown = Self.longMarkdown
        let targetLine = PreviewBlocks(source: markdown).ranges[32].lowerBound
        let hosted = try await HostedPreview(markdown: markdown)
        defer { hosted.close() }

        let fraction = 0.37
        let before = try await hosted.positionViewport(at: targetLine, fraction: fraction)
        #expect(before.line == targetLine)
        #expect(before.height > hosted.webView.frame.height)
        #expect(before.documentHeight > before.viewportHeight)

        try await hosted.zoom(1.6)
        let after = try await hosted.measure()
        #expect(after.fontSize > before.fontSize)
        #expect(after.documentHeight > before.documentHeight)
        #expect(after.line == targetLine)
        #expect(after.height > 1)
        // The assertion is source identity first; the tolerance is only two CSS pixels
        // of subpixel rounding, never enough to hide a jump to another block.
        #expect(abs(after.fraction - fraction) <= 2 / after.height)
    }

    @Test func lateImageAboveAnchorKeepsSourceAndFraction() async throws {
        let markdown = Self.longMarkdown
        let targetLine = PreviewBlocks(source: markdown).ranges[32].lowerBound
        let earlierLine = PreviewBlocks(source: markdown).ranges[20].lowerBound
        let images = GatedImageSchemeHandler()
        let hosted = try await HostedPreview(markdown: markdown, images: images)
        defer {
            images.releaseImages()
            hosted.close()
        }
        try await hosted.addImage(id: "late-image", toBlockAt: earlierLine)

        let fraction = 0.37
        let before = try await hosted.positionViewport(at: targetLine, fraction: fraction)
        #expect(before.line == targetLine)
        try await hosted.beginTrackedZoom(1.4)
        #expect(try await hosted.fontSize() > before.fontSize)
        #expect(!(try await hosted.imageLoaded(id: "late-image")))

        images.releaseImages()
        try await hosted.waitForZoomCompletion()
        try await hosted.waitForImage(id: "late-image")
        let after = try await hosted.measure()
        #expect(after.line == targetLine, "before=\(before) after=\(after) target=\(targetLine)")
        #expect(after.height > 1)
        #expect(abs(after.fraction * after.height - before.fraction * after.height) <= 2,
                "before=\(before) after=\(after) target fraction=\(before.fraction)")
    }

    @Test func reverseRepeatedRapidZoomsAndResizesKeepTheReadingAnchor() async throws {
        let markdown = Self.longMarkdown
        let targetLine = PreviewBlocks(source: markdown).ranges[32].lowerBound
        let hosted = try await HostedPreview(markdown: markdown)
        defer { hosted.close() }

        for (width, zoom) in [(470, 1.6), (560, 0.75), (430, 1.85), (640, 1.0)] {
            try await hosted.resize(width: width, height: 480)
            let before = try await hosted.positionViewport(at: targetLine, fraction: 0.42)
            try await hosted.beginTrackedZoom(zoom)
            try await hosted.waitForZoomCompletion(zoom)
            try await hosted.expectAnchor(line: targetLine, fraction: 0.42, fontChangedFrom: before)
        }
        // A new request re-captures the actual viewport, not the prior Zoom's anchor.
        var previous = try await hosted.measure()
        for zoom in [1.8, 1.1, 2.0, 0.9, 1.9, 0.7, 1.4, 0.8] {
            try await hosted.beginTrackedZoom(zoom)
            try await hosted.waitForZoomCompletion(zoom)
            try await hosted.expectAnchor(line: targetLine, fraction: previous.fraction, fontChangedFrom: previous)
            previous = try await hosted.measure()
        }
    }

    @Test func newerZoomCancelsResourceRestoreFromThePreviousViewport() async throws {
        let markdown = Self.longMarkdown
        let blocks = PreviewBlocks(source: markdown).ranges
        let images = GatedImageSchemeHandler()
        let hosted = try await HostedPreview(markdown: markdown, images: images)
        defer { images.releaseImages(); hosted.close() }
        try await hosted.addImage(id: "late-image", toBlockAt: blocks[20].lowerBound)
        _ = try await hosted.positionViewport(at: blocks[32].lowerBound, fraction: 0.37)
        try await hosted.beginTrackedZoom(1.4)
        _ = try await hosted.positionViewport(at: blocks[41].lowerBound, fraction: 0.61)
        try await hosted.beginTrackedZoom(1.7)
        images.releaseImages()
        try await hosted.waitForZoomCompletion(1.4)
        try await hosted.waitForZoomCompletion(1.7)
        try await hosted.waitForImage(id: "late-image")
        try await hosted.expectAnchor(line: blocks[41].lowerBound, fraction: 0.61)
    }

    @Test func freshRenderCancelsAResourceRestore() async throws {
        let markdown = Self.longMarkdown
        let blocks = PreviewBlocks(source: markdown).ranges
        let images = GatedImageSchemeHandler()
        let hosted = try await HostedPreview(markdown: markdown, images: images)
        defer { images.releaseImages(); hosted.close() }
        try await hosted.addImage(id: "late-image", toBlockAt: blocks[20].lowerBound)
        _ = try await hosted.positionViewport(at: blocks[32].lowerBound, fraction: 0.37)
        try await hosted.beginTrackedZoom(1.4)
        try await hosted.render("# A replacement\n\n" + String(repeating: "Fresh content, deliberately not the old anchor. ", count: 80))
        let expected = try await hosted.scroll(to: 200)
        images.releaseImages()
        try await hosted.waitForZoomCompletion(1.4)
        let actual = try #require(try await hosted.evaluate("return scrollRoot().scrollTop;") as? NSNumber).intValue
        #expect(actual == expected)
    }

    @Test func syncOnCancelsAResourceRestore() async throws {
        let markdown = Self.longMarkdown
        let blocks = PreviewBlocks(source: markdown).ranges
        let images = GatedImageSchemeHandler()
        let hosted = try await HostedPreview(markdown: markdown, images: images)
        defer { images.releaseImages(); hosted.close() }
        try await hosted.addImage(id: "late-image", toBlockAt: blocks[20].lowerBound)
        _ = try await hosted.positionViewport(at: blocks[32].lowerBound, fraction: 0.37)
        try await hosted.beginTrackedZoom(1.4)
        try await hosted.setScrollSync(true)
        try await hosted.sync(to: blocks[34].lowerBound, fraction: 0)
        let expected = try #require(try await hosted.evaluate("return scrollRoot().scrollTop;") as? NSNumber).doubleValue
        let intentionalSyncLine = blocks[34].lowerBound
        let before = try await hosted.measure()
        #expect(before.line == intentionalSyncLine)
        images.releaseImages()
        try await hosted.waitForZoomCompletion(1.4)
        try await hosted.waitForImage(id: "late-image")
        let actual = try #require(try await hosted.evaluate("return scrollRoot().scrollTop;") as? NSNumber).doubleValue
        #expect(abs(actual - expected) <= 2,
                "actual=\(actual), expected=\(expected)")
    }

    @Test func aPendingImageBelowTheAnchorDoesNotDelayOrMoveIt() async throws {
        let markdown = Self.longMarkdown
        let blocks = PreviewBlocks(source: markdown).ranges
        let images = GatedImageSchemeHandler()
        let hosted = try await HostedPreview(markdown: markdown, images: images)
        defer { images.releaseImages(); hosted.close() }
        try await hosted.addImage(id: "tail-image", toBlockAt: blocks[63].lowerBound)
        let targetLine = blocks[32].lowerBound
        _ = try await hosted.positionViewport(at: targetLine, fraction: 0.37)
        try await hosted.beginTrackedZoom(0.55)
        try await hosted.waitForZoomCompletion(0.55)
        #expect(!(try await hosted.imageLoaded(id: "tail-image")))
        #expect(!(try await hosted.pendingZoomRestoreExists()))
        try await hosted.expectAnchor(line: targetLine, fraction: 0.37)
    }

    @Test func scrollSyncOnKeepsItsExactSourceInterpolation() async throws {
        let hosted = try await HostedPreview(markdown: Self.longMarkdown)
        defer { hosted.close() }
        try await hosted.setScrollSync(true)
        let line = PreviewBlocks(source: Self.longMarkdown).ranges[32].lowerBound
        try await hosted.sync(to: line, fraction: 0.37)
        try await hosted.zoom(1.6)
        let actual = try #require(try await hosted.evaluate("return scrollRoot().scrollTop;") as? NSNumber).doubleValue
        let expected = try #require(try await hosted.evaluate("return Math.max(0, targetY(lastLine, lastFraction) - 8);") as? NSNumber).doubleValue
        #expect(abs(actual - expected) <= 2,
                "actual=\(actual), expected=\(expected)")
        #expect(!(try await hosted.pendingZoomRestoreExists()))
    }

    @Test func emptyZeroHeightAndMissingTargetsHaveBoundedFallbacks() async throws {
        let hosted = try await HostedPreview(markdown: Self.longMarkdown, requireLongDocument: false)
        defer { hosted.close() }
        try await hosted.render("")
        try await hosted.zoom(2)
        #expect(try await hosted.evaluate("return scrollRoot().scrollTop >= 0;") as? Bool == true)

        let zero = try await hosted.zeroHeightFixture()
        #expect(zero.fraction == 0)
        #expect(zero.maximumScroll == 0)
        try await hosted.zoom(0.5)

        try await hosted.render(Self.longMarkdown)
        let target = PreviewBlocks(source: Self.longMarkdown).ranges[32].lowerBound
        _ = try await hosted.positionViewport(at: target, fraction: 0.37)
        let anchor = try await hosted.captureAnchor()
        #expect(anchor.line == target)
        let fallback = try await hosted.removeCapturedTargetAndRestore(anchor)
        #expect(fallback.nextLine == target + 2)
        #expect(fallback.line == target + 2)
        #expect(abs(fallback.fraction - anchor.fraction) <= 2 / fallback.height,
                "fallback=\(fallback)")
        let clamped = try await hosted.restoreWithoutTarget(anchor)
        #expect(clamped == 0)
        #expect(!(try await hosted.pendingZoomRestoreExists()))
    }


    @Test func pageResourcesDoNotRetainTheZoomInvocationAcrossUnload() async throws {
        let markdown = Self.longMarkdown
        let blocks = PreviewBlocks(source: markdown).ranges
        let images = GatedImageSchemeHandler()
        let hosted = try await HostedPreview(markdown: markdown, images: images)
        defer { images.releaseImages(); hosted.close() }
        try await hosted.addImage(id: "late-image", toBlockAt: blocks[20].lowerBound)
        _ = try await hosted.positionViewport(at: blocks[32].lowerBound, fraction: 0.37)
        let invocation = Task { try await hosted.invokeZoom(1.4) }
        var pageRestoreWasPending = false
        for _ in 0..<500 {
            if try await hosted.pendingZoomRestoreExists() {
                pageRestoreWasPending = true
                break
            }
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(pageRestoreWasPending)
        hosted.webView.stopLoading()
        hosted.webView.loadHTMLString("<!doctype html><p>Unloaded test renderer</p>", baseURL: nil)
        // Only the invocation is bounded. Its result must not depend on the
        // old document's image, font, or pending Promise completing first.
        do {
            _ = try await withThrowingTaskGroup(of: Void.self) { group in
                group.addTask { try await invocation.value }
                group.addTask {
                    try await Task.sleep(for: .seconds(3))
                    throw HostedPreview.Failure.pageDidNotBecomeReady
                }
                try await group.next()
                group.cancelAll()
            }
        } catch {
            // Unloading may reject the callback. It must not leave native code
            // indefinitely awaiting the old document's JS promise.
            #expect((error as NSError).domain == WKError.errorDomain, "unexpected unload completion: \(error)")
        }
    }

    private static let longMarkdown: String = {
        let wrapping = "Wrapped words above the reading anchor make each source block reflow at a different height. "
        let target = "TARGET reading anchor keeps its own source identity and fractional position. "
        return (0..<64).map { index in
            index == 32
                ? "Target paragraph. " + String(repeating: target, count: 24)
                : "Paragraph \(index). " + String(repeating: wrapping, count: 5)
        }.joined(separator: "\n\n")
    }()
}

@MainActor
private final class HostedPreview {
    struct Geometry: Decodable {
        let line: Int?
        let fraction: Double
        let height: Double
        let scrollTop: Double
        let blockTop: Double?
        let documentHeight: Double
        let viewportHeight: Double
        let fontSize: Double
    }

    struct ViewportAnchor: Decodable {
        let line: Int
        let rank: Int
        let fraction: Double
        let y: Double
    }

    struct FallbackGeometry: Decodable {
        let line: Int?
        let fraction: Double
        let height: Double
        let nextLine: Int
        let candidateCount: Int
        let requestedLine: Int
        let requestedRank: Int
        let scrollBefore: Double
        let scrollAfter: Double
    }

    struct ZeroHeight: Decodable {
        let fraction: Double
        let maximumScroll: Double
    }

    enum Failure: Error {
        case missingPage
        case pageDidNotBecomeReady
        case invalidGeometry(String)
    }

    let window: NSWindow
    let webView: PreviewWebView
    let coordinator: PreviewView.Coordinator

    init(markdown: String, images: GatedImageSchemeHandler? = nil, requireLongDocument: Bool = true) async throws {
        coordinator = PreviewView.Coordinator()
        coordinator.scrollSync = false
        coordinator.parentHTML = PreviewHTML.render(markdown)
        let configuration = WKWebViewConfiguration()
        if let images {
            configuration.setURLSchemeHandler(images, forURLScheme: "skinny-image-test")
        }
        let webView = PreviewWebView(
            frame: NSRect(x: 0, y: 0, width: 640, height: 480),
            configuration: configuration
        )
        self.webView = webView
        coordinator.webView = webView
        webView.navigationDelegate = coordinator

        window = NSWindow(
            contentRect: NSRect(x: -10_000, y: -10_000, width: 640, height: 480),
            styleMask: [.titled, .resizable],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        window.contentView = webView
        webView.frame = window.contentView?.bounds ?? webView.frame
        window.orderBack(nil)
        window.layoutIfNeeded()
        webView.layoutSubtreeIfNeeded()

        guard let page = WebBundleResources.page(named: "preview.html") else {
            throw Failure.missingPage
        }
        webView.loadFileURL(page, allowingReadAccessTo: page.deletingLastPathComponent())

        // Poll an actual nonzero layout condition, with a deadline, rather than
        // treating a fixed delay or a zero-height capture as page readiness.
        var observerInstalled = false
        for _ in 0..<500 {
            if !observerInstalled,
               (try? await webView.evaluateJavaScript(
                   "document.readyState === 'complete' && typeof setZoom === 'function'"
               )) as? Bool == true {
                _ = try await webView.callAsyncJavaScript(viewportAnchorObserver, contentWorld: .page)
                observerInstalled = true
            }
            if observerInstalled,
               let geometry = try? await measure(),
               geometry.line != nil,
               geometry.height > 0,
               (!requireLongDocument || geometry.documentHeight > geometry.viewportHeight) {
                return
            }
            try await Task.sleep(for: .milliseconds(10))
        }
        throw Failure.pageDidNotBecomeReady
    }

    func close() {
        webView.stopLoading()
        webView.navigationDelegate = nil
        window.close()
    }

    func zoom(_ value: Double) async throws {
        try await beginTrackedZoom(value)
        try await waitForZoomCompletion(value)
    }

    func beginTrackedZoom(_ value: Double) async throws {
        _ = try await webView.callAsyncJavaScript(
            """
            window.zoomCompletionsForTest ||= [];
            setZoom(zoom);
            // Only tests observe page-owned completion; production never
            // transfers this pending Promise across WebKit's native boundary.
            if (pendingZoomRestore) {
              pendingZoomRestore.completion.then(
                () => window.zoomCompletionsForTest.push(zoom),
                (error) => { window.zoomFailureForTest = String(error); }
              );
            } else {
              // Scroll Sync ON has no restore to settle.
              window.zoomCompletionsForTest.push(zoom);
            }
            return true;
            """,
            arguments: ["zoom": value],
            contentWorld: .page
        )
    }

    func waitForZoomCompletion(_ value: Double? = nil) async throws {
        for _ in 0..<500 {
            let complete = try await evaluate(
                "return zoomValue === null ? Array.isArray(window.zoomCompletionsForTest) : (window.zoomCompletionsForTest || []).includes(zoomValue);",
                arguments: ["zoomValue": value as Any]
            ) as? Bool
            if complete == true { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        let diagnostic = try await evaluate("""
            return JSON.stringify({
              completions: window.zoomCompletionsForTest || [],
              failure: String(window.zoomFailureForTest || ''),
              pending: pendingZoomRestore ? {generation: pendingZoomRestore.generation,
                render: pendingZoomRestore.renderGeneration, line: pendingZoomRestore.anchor.line} : null,
              zoomGeneration, renderGeneration,
              fonts: document.fonts?.status,
              images: Array.from(document.images).map(img => ({src: img.src, complete: img.complete,
                width: img.naturalWidth, height: img.naturalHeight}))
            });
            """) as? String
        throw Failure.invalidGeometry("Zoom completion timed out: \(diagnostic ?? "diagnostic unavailable")")
    }

    func expectAnchor(line: Int, fraction: Double, fontChangedFrom before: Geometry? = nil) async throws {
        let after = try await measure()
        if let before { #expect(after.fontSize != before.fontSize) }
        #expect(after.line == line)
        #expect(after.height > 0)
        let current = after.fraction * after.height
        let previous = before.map { $0.fraction * $0.height } ?? 0
        let target = fraction * after.height
        let expected = before.map { $0.fraction * after.height } ?? target
        let error = abs(current - expected)
        #expect(error <= 2,
                "line=\(after.line.map(String.init) ?? "none"), fraction=\(after.fraction), expected \(line) at \(fraction), error=\(error)px, before=\(String(describing: before)), after=\(after), pixels=\(previous)->\(current)")
    }

    @discardableResult
    func evaluate(_ script: String, arguments: [String: Any] = [:]) async throws -> Any? {
        let boxed = "return (() => {\n" + script + "\n})();"
        return try await webView.callAsyncJavaScript(boxed, arguments: arguments, contentWorld: .page)
    }

    func resize(width: Int, height: Int) async throws {
        window.setContentSize(NSSize(width: width, height: height))
        window.layoutIfNeeded()
        webView.layoutSubtreeIfNeeded()
        _ = try await measure()
    }

    func render(_ markdown: String) async throws {
        _ = try await evaluate("render(html);", arguments: ["html": PreviewHTML.render(markdown)])
    }

    func setScrollSync(_ on: Bool) async throws {
        coordinator.scrollSync = on
        _ = try await evaluate("setScrollSync(on);", arguments: ["on": on])
    }

    func sync(to line: Int, fraction: Double) async throws {
        _ = try await evaluate("syncToLine(line, fraction);", arguments: ["line": line, "fraction": fraction])
    }

    func scroll(to y: Int) async throws -> Int {
        let result = try await evaluate("scrollRoot().scrollTop = y; return scrollRoot().scrollTop;", arguments: ["y": y])
        return try #require(result as? NSNumber).intValue
    }

    func invokeZoom(_ value: Double) async throws {
        // This is the production call shape: no JS Promise is returned.
        _ = try await webView.callAsyncJavaScript(
            "setZoom(zoom)", arguments: ["zoom": value], contentWorld: .page
        )
    }

    func pendingZoomRestoreExists() async throws -> Bool {
        try await evaluate("return pendingZoomRestore !== null;") as? Bool == true
    }

    func captureAnchor() async throws -> ViewportAnchor {
        let result = try await evaluate("return JSON.stringify(captureViewportAnchor());")
        return try JSONDecoder().decode(ViewportAnchor.self, from: try dictionaryJSON(result))
    }

    func zeroHeightFixture() async throws -> ZeroHeight {
        let result = try await evaluate("""
            const content = document.getElementById('content');
            content.innerHTML = '<p data-source-line=\"1\">Zero height</p>';
            const el = content.firstElementChild;
            el.style.height = '0px';
            el.style.margin = '0';
            el.style.padding = '0';
            anchors = [{el, line: 1}];
            const anchor = captureViewportAnchor();
            restoreViewportAnchor(anchor);
            return JSON.stringify({fraction: anchor.fraction, maximumScroll: scrollRoot().scrollHeight - scrollRoot().clientHeight});
            """)
        return try JSONDecoder().decode(ZeroHeight.self, from: try dictionaryJSON(result))
    }

    func removeCapturedTargetAndRestore(_ anchor: ViewportAnchor) async throws -> FallbackGeometry {
        let result = try await evaluate("""
            const scrollBefore = scrollRoot().scrollTop;
            const candidates = topLevelAnchors();
            const requestedLine = line;
            const requestedRank = rank;
            const anchor = {...candidates.find(a => a.line === line), rank, fraction, y};
            anchor.el.remove();
            const nextLine = topLevelAnchors()[rank].line;
            restoreViewportAnchor(anchor);
            const geometry = JSON.parse(measureViewportAnchor());
            return JSON.stringify({...geometry, nextLine, candidateCount: candidates.length,
              requestedLine, requestedRank, scrollBefore, scrollAfter: scrollRoot().scrollTop});
            """, arguments: ["line": anchor.line, "rank": anchor.rank, "fraction": anchor.fraction, "y": anchor.y])
        return try JSONDecoder().decode(FallbackGeometry.self, from: try dictionaryJSON(result))
    }

    func restoreWithoutTarget(_ anchor: ViewportAnchor) async throws -> Double {
        let result = try await evaluate("""
            const root = scrollRoot();
            root.scrollTop = 0;
            document.getElementById('content').replaceChildren();
            restoreViewportAnchor({el: null, line: null, rank: -1, fraction: 0, y: arguments[0]});
            return root.scrollTop;
            """, arguments: ["y": anchor.y])
        return try #require(result as? NSNumber).doubleValue
    }

    func dictionaryJSON(_ result: Any?) throws -> Data {
        guard let json = result as? String, let data = json.data(using: .utf8) else {
            throw Failure.invalidGeometry(String(describing: result))
        }
        return data
    }

    func fontSize() async throws -> Double {
        let value = try await evaluate(
            "return parseFloat(getComputedStyle(document.documentElement).fontSize);"
        ) as? NSNumber
        return value?.doubleValue ?? -1
    }

    func addImage(id: String, toBlockAt line: Int) async throws {
        let inserted = try await webView.callAsyncJavaScript(
            """
            const block = document.querySelector('#content > [data-source-line="' + line + '"]');
            if (!block) return false;
            const image = document.createElement('img');
            image.id = id;
            image.src = 'skinny-image-test:delayed.svg';
            block.appendChild(image);
            return true;
            """,
            arguments: ["id": id, "line": line],
            contentWorld: .page
        ) as? Bool
        #expect(inserted == true)
    }

    func imageLoaded(id: String) async throws -> Bool {
        let result = try await webView.callAsyncJavaScript(
            """
            const image = document.getElementById(id);
            return !!image && image.complete && image.naturalHeight === 240;
            """,
            arguments: ["id": id],
            contentWorld: .page
        ) as? Bool
        return result == true
    }

    func waitForImage(id: String) async throws {
        for _ in 0..<500 {
            if try await imageLoaded(id: id) { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        throw Failure.pageDidNotBecomeReady
    }

    @discardableResult
    func positionViewport(at line: Int, fraction: Double) async throws -> Geometry {
        let result = try await webView.callAsyncJavaScript(
            """
            const el = document.querySelector('#content > [data-source-line="' + line + '"]');
            if (!el) return null;
            const root = scrollRoot();
            const top = el.getBoundingClientRect().top - root.getBoundingClientRect().top + root.scrollTop;
            const height = el.getBoundingClientRect().height;
            if (!(height > 0)) return null;
            root.scrollTop = top + fraction * height;
            return measureViewportAnchor();
            """,
            arguments: ["line": line, "fraction": fraction],
            contentWorld: .page
        )
        return try decode(result)
    }

    func measure() async throws -> Geometry {
        let result = try await webView.callAsyncJavaScript(
            "return measureViewportAnchor();",
            contentWorld: .page
        )
        return try decode(result)
    }

    private func decode(_ result: Any?) throws -> Geometry {
        guard let json = result as? String, let data = json.data(using: .utf8) else {
            throw Failure.invalidGeometry(String(describing: result))
        }
        return try JSONDecoder().decode(Geometry.self, from: data)
    }
}

@MainActor
private final class GatedImageSchemeHandler: NSObject, WKURLSchemeHandler {
    private var tasks: [ObjectIdentifier: WKURLSchemeTask] = [:]
    private var released = false
    private let svg = Data("""
    <svg xmlns="http://www.w3.org/2000/svg" width="8" height="240" viewBox="0 0 8 240">
      <rect width="8" height="240" fill="#876543"/>
    </svg>
    """.utf8)

    func webView(_ webView: WKWebView, start urlSchemeTask: WKURLSchemeTask) {
        let id = ObjectIdentifier(urlSchemeTask as AnyObject)
        tasks[id] = urlSchemeTask
        if released { respond(to: urlSchemeTask) }
    }

    func webView(_ webView: WKWebView, stop urlSchemeTask: WKURLSchemeTask) {
        tasks.removeValue(forKey: ObjectIdentifier(urlSchemeTask as AnyObject))
    }

    func releaseImages() {
        released = true
        let pending = Array(tasks.values)
        tasks.removeAll()
        for task in pending { respond(to: task) }
    }

    private func respond(to task: WKURLSchemeTask) {
        guard let url = task.request.url else { return }
        task.didReceive(URLResponse(
            url: url,
            mimeType: "image/svg+xml",
            expectedContentLength: svg.count,
            textEncodingName: nil
        ))
        task.didReceive(svg)
        task.didFinish()
    }
}

/// Independent test observer installed only in the test page: no whole-document
/// percentage and no access to the product's pending restore state.
private let viewportAnchorObserver = """
window.measureViewportAnchor = function() {
  return (() => {
    const root = scrollRoot();
    const rootRect = root.getBoundingClientRect();
    const blocks = Array.from(document.querySelectorAll('#content > [data-source-line]'));
    const intersecting = blocks.find((el) => {
      const rect = el.getBoundingClientRect();
      return rect.bottom > rootRect.top && rect.top < rootRect.bottom;
    }) || blocks[blocks.length - 1] || null;
    if (!intersecting) return JSON.stringify({
      line: null, fraction: 0, height: 0, scrollTop: root.scrollTop,
      blockTop: null,
      documentHeight: root.scrollHeight, viewportHeight: root.clientHeight,
      fontSize: parseFloat(getComputedStyle(document.documentElement).fontSize)
    });
    const rect = intersecting.getBoundingClientRect();
    const top = rect.top - rootRect.top + root.scrollTop;
    const fraction = rect.height > 0
      ? Math.min(1, Math.max(0, (root.scrollTop - top) / rect.height)) : 0;
    return JSON.stringify({
      line: Number(intersecting.getAttribute('data-source-line')),
      fraction, height: rect.height, scrollTop: root.scrollTop,
      blockTop: top,
      documentHeight: root.scrollHeight, viewportHeight: root.clientHeight,
      fontSize: parseFloat(getComputedStyle(document.documentElement).fontSize)
    });
  })();
};
"""
#endif
