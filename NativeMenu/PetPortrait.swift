import AppKit

@MainActor extension Kitten {
  var title: String { Localization.bundle.localizedString(forKey: titleKey, value: titleKey, table: nil) }

  func draw(_ pose: PetPose, resting: CGFloat) {
    guard let context = NSGraphicsContext.current?.cgContext else { return }
    let phone: PhoneFrame? = if case .phone(let frame) = pose { frame } else { nil }
    let upright = resting >= 0.5
    if phone != nil {
      draw(upright ? .phoneChest : .phoneShoulder, in: context)
    } else {
      draw(upright ? .chest : .shoulder, in: context)
    }

    context.saveGState()
    if upright {
      context.translateBy(x: phone == nil ? 2 * (resting - 1) : -2, y: 0)
      drawPortraitHead(pose, in: context)
    } else {
      drawPeekingHead(pose, phone: phone, resting: resting, in: context)
    }
    context.restoreGState()

    if let phone {
      draw(phone.layer(), in: context)
    } else {
      // The lower paw slides across as the upper paw drops to meet it.
      let tuck = resting * resting * resting
      draw(.paw, in: context, x: (4 * tuck).rounded(), y: 2 + (11 * resting).rounded())
      draw(.paw, in: context, x: (14 * resting).rounded(), y: 13)
    }
  }

  func drawPortraitHead(_ pose: PetPose, in context: CGContext) {
    context.saveGState()
    defer { context.restoreGState() }
    context.translateBy(x: 0, y: pose == .peek ? 2.0 / 3 : -pose.headDrop)
    func pair(_ layer: Layer) {
      draw(layer, in: context)
      draw(layer, in: context, x: 23, mirrored: true)
    }
    if pose.wearsHeadphones { pair(.frontBand) }
    // Reverse the view's mirror only for the coat. The dark ear stays on the left.
    let flipped = context.ctm.a < 0
    for layer in [pose == .flick ? Layer.frontFlick : .frontEars, .forehead] {
      draw(layer, in: context, x: flipped ? 23 : 0, mirrored: flipped)
    }
    pair(.frontCheeks)
    let x: CGFloat = if case .phone = pose { 7 } else { 6 }
    drawEyes(pose, in: context, left: x, right: 23 - x, level: true)
    if pose.wearsHeadphones { pair(.frontPads) }
    if pose == .yawn { pair(.frontYawn) }
  }

  private func drawPeekingHead(_ pose: PetPose, phone: PhoneFrame?, resting: CGFloat, in context: CGContext) {
    let shift = phone == nil ? 2 * resting + CGFloat(pose.gaze) * 2 / 3 : 2 * resting - 1
    context.translateBy(x: shift, y: -pose.headDrop)
    if pose.wearsHeadphones { draw(.sideBand, in: context) }
    let flipped = context.ctm.a < 0
    let ears: Layer
    switch (resting >= 0.25, pose == .flick) {
    case (false, false): ears = flipped ? .leftEars : .sideEars
    case (true, false): ears = flipped ? .leftTurn : .turnEars
    case (false, true): ears = flipped ? .leftFlick : .flickEars
    case (true, true): ears = flipped ? .leftTurnFlick : .turnFlick
    }

    let edge: CGFloat = phone == nil ? 2 : 1
    let reach: CGFloat = pose == .peek ? 3 : pose == .lean ? 2 : 0
    draw(ears, in: context, x: reach, edge: edge)
    let animatedEyes = pose.wearsHeadphones || pose.dozing || pose.gaze != 0 || phone != nil
    let cheeks: Layer = animatedEyes ? .sideCheeks : pose == .blink ? .sideBlink : pose == .happy ? .sideHappy : .sideIdle
    draw(cheeks, in: context, x: reach, edge: edge)
    draw(pose == .yawn ? .sideYawn : .sideMouth, in: context, x: reach, edge: edge)
    if animatedEyes {
      drawEyes(pose, in: context, left: phone == nil ? 5 : 6, right: 12, level: false)
    }
    if pose.wearsHeadphones {
      draw(.sidePad, in: context, y: 7)
      draw(.sidePad, in: context, x: 19, y: 9, mirrored: true)
    }
  }

  private func drawEyes(_ pose: PetPose, in context: CGContext, left: CGFloat, right: CGFloat, level: Bool) {
    let lift: CGFloat = if case .phone(let frame) = pose, frame.liftedGaze { 1 } else { 0 }
    for (x, y, mirror) in [(left, CGFloat(8), false), (right, level ? 8 : 9, level)] {
      if pose == .blink || pose == .phone(.blink) {
        draw(.blink, in: context, x: x, y: y + 1, mirrored: mirror)
      } else if pose == .happy {
        draw(.smile, in: context, x: x, y: y, mirrored: mirror)
      } else if pose.wearsHeadphones || pose.dozing {
        // The middle of each relaxed eyelid drops by one pixel on the 3× grid.
        for i in 0...2 {
          draw(.lidPixel, in: context, x: x + CGFloat(mirror ? -i : i), y: y + 1 + (i == 1 ? 1.0 / 3 : 0))
        }
      } else {
        draw(.eye, in: context, x: x + CGFloat(pose.gaze), y: y - lift, mirrored: mirror)
      }
    }
  }
}
