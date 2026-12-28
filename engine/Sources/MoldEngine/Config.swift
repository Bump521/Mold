import Foundation

/// The YAML people write by hand: block and flow collections, every kind of
/// string, comments. Anchors, tags and multiple documents are refused rather
/// than misread.
enum YAML {
  static func parse(_ text: String) throws -> Value {
    var p = Parser(text)
    return try p.document()
  }

  private struct Line { var indent: Int; var text: String; var number: Int }

  private struct Parser {
    var lines: [Line] = [], raw: [String], at = 0
    init(_ text: String) {
      raw = text.components(separatedBy: "\n")
      for (n, l) in raw.enumerated() {
        let body = Parser.stripComment(l)
        let trimmed = body.trimmingCharacters(in: .whitespaces)
        if !trimmed.isEmpty { lines.append(Line(indent: body.prefix { $0 == " " }.count, text: trimmed, number: n)) }
      }
    }
    func fail(_ why: String) -> Failure { Failure("Check line \((at < lines.count ? lines[at].number : raw.count - 1) + 1): \(why).") }

    static func stripComment(_ s: String) -> String {
      var quote: Character?, last: Character = " "
      for i in s.indices {
        let c = s[i]
        if let q = quote { if c == q, !(q == "\"" && last == "\\") { quote = nil }; last = last == "\\" && c == "\\" ? " " : c; continue }
        if c == "#", last == " " || last == "\t" { return String(s[..<i]) }
        if c == "\"" || c == "'", " [{,:-".contains(last) { quote = c }
        last = c
      }
      return s
    }

    mutating func document() throws -> Value {
      while at < lines.count, lines[at].text.hasPrefix("%") { at += 1 }
      if at < lines.count, lines[at].text == "---" { at += 1 }
      if lines.dropFirst(at).contains(where: { $0.indent == 0 && ($0.text == "---" || $0.text.hasPrefix("--- ")) }) { throw Failure("It holds several YAML documents, and Mold can only read one.") }
      if let end = lines.indices.last, lines[end].text == "..." { lines.removeLast() }
      guard at < lines.count else { return .null }
      let v = try block(lines[at].indent, 0)
      guard at == lines.count else { throw fail("the indentation is wrong") }
      return v
    }

    mutating func block(_ indent: Int, _ depth: Int) throws -> Value {
      guard depth < 200 else { throw fail("there are too many levels") }
      let first = lines[at].text
      if first == "-" || first.hasPrefix("- ") { return try list(indent, depth) }
      if try key(first) != nil { return try map(indent, depth) }
      // A bare value, possibly folded over several lines.
      return try inlineValue(first, parent: indent - 1, depth)
    }

    mutating func list(_ indent: Int, _ depth: Int) throws -> Value {
      var out: [Value] = []
      while at < lines.count, lines[at].indent == indent, lines[at].text == "-" || lines[at].text.hasPrefix("- ") {
        let rest = lines[at].text.dropFirst().drop { $0 == " " }
        if rest.isEmpty {
          at += 1
          out.append(at < lines.count && lines[at].indent > indent ? try block(lines[at].indent, depth + 1) : .null)
        } else if try rest == "-" || rest.hasPrefix("- ") || key(String(rest)) != nil {
          // "- a: 1": treat the rest of the line as an indented block.
          lines[at].indent = indent + lines[at].text.count - rest.count
          lines[at].text = String(rest)
          out.append(try block(lines[at].indent, depth + 1))
        } else { out.append(try inlineValue(String(rest), parent: indent, depth)) }
      }
      if at < lines.count, lines[at].indent > indent { throw fail("the indentation is wrong") }
      return .array(out)
    }

    mutating func map(_ indent: Int, _ depth: Int) throws -> Value {
      var out: [(String, Value)] = [], seen = Set<String>()
      while at < lines.count, lines[at].indent == indent, let (name, rest) = try key(lines[at].text) {
        if name == "<<" { throw fail("Mold can't read merge keys (<<)") }
        guard seen.insert(name).inserted else { throw fail("“\(name)” appears twice") }
        if rest.isEmpty {
          at += 1
          if at < lines.count, lines[at].indent > indent { out.append((name, try block(lines[at].indent, depth + 1))) }
          else if at < lines.count, lines[at].indent == indent, lines[at].text == "-" || lines[at].text.hasPrefix("- ") { out.append((name, try list(indent, depth + 1))) }
          else { out.append((name, .null)) }
        } else { out.append((name, try inlineValue(rest, parent: indent, depth))) }
      }
      if at < lines.count, lines[at].indent > indent { throw fail("the indentation is wrong") }
      if at < lines.count, lines[at].indent == indent { throw fail("it should look like “name: value”") }
      return .object(out)
    }

    /// Splits "key: rest", or returns nil when the text isn't a pair.
    func key(_ s: String) throws -> (String, String)? {
      if s.hasPrefix("? ") { throw fail("Mold can't read names that start with “?”") }
      if s.hasPrefix("\"") || s.hasPrefix("'") {
        var f = Flow(s)
        let name: String
        do { name = try f.quoted() } catch let mistake as Flow.Mistake { throw fail(mistake.why) } catch { throw fail("a quotation mark is missing") }
        f.space()
        guard f.i < f.c.count, f.c[f.i] == ":", f.i + 1 == f.c.count || f.c[f.i + 1] == " " else { return nil }
        return (name, String(f.c[(f.i + 1)...]).trimmingCharacters(in: .whitespaces))
      }
      if s.hasPrefix("[") || s.hasPrefix("{") { return nil }
      if s.hasSuffix(":"), !s.dropLast().contains(": ") { return (String(s.dropLast()), "") }
      guard let r = s.range(of: ": ") else { return nil }
      return (String(s[..<r.lowerBound]).trimmingCharacters(in: .whitespaces), String(s[r.upperBound...]).trimmingCharacters(in: .whitespaces))
    }

    mutating func inlineValue(_ s: String, parent: Int, _ depth: Int) throws -> Value {
      if s.first == "|" || s.first == ">" { return .string(try blockString(s, parent)) }
      if s.first == "&" || s.first == "*" || s.first == "!" { throw fail("Mold can't read anchors, aliases or tags") }
      var text = s
      at += 1
      let flow = "[{\"'".contains(s.first!)
      if flow {
        while true {
          var f = Flow(text)
          do {
            let v = try f.value(0)
            f.space()
            guard f.i == f.c.count else { at -= 1; throw fail("there is extra text after the value") }
            return v
          } catch let mistake as Flow.Mistake {
            at -= 1
            throw fail(mistake.why)
          } catch is Flow.Unfinished {
            guard at < lines.count else { at -= 1; throw fail("a bracket or quote is never closed") }
            text += " " + lines[at].text
            at += 1
          }
        }
      }
      while at < lines.count, lines[at].indent > parent { text += " " + lines[at].text; at += 1 }
      return YAML.scalar(text)
    }

    mutating func blockString(_ header: String, _ parent: Int) throws -> String {
      let folded = header.first == ">", flags = header.dropFirst()
      guard flags.allSatisfy({ "+-123456789".contains($0) }) else { throw fail("the characters after “|” or “>” are wrong") }
      var n = lines[at].number + 1, body: [String] = []
      let explicit = flags.first(where: \.isNumber).map { max(parent, 0) + Int(String($0))! }
      var indent = explicit ?? -1
      while n < raw.count {
        let l = raw[n], lead = l.prefix { $0 == " " }.count
        if l.allSatisfy({ $0 == " " }) { body.append(indent >= 0 ? String(l.dropFirst(indent)) : ""); n += 1; continue }
        if indent < 0 { indent = lead }
        if lead < indent || lead <= parent { break }
        body.append(String(l.dropFirst(indent)))
        n += 1
      }
      at += 1
      while at < lines.count, lines[at].number < n { at += 1 }
      var blanks = 0
      while body.last == "" { body.removeLast(); blanks += 1 }
      var text = ""
      if folded {
        for (k, l) in body.enumerated() {
          if k == 0 { text = l; continue }
          let previous = body[k - 1]
          if l.isEmpty { text += "\n" } else if previous.isEmpty { text += l } else if l.hasPrefix(" ") || previous.hasPrefix(" ") { text += "\n" + l } else { text += " " + l }
        }
      } else { text = body.joined(separator: "\n") }
      if flags.contains("-") || body.isEmpty { return text }
      return text + "\n" + (flags.contains("+") ? String(repeating: "\n", count: blanks) : "")
    }
  }

  /// Values on one line: [a, b], {a: 1}, "quoted".
  private struct Flow {
    struct Unfinished: Error {}
    struct Mistake: Error { let why: String }
    var c: [Character], i = 0
    init(_ s: String) { c = Array(s) }
    mutating func space() { while i < c.count, c[i] == " " { i += 1 } }

    mutating func quoted() throws -> String {
      let q = c[i]
      var out = ""
      i += 1
      while i < c.count {
        if c[i] == q {
          if q == "'", i + 1 < c.count, c[i + 1] == "'" { out.append("'"); i += 2; continue }
          i += 1
          return out
        }
        if q == "\"", c[i] == "\\" {
          i += 1
          guard i < c.count else { break }
          let simple: [Character: Character] = ["n": "\n", "t": "\t", "r": "\r", "0": "\0", "e": "\u{1B}", "b": "\u{8}", "\"": "\"", "\\": "\\", "/": "/", " ": " "]
          if let s = simple[c[i]] { out.append(s) } else if let n = ["x": 2, "u": 4, "U": 8][c[i]], i + n < c.count, let v = UInt32(String(c[(i + 1)...(i + n)]), radix: 16), let u = UnicodeScalar(v) { out.unicodeScalars.append(u); i += n }
          else { throw Mistake(why: "“\\\(c[i])” isn't valid here") }
        } else { out.append(c[i]) }
        i += 1
      }
      throw Unfinished()
    }

    mutating func value(_ depth: Int) throws -> Value {
      guard depth < 200 else { throw Mistake(why: "there are too many levels") }
      space()
      guard i < c.count else { throw Unfinished() }
      switch c[i] {
      case "\"", "'": return .string(try quoted())
      case "[":
        i += 1
        var out: [Value] = []
        while true {
          space()
          guard i < c.count else { throw Unfinished() }
          if c[i] == "]" { i += 1; return .array(out) }
          if c[i] == "," { i += 1; continue }
          out.append(try value(depth + 1))
        }
      case "{":
        i += 1
        var out: [(String, Value)] = []
        while true {
          space()
          guard i < c.count else { throw Unfinished() }
          if c[i] == "}" { i += 1; return .object(out) }
          if c[i] == "," { i += 1; continue }
          let name = c[i] == "\"" || c[i] == "'" ? try quoted() : plain(key: true)
          space()
          if i < c.count, c[i] == ":" { i += 1; space(); out.append((name, i < c.count && (c[i] == "," || c[i] == "}") ? .null : try value(depth + 1))) } else { out.append((name, .null)) }
        }
      case "&", "*", "!": throw Mistake(why: "Mold can't read anchors, aliases or tags")
      default:
        let start = i, text = plain(key: false)
        if i == start { throw Mistake(why: "“\(c[i])” isn't valid here") }
        return YAML.scalar(text)
      }
    }
    private mutating func plain(key: Bool) -> String {
      let start = i
      while i < c.count, !",]}[{".contains(c[i]), !(c[i] == ":" && key && (i + 1 == c.count || " ,}".contains(c[i + 1]))) { i += 1 }
      return String(c[start..<i]).trimmingCharacters(in: .whitespaces)
    }
  }

  static func scalar(_ s: String) -> Value {
    switch s {
    case "", "~", "null", "Null", "NULL": return .null
    case "true", "True", "TRUE": return .bool(true)
    case "false", "False", "FALSE": return .bool(false)
    default:
      if Value.isPlainNumber(s) { return .number(s) }
      if s.range(of: "^-?(0|[1-9][0-9]*)(\\.[0-9]+)?([eE][+-]?[0-9]+)?$", options: .regularExpression) != nil { return .number(s) }
      if s.hasPrefix("0x"), let n = Int64(s.dropFirst(2), radix: 16) { return .number(String(n)) }
      if s.hasPrefix("0o"), let n = Int64(s.dropFirst(2), radix: 8) { return .number(String(n)) }
      return .string(s)
    }
  }

  static func write(_ v: Value) -> String {
    func text(_ s: String) -> String {
      let risky = s.isEmpty || scalar(s) != .string(s) || s.range(of: "^[\\s\\-?:,\\[\\]{}#&*!|>'\"%@`]|: |:$| #|[\\x00-\\x1F\\x7F]|\\s$", options: .regularExpression) != nil
        || ["yes", "no", "on", "off", "y", "n"].contains(s.lowercased()) || s.range(of: "^[0-9.+-]", options: .regularExpression) != nil || s.hasPrefix("=") || s == "<<"
      return risky ? JSON.quote(s) : s
    }
    func leaf(_ v: Value) -> String? {
      switch v {
      case .string(let s): return text(s)
      case .array(let a): return a.isEmpty ? "[]" : nil
      case .object(let o): return o.isEmpty ? "{}" : nil
      case .null: return "null"
      default: return v.text
      }
    }
    func go(_ v: Value, _ indent: Int) -> [String] {
      let pad = String(repeating: " ", count: indent)
      switch v {
      case .array(let list) where !list.isEmpty:
        return list.flatMap { x -> [String] in
          if let l = leaf(x) { return [pad + "- " + l] }
          var inner = go(x, indent + 2)
          inner[0] = pad + "- " + inner[0].dropFirst(indent + 2)
          return inner
        }
      case .object(let pairs) where !pairs.isEmpty:
        return pairs.flatMap { k, x -> [String] in
          if let l = leaf(x) { return [pad + text(k) + ": " + l] }
          return [pad + text(k) + ":"] + go(x, indent + 2)
        }
      default: return [pad + (leaf(v) ?? "")]
      }
    }
    return go(v, 0).joined(separator: "\n") + "\n"
  }
}

enum TOML {
  private final class Node { var keys: [String] = [], items: [String: Item] = [:] }
  private enum Item { case value(Value), table(Node), list([Node]) }

  static func parse(_ text: String) throws -> Value {
    let c = Array(text.unicodeScalars)
    var i = 0
    func fail(_ why: String) -> Failure { Failure("Check line \(c.prefix(i).filter { $0 == "\n" }.count + 1): \(why).") }
    func space(lines: Bool = false) {
      while i < c.count {
        if c[i] == " " || c[i] == "\t" || (lines && c[i] == "\n") { i += 1 }
        else if c[i] == "#" { while i < c.count, c[i] != "\n" { i += 1 } }
        else { break }
      }
    }
    func ahead(_ s: String) -> Bool { let u = Array(s.unicodeScalars); return i + u.count <= c.count && Array(c[i..<(i + u.count)]) == u }
    func string() throws -> String {
      let q = c[i], long = ahead(String(repeating: Character(q), count: 3))
      var out = String.UnicodeScalarView()
      i += long ? 3 : 1
      if long, i < c.count, c[i] == "\n" { i += 1 }
      while i < c.count {
        if long ? ahead(String(repeating: Character(q), count: 3)) : c[i] == q {
          i += long ? 3 : 1
          while long, i < c.count, c[i] == q { out.append(q); i += 1 }  // up to two quotes may touch the end
          return String(out)
        }
        if !long, c[i] == "\n" { break }
        if q == "\"", c[i] == "\\" {
          i += 1
          guard i < c.count else { break }
          switch c[i] {
          case "n": out.append("\n")
          case "t": out.append("\t")
          case "r": out.append("\r")
          case "b": out.append("\u{8}")
          case "f": out.append("\u{C}")
          case "e": out.append("\u{1B}")
          case "\"", "\\": out.append(c[i])
          case "u", "U":
            let n = c[i] == "u" ? 4 : 8
            guard i + n < c.count, let v = UInt32(String(String.UnicodeScalarView(c[(i + 1)...(i + n)])), radix: 16), let u = UnicodeScalar(v) else { throw fail("the character after a backslash is wrong") }
            out.append(u); i += n
          case "\n", " ", "\t": while i < c.count, " \t\n".unicodeScalars.contains(c[i]) { i += 1 }; continue
          default: throw fail("the character after a backslash is wrong")
          }
        } else { out.append(c[i]) }
        i += 1
      }
      throw fail("a quotation mark is missing")
    }
    func path() throws -> [String] {
      var out: [String] = []
      while true {
        space()
        guard i < c.count else { throw fail("a name is missing") }
        if c[i] == "\"" || c[i] == "'" { out.append(try string()) } else {
          let start = i
          while i < c.count, c[i] == "-" || c[i] == "_" || c[i].properties.isAlphabetic || (c[i].value >= 48 && c[i].value <= 57) { i += 1 }
          guard i > start else { throw fail("a name is missing") }
          out.append(String(String.UnicodeScalarView(c[start..<i])))
        }
        space()
        if i < c.count, c[i] == "." { i += 1 } else { return out }
      }
    }
    func child(_ node: Node, _ key: String) throws -> Node {
      switch node.items[key] {
      case nil: let n = Node(); node.keys.append(key); node.items[key] = .table(n); return n
      case .table(let n): return n
      case .list(let l): return l.last!
      case .value: throw fail("“\(key)” is already set")
      }
    }
    func pair(into node: Node, _ depth: Int) throws {
      let keys = try path()
      guard i < c.count, c[i] == "=" else { throw fail("an equals sign is missing") }
      i += 1
      let v = try value(depth + 1)
      var n = node
      for k in keys.dropLast() { n = try child(n, k) }
      guard n.items[keys.last!] == nil else { throw fail("“\(keys.last!)” is set twice") }
      n.keys.append(keys.last!); n.items[keys.last!] = .value(v)
    }
    func value(_ depth: Int) throws -> Value {
      guard depth < 200 else { throw fail("there are too many levels") }
      space()
      guard i < c.count else { throw fail("a value is missing") }
      switch c[i] {
      case "\"", "'": return .string(try string())
      case "[":
        i += 1
        var out: [Value] = []
        while true {
          space(lines: true)
          guard i < c.count else { throw fail("a list is never closed") }
          if c[i] == "]" { i += 1; return .array(out) }
          out.append(try value(depth + 1))
          space(lines: true)
          if i < c.count, c[i] == "," { i += 1 } else if i >= c.count || c[i] != "]" { throw fail("a comma is missing") }
        }
      case "{":
        i += 1
        let node = Node()
        while true {
          space(lines: true)
          guard i < c.count else { throw fail("a table is never closed") }
          if c[i] == "}" { i += 1; return build(node) }
          try pair(into: node, depth)
          space(lines: true)
          if i < c.count, c[i] == "," { i += 1 } else if i >= c.count || c[i] != "}" { throw fail("a comma is missing") }
        }
      default:
        let start = i
        while i < c.count, !",]}#\n".unicodeScalars.contains(c[i]) { i += 1 }
        let word = String(String.UnicodeScalarView(c[start..<i])).trimmingCharacters(in: .whitespaces)
        if word == "true" { return .bool(true) }
        if word == "false" { return .bool(false) }
        let digits = word.replacingOccurrences(of: "_", with: "")
        for (prefix, radix) in [("0x", 16), ("0o", 8), ("0b", 2)] where digits.hasPrefix(prefix) {
          if let n = Int64(digits.dropFirst(2), radix: radix) { return .number(String(n)) }
        }
        let number = digits.hasPrefix("+") ? String(digits.dropFirst()) : digits
        if number.range(of: "^-?(0|[1-9][0-9]*)(\\.[0-9]+)?([eE][+-]?[0-9]+)?$", options: .regularExpression) != nil { return .number(number) }
        if word.range(of: "^[0-9]{4}-[0-9]{2}-[0-9]{2}|^[0-9]{2}:[0-9]{2}|^[+-]?(inf|nan)$", options: .regularExpression) != nil { return .string(word) }
        throw fail(word.isEmpty ? "a value is missing" : "“\(word.prefix(20))” isn't valid here")
      }
    }
    func build(_ n: Node) -> Value {
      .object(n.keys.map { k in
        switch n.items[k]! {
        case .value(let v): return (k, v)
        case .table(let t): return (k, build(t))
        case .list(let l): return (k, .array(l.map(build)))
        }
      })
    }

    let root = Node()
    var current = root, opened = Set<[String]>()
    while true {
      space(lines: true)
      guard i < c.count else { break }
      if c[i] == "[" {
        let many = ahead("[[")
        i += many ? 2 : 1
        let keys = try path()
        guard ahead(many ? "]]" : "]") else { throw fail("a closing bracket is missing") }
        i += many ? 2 : 1
        var n = root
        for k in keys.dropLast() { n = try child(n, k) }
        let last = keys.last!
        if many {
          let fresh = Node()
          switch n.items[last] {
          case nil: n.keys.append(last); n.items[last] = .list([fresh])
          case .list(let l): n.items[last] = .list(l + [fresh])
          default: throw fail("“\(last)” is already set")
          }
          current = fresh
          opened = opened.filter { !$0.starts(with: keys) }
        } else {
          guard opened.insert(keys).inserted else { throw fail("[\(keys.joined(separator: "."))] appears twice") }
          current = try child(n, last)
        }
      } else { try pair(into: current, 0) }
      space()
      guard i >= c.count || c[i] == "\n" else { throw fail("there is extra text at the end of the line") }
    }
    return build(root)
  }

  static func write(_ v: Value) throws -> String {
    var root = v
    if case .array = v { root = .object([("items", v)]) }
    guard case .object(let top) = root else { throw Failure("TOML needs a name for each value, and this file has none.") }
    func key(_ s: String) -> String { s.range(of: "^[A-Za-z0-9_-]+$", options: .regularExpression) != nil ? s : JSON.quote(s) }
    func inline(_ v: Value) -> String {
      switch v {
      case .string(let s): return JSON.quote(s)
      case .array(let a): return "[" + a.map { $0 == .null ? "\"\"" : inline($0) }.joined(separator: ", ") + "]"
      case .object(let o): return o.isEmpty ? "{}" : "{ " + o.filter { $0.1 != .null }.map { key($0.0) + " = " + inline($0.1) }.joined(separator: ", ") + " }"
      default: return v.text
      }
    }
    func isTable(_ v: Value) -> Bool { if case .object = v { return true } else { return false } }
    func isTableList(_ v: Value) -> Bool { if case .array(let a) = v { return !a.isEmpty && a.allSatisfy(isTable) } else { return false } }
    var out = ""
    func table(_ pairs: [(String, Value)], _ path: String) {
      // TOML has no null, so empty values are left out.
      for (k, v) in pairs where v != .null && !isTable(v) && !isTableList(v) { out += "\(key(k)) = \(inline(v))\n" }
      for (k, v) in pairs {
        let name = path.isEmpty ? key(k) : path + "." + key(k)
        if case .object(let o) = v { out += "\n[\(name)]\n"; table(o, name) }
        else if isTableList(v), case .array(let a) = v { for case .object(let o) in a { out += "\n[[\(name)]]\n"; table(o, name) } }
      }
    }
    table(top, "")
    return out.hasPrefix("\n") ? String(out.dropFirst()) : out
  }
}
