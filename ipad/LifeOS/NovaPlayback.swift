import Foundation
import AVFoundation

// Une seule phrase publique par langue et par voix peut être mise en cache.
// Les demandes, réponses, textes personnels et enregistrements du micro en sont exclus.
@MainActor
final class NovaGreetings {
    static let lines = ["fr":"Oui, je t’écoute.", "ma":"نعم، كنسمع ليك.",
                         "en":"Yes, I’m listening.", "es":"Sí, te escucho.",
                         "it":"Sì, ti ascolto."]
    static let choices = ["marin","coral","shimmer"]
    static func language(_ lang:String) -> String { lines[lang] == nil ? "fr" : lang }
    private var warmup: Task<Data?, Never>?
    private var pending = ""
    private var lastAttempt: Date?
    private(set) var status = "idle"

    private func cache(_ token:String) -> URL {
        FileManager.default.urls(for:.cachesDirectory,in:.userDomainMask)[0]
            .appendingPathComponent("nova-welcome-v1-" + token + ".pcm")
    }
    func stop() {
        warmup?.cancel()
        warmup = nil
        pending = ""
        status = "idle"
    }
    func ready(_ lang:String, voice:String, key:String, retry:Bool = false) async -> Data? {
        guard let line = Self.lines[lang], Self.choices.contains(voice) else { return nil }
        let token = lang + "-" + voice
        if let prior = warmup, token == pending { return await prior.value }
        let file = cache(token)
        if let data = try? Data(contentsOf: file), (6000...480000).contains(data.count),
           data.count.isMultiple(of:2) { status = "cached"; return data }
        if !retry, pending == token, let lastAttempt, Date().timeIntervalSince(lastAttempt) < 60 { return nil }
        stop()
        pending = token
        lastAttempt = Date()
        status = "waiting"
        let task = Task<Data?, Never> { [weak self] in
            let collector = GreetingBuffer()
            do {
                try await NovaVocal.stream(text:line, language:lang, voice:voice, key:key) {
                    await collector.add($0)
                }
                try Task.checkCancellation()
                let result = await collector.bytes
                guard (6000...480000).contains(result.count), result.count.isMultiple(of:2) else {
                    throw NovaVocal.Failure.invalid
                }
                try? result.write(to:file, options:[.atomic,.completeFileProtection])
                self?.status = "ready"
                return result
            } catch {
                if !Task.isCancelled { self?.status = (error as? NovaVocal.Failure)?.rawValue ?? "network" }
                return nil
            }
        }
        warmup = task
        let playback = await task.value
        if pending == token { warmup = nil }
        return playback
    }

    private actor GreetingBuffer {
        private(set) var bytes = Data()
        func add(_ next: Data) { if bytes.count <= 480000 { bytes.append(next) } }
    }
}

// Lecture au fur et à mesure. La fin de lecture physique, et non la fin du
// téléchargement, autorise la réouverture du micro.
@MainActor
final class NovaPlayback {
    private let graph = AVAudioEngine()
    private let player = AVAudioPlayerNode()
    private let format = AVAudioFormat(standardFormatWithSampleRate:24000,channels:1)!
    private var queued = 0
    private var finished = false
    private var stopped = false
    private var samples = 0
    private var tail = Data()
    private var complete: (() -> Void)?
    private(set) var played = false
    init(complete: @escaping () -> Void) {
        self.complete = complete
        graph.attach(player)
        graph.connect(player,to:graph.mainMixerNode,format:format)
    }
    func begin() throws {
        graph.prepare()
        try graph.start()
    }
    func append(_ chunk:Data) {
        guard !finished, !stopped, !chunk.isEmpty else { return }
        var pcm = tail
        pcm.append(chunk)
        let count = pcm.count / 2
        tail = pcm.count.isMultiple(of:2) ? Data() : Data(pcm.suffix(1))
        guard count > 0, let buffer = AVAudioPCMBuffer(pcmFormat:format,frameCapacity:AVAudioFrameCount(count)),
              let destination = buffer.floatChannelData?[0] else {return}
        buffer.frameLength = AVAudioFrameCount(count)
        pcm.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
            for i in 0..<count {
                let value = Int16(littleEndian:raw.loadUnaligned(fromByteOffset:i*2,as:Int16.self))
                destination[i] = Float(value) / 32768
            }
        }
        queued += 1
        samples += count
        player.scheduleBuffer(buffer,completionCallbackType:.dataPlayedBack) { [weak self] _ in
            Task { @MainActor in
                guard let self, !self.stopped else {return}
                self.queued -= 1
                self.checkEnd()
            }
        }
        if samples >= 3840 { play() }
    }
    private func play() {
        guard !played, queued > 0, !stopped, graph.isRunning else { return }
        player.play()
        played = true
    }
    func finish() {
        finished = true
        play()
        checkEnd()
    }
    private func checkEnd() {
        guard finished, queued == 0, !stopped else { return }
        let done = complete
        complete = nil
        done?()
    }
    func stop() {
        stopped = true
        complete = nil
        player.stop()
        graph.stop()
    }
}
