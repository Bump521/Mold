import Foundation
import ImageIO
import Testing
@testable import MoldEngine

struct EngineTests {
  let folder: URL
  init() throws {
    folder = FileManager.default.temporaryDirectory.appendingPathComponent("mold-tests-" + UUID().uuidString)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
  }

  func file(_ name: String, _ text: String) throws -> URL {
    let url = folder.appendingPathComponent(name)
    try text.write(to: url, atomically: true, encoding: .utf8)
    return url
  }
  func convert(_ files: [URL], _ target: String, _ options: Options = Options()) async -> (outputs: [URL], errors: [String]) {
    var outputs: [URL] = [], errors: [String] = []
    for await event in Mold.convert(files, to: target, into: folder.appendingPathComponent("out"), options: options) {
      if case .finished(_, let o) = event { outputs += o }
      if case .failed(_, let m) = event { errors.append(m) }
    }
    return (outputs, errors)
  }

  @Test func csvKeepsCodesAndDigits() async throws {
    let r = await convert([try file("a.csv", "zip,price\n00123,1.50\n\"x,\"\"y\"\"\",\n")], "json")
    let json = try JSON.parse(String(contentsOf: r.outputs[0], encoding: .utf8))
    #expect(JSON.write(json, pretty: false) == #"[{"zip":"00123","price":1.50},{"zip":"x,\"y\"","price":null}]"#)
  }

  @Test(arguments: ["yaml", "toml", "json", "ndjson"]) func dataSurvivesARoundTrip(_ format: String) async throws {
    let text = #"{"items":[{"a":1,"s":"yes","t":"1.0","n":{"deep":[true,"é\n#"]}},{"a":2.5,"s":"- x: y","t":"","n":{}}]}"#
    let there = await convert([try file("d.json", text)], format)
    if format == "json" { #expect(!there.errors.isEmpty); return }  // same format is refused
    let value: Value
    let written = try String(contentsOf: there.outputs[0], encoding: .utf8)
    switch format {
    case "yaml": value = try YAML.parse(written)
    case "toml": value = try TOML.parse(written)
    default: value = try JSON.parse(written)
    }
    #expect(value == (try JSON.parse(text)))
  }

  @Test func excelRoundTrip() async throws {
    let there = await convert([try file("t.csv", "a,b\n007,2\n\"<&>\",\n")], "xlsx")
    let back = await convert(there.outputs, "csv")
    #expect(try String(contentsOf: back.outputs[0], encoding: .utf8) == "a,b\n007,2\n<&>,\n")
  }

  @Test func webPIsLossless() throws {
    for (w, h) in [(1, 1), (3, 700), (333, 57)] {
      let c = try Images.canvas(w, h)
      for i in 0..<60 {
        c.setFillColor(red: Double(i * 37 % 255) / 255, green: Double(i * 91 % 255) / 255, blue: Double(i * 13 % 255) / 255, alpha: 1)
        c.fill(CGRect(x: i * 17 % w, y: i * 29 % h, width: 40, height: 23))
      }
      let image = c.makeImage()!, data = try WebP.encode(image)
      let back = CGImageSourceCreateImageAtIndex(CGImageSourceCreateWithData(data as CFData, nil)!, 0, nil)!
      let d = try Images.canvas(w, h)
      d.draw(back, in: CGRect(x: 0, y: 0, width: w, height: h))
      #expect(memcmp(c.data!, d.data!, c.bytesPerRow * h) == 0)
    }
  }

  @Test func neverOverwritesAndLeavesNoLitter() async throws {
    let source = try file("n.md", "# Hi\n\n- a\n  - b\n")
    let first = await convert([source], "html"), second = await convert([source], "html")
    #expect(first.outputs[0].lastPathComponent == "n.html" && second.outputs[0].lastPathComponent == "n 2.html")
    let bad = await convert([try file("bad.pdf", "%PDF nonsense")], "txt")
    #expect(bad.errors.count == 1)
    #expect(try FileManager.default.contentsOfDirectory(atPath: folder.appendingPathComponent("out").path).count == 2)
  }

  @Test func looseFilesShareOneArchive() async throws {
    let r = await convert([try file("a.txt", "1"), try file("b.txt", "2")], "zip")
    #expect(r.outputs.map(\.lastPathComponent) == ["Archive.zip"])
    #expect(await convert(r.outputs, "folder").errors.isEmpty)
  }

  @Test func targetsAreSharedAndSkipTheOwnFormat() throws {
    let a = try file("a.csv", "x\n1\n"), b = try file("b.json", "[]")
    let ids = Mold.targets(for: [a, b]).map(\.id)
    #expect(ids.contains("yaml") && !ids.contains("csv") && !ids.contains("json"))
    #expect(Mold.targets(for: [folder.appendingPathComponent("missing.xyz")]).allSatisfy { $0.group == .archive })
  }

  @Test func markdownBothWays() throws {
    let html = Documents.page(Markdown.toHTML("## T\n\n1. a\n2. **b** [l](http://x.y)\n"), title: "")
    #expect(html.contains("<ol>\n<li>a</li>\n<li><strong>b</strong> <a href=\"http://x.y\">l</a></li>"))
    #expect(try Markdown.fromHTML(html) == "## T\n\n1. a\n2. **b** [l](http://x.y)\n")
  }
}
