import AppKit

final class GhostTextView: NSView {
    private var text = NSAttributedString()
    private var textRect = CGRect.zero
    private var clip = CGRect.zero
    private var backdrops: [GhostBackdrop] = []
    private(set) var hint: GhostHint?

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override var isFlipped: Bool { true }

    func update(text: NSAttributedString, in rect: CGRect, clip: CGRect, backdrops: [GhostBackdrop], hint: GhostHint?) {
        guard rect != textRect || clip != self.clip || backdrops != self.backdrops || hint != self.hint || !text.isEqual(to: self.text)
        else { return }
        self.hint = hint
        self.text = text
        textRect = rect
        self.clip = clip
        self.backdrops = backdrops
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        for backdrop in backdrops {
            backdrop.color.setFill()
            backdrop.rect.fill()
        }
        clip.clip()
        text.draw(with: textRect, options: [.usesLineFragmentOrigin])
        if let hint {
            Keycap.drawOutlined(hint.key, at: hint.origin, color: hint.color)
        }
    }
}
