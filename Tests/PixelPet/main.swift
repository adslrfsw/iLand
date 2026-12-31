import AppKit

let app = NSApplication.shared
app.setActivationPolicy(.accessory)
let suite = "iLand.PetTest." + UUID().uuidString
let defaults = UserDefaults(suiteName: suite)!
defer { defaults.removePersistentDomain(forName: suite) }
let pet = PixelPet(defaults: defaults)
precondition(pet.side == .right && pet.skin.id == Kitten.bundled[0].id)
let row = CGRect(x: 100, y: 0, width: 330, height: 38)
pet.position(beside: row, notchWidth: 220, progress: 0)
precondition(pet.frame.midX > row.maxX && pet.frame.minX == row.maxX - 3 && pet.offset > 0)
for step in 0...20 {
  let progress = CGFloat(step) / 20
  pet.position(beside: row, notchWidth: 220, progress: progress)
  precondition(pet.frame.minX > row.midX + 110 && pet.frame.maxY == row.maxY)
}
let right = pet.frame
precondition(pet.resting == 1 && pet.alphaValue == 1 && pet.hitTest(.zero) == nil)
pet.position(beside: row.insetBy(dx: 55, dy: 0), notchWidth: 220, progress: 1)
precondition(pet.frame == right)
pet.select(side: .left)
pet.position(beside: row, notchWidth: 220, progress: 1)
precondition(pet.frame.maxX == row.midX * 2 - right.minX)
pet.position(beside: row, notchWidth: 220, progress: 0)
precondition(pet.frame.midX < row.minX && pet.frame.maxX == row.minX + 3 && pet.offset < 0)
precondition(pet.resting == 0)
pet.select(skin: Kitten.bundled[1])
let restored = PixelPet(defaults: defaults)
precondition(restored.side == .left && restored.skin.id == pet.skin.id)
pet.select(side: .hidden)
precondition(pet.isHidden && pet.offset == 0)
let hidden = PixelPet(defaults: defaults)
precondition(hidden.side == .hidden && hidden.isHidden && hidden.offset == 0)
hidden.select(side: .right)
precondition(!hidden.isHidden && hidden.offset > 0)

@MainActor func render(_ skin: Kitten, _ pose: PetPose, resting: CGFloat,
                       mirrored: Bool = false) -> NSBitmapImageRep {
  let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 72, pixelsHigh: 60,
    bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
    colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
  NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
  if mirrored { NSGraphicsContext.current?.cgContext.translateBy(x: 72, y: 0) }
  NSGraphicsContext.current?.cgContext.scaleBy(x: mirrored ? -3 : 3, y: 3)
  NSGraphicsContext.current?.cgContext.setShouldAntialias(false)
  skin.draw(pose, resting: resting)
  NSGraphicsContext.current = nil
  return bitmap
}

extension NSBitmapImageRep {
  func pixel(_ x: Int, _ y: Int) -> NSColor? { colorAt(x: x * 3 + 1, y: y * 3 + 1) }
}

// Exercise an edited artist catalog independently of the installed application.
@MainActor func checkArtwork() throws {
  let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
  defer { try? FileManager.default.removeItem(at: folder) }
  try FileManager.default.copyItem(at: Bundle.main.resourceURL!.appending(path: "Kitten"), to: folder)
  let file = folder.appending(path: "catalog.json")
  var catalog = try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as! [String: Any]
  var skins = catalog["skins"] as! [[String: String]]
  let original = render(Kitten.bundled[0], .idle, resting: 1)
  skins[0]["patch"] = "2678ab"
  skins.swapAt(0, 1)
  catalog["skins"] = skins
  try JSONSerialization.data(withJSONObject: catalog).write(to: file)
  let edited = try Kitten.load(from: folder)
  let changed = render(edited[1], .idle, resting: 1)
  precondition(edited[1].id == Kitten.bundled[0].id && edited[1].title == Kitten.bundled[0].title)
  precondition(changed.pixel(4, 3) != original.pixel(4, 3) && changed.pixel(19, 3) == original.pixel(19, 3))
  skins[1]["id"] = skins[0]["id"]
  catalog["skins"] = skins
  try JSONSerialization.data(withJSONObject: catalog).write(to: file)
  do {
    _ = try Kitten.load(from: folder)
    preconditionFailure("Duplicate IDs would make saved skin selection ambiguous")
  } catch Kitten.AssetError.invalidCatalog {}
}
try checkArtwork()
print("PASS: packaged pet layers, palette edits and stable skin identity after reordering")

var samples = Set<Data>()
for skin in Kitten.bundled {
  precondition(skin.thumbnail.size == NSSize(width: 24, height: 20))
  var idle: NSBitmapImageRep?
  for pose in [PetPose.idle, .blink, .flick, .lean, .peek, .happy, .listening, .nod, .deepNod] {
    let bitmap = render(skin, pose, resting: 0)
    precondition(bitmap.colorAt(x: 23 * 3 + 1, y: 19 * 3 + 1)?.alphaComponent == 0)
    precondition(bitmap.colorAt(x: 1 * 3 + 1, y: 14 * 3 + 1)?.alphaComponent == 1)
    precondition(bitmap.colorAt(x: 1 * 3 + 1, y: 3 * 3 + 1)?.alphaComponent == 1)
    if pose == .idle { idle = bitmap }
    if let idle, [.listening, .nod, .deepNod].contains(pose) {
      let drop = pose == .deepNod ? 2 : pose == .nod ? 1 : 0
      // The center of each relaxed eyelid starts one backing pixel lower.
      for (x, y) in [(5, 9), (12, 10)] {
        let top = y * 3 + drop
        let ink = bitmap.colorAt(x: x * 3, y: top)
        precondition(bitmap.colorAt(x: x * 3 + 3, y: top) != ink)
        precondition(bitmap.colorAt(x: x * 3 + 3, y: top + 1) == ink)
      }
      // Ears, markings, nose and muzzle follow the same face through every nod.
      for (x, y) in [(5, 1), (7, 5), (16, 4), (10, 10), (7, 12), (9, 13), (11, 15)] {
        precondition(bitmap.colorAt(x: x * 3 + 1, y: y * 3 + 1 + drop) == idle.colorAt(x: x * 3 + 1, y: y * 3 + 1))
      }
      for top in [2, 13] {
        for (x, y) in [(2, 1), (1, 2), (4, 3), (3, 4)] {
          precondition(bitmap.colorAt(x: x, y: top + y) == idle.colorAt(x: x, y: top + y))
        }
      }
    }
    // The shoulder should bridge the lower paw and cheek throughout the nod.
    for y in 13...16 {
      for x in 5...8 { precondition(bitmap.colorAt(x: x * 3 + 1, y: y * 3 + 1)?.alphaComponent == 1) }
    }
    precondition(samples.insert(bitmap.representation(using: .png, properties: [:])!).inserted)
  }
  let resting = render(skin, .idle, resting: 1)
  let patch = idle!.pixel(8, 5), cream = idle!.pixel(12, 5)
  let ink = idle!.pixel(5, 1)
  precondition(patch != cream && patch != ink && cream != ink)
  let poses: [PetPose] = [.idle, .blink, .flick, .peek, .happy, .glanceLeft, .glanceRight,
                          .yawn, .asleep, .listening, .nod, .deepNod]
  for left in [false, true] {
    // Both ears and eyes are level once the paws have settled.
    let front = render(skin, .idle, resting: 1, mirrored: left)
    for x in [4, 19] { precondition(front.pixel(x, 1) == ink) }
    for x in [7, 16] {
      precondition(front.pixel(x, 7) != ink && front.pixel(x, 8) == ink && front.pixel(x, 10) == ink)
    }
    // Changing edges should change the tilt without swapping coat colours.
    let side = render(skin, .idle, resting: 0, mirrored: left)
    precondition(side.pixel(7, 5) == patch && side.pixel(16, 5) == cream)
    for pose in poses + PhoneFrame.allCases.map(PetPose.phone) {
      let bitmap = render(skin, pose, resting: 1, mirrored: left)
      let shift = if case .phone = pose { left ? 2 : -2 } else { 0 }
      precondition(bitmap.pixel(4 + shift, 3) == patch && bitmap.pixel(19 + shift, 3) == cream,
                   "Ear colour mismatch in \(skin.id) \(pose), left=\(left)")
    }
  }
  for pose in poses {
    let bitmap = render(skin, pose, resting: 1)
    // Both paws stay planted under the chin through glances, yawns and nods.
    for x in [6, 17] {
      for y in 14...18 {
        let sample = bitmap.colorAt(x: x * 3 + 1, y: y * 3 + 1)
        precondition(sample?.alphaComponent == 1 && sample == resting.colorAt(x: x * 3 + 1, y: y * 3 + 1))
      }
    }
    precondition(bitmap.colorAt(x: 1, y: 1)?.alphaComponent == 0)
    precondition(samples.insert(bitmap.representation(using: .png, properties: [:])!).inserted)
  }
}
print("PASS: pet placement, preferences and \(samples.count) distinct skin frames")
precondition(PetPose.music(at: 0) == .listening)
precondition(PetPose.music(at: 0.235) == .nod)
precondition(PetPose.music(at: 0.47) == .deepNod)
pet.setActivity(.music)
precondition(pet.activity == .music && pet.pose == .listening)
pet.setActivity(.idle)
precondition(pet.activity == .idle && pet.pose == .idle)
print("PASS: listening, nod and pause")

var phoneFrames = Set<Data>()
for skin in Kitten.bundled {
  for resting: CGFloat in [0, 1] {
    let still = render(skin, .phone(.watching), resting: resting)
    for frame in PhoneFrame.allCases {
      let bitmap = render(skin, .phone(frame), resting: resting)
      // The earpiece and home indicator stay fixed as the video moves under the paw.
      for y in [8, 17] {
        let pixel = bitmap.colorAt(x: 19 * 3 + 1, y: y * 3 + 1)
        precondition(pixel?.alphaComponent == 1 && pixel == still.colorAt(x: 19 * 3 + 1, y: y * 3 + 1))
      }
      if frame == .drag {
        precondition(bitmap.colorAt(x: 18 * 3, y: 9 * 3) != still.colorAt(x: 18 * 3, y: 9 * 3))
      }
      precondition(phoneFrames.insert(bitmap.representation(using: .png, properties: [:])!).inserted)
    }
  }
}
pet.setActivity(.shortVideo, newClip: true)
precondition(pet.isHidden && pet.pose == .phone(.watching))
pet.setActivity(.idle)
print("PASS: \(phoneFrames.count) distinct phone frames, fixed bezel and scrolling screen")

for start in [PetSide.left, .right] {
  let opposite: PetSide = start == .left ? .right : .left
  var slide = PetSlide(start)
  slide.select(opposite, at: 0)
  slide.advance(at: 0.025)
  precondition(slide.edge == start && slide.reveal == 0.5)
  slide.advance(at: 0.050)
  precondition(slide.edge == opposite && slide.reveal == 0)
  slide.advance(at: 0.060)
  precondition(slide.reveal > 0 && slide.reveal < 1)
  slide.advance(at: 0.125)
  precondition(slide.finished && slide.reveal == 1)
  slide.select(.hidden, at: 1)
  slide.advance(at: 1.05)
  precondition(slide.finished && slide.edge == .hidden && slide.reveal == 0)
  slide.select(start, at: 2)
  slide.advance(at: 2.03)
  let partial = slide.reveal
  precondition(slide.edge == start && partial > 0 && partial < 1)
  slide.select(opposite, at: 2.03)
  precondition(slide.reveal == partial)
  slide.advance(at: 2.04)
  precondition(slide.reveal < partial)
  slide.select(start, at: 2.04)
  slide.advance(at: 2.12)
  precondition(slide.finished && slide.edge == start && slide.reveal == 1)

  // The first display callback may arrive after the cat has changed sides.
  slide.select(opposite, at: 3)
  slide.advance(at: 3.09)
  precondition(slide.edge == opposite && slide.reveal > 0.5)
  slide.advance(at: 3.125)
  precondition(slide.finished)
}
print("PASS: 125 ms pet switch, delayed frames, hiding and smooth reversals")
