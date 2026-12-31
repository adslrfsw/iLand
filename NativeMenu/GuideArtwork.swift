import SwiftUI

// The illustration shares the island's sprites. It never touches the player or
// generates a real menu event while demonstrating a gesture.
struct GuideArtwork: View {
  @ObservedObject var guide: FirstRunGuide
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @State private var pose = PetPose.idle
  @State private var landed = false
  @State private var raised = false

  var body: some View {
    ZStack {
      Sunset()
      switch guide.step {
      case .welcome: greeting(success: false)
      case .tour: tour
      case .collect:
        if guide.collected && guide.trusted {
          greeting(success: true)
        } else if guide.trusted && !guide.needsSnapshotAccess {
          gesture
        } else {
          Image(systemName: guide.needsSnapshotAccess ? "camera.viewfinder" : "accessibility").font(.system(size: 56, weight: .medium))
            .frame(width: 94, height: 94).foregroundStyle(.white)
            .background(.black, in: RoundedRectangle(cornerRadius: 26))
            .shadow(color: .black.opacity(0.15), radius: 10, y: 7)
        }
      case .pet: companion
      }
    }
    .accessibilityHidden(true)
  }

  private func greeting(success: Bool) -> some View {
    let scale: CGFloat = success ? 4 : 5
    return ZStack {
      Capsule().fill(.black).frame(width: 40 * scale, height: 7 * scale)
        .shadow(color: .black.opacity(0.18), radius: 8, y: 7)
        .overlay(alignment: .trailing) {
          Circle().fill(Color(white: 0.12)).frame(width: 10, height: 10).padding(.trailing, 14)
        }
        .offset(y: 10 * scale)
      Image(nsImage: guide.owner.pet.skin.sprite(success ? .happy : pose, scale: scale))
        .interpolation(.none).offset(y: raised ? -scale : 0)
      Canvas { context, _ in
        for (y, row) in [".##.##.", "#######", "#######", ".#####.", "..###..", "...#..."].enumerated() {
          for (x, c) in row.enumerated() where c == "#" {
            let square = CGRect(x: x * 4, y: y * 4, width: 4, height: 4)
            context.fill(Path(square), with: .color(Color(red: 0.98, green: 0.24, blue: 0.36)))
          }
        }
      }
      .frame(width: 28, height: 24)
      .offset(x: 12 * scale, y: (raised ? -10 : -8) * scale)
    }
    .offset(y: -2 * scale)
    .task(id: reduceMotion) {
      raised = false
      pose = .idle
      guard !reduceMotion else { return }
      do {
        try await Task.sleep(for: .milliseconds(240))
        withAnimation(.spring(duration: 0.22)) { raised = true }
        try await Task.sleep(for: .milliseconds(180))
        withAnimation(.spring(duration: 0.32)) { raised = false }
        if success { return }
        for (frame, duration) in [(PetPose.blink, 120), (.idle, 440), (.flick, 100), (.idle, 0)] {
          pose = frame
          try await Task.sleep(for: .milliseconds(duration))
        }
      } catch {}
    }
  }

  private var tour: some View {
    let zone = guide.zone
    return VStack(spacing: 14) {
      HStack {
        Image(systemName: zone == .music ? "music.note" : "gearshape")
          .foregroundStyle(zone == .icons ? .gray : .orange)
        Spacer()
        if zone == .music {
          HStack(spacing: 2) {
            ForEach([7, 14, 9, 17, 10, 5], id: \.self) { h in
              Capsule().fill(.orange).frame(width: 2, height: CGFloat(h))
            }
          }
        } else {
          Image(nsImage: IslandHeader.beamedEighthNotes).foregroundStyle(.gray)
        }
      }
      HStack(spacing: 21) {
        let symbols = zone == .music ? ["backward.fill", "play.fill", "forward.fill"]
          : ["lock.fill", "paperplane.fill", "cable.connector", "square.grid.2x2.fill"]
        ForEach(symbols, id: \.self) { name in Image(systemName: name) }
      }.font(.system(size: 18))
    }
    .foregroundStyle(.white).font(.system(size: 16))
    .padding(.horizontal, 20).frame(width: 264, height: 84)
    .background(.black, in: RoundedRectangle(cornerRadius: 24))
    .shadow(color: .black.opacity(0.18), radius: 9, y: 6)
    .overlay {
      Image(systemName: "cursorarrow").font(.system(size: 26, weight: .bold))
        .foregroundStyle(.white).shadow(color: .black.opacity(0.6), radius: 2)
        .offset(x: zone == .icons ? 6 : zone == .settings ? -92 : 106, y: -1)
    }
    .offset(y: 5)
  }

  private var gesture: some View {
    ZStack {
      Capsule().fill(.black).frame(width: 166, height: 50).offset(x: -18, y: 26)
      Image(systemName: "command").font(.system(size: 28, weight: .semibold))
        .frame(width: 56, height: 54).foregroundStyle(.black)
        .background(.white, in: RoundedRectangle(cornerRadius: 12))
        .compositingGroup().shadow(color: .black.opacity(0.25), radius: 1, y: 4)
        .offset(x: -135, y: 23)
      DropIllustration(progress: landed ? 1 : 0).offset(x: 62, y: -1)
    }
    .task(id: reduceMotion) {
      landed = reduceMotion
      guard !reduceMotion else { return }
      do {
        for _ in 0..<2 {
          landed = false
          try await Task.sleep(for: .milliseconds(520))
          withAnimation(.easeInOut(duration: 0.85)) { landed = true }
          try await Task.sleep(for: .milliseconds(1460))
        }
      } catch {}
    }
  }

  private var companion: some View {
    let pet = guide.owner.pet
    let left = pet.side == .left
    return ZStack {
      Capsule().fill(.black).frame(width: 160, height: 48)
      if pet.side != .hidden {
        Image(nsImage: pet.skin.sprite(.idle, scale: 3, resting: 0, mirrored: left))
          .interpolation(.none)
          .offset(x: left ? -104 : 104)
      }
    }.offset(y: 7)
  }
}

// Paint the coast in three-point pixels. Align the shoreline to the bottom as
// the scene changes height, keeping the sun and its reflection together.
private struct Sunset: View {
  var body: some View {
    Canvas { context, size in
      let horizon = (size.height * 0.72 / 3).rounded()
      let width = size.width / 3
      let height = size.height / 3
      context.scaleBy(x: 3, y: 3)
      func rect(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat, _ color: Color) {
        context.fill(Path(CGRect(x: x, y: y, width: w, height: h)), with: .color(color))
      }
      let sky = Gradient(colors: [Color(red: 0.37, green: 0.39, blue: 0.72),
        Color(red: 0.91, green: 0.55, blue: 0.66), Color(red: 1, green: 0.79, blue: 0.51)])
      let sea = Gradient(colors: [Color(red: 0.89, green: 0.54, blue: 0.61),
        Color(red: 0.43, green: 0.42, blue: 0.72)])
      context.fill(Path(CGRect(x: 0, y: 0, width: width, height: horizon)),
                   with: .linearGradient(sky, startPoint: .zero, endPoint: CGPoint(x: 0, y: horizon)))
      context.fill(Path(CGRect(x: 0, y: horizon, width: width, height: height - horizon)),
                   with: .linearGradient(sea, startPoint: CGPoint(x: 0, y: horizon), endPoint: CGPoint(x: 0, y: height)))
      let sun = Color(red: 1, green: 0.93, blue: 0.65)
      for (row, span) in [7, 11, 15, 17, 19, 19, 21, 21, 21, 23, 23, 23, 23, 23, 21].enumerated() {
        rect(130 - CGFloat(span / 2), horizon + CGFloat(row) - 15, CGFloat(span), 1, sun)
      }
      for i in 0..<40 {
        let y = CGFloat((i * 7) % 23)
        let x = CGFloat((i * 53) % 167)
        rect(x, horizon + y, CGFloat(2 + i % 7), 1, .white.opacity(0.22))
        if i % 2 == 0 {
          rect(118 + CGFloat(i * 7 % 17), horizon + y, CGFloat(5 + i % 12), 1, sun.opacity(0.66))
        }
      }
      for (x, y) in [(21, 12), (45, 20), (56, 8), (118, 11), (143, 24), (29, 28), (91, 7)] {
        rect(CGFloat(x), CGFloat(y), 1, 1, .white.opacity(0.9))
        if x % 2 == 1 {
          rect(CGFloat(x - 1), CGFloat(y), 3, 1, .white.opacity(0.55))
          rect(CGFloat(x), CGFloat(y - 1), 1, 3, .white.opacity(0.55))
        }
      }
      for (left, rise) in [(1, 16), (29, 10), (135, 8), (114, 3)] {
        let x = CGFloat(left), y = horizon - CGFloat(rise)
        rect(x, y, 26, 1, .white.opacity(0.35))
        rect(x + 6, y - 1, 14, 1, .white.opacity(0.35))
        rect(x + 10, y - 2, 7, 1, .white.opacity(0.35))
      }
      let shade = Color(red: 0.20, green: 0.17, blue: 0.34)
      for i in 0..<10 {
        rect(0, height - CGFloat(10 - i), CGFloat(12 + 4 * i), 1, shade)
        rect(width - CGFloat(4 + 3 * i), height - CGFloat(10 - i), 34, 1, shade)
      }
      let base = height - 7
      for i in 0..<22 {
        let t = CGFloat(i) / 21
        rect(20 + (10 * t - t * t * 4).rounded(), base - CGFloat(i), i < 11 ? 3 : 2, 1, shade)
      }
      let leaves = [
        "......#####.............", "........#####....#####..", "..........####.######...",
        "....######.########.....", "..#####################.", ".####..#########..######",
        "###.....#########....###", "#......####.#.####.....#", "......###...#..###......",
        "......##........##......", "......#..........#......"
      ]
      for (y, row) in leaves.enumerated() {
        for (x, char) in row.enumerated() where char == "#" {
          rect(14 + CGFloat(x), base - 27 + CGFloat(y), 1, 1, shade)
        }
      }
    }
  }
}

private struct DropIllustration: View, Animatable {
  nonisolated var progress: CGFloat
  nonisolated var animatableData: CGFloat {
    get { progress }
    set { progress = newValue }
  }

  var body: some View {
    // Both control points sit directly under the icon. Start vertically before
    // moving left, just as the Command-drag recognizer requires.
    Path { path in
      let bend = CGPoint(x: 160, y: 54)
      path.move(to: CGPoint(x: 160, y: 0))
      path.addCurve(to: CGPoint(x: 0, y: 54), control1: bend, control2: bend)
    }
    .stroke(.white.opacity(0.8), style: StrokeStyle(lineWidth: 2, lineCap: .round, dash: [2, 6]))
    .frame(width: 160, height: 54)
    .overlay {
      Image(systemName: "paperplane.fill").font(.system(size: 23))
        .foregroundStyle(.white).shadow(color: .black.opacity(0.25), radius: 2)
        .overlay {
          Image(systemName: "cursorarrow").font(.title3.bold()).foregroundStyle(.black)
            .offset(x: 16, y: 20)
        }
        .offset(x: 80 - 160 * pow(progress, 3), y: 27 - 54 * pow(1 - progress, 3))
    }
  }
}
