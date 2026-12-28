import Foundation

/// CommonMark's everyday subset plus tables, strikethrough and task lists.
enum Markdown {
  static func toHTML(_ text: String) -> String { blocks(text.components(separatedBy: "\n").map { $0.replacingOccurrences(of: "\t", with: "    ") }, 0) }

  private static func match(_ s: String, _ pattern: String) -> [String]? {
    guard let re = expression(pattern), let m = re.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)) else { return nil }
    return (0..<m.numberOfRanges).map { Range(m.range(at: $0), in: s).map { String(s[$0]) } ?? "" }
  }
  private static let cache = NSCache<NSString, NSRegularExpression>()
  private static func expression(_ p: String) -> NSRegularExpression? {
    if let hit = cache.object(forKey: p as NSString) { return hit }
    guard let re = try? NSRegularExpression(pattern: p) else { return nil }
    cache.setObject(re, forKey: p as NSString)
    return re
  }

  private static let item = "^( {0,3})([-*+]|\\d{1,9}[.)])( +|$)(.*)$"
  private static let rule = "^ {0,3}([-*_])( *\\1){2,} *$"

  private static func blocks(_ lines: [String], _ depth: Int) -> String {
    var out: [String] = [], paragraph: [String] = [], i = 0
    func blank(_ s: String) -> Bool { s.allSatisfy { $0 == " " } }
    func flush() {
      if !paragraph.isEmpty { out.append("<p>" + inline(paragraph.joined(separator: "\n")) + "</p>") }
      paragraph = []
    }
    while i < lines.count {
      let line = lines[i]
      if blank(line) { flush(); i += 1; continue }
      if let m = match(line, "^ {0,3}(`{3,}|~{3,}) *([^` ]*).*$") {
        flush(); i += 1
        var code: [String] = []
        while i < lines.count, !lines[i].trimmingCharacters(in: .whitespaces).hasPrefix(m[1]) { code.append(lines[i]); i += 1 }
        i += 1
        let lang = m[2].isEmpty ? "" : " class=\"language-\(Documents.escape(m[2]))\""
        out.append("<pre><code\(lang)>" + Documents.escape(code.joined(separator: "\n")) + "\n</code></pre>")
        continue
      }
      if paragraph.isEmpty, line.hasPrefix("    ") {
        var code: [String] = []
        while i < lines.count, lines[i].hasPrefix("    ") || blank(lines[i]) { code.append(String(lines[i].dropFirst(4))); i += 1 }
        while let last = code.last, blank(last) { code.removeLast() }
        out.append("<pre><code>" + Documents.escape(code.joined(separator: "\n")) + "\n</code></pre>")
        continue
      }
      if let m = match(line, "^ {0,3}(#{1,6})(?: +(.*?))?(?: +#+)? *$") {
        flush(); out.append("<h\(m[1].count)>" + inline(m[2]) + "</h\(m[1].count)>"); i += 1; continue
      }
      if !paragraph.isEmpty, let m = match(line, "^ {0,3}(=+|-+) *$") {
        let level = m[1].hasPrefix("=") ? 1 : 2
        out.append("<h\(level)>" + inline(paragraph.joined(separator: " ")) + "</h\(level)>")
        paragraph = []; i += 1; continue
      }
      if match(line, rule) != nil { flush(); out.append("<hr/>"); i += 1; continue }
      if depth < 20, match(line, "^ {0,3}>") != nil {
        flush()
        var quote: [String] = []
        while i < lines.count, !blank(lines[i]) { quote.append(match(lines[i], "^ {0,3}> ?(.*)$")?[1] ?? lines[i]); i += 1 }
        out.append("<blockquote>\n" + blocks(quote, depth + 1) + "\n</blockquote>")
        continue
      }
      if depth < 20, let m = match(line, item), paragraph.isEmpty || !blank(m[4]) {
        flush()
        let ordered = m[2].first!.isNumber
        var items: [[String]] = [], loose = false
        while i < lines.count, let m = match(lines[i], item), m[2].first!.isNumber == ordered, match(lines[i], rule) == nil {
          let indent = m[1].count + m[2].count + min(max(m[3].count, 1), 4)
          var body = [m[4]]
          i += 1
          while i < lines.count {
            if blank(lines[i]) {
              guard i + 1 < lines.count, lines[i + 1].prefix(indent).allSatisfy({ $0 == " " }), !blank(lines[i + 1]) else { break }
              body.append(""); loose = true
            } else if lines[i].prefix(indent).allSatisfy({ $0 == " " }) { body.append(String(lines[i].dropFirst(indent))) }
            else if match(lines[i], item) != nil || match(lines[i], "^ {0,3}(#|>|```|~~~)") != nil || body.last == "" { break }
            else { body.append(lines[i]) }
            i += 1
          }
          items.append(body)
          var j = i
          while j < lines.count, blank(lines[j]) { j += 1 }
          if j > i, j < lines.count, match(lines[j], item) != nil { loose = true; i = j }
        }
        let tag = ordered ? "ol" : "ul"
        let start = ordered ? Int(m[2].dropLast()) ?? 1 : 1
        out.append("<\(tag)\(start == 1 ? "" : " start=\"\(start)\"")>\n" + items.map { body in
          var body = body, box = ""
          if let t = match(body[0], "^\\[([ xX])\\] (.*)$") { box = t[1] == " " ? "☐ " : "☑ "; body[0] = t[2] }
          var inner = blocks(body, depth + 1)
          if !loose { inner = inner.replacingOccurrences(of: "^<p>([\\s\\S]*?)</p>", with: "$1", options: .regularExpression) }
          return "<li>\(box)\(inner)</li>"
        }.joined(separator: "\n") + "\n</\(tag)>")
        continue
      }
      if paragraph.isEmpty, line.contains("|"), i + 1 < lines.count, match(lines[i + 1], "^ *\\|? *:?-+:? *(\\| *:?-+:? *)*\\|? *$") != nil, lines[i + 1].contains("|") {
        func cells(_ s: String) -> [String] {
          var t = s.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: "\\|", with: "\u{1}")
          if t.hasPrefix("|") { t.removeFirst() }
          if t.hasSuffix("|") { t.removeLast() }
          return t.components(separatedBy: "|").map { $0.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: "\u{1}", with: "|") }
        }
        let head = cells(line)
        var rows = ""
        i += 2
        while i < lines.count, !blank(lines[i]), lines[i].contains("|") {
          let c = cells(lines[i])
          rows += "<tr>" + head.indices.map { "<td>" + inline($0 < c.count ? c[$0] : "") + "</td>" }.joined() + "</tr>\n"
          i += 1
        }
        out.append("<table border=\"1\">\n<tr>" + head.map { "<th>" + inline($0) + "</th>" }.joined() + "</tr>\n" + rows + "</table>")
        continue
      }
      if paragraph.isEmpty, match(line, "^ {0,3}</?(address|article|aside|blockquote|details|div|dl|fieldset|figure|footer|form|h[1-6]|header|hr|iframe|main|nav|ol|p|pre|section|summary|table|ul|!--)\\b") != nil || line.hasPrefix("<!--") {
        var raw: [String] = []
        while i < lines.count, !blank(lines[i]) { raw.append(lines[i]); i += 1 }
        out.append(raw.joined(separator: "\n"))
        continue
      }
      paragraph.append(line.replacingOccurrences(of: "^ +", with: "", options: .regularExpression))
      i += 1
    }
    flush()
    return out.joined(separator: "\n")
  }

  private static func inline(_ source: String) -> String {
    // Finished pieces are parked so later rules can't change them.
    var parked: [String] = []
    func park(_ s: String) -> String { parked.append(s); return "\u{2}\(parked.count - 1)\u{3}" }
    func replace(_ s: String, _ pattern: String, _ make: ([String]) -> String) -> String {
      guard let re = expression(pattern) else { return s }
      var out = "", at = s.startIndex
      for m in re.matches(in: s, range: NSRange(s.startIndex..., in: s)) {
        let whole = Range(m.range, in: s)!
        out += s[at..<whole.lowerBound]
        out += make((0..<m.numberOfRanges).map { Range(m.range(at: $0), in: s).map { String(s[$0]) } ?? "" })
        at = whole.upperBound
      }
      return out + s[at...]
    }
    func address(_ s: String) -> String { Documents.escape(s.lowercased().hasPrefix("javascript:") ? "#" : s) }
    var s = source.replacingOccurrences(of: "[\u{2}\u{3}]", with: "", options: .regularExpression)
    s = replace(s, "(?<!`)(`+)(?!`)([\\s\\S]+?)(?<!`)\\1(?!`)") { park("<code>" + Documents.escape($0[2].trimmingCharacters(in: .whitespaces)) + "</code>") }
    s = replace(s, "\\\\([!-/:-@\\[-`{-~])") { park(Documents.escape($0[1])) }
    s = replace(s, "<((?:https?|mailto):[^ >]+)>") { park("<a href=\"\(address($0[1]))\">\(Documents.escape($0[1]))</a>") }
    s = replace(s, "</?[a-zA-Z][^<>]*>|<!--[\\s\\S]*?-->") { park($0[0]) }
    s = replace(s, "&(#\\d+|#x[0-9a-fA-F]+|\\w+);") { park($0[0]) }
    s = Documents.escape(s).replacingOccurrences(of: "&quot;", with: "\"")
    let link = "\\(<?([^\\s()<>]*(?:\\([^\\s()]*\\)[^\\s()]*)*)>?(?:\\s+[\"'(].*?[\"')])?\\)"
    s = replace(s, "!\\[([^\\]]*)\\]" + link) { park("<img src=\"\(address($0[2]))\" alt=\"\(Documents.escape($0[1]))\"/>") }
    s = replace(s, "\\[((?:[^\\[\\]]|\\[[^\\]]*\\])+)\\]" + link) { park("<a href=\"\(address($0[2].replacingOccurrences(of: "&amp;", with: "&")))\">") + $0[1] + park("</a>") }
    s = replace(s, "(\\*\\*|__)(?=\\S)([\\s\\S]+?)(?<=\\S)\\1") { "<strong>\($0[2])</strong>" }
    s = replace(s, "\\*(?=[^\\s*])([^*]+?)(?<=\\S)\\*|(?<![\\w])_(?=[^\\s_])([^_]+?)(?<=\\S)_(?!\\w)") { "<em>\($0[1])\($0[2])</em>" }
    s = replace(s, "~~(?=\\S)([\\s\\S]+?)(?<=\\S)~~") { "<del>\($0[1])</del>" }
    s = replace(s, "(?: {2,}|\\\\)\n") { _ in "<br/>\n" }
    while s.contains("\u{2}") { s = replace(s, "\u{2}(\\d+)\u{3}") { parked[Int($0[1])!] } }
    return s
  }

  // MARK: HTML to Markdown

  static func fromHTML(_ html: String) throws -> String {
    guard let doc = try? XMLDocument(data: Data(html.utf8), options: [.documentTidyHTML]), let body = XML.all(doc, "body").first else { throw Failure("This document couldn't be read. It may be damaged.") }
    let text = children(body, 0)
    return text.replacingOccurrences(of: "[ \\t]+\n", with: "\n", options: .regularExpression)
      .replacingOccurrences(of: "\n{3,}", with: "\n\n", options: .regularExpression)
      .trimmingCharacters(in: .whitespacesAndNewlines) + "\n"
  }

  private static func children(_ n: XMLNode, _ depth: Int) -> String { (n.children ?? []).map { render($0, depth) }.joined() }

  private static func render(_ n: XMLNode, _ depth: Int) -> String {
    if n.kind == .text {
      return (n.stringValue ?? "").replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
        .replacingOccurrences(of: "([\\\\`*_\\[\\]<>])", with: "\\\\$1", options: .regularExpression)
    }
    guard let e = n as? XMLElement, depth < 400 else { return "" }
    let tag = (e.localName ?? e.name ?? "").lowercased()
    var inner: String { children(e, depth + 1) }
    func wrap(_ mark: String) -> String {
      let t = inner, core = t.trimmingCharacters(in: .whitespacesAndNewlines)
      guard !core.isEmpty else { return t }
      return (t.first == " " ? " " : "") + mark + core + mark + (t.last == " " ? " " : "")
    }
    func trimmed(_ s: String) -> String { s.trimmingCharacters(in: .whitespacesAndNewlines) }
    switch tag {
    case "script", "style", "head", "noscript", "template": return ""
    case "h1", "h2", "h3", "h4", "h5", "h6": return "\n\n" + String(repeating: "#", count: Int(tag.dropFirst())!) + " " + trimmed(inner).replacingOccurrences(of: "\n", with: " ") + "\n\n"
    case "p", "div", "section", "article", "main", "header", "footer", "figure": return "\n\n" + trimmed(inner) + "\n\n"
    case "br": return "  \n"
    case "hr": return "\n\n---\n\n"
    case "b", "strong": return wrap("**")
    case "i", "em": return wrap("*")
    case "s", "del", "strike": return wrap("~~")
    case "code", "tt": return "`" + (e.stringValue ?? "") + "`"
    case "pre": return "\n\n```\n" + (e.stringValue ?? "").trimmingCharacters(in: .newlines) + "\n```\n\n"
    case "a":
      let href = e.attribute(forName: "href")?.stringValue ?? "", t = trimmed(inner)
      return href.isEmpty || t.isEmpty ? inner : "[\(t)](\(href.replacingOccurrences(of: " ", with: "%20")))"
    case "img":
      let src = e.attribute(forName: "src")?.stringValue ?? ""
      return src.isEmpty || src.hasPrefix("data:") ? "" : "![\(e.attribute(forName: "alt")?.stringValue ?? "")](\(src))"
    case "blockquote": return "\n\n" + trimmed(inner).components(separatedBy: "\n").map { "> " + $0 }.joined(separator: "\n") + "\n\n"
    case "ul", "ol":
      var number = Int(e.attribute(forName: "start")?.stringValue ?? "") ?? 1
      let items = (e.children ?? []).compactMap { $0 as? XMLElement }.map { li -> String in
        let mark = tag == "ol" ? "\(number). " : "- "
        number += 1
        let body = trimmed(li.localName == "li" ? children(li, depth + 1) : render(li, depth + 1)).replacingOccurrences(of: "\n{2,}", with: "\n", options: .regularExpression)
        return mark + body.components(separatedBy: "\n").joined(separator: "\n" + String(repeating: " ", count: mark.count))
      }
      return "\n\n" + items.joined(separator: "\n") + "\n\n"
    case "table":
      let rows = XML.all(e, "tr").map { r in (r.children ?? []).compactMap { $0 as? XMLElement }.map { trimmed(children($0, depth + 1)).replacingOccurrences(of: "\\s*\n\\s*", with: " ", options: .regularExpression).replacingOccurrences(of: "|", with: "\\|") } }.filter { !$0.isEmpty }
      return "\n\n" + table(rows) + "\n\n"
    default: return inner
    }
  }

  static func table(_ rows: [[String]]) -> String {
    guard let head = rows.first else { return "" }
    let width = rows.map(\.count).max() ?? head.count
    func line(_ r: [String]) -> String { "| " + (0..<width).map { $0 < r.count ? r[$0] : "" }.joined(separator: " | ") + " |" }
    return ([line(head), "|" + String(repeating: " --- |", count: width)] + rows.dropFirst().map(line)).joined(separator: "\n")
  }
}
