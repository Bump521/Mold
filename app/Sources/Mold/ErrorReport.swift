import AppKit
import MoldWheel
import SwiftUI

/// Lists the files that failed and why, in a normal window. There is only ever one.
///
/// To bring the wheel back afterwards, set `onClose` once. It runs each time the window has
/// closed, however that happened, and not when `show` only replaces the list.
@MainActor
enum ErrorReport {
  static var onClose: (() -> Void)?
  /// The window while it is open.
  private(set) static var window: NSWindow?

  static func show(_ failures: [Failure]) {
    guard !failures.isEmpty else { return }
    let window = window ?? makeWindow()
    window.title = title(for: failures.count)
    window.contentViewController = NSHostingController(rootView: ErrorList(failures: failures) { [weak window] in window?.close() })
    window.setContentSize(size(for: failures))
    window.centerOnPointerScreen()
    // Mold has no Dock icon, so its windows open behind the active app unless Mold comes forward.
    NSApp.activate()
    window.makeKeyAndOrderFront(nil)
    window.orderFrontRegardless()
  }

  static func title(for count: Int) -> String {
    count == 1 ? "1 File Wasn't Converted" : "\(count) Files Weren't Converted"
  }

  /// What Copy puts on the clipboard.
  static func text(for failures: [Failure]) -> String {
    failures.map { "\($0.file.lastPathComponent)\n\($0.message)" }.joined(separator: "\n\n")
  }

  private static func makeWindow() -> NSWindow {
    let made = ErrorWindow(contentRect: .zero, styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: true)
    made.isReleasedWhenClosed = false
    made.isRestorable = false
    made.tabbingMode = .disallowed
    // Opens where the person is, also over an app in full screen.
    made.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
    made.contentMinSize = NSSize(width: 340, height: 120)
    made.onClose = {
      window = nil
      onClose?()
    }
    window = made
    return made
  }

  /// Fits a short list exactly. A long one scrolls.
  private static func size(for failures: [Failure]) -> NSSize {
    let width: CGFloat = 460
    let rows = NSHostingController(rootView: ErrorRows(failures: Array(failures.prefix(ErrorRows.short))).frame(width: width))
    let height = rows.sizeThatFits(in: CGSize(width: width, height: .greatestFiniteMagnitude)).height
    return NSSize(width: width, height: min(max(height + ErrorList.barHeight, 120), 480))
  }
}

/// Command-W and Command-C come from the main menu.
private final class ErrorWindow: NSWindow {
  var onClose: (() -> Void)?

  override func close() {
    guard let closed = onClose else { return super.close() }
    onClose = nil
    super.close()
    closed()
  }

  override func sendEvent(_ event: NSEvent) {
    // Selected text would keep Escape for itself.
    if event.type == .keyDown, event.keyCode == 53 { return performClose(nil) }
    super.sendEvent(event)
  }
}

private struct ErrorList: View {
  static let barHeight: CGFloat = 53

  let failures: [Failure]
  let done: () -> Void

  var body: some View {
    VStack(spacing: 0) {
      ScrollView { ErrorRows(failures: failures) }
      Divider()
      HStack {
        Button("Copy") {
          NSPasteboard.general.clearContents()
          NSPasteboard.general.setString(ErrorReport.text(for: failures), forType: .string)
        }
        .accessibilityHint("Copies the whole list as text")
        Spacer()
        Button("Done", action: done).keyboardShortcut(.defaultAction)
      }
      .padding(.horizontal, 16)
      .frame(height: Self.barHeight - 1)
    }
  }
}

private struct ErrorRows: View {
  /// Up to here every row is laid out at once, so that the list knows its exact height.
  static let short = 12

  let failures: [Failure]

  var body: some View {
    Group {
      if failures.count > Self.short {
        LazyVStack(alignment: .leading, spacing: 0) { rows }
      } else {
        VStack(alignment: .leading, spacing: 0) { rows }
      }
    }
    .padding(.vertical, 4)
  }

  private var rows: some View {
    ForEach(failures.indices, id: \.self) { index in
      if index > 0 { Divider().padding(.leading, 60) }
      ErrorRow(failure: failures[index])
    }
  }
}

private struct ErrorRow: View {
  let failure: Failure

  /// Most reasons already name the file.
  private var spoken: String {
    let name = failure.file.lastPathComponent
    return failure.message.contains(name) ? failure.message : "\(name). \(failure.message)"
  }

  var body: some View {
    HStack(alignment: .top, spacing: 12) {
      Image(nsImage: NSWorkspace.shared.icon(forFile: failure.file.path))
        .resizable()
        .frame(width: 32, height: 32)
      VStack(alignment: .leading, spacing: 2) {
        Text(failure.file.lastPathComponent).fontWeight(.semibold)
        Text(failure.message).foregroundStyle(.secondary)
      }
      .textSelection(.enabled)
      .fixedSize(horizontal: false, vertical: true)
      .frame(maxWidth: .infinity, alignment: .leading)
    }
    .padding(.horizontal, 16)
    .padding(.vertical, 10)
    .accessibilityElement(children: .ignore)
    .accessibilityLabel(spoken)
    .accessibilityAddTraits(.isStaticText)
  }
}
