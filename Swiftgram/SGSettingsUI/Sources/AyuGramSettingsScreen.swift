import Foundation
import UIKit
import Display
import SwiftSignalKit
import AccountContext
import TelegramCore
import TelegramPresentationData
import PresentationDataUtils
import ItemListUI
import SGItemListUI
import SGSimpleSettings
import SGStrings

// The AyuGram settings screen. Rows are described as data and rendered by one of four item
// kinds, so adding an option means adding one row instead of one more append call.

private enum AyuSection: Int32 {
    case hero, ghost, hide, behavior, content, chats, history, client, push, support
}

private enum AyuToggleKey: Equatable {
    case ghost, read, online, typing, recording, uploading, stories
    case offlineAfterSending, readOnSend, quickToggle
    case ignoreProtection, screenshots
    case history, premium
    case scheduleInGhost, disableAds, disableLinkWarning, disableGreeting
    case dimDeleted, repeatMessage, confirmStickers, confirmGifs, confirmRead
}

private enum AyuLink: Equatable {
    case history, appearance, silentSending, sessionLog, pushKey
}

private enum AyuTint {
    case purple, indigo, blue, teal, green, orange, red, pink, gray

    var color: UIColor {
        switch self {
        case .purple: return AyuGramRowColor.purple
        case .indigo: return AyuGramRowColor.indigo
        case .blue: return AyuGramRowColor.blue
        case .teal: return AyuGramRowColor.teal
        case .green: return AyuGramRowColor.green
        case .orange: return AyuGramRowColor.orange
        case .red: return AyuGramRowColor.red
        case .pink: return AyuGramRowColor.pink
        case .gray: return AyuGramRowColor.gray
        }
    }
}

/// One switch or one disclosure row.
private struct AyuRow: Equatable {
    enum Kind: Equatable {
        case toggle(AyuToggleKey, Bool, enabled: Bool)
        case link(AyuLink, label: String)
    }

    let id: Int
    let symbol: String
    let tint: AyuTint
    let title: String
    let subtitle: String?
    let kind: Kind

    static func toggle(_ id: Int, _ key: AyuToggleKey, _ symbol: String, _ tint: AyuTint, _ title: String, subtitle: String? = nil, value: Bool, enabled: Bool = true) -> AyuRow {
        AyuRow(id: id, symbol: symbol, tint: tint, title: title, subtitle: subtitle, kind: .toggle(key, value, enabled: enabled))
    }

    static func link(_ id: Int, _ link: AyuLink, _ symbol: String, _ tint: AyuTint, _ title: String, label: String = "") -> AyuRow {
        AyuRow(id: id, symbol: symbol, tint: tint, title: title, subtitle: nil, kind: .link(link, label: label))
    }
}

private final class AyuArguments {
    let toggle: (AyuToggleKey, Bool) -> Void
    let open: (AyuLink) -> Void

    init(toggle: @escaping (AyuToggleKey, Bool) -> Void, open: @escaping (AyuLink) -> Void) {
        self.toggle = toggle
        self.open = open
    }
}

private enum AyuEntry: ItemListNodeEntry, Equatable {
    case hero(id: Int, title: String, status: String, detail: String, active: Bool)
    case header(id: Int, section: AyuSection, text: String)
    case row(id: Int, section: AyuSection, row: AyuRow)
    case footer(id: Int, section: AyuSection, text: String)

    var section: ItemListSectionId {
        switch self {
        case .hero:
            return AyuSection.hero.rawValue
        case let .header(_, section, _), let .footer(_, section, _):
            return section.rawValue
        case let .row(_, section, _):
            return section.rawValue
        }
    }

    var stableId: Int {
        switch self {
        case let .hero(id, _, _, _, _), let .header(id, _, _), let .footer(id, _, _), let .row(id, _, _):
            return id
        }
    }

    static func <(lhs: AyuEntry, rhs: AyuEntry) -> Bool {
        lhs.stableId < rhs.stableId
    }

    func item(presentationData: ItemListPresentationData, arguments: Any) -> ListViewItem {
        let arguments = arguments as! AyuArguments
        switch self {
        case let .hero(_, title, status, detail, active):
            return AyuGramSettingsHeroItem(data: presentationData, title: title, status: status, detail: detail, isActive: active, sectionId: section)
        case let .header(_, _, text):
            return ItemListSectionHeaderItem(presentationData: presentationData, text: text, sectionId: section)
        case let .footer(_, _, text):
            return ItemListTextItem(presentationData: presentationData, text: .plain(text), sectionId: section)
        case let .row(_, _, row):
            switch row.kind {
            case let .toggle(key, value, enabled):
                return ItemListSwitchItem(presentationData: presentationData, systemStyle: .glass, icon: ayuGramRowIcon(row.symbol, color: row.tint.color), title: row.title, text: row.subtitle, value: value, enabled: enabled, maximumNumberOfLines: 0, sectionId: section, style: .blocks, updated: { value in
                    arguments.toggle(key, value)
                })
            case let .link(link, label):
                let icon = ayuGramRowIcon(row.symbol, color: row.tint.color)
                return ItemListDisclosureItem(presentationData: presentationData, systemStyle: .glass, icon: icon, title: row.title, label: label, sectionId: section, style: .blocks, action: {
                    arguments.open(link)
                })
            }
        }
    }
}

private func ayuRows(_ data: PresentationData, privacy: AyuGramPrivacySettings, extra: AyuGramExtraSettings, client: AyuGramClientSettings, hasAppearance: Bool) -> [AyuEntry] {
    let locale = data.strings.baseLanguageCode
    func s(_ key: String) -> String {
        i18n(key, locale)
    }

    let hidden = [privacy.suppressRead, privacy.suppressOnline, privacy.suppressTyping, privacy.suppressRecording, privacy.suppressUploading, privacy.suppressStoryViews]
    let hiddenCount = hidden.filter { $0 }.count
    let ghost = privacy.ghostMode
    // The individual switches are disabled while Ghost Mode drives them.
    let individual = !ghost

    var entries: [AyuEntry] = []
    entries.append(.hero(id: 0, title: "AyuGram", status: s(ghost ? "Ayu.HeroGhostOn" : "Ayu.HeroGhostOff"), detail: i18n("Ayu.HeroHidden", locale, "\(hiddenCount)", "\(hidden.count)"), active: ghost || hiddenCount > 0))

    func section(_ section: AyuSection, header: String, footer: String? = nil, rows: [AyuRow]) {
        entries.append(.header(id: Int(section.rawValue) * 1000, section: section, text: header))
        for row in rows {
            entries.append(.row(id: row.id, section: section, row: row))
        }
        if let footer {
            entries.append(.footer(id: Int(section.rawValue) * 1000 + 999, section: section, text: footer))
        }
    }

    section(.ghost, header: s("Ayu.Ghost"), footer: s("Ayu.GhostFooter"), rows: [
        .toggle(110, .ghost, "eye.slash.fill", .purple, s("Ayu.Ghost"), subtitle: s("Ayu.GhostSubtitle"), value: ghost)
    ])

    section(.hide, header: s("Ayu.HideSection"), rows: [
        .toggle(210, .read, "checkmark.circle.fill", .blue, s("Ayu.HideRead"), value: privacy.suppressRead, enabled: individual),
        .toggle(220, .online, "wifi.slash", .green, s("Ayu.HideOnline"), value: privacy.suppressOnline, enabled: individual),
        .toggle(230, .typing, "keyboard", .teal, s("Ayu.HideTyping"), value: privacy.suppressTyping, enabled: individual),
        .toggle(240, .recording, "mic.slash.fill", .red, s("Ayu.HideRecording"), value: privacy.suppressRecording, enabled: individual),
        .toggle(250, .uploading, "icloud.and.arrow.up.fill", .indigo, s("Ayu.HideUploading"), value: privacy.suppressUploading, enabled: individual),
        .toggle(260, .stories, "camera.circle.fill", .pink, s("Ayu.HideStories"), value: privacy.suppressStoryViews, enabled: individual)
    ])

    let silentKeys = ["Ayu.SilentNever", "Ayu.SilentInGhost", "Ayu.SilentAlways"]
    section(.behavior, header: s("Ayu.BehaviorSection"), footer: s("Ayu.QuickToggleInfo"), rows: [
        .toggle(310, .offlineAfterSending, "moon.fill", .indigo, s("Ayu.OfflineAfterSending"), subtitle: s("Ayu.OfflineAfterSendingInfo"), value: extra.offlineAfterSending),
        .toggle(320, .readOnSend, "arrowshape.turn.up.left.fill", .blue, s("Ayu.ReadOnSend"), subtitle: s("Ayu.ReadOnSendInfo"), value: extra.readOnSend),
        .toggle(330, .quickToggle, "hand.tap.fill", .orange, s("Ayu.QuickToggle"), value: extra.ghostQuickToggle),
        .link(350, .silentSending, "bell.slash.fill", .gray, s("Ayu.SilentSending"), label: s(silentKeys[Int(max(0, min(2, extra.silentSending)))])),
        .toggle(360, .scheduleInGhost, "clock.badge.checkmark.fill", .teal, s("Ayu.ScheduleInGhost"), subtitle: s("Ayu.ScheduleInGhostInfo"), value: extra.scheduleInGhost),
        .toggle(370, .confirmRead, "checkmark.bubble.fill", .blue, s("Ayu.ConfirmReadReceipt"), value: extra.confirmReadReceipt)
    ])

    section(.content, header: s("Ayu.ContentSection"), footer: s("Ayu.ContentFooter"), rows: [
        .toggle(410, .ignoreProtection, "lock.open.fill", .orange, s("Ayu.IgnoreProtection"), subtitle: s("Ayu.IgnoreProtectionInfo"), value: extra.ignoreCopyProtection),
        .toggle(420, .screenshots, "camera.fill", .gray, s("Ayu.AllowScreenshots"), subtitle: s("Ayu.AllowScreenshotsInfo"), value: extra.allowScreenshots)
    ])

    section(.chats, header: s("Ayu.ChatsSection"), footer: s("Ayu.LocalOnly"), rows: [
        .toggle(432, .disableAds, "megaphone.fill", .orange, s("Ayu.DisableAds"), value: extra.disableAds),
        .toggle(433, .disableLinkWarning, "link", .blue, s("Ayu.DisableLinkWarning"), value: extra.disableLinkWarning),
        .toggle(434, .disableGreeting, "hand.wave.fill", .green, s("Ayu.DisableGreeting"), value: extra.disableGreetingSticker),
        .toggle(435, .dimDeleted, "circle.lefthalf.filled", .red, s("Ayu.DimDeleted"), value: extra.dimDeletedMessages),
        .toggle(436, .repeatMessage, "arrow.2.squarepath", .indigo, s("Ayu.RepeatMessage"), value: extra.repeatMessage),
        .toggle(437, .confirmStickers, "face.smiling.inverse", .pink, s("Ayu.ConfirmStickers"), value: extra.confirmStickers),
        .toggle(438, .confirmGifs, "play.rectangle.fill", .purple, s("Ayu.ConfirmGifs"), value: extra.confirmGifs)
    ])

    section(.history, header: s("Ayu.History"), footer: s("Ayu.HistoryInfo"), rows: [
        .toggle(505, .history, "tray.full.fill", .teal, s("Ayu.SaveDeleted"), subtitle: s("Ayu.SaveDeletedInfo"), value: privacy.messageHistory),
        .link(520, .history, "clock.fill", .teal, s("Ayu.OpenHistory"))
    ])

    var clientRows: [AyuRow] = [
        .toggle(610, .premium, "star.fill", .purple, s("Ayu.LocalPremium"), subtitle: s("Ayu.LocalPremiumInfo"), value: client.localPremium)
    ]
    if hasAppearance {
        clientRows.append(.link(620, .appearance, "paintbrush.fill", .pink, data.strings.Appearance_Title))
    }
    section(.client, header: s("Ayu.ClientSection"), footer: s("Ayu.LocalOnly"), rows: clientRows)

    // Push is set up on the device: the relay address and the Bark key are entered here, not
    // baked into the build.
    section(.push, header: "Уведомления", footer: "Ключ Bark хранится в Keychain. Текст уведомлений проходит через твой сервер и сервис Bark.", rows: [
        .link(740, .pushKey, "bell.badge.fill", .red, "Push через Bark", label: ayuGramBarkKey() != nil ? "настроено" : "не задано")
    ])

    section(.support, header: s("Ayu.SupportSection"), rows: [
        .link(730, .sessionLog, "doc.text.fill", .gray, s("Ayu.SessionLog"))
    ])

    return entries
}

/// The AyuGram settings: summary card, Ghost Mode switches, behaviour, content, chats, history
/// and client options.
public func ayuGramSettingsScreen(context: AccountContext) -> ViewController {
    var pushController: ((ViewController) -> Void)?
    var presentController: ((ViewController) -> Void)?

    let changes = Signal<Int, NoError> { subscriber in
        subscriber.putNext(0)
        let observer = NotificationCenter.default.addObserver(forName: AyuGramSettings.didChange, object: nil, queue: .main) { _ in
            subscriber.putNext(0)
        }
        return ActionDisposable {
            NotificationCenter.default.removeObserver(observer)
        }
    }

    let arguments = AyuArguments(toggle: { key, value in
        let settings = AyuGramSettings.shared
        switch key {
        case .ghost: settings.update { $0.ghostMode = value }
        case .read: settings.update { $0.antiRead = value }
        case .online: settings.update { $0.antiOnline = value }
        case .typing: settings.update { $0.antiTyping = value }
        case .recording: settings.update { $0.antiRecording = value }
        case .uploading: settings.update { $0.antiUploading = value }
        case .stories: settings.update { $0.storyPrivacy = value }
        case .history: settings.update { $0.messageHistory = value }
        case .offlineAfterSending: settings.updateExtra { $0.offlineAfterSending = value }
        case .readOnSend: settings.updateExtra { $0.readOnSend = value }
        case .quickToggle: settings.updateExtra { $0.ghostQuickToggle = value }
        case .ignoreProtection: settings.updateExtra { $0.ignoreCopyProtection = value }
        case .screenshots: settings.updateExtra { $0.allowScreenshots = value }
        case .premium: settings.updateClient { $0.localPremium = value }
        case .scheduleInGhost: settings.updateExtra { $0.scheduleInGhost = value }
        case .disableAds: settings.updateExtra { $0.disableAds = value }
        case .disableLinkWarning: settings.updateExtra { $0.disableLinkWarning = value }
        case .disableGreeting: settings.updateExtra { $0.disableGreetingSticker = value }
        case .dimDeleted: settings.updateExtra { $0.dimDeletedMessages = value }
        case .repeatMessage: settings.updateExtra { $0.repeatMessage = value }
        case .confirmStickers: settings.updateExtra { $0.confirmStickers = value }
        case .confirmGifs: settings.updateExtra { $0.confirmGifs = value }
        case .confirmRead: settings.updateExtra { $0.confirmReadReceipt = value }
        }
    }, open: { link in
        switch link {
        case .history:
            pushController?(ayuGramHistoryController(context: context))
        case .appearance:
            if let controller = ayuGramAppearanceEntryController(context: context) {
                pushController?(controller)
            }
        case .sessionLog:
            let data = context.sharedContext.currentPresentationData.with { $0 }
            guard let path = AyuGramSessionLog.path, !AyuGramSessionLog.read().isEmpty, let window = context.sharedContext.mainWindow else {
                presentController?(textAlertController(context: context, title: nil, text: i18n("Ayu.SessionLogEmpty", data.strings.baseLanguageCode), actions: [TextAlertAction(type: .defaultAction, title: data.strings.Common_OK, action: {})]))
                return
            }
            let activity = UIActivityViewController(activityItems: [URL(fileURLWithPath: path)], applicationActivities: nil)
            if let view = window.viewController?.view {
                activity.popoverPresentationController?.sourceView = view
                activity.popoverPresentationController?.sourceRect = CGRect(origin: CGPoint(x: view.bounds.midX, y: view.bounds.midY), size: CGSize(width: 1.0, height: 1.0))
            }
            window.presentNative(activity)
        case .pushKey:
            let data = context.sharedContext.currentPresentationData.with { $0 }
            let alert = UIAlertController(title: "Push через Bark", message: "Адрес твоего релея и ключ устройства из приложения Bark.", preferredStyle: .alert)
            alert.addTextField { field in
                field.placeholder = "https://push.example.com"
                field.text = AyuGramPushConfig.baseURL
                field.keyboardType = .URL
                field.autocapitalizationType = .none
                field.autocorrectionType = .no
            }
            alert.addTextField { field in
                field.placeholder = "Ключ Bark"
                field.text = ayuGramBarkKey() ?? ""
                field.autocapitalizationType = .none
                field.autocorrectionType = .no
            }
            alert.addAction(UIAlertAction(title: data.strings.Common_Cancel, style: .cancel, handler: nil))
            alert.addAction(UIAlertAction(title: "OK", style: .default, handler: { [weak alert] _ in
                AyuGramPushConfig.baseURL = alert?.textFields?.first?.text ?? ""
                ayuGramSetBarkKey(alert?.textFields?.last?.text)
                let _ = (ayuGramEnablePushFromSettings(account: context.account)
                |> deliverOnMainQueue).startStandalone(next: { registered in
                    let endpoint = ayuGramPushEndpoint() ?? "—"
                    let key = ayuGramPushPublicKey() ?? "—"
                    let text = registered
                        ? "Подписка отправлена на релей.\nАдрес: \(endpoint)\nКлюч: \(key)\nСверь ключ со строкой registered в журнале сервера — там должно быть MATCH."
                        : "Не удалось зарегистрировать подписку. Проверь адрес релея и что сервер отвечает на /health."
                    let result = UIAlertController(title: "Push через Bark", message: text, preferredStyle: .alert)
                    result.addAction(UIAlertAction(title: "OK", style: .default, handler: nil))
                    context.sharedContext.mainWindow?.presentNative(result)
                })
            }))
            context.sharedContext.mainWindow?.presentNative(alert)
        case .silentSending:
            let data = context.sharedContext.currentPresentationData.with { $0 }
            let locale = data.strings.baseLanguageCode
            let sheet = ActionSheetController(presentationData: data)
            let current = AyuGramSettings.shared.extra.silentSending
            let keys = ["Ayu.SilentNever", "Ayu.SilentInGhost", "Ayu.SilentAlways"]
            var items: [ActionSheetItem] = []
            for (index, key) in keys.enumerated() {
                let value = Int32(index)
                items.append(ActionSheetButtonItem(title: (value == current ? "✓ " : "") + i18n(key, locale), color: .accent, action: { [weak sheet] in
                    sheet?.dismissAnimated()
                    AyuGramSettings.shared.updateExtra { $0.silentSending = value }
                }))
            }
            sheet.setItemGroups([
                ActionSheetItemGroup(items: items),
                ActionSheetItemGroup(items: [ActionSheetButtonItem(title: data.strings.Common_Cancel, color: .accent, action: { [weak sheet] in sheet?.dismissAnimated() })])
            ])
            presentController?(sheet)
        }
    })

    let hasAppearance = ayuGramHasAppearanceEntry
    let signal = combineLatest(context.sharedContext.presentationData, changes)
    |> deliverOnMainQueue
    |> map { data, _ -> (ItemListControllerState, (ItemListNodeState, AyuArguments)) in
        let settings = AyuGramSettings.shared
        let entries = ayuRows(data, privacy: settings.snapshot, extra: settings.extra, client: settings.client, hasAppearance: hasAppearance)
        let state = ItemListControllerState(presentationData: ItemListPresentationData(data), title: .text("AyuGram"), leftNavigationButton: nil, rightNavigationButton: nil, backNavigationButton: ItemListBackButton(title: data.strings.Common_Back))
        let listState = ItemListNodeState(presentationData: ItemListPresentationData(data), entries: entries, style: .blocks, animateChanges: true)
        return (state, (listState, arguments))
    }

    let controller = ItemListController(context: context, state: signal)
    pushController = { [weak controller] next in
        (controller?.navigationController as? NavigationController)?.pushViewController(next)
    }
    presentController = { [weak controller] next in
        controller?.present(next, in: .window(.root))
    }
    return controller
}
