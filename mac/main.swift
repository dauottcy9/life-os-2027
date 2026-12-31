import AppKit
import UniformTypeIdentifiers
import WebKit

@MainActor
final class App: NSObject, NSApplicationDelegate, WKNavigationDelegate, WKUIDelegate,
  WKScriptMessageHandler
{
  var window: NSWindow!
  var web: WKWebView!
  let entry = Bundle.main.url(forResource: "index", withExtension: "html")!
  private func localEntry(_ url: URL?) -> Bool {
    guard let url, url.isFileURL else { return false }
    return url.standardizedFileURL.path == entry.standardizedFileURL.path
  }

  func applicationDidFinishLaunching(_ note: Notification) {
    NSApp.appearance = NSAppearance(named: .darkAqua)
    buildMenu()
    let screen = NSScreen.main?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
    let config = WKWebViewConfiguration()
    config.userContentController.add(self, name: "lifeExport")
    config.preferences.javaScriptCanOpenWindowsAutomatically = false
    let box = screen.insetBy(dx: 4, dy: 4)
    window = NSWindow(
      contentRect: box, styleMask: [.titled, .resizable, .closable, .miniaturizable],
      backing: .buffered, defer: false)
    window.setFrame(box, display: false)
    window.title = "Life OS 2027"
    window.titlebarAppearsTransparent = true
    window.backgroundColor = NSColor(srgbRed: 0.067, green: 0.044, blue: 0.037, alpha: 1)
    window.minSize = NSSize(width: 900, height: 600)
    window.collectionBehavior = [.fullScreenPrimary]
    window.isReleasedWhenClosed = false
    web = WKWebView(
      frame: NSRect(origin: .zero, size: window.contentView!.bounds.size), configuration: config)
    web.navigationDelegate = self
    web.uiDelegate = self
    web.underPageBackgroundColor = window.backgroundColor
    web.allowsMagnification = false
    window.contentView = web
    web.loadFileURL(entry, allowingReadAccessTo: entry)
    window.makeKeyAndOrderFront(nil)
    NSApp.activate()
  }
  func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool
  {
    if window.isMiniaturized { window.deminiaturize(nil) }
    window.makeKeyAndOrderFront(nil)
    return true
  }
  func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }
  func buildMenu() {
    let bar = NSMenu()
    func menu(_ label: String) -> NSMenu {
      let wrapper = bar.addItem(withTitle: label, action: nil, keyEquivalent: "")
      let child = NSMenu(title: label)
      wrapper.submenu = child
      return child
    }
    let app = menu("Life OS")
    app.addItem(
      withTitle: "À propos de Life OS 2027",
      action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)), keyEquivalent: "")
    app.addItem(.separator())
    let preferences = app.addItem(
      withTitle: "Réglages…", action: #selector(settings), keyEquivalent: ",")
    preferences.target = self
    app.addItem(.separator())
    app.addItem(
      withTitle: "Masquer Life OS", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
    app.addItem(
      withTitle: "Quitter Life OS", action: #selector(NSApplication.terminate(_:)),
      keyEquivalent: "q")
    let file = menu("Fichier")
    file.addItem(
      withTitle: "Exporter la sauvegarde…", action: #selector(saveBackup), keyEquivalent: "s"
    ).target = self
    file.addItem(
      withTitle: "Fermer la fenêtre", action: #selector(NSWindow.performClose(_:)),
      keyEquivalent: "w")
    let edit = menu("Édition")
    for (t, a, k) in [
      ("Annuler", "undo:", "z"), ("Rétablir", "redo:", "Z"), ("Couper", "cut:", "x"),
      ("Copier", "copy:", "c"), ("Coller", "paste:", "v"), ("Tout sélectionner", "selectAll:", "a"),
    ] {
      edit.addItem(withTitle: t, action: Selector(a), keyEquivalent: k)
    }
    let view = menu("Présentation")
    view.addItem(
      withTitle: "Plein écran", action: #selector(NSWindow.toggleFullScreen(_:)), keyEquivalent: "f"
    ).keyEquivalentModifierMask = [.command, .control]
    view.addItem(withTitle: "Agrandir", action: #selector(zoomIn), keyEquivalent: "+").target = self
    view.addItem(withTitle: "Réduire", action: #selector(zoomOut), keyEquivalent: "-").target = self
    view.addItem(withTitle: "Taille réelle", action: #selector(zoomReset), keyEquivalent: "0")
      .target = self
    view.addItem(.separator())
    let scenes = [
      "Accueil", "Semaine", "Corps", "Lecture", "Objectifs", "Projets", "Budget", "Proches",
      "Journal",
    ]
    for (n, title) in scenes.enumerated() {
      let nav = view.addItem(
        withTitle: title, action: #selector(openPage(_:)), keyEquivalent: String(n + 1))
      nav.target = self
      nav.tag = n
    }
    let win = menu("Fenêtre")
    win.addItem(
      withTitle: "Minimiser", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m"
    )
    win.addItem(
      withTitle: "Agrandir la fenêtre", action: #selector(NSWindow.performZoom(_:)),
      keyEquivalent: "")
    NSApp.windowsMenu = win
    NSApp.mainMenu = bar
  }
  @objc func zoomIn() { web.pageZoom = min(1.45, web.pageZoom + 0.1) }
  @objc func zoomOut() { web.pageZoom = max(0.75, web.pageZoom - 0.1) }
  @objc func zoomReset() { web.pageZoom = 1 }
  @objc func settings() { navigate("settings") }
  @objc func openPage(_ item: NSMenuItem) {
    navigate(
      ["today", "week", "training", "reading", "goals", "projects", "money", "people", "journal"][
        item.tag])
  }
  func navigate(_ page: String) {
    window.makeKeyAndOrderFront(nil)
    web.evaluateJavaScript(
      "if(window.WP && !document.getElementById('app').hidden && !document.getElementById('sheet').open) WP.app.go('\(page)');void 0"
    )
  }
  @objc func saveBackup() {
    web.evaluateJavaScript(
      "if(window.WP)WP.app.download('Life-OS-'+WP.app.today()+'.json',WP.store.exportText(),'application/json');void 0"
    )
  }
  func webView(
    _ view: WKWebView, decidePolicyFor action: WKNavigationAction,
    decisionHandler: @escaping (WKNavigationActionPolicy) -> Void
  ) {
    guard let url = action.request.url else {
      decisionHandler(.cancel)
      return
    }
    if localEntry(url) && action.targetFrame?.isMainFrame == true {
      decisionHandler(.allow)
      return
    }
    if action.navigationType == .linkActivated
      && ["https", "http"].contains(url.scheme?.lowercased() ?? "")
    {
      NSWorkspace.shared.open(url)
    }
    decisionHandler(.cancel)
  }
  func webView(
    _ view: WKWebView, runOpenPanelWith parameters: WKOpenPanelParameters,
    initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping ([URL]?) -> Void
  ) {
    guard frame.isMainFrame, localEntry(frame.request.url) else {
      completionHandler(nil)
      return
    }
    let panel = NSOpenPanel()
    panel.allowsMultipleSelection = false
    panel.canChooseDirectories = false
    panel.allowedContentTypes = [.json, UTType(filenameExtension: "ics") ?? .data]
    panel.beginSheetModal(for: window) { result in
      completionHandler(result == .OK ? panel.urls : nil)
    }
  }
  func webViewWebContentProcessDidTerminate(_ view: WKWebView) { view.reload() }
  func userContentController(
    _ controller: WKUserContentController, didReceive message: WKScriptMessage
  ) {
    guard message.frameInfo.isMainFrame, localEntry(message.frameInfo.request.url),
      message.name == "lifeExport", let payload = message.body as? [String: String],
      let name = payload["name"], let text = payload["text"],
      name.lowercased().hasSuffix(".json") || name.lowercased().hasSuffix(".ics")
    else { return }
    let panel = NSSavePanel()
    panel.nameFieldStringValue = (name as NSString).lastPathComponent
    panel.allowedContentTypes = [
      name.lowercased().hasSuffix(".ics") ? (UTType(filenameExtension: "ics") ?? .text) : .json
    ]
    panel.canCreateDirectories = true
    panel.beginSheetModal(for: window) { [weak self] result in
      guard result == .OK, let url = panel.url else {
        self?.web.evaluateJavaScript("WP.app.hideToast()")
        return
      }
      do {
        try text.write(to: url, atomically: true, encoding: .utf8)
        self?.web.evaluateJavaScript(
          "WP.app.toast(L('File saved','Fichier enregistré','تسجّل الملف','Archivo guardado','File salvato'))"
        )
      } catch { NSAlert(error: error).runModal() }
    }
  }
}
let app = NSApplication.shared
let delegate = MainActor.assumeIsolated { App() }
app.delegate = delegate
app.setActivationPolicy(.regular)
app.run()
