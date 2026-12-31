import Foundation
import AVFoundation

/// Une instance par requête Speech, alimentée dès le tout premier tampon.
/// Arrêter le tap avant de demander une transcription. Aucun fichier audio.
final class NovaDictation: @unchecked Sendable {
    enum Failure: String, Error {
        case noSpeech, auth, quota, network, timeout, invalid
    }

    // Horloge absolue des échantillons, même quand la veille dure plus longtemps
    // que la fenêtre. La marge de 2 s absorbe le délai d’arrêt du moteur audio.
    private static let maxRate = 96_000
    private static let window = 40
    private let samples: UnsafeMutablePointer<Int16>
    private let writer = NSLock()
    private var sealed = false
    private var invalid = false
    private var rate = 0
    private var frames = 0
    private var detector = Detector()

    private struct Progress {
        var elapsed = 0.0
        var heard = false
        var stop = false
    }
    private let progressLock = NSLock()
    private var published = Progress()
    private var progress: Progress {
        progressLock.lock()
        defer { progressLock.unlock() }
        return published
    }
    var elapsed: Double { progress.elapsed }
    var heard: Bool { progress.heard }
    var shouldFinish: Bool { progress.stop }

    init() {
        samples = .allocate(capacity: Self.maxRate * Self.window)
    }

    deinit {
        if rate > 0 {
            memset_s(samples, Self.maxRate * Self.window * 2, 0, min(frames, rate * Self.window) * 2)
        }
        samples.deallocate()
    }

    // Fenêtres de 20 ms. La variance élimine la composante continue, puis
    // plusieurs fenêtres actives consécutives écartent les clics isolés.
    private struct Detector {
        private var sum = 0.0
        private var power = 0.0
        private var n = 0
        private var run = 0
        private var floor = 24.0
        private(set) var lastVoice = 0

        @inline(__always) mutating func add(_ sample: Int16, at index: Int, rate: Int) {
            let x = Double(sample)
            sum += x
            power += x * x
            n += 1
            guard n >= rate / 50 else { return }
            let mean = sum / Double(n)
            let rms = sqrt(max(0, power / Double(n) - mean * mean))
            let active = rms > max(65, min(1_100, floor * 2.8))
            if active {
                run += 1
                if run >= 4 || (lastVoice > 0 && run >= 2) { lastVoice = index + 1 }
            } else {
                run = 0
                floor += (rms - floor) * (rms < floor ? 0.09 : 0.025)
            }
            n = 0
            sum = 0
            power = 0
        }
    }

    // Le tap est l’unique producteur. Aucun blocage, aucune allocation de
    // tampon et aucun traitement réseau sur son thread. Le lecteur ne prend
    // le verrou d’écriture qu’une fois, à la fermeture de cette capture.
    nonisolated func append(_ buffer: AVAudioPCMBuffer) {
        guard buffer.frameLength > 0, writer.try() else { return }
        defer { writer.unlock() }
        guard !sealed, !invalid else { return }
        let hz = buffer.format.sampleRate
        guard hz.isFinite, hz >= 8_000, hz <= Double(Self.maxRate), hz.rounded() == hz,
              rate == 0 || Double(rate) == hz, buffer.format.channelCount > 0,
              buffer.stride > 0 else { invalidate(); return }
        rate = Int(hz)
        let stride = buffer.stride
        let count = Int(buffer.frameLength)
        switch buffer.format.commonFormat {
        case .pcmFormatFloat32:
            guard let source = buffer.floatChannelData?[0] else { invalidate(); return }
            for i in 0..<count {
                let x = source[i * stride]
                write(x.isFinite ? Int16(max(-1, min(1, x)) * 32767) : 0)
            }
        case .pcmFormatInt16:
            guard let source = buffer.int16ChannelData?[0] else { invalidate(); return }
            for i in 0..<count { write(source[i * stride]) }
        case .pcmFormatInt32:
            guard let source = buffer.int32ChannelData?[0] else { invalidate(); return }
            for i in 0..<count { write(Int16(source[i * stride] >> 16)) }
        default: invalidate(); return
        }
        guard progressLock.try() else { return }
        let speech = detector.lastVoice > 0
        let stop = frames >= rate * 38 ||
            (speech ? frames - detector.lastVoice >= rate * 6 / 5 : frames >= rate * 10)
        published = Progress(elapsed: Double(frames) / hz, heard: speech, stop: stop)
        progressLock.unlock()
    }

    private func invalidate() {
        invalid = true
        if progressLock.try() {
            published.stop = true
            progressLock.unlock()
        }
    }

    @inline(__always) private func write(_ value: Int16) {
        samples[frames % (rate * Self.window)] = value
        detector.add(value, at: frames, rate: rate)
        frames += 1
    }

    /// Réservé à une nouvelle prise de son démarrée après le mot d’appel.
    func transcribe(key: String) async throws -> String {
        try await recognize(key: key, offset: nil)
    }

    /// Pour la veille, une borne explicite et strictement positive est exigée.
    func transcribe(key: String, after seconds: Double) async throws -> String {
        guard seconds.isFinite, seconds > 0 else { throw Failure.invalid }
        return try await recognize(key: key, offset: seconds)
    }

    private func closeCapture() throws {
        writer.lock()
        defer { writer.unlock() }
        guard !sealed, !invalid else { throw Failure.invalid }
        sealed = true
        guard rate > 0, frames > 0 else { throw Failure.noSpeech }
    }

    // La coupe précède même l’analyse du signal. Aucun rééchantillonnage,
    // filtre ou préambule ne peut réintroduire du son antérieur à la borne.
    private func recording(offset: Double?) throws -> (wav: Data, duration: Double) {
        try closeCapture()
        let seconds = offset ?? 0
        guard seconds.isFinite, seconds >= 0, seconds < Double(frames) / Double(rate) else {
            throw Failure.noSpeech
        }
        let first = Int((seconds * Double(rate)).rounded(.up))
        let size = rate * Self.window
        guard first >= max(0, frames - size) else { throw Failure.invalid }
        let end = min(frames, first + rate * 38)
        var voice = Detector()
        for i in first..<end {
            if i % 16_384 == 0 { try Task.checkCancellation() }
            voice.add(samples[i % size], at: i - first, rate: rate)
        }
        guard voice.lastVoice > 0 else { throw Failure.noSpeech }
        let length = min(end - first, voice.lastVoice + rate / 4)
        let bytes = length * 2
        var wave = Data(capacity: 44 + bytes)
        func number<T: FixedWidthInteger>(_ x: T) {
            var value = x.littleEndian
            withUnsafeBytes(of: &value) { wave.append(contentsOf: $0) }
        }
        wave.append(contentsOf: "RIFF".utf8)
        number(UInt32(36 + bytes))
        wave.append(contentsOf: "WAVEfmt ".utf8)
        number(UInt32(16))
        number(UInt16(1))
        number(UInt16(1))
        number(UInt32(rate))
        number(UInt32(rate * 2))
        number(UInt16(2))
        number(UInt16(16))
        wave.append(contentsOf: "data".utf8)
        number(UInt32(bytes))
        // iOS stocke les Int16 en little-endian. Copier uniquement le segment
        // autorisé, en deux parties si la fenêtre circulaire a bouclé.
        let start = first % size
        let a = min(length, size - start)
        wave.append(UnsafeBufferPointer(start: samples + start, count: a))
        if a < length { wave.append(UnsafeBufferPointer(start: samples, count: length - a)) }
        return (wave, Double(length) / Double(rate))
    }

    private final class Direct: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask,
                        willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest,
                        completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
            completionHandler(nil)
        }
    }

    private static let context = "Conversation en français et en darija marocaine, parfois dans la même phrase. Français en alphabet latin, الدارجة المغربية بالحروف العربية، بلا ترجمة. Transcription fidèle sans traduction."

    private func recognize(key: String, offset: Double?) async throws -> String {
        try Task.checkCancellation()
        let clip = try recording(offset: offset)
        guard !key.isEmpty, key.utf8.count <= 4_096,
              key.utf8.allSatisfy({ (33...126).contains($0) }) else { throw Failure.auth }
        let boundary = "Nova-" + UUID().uuidString
        var body = Data(capacity: clip.wav.count + 2_048)
        func add(_ value: String) { body.append(contentsOf: value.utf8) }
        func field(_ name: String, _ value: String) {
            add("--\(boundary)\r\nContent-Disposition: form-data; name=\"\(name)\"\r\n\r\n\(value)\r\n")
        }
        field("model", "gpt-transcribe")
        field("languages[]", "fr")
        field("languages[]", "ar")
        field("prompt", Self.context)
        field("include[]", "logprobs")
        add("--\(boundary)\r\nContent-Disposition: form-data; name=\"file\"; filename=\"speech.wav\"\r\n")
        add("Content-Type: audio/wav\r\n\r\n")
        body.append(clip.wav)
        add("\r\n--\(boundary)--\r\n")
        var request = URLRequest(url: URL(string: "https://api.openai.com/v1/audio/transcriptions")!)
        request.httpMethod = "POST"
        request.setValue("Bearer " + key, forHTTPHeaderField: "Authorization")
        request.setValue("multipart/form-data; boundary=" + boundary, forHTTPHeaderField: "Content-Type")
        request.httpBody = body
        let config = URLSessionConfiguration.ephemeral
        config.urlCache = nil
        config.urlCredentialStorage = nil
        config.httpCookieStorage = nil
        config.waitsForConnectivity = false
        config.timeoutIntervalForRequest = 15
        config.timeoutIntervalForResource = 30
        let session = URLSession(configuration: config, delegate: Direct(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        do {
            try Task.checkCancellation()
            let (stream, response) = try await session.bytes(for: request)
            guard let http = response as? HTTPURLResponse else { throw Failure.network }
            switch http.statusCode {
            case 200: break
            case 401, 403: throw Failure.auth
            case 402, 429: throw Failure.quota
            case 408, 504: throw Failure.timeout
            case 500...599: throw Failure.network
            default: throw Failure.invalid
            }
            var json = Data()
            for try await byte in stream {
                guard json.count < 192 * 1_024 else { throw Failure.invalid }
                json.append(byte)
            }
            try Task.checkCancellation()
            return try Self.transcript(json, duration: clip.duration)
        } catch {
            try Task.checkCancellation()
            if let error = error as? Failure { throw error }
            if (error as? URLError)?.code == .timedOut { throw Failure.timeout }
            throw Failure.network
        }
    }

    private static func transcript(_ data: Data, duration: Double) throws -> String {
        guard let answer = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let raw = answer["text"] as? String else { throw Failure.invalid }
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard text.count <= 30 + Int(42 * duration),
              text.rangeOfCharacter(from: .alphanumerics) != nil else { throw Failure.noSpeech }
        if let tokens = answer["logprobs"] as? [[String: Any]] {
            let scores = tokens.compactMap { $0["logprob"] as? Double }
            if !scores.isEmpty, scores.reduce(0, +) / Double(scores.count) < -1.6 { throw Failure.noSpeech }
        }
        let words = text.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: Locale(identifier: "fr"))
            .split(whereSeparator: { !$0.isLetter && !$0.isNumber })
        let line = words.joined(separator: " ")
        guard !line.isEmpty, text != context,
              !["merci d avoir regarde cette video", "merci pour votre attention", "thank you for watching",
                "thanks for watching", "شكرا على المشاهدة", "اشتركوا في القناة",
                "لا تنسوا الاشتراك في القناة", "musique", "silence", "inaudible"].contains(line),
              !line.hasPrefix("sous titres realises par "), !line.hasPrefix("sous titrage st ") else {
            throw Failure.noSpeech
        }
        for period in 1...4 where words.count >= max(6, period * 4) {
            if words.dropFirst(period).elementsEqual(words.dropLast(period)) { throw Failure.noSpeech }
        }
        return text
    }
}
