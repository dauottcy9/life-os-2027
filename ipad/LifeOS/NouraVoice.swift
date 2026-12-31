import UIKit
import WebKit
import AVFoundation
import Speech
import AppIntents

// L’invocation du raccourci par le propriétaire ouvre la dictée dans Life OS.
struct NouraTalkIntent: AppIntent {
    static let title: LocalizedStringResource = "Parler à Nova"
    static let description = IntentDescription("Ouvrir la conversation avec Nova dans Life OS.")
    static var authenticationPolicy: IntentAuthenticationPolicy { .requiresAuthentication }
    static var openAppWhenRun: Bool { true }
    #if compiler(>=6.2)
    @available(iOS 26.0, *)
    static var supportedModes: IntentModes { .foreground(.immediate) }
    #endif

    @MainActor
    func perform() async throws -> some IntentResult {
        NouraVoice.requestConversation()
        return .result()
    }
}

struct NouraShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: NouraTalkIntent(),
            phrases: [
                "Parler à Nova avec \(.applicationName)",
                "Parle à Nova dans \(.applicationName)",
                "Ouvre Nova dans \(.applicationName)"
            ],
            shortTitle: "Parler à Nova", systemImageName: "waveform"
        )
    }
}

// Les premières hypothèses de Dictée peuvent espacer ou ponctuer le nom.
// On ne transmet jamais les mots qui précèdent l'appel, même en cas de révision.
enum NovaWakePhrase {
    static func match(in sentence: String, word: String) -> Range<String.Index>? {
        let phrase: String
        if word.caseInsensitiveCompare("Nova") == .orderedSame {
            phrase = #"(?:nova|(?:salut|dis|hey|bonjour)[\s,.:!…-]+no[\s-]+va)"#
        } else {
            phrase = word.split(whereSeparator: \.isWhitespace)
                .map { NSRegularExpression.escapedPattern(for: String($0)) }
                .joined(separator: #"[\s,.:!…-]+"#)
        }
        guard !phrase.isEmpty else { return nil }
        let pattern = #"(?i)(?<![\p{L}\p{N}])"# + phrase + #"(?![\p{L}\p{N}])"#
        guard let range = sentence.range(of: pattern, options: .regularExpression) else { return nil }
        return range
    }
    static func suffix(in sentence: String, word: String) -> String? {
        guard let range = match(in: sentence, word: word) else {return nil}
        return sentence[range.upperBound...].trimmingCharacters(in: .whitespacesAndNewlines.union(.punctuationCharacters))
    }
}

@MainActor
final class NouraVoice: NSObject {
    private enum Phase { case idle, permission, listening, finishing, converting, speaking, retry, paused }

    // Le raccourci est dans la cible de l’app. Au démarrage, il peut s’exécuter
    // avant la création de la vue, pendant le chargement HTML ou après « ready ».
    private static let shortcut = Notification.Name("LifeOS.Noura.open")
    private static var pendingOpen: UUID?
    private var delivering: UUID?
    private weak var web: WKWebView?
    private var ready = false

    static func requestConversation() {
        pendingOpen = UUID()
        NotificationCenter.default.post(name: shortcut, object: nil)
    }

    private let audio = AVAudioSession.sharedInstance()
    private var dictation: NovaDictation?
    private var cloudInput = false
    private var boundary: Double?
    private var poll: Task<Void,Never>?
    private var questionJob: Task<Void,Never>?
    private let greetings = NovaGreetings()
    private var voiceJob: Task<Void,Never>?
    private var output: NovaPlayback?
    private var engine: AVAudioEngine?
    private var recognizer: SFSpeechRecognizer?
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var recognition: SFSpeechRecognitionTask?
    private var ownsAudio = false
    private var phase: Phase = .idle
    private var session = UUID()
    private var awaitingPermission = false
    private var interrupted = false
    private var timer: Task<Void, Never>?
    private var limit: Task<Void, Never>?
    private var language = "fr-FR"
    private var locales = ["fr-FR"]
    private var text = ""
    private var localOnly = false

    // La présence du mot d’appel impose une reconnaissance strictement locale.
    private var wakeWord: String?
    private var heardWord = false
    private var retries = 0
    private var announcedWake = false

    override init() {
        super.init()
        let center = NotificationCenter.default
        for name in [Self.shortcut, UIApplication.didBecomeActiveNotification, UIScene.didActivateNotification] {
            center.addObserver(self, selector: #selector(resume), name: name, object: nil)
        }
        center.addObserver(self, selector: #selector(inactive), name: UIApplication.willResignActiveNotification, object: nil)
        center.addObserver(self, selector: #selector(background), name: UIApplication.didEnterBackgroundNotification, object: nil)
        center.addObserver(self, selector: #selector(audioInterruption(_:)), name: AVAudioSession.interruptionNotification, object: audio)
        center.addObserver(self, selector: #selector(audioReset), name: AVAudioSession.mediaServicesWereResetNotification, object: audio)
        center.addObserver(self, selector: #selector(routeChanged(_:)), name: AVAudioSession.routeChangeNotification, object: audio)
    }

    func attach(_ webView: WKWebView) {
        detach()
        web = webView
    }

    // La vue reste attachée lors d’un redémarrage du processus WebKit.
    func detach() {
        greetings.stop()
        ready = false
        delivering = nil
        reset()
    }

    // Le contrôleur vérifie déjà la provenance du message (index.html, cadre principal).
    func receive(_ body: Any) {
        guard let data = body as? [String: Any], let action = data["action"] as? String else { return }
        switch action {
        case "prepareGreeting":
            guard ready, let lang = data["lang"] as? String,
                  let tone = data["aiVoice"] as? String, NovaGreetings.choices.contains(tone),
                  let key = NovaVault.get() else { return }
            Task { [weak self] in
                guard let self else {return}
                _ = await self.greetings.ready(lang, voice:tone, key:key)
                self.send("greetingStatus", code:self.greetings.status)
            }
        case "cancelGreeting":
            greetings.stop()
        case "ready":
            ready = true
            resume()
        case "stop":
            reset()
            send("stopped")
        case "finish":
            if wakeWord != nil || phase == .permission {
                reset()
                send("stopped")
            } else if phase == .listening {
                endInput()
            }
        case "listen", "speak", "wake":
            guard ready else { return }
            reset()
            let lang = data["lang"] as? String ?? "fr"
            locales = Self.candidates(lang, fallback: data["fallback"] as? String)
            language = locales[0]
            cloudInput = data["transcribe"] as? Bool == true && NovaVault.get() != nil
            localOnly = true
            if action == "wake" {
                let key = (data["word"] as? String ?? "Nova").trimmingCharacters(in: .whitespacesAndNewlines)
                wakeWord = key.isEmpty ? "Nova" : String(key.prefix(32))
            }
            if wakeWord != nil && (!foreground || interrupted) {
                phase = .paused
                send("wakePaused")
                return
            }
            guard foreground, !interrupted else { fail("interrupted"); return }
            if action == "speak" {
                let raw = data["text"] as? String ?? ""
                let style = data["aiVoice"] as? String ?? ""
                let source = data["origin"] as? String ?? ""
                guard NovaGreetings.choices.contains(style), let key = NovaVault.get(),
                      !raw.isEmpty, raw.count <= 3500 else { voiceError("auth"); return }
                online(raw, lang:lang, style:style, greeting:source == "greeting" && NovaGreetings.lines[lang] == raw, key:key)
            } else {
                phase = .permission
                if wakeWord == nil { send("requesting") }
                authorize()
            }
        default: break
        }
    }

    private var foreground: Bool {
        UIApplication.shared.applicationState == .active &&
            web?.window?.windowScene?.activationState == .foregroundActive
    }

    @objc private func resume() {
        guard ready, foreground else { return }
        if let id = Self.pendingOpen {
            guard delivering == nil, let web else { return }
            reset()
            delivering = id
            dispatch(web, kind: "open") { [weak self] result in
                guard let self, self.delivering == id else { return }
                self.delivering = nil
                guard case .success(let value) = result, value as? Bool == true else { return }
                if Self.pendingOpen == id { Self.pendingOpen = nil }
                else { self.resume() }
            }
            return
        }
        guard !interrupted else { return }
        if phase == .paused, wakeWord != nil {
            phase = .permission
            authorize()
        } else if phase == .permission {
            authorize()
        }
    }

    @objc private func inactive() {
        // Les demandes de permission iOS peuvent rendre la scène brièvement inactive.
        if phase != .permission { pause() }
    }

    @objc private func background() { pause() }

    private func pause() {
        guard phase != .idle, phase != .paused else { return }
        if wakeWord != nil {
            reset(keepWake: true)
            phase = .paused
            announcedWake = false
            send("wakePaused")
        } else {
            fail("interrupted")
        }
    }

    @objc nonisolated private func audioInterruption(_ note: Notification) {
        guard let type = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt else { return }
        Task { @MainActor [weak self] in
            guard let self else { return }
            self.interrupted = type == AVAudioSession.InterruptionType.began.rawValue
            if self.interrupted { self.pause() } else { self.resume() }
        }
    }

    @objc nonisolated private func audioReset() {
        Task { @MainActor [weak self] in
            guard let self else { return }
            self.interrupted = false
            if self.phase != .idle { self.fail("audio") }
        }
    }

    @objc nonisolated private func routeChanged(_ note: Notification) {
        guard let reason = note.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt,
              reason == AVAudioSession.RouteChangeReason.oldDeviceUnavailable.rawValue else { return }
        Task { @MainActor [weak self] in
            guard let self, self.ownsAudio else { return }
            self.fail("interrupted")
        }
    }

    // Aucune demande de permission depuis l’ouverture de l’app ou du raccourci.
    private func authorize() {
        guard phase == .permission, !awaitingPermission, foreground, !interrupted else { return }
        let id = session
        if wakeWord != nil || !cloudInput {
        switch SFSpeechRecognizer.authorizationStatus() {
        case .notDetermined:
            awaitingPermission = true
            Self.askSpeech { [weak self] allowed in
                Task { @MainActor in
                    self?.permissionResult(id, allowed: allowed, denial: "speechDenied")
                }
            }
            return
        case .authorized: break
        default: fail("speechDenied"); return
        }
        }
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .notDetermined:
            awaitingPermission = true
            Self.askMicrophone { [weak self] allowed in
                Task { @MainActor in
                    self?.permissionResult(id, allowed: allowed, denial: "microphoneDenied")
                }
            }
        case .authorized: startRecognition()
        default: fail("microphoneDenied")
        }
    }

    nonisolated private static func askSpeech(_ result: @escaping @Sendable (Bool) -> Void) {
        SFSpeechRecognizer.requestAuthorization { result($0 == .authorized) }
    }

    nonisolated private static func askMicrophone(_ result: @escaping @Sendable (Bool) -> Void) {
        AVCaptureDevice.requestAccess(for: .audio, completionHandler: result)
    }

    private func permissionResult(_ id: UUID, allowed: Bool, denial: String) {
        guard id == session, phase == .permission else { return }
        awaitingPermission = false
        if allowed { authorize() } else { fail(denial) }
    }

    private static func tag(_ identifier: String) -> String {
        identifier.replacingOccurrences(of: "_", with: "-").lowercased()
    }

    private static func candidates(_ lang: String, fallback: String?) -> [String] {
        let map = ["ma": "ar-MA", "ar": "ar-MA", "fr": "fr-FR", "es": "es-ES",
                   "it": "it-IT", "en": "en-US"]
        let code = tag(lang)
        let primary = map[code] ?? lang.replacingOccurrences(of: "_", with: "-")
        var result = [primary.isEmpty ? "fr-FR" : primary]
        if let fallback, !fallback.isEmpty { result.append(map[tag(fallback)] ?? fallback) }
        if tag(primary).hasPrefix("ar-") { result += ["ar-SA", "ar-AE", "ar-EG"] }
        return result
    }

    private func availableRecognizer() -> SFSpeechRecognizer? {
        let supported = SFSpeechRecognizer.supportedLocales()
        for candidate in locales {
            guard let locale = supported.first(where: { Self.tag($0.identifier) == Self.tag(candidate) }),
                  let item = SFSpeechRecognizer(locale: locale), item.isAvailable,
                  !localOnly || item.supportsOnDeviceRecognition else { continue }
            language = locale.identifier.replacingOccurrences(of: "_", with: "-")
            return item
        }
        return nil
    }

    private func startRecognition() {
        guard foreground, !interrupted else { pause(); return }
        if cloudInput, wakeWord == nil {
            startQuestion()
            return
        }
        guard let recognizer = availableRecognizer() else { fail("unavailable"); return }
        let input = SFSpeechAudioBufferRecognitionRequest()
        input.requiresOnDeviceRecognition = localOnly || recognizer.supportsOnDeviceRecognition
        if wakeWord != nil && !input.requiresOnDeviceRecognition { fail("unavailable"); return }
        input.shouldReportPartialResults = true
        input.taskHint = .dictation
        input.contextualStrings = wakeWord.map { [$0, "Salut \($0)", "Dis \($0)", "Hey \($0)", "Bonjour \($0)", "Life OS"] } ?? ["Nova", "Life OS"]
        let engine = AVAudioEngine()
        do {
            try audio.setCategory(.playAndRecord, mode: .measurement, options: [.mixWithOthers, .defaultToSpeaker])
            try audio.setActive(true)
            ownsAudio = true
            guard audio.isInputAvailable, audio.sampleRate > 0 else { fail("audio"); return }
            let node = engine.inputNode
            let format = node.outputFormat(forBus: 0)
            guard format.sampleRate > 0, format.channelCount > 0 else { fail("audio"); return }
            self.engine = engine
            self.recognizer = recognizer
            self.request = input
            let capture = cloudInput ? NovaDictation() : nil
            dictation = capture
            Self.connect(node, format: format, request: input, capture: capture)
            let id = session
            recognition = Self.transcribe(recognizer, input: input, word: wakeWord) { [weak self] words, final, error, stamp in
                Task { @MainActor in
                    guard let self, self.session == id else { return }
                    if let stamp, final { self.boundary = stamp }
                    self.transcription(words, final: final, error: error)
                }
            }
            engine.prepare()
            try engine.start()
            phase = .listening
            if wakeWord != nil {
                if !announcedWake { send("wakeReady"); announcedWake = true }
                // Une requête courte évite d’atteindre la limite de durée de Speech.
                limit = after(43_000) { voice in
                    if voice.heardWord { voice.endInput() }
                    else { voice.restartWake(failed: false) }
                }
            } else {
                send("listening")
                timer = after(10_000) { $0.endInput() }
                limit = after(48_000) { $0.endInput() }
            }
        } catch { fail("audio") }
    }

    // Après l’appel ou un appui sur le micro, la question est indépendante de la langue de l’interface.
    private func startQuestion() {
        let engine = AVAudioEngine()
        do {
            try audio.setCategory(.playAndRecord, mode:.measurement, options:[.mixWithOthers,.defaultToSpeaker])
            try audio.setActive(true)
            ownsAudio = true
            guard audio.isInputAvailable, audio.sampleRate > 0 else {fail("audio");return}
            let node = engine.inputNode
            let format = node.outputFormat(forBus:0)
            guard format.sampleRate > 0, format.channelCount > 0 else {fail("audio");return}
            let capture = NovaDictation()
            dictation = capture
            self.engine = engine
            Self.connect(node,format:format,request:nil,capture:capture)
            engine.prepare()
            try engine.start()
            phase = .listening
            send("listening")
            let id = session
            poll = Task { @MainActor [weak self] in
                while !Task.isCancelled {
                    do {try await Task.sleep(nanoseconds:100_000_000)} catch {return}
                    guard let self, self.session == id, self.phase == .listening else {return}
                    if capture.shouldFinish { self.endInput();return }
                }
            }
            limit = after(39_000) { $0.endInput() }
        } catch {fail("audio")}
    }

    nonisolated private static func connect(_ node:AVAudioInputNode,format:AVAudioFormat,
            request:SFSpeechAudioBufferRecognitionRequest?, capture:NovaDictation?) {
        node.installTap(onBus:0,bufferSize:1024,format:format) { buffer,_ in
            capture?.append(buffer)
            request?.append(buffer)
        }
    }

    nonisolated private static func transcribe(
        _ recognizer:SFSpeechRecognizer, input:SFSpeechAudioBufferRecognitionRequest, word:String?,
        callback:@escaping @Sendable (String?,Bool,Int?,Double?) -> Void
    ) -> SFSpeechRecognitionTask {
        recognizer.recognitionTask(with:input) { result,error in
            let transcript = result?.bestTranscription
            var end: Double?
            if let word, let transcript, result?.isFinal == true {
                let sentence = transcript.formattedString
                if let range = NovaWakePhrase.match(in: sentence,word:word) {
                    let last = NSMaxRange(NSRange(range,in:sentence))-1
                    if let part = transcript.segments.first(where:{NSLocationInRange(last,$0.substringRange)}),
                       part.duration > 0, part.timestamp >= 0 {
                        end = part.timestamp + part.duration
                    }
                }
            }
            callback(transcript?.formattedString,result?.isFinal ?? false,(error as NSError?)?.code,end)
        }
    }

    private func transcription(_ words: String?, final: Bool, error: Int?) {
        guard phase == .listening || phase == .finishing else { return }
        if let words, !words.isEmpty {
            let sentence = words.trimmingCharacters(in: .whitespacesAndNewlines)
            if let word = wakeWord {
                retries = 0
                // Seule la demande qui suit le mot d’appel peut sortir du moteur local.
                if let suffix = NovaWakePhrase.suffix(in: sentence, word: word) {
                    if !heardWord || text != suffix {
                        if !heardWord {
                            send("wakeHearing")
                            limit?.cancel()
                            limit = after(36_000) { $0.endInput() }
                        }
                        heardWord = true
                        text = suffix
                        scheduleSilence()
                    }
                } else if heardWord {
                    // L’hypothèse a été corrigée et ne contient plus le mot d’appel.
                    heardWord = false
                    boundary = nil
                    text = ""
                    if phase == .listening {
                        timer?.cancel()
                        limit?.cancel()
                        limit = after(15_000) { $0.restartWake(failed: false) }
                        send("wakeReady")
                    } else {
                        restartWake(failed: false)
                        return
                    }
                }
            } else if !sentence.isEmpty, text != sentence {
                text = sentence
                send("partial", text: text)
                scheduleSilence()
            }
        }
        if final || error != nil {
            if wakeWord != nil && !heardWord {
                restartWake(failed: error != nil && error != 1110)
            } else if text.isEmpty && wakeWord == nil && error != nil && error != 1110 {
                fail("unavailable")
            } else {
                completeInput()
            }
        }
    }

    private func scheduleSilence() {
        guard phase == .listening else { return }
        timer?.cancel()
        timer = after(wakeWord == nil ? 1_550 : (text.isEmpty ? 880 : 1_350)) { $0.endInput() }
    }

    private func endInput() {
        guard phase == .listening else { return }
        phase = .finishing
        timer?.cancel()
        limit?.cancel()
        stopInput()
        poll?.cancel()
        if cloudInput, wakeWord == nil { completeInput();return }
        // Speech peut corriger sa dernière hypothèse juste après endAudio().
        timer = after(wakeWord == nil ? 1_200 : (text.isEmpty ? 550 : 1_050)) { $0.completeInput() }
    }

    private func completeInput() {
        guard phase == .listening || phase == .finishing else {return}
        let detected = heardWord && wakeWord != nil
        let result = text
        let slice = boundary
        stopInput()
        // Jamais de transfert de la veille entière. Pour une demande enchaînée,
        // seules les trames après le dernier segment du nom finalisé sont admissibles.
        if cloudInput, let capture = dictation, let key = NovaVault.get(),
           wakeWord == nil || (detected && !result.isEmpty && (slice ?? 0) > 0) {
            timer?.cancel()
            poll?.cancel()
            limit?.cancel()
            phase = .converting
            recognition?.cancel()
            recognition = nil
            request = nil
            dictation = nil
            recognizer = nil
            wakeWord = nil
            let id = session
            send("transcribing",code:detected ? "wake":"question")
            limit = after(25_000) { $0.fail("dictation") }
            questionJob = Task { [weak self] in
                do {
                    let words: String
                    if detected {
                        guard let slice, slice.isFinite, slice > 0, slice < capture.elapsed else { throw NovaDictation.Failure.noSpeech }
                        words = try await capture.transcribe(key:key,after:slice)
                    } else {
                        words = try await capture.transcribe(key:key)
                    }
                    guard let self,self.session == id,self.foreground,!Task.isCancelled else {return}
                    self.reset()
                    self.send(detected ? "wakeDetected":"final",text:words)
                } catch {
                    guard let self,self.session == id,!Task.isCancelled else {return}
                    if detected {
                        // Une découpe incertaine relance une question neuve sans exécuter une supposition.
                        self.reset()
                        self.send("wakeDetected")
                    } else {
                        let failure = error as? NovaDictation.Failure
                        self.fail(failure == .noSpeech ? "noSpeech" : "dictation")
                    }
                }
            }
            return
        }
        if !detected && result.isEmpty {fail("noSpeech");return}
        reset()
        send(detected ? "wakeDetected" : "final", text: result)
    }

    private func restartWake(failed: Bool) {
        guard wakeWord != nil else { return }
        retries = failed ? retries + 1 : 0
        if retries > 2 { fail("unavailable"); return }
        reset(keepWake: true)
        phase = .retry
        timer = after(failed ? 1_000 : 350) { voice in
            guard voice.foreground && !voice.interrupted else { voice.pause(); return }
            voice.phase = .permission
            voice.authorize()
        }
    }

    private func after(_ milliseconds: UInt64, _ work: @escaping @MainActor (NouraVoice) -> Void) -> Task<Void, Never> {
        let id = session
        return Task { @MainActor [weak self] in
            do { try await Task.sleep(nanoseconds: milliseconds * 1_000_000) } catch { return }
            guard let self, self.session == id, !Task.isCancelled else { return }
            work(self)
        }
    }

    private func online(_ line:String, lang:String, style:String, greeting:Bool, key:String) {
        let id = session
        phase = .speaking
        send("synthesizing",code:style)
        limit = after(9_000) { voice in
            voice.voiceError("timeout")
        }
        voiceJob = Task { [weak self] in
            guard let self else {return}
            do {
                if greeting {
                    guard let pcm = await self.greetings.ready(lang,voice:style,key:key) else {
                        if self.session == id { self.voiceError(self.greetings.status) }
                        return
                    }
                    self.playChunk(pcm,id:id,voice:style)
                } else {
                    try await NovaVocal.stream(text:line,language:lang,voice:style,key:key) { [weak self] chunk in
                        await self?.playChunk(chunk,id:id,voice:style)
                    }
                }
                guard self.session == id, !Task.isCancelled else {return}
                guard let stream = self.output else { throw NovaVocal.Failure.invalid }
                stream.finish()
            } catch {
                guard self.session == id, !Task.isCancelled else {return}
                if let stream = self.output,stream.played {
                    self.send("voiceInterrupted")
                    stream.finish()
                } else {
                    self.voiceError((error as? NovaVocal.Failure)?.rawValue ?? "network")
                }
            }
        }
    }

    private func playChunk(_ pcm:Data, id:UUID, voice:String) {
        guard id == session, phase == .speaking, foreground, !interrupted, !pcm.isEmpty else {return}
        if output == nil {
            do {
                try audio.setCategory(.playback,mode:.spokenAudio,options:[.duckOthers])
                try audio.setActive(true)
                ownsAudio = true
                let stream = NovaPlayback { [weak self] in
                    guard let self, self.session == id else {return}
                    self.reset()
                    self.send("ended")
                }
                try stream.begin()
                output = stream
                limit?.cancel()
                limit = after(195_000) { $0.fail("voiceUnavailable") }
                send("onlineSpeaking",code:voice)
            } catch { fail("audio");return }
        }
        output?.append(pcm)
    }

    private func voiceError(_ reason:String) {
        reset()
        send("voiceUnavailable",code:reason)
    }

    private func stopInput() {
        guard let engine else { return }
        engine.stop()
        engine.inputNode.removeTap(onBus: 0)
        self.engine = nil
        request?.endAudio()
        releaseAudio()
    }

    private func releaseAudio() {
        if ownsAudio {
            try? audio.setActive(false, options: .notifyOthersOnDeactivation)
            ownsAudio = false
        }
    }

    private func reset(keepWake: Bool = false) {
        session = UUID()
        voiceJob?.cancel()
        voiceJob = nil
        output?.stop()
        output = nil
        phase = .idle
        awaitingPermission = false
        timer?.cancel()
        timer = nil
        limit?.cancel()
        limit = nil
        stopInput()
        recognition?.cancel()
        recognition = nil
        request = nil
        recognizer = nil
        poll?.cancel()
        poll = nil
        questionJob?.cancel()
        questionJob = nil
        dictation = nil
        boundary = nil
        releaseAudio()
        text = ""
        heardWord = false
        if !keepWake {
            wakeWord = nil
            announcedWake = false
            retries = 0
            localOnly = true
            cloudInput = false
        }
    }

    private func fail(_ code: String) {
        let standby = wakeWord != nil
        let message: String
        switch code {
        case "speechDenied": message = "Autorise la reconnaissance vocale pour Life OS dans Réglages."
        case "microphoneDenied": message = "Autorise le microphone pour Life OS dans Réglages."
        case "audio": message = "Le micro ou la sortie audio est indisponible."
        case "interrupted": message = "L’audio a été interrompu."
        case "noSpeech": message = "Je n’ai rien entendu. Tu peux répéter ?"
        case "voiceUnavailable": message = "La voix OpenAI est indisponible."
        case "dictation": message = "Je n’ai pas pu transcrire ta demande. Vérifie la connexion et réessaie."
        default:
            message = standby ? "La détection locale de Nova est indisponible sur cet iPad pour cette langue. Utilise le bouton micro ou le raccourci."
                              : "La reconnaissance vocale est indisponible pour cette langue."
        }
        reset()
        send(standby ? "wakeUnavailable" : "error", text: message, code: code)
    }

    private func send(_ kind: String, text: String = "", code: String = "") {
        guard ready, let web else { return }
        dispatch(web, kind: kind, text: text, code: code)
    }

    private func dispatch(_ web: WKWebView, kind: String, text: String = "", code: String = "",
                          completion: (@MainActor @Sendable (Result<Any, Error>) -> Void)? = nil) {
        let detail = ["type": kind, "lang": language, "text": text, "code": code]
        // Les paroles sont des données. Elles ne sont jamais interpolées dans du JavaScript.
        web.callAsyncJavaScript(
            "return window.dispatchEvent(new CustomEvent('lifeVoice', {detail: detail}));",
            arguments: ["detail": detail], in: nil, in: .page, completionHandler: completion
        )
    }
}
