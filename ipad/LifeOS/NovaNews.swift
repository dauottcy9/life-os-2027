import Foundation

/// Actualités lues directement dans les flux publics, sans génération de contenu.
enum NovaNews {
    struct Article: Codable, Sendable {
        let title: String
        let summary: String
        let url: String
        let source: String
        let date: String
        let category: String
    }

    private struct Feed: Sendable {
        let name: String
        let address: String
        let section: String

        init(_ name: String, _ address: String, _ section: String) {
            self.name = name
            self.address = address
            self.section = section
        }

        // Les redirections et les liens des articles suivent les mêmes règles.
        func accepts(_ url: URL?) -> Bool {
            guard let url, url.scheme?.lowercased() == "https",
                  url.user == nil, url.password == nil, url.port == nil || url.port == 443,
                  let host = url.host?.lowercased(), let expected = URL(string: address)?.host else { return false }
            let bare = expected.hasPrefix("www.") ? String(expected.dropFirst(4)) : expected
            return host == bare || host == "www." + bare
        }

        func articleURL(_ value: String) -> String? {
            guard var components = URLComponents(string: value.trimmingCharacters(in: .whitespacesAndNewlines)),
                  accepts(components.url) else { return nil }
            components.fragment = nil
            if let query = components.queryItems {
                let useful = query.filter {
                    let key = $0.name.lowercased()
                    return !key.hasPrefix("utm_") && !["fbclid", "gclid", "xtor", "at_medium", "at_campaign"].contains(key)
                }
                components.queryItems = useful.isEmpty ? nil : useful
            }
            guard let url = components.url, accepts(url),
                  url.path.count > 1 || url.query != nil else { return nil }
            return url.absoluteString
        }
    }

    private static let feeds = [
        Feed("Numerama", "https://www.numerama.com/feed/", "tech"),
        Feed("Blog du Modérateur", "https://www.blogdumoderateur.com/feed/", "tech"),
        Feed("Le Monde · Pixels", "https://www.lemonde.fr/pixels/rss_full.xml", "tech"),
        Feed("TelQuel", "https://telquel.ma/feed/", "ma"),
        Feed("Hespress", "https://fr.hespress.com/feed", "ma"),
        Feed("France 24", "https://www.france24.com/fr/rss", "world"),
        Feed("Le Monde · International", "https://www.lemonde.fr/international/rss_full.xml", "world")
    ]

    private final class Redirects: NSObject, URLSessionTaskDelegate {
        let feed: Feed
        init(_ feed: Feed) { self.feed = feed }

        func urlSession(_ session: URLSession, task: URLSessionTask,
                        willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                        completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
            completionHandler(feed.accepts(request.url) ? request : nil)
        }
    }

    static func today() async throws -> [Article] {
        let settings = URLSessionConfiguration.ephemeral
        settings.timeoutIntervalForRequest = 5
        settings.timeoutIntervalForResource = 8
        settings.waitsForConnectivity = false
        settings.httpShouldSetCookies = false
        settings.httpCookieStorage = nil
        settings.urlCredentialStorage = nil
        settings.urlCache = nil
        let session = URLSession(configuration: settings)
        defer { session.invalidateAndCancel() }
        let batches = await withTaskGroup(of: [Story]?.self, returning: [[Story]].self) { group in
            for feed in feeds {
                group.addTask {
                    guard !Task.isCancelled, let url = URL(string: feed.address) else { return nil }
                    var request = URLRequest(url: url)
                    request.setValue("LifeOS/1.1 RSS Reader", forHTTPHeaderField: "User-Agent")
                    request.setValue("application/rss+xml, application/xml, text/xml, */*;q=0.1", forHTTPHeaderField: "Accept")
                    do {
                        let (data, response) = try await session.data(for: request, delegate: Redirects(feed))
                        guard !Task.isCancelled, let http = response as? HTTPURLResponse,
                              http.statusCode == 200, feed.accepts(http.url) else { return nil }
                        return Reader(feed).parse(data)
                    } catch { return nil }
                }
            }
            var result: [[Story]] = []
            for await batch in group {
                if let batch { result.append(batch) }
            }
            return result
        }
        try Task.checkCancellation()
        // Un flux valide sans publication du jour est une réponse normale.
        guard !batches.isEmpty else { throw URLError(.cannotLoadFromNetwork) }
        return select(batches.flatMap { $0 }, now: Date(), calendar: .current)
    }

    private struct Story: Sendable {
        let article: Article
        let published: Date
        let priority: Int
    }

    private static func select(_ stories: [Story], now: Date, calendar: Calendar) -> [Article] {
        let sorted = stories.filter {
            $0.published <= now && calendar.isDate($0.published, inSameDayAs: now)
        }.sorted { a, b in
            if a.priority != b.priority { return a.priority < b.priority }
            if a.published != b.published { return a.published > b.published }
            if a.article.source != b.article.source { return a.article.source < b.article.source }
            return a.article.url < b.article.url
        }

        var links = Set<String>(), titles = Set<String>()
        var counts: [String: Int] = [:]
        var rounds: [[Article]] = []
        for story in sorted {
            let item = story.article
            let link = item.url.replacingOccurrences(of: "://www.", with: "://")
                .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            let title = normalize(item.title)
            guard !title.isEmpty, !links.contains(link), !titles.contains(title) else { continue }
            links.insert(link)
            titles.insert(title)
            // À chaque tour, retenir le meilleur article restant de chaque source.
            let round = counts[item.source, default: 0]
            if round >= 50 { continue }
            if round == rounds.count { rounds.append([]) }
            rounds[round].append(item)
            counts[item.source] = round + 1
        }
        return Array(rounds.joined().prefix(50))
    }

    private static func normalize(_ value: String) -> String {
        value.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: Locale(identifier: "fr_FR"))
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { !$0.isEmpty }.joined(separator: " ")
    }

    private static func classify(_ text: String, section: String) -> (String, Int) {
        let words = " " + normalize(text) + " "
        func matches(_ terms: [String]) -> Bool { terms.contains { words.contains(" " + $0 + " ") } }
        if text.range(of: #"\bAI\b"#, options: .regularExpression) != nil || matches(["ia", "intelligence artificielle", "intelligences artificielles", "generative",
                    "chatgpt", "gpt", "openai", "anthropic", "claude ai", "gemini", "deepseek", "llm",
                    "mistral ai", "midjourney", "deepfake", "deepfakes", "copilot", "sora", "veo"]) {
            return ("ai", 0)
        }
        let morocco = section == "ma" || matches(["maroc", "marocain", "marocaine", "marocains", "marocaines",
                                                  "rabat", "casablanca", "essaouira", "marrakech", "tanger", "agadir"])
        if matches(["creation de contenu", "createur de contenu", "createurs de contenu", "podcast",
                    "montage video", "youtube", "capcut", "reels", "tiktok", "photoshop", "premiere pro",
                    "after effects", "davinci resolve", "videaste", "videastes", "canva"]) ||
            (section == "tech" && matches(["video", "videos", "montage", "camera", "tournage"])) {
            return (morocco ? "ma" : "tech", 1)
        }
        if morocco { return ("ma", 2) }
        if section == "tech" || matches(["informatique", "technologie", "technologies", "numerique",
                                         "cybersecurite", "robotique", "apple", "google", "microsoft"]) {
            return ("tech", 3)
        }
        return ("world", 4)
    }

    // Une instance par flux. Les formateurs et l’état du parseur ne sont pas partagés.
    private final class Reader: NSObject, XMLParserDelegate {
        let feed: Feed
        private var items: [Story] = []
        private var path: [String] = []
        private var channel = false
        private var fields: [String: String] = [:]
        private var field: String?
        private var itemDepth = 0
        private let iso = ISO8601DateFormatter()
        private let fractional: ISO8601DateFormatter = {
            let formatter = ISO8601DateFormatter()
            formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            return formatter
        }()
        private let rfc: [DateFormatter] = ["EEE, d MMM yyyy HH:mm:ss Z", "d MMM yyyy HH:mm:ss Z",
                                             "EEE, d MMM yyyy HH:mm Z", "d MMM yyyy HH:mm Z"].map { pattern in
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.calendar = Calendar(identifier: .gregorian)
            formatter.timeZone = TimeZone(secondsFromGMT: 0)
            formatter.dateFormat = pattern
            return formatter
        }

        init(_ feed: Feed) { self.feed = feed }

        func parse(_ data: Data) -> [Story]? {
            guard !data.isEmpty, data.count <= 4_194_304, data.range(of: Data("<!DOCTYPE".utf8)) == nil,
                  data.range(of: Data("<!ENTITY".utf8)) == nil else { return nil }
            let parser = XMLParser(data: data)
            parser.delegate = self
            parser.shouldResolveExternalEntities = false
            parser.externalEntityResolvingPolicy = .never
            guard parser.parse(), channel, path.isEmpty else { return nil }
            return items
        }

        func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?,
                    qualifiedName qName: String?, attributes _: [String: String]) {
            let name = elementName.lowercased()
            path.append(name)
            guard path.count <= 64, !Task.isCancelled else { parser.abortParsing(); return }
            if path == ["rss", "channel"] || path == ["rdf:rdf", "channel"] { channel = true }
            if path == ["rss", "channel", "item"] || path == ["rdf:rdf", "item"] {
                itemDepth = path.count
                fields.removeAll(keepingCapacity: true)
            } else if itemDepth > 0, path.count == itemDepth + 1,
                      ["title", "link", "guid", "description", "summary", "content:encoded",
                       "category", "pubdate", "dc:date", "published"].contains(name) {
                field = name
                if name == "category" { append(" ") }
            } else if field != nil { append(" ") }
        }

        func parser(_ parser: XMLParser, foundCharacters string: String) { append(string) }
        func parser(_ parser: XMLParser, foundCDATA data: Data) { append(String(decoding: data, as: UTF8.self)) }

        private func append(_ value: String) {
            guard let key = field else { return }
            let maxSize = key == "content:encoded" || key == "description" ? 16_384 : 2_048
            let remaining = maxSize - fields[key, default: ""].utf8.count
            if remaining > 0 { fields[key, default: ""] += value.prefix(remaining) }
        }

        func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?,
                    qualifiedName qName: String?) {
            if itemDepth > 0 {
                if path.count == itemDepth + 1 { field = nil }
                if path.count == itemDepth {
                    if let story = makeStory() { items.append(story) }
                    itemDepth = 0
                }
            }
            if !path.isEmpty { path.removeLast() }
        }

        private func date(_ string: String) -> Date? {
            let value = string.trimmingCharacters(in: .whitespacesAndNewlines)
            if let value = iso.date(from: value) ?? fractional.date(from: value) { return value }
            for formatter in rfc {
                if let value = formatter.date(from: value) { return value }
            }
            return nil
        }

        private func makeStory() -> Story? {
            guard let raw = fields["title"],
                  let url = feed.articleURL(fields["link"] ?? fields["guid"] ?? ""),
                  let published = date(fields["pubdate"] ?? fields["dc:date"] ?? fields["published"] ?? "") else { return nil }
            let title = clean(raw)
            guard !title.isEmpty else { return nil }
            var summary = clean(fields["description"] ?? fields["summary"] ?? "")
            if summary.isEmpty { summary = clean(fields["content:encoded"] ?? "") }
            if summary == title { summary = "" }
            if summary.count > 450 {
                let end = summary.prefix(450)
                summary = String(end.prefix(upTo: end.lastIndex(of: " ") ?? end.endIndex)) + "…"
            }
            let topic = title + " " + (fields["category"] ?? "") + " " + summary
            let (category, priority) = classify(topic, section: feed.section)
            let article = Article(title: title, summary: summary, url: url, source: feed.name,
                                  date: iso.string(from: published), category: category)
            return Story(article: article, published: published, priority: priority)
        }

        // Le HTML des résumés est traité comme du texte, sans rendu ni chargement de médias.
        private static let entities = [
            "amp": "&", "lt": "<", "gt": ">", "quot": "\"", "apos": "'", "nbsp": " ",
            "laquo": "«", "raquo": "»", "rsquo": "’", "lsquo": "‘", "ldquo": "“", "rdquo": "”",
            "hellip": "…", "ndash": "–", "mdash": "—", "euro": "€", "eacute": "é", "Eacute": "É",
            "egrave": "è", "ecirc": "ê", "agrave": "à", "acirc": "â", "ccedil": "ç", "ugrave": "ù",
            "ocirc": "ô", "icirc": "î", "iuml": "ï", "oelig": "œ", "auml": "ä", "uuml": "ü"
        ]

        private func clean(_ raw: String) -> String {
            guard !raw.isEmpty else { return "" }
            var text = ""
            var index = raw.startIndex
            while index < raw.endIndex {
                let next = raw.index(after: index)
                if raw[index] == "&", let end = raw[next...].prefix(14).firstIndex(of: ";") {
                    let key = String(raw[next..<end])
                    var decoded = Self.entities[key]
                    if key.hasPrefix("#") {
                        let hex = key.lowercased().hasPrefix("#x")
                        if let value = UInt32(key.dropFirst(hex ? 2 : 1), radix: hex ? 16 : 10),
                           let scalar = Unicode.Scalar(value), value > 0 { decoded = String(scalar) }
                    }
                    if let decoded {
                        text += decoded
                        index = raw.index(after: end)
                        continue
                    }
                }
                text.append(raw[index])
                index = next
            }
            return text
                .replacingOccurrences(of: #"(?is)<(script|style)\b[^>]*>.*?</\1>"#, with: " ", options: .regularExpression)
                .replacingOccurrences(of: #"(?s)<!--.*?-->|</?[A-Za-z][^>]*>"#, with: " ", options: .regularExpression)
                .split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
        }
    }
}
