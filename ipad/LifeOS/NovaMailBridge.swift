import UIKit
import CryptoKit

/// Called only from the host's trusted, local main frame. No OAuth token crosses this boundary.
@MainActor
final class NovaMailBridge: NSObject {
    private let gmail = NouraGmail()
    private var inbox = [String:NouraGmail.Message]()
    private var loadedAt: Date?
    private var loadedFor: String?
    private var generation = UUID()
    private var working = false
    private var approval: NovaMailApproval?
    private var listing: Task<[NouraGmail.Message], Error>?
    private var outgoing: Task<String, Error>?
    private var lastReceipt: (digest: Data, time: TimeInterval)?

    override init() {
        super.init()
        let center = NotificationCenter.default
        center.addObserver(self, selector: #selector(leavingForeground),
                           name: UIApplication.willResignActiveNotification, object: nil)
        for event in [UIApplication.didEnterBackgroundNotification, UIScene.didDisconnectNotification] {
            center.addObserver(self, selector: #selector(clear), name: event, object: nil)
        }
    }

    @objc private func leavingForeground() {
        // Google sign-in can temporarily deactivate the app. A pending send cannot survive this.
        if approval != nil || outgoing != nil { clear() }
    }

    /// Discard references without signing the account out or touching Keychain.
    @objc func clear() {
        generation = UUID()
        inbox.removeAll(keepingCapacity: false)
        loadedAt = nil
        loadedFor = nil
        listing?.cancel()
        outgoing?.cancel()
        approval?.finish(false)
    }

    private var status: [String:Any] {
        ["configured":gmail.isConfigured, "connected":gmail.isConnected, "email":gmail.email ?? ""]
    }

    private static func activeWindow(_ presenter: UIViewController) throws -> UIWindow {
        guard UIApplication.shared.applicationState == .active,
              let window = presenter.viewIfLoaded?.window,
              window.windowScene?.activationState == .foregroundActive,
              !window.isHidden, !presenter.isBeingDismissed
        else { throw Failure.foreground }
        return window
    }

    func handle(_ action: String, args: [String:Any], presenter: UIViewController) async throws -> Any {
        if action == "gmailStatus" { return status }
        try Task.checkCancellation()
        guard !working else { throw Failure.busy }
        working = true
        defer { working = false }
        switch action {
        case "gmailConnect":
            let window = try Self.activeWindow(presenter)
            guard presenter.presentedViewController == nil else { throw Failure.busy }
            clear()
            try await gmail.connect(window: window)
            return status
        case "gmailDisconnect":
            clear()
            try await gmail.disconnect(revoke: false)
            return status
        case "gmailList":
            _ = try Self.activeWindow(presenter)
            let limit = min(500, max(1, args["limit"] as? Int ?? 50))
            return try await list(limit, presenter: presenter)
        case "gmailSend":
            let sent = try await confirmAndSend(args, presenter: presenter)
            return ["sent":sent]
        default:
            throw Failure.action
        }
    }

    private func list(_ limit: Int, presenter: UIViewController) async throws -> [[String:Any]] {
        clear()
        let started = Date()
        let ticket = generation
        let task = Task { [gmail] in try await gmail.listToday(limit: limit) }
        listing = task
        defer { listing = nil }
        let messages = try await withTaskCancellationHandler(operation: {
            try await task.value
        }, onCancel: { task.cancel() })
        try Task.checkCancellation()
        _ = try Self.activeWindow(presenter)
        guard generation == ticket, Calendar.current.isDateInToday(started),
              let account = gmail.email else { throw Failure.expired }
        loadedAt = started
        loadedFor = account
        return messages.map { message in
            inbox[message.id] = message
            return ["id":message.id, "threadId":message.threadId, "from":message.from,
                    "replyTo":message.replyTo, "subject":message.subject,
                    "body":message.body, "date":message.date, "unread":message.unread]
        }
    }

    private func cachedMessage(id: String, account: String) throws -> NouraGmail.Message {
        guard loadedFor == account, let loadedAt, Calendar.current.isDateInToday(loadedAt),
              let original = inbox[id] else { throw Failure.expired }
        return original
    }

    private func confirmAndSend(_ args: [String:Any], presenter: UIViewController) async throws -> Bool {
        let window = try Self.activeWindow(presenter)
        guard presenter.presentedViewController == nil, !presenter.isBeingPresented else { throw Failure.busy }
        guard let account = gmail.email else { throw Failure.signIn }
        guard let to = args["to"] as? String, let subject = args["subject"] as? String,
              let body = args["body"] as? String,
              !body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              body.utf8.count <= 5_000_000,
              subject.utf8.count <= 16_384, subject.rangeOfCharacter(from: .controlCharacters.union(.newlines)) == nil
        else { throw Failure.content }
        guard to.utf8.count <= 254,
              to.range(of: #"^[^@\s,;<>]+@[^@\s,;<>]+\.[^@\s,;<>]+$"#, options: .regularExpression) != nil,
              to.utf8.allSatisfy({ (33...126).contains($0) })
        else { throw Failure.address }
        let original: NouraGmail.Message?
        if let value = args["replyId"], !(value is NSNull) {
            guard let id = value as? String else { throw Failure.expired }
            original = id.isEmpty ? nil : try cachedMessage(id: id, account: account)
        } else {
            original = nil
        }
        // Never turn a failed reply lookup into a new mail. A reply is addressed to the
        // canonical Reply-To (or From) previously read from Gmail, not a display name.
        if let original {
            guard !original.replyTo.isEmpty, original.replyTo == to,
                  original.subject.utf8.elementsEqual(subject.utf8) else { throw Failure.expired }
        }
        let signature = Data(SHA256.hash(data: try JSONEncoder().encode([account,to,subject,body])))
        if let lastReceipt, lastReceipt.digest == signature,
           ProcessInfo.processInfo.systemUptime - lastReceipt.time < 30 {
            throw Failure.duplicate
        }
        let ticket = generation
        let sheet = NovaMailApproval(account: account, recipient: to, subject: subject,
                                     body: body, isReply: original != nil)
        approval = sheet
        let allowed = await sheet.ask(presenter)
        approval = nil
        guard allowed, !Task.isCancelled, generation == ticket, gmail.email == account,
              (try? Self.activeWindow(presenter)) === window else { return false }
        if let original {
            guard try cachedMessage(id: original.id, account: account) == original else { throw Failure.expired }
        }
        // The confirmation and the actual write use exactly the same immutable Swift values.
        let task = Task { [gmail] in
            try Task.checkCancellation()
            if let original { return try await gmail.reply(to: original, body: body) }
            return try await gmail.send(to: to, subject: subject, body: body)
        }
        outgoing = task
        defer { outgoing = nil }
        _ = try await withTaskCancellationHandler(operation: {
            try await task.value
        }, onCancel: { task.cancel() })
        lastReceipt = (signature, ProcessInfo.processInfo.systemUptime)
        if let original { inbox.removeValue(forKey: original.id) }
        return true
    }

    private enum Failure: LocalizedError {
        case action, busy, foreground, expired, signIn, address, content, duplicate
        var errorDescription: String? {
            switch self {
            case .action: return "Action Gmail inconnue."
            case .busy: return "Termine d’abord l’opération en cours."
            case .foreground: return "Rouvre Life OS pour utiliser Gmail."
            case .expired: return "Cette réponse n’est plus valide. Recharge les messages et vérifie le destinataire et l’objet."
            case .signIn: return "Connecte ton compte Gmail."
            case .address: return "Saisis une seule adresse e-mail valide."
            case .content: return "Vérifie l’objet et le texte du message avant l’envoi."
            case .duplicate: return "Tu viens d’envoyer ce message. Vérifie tes messages envoyés dans Gmail."
            }
        }
    }
}

/// A native confirmation sheet keeps the full text scrollable and the two actions visible.
/// It has no WebKit bridge, keyboard shortcut, default send action, HTML or link detectors.
@MainActor
private final class NovaMailApproval: UIViewController {
    private let preview: NSAttributedString
    private let heading: String
    private let send = UIButton(type: .system)
    private var waiting: CheckedContinuation<Bool,Never>?

    init(account: String, recipient: String, subject: String, body: String, isReply: Bool) {
        heading = isReply ? "Envoyer cette réponse Gmail ?" : "Envoyer ce message Gmail ?"
        let text = NSMutableAttributedString()
        let caption = UIFont.preferredFont(forTextStyle: .headline)
        let normal = UIFont.preferredFont(forTextStyle: .body)
        func append(_ label: String, _ value: String) {
            if text.length > 0 { text.append(NSAttributedString(string: "\n\n")) }
            text.append(NSAttributedString(string: label + "\n", attributes: [
                .font:caption, .foregroundColor:UIColor.systemOrange
            ]))
            text.append(NSAttributedString(string: value, attributes: [
                .font:normal, .foregroundColor:UIColor.label
            ]))
        }
        append("De", account)
        append("Destinataire", recipient)
        append("Objet", subject.isEmpty ? "(sans objet)" : subject)
        append("Message", body)
        preview = text
        super.init(nibName: nil, bundle: nil)
        modalPresentationStyle = .formSheet
        isModalInPresentation = true
        preferredContentSize = CGSize(width: 600, height: 660)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .secondarySystemBackground
        let title = UILabel()
        title.text = heading
        title.font = .preferredFont(forTextStyle: .title2)
        title.numberOfLines = 0
        title.adjustsFontForContentSizeCategory = true
        title.accessibilityTraits.insert(.header)
        let content = UITextView()
        content.backgroundColor = .systemBackground
        content.isEditable = false
        content.isSelectable = false
        content.dataDetectorTypes = []
        content.isScrollEnabled = true
        content.textContainerInset = UIEdgeInsets(top: 16, left: 12, bottom: 16, right: 12)
        content.layer.cornerRadius = 14
        content.attributedText = preview
        content.setContentCompressionResistancePriority(.defaultLow, for: .vertical)
        let cancel = UIButton(type: .system)
        cancel.configuration = .gray()
        cancel.setTitle("Annuler", for: .normal)
        cancel.addTarget(self, action: #selector(cancelTapped), for: .touchUpInside)
        send.configuration = .filled()
        send.tintColor = .systemOrange
        send.setTitle("Envoyer", for: .normal)
        send.accessibilityHint = "Envoie maintenant le message affiché avec Gmail."
        send.addTarget(self, action: #selector(sendTapped), for: .touchUpInside)
        send.isEnabled = false
        let buttons = UIStackView(arrangedSubviews: [cancel, send])
        buttons.axis = .horizontal
        buttons.spacing = 14
        buttons.distribution = .fillEqually
        let stack = UIStackView(arrangedSubviews: [title, content, buttons])
        stack.axis = .vertical
        stack.spacing = 18
        stack.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(stack)
        let safe = view.safeAreaLayoutGuide
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: safe.leadingAnchor, constant: 22),
            stack.trailingAnchor.constraint(equalTo: safe.trailingAnchor, constant: -22),
            stack.topAnchor.constraint(equalTo: safe.topAnchor, constant: 24),
            stack.bottomAnchor.constraint(equalTo: safe.bottomAnchor, constant: -20),
            buttons.heightAnchor.constraint(greaterThanOrEqualToConstant: 50)
        ])
    }

    func ask(_ presenter: UIViewController) async -> Bool {
        await withTaskCancellationHandler(operation: {
            guard !Task.isCancelled else { return false }
            return await withCheckedContinuation { continuation in
                waiting = continuation
                presenter.present(self, animated: true)
                if presentingViewController == nil { finish(false) }
            }
        }, onCancel: { [weak self] in
            Task { @MainActor in self?.finish(false) }
        })
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        send.isEnabled = waiting != nil
        if waiting == nil { dismiss(animated: false) }
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        finish(false)
    }

    override func accessibilityPerformEscape() -> Bool {
        finish(false)
        return true
    }

    @objc private func cancelTapped() { finish(false) }

    @objc private func sendTapped() {
        guard send.isEnabled, !isBeingDismissed, presentedViewController == nil,
              view.window?.windowScene?.activationState == .foregroundActive,
              UIApplication.shared.applicationState == .active else { finish(false); return }
        finish(true)
    }

    func finish(_ allowed: Bool) {
        guard let waiting else { return }
        self.waiting = nil
        send.isEnabled = false
        if presentingViewController != nil && !isBeingDismissed && !isBeingPresented {
            dismiss(animated: UIApplication.shared.applicationState == .active)
        }
        waiting.resume(returning: allowed)
    }
}
