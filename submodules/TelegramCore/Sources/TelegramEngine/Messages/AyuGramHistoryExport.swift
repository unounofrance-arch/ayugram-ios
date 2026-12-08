import Foundation
import Postbox
import SwiftSignalKit
internal import TelegramApi
import MtProtoKit

/// One page of a chat's history straight from the server, newest first: up to `limit` messages
/// older than `offsetId` (0 starts at the newest). `totalCount` is the server's count for the
/// whole chat. Nil when the request fails; an empty page means the chat start was reached.
/// Nothing is written to the local history.
func _internal_ayuExportHistoryPage(account: Account, peerId: PeerId, offsetId: Int32, limit: Int32) -> Signal<(messages: [Message], totalCount: Int)?, NoError> {
    let accountPeerId = account.peerId
    return account.postbox.transaction { transaction -> Peer? in
        transaction.getPeer(peerId)
    }
    |> mapToSignal { peer -> Signal<(messages: [Message], totalCount: Int)?, NoError> in
        guard let peer, let inputPeer = apiInputPeer(peer) else {
            return .single(nil)
        }
        return account.network.request(Api.functions.messages.getHistory(peer: inputPeer, offsetId: offsetId, offsetDate: 0, addOffset: 0, limit: limit, maxId: Int32.max - 1, minId: 0, hash: 0))
        |> map(Optional.init)
        |> `catch` { _ -> Signal<Api.messages.Messages?, NoError> in
            return .single(nil)
        }
        |> map { result -> (messages: [Message], totalCount: Int)? in
            guard let result else {
                return nil
            }
            let apiMessages: [Api.Message]
            let apiChats: [Api.Chat]
            let apiUsers: [Api.User]
            let totalCount: Int
            switch result {
            case let .channelMessages(data):
                apiMessages = data.messages
                apiChats = data.chats
                apiUsers = data.users
                totalCount = Int(data.count)
            case let .messages(data):
                apiMessages = data.messages
                apiChats = data.chats
                apiUsers = data.users
                totalCount = data.messages.count
            case let .messagesSlice(data):
                apiMessages = data.messages
                apiChats = data.chats
                apiUsers = data.users
                totalCount = Int(data.count)
            case .messagesNotModified:
                apiMessages = []
                apiChats = []
                apiUsers = []
                totalCount = 0
            }

            var peers: [PeerId: Peer] = [peer.id: peer]
            for chat in apiChats {
                if let groupOrChannel = parseTelegramGroupOrChannel(chat: chat) {
                    peers[groupOrChannel.id] = groupOrChannel
                }
            }
            for user in apiUsers {
                let telegramUser = TelegramUser(user: user)
                peers[telegramUser.id] = telegramUser
            }

            var messages: [Message] = []
            for apiMessage in apiMessages {
                if let storeMessage = StoreMessage(apiMessage: apiMessage, accountPeerId: accountPeerId, peerIsForum: peer.isForumOrMonoForum), let message = locallyRenderedMessage(message: storeMessage, peers: peers) {
                    messages.append(message)
                }
            }
            messages.sort { $0.index > $1.index }
            return (messages: messages, totalCount: max(totalCount, messages.count))
        }
    }
}

public extension TelegramEngine {
    /// Every message of a chat that is stored on this device, oldest first.
    func ayuGramLocalChatMessages(peerId: EnginePeer.Id) -> Signal<[EngineMessage], NoError> {
        return self.account.postbox.transaction { transaction -> [EngineMessage] in
            var messages: [Message] = []
            transaction.withAllMessages(peerId: peerId, { message in
                messages.append(message)
                return true
            })
            messages.sort { $0.index < $1.index }
            return messages.map(EngineMessage.init)
        }
    }
}
