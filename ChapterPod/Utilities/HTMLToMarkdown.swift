//
//  HTMLToMarkdown.swift
//  ChapterPod
//
//  Ported from the Podcast Dashboard project.
//

import Foundation

enum HTMLToMarkdown {
    static func convert(_ html: String) -> String {
        var markdown = html

        // Normalize whitespace between tags (remove spaces/newlines between > and <)
        markdown = markdown.replacingOccurrences(of: ">\\s+<", with: "><", options: .regularExpression)

        // Normalize whitespace inside tags (e.g., href= "url" -> href="url")
        markdown = markdown.replacingOccurrences(of: "=\\s+\"", with: "=\"", options: .regularExpression)
        markdown = markdown.replacingOccurrences(of: "=\\s+'", with: "='", options: .regularExpression)

        // Handle line breaks first
        markdown = markdown.replacingOccurrences(of: "<br\\s*/?>", with: "\n", options: .regularExpression)

        // Handle headers
        for level in (1...6).reversed() {
            let pattern = "<h\(level)[^>]*>(.*?)</h\(level)>"
            let prefix = String(repeating: "#", count: level)
            if let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive, .dotMatchesLineSeparators]) {
                let range = NSRange(markdown.startIndex..., in: markdown)
                markdown = regex.stringByReplacingMatches(in: markdown, options: [], range: range, withTemplate: "\n\(prefix) $1\n")
            }
        }

        // Handle bold (strong and b tags)
        markdown = replaceHTMLTag(in: markdown, pattern: "<(strong|b)>(.*?)</\\1>", with: "**$2**")

        // Handle italic (em and i tags)
        markdown = replaceHTMLTag(in: markdown, pattern: "<(em|i)>(.*?)</\\1>", with: "*$2*")

        // Handle links - capture and process to trim whitespace from link text
        markdown = processLinks(in: markdown)

        // Handle unordered lists
        markdown = replaceHTMLTag(in: markdown, pattern: "<ul[^>]*>", with: "\n")
        markdown = replaceHTMLTag(in: markdown, pattern: "</ul>", with: "\n")
        markdown = replaceHTMLTag(in: markdown, pattern: "<li[^>]*>(.*?)</li>", with: "- $1\n")

        // Handle ordered lists
        markdown = replaceHTMLTag(in: markdown, pattern: "<ol[^>]*>", with: "\n")
        markdown = replaceHTMLTag(in: markdown, pattern: "</ol>", with: "\n")

        // Handle paragraphs
        markdown = replaceHTMLTag(in: markdown, pattern: "<p[^>]*>(.*?)</p>", with: "$1\n\n")

        // Handle blockquotes
        if let regex = try? NSRegularExpression(pattern: "<blockquote[^>]*>(.*?)</blockquote>", options: [.caseInsensitive, .dotMatchesLineSeparators]) {
            let range = NSRange(markdown.startIndex..., in: markdown)
            let matches = regex.matches(in: markdown, options: [], range: range)
            for match in matches.reversed() {
                if let contentRange = Range(match.range(at: 1), in: markdown) {
                    let content = String(markdown[contentRange])
                    let quotedContent = content.split(separator: "\n").map { "> \($0)" }.joined(separator: "\n")
                    if let fullRange = Range(match.range, in: markdown) {
                        markdown.replaceSubrange(fullRange, with: quotedContent)
                    }
                }
            }
        }

        // Handle code blocks
        markdown = replaceHTMLTag(in: markdown, pattern: "<pre[^>]*><code[^>]*>(.*?)</code></pre>", with: "```\n$1\n```")
        markdown = replaceHTMLTag(in: markdown, pattern: "<code[^>]*>(.*?)</code>", with: "`$1`")

        // Handle images
        if let regex = try? NSRegularExpression(pattern: "<img[^>]*src\\s*=\\s*[\"']([^\"']*)[\"'][^>]*alt\\s*=\\s*[\"']([^\"']*)[\"'][^>]*/?>", options: .caseInsensitive) {
            let range = NSRange(markdown.startIndex..., in: markdown)
            markdown = regex.stringByReplacingMatches(in: markdown, options: [], range: range, withTemplate: "![$2]($1)")
        }
        if let regex = try? NSRegularExpression(pattern: "<img[^>]*src\\s*=\\s*[\"']([^\"']*)[\"'][^>]*/?>", options: .caseInsensitive) {
            let range = NSRange(markdown.startIndex..., in: markdown)
            markdown = regex.stringByReplacingMatches(in: markdown, options: [], range: range, withTemplate: "![]($1)")
        }

        // Remove any remaining HTML tags
        markdown = replaceHTMLTag(in: markdown, pattern: "<[^>]+>", with: "")

        // Decode HTML entities
        markdown = decodeHTMLEntities(markdown)

        // Clean up extra whitespace
        markdown = markdown.replacingOccurrences(of: "\n{3,}", with: "\n\n", options: .regularExpression)

        // Trim whitespace from each line
        markdown = markdown
            .components(separatedBy: "\n")
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .joined(separator: "\n")

        markdown = markdown.trimmingCharacters(in: .whitespacesAndNewlines)

        return markdown
    }

    private static func processLinks(in text: String) -> String {
        guard let regex = try? NSRegularExpression(
            pattern: "<a[^>]*href\\s*=\\s*[\"']([^\"']*)[\"'][^>]*>(.*?)</a>",
            options: [.caseInsensitive, .dotMatchesLineSeparators]
        ) else {
            return text
        }

        var result = text
        let range = NSRange(result.startIndex..., in: result)
        let matches = regex.matches(in: result, options: [], range: range)

        for match in matches.reversed() {
            guard let fullRange = Range(match.range, in: result),
                  let urlRange = Range(match.range(at: 1), in: result),
                  let textRange = Range(match.range(at: 2), in: result) else {
                continue
            }

            let url = String(result[urlRange]).trimmingCharacters(in: .whitespacesAndNewlines)
            let linkText = String(result[textRange]).trimmingCharacters(in: .whitespacesAndNewlines)

            result.replaceSubrange(fullRange, with: "[\(linkText)](\(url))")
        }

        return result
    }

    private static func replaceHTMLTag(in text: String, pattern: String, with replacement: String) -> String {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive, .dotMatchesLineSeparators]) else {
            return text
        }
        let range = NSRange(text.startIndex..., in: text)
        return regex.stringByReplacingMatches(in: text, options: [], range: range, withTemplate: replacement)
    }

    private static func decodeHTMLEntities(_ text: String) -> String {
        var result = text
        let entities: [(String, String)] = [
            ("&amp;", "&"),
            ("&lt;", "<"),
            ("&gt;", ">"),
            ("&quot;", "\""),
            ("&apos;", "'"),
            ("&#39;", "'"),
            ("&nbsp;", " "),
            ("&ndash;", "–"),
            ("&mdash;", "—"),
            ("&hellip;", "…"),
            ("&copy;", "©"),
            ("&reg;", "®"),
            ("&trade;", "™")
        ]

        for (entity, character) in entities {
            result = result.replacingOccurrences(of: entity, with: character)
        }

        // Handle numeric entities like &#8217;
        if let regex = try? NSRegularExpression(pattern: "&#(\\d+);", options: []) {
            let range = NSRange(result.startIndex..., in: result)
            let matches = regex.matches(in: result, options: [], range: range)
            for match in matches.reversed() {
                if let codeRange = Range(match.range(at: 1), in: result),
                   let code = Int(result[codeRange]),
                   let scalar = Unicode.Scalar(code) {
                    let character = String(Character(scalar))
                    if let fullRange = Range(match.range, in: result) {
                        result.replaceSubrange(fullRange, with: character)
                    }
                }
            }
        }

        return result
    }
}
