import Foundation

/// Reads a web page as plain text, so a pasted link can be squeezed into a card.
enum PageText {
    static func fetch(_ url: URL) async throws -> String {
        var request = URLRequest(url: url, timeoutInterval: 15)
        request.setValue("Mozilla/5.0 (iPhone; CPU iPhone OS 26_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Mobile/15E148", forHTTPHeaderField: "User-Agent")
        let (data, response) = try await URLSession.shared.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode ?? 200 < 400 else { throw URLError(.badServerResponse) }
        let html = String(decoding: data, as: UTF8.self)
        let text = plainText(fromHTML: html)
        guard text.count > 40 else { throw URLError(.zeroByteResource) }
        return text
    }

    /// Title and description first (usually the best summary), then the visible text.
    static func plainText(fromHTML html: String) -> String {
        var parts: [String] = []
        if let title = firstMatch(#"<title[^>]*>([\s\S]*?)</title>"#, in: html) { parts.append(title) }
        if let desc = firstMatch(#"<meta[^>]+(?:name|property)=["'](?:og:)?description["'][^>]+content=["']([^"']*)["']"#, in: html) {
            parts.append(desc)
        }
        var body = html
        for pattern in [#"<script[\s\S]*?</script>"#, #"<style[\s\S]*?</style>"#, #"<noscript[\s\S]*?</noscript>"#,
                        #"<svg[\s\S]*?</svg>"#, #"<nav[\s\S]*?</nav>"#, #"<footer[\s\S]*?</footer>"#] {
            body = body.replacingOccurrences(of: pattern, with: " ", options: [.regularExpression, .caseInsensitive])
        }
        body = body.replacingOccurrences(of: #"<(br|p|div|li|h[1-6])[^>]*>"#, with: "\n", options: [.regularExpression, .caseInsensitive])
        body = body.replacingOccurrences(of: #"<[^>]+>"#, with: " ", options: .regularExpression)
        parts.append(body)
        let joined = decodeEntities(parts.joined(separator: "\n"))
        return joined
            .replacingOccurrences(of: #"[ \t]+"#, with: " ", options: .regularExpression)
            .replacingOccurrences(of: #"\s*\n\s*"#, with: "\n", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func firstMatch(_ pattern: String, in text: String) -> String? {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]),
              let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              let range = Range(match.range(at: 1), in: text) else { return nil }
        let value = text[range].trimmingCharacters(in: .whitespacesAndNewlines)
        return value.isEmpty ? nil : value
    }

    private static func decodeEntities(_ s: String) -> String {
        [("&amp;", "&"), ("&lt;", "<"), ("&gt;", ">"), ("&quot;", "\""), ("&#39;", "'"), ("&#x27;", "'"),
         ("&apos;", "'"), ("&nbsp;", " "), ("&mdash;", "—"), ("&ndash;", "–"), ("&rsquo;", "'"), ("&lsquo;", "'"),
         ("&rdquo;", "\""), ("&ldquo;", "\""), ("&hellip;", "…")]
            .reduce(s) { $0.replacingOccurrences(of: $1.0, with: $1.1) }
    }
}
