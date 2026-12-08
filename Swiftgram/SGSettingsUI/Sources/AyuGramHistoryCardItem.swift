import Foundation
import UIKit
import ImageIO
import AVFoundation
import AsyncDisplayKit
import Display
import SwiftSignalKit
import TelegramCore
import TelegramPresentationData
import AccountContext
import ItemListUI
import AvatarNode
import SGStrings

/// A downsampled image for an archived attachment, read through ImageIO so a large file never
/// lands in memory at full size.
func ayuGramArchivedImage(_ url: URL, maximumPixels: Int) -> UIImage? {
    guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else {
        return nil
    }
    let options: [CFString: Any] = [
        kCGImageSourceCreateThumbnailFromImageAlways: true,
        kCGImageSourceCreateThumbnailWithTransform: true,
        kCGImageSourceThumbnailMaxPixelSize: max(1, maximumPixels),
        kCGImageSourceShouldCacheImmediately: true
    ]
    guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
        return nil
    }
    return UIImage(cgImage: image)
}

/// Decoded previews, so a list update never decodes the same archive file twice.
private let ayuGramPreviewCache: NSCache<NSString, UIImage> = {
    let cache = NSCache<NSString, UIImage>()
    cache.countLimit = 60
    return cache
}()

/// Avatar gradients, picked by peer id so one person always gets the same pair.
private let ayuGramAvatarColors: [(UInt32, UInt32)] = [
    (0xFF516A, 0xFF885E), (0xFFA85C, 0xFFCD6A), (0x665FFF, 0x82B1FF), (0x54CB68, 0xA0DE7E),
    (0x4ACCCD, 0x00FCFD), (0x2A9EF1, 0x72D5FD), (0xD669ED, 0xE0A2F3)
]

private func ayuGramInitials(_ title: String) -> String {
    let letters = title.split(whereSeparator: { $0 == " " || $0 == "\n" })
        .prefix(2)
        .compactMap { $0.first }
        .map { String($0).uppercased() }
    return letters.isEmpty ? "?" : letters.joined()
}

private func ayuGramTextHeight(_ text: String, font: UIFont, width: CGFloat) -> CGFloat {
    guard !text.isEmpty else {
        return 0
    }
    let bounds = CGSize(width: max(1, width), height: .greatestFiniteMagnitude)
    return ceil((text as NSString).boundingRect(with: bounds, options: [.usesLineFragmentOrigin, .usesFontLeading], attributes: [.font: font], context: nil).height)
}

private func ayuGramSymbol(_ name: String, size: CGFloat, weight: UIImage.SymbolWeight = .semibold) -> UIImage? {
    UIImage(systemName: name, withConfiguration: UIImage.SymbolConfiguration(pointSize: size, weight: weight))?.withRenderingMode(.alwaysTemplate)
}

private func ayuGramEditedColor(_ theme: PresentationTheme) -> UIColor {
    theme.overallDarkAppearance ? UIColor(rgb: 0xFF9F0A) : UIColor(rgb: 0xF09000)
}

private func ayuGramAvatarPair(_ seed: Int64) -> (UIColor, UIColor) {
    let pair = ayuGramAvatarColors[Int(UInt64(bitPattern: seed) % UInt64(ayuGramAvatarColors.count))]
    return (UIColor(rgb: pair.0), UIColor(rgb: pair.1))
}

/// One list item laid out in a single main-thread pass; subclasses only describe their content.
class AyuGramHistoryBaseItem: ListViewItem, ItemListItem {
    let sectionId: ItemListSectionId
    var isAlwaysPlain: Bool { true }

    init(sectionId: ItemListSectionId) {
        self.sectionId = sectionId
    }

    func makeNode() -> AyuGramHistoryBaseNode {
        preconditionFailure()
    }

    func nodeConfiguredForParams(async: @escaping (@escaping () -> Void) -> Void, params: ListViewItemLayoutParams, synchronousLoads: Bool, neighbors: ListViewItemNeighbors, completion: @escaping (ListViewItemNode, @escaping () -> (Signal<Void, NoError>?, (ListViewItemApply) -> Void)) -> Void) {
        Queue.mainQueue().async {
            let node = self.makeNode()
            let layout = node.layoutHistory(self, params: params)
            node.contentSize = layout.contentSize
            node.insets = layout.insets
            completion(node, { (nil, { _ in }) })
        }
    }

    func updateNode(async: @escaping (@escaping () -> Void) -> Void, node: @escaping () -> ListViewItemNode, params: ListViewItemLayoutParams, neighbors: ListViewItemNeighbors, animation: ListViewItemUpdateAnimation, completion: @escaping (ListViewItemNodeLayout, @escaping (ListViewItemApply) -> Void) -> Void) {
        Queue.mainQueue().async {
            guard let node = node() as? AyuGramHistoryBaseNode else {
                return
            }
            completion(node.layoutHistory(self, params: params), { _ in })
        }
    }
}

class AyuGramHistoryBaseNode: ListViewItemNode {
    init() {
        super.init(layerBacked: false)
    }

    func layoutHistory(_ item: AyuGramHistoryBaseItem, params: ListViewItemLayoutParams) -> ListViewItemNodeLayout {
        preconditionFailure()
    }
}

// MARK: - Summary header

struct AyuGramHistorySummary: Equatable {
    var total: Int
    var deleted: Int
    var edited: Int
    var filter: Int
}

final class AyuGramHistoryHeroItem: AyuGramHistoryBaseItem {
    let data: ItemListPresentationData
    let summary: AyuGramHistorySummary
    let select: (Int) -> Void

    init(data: ItemListPresentationData, summary: AyuGramHistorySummary, sectionId: ItemListSectionId, select: @escaping (Int) -> Void) {
        self.data = data
        self.summary = summary
        self.select = select
        super.init(sectionId: sectionId)
    }

    override func makeNode() -> AyuGramHistoryBaseNode {
        AyuGramHistoryHeroNode()
    }
}

/// The header: the brand icon, a title, and three tappable counters that double as filters.
private final class AyuGramHistoryHeroNode: AyuGramHistoryBaseNode {
    private final class Tile {
        let button = UIButton(type: .custom)
        let count = UILabel()
        let label = UILabel()
    }

    private let card = UIView()
    private let iconBackground = CAGradientLayer()
    private let icon = UIImageView()
    private let title = UILabel()
    private let subtitle = UILabel()
    private let tiles = (0 ..< 3).map { _ in Tile() }
    private var select: ((Int) -> Void)?

    private let cardInset: CGFloat = 16
    private let innerInset: CGFloat = 16
    private let iconSide: CGFloat = 60
    private let tileSpacing: CGFloat = 8
    private let tileHeight: CGFloat = 64

    override init() {
        super.init()
        view.addSubview(card)
        card.layer.cornerRadius = 22
        card.layer.cornerCurve = .continuous
        card.layer.addSublayer(iconBackground)
        iconBackground.startPoint = CGPoint(x: 0, y: 0)
        iconBackground.endPoint = CGPoint(x: 1, y: 1)
        iconBackground.cornerRadius = iconSide / 2
        icon.contentMode = .center
        icon.tintColor = .white
        icon.image = ayuGramSymbol("clock.arrow.circlepath", size: 26)
        title.font = UIFont.systemFont(ofSize: 21, weight: .bold)
        title.textAlignment = .center
        subtitle.font = UIFont.systemFont(ofSize: 14)
        subtitle.textAlignment = .center
        subtitle.numberOfLines = 0
        card.addSubview(icon)
        card.addSubview(title)
        card.addSubview(subtitle)

        for (index, tile) in tiles.enumerated() {
            tile.button.layer.cornerRadius = 14
            tile.button.layer.cornerCurve = .continuous
            tile.button.tag = index
            tile.button.addTarget(self, action: #selector(tileTapped(_:)), for: .touchUpInside)
            tile.count.font = UIFont.systemFont(ofSize: 22, weight: .bold)
            tile.count.textAlignment = .center
            tile.label.font = UIFont.systemFont(ofSize: 12, weight: .semibold)
            tile.label.textAlignment = .center
            tile.label.adjustsFontSizeToFitWidth = true
            tile.label.minimumScaleFactor = 0.7
            for child in [tile.count, tile.label] {
                child.isUserInteractionEnabled = false
                tile.button.addSubview(child)
            }
            card.addSubview(tile.button)
        }
    }

    @objc private func tileTapped(_ sender: UIButton) {
        UISelectionFeedbackGenerator().selectionChanged()
        select?(sender.tag)
    }

    override func layoutHistory(_ item: AyuGramHistoryBaseItem, params: ListViewItemLayoutParams) -> ListViewItemNodeLayout {
        guard let item = item as? AyuGramHistoryHeroItem else {
            preconditionFailure()
        }
        select = item.select
        let theme = item.data.theme
        let locale = item.data.strings.baseLanguageCode
        let summary = item.summary
        let width = max(120, params.width - params.leftInset - params.rightInset - 32)
        let inner = width - innerInset * 2
        card.backgroundColor = theme.list.itemBlocksBackgroundColor

        let accent = theme.list.itemAccentColor
        iconBackground.colors = [accent.withMultipliedAlpha(0.75).cgColor, accent.cgColor]
        iconBackground.frame = CGRect(x: floor((width - iconSide) / 2), y: 20, width: iconSide, height: iconSide)
        icon.frame = iconBackground.frame

        title.text = i18n("Ayu.History", locale)
        title.textColor = theme.list.itemPrimaryTextColor
        title.frame = CGRect(x: innerInset, y: 92, width: inner, height: 26)

        subtitle.text = i18n("Ayu.HistorySubtitle", locale)
        subtitle.textColor = theme.list.itemSecondaryTextColor
        subtitle.frame = CGRect(x: innerInset, y: 122, width: inner, height: ayuGramTextHeight(subtitle.text ?? "", font: subtitle.font, width: inner))

        let counters: [(value: Int, title: String, color: UIColor)] = [
            (summary.total, i18n("Ayu.HistoryAll", locale), accent),
            (summary.deleted, i18n("Ayu.Deleted", locale), theme.list.itemDestructiveColor),
            (summary.edited, i18n("Ayu.HistoryEdited", locale), ayuGramEditedColor(theme))
        ]
        let tileWidth = floor((inner - tileSpacing * 2) / 3)
        let tileY = subtitle.frame.maxY + 18
        for (index, tile) in tiles.enumerated() {
            let counter = counters[index]
            let selected = summary.filter == index
            tile.button.frame = CGRect(x: innerInset + CGFloat(index) * (tileWidth + tileSpacing), y: tileY, width: tileWidth, height: tileHeight)
            tile.button.backgroundColor = selected ? counter.color : counter.color.withMultipliedAlpha(theme.overallDarkAppearance ? 0.18 : 0.1)
            tile.count.text = "\(counter.value)"
            tile.count.textColor = selected ? .white : counter.color
            tile.count.frame = CGRect(x: 4, y: 10, width: tileWidth - 8, height: 26)
            tile.label.text = counter.title
            tile.label.textColor = selected ? UIColor.white.withAlphaComponent(0.9) : theme.list.itemSecondaryTextColor
            tile.label.frame = CGRect(x: 4, y: 38, width: tileWidth - 8, height: 16)
            tile.button.accessibilityLabel = "\(counter.title), \(counter.value)"
            tile.button.accessibilityTraits = selected ? [.button, .selected] : .button
        }

        let height = tileY + tileHeight + innerInset
        card.frame = CGRect(x: params.leftInset + cardInset, y: 12, width: width, height: height)
        return ListViewItemNodeLayout(contentSize: CGSize(width: params.width, height: height + 12), insets: .zero)
    }
}

// MARK: - Empty state

final class AyuGramHistoryEmptyItem: AyuGramHistoryBaseItem {
    let data: ItemListPresentationData
    let text: String
    let buttonTitle: String?
    let action: () -> Void

    init(data: ItemListPresentationData, text: String, buttonTitle: String?, sectionId: ItemListSectionId, action: @escaping () -> Void) {
        self.data = data
        self.text = text
        self.buttonTitle = buttonTitle
        self.action = action
        super.init(sectionId: sectionId)
    }

    override func makeNode() -> AyuGramHistoryBaseNode {
        AyuGramHistoryEmptyNode()
    }
}

private final class AyuGramHistoryEmptyNode: AyuGramHistoryBaseNode {
    private let icon = UIImageView()
    private let title = UILabel()
    private let text = UILabel()
    private let button = UIButton(type: .system)
    private var action: (() -> Void)?

    override init() {
        super.init()
        icon.contentMode = .center
        icon.image = ayuGramSymbol("tray", size: 40, weight: .regular)
        title.font = UIFont.systemFont(ofSize: 17, weight: .semibold)
        title.textAlignment = .center
        text.font = UIFont.systemFont(ofSize: 14)
        text.textAlignment = .center
        text.numberOfLines = 0
        button.layer.cornerRadius = 12
        button.layer.cornerCurve = .continuous
        button.titleLabel?.font = UIFont.systemFont(ofSize: 16, weight: .semibold)
        button.addTarget(self, action: #selector(emptyButtonTapped), for: .touchUpInside)
        for child in [icon, title, text, button] {
            view.addSubview(child)
        }
    }

    @objc private func emptyButtonTapped() {
        action?()
    }

    override func layoutHistory(_ item: AyuGramHistoryBaseItem, params: ListViewItemLayoutParams) -> ListViewItemNodeLayout {
        guard let item = item as? AyuGramHistoryEmptyItem else {
            preconditionFailure()
        }
        action = item.action
        let theme = item.data.theme
        let x = params.leftInset + 32
        let width = max(80, params.width - params.leftInset - params.rightInset - 64)

        icon.tintColor = theme.list.itemSecondaryTextColor.withMultipliedAlpha(0.7)
        icon.frame = CGRect(x: x, y: 24, width: width, height: 48)
        title.text = i18n("Ayu.EmptyHistory", item.data.strings.baseLanguageCode)
        title.textColor = theme.list.itemPrimaryTextColor
        title.frame = CGRect(x: x, y: 82, width: width, height: 22)
        text.text = item.text
        text.textColor = theme.list.itemSecondaryTextColor
        text.frame = CGRect(x: x, y: 110, width: width, height: ayuGramTextHeight(item.text, font: text.font, width: width))

        var bottom = text.frame.maxY + 20
        if let buttonTitle = item.buttonTitle {
            button.isHidden = false
            button.setTitle(buttonTitle, for: .normal)
            button.setTitleColor(theme.list.itemCheckColors.foregroundColor, for: .normal)
            button.backgroundColor = theme.list.itemCheckColors.fillColor
            let buttonWidth = min(width, 260)
            button.frame = CGRect(x: x + floor((width - buttonWidth) / 2), y: bottom, width: buttonWidth, height: 46)
            bottom = button.frame.maxY + 20
        } else {
            button.isHidden = true
        }
        return ListViewItemNodeLayout(contentSize: CGSize(width: params.width, height: bottom), insets: .zero)
    }
}

// MARK: - Record card

final class AyuGramHistoryCardItem: AyuGramHistoryBaseItem {
    let context: AccountContext
    let data: ItemListPresentationData
    let record: AyuGramHistoryEntry
    let peer: EnginePeer?
    let openAuthor: () -> Void
    let openChat: () -> Void
    let openMedia: () -> Void
    let openMenu: () -> Void

    init(context: AccountContext, data: ItemListPresentationData, record: AyuGramHistoryEntry, peer: EnginePeer?, sectionId: ItemListSectionId, openAuthor: @escaping () -> Void, openChat: @escaping () -> Void, openMedia: @escaping () -> Void, openMenu: @escaping () -> Void) {
        self.peer = peer
        self.context = context
        self.data = data
        self.record = record
        self.openAuthor = openAuthor
        self.openChat = openChat
        self.openMedia = openMedia
        self.openMenu = openMenu
        super.init(sectionId: sectionId)
    }

    override func makeNode() -> AyuGramHistoryBaseNode {
        AyuGramHistoryCardNode()
    }
}

/// A tinted quote block: a coloured leading bar, an optional caption and the message text.
private final class AyuGramQuoteView: UIView {
    private let bar = UIView()
    private let caption = UILabel()
    private let text = UILabel()

    static let textFont = UIFont.systemFont(ofSize: 15)
    static let captionFont = UIFont.systemFont(ofSize: 12, weight: .semibold)

    /// A caption is a fixed 18 points; the text below it starts 18 points lower.
    private static let captionHeight: CGFloat = 18
    private static let verticalPadding: CGFloat = 8
    private static let leadingInset: CGFloat = 14
    private static let trailingInset: CGFloat = 10

    override init(frame: CGRect) {
        super.init(frame: frame)
        layer.cornerRadius = 10
        layer.cornerCurve = .continuous
        clipsToBounds = true
        caption.font = AyuGramQuoteView.captionFont
        text.font = AyuGramQuoteView.textFont
        text.numberOfLines = 0
        for child in [bar, caption, text] {
            addSubview(child)
        }
    }

    required init?(coder: NSCoder) {
        fatalError()
    }

    private static func textWidth(_ width: CGFloat) -> CGFloat {
        max(1, width - leadingInset - trailingInset)
    }

    static func height(caption: String?, text: String, width: CGFloat) -> CGFloat {
        let captionHeight = caption == nil ? 0 : AyuGramQuoteView.captionHeight
        return verticalPadding + captionHeight + ayuGramTextHeight(text, font: textFont, width: textWidth(width)) + verticalPadding
    }

    @discardableResult
    func update(caption captionText: String?, text value: String, color: UIColor, textColor: UIColor, dark: Bool, width: CGFloat) -> CGFloat {
        backgroundColor = color.withMultipliedAlpha(dark ? 0.16 : 0.09)
        bar.backgroundColor = color
        caption.text = captionText
        caption.textColor = color
        caption.isHidden = captionText == nil
        text.text = value
        text.textColor = textColor

        let height = AyuGramQuoteView.height(caption: captionText, text: value, width: width)
        bar.frame = CGRect(x: 0, y: 0, width: 3, height: height)
        caption.frame = CGRect(x: AyuGramQuoteView.leadingInset, y: AyuGramQuoteView.verticalPadding, width: AyuGramQuoteView.textWidth(width), height: 16)
        let textY = captionText == nil ? AyuGramQuoteView.verticalPadding : AyuGramQuoteView.verticalPadding + AyuGramQuoteView.captionHeight
        text.frame = CGRect(x: AyuGramQuoteView.leadingInset, y: textY, width: AyuGramQuoteView.textWidth(width), height: height - textY - AyuGramQuoteView.verticalPadding)
        return height
    }
}

private final class AyuGramHistoryCardNode: AyuGramHistoryBaseNode {
    private let card = UIView()
    private let avatar = CAGradientLayer()
    private let initials = UILabel()
    private let avatarNode = AvatarNode(font: avatarPlaceholderFont(size: 16))
    private let authorButton = UIButton(type: .custom)
    private let author = UILabel()
    private let chatTitle = UILabel()
    private let pill = UIView()
    private let pillIcon = UIImageView()
    private let pillText = UILabel()
    private let time = UILabel()
    private let before = AyuGramQuoteView()
    private let after = AyuGramQuoteView()
    private let preview = UIImageView()
    private let playBadge = UIVisualEffectView(effect: UIBlurEffect(style: .dark))
    private let playIcon = UIImageView()
    private let gifBadge = UILabel()
    private let fileIcon = UIImageView()
    private let fileTitle = UILabel()
    private let mediaButton = UIButton(type: .custom)
    private let separator = UIView()
    private let openButton = UIButton(type: .custom)
    private let openIcon = UIImageView()
    private let openTitle = UILabel()
    private var item: AyuGramHistoryCardItem?

    private let avatarSide: CGFloat = 40
    private let cardInset: CGFloat = 14
    private let footerHeight: CGFloat = 44

    override init() {
        super.init()
        view.addSubview(card)
        card.layer.cornerRadius = 18
        card.layer.cornerCurve = .continuous
        card.layer.addSublayer(avatar)
        card.addSubview(avatarNode.view)
        avatarNode.view.isUserInteractionEnabled = false
        avatar.startPoint = CGPoint(x: 0.5, y: 0)
        avatar.endPoint = CGPoint(x: 0.5, y: 1)
        avatar.cornerRadius = avatarSide / 2
        initials.font = UIFont.systemFont(ofSize: 15, weight: .semibold)
        initials.textColor = .white
        initials.textAlignment = .center
        author.font = UIFont.systemFont(ofSize: 16, weight: .semibold)
        author.lineBreakMode = .byTruncatingTail
        chatTitle.font = UIFont.systemFont(ofSize: 13)
        chatTitle.lineBreakMode = .byTruncatingTail
        pill.layer.cornerRadius = 11
        pillIcon.contentMode = .center
        pillText.font = UIFont.systemFont(ofSize: 12, weight: .semibold)
        pill.addSubview(pillIcon)
        pill.addSubview(pillText)
        time.font = UIFont.monospacedDigitSystemFont(ofSize: 12, weight: .regular)
        time.textAlignment = .right
        preview.contentMode = .scaleAspectFill
        preview.clipsToBounds = true
        preview.layer.cornerRadius = 12
        preview.layer.cornerCurve = .continuous
        playBadge.clipsToBounds = true
        playBadge.layer.cornerRadius = 24
        playIcon.contentMode = .center
        playIcon.tintColor = .white
        playIcon.image = ayuGramSymbol("play.fill", size: 20)
        playBadge.contentView.addSubview(playIcon)
        preview.addSubview(playBadge)
        gifBadge.text = "GIF"
        gifBadge.font = UIFont.systemFont(ofSize: 11, weight: .bold)
        gifBadge.textColor = .white
        gifBadge.textAlignment = .center
        gifBadge.backgroundColor = UIColor(white: 0, alpha: 0.5)
        gifBadge.layer.cornerRadius = 6
        gifBadge.clipsToBounds = true
        preview.addSubview(gifBadge)
        fileIcon.contentMode = .center
        fileIcon.layer.cornerRadius = 10
        fileIcon.layer.cornerCurve = .continuous
        fileIcon.image = ayuGramSymbol("doc.fill", size: 18)
        fileTitle.font = UIFont.systemFont(ofSize: 15, weight: .medium)
        fileTitle.lineBreakMode = .byTruncatingMiddle
        openIcon.contentMode = .center
        openIcon.image = ayuGramSymbol("arrow.turn.up.right", size: 14)
        openTitle.font = UIFont.systemFont(ofSize: 15, weight: .medium)
        openButton.addSubview(openIcon)
        openButton.addSubview(openTitle)

        // Insertion order is the z-order: quotes and media sit under the header and the footer.
        for child in [initials, author, chatTitle, authorButton, pill, time, before, after, preview, fileIcon, fileTitle, mediaButton, separator, openButton] {
            card.addSubview(child)
        }
        for child in [initials, author, chatTitle, pill, fileIcon, fileTitle, openIcon, openTitle] {
            child.isUserInteractionEnabled = false
        }
        authorButton.addTarget(self, action: #selector(openAuthor), for: .touchUpInside)
        mediaButton.addTarget(self, action: #selector(openMedia), for: .touchUpInside)
        openButton.addTarget(self, action: #selector(openChat), for: .touchUpInside)
        card.addGestureRecognizer(UILongPressGestureRecognizer(target: self, action: #selector(handleLongPress(_:))))
    }

    @objc private func openChat() {
        item?.openChat()
    }

    @objc private func openAuthor() {
        item?.openAuthor()
    }

    @objc private func handleLongPress(_ recognizer: UILongPressGestureRecognizer) {
        guard recognizer.state == .began else {
            return
        }
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        item?.openMenu()
    }

    @objc private func openMedia() {
        // Voice messages (and files archived as .bin before their kind was known) open in the chat:
        // AVFoundation cannot play Opus, and the chat has its own player.
        let record = item?.record
        if record?.mediaKind == "voice" || record?.photoFileName?.hasSuffix(".bin") == true {
            item?.openChat()
        } else {
            item?.openMedia()
        }
    }

    // MARK: Layout

    override func layoutHistory(_ baseItem: AyuGramHistoryBaseItem, params: ListViewItemLayoutParams) -> ListViewItemNodeLayout {
        guard let item = baseItem as? AyuGramHistoryCardItem else {
            preconditionFailure()
        }
        self.item = item
        let record = item.record
        let theme = item.data.theme
        let dark = theme.overallDarkAppearance
        let locale = item.data.strings.baseLanguageCode
        let primary = theme.list.itemPrimaryTextColor
        let secondary = theme.list.itemSecondaryTextColor
        let accent = theme.list.itemAccentColor
        let edited = record.event == "edited"
        let eventColor = edited ? ayuGramEditedColor(theme) : theme.list.itemDestructiveColor

        let width = max(120, params.width - params.leftInset - params.rightInset - 32)
        let inner = width - 28
        card.backgroundColor = theme.list.itemBlocksBackgroundColor

        layoutHeader(item: item, record: record, theme: theme, dark: dark, locale: locale, primary: primary, secondary: secondary, eventColor: eventColor, edited: edited, inner: inner)

        var bottom = layoutBody(item: item, record: record, theme: theme, dark: dark, locale: locale, primary: primary, accent: accent, eventColor: eventColor, edited: edited, inner: inner)

        bottom = layoutMedia(item: item, record: record, theme: theme, dark: dark, accent: accent, primary: primary, eventColor: eventColor, inner: inner, bottom: bottom)

        // Footer: jump to the message in its chat.
        bottom += 2
        separator.backgroundColor = theme.list.itemBlocksSeparatorColor
        separator.frame = CGRect(x: cardInset, y: bottom, width: inner, height: UIScreenPixel)
        openTitle.text = i18n("Ayu.HistoryShowMessage", locale)
        openTitle.textColor = accent
        openIcon.tintColor = accent
        openButton.frame = CGRect(x: cardInset, y: bottom, width: inner, height: footerHeight)
        openIcon.frame = CGRect(x: 0, y: 0, width: 18, height: footerHeight)
        openTitle.frame = CGRect(x: 26, y: 0, width: inner - 26, height: footerHeight)
        openButton.accessibilityLabel = openTitle.text
        openButton.accessibilityHint = item.data.strings.VoiceOver_Chat_GoToOriginalMessage
        bottom += footerHeight

        card.frame = CGRect(x: params.leftInset + 16, y: 5, width: width, height: bottom)
        return ListViewItemNodeLayout(contentSize: CGSize(width: params.width, height: bottom + 10), insets: .zero)
    }

    /// Avatar, name, chat title, event pill and time. Returns the pill width, which the name column
    /// has to stay clear of.
    @discardableResult
    private func layoutHeader(item: AyuGramHistoryCardItem, record: AyuGramHistoryEntry, theme: PresentationTheme, dark: Bool, locale: String, primary: UIColor, secondary: UIColor, eventColor: UIColor, edited: Bool, inner: CGFloat) -> CGFloat {
        let name = record.author.isEmpty ? record.peerTitle : record.author
        // The pair is (darker, lighter): the gradient runs light to dark, the name takes the dark one.
        let (darkColor, lightColor) = ayuGramAvatarPair(record.authorId ?? record.peerId)
        avatar.colors = [lightColor.cgColor, darkColor.cgColor]
        avatar.frame = CGRect(x: cardInset, y: 14, width: avatarSide, height: avatarSide)
        initials.text = ayuGramInitials(name)
        initials.frame = avatar.frame
        // The node sizes its own content; setting only the view's frame left it zero-sized.
        avatarNode.frame = avatar.frame
        avatarNode.isHidden = item.peer == nil
        if let peer = item.peer {
            avatarNode.setPeer(context: item.context, theme: theme, peer: peer, synchronousLoad: false, displayDimensions: CGSize(width: avatarSide, height: avatarSide))
        }

        pillText.text = i18n(edited ? "Ayu.HistoryEdited" : "Ayu.Deleted", locale)
        pillText.textColor = eventColor
        pillIcon.image = ayuGramSymbol(edited ? "pencil" : "trash.fill", size: 10)
        pillIcon.tintColor = eventColor
        pill.backgroundColor = eventColor.withMultipliedAlpha(dark ? 0.2 : 0.12)
        let pillTextWidth = min(120, ceil(pillText.sizeThatFits(CGSize(width: 200, height: 22)).width))
        let pillWidth = 8 + 12 + 4 + pillTextWidth + 10
        pill.frame = CGRect(x: cardInset + inner - pillWidth, y: 14, width: pillWidth, height: 22)
        pillIcon.frame = CGRect(x: 8, y: 0, width: 12, height: 22)
        pillText.frame = CGRect(x: 24, y: 0, width: pillTextWidth, height: 22)

        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: locale)
        formatter.dateStyle = .none
        formatter.timeStyle = .short
        time.text = formatter.string(from: Date(timeIntervalSince1970: TimeInterval(record.timestamp)))
        time.textColor = secondary
        time.frame = CGRect(x: cardInset + inner - 90, y: 39, width: 90, height: 16)

        let textX: CGFloat = 66
        let nameWidth = max(40, cardInset + inner - pillWidth - 8 - textX)
        let showChat = !record.author.isEmpty && record.author != record.peerTitle
        author.text = name
        author.textColor = darkColor.mixedWith(primary, alpha: dark ? 0.15 : 0.35)
        chatTitle.text = record.peerTitle
        chatTitle.textColor = secondary
        chatTitle.isHidden = !showChat
        if showChat {
            author.frame = CGRect(x: textX, y: 14, width: nameWidth, height: 21)
            chatTitle.frame = CGRect(x: textX, y: 36, width: max(40, cardInset + inner - 98 - textX), height: 17)
        } else {
            author.frame = CGRect(x: textX, y: 23, width: nameWidth, height: 21)
        }
        authorButton.frame = CGRect(x: 8, y: 8, width: textX + nameWidth - 8, height: 52)
        authorButton.isEnabled = record.authorId != nil
        authorButton.accessibilityLabel = name
        return pillWidth
    }

    /// The archived text and, for an edit, the current text below it. Returns the new bottom.
    private func layoutBody(item: AyuGramHistoryCardItem, record: AyuGramHistoryEntry, theme: PresentationTheme, dark: Bool, locale: String, primary: UIColor, accent: UIColor, eventColor: UIColor, edited: Bool, inner: CGFloat) -> CGFloat {
        var bottom: CGFloat = 68
        before.isHidden = record.text.isEmpty
        if !record.text.isEmpty {
            let height = before.update(caption: edited ? i18n("Ayu.BeforeEdit", locale) : nil, text: record.text, color: eventColor, textColor: primary, dark: dark, width: inner)
            before.frame = CGRect(x: cardInset, y: bottom, width: inner, height: height)
            bottom = before.frame.maxY + 8
        }
        let current = edited ? record.updatedText : nil
        after.isHidden = current == nil
        if let current {
            let height = after.update(caption: i18n("Ayu.HistoryNow", locale), text: current.isEmpty ? "—" : current, color: accent, textColor: primary, dark: dark, width: inner)
            after.frame = CGRect(x: cardInset, y: bottom, width: inner, height: height)
            bottom = after.frame.maxY + 8
        }
        return bottom
    }

    /// A photo, a video or round-video preview, or a file row. Returns the new bottom.
    private func layoutMedia(item: AyuGramHistoryCardItem, record: AyuGramHistoryEntry, theme: PresentationTheme, dark: Bool, accent: UIColor, primary: UIColor, eventColor: UIColor, inner: CGFloat, bottom start: CGFloat) -> CGFloat {
        preview.isHidden = true
        fileIcon.isHidden = true
        fileTitle.isHidden = true
        mediaButton.isHidden = true

        guard let name = record.photoFileName, let url = item.context.engine.ayuGramArchivedPhotoURL(name), FileManager.default.fileExists(atPath: url.path) else {
            return start
        }
        let kind = record.mediaKind ?? "photo"
        let scale = UIScreen.main.scale
        let round = kind == "round"
        let moving = kind == "video" || kind == "gif" || round
        let key = name as NSString
        var bottom = start

        if kind == "photo" || moving {
            var image = ayuGramPreviewCache.object(forKey: key)
            if image == nil && kind == "photo" {
                image = ayuGramArchivedImage(url, maximumPixels: min(1280, Int(inner * scale)))
                if let image {
                    ayuGramPreviewCache.setObject(image, forKey: key)
                }
            }
            let height: CGFloat
            if kind == "photo", let image, image.size.width > 0 {
                height = min(260, max(120, inner * image.size.height / image.size.width))
            } else if round {
                height = min(200, inner)
            } else {
                height = min(220, floor(inner * 9 / 16))
            }
            preview.image = image
            preview.backgroundColor = eventColor.withMultipliedAlpha(0.12)
            preview.isHidden = false
            // A round video is a circle; everything else fills the card width.
            preview.frame = round
                ? CGRect(x: cardInset + floor((inner - height) / 2), y: bottom, width: height, height: height)
                : CGRect(x: cardInset, y: bottom, width: inner, height: height)
            preview.layer.cornerRadius = round ? height / 2 : 12
            let previewWidth = preview.frame.width
            playBadge.isHidden = kind != "video" && !round
            gifBadge.isHidden = kind != "gif"
            gifBadge.frame = CGRect(x: 8, y: 8, width: 34, height: 20)
            playBadge.frame = CGRect(x: floor((previewWidth - 48) / 2), y: floor((height - 48) / 2), width: 48, height: 48)
            playIcon.frame = CGRect(x: 2, y: 0, width: 48, height: 48)
            if moving && image == nil {
                loadThumbnail(url: url, key: key, name: name, maximum: CGSize(width: previewWidth * scale, height: height * scale))
            }
            mediaButton.frame = preview.frame
            mediaButton.accessibilityLabel = kind == "gif" ? "GIF" : round ? item.data.strings.Message_VideoMessage : kind == "video" ? item.data.strings.Message_Video : item.data.strings.Settings_ViewPhoto
            bottom = preview.frame.maxY + 8
        } else {
            fileIcon.isHidden = false
            fileTitle.isHidden = false
            fileIcon.backgroundColor = accent.withMultipliedAlpha(dark ? 0.2 : 0.12)
            fileIcon.tintColor = accent
            fileIcon.frame = CGRect(x: cardInset, y: bottom, width: 44, height: 44)
            if kind == "voice" {
                fileIcon.image = ayuGramSymbol("waveform", size: 18)
                fileTitle.text = item.data.strings.Message_Audio + (record.mediaTitle.map { " · " + $0 } ?? "")
            } else {
                fileIcon.image = ayuGramSymbol("doc.fill", size: 18)
                fileTitle.text = record.mediaTitle ?? item.data.strings.Message_File
            }
            fileTitle.textColor = primary
            fileTitle.frame = CGRect(x: 68, y: bottom, width: inner - 54, height: 44)
            mediaButton.frame = CGRect(x: cardInset, y: bottom, width: inner, height: 44)
            mediaButton.accessibilityLabel = fileTitle.text
            bottom += 52
        }
        mediaButton.isHidden = false
        return bottom
    }

    /// A video or GIF has no still image until one is decoded, which happens off the main thread.
    private func loadThumbnail(url: URL, key: NSString, name: String, maximum: CGSize) {
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let generator = AVAssetImageGenerator(asset: AVURLAsset(url: url))
            generator.appliesPreferredTrackTransform = true
            generator.maximumSize = maximum
            guard let frame = try? generator.copyCGImage(at: CMTime(seconds: 0.1, preferredTimescale: 600), actualTime: nil) else {
                return
            }
            let thumbnail = UIImage(cgImage: frame)
            ayuGramPreviewCache.setObject(thumbnail, forKey: key)
            DispatchQueue.main.async {
                // The row may have been reused for another record by now.
                guard let self, self.item?.record.photoFileName == name else {
                    return
                }
                self.preview.image = thumbnail
            }
        }
    }
}
