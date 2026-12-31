import UIKit
import WebKit

@main
final class AppDelegate: UIResponder, UIApplicationDelegate {}

@MainActor
final class SceneDelegate: UIResponder, UIWindowSceneDelegate {
    var window: UIWindow?
    private let sleepControl = SleepControl()

    func scene(_ scene: UIScene, willConnectTo session: UISceneSession,
               options connectionOptions: UIScene.ConnectionOptions) {
        guard let scene = scene as? UIWindowScene else { return }
        let window = UIWindow(windowScene: scene)
        let planner = PlannerController()
        planner.onWakeMode = { [weak self] value in self?.sleepControl.setMode(value) }
        window.rootViewController = planner
        self.window = window
        window.makeKeyAndVisible()
    }

    func sceneDidBecomeActive(_ scene: UIScene) { sleepControl.setActive(true) }
    func sceneWillResignActive(_ scene: UIScene) { sleepControl.setActive(false) }
    func sceneDidEnterBackground(_ scene: UIScene) { sleepControl.setActive(false) }
    func sceneDidDisconnect(_ scene: UIScene) { sleepControl.setActive(false) }
}

// Le réglage est conservé par index.html et transmis à chaque chargement.
@MainActor
private final class SleepControl: NSObject {
    private enum Mode: String { case power, always, never }
    private var mode = Mode.power
    private var active = false

    override init() {
        super.init()
        NotificationCenter.default.addObserver(
            self, selector: #selector(update), name: UIDevice.batteryStateDidChangeNotification, object: nil
        )
    }

    func setMode(_ value: String) {
        guard let mode = Mode(rawValue: value) else { return }
        self.mode = mode
        update()
    }

    func setActive(_ active: Bool) {
        self.active = active
        UIDevice.current.isBatteryMonitoringEnabled = active
        update()
    }

    @objc private func update() {
        let battery = UIDevice.current.batteryState
        let powered = battery == .charging || battery == .full
        UIApplication.shared.isIdleTimerDisabled = active && (mode == .always || (mode == .power && powered))
    }
}

@MainActor
private final class PlannerController: UIViewController, WKNavigationDelegate {
    var onWakeMode: ((String) -> Void)?
    private let entry = Bundle.main.url(forResource: "index", withExtension: "html")!
    private var web: WKWebView!
    private let nova = NovaService()
    private let voice = NouraVoice()
    private let night = UIColor(red: 10/255, green: 7/255, blue: 6/255, alpha: 1)

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = night
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .default()
        configuration.preferences.javaScriptCanOpenWindowsAutomatically = false
        let bridge = LocalBridge(owner: self)
        configuration.userContentController.add(bridge, name: "lifeExport")
        configuration.userContentController.add(bridge, name: "lifeAwake")
        configuration.userContentController.add(bridge, name:"lifeVoice")
        configuration.userContentController.add(bridge, name:"nova")

        web = WKWebView(frame: .zero, configuration: configuration)
        voice.attach(web)
        web.navigationDelegate = self
        web.underPageBackgroundColor = night
        web.isOpaque = false
        web.backgroundColor = night
        web.scrollView.contentInsetAdjustmentBehavior = .never
        web.scrollView.bounces = false
        web.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(web)
        let area = view.safeAreaLayoutGuide
        NSLayoutConstraint.activate([
            web.topAnchor.constraint(equalTo: area.topAnchor),
            web.bottomAnchor.constraint(equalTo: area.bottomAnchor),
            web.leadingAnchor.constraint(equalTo: area.leadingAnchor),
            web.trailingAnchor.constraint(equalTo: area.trailingAnchor)
        ])
        loadPlanner()
    }

    private func loadPlanner() {
        web.loadFileURL(entry, allowingReadAccessTo: entry)
    }

    private func isEntry(_ url: URL?) -> Bool {
        guard let url, url.isFileURL else { return false }
        return url.standardizedFileURL.path == entry.standardizedFileURL.path
    }

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                 decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        decisionHandler(isEntry(action.request.url) ? .allow : .cancel)
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        voice.detach()
        nova.reset()
        loadPlanner()
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!,
                 withError error: Error) {
        guard (error as NSError).code != NSURLErrorCancelled, presentedViewController == nil else { return }
        let alert = UIAlertController(title: "Life OS 2027",
                                      message: "Impossible d’ouvrir le tableau de bord.",
                                      preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "Réessayer", style: .default) { [weak self] _ in
            self?.loadPlanner()
        })
        present(alert, animated: true)
    }

    func receive(_ message: WKScriptMessage) {
        guard message.webView === web, message.frameInfo.isMainFrame,
              isEntry(message.frameInfo.request.url) else { return }
        switch message.name {
        case "lifeVoice": voice.receive(message.body)
        case "nova": nova.receive(message.body,web:web,owner:self)
        case "lifeAwake":
            if let mode = message.body as? String { onWakeMode?(mode) }
        case "lifeExport":
            guard let payload = message.body as? [String: String],
                  let name = payload["name"], let text = payload["text"],
                  (name as NSString).lastPathComponent == name,
                  ["json", "ics"].contains((name as NSString).pathExtension.lowercased()) else { return }
            share(name: name, text: text)
        default:
            return
        }
    }

    private func share(name: String, text: String) {
        guard presentedViewController == nil else { return }
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        let url = directory.appendingPathComponent(name)
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
            try text.write(to: url, atomically: true, encoding: .utf8)
        } catch {
            try? FileManager.default.removeItem(at: directory)
            exportFailed()
            return
        }
        let share = UIActivityViewController(activityItems: [url], applicationActivities: nil)
        if let popover = share.popoverPresentationController {
            popover.sourceView = view
            popover.sourceRect = CGRect(x: view.bounds.midX, y: view.bounds.midY, width: 1, height: 1)
            popover.permittedArrowDirections = []
        }
        share.completionWithItemsHandler = { [weak self] _, completed, _, error in
            try? FileManager.default.removeItem(at: directory)
            if error != nil {
                self?.exportFailed()
            } else if completed {
                self?.web.evaluateJavaScript("WP.app.toast(L('File shared','Fichier partagé','تشارك الملف','Archivo compartido','File condiviso'))")
            } else {
                self?.web.evaluateJavaScript("WP.app.hideToast()")
            }
        }
        present(share, animated: true)
    }

    private func exportFailed() {
        web.evaluateJavaScript("WP.app.toast(L('Export failed','Échec de l’export','ما قدرناش نخرّجو الملف','Error al exportar','Esportazione non riuscita'))")
    }
}

// WKUserContentController détient le pont. La référence faible libère la vue avec la scène.
@MainActor
private final class LocalBridge: NSObject, WKScriptMessageHandler {
    private weak var owner: PlannerController?
    init(owner: PlannerController) { self.owner = owner }
    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        owner?.receive(message)
    }
}
