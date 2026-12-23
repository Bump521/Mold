import Foundation

/// Reads Word files into HTML with real headings, lists, tables, links and
/// pictures. The system's own importer flattens all of those.
enum Docx {
  static func html(_ folder: URL, title: String, name: String) throws -> String {
    let word = folder.appendingPathComponent("word")
    guard let doc = try? XML.read(word.appendingPathComponent("document.xml")), let body = XML.all(doc, "body").first else { throw Failure("\(name) is damaged or isn't a Word document.") }

    func value(_ e: XMLElement?, _ key: String = "val") -> String? { e?.attributes?.first { $0.localName == key }?.stringValue }
    func kids(_ e: XMLElement?, _ name: String) -> [XMLElement] { (e?.children ?? []).compactMap { $0 as? XMLElement }.filter { $0.localName == name } }
    func kid(_ e: XMLElement?, _ name: String) -> XMLElement? { kids(e, name).first }

    var links: [String: String] = [:]
    if let rels = try? XML.read(word.appendingPathComponent("_rels/document.xml.rels")) {
      for r in XML.all(rels, "Relationship") { links[value(r, "Id") ?? ""] = value(r, "Target") }
    }
    // Style id → heading level, following "based on".
    var levels: [String: Int] = [:], parents: [String: String] = [:]
    if let styles = try? XML.read(word.appendingPathComponent("styles.xml")) {
      for s in XML.all(styles, "style") {
        let id = value(s, "styleId") ?? "", label = (value(kid(s, "name")) ?? "").lowercased()
        parents[id] = value(kid(s, "basedOn"))
        if label == "title" { levels[id] = 1 }
        else if label.hasPrefix("heading "), let n = Int(label.dropFirst(8)) { levels[id] = min(n, 6) }
        else if let n = value(kid(kid(s, "pPr"), "outlineLvl")).flatMap(Int.init), n < 6 { levels[id] = n + 1 }
      }
    }
    func level(_ style: String?) -> Int? {
      var id = style, hops = 0
      while let s = id, hops < 20 { if let l = levels[s] { return l }; id = parents[s]; hops += 1 }
      return nil
    }
    var ordered: [String: Bool] = [:]  // "numId/level"
    if let numbering = try? XML.read(word.appendingPathComponent("numbering.xml")) {
      var abstract: [String: [String: Bool]] = [:]
      for a in XML.all(numbering, "abstractNum") {
        for l in kids(a, "lvl") { abstract[value(a, "abstractNumId") ?? "", default: [:]][value(l, "ilvl") ?? "0"] = value(kid(l, "numFmt")) != "bullet" }
      }
      for n in XML.all(numbering, "num") {
        for (l, o) in abstract[value(kid(n, "abstractNumId")) ?? ""] ?? [:] { ordered["\(value(n, "numId") ?? "")/\(l)"] = o }
      }
    }

    func on(_ p: XMLElement?, _ tag: String) -> Bool { kid(p, tag).map { !["0", "false", "none"].contains(value($0) ?? "1") } ?? false }

    func picture(_ e: XMLElement) -> String {
      guard let blip = XML.all(e, "blip").first, let path = value(blip, "embed").flatMap({ links[$0] }), let file = Documents.inside(folder, "word/" + path), let data = try? Data(contentsOf: file) else { return "" }
      let kind = file.pathExtension.lowercased()
      guard ["png", "jpg", "jpeg", "gif", "webp", "svg"].contains(kind) else { return "" }
      return "<img src=\"data:image/\(kind == "jpg" ? "jpeg" : kind == "svg" ? "svg+xml" : kind);base64,\(data.base64EncodedString())\" alt=\"\(Documents.escape(value(XML.all(e, "docPr").first, "descr") ?? ""))\"/>"
    }

    func runs(_ e: XMLElement, plain: Bool) -> String {
      var out = "", field = 0, hidden = false
      for case let c as XMLElement in e.children ?? [] {
        switch c.localName ?? "" {
        case "r":
          if let mark = value(kid(c, "fldChar"), "fldCharType") {
            // A field stores its code first, then the visible result.
            if mark == "begin" { field += 1; hidden = true } else if mark == "separate" { hidden = false } else { field = max(0, field - 1); hidden = false }
            continue
          }
          if hidden { continue }
          var text = ""
          for case let t as XMLElement in c.children ?? [] {
            switch t.localName ?? "" {
            case "t": text += Documents.escape(t.stringValue ?? "")
            case "tab": text += " "
            case "br", "cr": text += "<br/>"
            case "noBreakHyphen": text += "-"
            case "drawing": text += picture(t)
            default: break
            }
          }
          if text.isEmpty { continue }
          let p = kid(c, "rPr")
          if on(p, "strike") { text = "<del>\(text)</del>" }
          if value(kid(p, "vertAlign")) == "superscript" { text = "<sup>\(text)</sup>" }
          if value(kid(p, "vertAlign")) == "subscript" { text = "<sub>\(text)</sub>" }
          if on(p, "i") { text = "<em>\(text)</em>" }
          if on(p, "b"), !plain { text = "<strong>\(text)</strong>" }
          out += text
        case "hyperlink":
          let inner = runs(c, plain: plain)
          if let to = value(c, "id").flatMap({ links[$0] }), !to.lowercased().hasPrefix("javascript:") { out += "<a href=\"\(Documents.escape(to))\">\(inner)</a>" } else { out += inner }
        case "ins", "smartTag", "fldSimple": out += runs(c, plain: plain)
        case "sdt": if let s = kid(c, "sdtContent") { out += runs(s, plain: plain) }
        default: break  // deleted text (w:del) stays out
        }
      }
      return out.replacingOccurrences(of: "</strong><strong>", with: "").replacingOccurrences(of: "</em><em>", with: "")
    }

    func blocks(_ e: XMLElement) -> String {
      var out = "", open: [String] = []
      func close(to depth: Int) { while open.count > depth { out += "</li></\(open.removeLast())>\n" } }
      for case let c as XMLElement in e.children ?? [] {
        switch c.localName ?? "" {
        case "p":
          let p = kid(c, "pPr"), heading = level(value(kid(p, "pStyle")))
          let text = runs(c, plain: heading != nil), list = kid(p, "numPr")
          if heading == nil, let id = value(kid(list, "numId")), id != "0", !text.isEmpty {
            let depth = min(Int(value(kid(list, "ilvl")) ?? "0") ?? 0, 8), tag = ordered["\(id)/\(depth)"] == true ? "ol" : "ul"
            close(to: depth + 1)
            if open.count == depth + 1 {
              if open.last == tag { out += "</li>\n<li>" } else { close(to: depth) }
            }
            while open.count < depth + 1 { out += "<\(tag)>\n<li>"; open.append(tag) }
            out += text
            continue
          }
          close(to: 0)
          if text.isEmpty { continue }
          out += heading.map { "<h\($0)>\(text)</h\($0)>\n" } ?? "<p>\(text)</p>\n"
        case "tbl":
          close(to: 0)
          out += "<table border=\"1\">\n" + kids(c, "tr").map { r in
            "<tr>" + kids(r, "tc").map { cell in
              let span = value(kid(kid(cell, "tcPr"), "gridSpan")).flatMap(Int.init).map { $0 > 1 ? " colspan=\"\($0)\"" : "" } ?? ""
              return "<td\(span)>\(blocks(cell).trimmingCharacters(in: .newlines))</td>"
            }.joined() + "</tr>\n"
          }.joined() + "</table>\n"
        case "sdt": if let s = kid(c, "sdtContent") { close(to: 0); out += blocks(s) }
        default: break
        }
      }
      close(to: 0)
      return out
    }
    return Documents.page(blocks(body), title: title)
  }
}
