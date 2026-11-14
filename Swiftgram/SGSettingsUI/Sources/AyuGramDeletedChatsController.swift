import Foundation
import UIKit
import Display
import SwiftSignalKit
import TelegramCore
import AccountContext
import TelegramPresentationData
import PresentationDataUtils
import ItemListUI
import SGStrings

/// One chat in the list: what was kept, how much, and the line of text shown under the name.
private typealias DeletedChatRow = (chat: AyuGramDeletedChat, peer: EnginePeer?, count: Int, texts: [(text: String, key: String)])

/// The three groups the list is split into.
private enum DeletedChatKind: Int32, CaseIterable {
    case user = 1
    case group = 2
    case channel = 3

    var headerKey: String {
        switch self {
        case .user: return "Ayu.DeletedSectionUsers"
        case .group: return "Ayu.DeletedSectionGroups"
        case .channel: return "Ayu.DeletedSectionChannels"
        }
    }
}

/// A chat belongs to the group its peer says, and to the group its id says when the peer is gone.
private func ayuDeletedChatKind(_ row: DeletedChatRow) -> DeletedChatKind {
    if let peer = row.peer {
        switch peer {
        case .user, .secretChat:
            return .user
        case .legacyGroup, .community:
            return .group
        case let .channel(channel):
            if case .broadcast = channel.info {
                return .channel
            }
            return .group
        }
    }
    let id = EnginePeer.Id(row.chat.peerId)
    if id.namespace == Namespaces.Peer.CloudUser {
        return .user
    }
    if id.namespace == Namespaces.Peer.CloudGroup {
        return .group
    }
    return .channel
}

private final class DeletedChatsArguments {
    let context: AccountContext
    let open: (AyuGramDeletedChat, EnginePeer?) -> Void
    let search: (String) -> Void

    init(context: AccountContext, open: @escaping (AyuGramDeletedChat, EnginePeer?) -> Void, search: @escaping (String) -> Void) {
        self.context = context
        self.open = open
        self.search = search
    }
}

private enum DeletedChatsEntry: ItemListNodeEntry {
    case search(id: Int, text: String, placeholder: String)
    case header(id: Int, section: Int32, text: String)
    case chat(id: Int, section: Int32, chat: AyuGramDeletedChat, peer: EnginePeer?, count: Int, detail: String)
    case info(id: Int, section: Int32, text: String)

    var section: ItemListSectionId {
        switch self {
        case .search:
            return 0
        case let .header(_, section, _), let .chat(_, section, _, _, _, _), let .info(_, section, _):
            return section
        }
    }

    var stableId: Int {
        switch self {
        case let .search(id, _, _), let .header(id, _, _), let .chat(id, _, _, _, _, _), let .info(id, _, _):
            return id
        }
    }

    static func <(lhs: DeletedChatsEntry, rhs: DeletedChatsEntry) -> Bool {
        lhs.stableId < rhs.stableId
    }

    static func ==(lhs: DeletedChatsEntry, rhs: DeletedChatsEntry) -> Bool {
        switch (lhs, rhs) {
        case let (.search(lId, lText, lPlaceholder), .search(rId, rText, rPlaceholder)):
            return lId == rId && lText == rText && lPlaceholder == rPlaceholder
        case let (.header(lId, lSection, lText), .header(rId, rSection, rText)):
            return lId == rId && lSection == rSection && lText == rText
        case let (.chat(lId, lSection, lChat, lPeer, lCount, lDetail), .chat(rId, rSection, rChat, rPeer, rCount, rDetail)):
            return lId == rId && lSection == rSection && lChat == rChat && lPeer == rPeer && lCount == rCount && lDetail == rDetail
        case let (.info(lId, lSection, lText), .info(rId, rSection, rText)):
            return lId == rId && lSection == rSection && lText == rText
        default:
            return false
        }
    }

    func item(presentationData: ItemListPresentationData, arguments: Any) -> ListViewItem {
        let arguments = arguments as! DeletedChatsArguments
        switch self {
        case let .search(_, text, placeholder):
            return ItemListSingleLineInputItem(presentationData: presentationData, title: NSAttributedString(), text: text, placeholder: placeholder, type: .regular(capitalization: false, autocorrection: false), returnKeyType: .search, clearType: .always, sectionId: section, textUpdated: { value in
                arguments.search(value)
            }, action: {}, dismissKeyboardOnEnter: true)
        case let .header(_, _, text):
            return ItemListSectionHeaderItem(presentationData: presentationData, text: text, sectionId: section)
        case let .chat(_, _, chat, peer, count, detail):
            let title = peer?.debugDisplayTitle ?? chat.title
            return ItemListDisclosureItem(presentationData: presentationData, context: arguments.context, iconPeer: peer, title: title.isEmpty ? "\(chat.peerId)" : title, label: "\(count)", additionalDetailLabel: detail, sectionId: section, style: .blocks, action: {
                arguments.open(chat, peer)
            })
        case let .info(_, _, text):
            return ItemListTextItem(presentationData: presentationData, text: .plain(text), sectionId: section)
        }
    }
}

/// Chats whose whole history was deleted, with what Save Deleted Messages kept: open one to read
/// it, save it as an archive, or drop it from the list. The kept messages are grouped into
/// private chats, groups and channels and can be searched by name, username, author or text.
func ayuGramDeletedChatsController(context: AccountContext, onlyPeers: Set<Int64>? = nil, keptMessages: Bool = false) -> ViewController {
    var openImpl: ((AyuGramDeletedChat, EnginePeer?) -> Void)?
    let query = ValuePromise<String>("", ignoreRepeated: true)
    let arguments = DeletedChatsArguments(context: context, open: { chat, peer in openImpl?(chat, peer) }, search: { value in query.set(value) })
    let reload = ValuePromise<Int>(0, ignoreRepeated: false)

    let source: Signal<[DeletedChatRow], NoError>
    if keptMessages {
        source = reload.get()
        |> mapToSignal { _ -> Signal<[DeletedChatRow], NoError> in
            context.engine.ayuGramKeptDeletedChats()
            |> map { items in
                items.map { item in
                    (chat: AyuGramDeletedChat(peerId: item.peerId.toInt64(), title: item.peer?.debugDisplayTitle ?? "", deletedAt: item.deletedAt), peer: item.peer, count: item.count, texts: item.texts)
                }
            }
        }
    } else {
        source = context.engine.ayuGramDeletedChats()
        |> map { items in
            items.filter { onlyPeers?.contains($0.chat.peerId) ?? true }.map { item in
                (chat: item.chat, peer: item.peer, count: item.count, texts: [])
            }
        }
    }

    let signal = combineLatest(context.sharedContext.presentationData, source, query.get())
    |> deliverOnMainQueue
    |> map { presentationData, chats, query -> (ItemListControllerState, (ItemListNodeState, DeletedChatsArguments)) in
        let locale = presentationData.strings.baseLanguageCode
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: locale)
        formatter.dateStyle = .medium
        formatter.timeStyle = .short
        // A leading @ is how people type a username; the search compares without it.
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased().replacingOccurrences(of: "@", with: "")

        var entries: [DeletedChatsEntry] = []
        if keptMessages {
            entries.append(.search(id: 0, text: query, placeholder: i18n("Ayu.DeletedSearch", locale)))
        }

        var grouped: [DeletedChatKind: [(DeletedChatRow, String)]] = [:]
        for row in chats {
            var detail = formatter.string(from: Date(timeIntervalSince1970: TimeInterval(row.chat.deletedAt)))
            if !needle.isEmpty {
                let title = (row.peer?.debugDisplayTitle ?? row.chat.title).lowercased()
                let username = (row.peer?.addressName ?? "").lowercased()
                if !title.contains(needle) && !username.contains(needle) {
                    // Fall back to the kept texts: a hit shows the matching message.
                    guard let match = row.texts.first(where: { $0.key.contains(needle) }) else {
                        continue
                    }
                    detail = match.text
                }
            }
            grouped[ayuDeletedChatKind(row), default: []].append((row, detail))
        }

        for kind in DeletedChatKind.allCases {
            guard let rows = grouped[kind], !rows.isEmpty else {
                continue
            }
            let base = Int(kind.rawValue) * 100000
            if keptMessages {
                entries.append(.header(id: base, section: kind.rawValue, text: i18n(kind.headerKey, locale)))
            }
            for (index, element) in rows.enumerated() {
                entries.append(.chat(id: base + 1 + index, section: kind.rawValue, chat: element.0.chat, peer: element.0.peer, count: element.0.count, detail: element.1))
            }
        }

        if keptMessages {
            let emptyKey = !needle.isEmpty && grouped.isEmpty ? "Ayu.DeletedSearchEmpty" : (chats.isEmpty ? "Ayu.ViewDeletedEmpty" : "Ayu.ViewDeletedInfo")
            entries.append(.info(id: 900000, section: 4, text: i18n(emptyKey, locale)))
        } else {
            entries.append(.info(id: 900000, section: 4, text: i18n("Ayu.DeletedChatsInfo", locale)))
        }

        let title = i18n(keptMessages ? "Ayu.ViewDeleted" : "Ayu.DeletedChats", locale)
        let state = ItemListControllerState(presentationData: ItemListPresentationData(presentationData), title: .text(title), leftNavigationButton: nil, rightNavigationButton: nil, backNavigationButton: ItemListBackButton(title: presentationData.strings.Common_Back))
        return (state, (ItemListNodeState(presentationData: ItemListPresentationData(presentationData), entries: entries, style: .blocks), arguments))
    }

    let controller = ItemListController(context: context, state: signal)
    openImpl = { [weak controller] chat, peer in
        guard let controller else {
            return
        }
        let peerId = EnginePeer.Id(chat.peerId)
        let chatTitle = peer?.debugDisplayTitle ?? chat.title
        let viewer = ayuGramDeletedChatViewer(context: context, peerId: peerId, title: chatTitle.isEmpty ? "\(chat.peerId)" : chatTitle, more: { viewer in
            let data = context.sharedContext.currentPresentationData.with { $0 }
            let locale = data.strings.baseLanguageCode
            let sheet = ActionSheetController(presentationData: data)
            var items: [ActionSheetItem] = []
            if peer != nil {
                items.append(ActionSheetButtonItem(title: i18n("Ayu.HistoryOpenChat", locale), color: .accent, action: { [weak sheet] in
                    sheet?.dismissAnimated()
                    context.sharedContext.navigateToChat(accountId: context.account.id, peerId: peerId, messageId: nil)
                }))
            }
            items.append(ActionSheetButtonItem(title: i18n("Ayu.DeletedChatSave", locale), color: .accent, action: { [weak sheet, weak viewer] in
                sheet?.dismissAnimated()
                let _ = (context.engine.ayuGramDeletedChatMessages(peerId: peerId) |> deliverOnMainQueue).startStandalone(next: { messages in
                    guard let viewer else {
                        return
                    }
                    ayuGramExportChatArchive(context: context, peerId: peerId, title: peer?.debugDisplayTitle ?? chat.title, messages: messages, present: { [weak viewer] next in
                        viewer?.present(next, in: .window(.root))
                    })
                })
            }))
            if !keptMessages {
                items.append(ActionSheetButtonItem(title: i18n("Ayu.DeletedChatRemove", locale), color: .accent, action: { [weak sheet, weak viewer] in
                    sheet?.dismissAnimated()
                    let _ = context.engine.ayuGramForgetDeletedChat(peerId: peerId, deleteMessages: false).startStandalone()
                    let _ = (viewer?.navigationController as? NavigationController)?.popViewController(animated: true)
                }))
            }
            items.append(ActionSheetButtonItem(title: i18n("Ayu.DeletedChatDelete", locale), color: .destructive, action: { [weak sheet, weak viewer] in
                sheet?.dismissAnimated()
                let _ = (context.engine.ayuGramForgetDeletedChat(peerId: peerId, deleteMessages: true) |> deliverOnMainQueue).startStandalone(completed: {
                    reload.set(0)
                    let _ = (viewer?.navigationController as? NavigationController)?.popViewController(animated: true)
                })
            }))
            sheet.setItemGroups([
                ActionSheetItemGroup(items: items),
                ActionSheetItemGroup(items: [ActionSheetButtonItem(title: data.strings.Common_Cancel, color: .accent, action: { [weak sheet] in sheet?.dismissAnimated() })])
            ])
            viewer.present(sheet, in: .window(.root))
        })
        (controller.navigationController as? NavigationController)?.pushViewController(viewer)
    }
    return controller
}
