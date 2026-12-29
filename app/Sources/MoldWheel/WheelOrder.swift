import AppKit
import Observation

/// The files in the order they will have in the PDF, and the one that is being moved.
struct WheelOrder: Equatable, Sendable {
  struct Item: Identifiable, Equatable, Sendable {
    /// Not the file itself, because the same one can be in the list twice.
    let id: Int
    let file: URL
    var name: String { file.lastPathComponent }
  }

  /// What a slot on the ring stands for: a place in the PDF, or the way to the files hidden behind it, 1 for later ones.
  enum Slot: Equatable, Sendable { case place(Int), more(Int) }

  struct Lift: Equatable, Sendable {
    let id: Int
    /// How everything was, for Esc.
    let items: [Item], offset: Int
    /// False while the keys move it. The pointer then leaves it alone.
    var followsPointer: Bool
  }

  /// The most slots there are beside Combine. With more files the ring is a window on the list.
  static let room = 24

  private(set) var items: [Item] = []
  /// The place of the first slot, also where that slot is the way back.
  private(set) var offset = 0
  private(set) var lifted: Lift?
  /// The file moved last lies above the others, also while it settles.
  private(set) var top: Int?
  /// Counts the finished moves, and what VoiceOver says about the last one.
  private(set) var moves = 0
  private(set) var news = ""
  /// Files that came along when the window moved on, with the window they came from.
  private var brought: [Int: Int] = [:]

  var files: [URL] { items.map(\.file) }

  /// Starts with the names as Finder sorts them, unless the files are in order already.
  /// The order these files already have here is kept.
  mutating func take(_ files: [URL], isOrdered: Bool = false) {
    putDown()
    guard files.map(\.path).sorted() != items.map(\.file.path).sorted() else { return look(at: 0) }
    self = WheelOrder()
    items = (isOrdered ? files : files.sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending })
      .enumerated().map { Item(id: $0, file: $1) }
  }

  // MARK: The window

  var slots: [Slot] {
    let count = min(items.count, Self.room)
    return (0..<count).map {
      if $0 == 0, offset > 0 { return .more(-1) }
      if $0 == count - 1, offset + count < items.count { return .more(1) }
      return .place(offset + $0)
    }
  }

  func slot(of place: Int) -> Int? { slots.firstIndex(of: .place(place)) }

  /// The next page of files starts where this one ended.
  mutating func turn(_ way: Int) { look(at: offset + way * (Self.room - 2)) }

  mutating func show(_ place: Int) {
    guard items.indices.contains(place) else { return }
    while slot(of: place) == nil { turn(place > offset ? 1 : -1) }
  }

  private mutating func look(at place: Int) {
    let next = max(min(place, items.count - Self.room), 0)
    guard next != offset else { return }
    brought = lifted.map { [$0.id: brought[$0.id] ?? offset] } ?? [:]
    offset = next
  }

  /// Stays the same while a file glides, and changes where a new page of files fades in.
  func key(_ item: Item) -> [Int] { [item.id, brought[item.id] ?? offset] }

  // MARK: Moving

  /// Where the lifted file is.
  var place: Int? { lifted.flatMap { lift in items.firstIndex { $0.id == lift.id } } }

  mutating func lift(_ place: Int, followsPointer: Bool) {
    guard lifted == nil, items.indices.contains(place) else { return }
    top = items[place].id
    lifted = Lift(id: items[place].id, items: items, offset: offset, followsPointer: followsPointer)
  }

  mutating func follow(pointer: Bool) { lifted?.followsPointer = pointer }

  /// The lifted file goes here and the others make way.
  mutating func bring(to place: Int) {
    guard let now = self.place, now != place, items.indices.contains(place) else { return }
    items.insert(items.remove(at: now), at: place)
    // With the keys each step is heard, with the pointer only where it ends.
    if lifted?.followsPointer == false { tell(place) }
  }

  /// The place a file held over this slot gets. Beside a way to more files that is the last one before it.
  func landing(over slot: Int) -> (place: Int, way: Int?)? {
    let slots = slots
    guard slots.indices.contains(slot) else { return nil }
    return switch slots[slot] {
    case .place(let place): (place, nil)
    case .more(let way): (offset + slot - way, way)
    }
  }

  mutating func putDown() {
    guard let lifted, let place else { return }
    self.lifted = nil
    if lifted.followsPointer, items != lifted.items { tell(place) }
  }

  mutating func putBack() {
    guard let lifted else { return }
    items = lifted.items
    look(at: lifted.offset)
    self.lifted = nil
  }

  /// One finished move, without the pointer. The window follows.
  mutating func move(_ place: Int, to next: Int) {
    let next = max(min(next, items.count - 1), 0)
    guard items.indices.contains(place), place != next else { return }
    top = items[place].id
    items.insert(items.remove(at: place), at: next)
    show(next)
    tell(next)
  }

  private mutating func tell(_ place: Int) {
    moves += 1
    news = "\(items[place].name), \(spoken(place))"
  }

  /// The moves VoiceOver offers for the file here.
  func ways(from place: Int) -> [(title: String, place: Int)] {
    let last = items.count - 1
    let earlier = [("Move Earlier", place - 1), ("Move to Start", 0)], later = [("Move Later", place + 1), ("Move to End", last)]
    return (place > 0 ? earlier : []) + (place < last ? later : [])
  }

  func spoken(_ place: Int) -> String { "\(place + 1) of \(items.count)" }
}

/// What the order page remembers.
@MainActor
@Observable
final class OrderPage {
  var order = WheelOrder()
  /// Where on the ring the pointer holds the lifted file. Apart from the order, because it changes with every mouse move.
  var angle: Double?
  let pictures = Pictures()
  /// Moves on to more files while a file is held over the way to them.
  @ObservationIgnored fileprivate var turning: (way: Int, task: Task<Void, Never>)?

  static let turnPause = Duration.milliseconds(350)
}

extension WheelGeometry {
  /// Combine keeps at least this much room, however many files there are.
  static let leadWidth = turn / 6

  init(for slices: [Slice]) {
    let isWide = slices.first?.action == .join && slices.count > 6
    self.init(count: slices.count, lead: isWide ? Self.leadWidth : nil)
  }
}

extension WheelModel {
  /// The files the order page puts in order.
  private var batch: [URL] { plan.currentFiles }

  /// The slices of the page on show.
  var geometry: WheelGeometry { WheelGeometry(for: slices) }

  var orderSlices: [Slice] {
    [Slice("Combine", nil, .join)] + orderPage.order.slots.map {
      switch $0 {
      case .place(let place): Slice("\(place + 1)", nil, .place(place))
      case .more(1): Slice("Later Files", "chevron.right", .turn(1))
      case .more(let way): Slice("Earlier Files", "chevron.left", .turn(way))
      }
    }
  }

  /// What VoiceOver knows a slice by. A file keeps its element when it moves, so VoiceOver stays with it.
  func elementID(_ index: Int) -> [Int] { place(at: index).map { [orderPage.order.items[$0].id, 1] } ?? [index, 0] }

  func prepareOrder() {
    orderPage.order.take(batch, isOrdered: plan.isOrdered)
    fetchPictures()
  }

  /// Called on every other page. Nothing stays in the air, and pictures are only kept for the files in the wheel.
  func leaveOrder() {
    if orderPage.order.lifted != nil { putDown() }
    if page == .home || page == .reading { orderPage.pictures.forget() }
  }

  private func fetchPictures() {
    let order = orderPage.order, shown = order.offset..<order.offset + WheelOrder.room
    // The files on show come first, then the pages on either side.
    let near = [shown, shown.upperBound..<shown.upperBound + WheelOrder.room, shown.lowerBound - WheelOrder.room..<shown.lowerBound]
    let files = near.flatMap { $0.clamped(to: order.items.indices).map { order.items[$0].file } }
    orderPage.pictures.fetch(files, small: OrderLayout.of(orderSlices).diameter)
  }

  // MARK: Pointing

  /// The file on this slice, and its place.
  func place(at index: Int?) -> Int? {
    guard page == .order, let index, index > 0, let landing = orderPage.order.landing(over: index - 1), landing.way == nil else { return nil }
    return landing.place
  }

  var pointedFile: WheelOrder.Item? { place(at: highlighted).map { orderPage.order.items[$0] } }

  private func point(to place: Int?) {
    let index = place.flatMap { orderPage.order.slot(of: $0) }.map { $0 + 1 }
    if highlighted != index { highlighted = index }
  }

  // MARK: Carrying a file

  var isCarrying: Bool { orderPage.order.lifted != nil }

  /// Lifts the file on this slice. False if there is none.
  func lift(_ index: Int, toward offset: CGPoint) -> Bool {
    guard !isCarrying, let place = place(at: index) else { return false }
    orderPage.order.lift(place, followsPointer: true)
    carry(to: offset)
    return true
  }

  /// A click on a file, or Return: picks it up, and the next one puts it down.
  func pickUpOrPutDown(_ place: Int) {
    if isCarrying { return putDown() }
    orderPage.order.lift(place, followsPointer: false)
    point(to: place)
  }

  /// After a click the file goes with the pointer.
  func follow(to offset: CGPoint) {
    guard isCarrying else { return }
    orderPage.order.follow(pointer: true)
    carry(to: offset)
  }

  /// `offset` is measured from the centre of the hole. Only its direction counts, so the file can't leave the ring.
  func carry(to offset: CGPoint) {
    // In the very middle there is no direction.
    guard orderPage.order.lifted?.followsPointer == true, hypot(offset.x, offset.y) > 12 else { return }
    let geometry = geometry, last = geometry.count - 1
    var angle = atan2(Double(offset.x), Double(-offset.y))
    if angle < 0 { angle += WheelGeometry.turn }
    // Combine can't be passed: beside it the file waits at the end it had come to.
    let edge = geometry.lead.map { $0 / 2 } ?? geometry.width / 2
    if angle < edge || angle > WheelGeometry.turn - edge {
      let now = orderPage.angle ?? orderPage.order.place.flatMap { orderPage.order.slot(of: $0) }.map { geometry.mid($0 + 1) }
      angle = (now ?? 0) > .pi ? WheelGeometry.turn : 0
    }
    angle = min(max(angle, geometry.mid(1)), geometry.mid(last))
    if orderPage.angle != angle { orderPage.angle = angle }
    land()
  }

  /// Gives the file held by the pointer the place it is over.
  private func land() {
    guard let angle = orderPage.angle, let index = geometry.slice(at: WheelGeometry.point(angle: angle, radius: 105)),
      let landing = orderPage.order.landing(over: index - 1)
    else { return }
    if orderPage.order.place != landing.place { orderPage.order.bring(to: landing.place) }
    point(to: landing.place)
    turnOn(landing.way)
  }

  private func turnOn(_ way: Int?) {
    guard way != orderPage.turning?.way else { return }
    orderPage.turning?.task.cancel()
    orderPage.turning = way.map { way in
      (way, Task { [weak self] in
        while true {
          try? await Task.sleep(for: OrderPage.turnPause)
          guard !Task.isCancelled, let self else { return }
          turnFiles(way)
        }
      })
    }
  }

  /// Shows the files before or after these.
  func turnFiles(_ way: Int) {
    orderPage.order.turn(way)
    fetchPictures()
    land()
  }

  func putDown() {
    let place = orderPage.order.place
    orderPage.order.putDown()
    letGo(at: place)
  }

  /// Everything goes back to where it was before the file was lifted.
  func putBack() {
    let id = orderPage.order.lifted?.id
    orderPage.order.putBack()
    letGo(at: orderPage.order.items.firstIndex { $0.id == id })
  }

  private func letGo(at place: Int?) {
    turnOn(nil)
    orderPage.angle = nil
    if page == .order { point(to: place) }
  }

  // MARK: Moving without the pointer

  /// A finished move, for VoiceOver and the keys.
  func moveFile(_ place: Int, to next: Int) {
    guard !isCarrying else { return }
    orderPage.order.move(place, to: next)
    fetchPictures()
    point(to: max(min(next, orderPage.order.items.count - 1), 0))
  }

  /// Moves the lifted file one place, or the one pointed at.
  private func moveFile(by way: Int) {
    guard isCarrying else {
      if let place = place(at: highlighted) { moveFile(place, to: place + way) }
      return
    }
    guard let place = orderPage.order.place else { return }
    turnOn(nil)
    orderPage.angle = nil
    orderPage.order.follow(pointer: false)
    let next = max(min(place + way, orderPage.order.items.count - 1), 0)
    orderPage.order.bring(to: next)
    orderPage.order.show(next)
    fetchPictures()
    point(to: next)
  }

  /// The keys that mean something else on this page. False for the rest.
  func arrange(_ event: NSEvent) -> Bool {
    guard page == .order else { return false }
    let keys = event.modifierFlags
    if let arrow = [123: Arrow.left, 124: .right, 125: .down, 126: .up][event.keyCode] {
      guard isCarrying || keys.contains(.option) else { return false }
      // Towards the arrow like the highlight, but never further than the next place.
      if let now = highlighted, now > 0 {
        let near = slices.indices.map { $0 > 0 && abs($0 - now) <= 1 }
        moveFile(by: (geometry.slice(from: now, toward: arrow.angle, enabled: near) ?? now) - now)
      }
      return true
    }
    if event.keyCode == 48, isCarrying {
      moveFile(by: keys.contains(.shift) ? -1 : 1)
      return true
    }
    // The numbers are the files' places here, not slices to press.
    return event.digit != nil
  }
}
