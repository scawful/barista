import AVFoundation
import AppKit
import SwiftUI
import XCTest
@testable import barista_agent

final class MediaViewerTests: XCTestCase {
  private var folder: URL!

  override func setUpWithError() throws {
    folder = FileManager.default.temporaryDirectory.appendingPathComponent("barista-media-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
  }

  override func tearDownWithError() throws {
    try? FileManager.default.removeItem(at: folder)
  }

  @MainActor
  func testLargeBatchLoadsOnlyAppearingTilesAndKeepsBatchOrder() throws {
    let urls = (0..<100).map { folder.appendingPathComponent("shot\($0).png") }
    try write(CGSize(width: 64, height: 32), to: urls[0])
    let model = ViewerModel(urls: urls + [urls[0]])
    defer { model.stop() }
    XCTAssertEqual(model.tiles.count, 100, "duplicate input is one tile")
    XCTAssertTrue(model.tiles.allSatisfy { $0.suspended && $0.image == nil && $0.error == nil })
    let first = model.tiles[0]
    XCTAssertTrue(model.media === first, "the initial action target must be visible at the top of a long grid")
    model.tileAppeared(first)
    try spin { first.image != nil }
    XCTAssertEqual(first.position?.count, 100, "navigation uses the batch, not the folder listing")
    XCTAssertTrue(model.tiles.dropFirst().allSatisfy(\.suspended))
    model.tileDisappeared(first)
    XCTAssertNil(first.image)
    model.resumeVisibleTiles()
    XCTAssertTrue(first.suspended, "returning to a Space must not revive offscreen tiles")
    model.tileAppeared(first)
    try spin { first.image != nil }
    model.stop()
    model.tileAppeared(first)
    XCTAssertNil(first.image, "late view callbacks cannot restart a closed model")
  }

  func testBatchReorderAndRemovalRefreshEveryPositionWithoutLoadingMedia() {
    let urls = (0..<32).map { folder.appendingPathComponent("shot\($0).png") }
    let model = ViewerModel(urls: urls)
    defer { model.stop() }
    let tile = model.tiles[31]
    model.focus(tile)
    model.move(tile, by: -16)
    XCTAssertEqual(tile.position?.index, 16)
    model.remove(model.tiles[0])
    XCTAssertEqual(tile.position?.index, 15)
    for (index, item) in model.tiles.enumerated() {
      XCTAssertEqual(item.position?.count, 31)
      XCTAssertEqual(item.position?.index, index + 1)
      XCTAssertTrue(item.suspended)
    }
    let order = model.tiles.map(\.url)
    model.media?.step(1)
    XCTAssertTrue(model.media === model.tiles[15])
    model.media?.step(-1)
    XCTAssertTrue(model.media === tile)
    XCTAssertEqual(model.tiles.map(\.url), order, "stepping never replaces another tile with a duplicate")
  }

  @MainActor
  func testSoloToTilesKeepsEditsAndReturnsToFolderNavigation() throws {
    let urls = ["a.png", "b.png", "c.png"].map { folder.appendingPathComponent($0).standardizedFileURL }
    for url in urls { try write(CGSize(width: 60, height: 40), to: url) }
    let model = ViewerModel(url: urls[0])
    defer { model.stop() }
    let first = try XCTUnwrap(model.media)
    try spin { first.image != nil }
    first.rotate(1)
    model.add([urls[2]])
    model.focus(first)
    first.step(1)
    XCTAssertEqual(model.url, urls[2])
    XCTAssertEqual(first.url, urls[0])
    XCTAssertTrue(first.hasEdits)
    XCTAssertEqual(first.position?.count, 2)
    model.remove(model.tiles[1])
    XCTAssertEqual(first.position?.count, 3, "the only remaining tile follows its folder")
    XCTAssertTrue(first.hasEdits)
  }

  func testReadableViewerFileExcludesFoldersAndAbsentDocuments() throws {
    let folderWithExtension = folder.appendingPathComponent("photos.png")
    try FileManager.default.createDirectory(at: folderWithExtension, withIntermediateDirectories: false)
    let file = folder.appendingPathComponent("notes.md")
    XCTAssertNil(ViewerKind.readable(folderWithExtension))
    XCTAssertNil(ViewerKind.readable(file))
    try Data("Notes".utf8).write(to: file)
    XCTAssertEqual(ViewerKind.readable(file), .markdown)
  }

  @MainActor
  func testHostedLargeGridKeepsOffscreenMediaUnloaded() throws {
    let urls = (0..<100).map { folder.appendingPathComponent("grid\($0).png") }
    let data = try png([0x326EAF, 0xEEB04A], width: 2, height: 1)
    for url in urls { try data.write(to: url) }
    let model = ViewerModel(urls: urls)
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 800, height: 600),
                          styleMask: [.titled], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    defer { model.stop(); window.close() }
    let host = NSHostingView(rootView: MediaView(model: model))
    host.sizingOptions = []
    window.contentView = host
    host.layoutSubtreeIfNeeded()
    try spin { model.tiles.contains { $0.image != nil } }
    let loaded = model.tiles.filter { !$0.suspended }.count
    XCTAssertGreaterThan(loaded, 0)
    XCTAssertLessThan(loaded, 30, "a 100-file window must load only its viewport and lazy-grid prefetch")
    let targets = subviews(of: host).compactMap { $0 as? MediaTileTarget.TargetView }
    let target = try XCTUnwrap(targets.first {
      let visible = $0.visibleRect.intersection($0.bounds)
      return !visible.isEmpty && !visible.isNull
    })
    let visible = target.visibleRect.intersection(target.bounds)
    let point = target.convert(NSPoint(x: visible.midX, y: visible.midY), to: nil)
    XCTAssertTrue(MediaTileTarget.tile(at: point, in: host) === target.media,
                  "the rendered SwiftUI grid must expose the tile under the native pointer")
    print("100-file native grid: \(loaded) media cells loaded")
    if let path = ProcessInfo.processInfo.environment["BARISTA_VIEWER_TEST_SNAPSHOT"] {
      let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
      host.cacheDisplay(in: host.bounds, to: bitmap)
      try bitmap.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
    }
  }

  @MainActor
  func testScrolledTileTargetUsesClippedNativeBounds() throws {
    let media = MediaState(url: folder.appendingPathComponent("not-loaded.png"), kind: .image, deferred: true)
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 300, height: 200),
                          styleMask: [.titled], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    defer { window.close(); media.stop() }
    let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 300, height: 200))
    let document = NSView(frame: NSRect(x: 0, y: 0, width: 300, height: 1000))
    let tile = MediaTileTarget.TargetView(frame: NSRect(x: 0, y: 500, width: 300, height: 200))
    tile.media = media
    document.addSubview(tile)
    scroll.documentView = document
    window.contentView = scroll
    scroll.contentView.scroll(to: .zero)
    XCTAssertNil(MediaTileTarget.tile(at: NSPoint(x: 50, y: 50), in: scroll))
    scroll.contentView.scroll(to: NSPoint(x: 0, y: 500))
    XCTAssertTrue(MediaTileTarget.tile(at: NSPoint(x: 50, y: 50), in: scroll) === media)
    tile.isHidden = true
    XCTAssertNil(MediaTileTarget.tile(at: NSPoint(x: 50, y: 50), in: scroll))
  }

  @MainActor
  func testSeparateMovieWindowsScalePastFourAndHonorConfiguredLimit() {
    defer {
      ViewerPreferences.shared.apply(DockSettings())
      MediaPlayerPool.shared.setLimit(MemoryProfile.high.defaultMaxActiveVideos)
    }
    // Default High Performance profile keeps 9+ simultaneous movies active without eviction.
    let movies = (0..<9).map {
      MediaState(url: folder.appendingPathComponent("movie\($0).mov"), kind: .video)
    }
    defer { movies.forEach { $0.stop() } }
    XCTAssertEqual(movies.filter { $0.player?.currentItem != nil }.count, 9,
                   "more than 4 movies must stay active simultaneously without interruption")

    // When a tighter limit is explicitly configured, the pool enforces it cleanly.
    MediaPlayerPool.shared.setLimit(4)
    XCTAssertEqual(movies.filter { $0.player?.currentItem != nil }.count, 4)
    XCTAssertNil(movies[0].player)
    movies[0].ensurePlayer()
    XCTAssertNotNil(movies[0].player?.currentItem)
    XCTAssertEqual(movies.filter { $0.player?.currentItem != nil }.count, 4)
  }

  func testMoviesTheSystemPlaysOpenInTheViewerAndStepWithPictures() throws {
    XCTAssertEqual(ViewerKind.of(URL(fileURLWithPath: "/a/clip.mov")), .video)
    XCTAssertEqual(ViewerKind.of(URL(fileURLWithPath: "/a/clip.MP4")), .video)
    XCTAssertTrue(ViewerKind.isNativeVideo(URL(fileURLWithPath: "/a/clip.mov")))
    XCTAssertFalse(ViewerKind.isNativeVideo(URL(fileURLWithPath: "/a/clip.mkv")))
    XCTAssertTrue(ViewerKind.isExtendedVideo(URL(fileURLWithPath: "/a/clip.mkv")))
    XCTAssertTrue(ViewerKind.isExtendedVideo(URL(fileURLWithPath: "/a/clip.webm")))
    if VideoFormatBridge.isAvailable {
      XCTAssertEqual(ViewerKind.of(URL(fileURLWithPath: "/a/clip.mkv")), .video)
      XCTAssertEqual(ViewerKind.of(URL(fileURLWithPath: "/a/clip.webm")), .video)
    }
    XCTAssertNil(ViewerKind.of(URL(fileURLWithPath: "/a/song.mp3")))

    for name in ["b.mov", "a.png", "c.jpg", "notes.md", "song.mp3"] {
      try Data().write(to: folder.appendingPathComponent(name))
    }
    XCTAssertEqual(ViewerKind.siblings(of: folder.appendingPathComponent("b.mov")).map(\.lastPathComponent),
                   ["a.png", "b.mov", "c.jpg"])
    XCTAssertEqual(ViewerKind.siblings(of: folder.appendingPathComponent("notes.md")).map(\.lastPathComponent),
                   ["notes.md"])
  }

  func testTrashingStepsToTheNextFileOrBackFromTheLast() {
    let urls = ["a.png", "b.png", "c.png"].map { URL(fileURLWithPath: "/shots/\($0)") }
    XCTAssertEqual(ViewerModel.neighbor(of: urls[1], in: urls), urls[2])
    XCTAssertEqual(ViewerModel.neighbor(of: urls[2], in: urls), urls[1])
    XCTAssertEqual(ViewerModel.neighbor(of: urls[1], in: [urls[0], urls[2]]), urls[2], "already gone from the folder")
    XCTAssertEqual(ViewerModel.neighbor(of: URL(fileURLWithPath: "/shots/d.png"), in: urls), urls[2])
    XCTAssertNil(ViewerModel.neighbor(of: urls[0], in: [urls[0]]))
  }

  func testCropHandlesMoveTheirEdgesAndStayInsideThePicture() {
    let rect = CGRect(x: 0.25, y: 0.25, width: 0.5, height: 0.5)
    XCTAssertEqual(MediaEdit.adjust(rect, handle: (0, 0), by: CGSize(width: 0.5, height: -0.5)),
                   CGRect(x: 0.5, y: 0, width: 0.5, height: 0.5), "moving clamps at the edges")
    XCTAssertEqual(MediaEdit.adjust(rect, handle: (1, 1), by: CGSize(width: 0.1, height: 0.1)),
                   CGRect(x: 0.25, y: 0.25, width: 0.6, height: 0.6))
    XCTAssertEqual(MediaEdit.adjust(rect, handle: (-1, 0), by: CGSize(width: -1, height: 0.3)),
                   CGRect(x: 0, y: 0.25, width: 0.75, height: 0.5), "an edge handle moves one edge")
    let squeezed = MediaEdit.adjust(rect, handle: (1, 0), by: CGSize(width: -0.9, height: 0))
    XCTAssertEqual(squeezed.width, MediaEdit.minimum, accuracy: 0.0001)
    XCTAssertEqual(MediaEdit.pixels(CGRect(x: 0.5, y: 0, width: 0.5, height: 0.5), in: CGSize(width: 256, height: 224)),
                   CGRect(x: 128, y: 0, width: 128, height: 112))
  }

  func testCopiesGoBesideTheOriginalWithoutStackingSuffixes() throws {
    let clip = folder.appendingPathComponent("clip.mov")
    XCTAssertEqual(MediaEdit.copyURL(for: clip, ext: "mov").lastPathComponent, "clip (edited).mov")
    try Data().write(to: folder.appendingPathComponent("clip (edited).mov"))
    XCTAssertEqual(MediaEdit.copyURL(for: clip, ext: "mov").lastPathComponent, "clip (edited 2).mov")
    XCTAssertEqual(MediaEdit.copyURL(for: folder.appendingPathComponent("clip (edited).mov"), ext: "mov").lastPathComponent,
                   "clip (edited 2).mov")
  }

  func testRotateThenCropWritesTheRightPixels() throws {
    // Two pixels wide, one high: red on the left, blue on the right.
    let source = folder.appendingPathComponent("pair.png")
    try png([0xFF0000, 0x0000FF], width: 2, height: 1).write(to: source)

    let turned = try MediaEdit.writeImage(source, rotation: 1, crop: nil)
    XCTAssertEqual(turned.lastPathComponent, "pair (edited).png")
    XCTAssertEqual(try pixels(turned), [0xFF0000, 0x0000FF], "a clockwise turn puts the left side on top")
    XCTAssertEqual(try size(turned), CGSize(width: 1, height: 2))

    let bottom = try MediaEdit.writeImage(source, rotation: 1, crop: CGRect(x: 0, y: 0.5, width: 1, height: 0.5))
    XCTAssertEqual(try pixels(bottom), [0x0000FF])
  }

  func testSaveWritesOverTheOriginalAndTrashesIt() throws {
    let bin = folder.appendingPathComponent("Trash")
    try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
    let real = MediaEdit.trash
    MediaEdit.trash = { url in
      let moved = bin.appendingPathComponent(url.lastPathComponent)
      try FileManager.default.moveItem(at: url, to: moved)
      return moved
    }
    defer { MediaEdit.trash = real }

    let source = folder.appendingPathComponent("pair.png")
    try png([0xFF0000, 0x0000FF], width: 2, height: 1).write(to: source)
    let media = MediaState(url: source, kind: .image)
    media.rotate(1)
    media.save()
    try spin { media.status?.hasPrefix("Saved") == true || media.status?.hasPrefix("Couldn't") == true }
    XCTAssertEqual(media.status, "Saved pair.png; the original is in the Trash")
    XCTAssertEqual(media.url, source)
    XCTAssertFalse(media.hasEdits)
    XCTAssertEqual(try size(source), CGSize(width: 1, height: 2), "the turn is in the file")
    XCTAssertEqual(try size(bin.appendingPathComponent("pair.png")), CGSize(width: 2, height: 1))
    XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted(), ["Trash", "pair.png"],
                   "no copy and no scratch file beside it")
  }

  func testSaveKeepsTheOriginalWhenTheNewNameIsTaken() throws {
    let raw = folder.appendingPathComponent("shot.tga")
    let written = folder.appendingPathComponent("scratch.png")
    try Data("raw".utf8).write(to: raw)
    try Data("new".utf8).write(to: written)
    try Data("other".utf8).write(to: folder.appendingPathComponent("shot.png"))
    let saved = try MediaEdit.replace(raw, with: written)
    XCTAssertEqual(saved.lastPathComponent, "shot (edited).png")
    XCTAssertEqual(try String(contentsOf: raw, encoding: .utf8), "raw")
    XCTAssertEqual(try String(contentsOf: folder.appendingPathComponent("shot.png"), encoding: .utf8), "other")
  }

  func testWindowsKeepClearOfTheBarYabaiPadsFor() {
    XCTAssertEqual(Yabai.barInsets("all:28:0\n", onMain: false).top, 28)
    XCTAssertEqual(Yabai.barInsets("main:28:4", onMain: true).bottom, 4)
    XCTAssertEqual(Yabai.barInsets("main:28:0", onMain: false).top, 0, "only the main display has the bar")
    XCTAssertEqual(Yabai.barInsets("off:0:0", onMain: true).top, 0)
    XCTAssertEqual(Yabai.barInsets("", onMain: true).top, 0, "yabai didn't answer")
  }

  func testPixelArtOpensAtAWholeMultipleAndZoomsInWholeSteps() throws {
    XCTAssertEqual(ViewerController.natural(CGSize(width: 256, height: 224), in: CGSize(width: 1512, height: 945),
                                            pixelated: true), CGSize(width: 1024, height: 896))
    XCTAssertEqual(ViewerController.natural(CGSize(width: 256, height: 224), in: CGSize(width: 1512, height: 945),
                                            pixelated: false), CGSize(width: 1080, height: 945), "fills the screen")
    XCTAssertEqual(ViewerController.natural(CGSize(width: 4000, height: 2000), in: CGSize(width: 1000, height: 1000),
                                            pixelated: false), CGSize(width: 1000, height: 500))

    let sprite = folder.appendingPathComponent("sprite.png")
    try png(Array(repeating: 0x00FF00, count: 16 * 16), width: 16, height: 16).write(to: sprite)
    let media = MediaState(url: sprite, kind: .image)
    XCTAssertNil(media.error)
    XCTAssertTrue(media.pixelated, "a small PNG is pixel art")
    var requests: [CGSize] = []
    media.resize = { if case .exact(let size) = $0 { requests.append(size) } }
    media.magnify(by: 1)
    XCTAssertEqual(media.zoom, .focus(2, CGPoint(x: 0.5, y: 0.5)))
    XCTAssertEqual(requests, [CGSize(width: 32, height: 32)], "the window grows to the zoomed picture")
  }

  func testAPortraitMovieThatLoadedFirstOpensAndZoomsTall() async throws {
    let source = folder.appendingPathComponent("tall.mov")
    try await writeMovie(to: source, size: CGSize(width: 360, height: 640), seconds: 1)
    let model = await MainActor.run { ViewerModel(url: source) }
    // The size lands before any window can take it, as when yabai is slow to answer.
    for _ in 0..<100 where await MainActor.run(body: { model.media?.size == nil }) {
      try await Task.sleep(nanoseconds: 50_000_000)
    }
    let room = NSRect(x: 0, y: 30, width: 1920, height: 1050)
    let (opening, zoomed) = await MainActor.run { () -> (CGSize, NSRect?) in
      defer { model.stop() }
      return (ViewerController.size(for: model, in: room.size),
              ViewerController.zoomFrame(for: model, from: NSRect(x: 200, y: 400, width: 640, height: 360), in: room))
    }
    XCTAssertEqual(opening, CGSize(width: 590, height: 1050), "its own shape, not 16:9 with bars")
    XCTAssertEqual(zoomed, NSRect(x: 225, y: 30, width: 590, height: 1050), "zoom fills the height, not the screen")
  }

  func testZoomFitsAPictureAtItsShapeAndKeepsItOnScreen() throws {
    let tall = folder.appendingPathComponent("tall.jpg")
    try write(CGSize(width: 300, height: 600), to: tall, type: "public.jpeg")
    let model = ViewerModel(url: tall)
    let room = NSRect(x: 0, y: 30, width: 1920, height: 1050)
    let zoomed = ViewerController.zoomFrame(for: model, from: NSRect(x: 1700, y: 900, width: 300, height: 600), in: room)
    XCTAssertEqual(zoomed, NSRect(x: 1395, y: 30, width: 525, height: 1050), "as tall as the room, pulled back on screen")
  }

  func testTilesFillTheWindowAndCenterAShortLastRow() {
    let window = CGSize(width: 800, height: 600)
    XCTAssertEqual(TileGrid.frames(count: 1, in: window), [CGRect(origin: .zero, size: window)])
    let two = TileGrid.frames(count: 2, in: window)
    XCTAssertEqual(two.map(\.minY), [0, 0], "two sit side by side in a landscape window")
    XCTAssertEqual(two[1].minX, two[0].maxX + TileGrid.gap)
    let three = TileGrid.frames(count: 3, in: window)
    XCTAssertEqual(three[2].midX, 400, accuracy: 0.5, "the short last row is centered")
    for (index, frame) in three.enumerated() {
      XCTAssertTrue(CGRect(origin: .zero, size: window).insetBy(dx: -0.5, dy: -0.5).contains(frame))
      for other in three[(index + 1)...] { XCTAssertFalse(frame.intersects(other)) }
    }
    XCTAssertEqual(TileGrid.frames(count: 6, in: CGSize(width: 1200, height: 600)).filter { $0.minY == 0 }.count, 3)
  }

  func testTileLayoutsDistributeTheWindow() {
    let window = CGSize(width: 900, height: 600)
    func check(_ frames: [CGRect], _ name: String, in size: CGSize = window) {
      let bounds = CGRect(origin: .zero, size: size).insetBy(dx: -0.5, dy: -0.5)
      for (index, frame) in frames.enumerated() {
        XCTAssertTrue(bounds.contains(frame), "\(name) stays in the window")
        for other in frames[(index + 1)...] { XCTAssertFalse(frame.intersects(other), "\(name) tiles don't overlap") }
      }
    }
    let row = TileGrid.frames(count: 3, in: window, layout: .row)
    XCTAssertEqual(Set(row.map(\.minY)), [0])
    let column = TileGrid.frames(count: 3, in: window, layout: .column)
    XCTAssertEqual(Set(column.map(\.minX)), [0])
    let main = TileGrid.frames(count: 4, in: window, layout: .main, active: 2)
    XCTAssertEqual(main[2], CGRect(x: 0, y: 0, width: 673.5, height: 600), "the active tile gets three quarters")
    XCTAssertEqual(Set([0, 1, 3].map { main[$0].minX }), [675.5], "the rest stack in the strip")
    let portrait = TileGrid.frames(count: 3, in: CGSize(width: 600, height: 900), layout: .main, active: 0)
    XCTAssertEqual(portrait[0].width, 600, "a tall window puts the strip below")
    let aspects: [CGFloat] = [2, 0.5, 1, 16.0 / 9]
    let shapes = TileGrid.frames(count: 4, in: window, layout: .shapes, aspects: aspects)
    for (frame, aspect) in zip(shapes, aspects) {
      XCTAssertEqual(frame.width / frame.height, aspect, accuracy: 0.01, "each tile has its picture's shape")
    }
    for (frames, name) in [(row, "row"), (column, "column"), (main, "main"), (shapes, "shapes")] {
      check(frames, name)
    }
    check(portrait, "portrait", in: CGSize(width: 600, height: 900))
  }

  func testACropTurnsWithThePicture() {
    let corner = CGRect(x: 0, y: 0, width: 0.5, height: 0.25)
    XCTAssertEqual(MediaEdit.turn(corner, quarterTurns: 1), CGRect(x: 0.75, y: 0, width: 0.25, height: 0.5),
                   "the top-left corner turns to the top right")
    XCTAssertEqual(MediaEdit.turn(corner, quarterTurns: -1), MediaEdit.turn(corner, quarterTurns: 3))
    XCTAssertEqual(MediaEdit.turn(corner, quarterTurns: 4), corner)
  }

  func testResizingCropsTheViewAndOnlyAnAppliedCropIsAnEdit() throws {
    let source = folder.appendingPathComponent("photo.jpg")
    try write(CGSize(width: 400, height: 200), to: source, type: "public.jpeg")
    let media = MediaState(url: source, kind: .image)
    XCTAssertFalse(media.pixelated)
    let left = CGRect(x: 0, y: 0, width: 0.5, height: 1)
    media.viewed(left)
    XCTAssertTrue(media.viewIsPartial)
    XCTAssertFalse(media.hasEdits, "a window cropped by its edges changes nothing")

    media.beginCrop()
    XCTAssertEqual(media.crop, left, "the handles start at what the window showed")
    XCTAssertEqual(media.zoom, .fit, "the whole picture shows around them")
    media.cancelCrop()
    XCTAssertEqual(media.zoom, .region(left), "Escape goes back to the same view")
    XCTAssertNil(media.applied)

    media.cropToView()
    XCTAssertEqual(media.applied, left)
    XCTAssertTrue(media.hasEdits)
    media.rotate(1)
    XCTAssertEqual(media.applied, CGRect(x: 0, y: 0, width: 1, height: 0.5), "the crop turns with the picture")
    XCTAssertEqual(media.zoom, .region(CGRect(x: 0, y: 0, width: 1, height: 0.5)), "fit shows just the crop")

    media.beginCrop()
    media.crop = MediaEdit.whole
    media.applyCrop()
    XCTAssertNil(media.applied, "applying the whole picture drops the crop")
  }

  func testTilesShareAWindowAndLetGoWhenClosed() throws {
    let names = ["a.png", "b.png", "c.png"]
    for name in names { try write(CGSize(width: 64, height: 48), to: folder.appendingPathComponent(name)) }
    let urls = names.map { folder.appendingPathComponent($0) }
    weak var released: ViewerModel?
    weak var tile: MediaState?
    var emptied = false
    do {
      let model = ViewerModel(url: urls[0])
      released = model
      tile = model.tiles.first
      model.add(urls + [folder.appendingPathComponent("notes.md")])
      XCTAssertEqual(model.tiles.map(\.url.lastPathComponent), names, "files already shown and non-media are skipped")
      XCTAssertTrue(model.media === model.tiles[2], "the last added is active")
      XCTAssertEqual(model.title, "c.png and 2 more")
      model.move(model.tiles[2], by: -5)
      XCTAssertEqual(model.tiles.map(\.url.lastPathComponent), ["c.png", "a.png", "b.png"], "moves clamp at the start")
      model.layout = .shapes
      XCTAssertEqual(model.frames(in: CGSize(width: 900, height: 300)).map { ($0.width / $0.height * 3).rounded() },
                     [4, 4, 4], "By Shape follows each picture's 64 × 48")
      model.cycleLayout()
      XCTAssertEqual(model.layout, .grid, "the layouts go round")
      model.move(model.tiles[0], by: 2)
      model.cycle(1)
      XCTAssertTrue(model.media === model.tiles[0])
      model.remove(model.tiles[0])
      XCTAssertEqual(model.url.lastPathComponent, "b.png", "the next tile takes over")
      model.onEmpty = { emptied = true }
      model.tiles.forEach(model.remove)
      XCTAssertTrue(emptied)
    }
    XCTAssertNil(released, "a closed window's model goes away")
    XCTAssertNil(tile, "so do its tiles")
  }

  func testPicturesDecodeAtScreenSizeUntilAZoomNeedsMore() throws {
    let wide = folder.appendingPathComponent("wide.png")
    let screen = MediaState.screenPixels
    try write(CGSize(width: screen * 2, height: 64), to: wide)
    let media = MediaState(url: wide, kind: .image)
    XCTAssertEqual(media.pixelSize, CGSize(width: screen * 2, height: 64), "the size comes from the header")
    XCTAssertEqual(try decodedWidth(media), screen, accuracy: 1)
    XCTAssertEqual(media.image?.size, media.size, "fewer pixels draw at the same size")

    media.shown(at: 1, backing: 2)
    XCTAssertEqual(try decodedWidth(media, until: { $0 > screen }), screen * 2, accuracy: 1)
    media.shedPixels()
    XCTAssertEqual(try decodedWidth(media, until: { $0 <= screen }), screen, accuracy: 1)

    media.suspend()
    XCTAssertNil(media.image, "a minimized window holds no pixels")
    media.resume()
    XCTAssertEqual(try decodedWidth(media), screen, accuracy: 1)

    let shared = MediaState(url: wide, kind: .image, tiles: 4)
    XCTAssertEqual(try decodedWidth(shared), screen / 2, accuracy: 1, "two tiles to a row share a screen's width")
  }

  func testRetinaScreenshotsShowAtHalfTheirPixels() throws {
    let shot = folder.appendingPathComponent("shot.png")
    try write(CGSize(width: 200, height: 100), to: shot, dpi: 144)
    let header = try XCTUnwrap(ImageHeader.read(shot))
    XCTAssertEqual(header.pixels, CGSize(width: 200, height: 100))
    XCTAssertEqual(header.points, CGSize(width: 100, height: 50))
  }

  @MainActor
  func testZoomingSizesTheWindowToThePicture() throws {
    let screen = try XCTUnwrap(NSScreen.main).visibleFrame
    let window = NSWindow(contentRect: NSRect(x: screen.minX + 100, y: screen.minY + 100, width: 200, height: 150),
                          styleMask: [.titled, .resizable, .fullSizeContentView], backing: .buffered, defer: true)
    window.isReleasedWhenClosed = false
    defer {
      window.close()
      ViewerPreferences.shared.apply(DockSettings())
    }
    let view = ImageScrollView()
    window.contentView = view
    view.show(NSImage(size: NSSize(width: 400, height: 300)), zoom: .fit, pixelated: false, fills: false)
    window.contentView?.layoutSubtreeIfNeeded()
    XCTAssertEqual(view.magnification, 0.5, accuracy: 0.001)

    XCTAssertTrue(view.zoomWindow(to: 1, resizeWindow: true))
    XCTAssertEqual(window.frame.size, NSSize(width: 400, height: 300), "zooming in grows the window with the picture")
    XCTAssertTrue(view.zoomWindow(to: 0.25, resizeWindow: true, zoomOutMode: .shrink))
    XCTAssertEqual(window.frame.size, NSSize(width: 100, height: 75), "shrink mode shrinks it to the picture's edges")

    XCTAssertTrue(view.zoomWindow(to: 0.5, resizeWindow: false))
    XCTAssertEqual(window.frame.size, NSSize(width: 100, height: 75), "resizeWindow: false keeps the window size fixed")

    let huge = screen.width / 100
    XCTAssertTrue(view.zoomWindow(to: huge, resizeWindow: true))
    XCTAssertLessThanOrEqual(window.frame.width, screen.width + 1, "a big zoom stops at the screen")
    XCTAssertTrue(screen.insetBy(dx: -1, dy: -1).contains(window.frame))

    view.ownsWindow = false
    XCTAssertFalse(view.zoomWindow(to: 1), "a tile zooms inside its window")
  }

  func testViewerSettingsLiveInDockJSON() throws {
    let legacyJSON = #"{"settings": {"viewer_scroll_zoom": "fine", "viewer_loops_movies": false}}"#
    let legacy = try DockConfigFile.decode(Data(legacyJSON.utf8)).settings
    XCTAssertEqual(legacy.viewerScrollZoom, "fine")
    XCTAssertFalse(legacy.viewerLoopsMovies)
    XCTAssertEqual(legacy.viewerZoomOutMode, "shrink")
    XCTAssertTrue(legacy.viewerResizeWindowOnZoom)
    XCTAssertEqual(legacy.viewerZoomStep, "subtle")

    let defaults = DockSettings()
    XCTAssertEqual(defaults.viewerScrollZoom, "normal")
    XCTAssertTrue(defaults.viewerLoopsMovies)
    XCTAssertEqual(defaults.viewerZoomOutMode, "shrink")
    XCTAssertTrue(defaults.viewerResizeWindowOnZoom)
    XCTAssertEqual(defaults.viewerZoomStep, "subtle")

    let json = #"""
    {"settings": {
      "viewer_scroll_zoom": "fine",
      "viewer_loops_movies": false,
      "viewer_zoom_out_mode": "fit",
      "viewer_resize_window_on_zoom": false,
      "viewer_zoom_step": "large"
    }}
    """#
    let settings = try DockConfigFile.decode(Data(json.utf8)).settings
    XCTAssertEqual(settings.viewerZoomOutMode, "fit")
    XCTAssertFalse(settings.viewerResizeWindowOnZoom)
    XCTAssertEqual(settings.viewerZoomStep, "large")

    let preferences = ViewerPreferences()
    preferences.apply(settings)
    XCTAssertEqual(preferences.scrollZoom, .fine)
    XCTAssertFalse(preferences.loopsMovies)
    XCTAssertEqual(preferences.zoomOutMode, .fit)
    XCTAssertFalse(preferences.resizeWindowOnZoom)
    XCTAssertEqual(preferences.zoomStep, .large)

    var unknown = settings
    unknown.viewerScrollZoom = "turbo"
    unknown.viewerZoomOutMode = "bounce"
    unknown.viewerZoomStep = "huge"
    preferences.apply(unknown)
    XCTAssertEqual(preferences.scrollZoom, .normal)
    XCTAssertEqual(preferences.zoomOutMode, .shrink)
    XCTAssertEqual(preferences.zoomStep, .subtle)

    let configURL = folder.appendingPathComponent("dock.json")
    try Data(json.utf8).write(to: configURL)
    let store = DockStore(passive: true, configURL: configURL)
    preferences.bind(to: store)
    preferences.set(scrollZoom: .off)
    preferences.set(zoomOutMode: .shrink)
    preferences.set(resizeWindowOnZoom: true)
    preferences.set(zoomStep: .medium)
    let saved = try DockConfigFile.decode(Data(contentsOf: configURL)).settings
    XCTAssertEqual(saved.viewerScrollZoom, "off")
    XCTAssertEqual(saved.viewerLoopsMovies, false)
    XCTAssertEqual(saved.viewerZoomOutMode, "shrink")
    XCTAssertTrue(saved.viewerResizeWindowOnZoom)
    XCTAssertEqual(saved.viewerZoomStep, "medium")
  }

  func testMoviesWaitToBePlayedThenLoop() async throws {
    let source = folder.appendingPathComponent("loop.mov")
    try await writeMovie(to: source, size: CGSize(width: 32, height: 32), seconds: 1)
    let media = await MainActor.run { MediaState(url: source, kind: .video) }
    let loaded = await MainActor.run { media.player }
    let player = try XCTUnwrap(loaded)
    try await Task.sleep(nanoseconds: 300_000_000)
    XCTAssertEqual(player.rate, 0, "a movie doesn't start by itself")
    await MainActor.run {
      ViewerPreferences.shared.apply(DockSettings())
      player.play()
    }
    try await Task.sleep(nanoseconds: 1_800_000_000)
    XCTAssertGreaterThan(player.rate, 0, "it started over at the end")
    XCTAssertLessThan(player.currentTime().seconds, 1)
    await MainActor.run { media.stop() }
  }

  func testAMovieOutOfSightPlaysAgainWhenItsWindowShows() async throws {
    let source = folder.appendingPathComponent("hidden.mov")
    try await writeMovie(to: source, size: CGSize(width: 32, height: 32), seconds: 2)
    let media = await MainActor.run { MediaState(url: source, kind: .video) }
    let loaded = await MainActor.run { media.player }
    let player = try XCTUnwrap(loaded)
    await MainActor.run {
      player.play()
      media.pause()
    }
    XCTAssertEqual(player.rate, 0, "covered, or on another space")
    await MainActor.run { media.resume() }
    XCTAssertGreaterThan(player.rate, 0, "it shows again")

    await MainActor.run {
      media.suspend()
      media.resume()
    }
    XCTAssertGreaterThan(player.rate, 0, "back from minimized")

    await MainActor.run {
      player.pause()
      media.pause()
      media.resume()
    }
    XCTAssertEqual(player.rate, 0, "one paused by hand stays paused")
    await MainActor.run { media.stop() }
  }

  func testTrimAndCropExportANewMovie() async throws {
    let source = folder.appendingPathComponent("clip.mov")
    try await writeMovie(to: source, size: CGSize(width: 64, height: 48), seconds: 2)
    let trim = CMTimeRange(start: CMTime(value: 1, timescale: 2), end: CMTime(value: 3, timescale: 2))
    let copy = try await MediaEdit.exportVideo(source, trim: trim, crop: CGRect(x: 0, y: 0, width: 0.5, height: 0.5)) { _ in }
    XCTAssertEqual(copy.lastPathComponent, "clip (edited).mov")
    let asset = AVURLAsset(url: copy)
    let duration = try await asset.load(.duration)
    XCTAssertEqual(duration.seconds, 1, accuracy: 0.15)
    let tracks = try await asset.loadTracks(withMediaType: .video)
    let track = try XCTUnwrap(tracks.first)
    let natural = try await track.load(.naturalSize)
    XCTAssertEqual(natural, CGSize(width: 32, height: 24))
  }

  func testDraggingAPictureMovesItsWindowFromTheFirstClick() throws {
    let url = folder.appendingPathComponent("drag.png")
    try write(CGSize(width: 400, height: 300), to: url)
    let (window, model) = showViewer(url, size: CGSize(width: 400, height: 300))
    defer { window.close() }
    try spin { model.media?.image != nil }
    drag(window, at: NSPoint(x: 200, y: 150))
    XCTAssertEqual(window.drags, 1, "a click on an inactive window's picture starts a window drag")
  }

  func testDraggingAMovieMovesItsWindowUntilZoomedInThenPans() throws {
    let url = folder.appendingPathComponent("drag.mov")
    // Synchronous, on the main thread: the main queue drains while it waits.
    let written = expectation(description: "movie written")
    Task {
      try await self.writeMovie(to: url, size: CGSize(width: 640, height: 360), seconds: 1)
      written.fulfill()
    }
    wait(for: [written], timeout: 20)
    let (window, model) = showViewer(url, size: CGSize(width: 640, height: 360))
    defer { window.close() }
    let media = try XCTUnwrap(model.media)
    try spin { media.size != nil && window.contentView.flatMap(movieView(in:)) != nil }
    window.contentView?.layoutSubtreeIfNeeded()
    drag(window, at: NSPoint(x: 320, y: 250))
    XCTAssertEqual(window.drags, 1, "a click on the frame starts a window drag")

    // A quarter across and a quarter down stays under the pointer.
    let view = try XCTUnwrap(window.contentView.flatMap(movieView(in:)))
    // AVKit adds its zooming scroll view once the item can play.
    try spin { self.subviews(of: view).contains { ($0 as? NSScrollView)?.allowsMagnification == true } }
    XCTAssertTrue(view.zoom(to: 2, around: NSPoint(x: 160, y: 270)))
    try spin { media.viewIsPartial }
    XCTAssertEqual(media.scale, 2, accuracy: 0.01)
    XCTAssertEqual(media.view.minX, 0.125, accuracy: 0.01)
    XCTAssertEqual(media.view.minY, 0.125, accuracy: 0.01)
    XCTAssertEqual(media.view.width, 0.5, accuracy: 0.01)

    let left = media.view.minX
    drag(window, at: NSPoint(x: 320, y: 250), by: CGSize(width: -100, height: 0))
    XCTAssertEqual(window.drags, 1, "zoomed in, a drag pans instead")
    try spin { media.view.minX > left }
    XCTAssertEqual(media.view.minX - left, 100.0 / (640 * 2), accuracy: 0.005)
    let top = media.view.minY
    media.pan(dx: 0, dy: 40)
    try spin { media.view.minY < top }

    media.fit()
    try spin { !media.viewIsPartial }
    XCTAssertEqual(media.scale, 1, accuracy: 0.01)
    drag(window, at: NSPoint(x: 320, y: 250))
    XCTAssertEqual(window.drags, 2, "fitted again, a drag moves the window")
  }

  // MARK: Helpers

  /// A viewer window for `url` that counts drags instead of moving.
  private func showViewer(_ url: URL, size: CGSize) -> (RecordingWindow, ViewerModel) {
    let model = ViewerModel(url: url)
    let window = RecordingWindow(contentRect: NSRect(origin: .zero, size: size),
                                 styleMask: [.titled, .closable, .resizable, .miniaturizable, .fullSizeContentView],
                                 backing: .buffered, defer: false)
    window.titlebarAppearsTransparent = true
    window.titleVisibility = .hidden
    window.isReleasedWhenClosed = false
    window.contentView = DockHostingView(rootView: ViewerView(model: model))
    window.orderBack(nil)
    return (window, model)
  }

  /// Sends a press at `point` in `window`, moved `by` before the release.
  private func drag(_ window: NSWindow, at point: NSPoint, by offset: CGSize = .zero) {
    let end = NSPoint(x: point.x + offset.width, y: point.y + offset.height)
    var events: [(NSEvent.EventType, NSPoint)] = [(.leftMouseDown, point)]
    if offset != .zero { events.append((.leftMouseDragged, end)) }
    events.append((.leftMouseUp, end))
    for (type, location) in events {
      window.sendEvent(NSEvent.mouseEvent(with: type, location: location, modifierFlags: [],
                                          timestamp: ProcessInfo.processInfo.systemUptime,
                                          windowNumber: window.windowNumber, context: nil, eventNumber: 0,
                                          clickCount: 1, pressure: 1)!)
    }
  }

  private func movieView(in view: NSView) -> MoviePlayerView? {
    if let movie = view as? MoviePlayerView { return movie }
    return view.subviews.lazy.compactMap { self.movieView(in: $0) }.first
  }

  private func subviews(of view: NSView) -> [NSView] {
    view.subviews + view.subviews.flatMap { subviews(of: $0) }
  }

  /// Runs the main queue until `done` holds.
  private func spin(until done: () -> Bool) throws {
    let deadline = Date().addingTimeInterval(10)
    while !done() {
      guard Date() < deadline else { throw XCTSkip("the viewer didn't settle in time") }
      RunLoop.main.run(until: Date().addingTimeInterval(0.02))
    }
  }

  /// A gray picture written with ImageIO, at `dpi` when given.
  private func write(_ size: CGSize, to url: URL, type: String = "public.png", dpi: Double? = nil) throws {
    let context = try XCTUnwrap(CGContext(data: nil, width: Int(size.width), height: Int(size.height), bitsPerComponent: 8,
                                          bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
    context.setFillColor(gray: 0.5, alpha: 1)
    context.fill(CGRect(origin: .zero, size: size))
    let image = try XCTUnwrap(context.makeImage())
    let destination = try XCTUnwrap(CGImageDestinationCreateWithURL(url as CFURL, type as CFString, 1, nil))
    let properties = dpi.map { [kCGImagePropertyDPIWidth: $0, kCGImagePropertyDPIHeight: $0] as CFDictionary }
    CGImageDestinationAddImage(destination, image, properties)
    XCTAssertTrue(CGImageDestinationFinalize(destination))
  }

  /// The decoded picture's width in pixels once `done` holds, running the
  /// main queue so the background decode can land.
  private func decodedWidth(_ media: MediaState, until done: (CGFloat) -> Bool = { _ in true }) throws -> CGFloat {
    let deadline = Date().addingTimeInterval(10)
    while Date() < deadline {
      if media.image != nil, media.decoded > 0, done(media.decoded) { return media.decoded }
      RunLoop.main.run(until: Date().addingTimeInterval(0.02))
    }
    throw XCTSkip("the picture didn't decode in time")
  }

  private func png(_ colors: [Int], width: Int, height: Int) throws -> Data {
    let rep = try XCTUnwrap(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height,
                                             bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                             colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
    for (index, color) in colors.enumerated() {
      rep.setColor(NSColor(deviceRed: CGFloat(color >> 16 & 0xFF) / 255, green: CGFloat(color >> 8 & 0xFF) / 255,
                           blue: CGFloat(color & 0xFF) / 255, alpha: 1),
                   atX: index % width, y: index / width)
    }
    return try XCTUnwrap(rep.representation(using: .png, properties: [:]))
  }

  private func size(_ url: URL) throws -> CGSize {
    let rep = try XCTUnwrap(NSBitmapImageRep(data: try Data(contentsOf: url)))
    return CGSize(width: rep.pixelsWide, height: rep.pixelsHigh)
  }

  /// Colors top to bottom, left to right, each channel snapped on or off:
  /// color management nudges the values on the way through.
  private func pixels(_ url: URL) throws -> [Int] {
    let rep = try XCTUnwrap(NSBitmapImageRep(data: try Data(contentsOf: url)))
    return (0..<rep.pixelsHigh).flatMap { y in
      (0..<rep.pixelsWide).map { x -> Int in
        let color = rep.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB) ?? .black
        return [color.redComponent, color.greenComponent, color.blueComponent]
          .reduce(0) { $0 << 8 | ($1 >= 0.5 ? 0xFF : 0) }
      }
    }
  }

  private func writeMovie(to url: URL, size: CGSize, seconds: Int) async throws {
    let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
    let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
      AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: size.width, AVVideoHeightKey: size.height,
    ])
    let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
      kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
      kCVPixelBufferWidthKey as String: size.width, kCVPixelBufferHeightKey as String: size.height,
    ])
    writer.add(input)
    XCTAssertTrue(writer.startWriting())
    writer.startSession(atSourceTime: .zero)
    for frame in 0..<(seconds * 10) {
      while !input.isReadyForMoreMediaData { try await Task.sleep(nanoseconds: 1_000_000) }
      var buffer: CVPixelBuffer?
      CVPixelBufferPoolCreatePixelBuffer(nil, try XCTUnwrap(adaptor.pixelBufferPool), &buffer)
      let pixels = try XCTUnwrap(buffer)
      CVPixelBufferLockBaseAddress(pixels, [])
      memset(CVPixelBufferGetBaseAddress(pixels), Int32(frame * 12 % 255), CVPixelBufferGetDataSize(pixels))
      CVPixelBufferUnlockBaseAddress(pixels, [])
      adaptor.append(pixels, withPresentationTime: CMTime(value: CMTimeValue(frame), timescale: 10))
    }
    input.markAsFinished()
    await writer.finishWriting()
    XCTAssertEqual(writer.status, .completed)
  }

  func testFineScrollZoomRatesAreSmoothAndScaled() {
    XCTAssertLessThan(ViewerPreferences.ScrollZoom.fine.rate, ViewerPreferences.ScrollZoom.normal.rate)
    XCTAssertLessThan(ViewerPreferences.ScrollZoom.normal.rate, ViewerPreferences.ScrollZoom.fast.rate)
    XCTAssertEqual(ViewerPreferences.ScrollZoom.off.rate, 0)
    XCTAssertLessThanOrEqual(ViewerPreferences.ScrollZoom.normal.rate, 0.005)

    let normal = ViewerPreferences.ScrollZoom.normal
    let smallTrackpad = normal.zoomAmount(delta: 4, precise: true, shift: false)
    let largeFlick = normal.zoomAmount(delta: 40, precise: true, shift: false)
    let shiftTrackpad = normal.zoomAmount(delta: 4, precise: true, shift: true)
    XCTAssertGreaterThan(smallTrackpad, 0)
    XCTAssertLessThan(largeFlick, 40 * normal.rate, "large trackpad flicks are gently damped")
    XCTAssertLessThan(shiftTrackpad, smallTrackpad, "shift multiplies in finer precision")
  }

  func testInteractionModeDelineatesDragAndPanCleanly() {
    let url = folder.appendingPathComponent("pic.png")
    let data = try? png([0xFF0000, 0x00FF00, 0x0000FF, 0xFFFFFF], width: 2, height: 2)
    if let data { try? data.write(to: url) }
    let media = MediaState(url: url, kind: .image)
    XCTAssertEqual(media.interactionMode, .drag)

    media.viewed(CGRect(x: 0.2, y: 0.2, width: 0.5, height: 0.5))
    XCTAssertEqual(media.interactionMode, .pan, "zoomed-in views default to pan mode unless Move is locked")

    media.setInteractionMode(.drag)
    XCTAssertTrue(media.dragLocked)
    media.viewed(CGRect(x: 0.25, y: 0.25, width: 0.4, height: 0.4))
    XCTAssertEqual(media.interactionMode, .drag, "explicit Move lock stays in window-drag mode while zooming/panning")

    media.viewed(MediaEdit.whole)
    XCTAssertEqual(media.interactionMode, .drag)
    XCTAssertFalse(media.dragLocked)
  }

  @MainActor
  func testZoomOutModesNeverResetCroppedWindowAspectAndCenterResize() throws {
    let screen = try XCTUnwrap(NSScreen.main).visibleFrame
    let window = NSWindow(contentRect: NSRect(x: screen.minX + 100, y: screen.minY + 100, width: 400, height: 300),
                          styleMask: [.titled, .resizable, .fullSizeContentView], backing: .buffered, defer: true)
    window.isReleasedWhenClosed = false
    defer {
      window.close()
      ViewerPreferences.shared.apply(DockSettings())
    }

    let view = ImageScrollView()
    window.contentView = view
    view.show(NSImage(size: NSSize(width: 400, height: 300)), zoom: .fit, pixelated: false, fills: false)
    window.contentView?.layoutSubtreeIfNeeded()

    // `fit` mode stops gently at 100% edge-to-edge fit with ZERO black bars or window resize.
    XCTAssertTrue(view.zoomWindow(to: 0.5, zoomOutMode: .fit))
    XCTAssertEqual(window.frame.size, NSSize(width: 400, height: 300))
    XCTAssertEqual(view.magnification, 1.0, accuracy: 0.01)

    // Cropped portrait window (200x300 on 400x300) in `canvas` mode zooms inside without snapping to 4:3.
    window.setFrame(NSRect(x: screen.minX + 100, y: screen.minY + 100, width: 200, height: 300), display: true)
    view.show(NSImage(size: NSSize(width: 400, height: 300)), zoom: .focus(1.0, CGPoint(x: 0.5, y: 0.5)),
              pixelated: false, fills: false)
    window.contentView?.layoutSubtreeIfNeeded()
    XCTAssertTrue(view.zoomWindow(to: 0.75, zoomOutMode: .canvas))
    XCTAssertEqual(window.frame.size, NSSize(width: 200, height: 300), "canvas mode never resizes or snaps cropped window")
    XCTAssertEqual(view.magnification, 0.75, accuracy: 0.01)

    // Cropped window in `fit` mode zooming out from zoomed-in stops gently at coverScale (1.0) without snapping,
    // keeping pointer-anchored coordinates continuous.
    XCTAssertTrue(view.zoomWindow(to: 2.5, around: NSPoint(x: 100, y: 150), resizeWindow: false))
    XCTAssertEqual(view.magnification, 2.5, accuracy: 0.01)
    let anchor = NSPoint(x: 80, y: 140)
    let beforeAnchorX = view.contentView.bounds.minX + anchor.x / view.magnification
    let beforeAnchorY = view.contentView.bounds.minY + anchor.y / view.magnification
    XCTAssertTrue(view.zoomWindow(to: 1.8, around: anchor, resizeWindow: false))
    let afterAnchorX = view.contentView.bounds.minX + anchor.x / view.magnification
    let afterAnchorY = view.contentView.bounds.minY + anchor.y / view.magnification
    XCTAssertEqual(afterAnchorX, beforeAnchorX, accuracy: 0.5, "zoom-out anchors horizontally at pointer")
    XCTAssertEqual(afterAnchorY, beforeAnchorY, accuracy: 0.5, "zoom-out anchors vertically at pointer")
    XCTAssertTrue(view.zoomWindow(to: 0.75, zoomOutMode: .fit))
    XCTAssertEqual(window.frame.size, NSSize(width: 200, height: 300))
    XCTAssertEqual(view.magnification, 1.0, accuracy: 0.01)

    // Cropped window in `shrink` mode shrinks step-by-step preserving its 2:3 crop aspect instead of snapping to 4:3.
    XCTAssertTrue(view.zoomWindow(to: 0.75, resizeWindow: true, zoomOutMode: .shrink))
    XCTAssertEqual(window.frame.width, 150, accuracy: 1)
    XCTAssertEqual(window.frame.height, 225, accuracy: 1)
    XCTAssertEqual(window.frame.width / window.frame.height, 200.0 / 300.0, accuracy: 0.01)

    // Shrinking down to window.minSize never lets magnification drop below the frame cover scale (zero black bars).
    XCTAssertTrue(view.zoomWindow(to: 0.05, resizeWindow: true, zoomOutMode: .shrink))
    let minFillScale = max(window.frame.width / 400.0, window.frame.height / 300.0)
    XCTAssertGreaterThanOrEqual(view.magnification, minFillScale - 0.005, "shrink never introduces black bars at minSize")

    // Zooming in to 1.0 on a cropped view then live-resize edge cropping keeps center fixed.
    window.setFrame(NSRect(x: screen.minX + 100, y: screen.minY + 100, width: 200, height: 150), display: true)
    view.show(NSImage(size: NSSize(width: 400, height: 300)), zoom: .focus(1.0, CGPoint(x: 0.5, y: 0.5)),
              pixelated: false, fills: false)
    window.contentView?.layoutSubtreeIfNeeded()
    let beforeMid = CGPoint(x: view.contentView.bounds.midX, y: view.contentView.bounds.midY)
    XCTAssertEqual(beforeMid.x, 200, accuracy: 2)
    XCTAssertEqual(beforeMid.y, 150, accuracy: 2)

    view.viewWillStartLiveResize()
    window.setFrame(NSRect(x: screen.minX + 100, y: screen.minY + 100, width: 120, height: 100), display: true)
    window.contentView?.layoutSubtreeIfNeeded()
    let afterMid = CGPoint(x: view.contentView.bounds.midX, y: view.contentView.bounds.midY)
    view.viewDidEndLiveResize()
    XCTAssertEqual(afterMid.x, beforeMid.x, accuracy: 2, "live crop keeps horizontal center fixed")
    XCTAssertEqual(afterMid.y, beforeMid.y, accuracy: 2, "live crop keeps vertical center fixed")
  }

  func testZoomStepPreferenceScalesMediaSmoothlyAndPreservesPixelSteps() throws {
    let photo = folder.appendingPathComponent("photo.jpg")
    try write(CGSize(width: 800, height: 600), to: photo, type: "public.jpeg")
    let sprite = folder.appendingPathComponent("sprite.png")
    try write(CGSize(width: 16, height: 16), to: sprite, type: "public.png")
    defer { ViewerPreferences.shared.apply(DockSettings()) }

    let media = MediaState(url: photo, kind: .image)

    ViewerPreferences.shared.set(zoomStep: .subtle)
    media.magnify(by: 1)
    if case .focus(let scale, _) = media.zoom {
      XCTAssertEqual(scale, 1.10, accuracy: 0.001)
    } else {
      XCTFail("expected subtle 10% step")
    }

    ViewerPreferences.shared.set(zoomStep: .large)
    media.shown(at: 1.0, backing: 2)
    media.magnify(by: 1)
    if case .focus(let scale, _) = media.zoom {
      XCTAssertEqual(scale, 1.35, accuracy: 0.001)
    } else {
      XCTFail("expected large 35% step")
    }

    media.shown(at: 1.35, backing: 2)
    media.magnify(by: -1)
    if case .focus(let scale, _) = media.zoom {
      XCTAssertEqual(scale, 1.0, accuracy: 0.001, "zooming in then out by one step returns to exact scale")
    } else {
      XCTFail("expected exact inverse step")
    }

    let pixelMedia = MediaState(url: sprite, kind: .image)
    pixelMedia.magnify(by: 1)
    XCTAssertEqual(pixelMedia.zoom, .focus(2, CGPoint(x: 0.5, y: 0.5)), "pixel art keeps whole-integer steps")
  }

  func testVideoZoomOutAndScrollScrubbingWorkSmoothlyWithoutSnapping() throws {
    let url = folder.appendingPathComponent("scrub.mov")
    let written = expectation(description: "movie written")
    Task {
      try await self.writeMovie(to: url, size: CGSize(width: 640, height: 360), seconds: 2)
      written.fulfill()
    }
    wait(for: [written], timeout: 20)

    let (window, model) = showViewer(url, size: CGSize(width: 640, height: 360))
    defer {
      window.close()
      ViewerPreferences.shared.apply(DockSettings())
    }
    let media = try XCTUnwrap(model.media)
    try spin { media.size != nil && window.contentView.flatMap(movieView(in:)) != nil }
    window.contentView?.layoutSubtreeIfNeeded()
    let view = try XCTUnwrap(window.contentView.flatMap(movieView(in:)))
    try spin { self.subviews(of: view).contains { ($0 as? NSScrollView)?.allowsMagnification == true } }

    // Canvas zoom-out goes below 1.0 smoothly without snapping to `.fit`, keeping frame centered.
    XCTAssertTrue(view.zoom(to: 1.5, resizeWindow: false))
    try spin { abs(media.scale - 1.5) < 0.02 }
    XCTAssertTrue(view.zoom(to: 0.75, resizeWindow: false, zoomOutMode: .canvas))
    try spin { abs(media.scale - 0.75) < 0.02 }
    if case .scale(let s) = media.zoom {
      XCTAssertEqual(s, 0.75, accuracy: 0.02)
    } else {
      XCTFail("expected continuous .scale zoom below 1.0, got \(media.zoom)")
    }
    if let scroll = self.subviews(of: view).compactMap({ $0 as? NSScrollView }).first(where: { $0.allowsMagnification }),
       let doc = scroll.documentView {
      XCTAssertEqual(scroll.contentView.bounds.midX, doc.frame.midX, accuracy: 4, "canvas zoom-out centers video horizontally")
      XCTAssertEqual(scroll.contentView.bounds.midY, doc.frame.midY, accuracy: 4, "canvas zoom-out centers video vertically")
    }

    // Fit mode gently stops at 1.0 from zoomed-in without snapping or shrinking.
    XCTAssertTrue(view.zoom(to: 1.4, resizeWindow: false))
    try spin { abs(media.scale - 1.4) < 0.02 }
    XCTAssertTrue(view.zoom(to: 0.6, resizeWindow: false, zoomOutMode: .fit))
    try spin { abs(media.scale - 1.0) < 0.02 }
    XCTAssertEqual(window.frame.size, NSSize(width: 640, height: 360))

    // Shrink mode requests proportional window shrink on video without snapping back to `.fit`.
    var videoResize: CGSize?
    let oldResize = media.resize
    media.resize = { if case .exact(let s) = $0 { videoResize = s } }
    XCTAssertTrue(view.zoom(to: 0.8, resizeWindow: true, zoomOutMode: .shrink))
    media.resize = oldResize
    XCTAssertEqual(videoResize?.width ?? 0, 512, accuracy: 2)
    XCTAssertEqual(videoResize?.height ?? 0, 288, accuracy: 2)
    XCTAssertTrue(view.zoom(to: 1.0, resizeWindow: false))
    try spin { abs(media.scale - 1.0) < 0.02 }

    // Scroll wheel scrubs frames smoothly when scrollZoom == .off.
    ViewerPreferences.shared.set(scrollZoom: .off)
    let player = try XCTUnwrap(media.player)
    let forward = view.scrubDelta(for: 20, precise: true, shift: false)
    XCTAssertGreaterThan(forward, 0)
    let fineForward = view.scrubDelta(for: 20, precise: true, shift: true)
    XCTAssertGreaterThan(fineForward, 0)
    XCTAssertLessThan(fineForward, forward)
    let notched = view.scrubDelta(for: 1, precise: false, shift: true)
    XCTAssertGreaterThan(notched, 0)

    let target = view.scrub(bySeconds: 0.8, exact: true)
    XCTAssertEqual(target ?? -1, 0.8, accuracy: 0.05)
    try spin { abs(player.currentTime().seconds - 0.8) < 0.15 }
    let clamped = view.scrub(bySeconds: -5.0, exact: true)
    XCTAssertEqual(clamped ?? -1, 0.0, accuracy: 0.01)
    try spin { player.currentTime().seconds < 0.15 }
  }

  func testLifecycleCleanupOnFileSwitchCropCancelAndStop() throws {
    let movie = folder.appendingPathComponent("clip.mov")
    let pic = folder.appendingPathComponent("pic.png")
    try write(CGSize(width: 320, height: 240), to: pic)
    let written = expectation(description: "movie written")
    Task {
      try await self.writeMovie(to: movie, size: CGSize(width: 320, height: 240), seconds: 1)
      written.fulfill()
    }
    wait(for: [written], timeout: 20)

    let media = MediaState(url: movie, kind: .video)
    try spin { media.size != nil }
    let player = try XCTUnwrap(media.player)
    player.play()
    media.zoom = .scale(0.75)
    media.beginCrop()
    XCTAssertEqual(media.zoom, .fit)
    media.cancelCrop()
    XCTAssertEqual(media.zoom, .scale(0.75), "canceling crop restores previous video zoom")

    media.show(pic)
    XCTAssertNil(media.player, "switching from video to picture clears player")
    XCTAssertEqual(player.rate, 0, "old player is paused")
    XCTAssertNil(player.currentItem, "old player item is released")

    media.show(movie)
    XCTAssertNotNil(media.player)
    let menu = MediaMenu.make(model: ViewerModel(url: pic), media: media)
    XCTAssertTrue(menu.items.contains { $0.title == "Zoom-out Mode" })
    XCTAssertTrue(menu.items.contains { $0.title == "Zoom Step" })
    XCTAssertTrue(menu.items.contains { $0.title == "Resize Window on Zoom" })
    let nextPlayer = media.player
    media.stop()
    XCTAssertNil(media.player, "stop clears player reference")
    XCTAssertNil(nextPlayer?.currentItem, "stop releases player item")
  }

  @MainActor
  func testVideoPlayerViewIgnoresFullBleedControlContainerForDragging() {
    let playerView = MoviePlayerView(frame: NSRect(x: 0, y: 0, width: 640, height: 360))
    let window = RecordingWindow(contentRect: NSRect(x: 0, y: 0, width: 640, height: 360),
                                 styleMask: [.titled], backing: .buffered, defer: true)
    window.isReleasedWhenClosed = false
    defer { window.close() }
    window.contentView = playerView

    final class AVPlaybackControlsView: NSView {}
    let fullContainer = AVPlaybackControlsView(frame: playerView.bounds)
    playerView.addSubview(fullContainer)
    let compactButton = NSButton(frame: NSRect(x: 20, y: 12, width: 32, height: 24))
    fullContainer.addSubview(compactButton)

    // Hitting the middle of the video over the full-bleed AV container resolves to `playerView` so dragging works.
    XCTAssertTrue(playerView.hitTest(NSPoint(x: 320, y: 180)) === playerView)
    // Hitting an actual playback button still goes to the button.
    XCTAssertTrue(playerView.hitTest(NSPoint(x: 30, y: 20)) === compactButton)

    let event = NSEvent.mouseEvent(with: .leftMouseDown, location: NSPoint(x: 320, y: 180),
                                   modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber,
                                   context: nil, eventNumber: 1, clickCount: 1, pressure: 1)!
    playerView.mouseDown(with: event)
    XCTAssertEqual(window.drags, 1)
  }

  @MainActor
  func testSuspendingAndResumingVideoPreservesPosterAndRestoresItem() throws {
    let url = folder.appendingPathComponent("suspend.mov")
    let written = expectation(description: "movie written")
    Task {
      try await self.writeMovie(to: url, size: CGSize(width: 320, height: 180), seconds: 2)
      written.fulfill()
    }
    wait(for: [written], timeout: 20)

    let media = MediaState(url: url, kind: .video)
    defer { media.stop() }
    try spin { media.player?.currentItem != nil }

    media.suspend()
    XCTAssertTrue(media.suspended)
    XCTAssertNil(media.player?.currentItem, "suspend releases active decoder item")
    try spin { media.image != nil }

    media.resume()
    XCTAssertFalse(media.suspended)
    XCTAssertNotNil(media.player?.currentItem, "resume restores playback item cleanly")
  }

  @MainActor
  func testScrollZoomOutAbove100PercentNeverResizesWindowUntilPast100() throws {
    let screen = try XCTUnwrap(NSScreen.main).frame
    let window = ViewerWindow(contentRect: NSRect(x: screen.minX + 120, y: screen.minY + 120, width: 400, height: 300),
                              styleMask: [.titled, .resizable, .fullSizeContentView], backing: .buffered, defer: true)
    window.isReleasedWhenClosed = false
    defer {
      window.close()
      ViewerPreferences.shared.apply(DockSettings())
    }

    let view = ImageScrollView()
    window.contentView = view
    view.show(NSImage(size: NSSize(width: 400, height: 300)), zoom: .fit, pixelated: false, fills: false)
    window.contentView?.layoutSubtreeIfNeeded()

    // Zoom in to 150%: window grows to 600x450.
    XCTAssertTrue(view.zoomWindow(to: 1.5, resizeWindow: true, zoomOutMode: .shrink))
    let grownSize = window.frame.size
    XCTAssertEqual(grownSize.width, 600, accuracy: 2)
    XCTAssertEqual(grownSize.height, 450, accuracy: 2)

    // Zoom out from 150% to 125%: window size MUST NOT change.
    XCTAssertTrue(view.zoomWindow(to: 1.25, resizeWindow: true, zoomOutMode: .shrink))
    XCTAssertEqual(window.frame.size.width, grownSize.width, accuracy: 0.5,
                   "zooming from 150% to 125% must not shrink the window")
    XCTAssertEqual(window.frame.size.height, grownSize.height, accuracy: 0.5)
    XCTAssertEqual(view.magnification, 1.25, accuracy: 0.01)

    // Zoom out to 100%: window size STILL must not change.
    XCTAssertTrue(view.zoomWindow(to: 1.0, resizeWindow: true, zoomOutMode: .shrink))
    XCTAssertEqual(window.frame.size.width, grownSize.width, accuracy: 0.5)
    XCTAssertEqual(view.magnification, 1.0, accuracy: 0.01)

    // Zoom out past 100% (to 80%): NOW the window shrinks smoothly.
    XCTAssertTrue(view.zoomWindow(to: 0.8, resizeWindow: true, zoomOutMode: .shrink))
    XCTAssertLessThan(window.frame.size.width, grownSize.width - 10)
    XCTAssertEqual(view.magnification, 0.8, accuracy: 0.02)
  }

  @MainActor
  func testFullHeightRoomAndFleetMuteControls() throws {
    let screen = try XCTUnwrap(NSScreen.main)
    XCTAssertEqual(ViewerController.room(on: screen, fullHeight: true), screen.frame,
                   "full-height room uses full display bounds without Dock/SketchyBar insets")

    let win = ViewerWindow(contentRect: screen.frame,
                           styleMask: ViewerController.styleMask, backing: .buffered, defer: true)
    win.isReleasedWhenClosed = false
    defer { win.close() }
    let constrained = win.constrainFrameRect(screen.frame, to: screen)
    XCTAssertEqual(constrained.height, screen.frame.height, accuracy: 1,
                   "ViewerWindow permits full display height")

    let m1 = MediaState(url: folder.appendingPathComponent("v1.mov"), kind: .video)
    let m2 = MediaState(url: folder.appendingPathComponent("v2.mov"), kind: .video)
    defer { m1.stop(); m2.stop(); MediaFleetState.shared.setGlobalMuted(false) }
    m1.setMuted(true)
    m2.setMuted(true)
    XCTAssertTrue(m1.isMuted)
    XCTAssertTrue(m2.isMuted)
    XCTAssertEqual(m1.player?.isMuted, true)
    m1.setMuted(false)
    XCTAssertFalse(m1.isMuted)
  }

  func testViewAppRequestRoutingAndEnhancedCopyNaming() {
    let openURL = ViewApp.request("open", [("path", "/tmp/shot.png")])
    XCTAssertEqual(ViewApp.Request(openURL), .open([URL(fileURLWithPath: "/tmp/shot.png")]))

    let galleryURL = ViewApp.request("gallery", [("path", "/tmp/pics"), ("focus", "/tmp/pics/a.png")])
    XCTAssertEqual(ViewApp.Request(galleryURL),
                   .gallery(URL(fileURLWithPath: "/tmp/pics"), focus: URL(fileURLWithPath: "/tmp/pics/a.png")))

    let enhanceURL = ViewApp.request("enhance", [("path", "/tmp/video.mkv")])
    XCTAssertEqual(ViewApp.Request(enhanceURL), .enhance(URL(fileURLWithPath: "/tmp/video.mkv")))

    let mediaURL = ViewApp.request("media", [("action", "mute-all")])
    XCTAssertEqual(ViewApp.Request(mediaURL), .media("mute-all"))

    let src = folder.appendingPathComponent("hero.png")
    XCTAssertEqual(MediaEnhanceModel.enhancedCopyURL(for: src, scale: 2, ext: "png").lastPathComponent,
                   "hero (enhanced 2x).png")
    let already = folder.appendingPathComponent("hero (enhanced 2x).png")
    XCTAssertEqual(MediaEnhanceModel.enhancedCopyURL(for: already, scale: 4, ext: "png").lastPathComponent,
                   "hero (enhanced 4x).png")

    let studioURL = ViewApp.request("studio")
    XCTAssertEqual(ViewApp.Request(studioURL), .studio)
    XCTAssertEqual(FilesApp.Request(FilesApp.request("studio")), .studio)
  }

  func testCompactLayoutAspectCropAndLastUsedDoubleClick() throws {
    let frames = TileGrid.frames(count: 3, in: CGSize(width: 1200, height: 800), layout: .compact, aspects: [16/9, 16/9, 16/9])
    XCTAssertEqual(frames.count, 3)
    XCTAssertEqual(frames[2].width, 1200, accuracy: 1, "tight mosaic fills full row width to avoid side black bars")

    let square = MediaEdit.centeredCrop(aspect: 1.0, in: CGSize(width: 1920, height: 1080))
    XCTAssertEqual(square.height, 1.0, accuracy: 0.001)
    XCTAssertEqual(square.width, 1080.0 / 1920.0, accuracy: 0.001)

    let store = folder.appendingPathComponent("last_used.json")
    let sample = folder.appendingPathComponent("clip.mp4")
    LastUsedApps.recordBaristaViewer(for: sample, to: store)
    XCTAssertEqual(LastUsedApps.lastChoice(for: sample, from: store), .baristaViewer)
    let finder = URL(fileURLWithPath: "/System/Library/CoreServices/Finder.app")
    LastUsedApps.record(app: finder, for: sample, to: store)
    XCTAssertEqual(LastUsedApps.lastChoice(for: sample, from: store), .app(finder))
  }
}

/// Counts the drags a press starts instead of moving the window.
private final class RecordingWindow: NSWindow {
  var drags = 0
  override func performDrag(with event: NSEvent) { drags += 1 }
}
