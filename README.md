# AyuGram for iOS

> Полное описание проекта, архитектура, аудит и инструкции по поддержке — [docs/PROJECT.md](docs/PROJECT.md).

Unofficial, open-source Telegram client for iOS built on [Swiftgram](https://github.com/Swiftgram/Telegram-iOS), which is itself based on [Telegram for iOS](https://github.com/TelegramMessenger/Telegram-iOS).

The base is pinned to `Swiftgram/Telegram-iOS@cf8b23beaaac4126a396337ac2d5be13f9f76b66` (`versions.json`: Telegram 13.2, Xcode 27.1, Bazel 9.2.0).

## Features

- **Ghost mode** — separate switches for read receipts, online status, typing, recording, upload progress and story views. A quick toggle sits in the chat list; a sent message can still mark its chat read on demand.
- **Message history** — keeps deleted and edited messages of chosen chats on the device, with photos, videos, voice and round messages. Secret chats and one-time content are kept as well; the timer attributes are stripped from the kept copy so it does not expire twice.
- **Content** — saving and forwarding from restricted chats is a switch, **off by default**. Screenshot and screen-recording notices in secret chats are not sent.
- **Export** — a chat can be exported to text or ZIP, secret chats included (their messages come from the local store), protected content included, no size or entry limits.
- **Push** — a sideloaded build cannot receive APNs pushes from Telegram, so the client registers a Web Push subscription against a relay of your own, which forwards the notification to the Bark app. Set the relay address and the Bark key in **Settings → Notifications**.
- **Appearance** — local themes, backgrounds and icons (AyuClassic, AyuPurple, AyuRed). No network.

## Swiftgram features

Swiftgram's own feature set is kept, including the parts that talk to Swiftgram's backend:

- Swiftgram settings and their remote feed (`api.swiftgram.app`), the bot web app (`my.swiftgram.app`),
  the registration-date lookup, the Swiftgram Pro purchase and its receipt validation.
- Translation: Telegram's own `messages.translateText` and the Google fallback the settings offer.
- Content analysis, Swiftgram badges, themes, chat-list and message-list tweaks.

That backend sees what Swiftgram's own app sends it: an app-scoped token derived from the account,
a DeviceCheck device token and, when you buy Pro, the receipt. It is a third party; if you do not
want that, build with the `standard` branch of an upstream Swiftgram checkout instead.

## What AyuGram does not add

- No AyuGram push relay, no Bark, no third-party notification service.
- No update manifest and no in-app IPA install: the build you have is the build you run.
- No chat import: an import file can forge incoming messages, so it is deliberately absent.
- No silent-audio keep-alive and no background audio tricks.

Everything AyuGram stores stays on the device. Secrets live in the Keychain, not in `UserDefaults`,
and the session log carries counts, never account, chat or message identifiers.

## About `api_id`

`api_id`/`api_hash` come from repository secrets (`TELEGRAM_API_ID`, `TELEGRAM_API_HASH`) and are compiled in. That pair belongs to whoever registered it: Telegram names the session after it in **Active Sessions** and can restrict it. Build with your own pair from [my.telegram.org](https://my.telegram.org) to get your own name and your own risk. This repository ships no keys.

## Branches

| Branch | Contents |
| --- | --- |
| `standard` | Swiftgram with the AyuGram features |
| `custom` | `standard` plus the appearance options |
| `upstream` | Unmodified Swiftgram this project is based on |

## Building

The app is built by GitHub Actions as unsigned IPAs. Sign them with your own certificate (AltStore, SideStore, Sideloadly, ESign, Feather, …) or run them in LiveContainer.

1. Fork or clone this repository.
2. In **Settings → Secrets and variables → Actions**, add:
   - `TELEGRAM_API_ID` and `TELEGRAM_API_HASH` — from [my.telegram.org](https://my.telegram.org)
   - `APPLE_TEAM_ID` — a 10-character team id (a placeholder such as `ABCDE12345` is enough for an unsigned build)
   - `APP_BUNDLE_ID` — the bundle identifier to build with
3. Open **Actions → AyuGram iOS → Run workflow** and choose the variant.
4. Download the IPA from the run's artifacts or from the `build-NNNNNN` release.

`ci/` holds the build driver, the source checks and the IPA verification. `build-manifest.json` next to the IPA records the upstream SHA, source commit, Xcode, Bazel, build number, extensions, bundle id, version and the IPA SHA256.

## Updating to a new Swiftgram or Telegram version

Fetch the new upstream revision into the `upstream` branch, then merge `upstream` into `standard` and `standard` into `custom`, resolving any conflicts.

## License

GPL-2.0, the same as Telegram for iOS and Swiftgram. See [LICENSE](LICENSE).

## Disclaimer

This project is not affiliated with Telegram or Swiftgram. Ghost-mode features break Telegram's rules and can get an account limited or banned, and the `api_id` belongs to whoever registered it. Use it on an account you can afford to lose.
