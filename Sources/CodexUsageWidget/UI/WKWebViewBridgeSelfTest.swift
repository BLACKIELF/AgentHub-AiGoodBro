import Cocoa
import WebKit

/// Minimal native-bridge smoke: load the real standalone.html in a
/// WKWebView — the kernel the app actually ships — and drive the production
/// JavaScript entry (__renderTrend) via evaluateJavaScript. Source asset
/// first, bundled copy as fallback. This checks the bridge contract only;
/// it does not validate the full production renderer chain (native parameter
/// assembly, JSON transport, snapshot reuse, callbacks).
@MainActor
enum WKWebViewBridgeSelfTest {
    private final class SizeReceiver: NSObject, WKScriptMessageHandler {
        var heights: [Double] = []
        func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
            if let body = message.body as? [String: Any], let height = body["height"] as? Double {
                heights.append(height)
            }
        }
    }

    static func run() -> Bool {
        _ = NSApplication.shared
        guard UpstreamTrendWebViewScrollSelfTest.run() else {
            print("WKWebView bridge self-test failed: chart scroll ownership")
            return false
        }
        guard desktopTotalsSelfTest() else { return false }
        let htmlURL = assetURL()
        guard let htmlURL, FileManager.default.fileExists(atPath: htmlURL.path) else {
            print("WKWebView bridge self-test failed: standalone.html not found")
            return false
        }
        let sizes = SizeReceiver()
        let configuration = WKWebViewConfiguration()
        configuration.userContentController.add(sizes, name: "chartSize")
        let web = WKWebView(frame: NSRect(x: 0, y: 0, width: 900, height: 1400), configuration: configuration)
        defer { configuration.userContentController.removeScriptMessageHandler(forName: "chartSize") }
        let navigationDone = DispatchSemaphore(value: 0)
        final class Delegate: NSObject, WKNavigationDelegate {
            let done: DispatchSemaphore
            var finished = false
            init(done: DispatchSemaphore) { self.done = done }
            func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
                finished = true
                done.signal()
            }
            func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
                done.signal()
            }
        }
        let delegate = Delegate(done: navigationDone)
        web.navigationDelegate = delegate
        web.loadFileURL(htmlURL, allowingReadAccessTo: htmlURL.deletingLastPathComponent())
        wait(on: navigationDone, seconds: 10)
        guard delegate.finished else {
            print("WKWebView bridge self-test failed: navigation did not finish")
            return false
        }

        let script = """
            (() => {
              if (typeof window.__renderTrend !== 'function') return {failure: 'api missing'};
              const tools = Object.fromEntries(Array.from({length:8},(_,i)=>['tool-'+i,{tokens:10}]));
              const fixture = {schemaVersion:1,collectedAt:'2026-09-13T00:00:00Z',timezone:'UTC',coverage:{days:[]},payload:{aggregate:{history:{daily:[
                {date:'2026-09-11',tokens:999,perClient:{outside:{tokens:999}}},
                {date:'2026-09-12',tokens:20,perClient:{one:{tokens:20}}},
                {date:'2026-09-13',tokens:80,perClient:tools}
              ]}}}};
              // Deterministically flush the production rAF callbacks after DOM
              // updates. Geometry and chartSize messages use the real kernel.
              const callbacks = []; const expected = [];
              window.requestAnimationFrame = callback => callbacks.push(callback);
              window.flushChartSizeForTest = () => {
                const height = Math.ceil(document.body.getBoundingClientRect().height) + 4;
                callbacks.splice(0).forEach(callback => { expected.push(height); callback(); });
                return height;
              };
              const svg = window.__renderTrend(JSON.stringify(fixture),{snapshotID:'test:1',from:'2026-09-12',to:'2026-09-13'});
              // The day details are collapsed by default. Open them as a user
              // would so the two tool counts exercise the content-size bridge.
              const disclosure = document.getElementById('day-disclosure');
              disclosure.open = true;
              const detailsVisible = getComputedStyle(document.querySelector('.day-summary-content')).display !== 'none';
              const tall = window.flushChartSizeForTest();
              document.querySelector('#calendar [data-d="2026-09-12"]').dispatchEvent(new MouseEvent('click'));
              const short = window.flushChartSizeForTest();
              const noPadding = !document.querySelector('#calendar [data-d="2026-09-11"]');
              document.querySelector('button[data-mode="trends"]').click();
              const trendWidth = document.getElementById('trends').getBoundingClientRect().width;
              const chartWidth = document.getElementById('charts').getBoundingClientRect().width;
              const trendUsesWidth = Math.abs(trendWidth - chartWidth) < 2;
              window.flushChartSizeForTest();
              document.querySelector('button[data-mode="overview"]').click();
              window.__renderTrend(null,{snapshotID:'test:1',from:'2026-09-13',to:'2026-09-13'});
              const selectionInRange = document.getElementById('date').value === '2026-09-13';
              window.flushChartSizeForTest();
              return {
                svg: typeof svg === 'string' && svg.startsWith('<svg'),
                cell: !!document.querySelector('#calendar [data-d="2026-09-13"]'),
                nativeOwned: document.getElementById('from').disabled === true && document.getElementById('to').disabled === true,
                noPadding, selectionInRange, trendUsesWidth, detailsVisible, tall, short, expected
              };
            })()
            """
        let evalDone = DispatchSemaphore(value: 0)
        var probe: [String: Any]?
        var evalError: String?
        web.evaluateJavaScript(script) { result, error in
            probe = result as? [String: Any]
            evalError = error?.localizedDescription
            evalDone.signal()
        }
        wait(on: evalDone, seconds: 10)
        guard evalError == nil, let probe,
            probe["failure"] == nil,
            probe["svg"] as? Bool == true,
            probe["cell"] as? Bool == true,
            probe["nativeOwned"] as? Bool == true,
            probe["noPadding"] as? Bool == true,
            probe["selectionInRange"] as? Bool == true,
            probe["trendUsesWidth"] as? Bool == true,
            probe["detailsVisible"] as? Bool == true,
            let tall = probe["tall"] as? Double, let short = probe["short"] as? Double,
            tall > short + 40, tall < 1400,
            let expected = probe["expected"] as? [Double], !expected.isEmpty,
            sizes.heights == expected
        else {
            print("WKWebView bridge self-test failed: \(evalError ?? String(describing: probe)) (asset: \(htmlURL.path))")
            return false
        }
        print(
            "WKWebView bridge self-test passed: real kernel, native date bounds, content shrinks \(tall) → \(short), chartSize matches DOM, window/clipping/overlay scroll guards")
        return testHomeDashboard()
    }

    /// Exercise the production native renderer and its authenticated preference
    /// callback, not only a JavaScript call with hand-assembled options.
    private static func testHomeDashboard() -> Bool {
        let renderer = UpstreamTrendView.Renderer(homeDashboard: true)
        final class Delegate: NSObject, WKNavigationDelegate, WKScriptMessageHandler {
            let renderer: UpstreamTrendView.Renderer
            init(_ renderer: UpstreamTrendView.Renderer) { self.renderer = renderer }
            func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
                Task { @MainActor in
                    renderer.didFinishLoading(webView, navigation: navigation)
                }
            }
            func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
                Task { @MainActor in
                    guard let web = message.webView else { return }
                    if message.name == "chartPreferences" {
                        renderer.receiveHomePreferences(body: message.body, from: web, isMainFrame: message.frameInfo.isMainFrame, url: message.frameInfo.request.url)
                    } else {
                        renderer.receiveContentSize(body: message.body, from: web, isMainFrame: message.frameInfo.isMainFrame, url: message.frameInfo.request.url)
                    }
                }
            }
        }
        let delegate = Delegate(renderer)
        let configuration = WKWebViewConfiguration()
        // WebKit suspends rAF for an offscreen test window. Schedule the same
        // production callback with a timer; DOM measurement and native guards
        // remain real, without bringing a test window over the user's work.
        configuration.userContentController.addUserScript(
            WKUserScript(
                source: "window.requestAnimationFrame = callback => setTimeout(() => callback(performance.now()), 0);", injectionTime: .atDocumentStart, forMainFrameOnly: true))
        for name in ["chartPreferences", "chartSize"] { configuration.userContentController.add(delegate, name: name) }
        defer {
            for name in ["chartPreferences", "chartSize"] { configuration.userContentController.removeScriptMessageHandler(forName: name) }
        }
        let web = WKWebView(frame: NSRect(x: 0, y: 0, width: 1120, height: 700), configuration: configuration)
        let window = NSWindow(contentRect: NSRect(x: -10000, y: -10000, width: 1120, height: 700), styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = web
        window.orderBack(nil)
        defer {
            window.orderOut(nil)
            window.contentView = nil
        }
        web.navigationDelegate = delegate
        let fixture = """
            {"schemaVersion":1,"collectedAt":"2026-09-28T10:00:00Z","timezone":"Asia/Shanghai","coverage":{"cost":"known"},
            "payload":{"aggregate":{"history":{"daily":[{"date":"2026-09-27","tokens":20,"cost":1,"perClient":{"codex":{"tokens":20}}},
            {"date":"2026-09-28","tokens":30,"cost":2,"perClient":{"kimi":{"tokens":30}}}],"summary":{"totalTokens":15000000000,"totalCost":3,"activeTimeMs":3720000}}}}}
            """
        var received: [HomeDashboardPreferences] = []
        renderer.onHomePreferences = { received.append($0) }
        renderer.update(dashboardJSON: fixture, resetAnnotations: [], height: 380, homePreferences: .init())
        renderer.loadIfNeeded(in: web)
        let deadline = Date().addingTimeInterval(10)
        while renderer.state == .loading, Date() < deadline {
            RunLoop.current.run(until: Date().addingTimeInterval(0.01))
        }
        guard renderer.state == .ready else {
            print("Home dashboard native bridge failed: \(renderer.state)")
            return false
        }
        func evaluate(_ script: String) -> [String: Any]? {
            let done = DispatchSemaphore(value: 0)
            var result: [String: Any]?
            web.evaluateJavaScript(script) { value, error in
                if error == nil { result = value as? [String: Any] }
                done.signal()
            }
            wait(on: done, seconds: 5)
            return result
        }
        func evaluateValue(_ script: String) -> Any? {
            let done = DispatchSemaphore(value: 0)
            var result: Any?
            web.evaluateJavaScript(script) { value, _ in
                result = value
                done.signal()
            }
            wait(on: done, seconds: 5)
            return result
        }
        for (duration, expected) in [("3720000", "1h 2m"), ("null", "—"), ("0", "0m"), ("3720000", "1h 2m")] {
            let input = fixture.replacingOccurrences(of: "\"activeTimeMs\":3720000", with: "\"activeTimeMs\":\(duration)")
            renderer.update(dashboardJSON: input, resetAnnotations: [], height: 380, homePreferences: .init())
            let durationDeadline = Date().addingTimeInterval(3)
            while Date() < durationDeadline {
                if evaluateValue("document.querySelectorAll('.dash-card-v')[4]?.textContent") as? String == expected { break }
                RunLoop.current.run(until: Date().addingTimeInterval(0.01))
            }
            guard evaluateValue("document.querySelectorAll('.dash-card-v')[4]?.textContent") as? String == expected else {
                print("Home dashboard native bridge failed: duration value or unknown state")
                return false
            }
        }
        // The desktop provider can report this literal as a model placeholder.
        // Check the actual WebKit DOM, including the hover path, after transport
        // through the production native renderer.
        let placeholderFixture =
            fixture
            .replacingOccurrences(
                of: "\"perClient\":{\"codex\":{\"tokens\":20}}",
                with: "\"perClient\":{\"codex\":{\"tokens\":20}},\"perModel\":{\"<synthetic>\":{\"tokens\":20}}"
            )
            .replacingOccurrences(of: "\"activeTimeMs\":3720000", with: "\"activeTimeMs\":3720000,\"favoriteModel\":\"<synthetic>\"")
        var modelPreferences = HomeDashboardPreferences()
        modelPreferences.stackBy = "model"
        renderer.update(dashboardJSON: placeholderFixture, resetAnnotations: [], height: 380, homePreferences: modelPreferences)
        let placeholderDeadline = Date().addingTimeInterval(5)
        while Date() < placeholderDeadline {
            if evaluateValue("document.querySelector('.dash-legend-name')?.textContent") as? String == "<synthetic>" { break }
            RunLoop.current.run(until: Date().addingTimeInterval(0.01))
        }
        guard
            let placeholder = evaluate(
                """
                (() => {
                  document.getElementById('breakdownDetails').open = true;
                  const hit = document.querySelector('#dashChart .bar-hover');
                  hit?.dispatchEvent(new MouseEvent('mousemove', {bubbles:true, clientX:20, clientY:20}));
                  const card = document.querySelectorAll('.dash-card-v')[6];
                  const legend = document.querySelector('.dash-legend-name');
                  const breakdown = Array.from(document.querySelectorAll('.dash-bd-name')).find(el => el.textContent === '<synthetic>');
                  const tooltip = Array.from(document.querySelectorAll('#dashTooltip .tt-name')).find(el => el.textContent === '<synthetic>');
                  return {card:card?.textContent, legend:legend?.textContent, breakdown:breakdown?.textContent,
                    tooltip:tooltip?.textContent, escaped:card?.innerHTML.includes('&lt;synthetic&gt;') &&
                      legend?.innerHTML.includes('&lt;synthetic&gt;') && breakdown?.innerHTML.includes('&lt;synthetic&gt;') &&
                      tooltip?.innerHTML.includes('&lt;synthetic&gt;'), injected:!!document.querySelector('synthetic')};
                })()
                """), placeholder["card"] as? String == "<synthetic>", placeholder["legend"] as? String == "<synthetic>",
            placeholder["breakdown"] as? String == "<synthetic>", placeholder["tooltip"] as? String == "<synthetic>",
            placeholder["escaped"] as? Bool == true, placeholder["injected"] as? Bool == false
        else {
            print("Home dashboard native bridge failed: model placeholder text escaping")
            return false
        }
        print("Home dashboard model placeholder passed: card, legend, breakdown and hover display escaped text")
        renderer.update(dashboardJSON: fixture, resetAnnotations: [], height: 380, homePreferences: .init())
        let restoreDeadline = Date().addingTimeInterval(5)
        while Date() < restoreDeadline {
            if evaluateValue("document.querySelectorAll('.dash-card-v')[6]?.textContent") as? String != "<synthetic>" { break }
            RunLoop.current.run(until: Date().addingTimeInterval(0.01))
        }
        guard evaluateValue("document.querySelectorAll('.dash-card-v')[6]?.textContent") as? String != "<synthetic>" else {
            print("Home dashboard native bridge failed: original snapshot restoration")
            return false
        }
        guard
            let initial = evaluate(
                """
                (() => {
                  const columns = getComputedStyle(document.getElementById('homeDashboard')).gridTemplateColumns.split(' ').length;
                  const start = document.getElementById('heatmapStart'); const initial = start.value;
                  start.value = '2026-08-01'; start.dispatchEvent(new Event('change'));
                  const splitter = document.getElementById('dashSplitter');
                  return {columns, initial, snapshot:window.AiGoodBroDashboard.snapshotID,
                    splitter:!!splitter, splitRatio:window.AiGoodBroDashboard.preferences.splitRatio,
                    both:!document.getElementById('trendsPane').classList.contains('hidden') && !document.getElementById('activityPane').classList.contains('hidden')};
                })()
                """), initial["columns"] as? Int == 3, initial["initial"] as? String == "2026-06-01",
            initial["splitter"] as? Bool == true, (initial["splitRatio"] as? Double ?? -1) == HomeDashboardPreferences.defaultSplitRatio,
            initial["both"] as? Bool == true
        else {
            print("Home dashboard native bridge failed: split layout/date")
            return false
        }
        let callbackDeadline = Date().addingTimeInterval(3)
        while received.isEmpty || renderer.contentHeight <= 220, Date() < callbackDeadline { RunLoop.current.run(until: Date().addingTimeInterval(0.01)) }
        guard received.count == 1, received[0].heatmapStart == "2026-08-01", renderer.contentHeight > 220 else {
            print("Home dashboard native bridge failed: preference callbacks=\(received.count), height=\(renderer.contentHeight)")
            return false
        }
        let keyboardSplit =
            (evaluateValue(
                "(() => { const s = document.getElementById('dashSplitter'); s.focus(); s.dispatchEvent(new KeyboardEvent('keydown', {key:'ArrowRight', bubbles:true})); return window.AiGoodBroDashboard.preferences.splitRatio; })()"
            ) as? Double) ?? 0
        guard keyboardSplit > HomeDashboardPreferences.defaultSplitRatio else {
            print("Home dashboard native bridge failed: splitter keyboard adjustment")
            return false
        }
        let splitDeadline = Date().addingTimeInterval(2)
        while received.count < 2, Date() < splitDeadline { RunLoop.current.run(until: Date().addingTimeInterval(0.01)) }
        guard received.count >= 2, received[1].splitRatio > HomeDashboardPreferences.defaultSplitRatio else {
            print("Home dashboard native bridge failed: splitter preference callback")
            return false
        }
        guard let data = try? JSONEncoder().encode(received[0]),
            let object = try? JSONSerialization.jsonObject(with: data), let snapshot = initial["snapshot"] as? String
        else { return false }
        // Stale callbacks, external frames and invalid preferences cannot write settings.
        let valid: [String: Any] = ["snapshotID": snapshot, "preferences": object]
        renderer.receiveHomePreferences(body: valid, from: web, isMainFrame: false, url: web.url)
        renderer.receiveHomePreferences(body: valid, from: web, isMainFrame: true, url: URL(string: "https://example.invalid"))
        renderer.receiveHomePreferences(body: ["snapshotID": "stale", "preferences": object], from: web, isMainFrame: true, url: web.url)
        renderer.receiveHomePreferences(body: ["snapshotID": snapshot, "preferences": ["mode": "invalid"]], from: web, isMainFrame: true, url: web.url)
        guard received.count == 2 else { return false }
        guard
            evaluate(
                """
                (() => { window.nativeRenders = 0; const render = window.__renderTrend;
                  window.__renderTrend = (...args) => { window.nativeRenders++; return render(...args); };
                  return {count:window.nativeRenders}; })()
                """)?["count"] as? Int == 0
        else { return false }
        renderer.update(dashboardJSON: fixture, resetAnnotations: [], height: 380, homePreferences: received[1])
        guard renderer.state == .ready, evaluate("({count:window.nativeRenders})")?["count"] as? Int == 0 else {
            print("Home dashboard native bridge failed: preference echo rerender")
            return false
        }
        renderer.update(dashboardJSON: fixture, resetAnnotations: [], height: 380, language: .en, homePreferences: received[1])
        guard renderer.state == .ready else {
            print("Home dashboard native bridge failed: valid rerender hid prior content")
            return false
        }
        let nextDeadline = Date().addingTimeInterval(5)
        var reused = evaluate(
            "({start:document.getElementById('heatmapStart').value,label:document.getElementById('heatmapStartLabel').textContent,snapshot:window.AiGoodBroDashboard.snapshotID,count:window.nativeRenders})"
        )
        while reused?["label"] as? String != "Start date", Date() < nextDeadline {
            RunLoop.current.run(until: Date().addingTimeInterval(0.01))
            reused = evaluate(
                "({start:document.getElementById('heatmapStart').value,label:document.getElementById('heatmapStartLabel').textContent,snapshot:window.AiGoodBroDashboard.snapshotID,count:window.nativeRenders})"
            )
        }
        let oldPreferences = """
            {"heatmapStart":"2026-08-01","heatmapMetric":"cost","range":"30","mode":"bars","stackBy":"client"}
            """.data(using: .utf8)
        let oversizedPreferences = "{\"height\":10000}".data(using: .utf8)
        let undersizedPreferences = "{\"height\":1}".data(using: .utf8)
        guard renderer.state == .ready, reused?["start"] as? String == "2026-08-01", reused?["label"] as? String == "Start date",
            reused?["snapshot"] as? String == snapshot, reused?["count"] as? Int == 1,
            HomeDashboardPreferences.load(data) == received[0],
            HomeDashboardPreferences.load(oldPreferences).height == HomeDashboardPreferences.defaultHeight,
            HomeDashboardPreferences.load(oversizedPreferences).height == HomeDashboardPreferences.maximumHeight,
            HomeDashboardPreferences.load(undersizedPreferences).height == HomeDashboardPreferences.minimumHeight
        else {
            print("Home dashboard native bridge failed: snapshot/preference reuse")
            return false
        }
        var resized = received[1]
        resized.height = 480
        renderer.update(dashboardJSON: fixture, resetAnnotations: [], height: 480, language: .en, homePreferences: resized)
        guard renderer.state == .ready,
            evaluate("({count:window.nativeRenders})")?["count"] as? Int == 1
        else {
            print("Home dashboard native bridge failed: height-only redraw")
            return false
        }
        guard
            let toggles = evaluate(
                """
                (() => {
                  const home = window.AiGoodBroDashboard;
                  const heat = document.querySelector('#dashHeatmap svg');
                  document.querySelector('[data-mode="kline"]').click(); home.render();
                  const heatKept = document.querySelector('#dashHeatmap svg') === heat;
                  const chart = document.querySelector('#dashChart svg');
                  document.querySelector('[data-control="heatmapMetric"] [data-val="tokens"]').click(); home.render();
                  const chartKept = document.querySelector('#dashChart svg') === chart;
                  const tokensHeat = document.querySelector('#dashHeatmap svg');
                  document.querySelector('[data-control="heatmapMetric"] [data-val="tokens"]').click(); home.render();
                  const repeatKept = document.querySelector('#dashHeatmap svg') === tokensHeat;
                  return {heatKept, chartKept, repeatKept};
                })()
                """), toggles["heatKept"] as? Bool == true,
            toggles["chartKept"] as? Bool == true, toggles["repeatKept"] as? Bool == true
        else {
            print("Home dashboard native bridge failed: repeat toggle redraw")
            return false
        }
        let resizedDeadline = Date().addingTimeInterval(3)
        while received.count == 2, Date() < resizedDeadline {
            RunLoop.current.run(until: Date().addingTimeInterval(0.01))
        }
        guard received.count > 2, received.dropFirst(2).allSatisfy({ $0.height == 480 }) else {
            print("Home dashboard native bridge failed: web toggle reset dragged height")
            return false
        }
        renderer.update(
            dashboardJSON: fixture, resetAnnotations: [], height: 480, language: .en,
            homePreferences: resized, summaryCost: .init(value: 19732.09))
        let costDeadline = Date().addingTimeInterval(3)
        while Date() < costDeadline {
            if evaluateValue("window.AiGoodBroDashboard.history.summary.totalCost") as? Double == 19732.09 { break }
            RunLoop.current.run(until: Date().addingTimeInterval(0.01))
        }
        guard evaluateValue("window.AiGoodBroDashboard.history.summary.totalCost") as? Double == 19732.09,
            evaluateValue("document.querySelectorAll('.dash-card-v')[1].textContent") as? String == "13.42万 RMB",
            evaluateValue("Array.from(document.querySelector('.dash-cost-currency').options, option => option.textContent).join('|')") as? String == "RMB|USD",
            evaluateValue("document.querySelector('.summary-resize').dispatchEvent(new KeyboardEvent('keydown',{key:'ArrowRight',bubbles:true})); true") as? Bool == true
        else {
            print("Home dashboard native bridge failed: shared tray cost/metric resize")
            return false
        }
        let widthsDeadline = Date().addingTimeInterval(3)
        while received.last?.summaryWidths.isEmpty != false, Date() < widthsDeadline {
            RunLoop.current.run(until: Date().addingTimeInterval(0.01))
        }
        guard let widths = received.last, widths.summaryWidths.count == 8, widths.isValid,
            HomeDashboardPreferences.load(try? JSONEncoder().encode(widths)).summaryWidths == widths.summaryWidths
        else {
            print("Home dashboard native bridge failed: metric widths persistence")
            return false
        }
        let costValue = "document.querySelector('[data-metric=totalCost] .dash-card-v').textContent"
        func selectCostCurrency(_ currency: String) -> Bool {
            let selected =
                evaluateValue(
                    """
                    (() => {
                      const picker = document.querySelector('.dash-cost-currency');
                      picker.value = '\(currency)'; picker.dispatchEvent(new Event('change', {bubbles:true}));
                      return picker.value;
                    })()
                    """) as? String
            return selected == currency
        }
        _ = evaluateValue("window.costOnlyHeatmap = document.querySelector('#dashHeatmap svg'); window.costOnlyTrend = document.querySelector('#dashChart svg'); true")
        let callbackCount = received.count
        guard selectCostCurrency("USD"), evaluateValue(costValue) as? String == "19,732.09 USD",
            evaluateValue("window.AiGoodBroDashboard.history.summary.totalCost") as? Double == 19732.09,
            evaluateValue("window.costOnlyTrend === document.querySelector('#dashChart svg') && window.costOnlyHeatmap === document.querySelector('#dashHeatmap svg')") as? Bool
                == true
        else {
            print("Home dashboard native bridge failed: currency toggle changed the estimate or charts")
            return false
        }
        let currencyDeadline = Date().addingTimeInterval(3)
        while received.count == callbackCount, Date() < currencyDeadline {
            RunLoop.current.run(until: Date().addingTimeInterval(0.01))
        }
        guard received.count == callbackCount + 1, let usd = received.last, usd.costCurrency == "USD",
            usd.summaryWidths == widths.summaryWidths,
            HomeDashboardPreferences.load(try? JSONEncoder().encode(usd)) == usd,
            HomeDashboardPreferences.load(oldPreferences).costCurrency == "RMB"
        else {
            print("Home dashboard native bridge failed: currency preference persistence")
            return false
        }
        renderer.update(
            dashboardJSON: fixture, resetAnnotations: [], height: 480, language: .en,
            homePreferences: usd, summaryCost: .init(value: 10000))
        let visibleCostDeadline = Date().addingTimeInterval(3)
        while Date() < visibleCostDeadline {
            if evaluateValue(costValue) as? String == "10,000.00 USD" { break }
            RunLoop.current.run(until: Date().addingTimeInterval(0.01))
        }
        guard evaluateValue(costValue) as? String == "10,000.00 USD",
            selectCostCurrency("RMB"), evaluateValue(costValue) as? String == "6.80万 RMB",
            evaluateValue("window.costOnlyHeatmap === document.querySelector('#dashHeatmap svg')") as? Bool == true
        else {
            print("Home dashboard native bridge failed: fixed USD to RMB ten-thousand conversion")
            return false
        }
        renderer.update(
            dashboardJSON: fixture, resetAnnotations: [], height: 480, language: .en,
            homePreferences: widths, summaryCost: .init(value: nil))
        let unknownDeadline = Date().addingTimeInterval(3)
        while Date() < unknownDeadline {
            if evaluateValue("window.AiGoodBroDashboard.history.summary.totalCost == null") as? Bool == true { break }
            RunLoop.current.run(until: Date().addingTimeInterval(0.01))
        }
        guard evaluateValue("window.AiGoodBroDashboard.history.summary.totalCost == null") as? Bool == true,
            evaluateValue(costValue) as? String == "—",
            selectCostCurrency("USD"), evaluateValue(costValue) as? String == "—",
            selectCostCurrency("RMB"), evaluateValue(costValue) as? String == "—"
        else {
            print("Home dashboard native bridge failed: unknown cost gained a currency amount")
            return false
        }
        let shared = TokenMonitorDesktopController.validatedAllTimeUsage(tokens: 27_123_456_789, costUSD: 19732.09)
        guard shared.totalTokens == 27_123_456_789, shared.totalCostUSD == 19732.09,
            TokenMonitorDesktopController.validatedAllTimeUsage(tokens: 0, costUSD: 0).totalTokens == 0,
            TokenMonitorDesktopController.validatedAllTimeUsage(tokens: 9_007_199_254_740_992, costUSD: 0).totalTokens == nil,
            TokenMonitorDesktopController.validatedAllTimeUsage(tokens: -1, costUSD: -1).totalCostUSD == nil
        else {
            print("Home dashboard native bridge failed: desktop whole-token validation")
            return false
        }
        _ = evaluateValue("window.totalHeatmap = document.querySelector('#dashHeatmap svg'); window.totalChart = document.querySelector('#dashChart svg'); true")
        for (tokens, cost, text): (Int64?, Double?, String) in [
            (shared.totalTokens, shared.totalCostUSD, "27,123,456,789"),
            (27_123_456_790, 19733.1, "27,123,456,790"),
            (9_007_199_254_740_993, 19733.1, "9,007,199,254,740,993"),
            (Int64.max, 19733.1, "9,223,372,036,854,775,807"),
            (0, 0, "0"),
            (nil, nil, "—"),
            (nil, 1.25, "—"),
        ] {
            renderer.update(
                dashboardJSON: fixture, resetAnnotations: [], height: 480, language: .en,
                homePreferences: widths, summaryTotals: .init(tokens: tokens, costUSD: cost))
            let totalsDeadline = Date().addingTimeInterval(3)
            while Date() < totalsDeadline {
                if evaluateValue("document.querySelectorAll('.dash-card-v')[0].textContent") as? String == text,
                    evaluateValue("window.AiGoodBroDashboard.history.summary.totalCost") as? Double == cost
                {
                    break
                }
                RunLoop.current.run(until: Date().addingTimeInterval(0.01))
            }
            guard evaluateValue("document.querySelectorAll('.dash-card-v')[0].textContent") as? String == text,
                evaluateValue("window.AiGoodBroDashboard.history.summary.totalCost") as? Double == cost,
                evaluateValue("window.totalHeatmap === document.querySelector('#dashHeatmap svg') && window.totalChart === document.querySelector('#dashChart svg')") as? Bool
                    == true
            else {
                print("Home dashboard native bridge failed: atomic totals/precision/cache update")
                return false
            }
            if cost == nil, evaluateValue(costValue) as? String != "—" {
                print("Home dashboard native bridge failed: disconnected cost reused native scope")
                return false
            }
            if cost == 0, evaluateValue(costValue) as? String != "0.00万 RMB" {
                print("Home dashboard native bridge failed: known zero became unknown")
                return false
            }
        }
        renderer.update(
            dashboardJSON: fixture, resetAnnotations: [], height: 480, language: .en,
            homePreferences: widths)
        let nativeDeadline = Date().addingTimeInterval(3)
        while Date() < nativeDeadline {
            if evaluateValue("document.querySelectorAll('.dash-card-v')[0].textContent") as? String == "15,000,000,000" { break }
            RunLoop.current.run(until: Date().addingTimeInterval(0.01))
        }
        guard evaluateValue("document.querySelectorAll('.dash-card-v')[0].textContent") as? String == "15,000,000,000",
            evaluateValue("window.AiGoodBroDashboard.history.summary.totalCost") as? Double == 3
        else {
            print("Home dashboard native bridge failed: native preview fallback after desktop option removal")
            return false
        }
        // Exercise the complete production renderer with bounded snapshots that
        // exceed the former 16 MiB ceiling. Native cumulative cost must travel
        // with the snapshot rather than silently falling back to history cost.
        guard let fixtureData = fixture.data(using: .utf8),
            var largeObject = (try? JSONSerialization.jsonObject(with: fixtureData)) as? [String: Any],
            var payload = largeObject["payload"] as? [String: Any],
            var aggregate = payload["aggregate"] as? [String: Any]
        else { return false }
        largeObject["requestId"] = "large-dashboard-fixture"
        largeObject["engine"] = ["repository": "Javis603/token-monitor", "commit": TokenMonitorResponse.commit, "version": "fixture"]
        largeObject["status"] = "partial"
        largeObject["sources"] = []
        largeObject["errors"] = []
        largeObject["coverage"] = ["entries": [], "days": [], "cost": "known"]
        for (index, size) in [18 * 1_024 * 1_024, 32 * 1_024 * 1_024].enumerated() {
            let expectedCost = Double(41 + index)
            aggregate["allTime"] = ["costUsd": expectedCost]
            payload["aggregate"] = aggregate
            largeObject["payload"] = payload
            guard let bytes = try? JSONSerialization.data(withJSONObject: largeObject),
                let json = String(data: bytes, encoding: .utf8)
            else { return false }
            let large = json + String(repeating: " ", count: size - bytes.count)
            let previousSnapshot = evaluateValue("window.AiGoodBroDashboard.snapshotID") as? String
            renderer.update(dashboardJSON: large, resetAnnotations: [], height: 480, language: .en, homePreferences: widths)
            let largeDeadline = Date().addingTimeInterval(15)
            while Date() < largeDeadline, renderer.state != .failed(.invalidData) {
                if renderer.state == .ready,
                    evaluateValue("window.AiGoodBroDashboard.snapshotID") as? String != previousSnapshot,
                    evaluateValue("window.AiGoodBroDashboard.history.summary.totalCost") as? Double == expectedCost
                {
                    break
                }
                RunLoop.current.run(until: Date().addingTimeInterval(0.01))
            }
            guard renderer.state == .ready,
                evaluateValue("window.AiGoodBroDashboard.snapshotID") as? String != previousSnapshot,
                evaluateValue("window.AiGoodBroDashboard.history.summary.totalCost") as? Double == expectedCost,
                evaluateValue("!!document.querySelector('#dashHeatmap svg') && !!document.querySelector('#dashChart svg')") as? Bool == true
            else {
                print("Home dashboard native bridge failed: large snapshot transport or cumulative cost (\(size) bytes)")
                return false
            }
        }
        let oversized = fixture + String(repeating: " ", count: 32 * 1_024 * 1_024 + 1 - fixture.utf8.count)
        renderer.update(dashboardJSON: oversized, resetAnnotations: [], height: 480, homePreferences: widths)
        guard renderer.state == .failed(.invalidData) else {
            print("Home dashboard native bridge failed: oversized snapshot was accepted")
            return false
        }
        print("Home dashboard bounds passed: 18 MiB and 32 MiB render with native cost; 32 MiB plus one byte is rejected")

        print(
            "Home dashboard native bridge passed: atomic tray Token and RMB/USD cost totals, exact integers, unknown/zero, saved metric widths, split panes, guarded callbacks and snapshot reuse"
        )
        return true
    }

    /// A temporary socket producer exercises production polling and invalidation
    /// without launching Electron or reading any account/session data.
    private static func desktopTotalsSelfTest() -> Bool {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("aigoodbro-totals-fixture-\(UUID().uuidString)", isDirectory: true)
        let support = root.appendingPathComponent("support", isDirectory: true)
        let producer = root.appendingPathComponent("fixture-helper")
        let responseURL = support.appendingPathComponent("reply.json")
        let initialScope = String(repeating: "b", count: 64)
        let controller = TokenMonitorDesktopController(
            executableOverride: producer, supportDirectoryOverride: support, startupAttempts: 40,
            homePendingLimitSeconds: 0.05)
        defer {
            controller.shutdown()
            try? FileManager.default.removeItem(at: root)
        }
        func writeResponse(_ object: [String: Any]) throws {
            var object = object
            if object["homeUsageScope"] == nil { object["homeUsageScope"] = initialScope }
            if var snapshot = object["homeUsage"] as? [String: Any], snapshot["scopeKey"] == nil {
                snapshot["scopeKey"] = initialScope
                object["homeUsage"] = snapshot
            }
            try JSONSerialization.data(withJSONObject: object).write(to: responseURL, options: .atomic)
        }
        func waitFor(_ condition: () -> Bool, seconds: Double = 4) -> Bool {
            let deadline = Date().addingTimeInterval(seconds)
            while !condition(), Date() < deadline { RunLoop.current.run(until: Date().addingTimeInterval(0.01)) }
            return condition()
        }
        do {
            try FileManager.default.createDirectory(at: support, withIntermediateDirectories: true)
            try writeResponse(["ready": true])
            let script = """
                #!/usr/bin/env python3
                import json, os, socket
                control = os.environ['AIGOODBRO_TOKEN_MONITOR_SOCKET']
                response_file = os.path.join(os.path.dirname(os.environ['AIGOODBRO_TOKEN_MONITOR_USER_DATA']), 'reply.json')
                server = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
                server.bind(control)
                os.chmod(control, 0o600)
                server.listen(4)
                while True:
                    connection, _ = server.accept()
                    with connection:
                        data = b''
                        while b'\\n' not in data:
                            chunk = connection.recv(4096)
                            if not chunk:
                                break
                            data += chunk
                        request = json.loads(data.split(b'\\n')[0])
                        if request['cmd'] == 'quit':
                            connection.sendall((json.dumps({'id': request['id'], 'ok': True}) + '\\n').encode())
                            break
                        with open(response_file) as response:
                            payload = json.load(response)
                        if payload.pop('exit', False):
                            break
                        payload.update({'id': request['id'], 'ok': True, 'trayVisible': False})
                        connection.sendall((json.dumps(payload) + '\\n').encode())
                server.close()
                """
            try script.write(to: producer, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: producer.path)
            controller.startIfBundled()
            guard waitFor({ controller.isReady }), controller.allTimeUsage.totalTokens == nil,
                controller.allTimeUsage.totalCostUSD == nil
            else { throw TotalsFixtureFailure.failed("connected unknown bootstrap") }
            try writeResponse(["ready": true, "allTimeTokens": 27_123_456_789, "allTimeCostUsd": 19732.09])
            guard waitFor({ controller.allTimeUsage == .init(totalTokens: 27_123_456_789, totalCostUSD: 19732.09) })
            else { throw TotalsFixtureFailure.failed("snapshot polling") }
            let homeJSON = """
                {"schemaVersion":1,"authority":"token-monitor-desktop","coverage":{"tokens":"known","cost":"known"},"payload":{"aggregate":{"allTime":{"totalTokens":27123456789,"costUsd":19732.09},"history":{"daily":[],"summary":{"totalTokens":27123456789,"totalCost":19732.09}}}}}
                """
            let homeRevision = String(repeating: "a", count: 64)
            try writeResponse(["ready": true, "homeUsage": ["pending": true]])
            var homeReadDone = false
            Task {
                await controller.refreshHomeUsage()
                homeReadDone = true
            }
            guard waitFor({ homeReadDone }), controller.homeUsage.phase == .pending,
                controller.homeUsage.dashboardJSON == nil
            else { throw TotalsFixtureFailure.failed("first pending has no charts") }
            RunLoop.current.run(until: Date().addingTimeInterval(0.1))
            homeReadDone = false
            Task {
                await controller.refreshHomeUsage()
                homeReadDone = true
            }
            guard waitFor({ homeReadDone }), controller.homeUsage.phase == .delayed,
                controller.homeUsage.dashboardJSON == nil
            else { throw TotalsFixtureFailure.failed("first long pending is explicit") }
            try writeResponse([
                "ready": true, "allTimeTokens": 27_123_456_789, "allTimeCostUsd": 19732.09,
                "homeUsage": ["revision": homeRevision, "dashboardJSON": homeJSON],
            ])
            homeReadDone = false
            Task {
                await controller.refreshHomeUsage()
                homeReadDone = true
            }
            guard waitFor({ homeReadDone }), controller.homeUsage.phase == .ready,
                controller.homeUsage.dashboardJSON == homeJSON
            else { throw TotalsFixtureFailure.failed("shared home snapshot") }
            try writeResponse(["ready": true, "homeUsage": ["pending": true]])
            homeReadDone = false
            Task {
                await controller.refreshHomeUsage()
                homeReadDone = true
            }
            guard waitFor({ homeReadDone }), controller.homeUsage.phase == .pending,
                controller.homeUsage.dashboardJSON == homeJSON, controller.homeUsage.revision == homeRevision
            else { throw TotalsFixtureFailure.failed("same-scope pending keeps previous charts") }
            RunLoop.current.run(until: Date().addingTimeInterval(0.1))
            homeReadDone = false
            Task {
                await controller.refreshHomeUsage()
                homeReadDone = true
            }
            guard waitFor({ homeReadDone }), controller.homeUsage.phase == .delayed,
                controller.homeUsage.dashboardJSON == homeJSON
            else { throw TotalsFixtureFailure.failed("long pending is explicit and keeps previous charts") }
            try writeResponse(["ready": true, "homeUsage": ["revision": homeRevision, "unchanged": true]])
            homeReadDone = false
            Task {
                await controller.refreshHomeUsage()
                homeReadDone = true
            }
            guard waitFor({ homeReadDone }), controller.homeUsage.phase == .ready, controller.homeUsage.dashboardJSON == homeJSON
            else { throw TotalsFixtureFailure.failed("unchanged home keeps cached charts") }
            try writeResponse([
                "ready": true,
                "homeUsage": [
                    "revision": homeRevision,
                    "dashboardJSON": homeJSON.replacingOccurrences(of: "\"daily\":[]", with: "\"daily\":[],\"prompt\":\"must-not-cross\""),
                ],
            ])
            homeReadDone = false
            Task {
                await controller.refreshHomeUsage()
                homeReadDone = true
            }
            guard waitFor({ homeReadDone }), controller.homeUsage.phase == .unavailable,
                controller.homeUsage.dashboardJSON == homeJSON
            else { throw TotalsFixtureFailure.failed("unsafe home snapshot rejected without corrupting cache") }
            try writeResponse(["ready": true, "homeUsage": ["pending": true]])
            homeReadDone = false
            Task {
                await controller.refreshHomeUsage()
                homeReadDone = true
            }
            guard waitFor({ homeReadDone }), controller.homeUsage.phase == .pending,
                controller.homeUsage.dashboardJSON == homeJSON
            else { throw TotalsFixtureFailure.failed("valid same-scope pending retry preserves previous charts") }
            try writeResponse(["ready": true, "homeUsage": ["revision": homeRevision, "unchanged": true]])
            homeReadDone = false
            Task {
                await controller.refreshHomeUsage()
                homeReadDone = true
            }
            guard waitFor({ homeReadDone }), controller.homeUsage.phase == .ready,
                controller.homeUsage.dashboardJSON == homeJSON
            else { throw TotalsFixtureFailure.failed("successful unchanged response clears failure") }
            try writeResponse(["ready": true, "homeUsage": ["scopeKey": String(repeating: "c", count: 64), "pending": true]])
            homeReadDone = false
            Task {
                await controller.refreshHomeUsage()
                homeReadDone = true
            }
            guard waitFor({ homeReadDone }), controller.homeUsage.phase == .unavailable,
                controller.homeUsage.dashboardJSON == nil
            else { throw TotalsFixtureFailure.failed("mismatched reply scope clears previous charts") }
            try writeResponse(["ready": true, "homeUsage": ["revision": homeRevision, "dashboardJSON": homeJSON]])
            homeReadDone = false
            Task {
                await controller.refreshHomeUsage()
                homeReadDone = true
            }
            guard waitFor({ homeReadDone }), controller.homeUsage.phase == .ready,
                controller.homeUsage.dashboardJSON == homeJSON
            else { throw TotalsFixtureFailure.failed("valid reply restores same-scope charts") }
            try writeResponse(["ready": true, "homeUsageScope": String(repeating: "c", count: 64)])
            guard waitFor({ controller.homeUsage.dashboardJSON == nil })
            else { throw TotalsFixtureFailure.failed("changed scope clears previous charts") }
            try writeResponse(["ready": true, "allTimeCostUsd": 1.25])
            guard waitFor({ controller.allTimeUsage == .init(totalTokens: nil, totalCostUSD: 1.25) }), controller.isReady
            else { throw TotalsFixtureFailure.failed("connected token evidence loss") }
            try writeResponse(["ready": true, "allTimeTokens": 0, "allTimeCostUsd": 0])
            guard waitFor({ controller.allTimeUsage == .init(totalTokens: 0, totalCostUSD: 0) })
            else { throw TotalsFixtureFailure.failed("recorded zero") }
            try writeResponse(["ready": false])
            guard waitFor({ !controller.isReady && controller.allTimeUsage == .init(totalTokens: nil, totalCostUSD: nil) }, seconds: 5)
            else { throw TotalsFixtureFailure.failed("missed-status stale clearing") }
            guard controller.homeUsage.dashboardJSON == nil, controller.homeUsage.phase == .unavailable
            else { throw TotalsFixtureFailure.failed("disconnected home snapshot cleared and unavailable") }
            try writeResponse(["ready": true, "allTimeTokens": 28_123_456_789, "allTimeCostUsd": 20732.09])
            guard waitFor({ controller.isReady && controller.allTimeUsage == .init(totalTokens: 28_123_456_789, totalCostUSD: 20732.09) })
            else { throw TotalsFixtureFailure.failed("status recovery") }
            try writeResponse(["exit": true])
            guard waitFor({ !controller.isReady && controller.allTimeUsage == .init(totalTokens: nil, totalCostUSD: nil) })
            else { throw TotalsFixtureFailure.failed("owned helper termination") }
            print("Desktop totals fixture passed: connected unknown, atomic polling, evidence loss, zero, stale clearing, recovery and termination")
            return true
        } catch {
            print("Desktop totals fixture failed: \(error)")
            return false
        }
    }

    private enum TotalsFixtureFailure: Error { case failed(String) }

    /// Source asset first: it is the contract under test. The bundled copy is
    /// only a fallback; a make build keeps it identical to source.
    private static func assetURL() -> URL? {
        sourceAssetURL() ?? bundledAssetURL()
    }

    private static func bundledAssetURL() -> URL? {
        guard let resourceURL = Bundle.main.resourceURL else { return nil }
        let url = resourceURL.appendingPathComponent("UpstreamCharts/standalone.html")
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    private static func sourceAssetURL() -> URL? {
        let url = URL(fileURLWithPath: FileManager.default.currentDirectoryPath, isDirectory: true)
            .appendingPathComponent("Resources/UpstreamCharts/standalone.html")
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    private static func wait(on semaphore: DispatchSemaphore, seconds: TimeInterval) {
        let deadline = Date().addingTimeInterval(seconds)
        while semaphore.wait(timeout: .now()) != .success, Date() < deadline {
            RunLoop.current.run(until: Date().addingTimeInterval(0.005))
        }
    }
}
