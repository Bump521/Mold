import Foundation
import SQLite3

/// One value from any data format. Numbers keep their original digits and
/// objects keep their order.
indirect enum Value: Equatable {
  case null, bool(Bool), number(String), string(String), array([Value]), object([(String, Value)])

  static func == (a: Value, b: Value) -> Bool { JSON.write(a, pretty: false) == JSON.write(b, pretty: false) }

  /// Text from a format without types. Things like "007" and "1e5" stay text.
  static func guess(_ s: String) -> Value {
    if s.isEmpty { return .null }
    if s == "true" { return .bool(true) }
    if s == "false" { return .bool(false) }
    return isPlainNumber(s) ? .number(s) : .string(s)
  }
  static func isPlainNumber(_ s: String) -> Bool {
    var u = Array(s.utf8)
    if u.first == 45 { u.removeFirst() }
    guard let f = u.first, f >= 48, f <= 57, u.count <= 17, u.last != 46 else { return false }
    if f == 48, u.count > 1, u[1] != 46 { return false }
    var dots = 0
    for c in u { if c == 46 { dots += 1 } else if c < 48 || c > 57 { return false } }
    return dots <= 1
  }
  /// How the value looks in a cell.
  var text: String {
    switch self {
    case .null: return ""
    case .bool(let b): return b ? "true" : "false"
    case .number(let n): return n
    case .string(let s): return s
    default: return JSON.write(self, pretty: false)
    }
  }
}

struct Sheet { var name: String; var header: [String]; var rows: [[Value]] }

enum Tables {
  static func convert(_ s: Source, to target: String, job: Job) throws -> [Output] {
    let tabular: Set<String> = ["csv", "tsv", "xlsx", "html", "md", "pdf"]
    let sheets = try readSheets(s, job)
    try job.check()
    if tabular.contains(target) {
      let list = try sheets ?? self.sheets(of: read(s, job), named: s.stem)
      if target == "xlsx" {
        let out = job.temp("xlsx")
        try XLSX.write(list).write(to: out)
        return [Output(file: out, stem: s.stem, ext: "xlsx")]
      }
      if target == "csv" || target == "tsv" {
        return try list.map { sheet in
          let out = job.temp(target)
          try CSV.write(sheet, separator: target == "csv" ? "," : "\t").write(to: out, atomically: true, encoding: .utf8)
          return Output(file: out, stem: list.count > 1 ? "\(s.stem) - \(sheet.name)" : s.stem, ext: target)
        }
      }
      let out = job.temp(target)
      let html = Documents.page(list.map { sheet in
        (list.count > 1 ? "<h2>\(Documents.escape(sheet.name))</h2>\n" : "") + "<table border=\"1\">\n<tr>" + sheet.header.map { "<th>\(Documents.escape($0))</th>" }.joined() + "</tr>\n"
          + sheet.rows.map { "<tr>" + $0.map { "<td>\(Documents.escape($0.text))</td>" }.joined() + "</tr>" }.joined(separator: "\n") + "\n</table>"
      }.joined(separator: "\n"), title: s.stem)
      switch target {
      case "html": try html.write(to: out, atomically: true, encoding: .utf8)
      case "pdf": try Documents.writePDF(html: html, s, to: out, job: job)
      default:
        func cell(_ s: String) -> String { s.replacingOccurrences(of: "|", with: "\\|").replacingOccurrences(of: "\n", with: "<br>") }
        try (list.map { (list.count > 1 ? "## \($0.name)\n\n" : "") + Markdown.table([$0.header.map(cell)] + $0.rows.map { $0.map { cell($0.text) } }) }.joined(separator: "\n\n") + "\n").write(to: out, atomically: true, encoding: .utf8)
      }
      return [Output(file: out, stem: s.stem, ext: target)]
    }

    let value: Value
    if let sheets {
      let tables = sheets.map { sheet in
        Value.array(sheet.rows.map { row in .object(zip(sheet.header, row).map { ($0, $1) }) })
      }
      value = tables.count == 1 ? tables[0] : .object(zip(sheets, tables).map { ($0.name, $1) })
    } else { value = try read(s, job) }
    let out = job.temp(target)
    switch target {
    case "json": try JSON.write(value, pretty: true).appending("\n").write(to: out, atomically: true, encoding: .utf8)
    case "ndjson":
      var rows = [value]
      if case .array(let list) = value { rows = list }
      try rows.map { JSON.write($0, pretty: false) + "\n" }.joined().write(to: out, atomically: true, encoding: .utf8)
    case "yaml": try YAML.write(value).write(to: out, atomically: true, encoding: .utf8)
    case "toml": try TOML.write(value).write(to: out, atomically: true, encoding: .utf8)
    case "xml": try XMLData.write(value).write(to: out, atomically: true, encoding: .utf8)
    case "plist": try Plist.write(value).write(to: out)
    case "msgpack", "cbor":
      let json = job.temp("json")
      try JSON.write(value, pretty: false).write(to: json, atomically: true, encoding: .utf8)
      try Rust.run(target, json, out, name: s.name, job)
    default: throw Failure("Mold can't save data as “\(target)”.")
    }
    return [Output(file: out, stem: s.stem, ext: target)]
  }

  private static func read(_ s: Source, _ job: Job) throws -> Value {
    do {
      switch s.format {
      case "json": return try JSON.parse(TextFile.read(s.url))
      case "ndjson": return .array(try TextFile.read(s.url).split(separator: "\n", omittingEmptySubsequences: false).enumerated().filter { !$1.allSatisfy(\.isWhitespace) }.map { try JSON.parse(String($1), line: $0 + 1) })
      case "yaml":
        do { return try YAML.parse(TextFile.read(s.url)) } catch {
          // Anchors, tags and multiple documents need the full parser.
          guard Rust.available else { throw error }
          return try Rust.json("yaml", s, job)
        }
      case "msgpack", "cbor": return try Rust.json("un" + s.format, s, job)
      case "toml": return try TOML.parse(TextFile.read(s.url))
      case "xml": return try XMLData.parse(Data(contentsOf: s.url))
      case "plist": return try Plist.parse(Data(contentsOf: s.url))
      default: throw Failure("Mold doesn't support this kind of data.")
      }
    } catch let error as Failure {
      if error.message.hasPrefix(s.name) { throw error }
      throw Failure("\(s.name) couldn't be read. \(error.message)")
    }
  }

  private static func readSheets(_ s: Source, _ job: Job) throws -> [Sheet]? {
    switch s.format {
    case "csv", "tsv":
      let text = try TextFile.read(s.url)
      return [sheet(CSV.parse(text, separator: s.format == "tsv" ? "\t" : CSV.separator(of: text)).map { $0.map(Value.guess) }, s.stem)]
    case "xlsx": return try XLSX.read(Documents.unzip(s, job), name: s.name).map { sheet($0.1, $0.0) }
    case "sqlite": return try sqlite(s)
    case "xls", "xlsb", "ods":
      guard case .array(let list) = try Rust.json("sheets", s, job), !list.isEmpty else { throw Failure("\(s.name) is empty.") }
      return list.compactMap { item in
        guard case .object(let o) = item, case .array(let rows)? = o.last?.1 else { return nil }
        return sheet(rows.map { if case .array(let r) = $0 { return r } else { return [] } }, o[0].1.text)
      }
    default: return nil
    }
  }

  /// Treats the first row as the header.
  private static func sheet(_ grid: [[Value]], _ name: String) -> Sheet {
    let width = grid.map(\.count).max() ?? 0
    var seen = Set<String>()
    let header = (0..<width).map { i -> String in
      var title = grid[0].count > i ? grid[0][i].text : ""
      if title.isEmpty { title = "column \(i + 1)" }
      let base = title
      var n = 2
      while !seen.insert(title).inserted { title = "\(base) \(n)"; n += 1 }
      return title
    }
    return Sheet(name: name, header: header, rows: grid.dropFirst().map { $0 + [Value](repeating: .null, count: width - $0.count) })
  }

  /// Lays nested data out as rows: a list of objects becomes a table.
  private static func sheets(of value: Value, named name: String) -> [Sheet] {
    var rows: [Value]
    switch value {
    case .array(let list): rows = list
    case .object(let pairs):
      let tables = pairs.filter { if case .array(let l) = $0.1, !l.isEmpty { return l.allSatisfy { if case .object = $0 { return true } else { return false } } } else { return false } }
      if !tables.isEmpty, tables.count == pairs.count { return tables.flatMap { sheets(of: $0.1, named: $0.0) } }
      rows = [value]
    default: rows = [value]
    }
    if !rows.isEmpty, rows.allSatisfy({ if case .array = $0 { return true } else { return false } }) {
      return [sheet(rows.map { if case .array(let r) = $0 { return r } else { return [] } }, name)]
    }
    var header: [String] = [], index: [String: Int] = [:]
    let flat = rows.map { row -> [(String, Value)] in
      if case .object = row { return flatten(row, "") }
      return [("value", row)]
    }
    for row in flat { for (k, _) in row where index[k] == nil { index[k] = header.count; header.append(k) } }
    return [Sheet(name: name, header: header, rows: flat.map { row in
      var cells = [Value](repeating: .null, count: header.count)
      for (k, v) in row { cells[index[k]!] = v }
      return cells
    })]
  }

  private static func flatten(_ v: Value, _ prefix: String) -> [(String, Value)] {
    guard case .object(let pairs) = v, !pairs.isEmpty else { return [(prefix, v)] }
    return pairs.flatMap { flatten($0.1, prefix.isEmpty ? $0.0 : prefix + "." + $0.0) }
  }

  private static func sqlite(_ s: Source) throws -> [Sheet] {
    var db: OpaquePointer?
    let damaged = Failure("\(s.name) is damaged or isn't an SQLite database.")
    // immutable: never create journal files next to the original.
    var path = s.url.path.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? s.url.path
    path = path.replacingOccurrences(of: "?", with: "%3f").replacingOccurrences(of: "#", with: "%23")
    let live = FileManager.default.fileExists(atPath: s.url.path + "-wal")
    defer { sqlite3_close(db) }
    guard sqlite3_open_v2("file:\(path)?" + (live ? "mode=ro" : "immutable=1"), &db, SQLITE_OPEN_READONLY | SQLITE_OPEN_URI, nil) == SQLITE_OK else { throw damaged }
    func query(_ sql: String) throws -> Sheet {
      var q: OpaquePointer?
      guard sqlite3_prepare_v2(db, sql, -1, &q, nil) == SQLITE_OK else { throw damaged }
      defer { sqlite3_finalize(q) }
      let n = sqlite3_column_count(q)
      var sheet = Sheet(name: "", header: (0..<n).map { String(cString: sqlite3_column_name(q, $0)) }, rows: [])
      var status = sqlite3_step(q)
      while status == SQLITE_ROW {
        sheet.rows.append((0..<n).map { i in
          switch sqlite3_column_type(q, i) {
          case SQLITE_NULL: return .null
          case SQLITE_INTEGER: return .number(String(sqlite3_column_int64(q, i)))
          case SQLITE_FLOAT: let d = sqlite3_column_double(q, i); return d.isFinite ? .number("\(d)") : .null
          case SQLITE_BLOB:
            guard let p = sqlite3_column_blob(q, i) else { return .string("") }
            return .string(Data(bytes: p, count: Int(sqlite3_column_bytes(q, i))).base64EncodedString())
          default: return .string(String(cString: sqlite3_column_text(q, i)))
          }
        })
        status = sqlite3_step(q)
      }
      guard status == SQLITE_DONE else { throw damaged }
      return sheet
    }
    let names = try query("SELECT name FROM sqlite_master WHERE type='table' AND name NOT LIKE 'sqlite_%' ORDER BY name").rows.map { $0[0].text }
    guard !names.isEmpty else { throw Failure("\(s.name) has no tables in it.") }
    return try names.map { name in
      var sheet = try query("SELECT * FROM \"" + name.replacingOccurrences(of: "\"", with: "\"\"") + "\"")
      sheet.name = name
      return sheet
    }
  }
}

enum CSV {
  static func separator(of text: String) -> Character {
    let line = text.prefix { $0 != "\n" }
    return [",", ";", "\t", "|"].max { a, b in line.filter { $0 == a }.count < line.filter { $0 == b }.count || (line.filter { $0 == a }.count == line.filter { $0 == b }.count && b == ",") }!
  }

  static func parse(_ text: String, separator: Character) -> [[String]] {
    let sep = separator.asciiValue!
    var rows: [[String]] = [], row: [String] = [], field: [UInt8] = [], quoted = false, wasQuoted = false
    let u = Array(text.utf8)
    var i = 0
    func endField() { row.append(String(decoding: field, as: UTF8.self)); field.removeAll(keepingCapacity: true); wasQuoted = false }
    func endRow() { if !(row.isEmpty && field.isEmpty && !wasQuoted) { endField(); rows.append(row) }; row = [] }
    while i < u.count {
      let c = u[i]
      if quoted {
        if c == 34 { if i + 1 < u.count, u[i + 1] == 34 { field.append(34); i += 1 } else { quoted = false } } else { field.append(c) }
      } else if c == 34, field.isEmpty { quoted = true; wasQuoted = true }
      else if c == sep { endField() }
      else if c == 10 { endRow() }
      else { field.append(c) }
      i += 1
    }
    endRow()
    return rows
  }

  static func write(_ s: Sheet, separator: String) -> String {
    func cell(_ t: String) -> String {
      let special = t.utf8.contains { $0 == 34 || $0 == 10 || $0 == 13 || $0 == separator.utf8.first! } || t.hasPrefix(" ") || t.hasSuffix(" ")
      return special ? "\"" + t.replacingOccurrences(of: "\"", with: "\"\"") + "\"" : t
    }
    return ([s.header.map(cell)] + s.rows.map { $0.map { cell($0.text) } }).map { $0.joined(separator: separator) + "\n" }.joined()
  }
}

enum JSON {
  /// `line` is where the text starts in its file.
  static func parse(_ text: String, line: Int = 1) throws -> Value {
    let u = Array(text.utf8)
    var i = 0
    func fail(_ why: String) -> Failure { Failure("Check line \(u.prefix(i).filter { $0 == 10 }.count + line): \(why).") }
    func space() { while i < u.count, u[i] == 32 || u[i] == 10 || u[i] == 13 || u[i] == 9 { i += 1 } }
    func string() throws -> String {
      i += 1
      var out: [UInt8] = []
      while i < u.count, u[i] != 34 {
        if u[i] == 92 {
          i += 1
          guard i < u.count else { break }
          switch u[i] {
          case 110: out.append(10)
          case 116: out.append(9)
          case 114: out.append(13)
          case 98: out.append(8)
          case 102: out.append(12)
          case 117:
            func hex() throws -> UInt32 {
              guard i + 4 < u.count, let v = UInt32(String(decoding: u[(i + 1)...(i + 4)], as: UTF8.self), radix: 16) else { throw fail("the code after “\\u” is wrong") }
              i += 4
              return v
            }
            var code = try hex()
            if code >= 0xD800, code < 0xDC00, i + 2 < u.count, u[i + 1] == 92, u[i + 2] == 117 {
              i += 2
              let low = try hex()
              code = low >= 0xDC00 && low < 0xE000 ? 0x10000 + (code - 0xD800) << 10 + (low - 0xDC00) : 0xFFFD
            }
            out.append(contentsOf: String(Character(UnicodeScalar(code) ?? "\u{FFFD}")).utf8)
          case 34, 92, 47: out.append(u[i])
          default: throw fail("the character after a backslash is wrong")
          }
        } else { out.append(u[i]) }
        i += 1
      }
      guard i < u.count else { throw fail("a quotation mark is missing") }
      i += 1
      return String(decoding: out, as: UTF8.self)
    }
    func value(_ depth: Int) throws -> Value {
      guard depth < 512 else { throw fail("there are too many levels") }
      space()
      guard i < u.count else { throw fail("the file ends too early") }
      switch u[i] {
      case 34: return .string(try string())
      case 123:
        i += 1
        var pairs: [(String, Value)] = []
        space()
        if i < u.count, u[i] == 125 { i += 1; return .object([]) }
        while true {
          space()
          guard i < u.count, u[i] == 34 else { throw fail("a name in quotation marks is missing") }
          let key = try string()
          space()
          guard i < u.count, u[i] == 58 else { throw fail("a colon is missing") }
          i += 1
          pairs.append((key, try value(depth + 1)))
          space()
          guard i < u.count else { throw fail("the file ends too early") }
          i += 1
          if u[i - 1] == 125 { return .object(pairs) }
          guard u[i - 1] == 44 else { throw fail("a comma is missing") }
        }
      case 91:
        i += 1
        var list: [Value] = []
        space()
        if i < u.count, u[i] == 93 { i += 1; return .array([]) }
        while true {
          list.append(try value(depth + 1))
          space()
          guard i < u.count else { throw fail("the file ends too early") }
          i += 1
          if u[i - 1] == 93 { return .array(list) }
          guard u[i - 1] == 44 else { throw fail("a comma is missing") }
        }
      default:
        let start = i
        while i < u.count, ![44, 93, 125, 32, 10, 13, 9].contains(u[i]) { i += 1 }
        let word = String(decoding: u[start..<i], as: UTF8.self)
        switch word {
        case "null": return .null
        case "true": return .bool(true)
        case "false": return .bool(false)
        default:
          guard word.range(of: "^-?(0|[1-9][0-9]*)(\\.[0-9]+)?([eE][+-]?[0-9]+)?$", options: .regularExpression) != nil else { throw fail(word.isEmpty ? "a value is missing" : "“\(word.prefix(20))” isn't valid here") }
          return .number(word)
        }
      }
    }
    let v = try value(0)
    space()
    guard i == u.count else { throw fail("there is extra text after the end") }
    return v
  }

  static func write(_ v: Value, pretty: Bool) -> String {
    var out = ""
    func go(_ v: Value, _ indent: Int) {
      func line(_ n: Int) { if pretty { out += "\n" + String(repeating: "  ", count: n) } }
      switch v {
      case .null: out += "null"
      case .bool(let b): out += b ? "true" : "false"
      case .number(let n): out += n
      case .string(let s): out += quote(s)
      case .array(let list):
        if list.isEmpty { out += "[]"; return }
        out += "["
        for (n, x) in list.enumerated() { if n > 0 { out += "," }; line(indent + 1); go(x, indent + 1) }
        line(indent); out += "]"
      case .object(let pairs):
        if pairs.isEmpty { out += "{}"; return }
        out += "{"
        for (n, p) in pairs.enumerated() { if n > 0 { out += "," }; line(indent + 1); out += quote(p.0) + (pretty ? ": " : ":"); go(p.1, indent + 1) }
        line(indent); out += "}"
      }
    }
    go(v, 0)
    return out
  }

  static func quote(_ s: String) -> String {
    var out = "\""
    for c in s.unicodeScalars {
      switch c {
      case "\"": out += "\\\""
      case "\\": out += "\\\\"
      case "\n": out += "\\n"
      case "\r": out += "\\r"
      case "\t": out += "\\t"
      default: if c.value < 32 || c.value == 127 { out += String(format: "\\u%04x", c.value) } else { out.unicodeScalars.append(c) }
      }
    }
    return out + "\""
  }
}

enum Plist {
  static func parse(_ data: Data) throws -> Value {
    guard let root = try? PropertyListSerialization.propertyList(from: data, format: nil) else { throw Failure("It isn't a valid property list.") }
    func go(_ x: Any) -> Value {
      switch x {
      case let d as [String: Any]: return .object(d.keys.sorted().map { ($0, go(d[$0]!)) })
      case let a as [Any]: return .array(a.map(go))
      case let s as String: return .string(s)
      case let d as Date: return .string(ISO8601DateFormatter().string(from: d))
      case let d as Data: return .string(d.base64EncodedString())
      case let n as NSNumber: return CFGetTypeID(n) == CFBooleanGetTypeID() ? .bool(n.boolValue) : n.doubleValue.isFinite ? .number(n.stringValue) : .null
      default: return .string("\(x)")
      }
    }
    return go(root)
  }
  static func write(_ v: Value) throws -> Data {
    func go(_ v: Value) -> Any? {
      switch v {
      case .null: return nil  // property lists have no null
      case .bool(let b): return b
      case .number(let n): return Int64(n).map { NSNumber(value: $0) } ?? NSNumber(value: Double(n) ?? 0)
      case .string(let s): return s
      case .array(let a): return a.map { go($0) ?? "" }
      case .object(let o): return Dictionary(o.compactMap { p in go(p.1).map { (p.0, $0) } }, uniquingKeysWith: { $1 })
      }
    }
    return try PropertyListSerialization.data(fromPropertyList: go(v) ?? [String: Any](), format: .xml, options: 0)
  }
}

enum XMLData {
  static func parse(_ data: Data) throws -> Value {
    guard let doc = try? XML.read(data), let root = doc.rootElement() else { throw Failure("It isn't valid XML.") }
    func go(_ e: XMLElement) -> Value {
      var pairs: [(String, Value)] = (e.attributes ?? []).map { ("@" + ($0.name ?? ""), Value.guess($0.stringValue ?? "")) }
      var text = "", index: [String: Int] = [:]
      for child in e.children ?? [] {
        if let c = child as? XMLElement {
          let name = c.name ?? "", v = go(c)
          if let at = index[name] {
            // The second element with a name turns the entry into a list.
            if repeated.contains(ObjectIdentifier(e).hashValue ^ name.hashValue), case .array(let l) = pairs[at].1 { pairs[at].1 = .array(l + [v]) }
            else { pairs[at].1 = .array([pairs[at].1, v]); repeated.insert(ObjectIdentifier(e).hashValue ^ name.hashValue) }
          } else { index[name] = pairs.count; pairs.append((name, v)) }
        } else if child.kind == .text { text += child.stringValue ?? "" }
      }
      text = text.trimmingCharacters(in: .whitespacesAndNewlines)
      if pairs.isEmpty { return Value.guess(text) }
      if !text.isEmpty { pairs.append(("#text", Value.guess(text))) }
      return .object(pairs)
    }
    var repeated = Set<Int>()
    return .object([(root.name ?? "root", go(root))])
  }

  static func write(_ v: Value) throws -> String {
    func name(_ s: String) -> String {
      var n = s.replacingOccurrences(of: "[^\\p{L}\\p{N}_.:-]", with: "_", options: .regularExpression)
      if n.isEmpty || n.range(of: "^[\\p{L}_]", options: .regularExpression) == nil { n = "_" + n }
      return n
    }
    func clean(_ s: String) -> String { Documents.escape(String(String.UnicodeScalarView(s.unicodeScalars.filter { $0.value >= 32 || $0 == "\n" || $0 == "\t" }))) }
    var out = "<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n"
    func go(_ tag: String, _ v: Value, _ depth: Int) {
      let pad = String(repeating: "  ", count: depth)
      switch v {
      case .array(let list): list.isEmpty ? (out += "\(pad)<\(tag)/>\n") : list.forEach { x in
        if case .array = x { out += "\(pad)<\(tag)>\n"; go("item", x, depth + 1); out += "\(pad)</\(tag)>\n" } else { go(tag, x, depth) }
      }
      case .object(let pairs):
        let attributes = pairs.filter { $0.0.hasPrefix("@") }.map { " \(name(String($0.0.dropFirst())))=\"\(clean($0.1.text))\"" }.joined()
        let rest = pairs.filter { !$0.0.hasPrefix("@") }
        if rest.isEmpty { out += "\(pad)<\(tag)\(attributes)/>\n"; return }
        if rest.count == 1, rest[0].0 == "#text" { out += "\(pad)<\(tag)\(attributes)>\(clean(rest[0].1.text))</\(tag)>\n"; return }
        out += "\(pad)<\(tag)\(attributes)>\n"
        for (k, x) in rest { if k == "#text" { out += pad + "  " + clean(x.text) + "\n" } else { go(name(k), x, depth + 1) } }
        out += "\(pad)</\(tag)>\n"
      default: out += v.text.isEmpty ? "\(pad)<\(tag)/>\n" : "\(pad)<\(tag)>\(clean(v.text))</\(tag)>\n"
      }
    }
    if case .object(let pairs) = v, pairs.count == 1, !pairs[0].0.hasPrefix("@"), pairs[0].0 != "#text" {
      if case .array = pairs[0].1 {} else { go(name(pairs[0].0), pairs[0].1, 0); return out }
    }
    if case .array = v { out += "<root>\n"; go("item", v, 1); out += "</root>\n" } else { go("root", v, 0) }
    return out
  }
}

enum XLSX {
  /// Every sheet as (name, grid).
  static func read(_ folder: URL, name: String) throws -> [(String, [[Value]])] {
    let damaged = Failure("\(name) is damaged or isn't an Excel workbook.")
    let xl = folder.appendingPathComponent("xl")
    guard let book = try? XML.read(xl.appendingPathComponent("workbook.xml")), let rels = try? XML.read(xl.appendingPathComponent("_rels/workbook.xml.rels")) else { throw damaged }
    var paths: [String: String] = [:]
    for r in XML.all(rels, "Relationship") { paths[r.attribute(forName: "Id")?.stringValue ?? ""] = r.attribute(forName: "Target")?.stringValue }
    let shared = (try? XML.read(xl.appendingPathComponent("sharedStrings.xml"))).map { XML.all($0, "si").map(text) } ?? []
    let dates = (try? XML.read(xl.appendingPathComponent("styles.xml"))).map(dateStyles) ?? []
    let since1904 = ["1", "true"].contains(XML.all(book, "workbookPr").first?.attribute(forName: "date1904")?.stringValue ?? "")
    var result: [(String, [[Value]])] = []
    for sheet in XML.all(book, "sheet") {
      guard let id = sheet.attributes?.first(where: { $0.localName == "id" })?.stringValue, let path = paths[id] else { continue }
      let file = path.hasPrefix("/") ? Documents.inside(folder, String(path.dropFirst())) : Documents.inside(xl, path)
      guard let file, let parser = XMLParser(contentsOf: file) else { throw damaged }
      let reader = SheetReader(shared: shared, dates: dates, since1904: since1904)
      parser.delegate = reader
      guard parser.parse() else { throw damaged }
      while let last = reader.grid.last, last.allSatisfy({ $0 == .null }) { reader.grid.removeLast() }
      if !reader.grid.isEmpty { result.append((sheet.attribute(forName: "name")?.stringValue ?? "Sheet", reader.grid)) }
    }
    guard !result.isEmpty else { throw Failure("\(name) is empty.") }
    return result
  }

  private static func text(_ e: XMLElement) -> String {
    // Skip phonetic guides (rPh), which repeat the text.
    (e.children ?? []).compactMap { $0 as? XMLElement }.filter { $0.localName != "rPh" }
      .map { $0.localName == "t" ? $0.stringValue ?? "" : text($0) }.joined()
  }

  private static func dateStyles(_ styles: XMLDocument) -> [Bool] {
    var custom: [Int: String] = [:]
    for f in XML.all(styles, "numFmt") { custom[Int(f.attribute(forName: "numFmtId")?.stringValue ?? "") ?? -1] = f.attribute(forName: "formatCode")?.stringValue }
    guard let cells = XML.all(styles, "cellXfs").first else { return [] }
    return XML.all(cells, "xf").map { xf in
      let id = Int(xf.attribute(forName: "numFmtId")?.stringValue ?? "") ?? 0
      if (14...22).contains(id) || (45...47).contains(id) { return true }
      let code = custom[id]?.replacingOccurrences(of: "\"[^\"]*\"|\\[[^\\]]*\\]|\\\\.", with: "", options: .regularExpression).lowercased() ?? ""
      return code != "general" && code.contains { "ymdhs".contains($0) }
    }
  }

  private final class SheetReader: NSObject, XMLParserDelegate {
    let shared: [String], dates: [Bool], since1904: Bool
    var grid: [[Value]] = []
    private var type = "", style = 0, column = 0, buffer = "", inValue = false
    init(shared: [String], dates: [Bool], since1904: Bool) { self.shared = shared; self.dates = dates; self.since1904 = since1904 }

    private func local(_ s: String) -> String { s.split(separator: ":").last.map(String.init) ?? s }

    func parser(_ p: XMLParser, didStartElement e: String, namespaceURI: String?, qualifiedName: String?, attributes a: [String: String]) {
      switch local(e) {
      case "row":
        // Blank rows are left out of the file; put them back (within reason).
        if let r = Int(a["r"] ?? ""), r > grid.count + 1, r - grid.count < 10000 { grid += [[Value]](repeating: [], count: r - grid.count - 1) }
        grid.append([])
        column = 0
      case "c":
        type = a["t"] ?? ""; style = Int(a["s"] ?? "") ?? 0; buffer = ""
        let letters = (a["r"] ?? "").unicodeScalars.prefix { $0.value >= 65 && $0.value <= 90 }
        column = letters.isEmpty ? column + 1 : letters.reduce(0) { min($0 * 26 + Int($1.value) - 64, 16384) }
      case "v", "t": inValue = true
      default: break
      }
    }
    func parser(_ p: XMLParser, foundCharacters s: String) { if inValue { buffer += s } }
    func parser(_ p: XMLParser, didEndElement e: String, namespaceURI: String?, qualifiedName: String?) {
      switch local(e) {
      case "v", "t": inValue = false
      case "c":
        guard !grid.isEmpty, !buffer.isEmpty else { return }
        let v: Value
        switch type {
        case "s": v = .string(Int(buffer).flatMap { shared.indices.contains($0) ? shared[$0] : nil } ?? "")
        case "b": v = .bool(buffer == "1")
        case "str", "inlineStr", "e", "d": v = .string(buffer)
        default:
          if dates.indices.contains(style), dates[style], let n = Double(buffer) { v = .string(date(n)) }
          // Excel stores 0.1 + 0.2 style noise; print the shortest equal number.
          else if let d = Double(buffer), d.isFinite { v = .number(abs(d) < 1e15 && d == d.rounded() ? String(Int64(d)) : "\(d)") }
          else { v = .string(buffer) }
        }
        let row = grid.count - 1
        if grid[row].count < column { grid[row] += [Value](repeating: .null, count: column - grid[row].count) }
        grid[row][column - 1] = v
      default: break
      }
    }
    private func date(_ n: Double) -> String {
      let seconds = (n * 86400).rounded()
      if n < 1, n >= 0 { let s = Int(seconds); return String(format: "%02d:%02d:%02d", s / 3600, s / 60 % 60, s % 60) }
      let f = DateFormatter()
      f.locale = Locale(identifier: "en_US_POSIX"); f.timeZone = TimeZone(identifier: "UTC")
      f.dateFormat = n == n.rounded() ? "yyyy-MM-dd" : "yyyy-MM-dd HH:mm:ss"
      return f.string(from: Date(timeIntervalSince1970: seconds - Double(since1904 ? 24107 : 25569) * 86400))
    }
  }

  static func write(_ sheets: [Sheet]) throws -> Data {
    let head = "<?xml version=\"1.0\" encoding=\"UTF-8\" standalone=\"yes\"?>\n", main = "http://schemas.openxmlformats.org/spreadsheetml/2006/main"
    let office = "http://schemas.openxmlformats.org/officeDocument/2006/relationships", package = "http://schemas.openxmlformats.org/package/2006"
    func clean(_ s: String) -> String { Documents.escape(String(String.UnicodeScalarView(s.unicodeScalars.filter { $0.value >= 32 || $0 == "\n" || $0 == "\t" }))) }
    var used = Set<String>()
    let names = sheets.map { s -> String in
      var base = String(s.name.replacingOccurrences(of: "[\\\\/?*:\\[\\]']", with: "_", options: .regularExpression).prefix(28))
      if base.isEmpty { base = "Sheet" }
      var name = base, n = 2
      while !used.insert(name.lowercased()).inserted { name = "\(base) \(n)"; n += 1 }
      return name
    }
    var zip = ZipWriter()
    let ids = sheets.indices.map { $0 + 1 }
    try zip.add("[Content_Types].xml", head + "<Types xmlns=\"\(package)/content-types\"><Default Extension=\"rels\" ContentType=\"application/vnd.openxmlformats-package.relationships+xml\"/><Default Extension=\"xml\" ContentType=\"application/xml\"/><Override PartName=\"/xl/workbook.xml\" ContentType=\"application/vnd.openxmlformats-officedocument.spreadsheetml.sheet.main+xml\"/>" + ids.map { "<Override PartName=\"/xl/worksheets/sheet\($0).xml\" ContentType=\"application/vnd.openxmlformats-officedocument.spreadsheetml.worksheet+xml\"/>" }.joined() + "</Types>")
    try zip.add("_rels/.rels", head + "<Relationships xmlns=\"\(package)/relationships\"><Relationship Id=\"rId1\" Type=\"\(office)/officeDocument\" Target=\"xl/workbook.xml\"/></Relationships>")
    try zip.add("xl/workbook.xml", head + "<workbook xmlns=\"\(main)\" xmlns:r=\"\(office)\"><sheets>" + ids.map { "<sheet name=\"\(clean(names[$0 - 1]))\" sheetId=\"\($0)\" r:id=\"rId\($0)\"/>" }.joined() + "</sheets></workbook>")
    try zip.add("xl/_rels/workbook.xml.rels", head + "<Relationships xmlns=\"\(package)/relationships\">" + ids.map { "<Relationship Id=\"rId\($0)\" Type=\"\(office)/worksheet\" Target=\"worksheets/sheet\($0).xml\"/>" }.joined() + "</Relationships>")
    for (n, s) in sheets.enumerated() {
      guard s.rows.count < 1_048_576, s.header.count <= 16384 else { throw Failure("This table is too big for Excel, which stops at 1,048,576 rows and 16,384 columns.") }
      var x = head + "<worksheet xmlns=\"\(main)\"><sheetData>"
      for row in [s.header.map(Value.string)] + s.rows {
        x += "<row>"
        for v in row {
          switch v {
          case .null: x += "<c/>"
          case .bool(let b): x += "<c t=\"b\"><v>\(b ? 1 : 0)</v></c>"
          case .number(let d) where d.utf8.filter({ $0 >= 48 && $0 <= 57 }).count <= 15: x += "<c><v>\(d)</v></c>"
          default: x += "<c t=\"inlineStr\"><is><t xml:space=\"preserve\">\(clean(String(v.text.prefix(32767))))</t></is></c>"
          }
        }
        x += "</row>"
      }
      try zip.add("xl/worksheets/sheet\(n + 1).xml", x + "</sheetData></worksheet>")
    }
    return zip.finish()
  }
}
