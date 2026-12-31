enum PhoneFrame: CaseIterable {
  case watching, blink, touch, drag, flick, release

  // The paw lifts off before the next clip settles into place.
  static var cycle: [(frame: PhoneFrame, milliseconds: Int)] {
    [(.touch, 110), (.drag, 80), (.flick, 95), (.release, 125),
     (.watching, .random(in: 1600...3200)), (.blink, 125), (.watching, .random(in: 2400...4800))]
  }

  var liftedGaze: Bool { self == .flick || self == .release }

  // A clip on the website sits under the chin. In the menu bar it sits beside the face.
  func layer(centered: Bool = false) -> Kitten.Layer {
    switch self {
    case .watching, .blink: centered ? .centerPhone : .phone
    case .touch: centered ? .centerTouch : .touch
    case .drag: centered ? .centerDrag : .drag
    case .flick: centered ? .centerSwipe : .swipe
    case .release: centered ? .centerRelease : .release
    }
  }
}
