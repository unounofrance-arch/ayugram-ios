import Foundation
import UIKit
import AsyncDisplayKit
import Display
import SwiftSignalKit
import TelegramCore
import AccountContext
import TelegramPresentationData
import SGStrings

// A chat's kept deleted messages, shown inside a normal chat UI: the chat controller renders the
// stored messages, and a search strip above it filters them by text or author.

/// The chat contents: the kept messages of one chat, filtered by the search field.
private final class AyuGramDeletedChatContents: ChatCustomContentsProtocol {
    let kind: ChatCustomContentsKind = .hashTagSearch(publicPosts: false)

    private let viewPromise = Promise<(EngineRawMessageHistoryView, EngineViewUpdateType)>()
    private var messages: [EngineMessage] = []
    private var query: String = ""
    private var disposable: Disposable?

    var hashtagSearchResultsUpdate: ((SearchMessagesResult, SearchMessagesState)) -> Void = { _ in }

    var historyView: Signal<(EngineRawMessageHistoryView, EngineViewUpdateType), NoError> {
        viewPromise.get()
    }

    var messageLimit: Int? {
        nil
    }

    init(context: AccountContext, peerId: EnginePeer.Id) {
        disposable = (context.engine.ayuGramDeletedChatMessages(peerId: peerId)
        |> deliverOnMainQueue).start(next: { [weak self] messages in
            guard let self else {
                return
            }
            self.messages = messages
            self.publish()
        })
    }

    deinit {
        disposable?.dispose()
    }

    /// Rebuilds the view from the kept messages, keeping only what the query matches.
    private func publish() {
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let filtered = needle.isEmpty ? messages : messages.filter { message in
            if message.text.lowercased().contains(needle) {
                return true
            }
            if let author = message.author, author.debugDisplayTitle.lowercased().contains(needle) {
                return true
            }
            return false
        }
        let entries = filtered.map { message in
            EngineRawMessageHistoryEntry(message: message._asMessage(), isRead: true, location: nil, monthLocation: nil, attributes: EngineRawMutableMessageHistoryEntryAttributes(authorIsContact: false))
        }
        let view = EngineRawMessageHistoryView(tag: nil, namespaces: .just(Set([Namespaces.Message.Cloud])), entries: entries, holeEarlier: false, holeLater: false, isLoading: false)
        viewPromise.set(.single((view, .Initial)))
    }

    // The viewer is read-only: none of the chat editing entry points do anything.
    func enqueueMessages(messages: [EnqueueMessage]) {}

    func deleteMessages(ids: [EngineMessage.Id]) {}

    func editMessage(id: EngineMessage.Id, text: String, media: RequestEditMessageMedia, entities: TextEntitiesMessageAttribute?, webpagePreviewAttribute: WebpagePreviewMessageAttribute?, disableUrlPreview: Bool) {}

    func quickReplyUpdateShortcut(value: String) {}

    func businessLinkUpdate(message: String, entities: [MessageTextEntity], title: String?) {}

    func loadMore() {}

    func hashtagSearchUpdate(query: String) {
        guard self.query != query else {
            return
        }
        self.query = query
        publish()
    }
}

/// The chat controller plus a search field above it.
private final class AyuGramDeletedChatNode: ASDisplayNode, UITextFieldDelegate {
    private let chatController: ChatController
    private let stripNode: ASDisplayNode
    private let fieldBackgroundNode: ASDisplayNode
    private let field: UITextField
    private let queryUpdated: (String) -> Void
    private var placeholder: String

    private let stripHeight: CGFloat = 52.0

    init(chatController: ChatController, presentationData: PresentationData, placeholder: String, queryUpdated: @escaping (String) -> Void) {
        self.chatController = chatController
        self.queryUpdated = queryUpdated
        self.placeholder = placeholder
        self.stripNode = ASDisplayNode()
        self.fieldBackgroundNode = ASDisplayNode()
        self.field = UITextField()

        super.init()

        fieldBackgroundNode.cornerRadius = 18.0
        fieldBackgroundNode.clipsToBounds = true
        chatController.displayNode.clipsToBounds = true
        addSubnode(chatController.displayNode)
        addSubnode(stripNode)
        addSubnode(fieldBackgroundNode)
        updatePresentationData(presentationData)
    }

    override func didLoad() {
        super.didLoad()
        field.font = UIFont.systemFont(ofSize: 16.0)
        field.returnKeyType = .search
        field.autocorrectionType = .no
        field.autocapitalizationType = .none
        field.clearButtonMode = .whileEditing
        field.delegate = self
        field.addTarget(self, action: #selector(textChanged), for: .editingChanged)
        view.addSubview(field)
    }

    func updatePresentationData(_ presentationData: PresentationData) {
        let theme = presentationData.theme
        backgroundColor = theme.list.blocksBackgroundColor
        stripNode.backgroundColor = theme.list.blocksBackgroundColor
        fieldBackgroundNode.backgroundColor = theme.list.itemBlocksBackgroundColor
        field.textColor = theme.list.itemPrimaryTextColor
        field.tintColor = theme.list.itemAccentColor
        field.keyboardAppearance = theme.rootController.keyboardColor.keyboardAppearance
        field.attributedPlaceholder = NSAttributedString(string: placeholder, attributes: [.foregroundColor: theme.list.itemPlaceholderTextColor, .font: UIFont.systemFont(ofSize: 16.0)])
    }

    @objc private func textChanged() {
        queryUpdated(field.text ?? "")
    }

    func textFieldShouldReturn(_ textField: UITextField) -> Bool {
        textField.resignFirstResponder()
        return true
    }

    func containerLayoutUpdated(_ layout: ContainerViewLayout, navigationHeight: CGFloat, transition: ContainedViewLayoutTransition) {
        let sideInset: CGFloat = 16.0 + layout.safeInsets.left
        let stripFrame = CGRect(origin: CGPoint(x: 0.0, y: 0.0), size: CGSize(width: layout.size.width, height: navigationHeight + stripHeight))
        transition.updateFrame(node: stripNode, frame: stripFrame)

        let fieldFrame = CGRect(origin: CGPoint(x: sideInset, y: navigationHeight + 8.0), size: CGSize(width: max(0.0, layout.size.width - sideInset - 16.0 - layout.safeInsets.right), height: 36.0))
        transition.updateFrame(node: fieldBackgroundNode, frame: fieldFrame)
        field.frame = fieldFrame.insetBy(dx: 12.0, dy: 0.0)

        let chatFrame = CGRect(origin: CGPoint(x: 0.0, y: stripFrame.maxY), size: CGSize(width: layout.size.width, height: max(0.0, layout.size.height - stripFrame.maxY)))
        transition.updateFrame(node: chatController.displayNode, frame: chatFrame)
        // The chat gets the same layout, with the search strip reserved above it.
        let insets = UIEdgeInsets(top: 0.0, left: layout.safeInsets.left, bottom: layout.intrinsicInsets.bottom, right: layout.safeInsets.right)
        let chatLayout = ContainerViewLayout(size: chatFrame.size, metrics: layout.metrics, deviceMetrics: layout.deviceMetrics, intrinsicInsets: insets, safeInsets: UIEdgeInsets(top: 4.0, left: layout.safeInsets.left, bottom: layout.intrinsicInsets.bottom, right: layout.safeInsets.right), reservedCorners: layout.reservedCorners, division: layout.division, additionalInsets: layout.additionalInsets, statusBarHeight: nil, inputHeight: layout.inputHeight, inputHeightIsInteractivellyChanging: false, inVoiceOver: false, presentedInFormSheet: false)
        chatController.containerLayoutUpdated(chatLayout, transition: transition)
    }
}

/// A read-only chat with the messages AyuGram kept after they were deleted.
final class AyuGramDeletedChatViewController: ViewController {
    private let context: AccountContext
    private let contents: AyuGramDeletedChatContents
    private let chatController: ChatController
    private let more: ((ViewController) -> Void)?
    private var presentationData: PresentationData
    private var presentationDataDisposable: Disposable?

    private var node: AyuGramDeletedChatNode {
        displayNode as! AyuGramDeletedChatNode
    }

    init(context: AccountContext, peerId: EnginePeer.Id, title: String, more: ((ViewController) -> Void)?) {
        self.context = context
        self.more = more
        let presentationData = context.sharedContext.currentPresentationData.with { $0 }
        self.presentationData = presentationData
        let contents = AyuGramDeletedChatContents(context: context, peerId: peerId)
        self.contents = contents
        self.chatController = context.sharedContext.makeChatController(context: context, chatLocation: .customChatContents, subject: .customChatContents(contents: contents), botStart: nil, mode: .standard(.embedded(invertDirection: false)), params: nil)

        super.init(navigationBarPresentationData: NavigationBarPresentationData(presentationData: presentationData))

        statusBar.statusBarStyle = presentationData.theme.rootController.statusBarStyle.style
        self.title = title
        navigationItem.backBarButtonItem = UIBarButtonItem(title: presentationData.strings.Common_Back, style: .plain, target: nil, action: nil)
        if more != nil {
            navigationItem.rightBarButtonItem = UIBarButtonItem(title: "•••", style: .plain, target: self, action: #selector(morePressed))
        }

        presentationDataDisposable = (context.sharedContext.presentationData
        |> deliverOnMainQueue).start(next: { [weak self] presentationData in
            guard let self else {
                return
            }
            let previousTheme = self.presentationData.theme
            self.presentationData = presentationData
            guard previousTheme !== presentationData.theme else {
                return
            }
            self.statusBar.statusBarStyle = presentationData.theme.rootController.statusBarStyle.style
            self.navigationBar?.updatePresentationData(NavigationBarPresentationData(presentationData: presentationData), transition: .immediate)
            if self.isNodeLoaded {
                self.node.updatePresentationData(presentationData)
            }
        })
    }

    required init(coder aDecoder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    deinit {
        presentationDataDisposable?.dispose()
    }

    @objc private func morePressed() {
        view.endEditing(true)
        more?(self)
    }

    override func loadDisplayNode() {
        let contents = self.contents
        displayNode = AyuGramDeletedChatNode(chatController: chatController, presentationData: presentationData, placeholder: i18n("Ayu.DeletedSearchText", presentationData.strings.baseLanguageCode), queryUpdated: { query in
            contents.hashtagSearchUpdate(query: query)
        })
        chatController.parentController = self
        chatController.customNavigationController = navigationController as? NavigationController
        chatController.willMove(toParent: self)
        addChild(chatController)
        chatController.didMove(toParent: self)
        displayNodeDidLoad()
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        chatController.customNavigationController = navigationController as? NavigationController
    }

    override func containerLayoutUpdated(_ layout: ContainerViewLayout, transition: ContainedViewLayoutTransition) {
        super.containerLayoutUpdated(layout, transition: transition)
        node.containerLayoutUpdated(layout, navigationHeight: navigationLayout(layout: layout).navigationFrame.maxY, transition: transition)
    }
}

/// The viewer for a chat's kept deleted messages.
func ayuGramDeletedChatViewer(context: AccountContext, peerId: EnginePeer.Id, title: String, more: ((ViewController) -> Void)? = nil) -> ViewController {
    AyuGramDeletedChatViewController(context: context, peerId: peerId, title: title, more: more)
}
