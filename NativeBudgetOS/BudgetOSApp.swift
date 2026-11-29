import SwiftUI
import WebKit
import UIKit

@MainActor
final class BudgetOSWebBridge: ObservableObject {
    @Published var selectedTab = "home"
    weak var webView: WKWebView?

    func navigate(to screen: String) {
        if ["home", "budget", "spending", "networth"].contains(screen) {
            selectedTab = screen
        }
        webView?.evaluateJavaScript("window.navigate && window.navigate('\(screen)')")
    }

    func openMore() {
        webView?.evaluateJavaScript("window.openMore && window.openMore()")
    }

    func openSync() {
        webView?.evaluateJavaScript("window.bosxOpenGoogleAccount && window.bosxOpenGoogleAccount()")
    }

    func quickAction(_ action: String) {
        webView?.evaluateJavaScript("window.quickAction && window.quickAction('\(action)')")
    }
}

@main
struct BudgetOSNativeApp: App {
    @StateObject private var bridge = BudgetOSWebBridge()

    var body: some Scene {
        WindowGroup {
            BudgetOSRootView(bridge: bridge)
                .preferredColorScheme(.dark)
            }
    }
}

struct BudgetOSRootView: View {
    @ObservedObject var bridge: BudgetOSWebBridge
    @State private var isQuickAddPresented = false

    private let background = Color(red: 9/255, green: 7/255, blue: 20/255)

    var body: some View {
        GeometryReader { geometry in
            VStack(spacing: 0) {
                NativeTopBar(bridge: bridge)
                    .frame(maxWidth: .infinity)
                BudgetOSWebView(bridge: bridge)
                    .frame(width: geometry.size.width, height: geometry.size.height - 62)
                    .clipped()
            }
            .frame(width: geometry.size.width, height: geometry.size.height, alignment: .top)
            .background(background)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(background.ignoresSafeArea())
        .safeAreaInset(edge: .bottom, spacing: 0) {
            NativeTabBar(
                selectedTab: $bridge.selectedTab,
                onSelect: { bridge.navigate(to: $0) },
                onAdd: { isQuickAddPresented = true }
            )
            .background {
                LinearGradient(
                    colors: [background.opacity(0.88), background],
                    startPoint: .top,
                    endPoint: .bottom
                )
                .ignoresSafeArea(edges: .bottom)
            }
        }
        .sheet(isPresented: $isQuickAddPresented) {
            BudgetOSQuickAddSheet { action in
                isQuickAddPresented = false
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.28) {
                    bridge.quickAction(action)
                }
            }
            .presentationDetents([.height(462), .large])
            .presentationDragIndicator(.visible)
            .presentationCornerRadius(28)
            .presentationBackground(Color(red: 20/255, green: 16/255, blue: 34/255))
        }
    }
}

struct NativeTopBar: View {
    @ObservedObject var bridge: BudgetOSWebBridge

    var body: some View {
        HStack(spacing: 9) {
            ZStack {
                RoundedRectangle(cornerRadius: 13, style: .continuous)
                    .fill(LinearGradient(
                        colors: [Color(red: 0.60, green: 0.28, blue: 1.0), Color(red: 0.34, green: 0.13, blue: 0.68)],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    ))
                Image(systemName: "chart.xyaxis.line")
                    .font(.system(size: 20, weight: .bold))
                    .foregroundStyle(.white)
            }
            .frame(width: 40, height: 40)
            .overlay(RoundedRectangle(cornerRadius: 13).stroke(.white.opacity(0.18), lineWidth: 1))

            VStack(alignment: .leading, spacing: 2) {
                Text("BUDGET OS")
                    .font(.system(size: 11, weight: .bold, design: .rounded))
                    .tracking(0.8)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                    .foregroundStyle(.white)
                Text("PLAN · TRACK · GROW")
                    .font(.system(size: 7, weight: .medium, design: .rounded))
                    .tracking(1.0)
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
                    .foregroundStyle(.white.opacity(0.55))
            }

            Spacer(minLength: 4)

            topButton("icloud.and.arrow.up", label: "Sign in and sync") { bridge.openSync() }
            topButton("sparkles", label: "Jarvis assistant") { bridge.navigate(to: "jarvis") }
            topButton("gearshape", label: "Settings") { bridge.navigate(to: "settings") }
            topButton("square.grid.2x2", label: "More features") { bridge.openMore() }
        }
        .padding(.horizontal, 16)
        .padding(.top, 8)
        .padding(.bottom, 10)
        .background(Color(red: 12/255, green: 9/255, blue: 25/255))
    }

    private func topButton(_ symbol: String, label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 16, weight: .medium))
                .foregroundStyle(Color(red: 0.85, green: 0.77, blue: 1.0))
                .frame(width: 34, height: 38)
                .background(.white.opacity(0.055), in: RoundedRectangle(cornerRadius: 13, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 13).stroke(.white.opacity(0.10), lineWidth: 1))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }
}

struct NativeTabBar: View {
    @Binding var selectedTab: String
    let onSelect: (String) -> Void
    let onAdd: () -> Void

    var body: some View {
        HStack(spacing: 0) {
            tab("Home", symbol: "house", screen: "home")
            tab("Budget", symbol: "square.grid.2x2", screen: "budget")

            Button(action: onAdd) {
                Image(systemName: "plus")
                    .font(.system(size: 25, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: 52, height: 52)
                    .background(
                        LinearGradient(
                            colors: [Color(red: 0.73, green: 0.38, blue: 1), Color(red: 0.48, green: 0.19, blue: 0.91)],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        ),
                        in: Circle()
                    )
                    .overlay(Circle().stroke(.white.opacity(0.30), lineWidth: 1))
                    .shadow(color: Color.purple.opacity(0.32), radius: 12, y: 4)
            }
            .buttonStyle(.plain)
            .frame(maxWidth: .infinity)
            .accessibilityLabel("Quick Add")

            tab("Spending", symbol: "chart.pie", screen: "spending")
            tab("Net Worth", symbol: "diamond", screen: "networth")
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 8)
        .background {
            RoundedRectangle(cornerRadius: 25, style: .continuous)
                .fill(.ultraThinMaterial)
                .overlay(
                    RoundedRectangle(cornerRadius: 25, style: .continuous)
                        .stroke(.white.opacity(0.13), lineWidth: 1)
                )
        }
        .shadow(color: .black.opacity(0.28), radius: 16, y: 5)
        .padding(.horizontal, 14)
        .padding(.top, 7)
        .padding(.bottom, 5)
    }

    private func tab(_ title: String, symbol: String, screen: String) -> some View {
        Button { onSelect(screen) } label: {
            VStack(spacing: 4) {
                Image(systemName: symbol)
                    .font(.system(size: 18, weight: selectedTab == screen ? .semibold : .regular))
                Text(title)
                    .font(.system(size: 10, weight: selectedTab == screen ? .semibold : .medium))
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
            }
            .foregroundStyle(selectedTab == screen ? Color(red: 0.84, green: 0.65, blue: 1) : Color.white.opacity(0.68))
            .frame(maxWidth: .infinity)
            .frame(height: 52)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

private struct QuickAddItem: Identifiable {
    let id: String
    let title: String
    let detail: String
    let symbol: String
}

struct BudgetOSQuickAddSheet: View {
    let onSelect: (String) -> Void

    private let items = [
        QuickAddItem(id: "transaction", title: "Transaction", detail: "Add an expense or income", symbol: "arrow.left.arrow.right"),
        QuickAddItem(id: "income", title: "Income", detail: "Record money received", symbol: "arrow.down.left"),
        QuickAddItem(id: "expense", title: "Expense", detail: "Record money spent", symbol: "arrow.up.right"),
        QuickAddItem(id: "category", title: "Category", detail: "Create a budget category", symbol: "square.grid.2x2"),
        QuickAddItem(id: "loan", title: "Loan / EMI", detail: "Track a loan or EMI", symbol: "calendar.badge.clock"),
        QuickAddItem(id: "bill", title: "Fixed Bill", detail: "Schedule a monthly bill", symbol: "calendar")
    ]

    private let columns = [GridItem(.flexible(), spacing: 11), GridItem(.flexible(), spacing: 11)]

    var body: some View {
        VStack(alignment: .leading, spacing: 17) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Quick Add")
                    .font(.system(size: 23, weight: .bold, design: .rounded))
                    .foregroundStyle(.white)
                Text("Choose what you want to add to BudgetOS.")
                    .font(.system(size: 13))
                    .foregroundStyle(.white.opacity(0.62))
            }
            LazyVGrid(columns: columns, spacing: 11) {
                ForEach(items) { item in
                    Button { onSelect(item.id) } label: {
                        VStack(alignment: .leading, spacing: 9) {
                            Image(systemName: item.symbol)
                                .font(.system(size: 18, weight: .semibold))
                                .foregroundStyle(Color(red: 0.84, green: 0.66, blue: 1))
                                .frame(width: 36, height: 36)
                                .background(Color.purple.opacity(0.20), in: RoundedRectangle(cornerRadius: 11))
                            Text(item.title)
                                .font(.system(size: 14, weight: .semibold))
                                .foregroundStyle(.white)
                            Text(item.detail)
                                .font(.system(size: 11))
                                .foregroundStyle(.white.opacity(0.58))
                                .lineLimit(2)
                                .multilineTextAlignment(.leading)
                        }
                        .frame(maxWidth: .infinity, minHeight: 105, alignment: .leading)
                        .padding(12)
                        .background(.white.opacity(0.055), in: RoundedRectangle(cornerRadius: 17, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 17, style: .continuous).stroke(.white.opacity(0.09), lineWidth: 1))
                        .contentShape(RoundedRectangle(cornerRadius: 17, style: .continuous))
                    }
                    .buttonStyle(.plain)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 20)
        .padding(.top, 28)
        .padding(.bottom, 18)
    }
}

struct BudgetOSWebView: UIViewRepresentable {
    let bridge: BudgetOSWebBridge

    func makeUIView(context: Context) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .default()
        configuration.allowsInlineMediaPlayback = true
        configuration.mediaTypesRequiringUserActionForPlayback = []

        let contentController = WKUserContentController()
        contentController.add(context.coordinator, name: "budgetOSNavigation")
        configuration.userContentController = contentController

        let webView = WKWebView(frame: .zero, configuration: configuration)
        bridge.webView = webView
        webView.navigationDelegate = context.coordinator
        webView.uiDelegate = context.coordinator
        webView.isOpaque = false
        webView.backgroundColor = UIColor(red: 9/255, green: 4/255, blue: 20/255, alpha: 1)
        webView.scrollView.backgroundColor = webView.backgroundColor
        webView.scrollView.contentInsetAdjustmentBehavior = .never
        webView.scrollView.alwaysBounceVertical = true
        webView.scrollView.contentInset = .zero
        webView.scrollView.scrollIndicatorInsets = .zero
        webView.scrollView.verticalScrollIndicatorInsets = .zero
        webView.scrollView.horizontalScrollIndicatorInsets = .zero
        webView.scrollView.minimumZoomScale = 1
        webView.scrollView.maximumZoomScale = 1
        webView.scrollView.bouncesZoom = false

        if let htmlURL = Bundle.main.url(forResource: "index", withExtension: "html", subdirectory: "WebApp") {
            webView.loadFileURL(htmlURL, allowingReadAccessTo: htmlURL.deletingLastPathComponent())
        } else {
            webView.loadHTMLString("<html><body style='background:#090414;color:white;font:17px -apple-system;padding:30px'>BudgetOS app files are missing from this build.</body></html>", baseURL: nil)
        }
        return webView
    }

    func updateUIView(_ webView: WKWebView, context: Context) {}

    func makeCoordinator() -> Coordinator { Coordinator(bridge: bridge) }

    final class Coordinator: NSObject, WKNavigationDelegate, WKUIDelegate, WKScriptMessageHandler {
        private weak var bridge: BudgetOSWebBridge?

        init(bridge: BudgetOSWebBridge) {
            self.bridge = bridge
        }

        func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
            guard message.name == "budgetOSNavigation", let screen = message.body as? String else { return }
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                if ["home", "budget", "spending", "networth"].contains(screen) {
                    self.bridge?.selectedTab = screen
                }
            }
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            let script = """
            document.documentElement.style.webkitTextSizeAdjust = '100%';
            document.body.style.maxWidth = '100vw';
            document.body.style.overflowX = 'hidden';
            if (typeof window.navigate === 'function' && !window.__budgetOSNativeNavigationHooked) {
              const budgetOSOriginalNavigate = window.navigate;
              window.navigate = function(screen) {
                const result = budgetOSOriginalNavigate.apply(this, arguments);
                window.webkit.messageHandlers.budgetOSNavigation.postMessage(screen);
                return result;
              };
              window.__budgetOSNativeNavigationHooked = true;
            }
            """
            webView.evaluateJavaScript(script)
        }

        func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction, decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
            if let url = navigationAction.request.url,
               navigationAction.navigationType == .linkActivated,
               url.scheme != "file" {
                UIApplication.shared.open(url)
                decisionHandler(.cancel)
                return
            }
            decisionHandler(.allow)
        }

        func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration, for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
            if navigationAction.targetFrame == nil, let url = navigationAction.request.url {
                webView.load(URLRequest(url: url))
            }
            return nil
        }
    }
}
