import SwiftUI

/// A run or a simulator among the others.
private struct RunCard: View {
  let name: String
  let line: String
  let status: RunStatus
  let noPicture: String
  let picture: CGImage?
  let isDimmed: Bool
  let isSelected: Bool

  init(_ run: SRThing, among: [SRThing], picture: CGImage?, isSelected: Bool) {
    let isEnded = run.state == .ended
    name = run.name
    line = run.subtitleAmong(among)
    status = run.status
    noPicture = isEnded ? "No picture" : !run.simulator && run.instance == nil ? "Another version" : run.noPicture ?? ""
    self.picture = picture
    isDimmed = !isEnded && run.group?.answers != true
    self.isSelected = isSelected
  }

  var body: some View {
    VStack(spacing: 0) {
      screen
        .frame(width: 118, height: 162)
        .padding(.bottom, 5)
      Text(name).font(.body.weight(.semibold)).truncationMode(.middle)
      place
      HStack(spacing: 3) {
        if let symbol = status.symbol {
          Image(systemName: symbol).foregroundStyle(status.tint).imageScale(.medium)
        } else {
          ProgressView().controlSize(.mini)
        }
        Text(status.text).foregroundStyle(.secondary).monospacedDigit()
      }
      .font(.subheadline)
      .frame(height: 16)
    }
    .lineLimit(1)
    .padding(.horizontal, 4)
    .frame(width: HubCard.size.width, height: HubCard.size.height)
    .background(isSelected ? Color.accentColor.opacity(0.18) : .clear, in: .rect(cornerRadius: 12))
    .overlay {
      if isSelected {
        RoundedRectangle(cornerRadius: 12).strokeBorder(Color.accentColor, lineWidth: 2)
      }
    }
    .opacity(isDimmed ? 0.55 : 1)
  }

  @ViewBuilder private var screen: some View {
    if let picture {
      let shape = Double(picture.width) / Double(picture.height)
      let shortSide = min(118, 162 * shape) * min(1, 1 / shape)
      let isPhone = shape < 0.6 || shape > 1.6
      Image(decorative: picture, scale: 1)
        .resizable()
        .scaledToFit()
        .clipShape(.rect(cornerRadius: shortSide * (isPhone ? 0.1 : 0.03), style: .continuous))
    } else {
      Text(noPicture)
        .font(.subheadline)
        .foregroundStyle(.secondary)
        .multilineTextAlignment(.center)
        .lineLimit(3)
    }
  }

  /// A long branch gives way to what tells the run from the others there.
  private var place: some View {
    let parts = line.split(separator: " · ", maxSplits: 1)
    return ViewThatFits(in: .horizontal) {
      Text(line)
      if parts.count == 2 {
        HStack(spacing: 0) {
          Text(parts[0]).truncationMode(.head).frame(minWidth: 20, idealWidth: 20, maxWidth: .infinity, alignment: .trailing)
          Text(" · " + parts[1]).fixedSize()
        }
      }
      Text(parts.last ?? "").truncationMode(.middle).frame(maxWidth: 124)
    }
    .font(.subheadline)
    .foregroundStyle(.secondary)
    .frame(height: 14)
  }
}

/// One element for the mouse and for VoiceOver, whatever is drawn in it.
private final class RunBox: NSView {
  var select: () -> Void = {}
  var open: (() -> Void)?

  override func accessibilityPerformPress() -> Bool {
    select()
    return true
  }

  override func accessibilityChildren() -> [Any]? { [] }

  override func mouseDown(with event: NSEvent) {
    if event.clickCount == 2, let open {
      open()
    } else {
      super.mouseDown(with: event)
    }
  }

  override func hitTest(_ point: NSPoint) -> NSView? {
    super.hitTest(point) == nil ? nil : self
  }
}

final class HubCard: NSCollectionViewItem {
  static let size = NSSize(width: 132, height: 228)

  private let box = RunBox(frame: NSRect(origin: .zero, size: size))
  private let content = NSHostingView(rootView: AnyView(EmptyView()))
  private var run: SRThing?
  private var among: [SRThing] = []
  private var endPicture: (path: String, image: CGImage?)?

  override func loadView() {
    content.frame = box.bounds
    content.autoresizingMask = [.width, .height]
    content.sizingOptions = []
    box.addSubview(content)
    box.setAccessibilityElement(true)
    box.setAccessibilityRole(.group)
    view = box
  }

  override var isSelected: Bool {
    didSet { draw() }
  }

  func show(_ run: SRThing, among: [SRThing], select: @escaping () -> Void, open: @escaping () -> Void, quit: @escaping () -> Void) {
    self.run = run
    self.among = among
    let isEnded = run.state == .ended
    let owner = run.simulator ? "" : "Started by " + run.ownerText
    let detail = run.problem ?? (run.exit["why"] ?? run.exit["reason"]) as? String ?? owner
    box.toolTip = "\(run.details)\n\(run.status.text)\n\(detail)"
    box.setAccessibilityLabel(box.toolTip)
    box.select = select
    box.open = run.canOpen || isEnded ? open : nil
    var actions: [NSAccessibilityCustomAction] = []
    if box.open != nil {
      actions.append(action(isEnded ? "Show Details" : "Open", open))
    }
    if run.canQuit {
      actions.append(action(run.quitTitle, quit))
    }
    box.setAccessibilityCustomActions(actions)
    draw()
  }

  private func action(_ name: String, _ perform: @escaping () -> Void) -> NSAccessibilityCustomAction {
    NSAccessibilityCustomAction(name: name) {
      perform()
      return true
    }
  }

  private func draw() {
    box.setAccessibilitySelected(isSelected)
    if let run {
      content.rootView = AnyView(RunCard(run, among: among, picture: picture(of: run), isSelected: isSelected))
    }
  }

  private func picture(of run: SRThing) -> CGImage? {
    guard run.state == .ended, let path = run.info["picture"] as? String else {
      return run.picture
    }
    if endPicture?.path != path {
      endPicture = (path, NSImage(contentsOfFile: path)?.cgImage(forProposedRect: nil, context: nil, hints: nil))
    }
    return endPicture?.image
  }
}

/// Above a section: its title, or what is wrong with it or folded in it and a button for that.
final class HubHeaderView: NSView, NSCollectionViewElement {
  let disclosure = NSButton(title: "", target: nil, action: nil)
  let action = NSButton(title: "", target: nil, action: nil)
  private let label = NSTextField(labelWithString: "")
  private var toggle: () -> Void = {}
  private var act: () -> Void = {}

  override init(frame: NSRect) {
    super.init(frame: frame)
    setAccessibilityElement(true)
    setAccessibilityRole(.group)
    disclosure.bezelStyle = .disclosure
    disclosure.setButtonType(.onOff)
    disclosure.target = self
    disclosure.action = #selector(pressDisclosure)
    action.target = self
    action.action = #selector(pressAction)
    action.setContentCompressionResistancePriority(.required, for: .horizontal)
    label.lineBreakMode = .byTruncatingMiddle
    label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    let stack = NSStackView(views: [disclosure, label, action])
    stack.translatesAutoresizingMaskIntoConstraints = false
    addSubview(stack)
    NSLayoutConstraint.activate([
      stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 20),
      stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -20),
      stack.centerYAnchor.constraint(equalTo: centerYAnchor),
    ])
  }

  required init?(coder: NSCoder) { fatalError() }

  func show(_ section: HubSection, isOpen: Bool, toggle: @escaping () -> Void, act: @escaping () -> Void) {
    let header = section.header
    self.toggle = toggle
    self.act = act
    label.stringValue = header?.text ?? ""
    label.font = header?.isHeading == true ? .systemFont(ofSize: 12, weight: .semibold) : .monospacedDigitSystemFont(ofSize: 13, weight: .regular)
    label.textColor = section.silent == nil ? .secondaryLabelColor : .systemRed
    disclosure.isHidden = section.folded == nil
    disclosure.state = isOpen ? .on : .off
    disclosure.setAccessibilityLabel(section.folded?.first?.checkout)
    action.isHidden = header?.action == nil
    action.title = header?.action ?? ""
  }

  @objc private func pressDisclosure() { toggle() }
  @objc private func pressAction() { act() }
}
