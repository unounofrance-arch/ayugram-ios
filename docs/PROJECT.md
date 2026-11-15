# AyuGram for iOS — полное описание проекта

Документ для того, кто будет это поддерживать через полгода. Здесь всё: откуда взялся код, что в
нём переписано, что удалено и почему, как собрать, как проверить и что ломается.

Репозиторий: `github.com/AlphaWolf458/ayugram-ios` (ветка `main`, самостоятельный репозиторий,
не форк на GitHub). Лицензия GPL-2.0, как у базы.

---

## 1. Что это

Клиент Telegram для iOS на базе Swiftgram. База закреплена на коммите
`Swiftgram/Telegram-iOS@cf8b23beaaac4126a396337ac2d5be13f9f76b66`; в `versions.json`:
Telegram 13.2, Xcode 27.1, Bazel 9.2.0, macOS 27.

Поверх базы: функциональность AyuGram (ghost mode, сохранение удалённых сообщений, экспорт чата,
брендинг) — переписана своим кодом в отдельных модулях `Ayu*`, плюс бэкенд Swiftgram, оставленный
по требованию заказчика.

## 2. Идентичность для Telegram

| Параметр | Значение | Где задаётся |
|---|---|---|
| `api_id` / `api_hash` | официальная пара клиента Telegram-iOS | секреты репозитория → `build-input/configuration.json` |
| `app_version` | 13.2 (`CFBundleShortVersionString`), без приписок | `versions.json` |
| `device_model` | `platformString()` — реальная модель iPhone | MTProtoKit, не переопределяется |
| `CFBundleDisplayName` | AyuGram | `Telegram/Info.plist` |
| bundle id | `com.ayugram.ios` | секрет `APP_BUNDLE_ID` |
| `APPLE_TEAM_ID` | `ABCDE12345` — плейсхолдер, подписи нет | секрет |

Следствие, записанное честно: в «Активных сеансах» запись выглядит как обычный Telegram-iOS.
Чтобы там было «AyuGram», нужна своя пара с my.telegram.org.

## 3. Структура дерева

```
Telegram/                 приложение: AppDelegate-обвязка, Info.plist, иконки
Swiftgram/                модули форка: SG* (Swiftgram) и Ayu* (наши)
submodules/               TelegramCore, TelegramUI, Postbox, Display, GalleryUI, …
third-party/              td, webrtc, tgcalls, dav1d, libvpx — вендорено, не трогаем
build-system/Make/        Make.py: генерация проекта и сборка
build-input/              configuration.json — генерируется CI из секретов
ci/                       проверки исходников и сборка в Actions
push-server/              релей пушей (Node, ES-модуль)
docs/                     эта документация
AYUGRAM-REWRITE.md        журнал «было / стало» по модулям
```

Правило: фича живёт в своём модуле, а хук в апстриме — одна-две строки. Правка апстрима длиннее
пяти строк — повод вынести её в модуль.

## 4. Где что лежит по фичам

| Фича | Файлы |
|---|---|
| Ghost mode (прочтения, онлайн, печатает, запись, загрузка, сторис) | `submodules/TelegramCore/.../Messages/AyuGramDeferredReads.swift`, `AyuGramManualReceipts.swift`, `AyuGramGhostSending.swift`, `AyuOfflineGuard.swift` |
| Сохранение удалённых и изменённых | `AyuGramMessageHistory.swift`, `AyuGramRetainedMessages.swift`, `AyuGramDeletedChats.swift`, `AyuGramNotifiedMessages.swift`, `AyuGramDeletedReplies.swift` |
| Экспорт чата | `Swiftgram/SGSettingsUI/Sources/AyuGramChatExport.swift` |
| Экран истории | `AyuGramHistoryController.swift`, `AyuGramHistoryCardItem.swift`, `AyuGramSettingsHeroItem.swift` |
| Чаты с удалёнными | `AyuGramDeletedChatsController.swift`, `AyuGramDeletedChatViewer.swift` |
| Настройки | `Swiftgram/SGSimpleSettings/Sources/AyuGramSettings.swift`, `SGSettingsUI/Sources/AyuGramSettingsScreen.swift` |
| Брендинг, бейджи, иконки | `AyuGramAppBadge.swift`, `AyuGramClientBadges.swift`, `AyuGramIconSettings.swift`, `AyuGramGhostButton.swift`, `AyuPinnedCountSliderItem.swift` |
| Push | `AccountData/AyuGramPush.swift` (клиент), `push-server/server.js` (сервер) |
| Ссылки, локализация | `AyuGramEmojiLinks.swift`, `SGStrings` (без изменений относительно Swiftgram) |

Точки в апстриме, куда вставлены хуки: `ManagedAccountPresence`, `ManagedLocalInputActivities`,
`SynchronizePeerReadState`, `ApplyMaxReadIndexInteractively`,
`ManagedSynchronizeViewStoriesOperations`, `ManagedConsumePersonalMessagesActions`,
`ChatController`, `GalleryController`, `SecretMediaPreviewController`,
`SetSecretChatMessageAutoremoveTimeoutInteractively`, `AppDelegate`, `ChatInterfaceStateContextMenus`.

## 5. Журнал решений

| Решение | Причина |
|---|---|
| фичи — в модулях `Ayu*`, а не патчами апстрима | обновление базы без конфликтов |
| ghost-функции реализованы локально, без сети | по исходному требованию |
| уведомления о скриншотах в secret chats **не отправляются** | требование заказчика (осознанный обход защиты второй стороны) |
| история хранит секретные чаты и таймерный контент, у копии срезаются `Autoremove`/`Autoclear` | требование заказчика |
| экспорт: секретные чаты из локального стора, protected-контент включён, лимитов нет | требование заказчика |
| импорт истории отсутствует | позволяет подделать входящие сообщения |
| push — только через свой релей и Bark | APNs недоступен форку |
| бэкенд Swiftgram сохранён (`api.swiftgram.app`, перевод, Pro) | требование заказчика |
| `SGGHSettings` удалён | код был мёртвым, а сам механизм — скачиваемый JSON |
| ссылки на канал и профиль автора форка удалены | сборка не должна вести к чужому аккаунту |

## 6. Безопасность: что проверено

**Методика.** Скан всех Mach-O в готовом IPA (magic `cffaedfe`/`cefaedfe`/`cafebabe`), извлечение
строк, сборка списка хостов; грепы по дереву на опасные вызовы; сверка `Swiftgram/` с официальным
репозиторием по хешам; проверка отсутствия аналитических SDK.

**Хосты в собранном IPA:**

| Группа | Адреса |
|---|---|
| Telegram | `telegram.org`, `t.me`, `web.telegram.org`, `core.telegram.org`, `translations.telegram.org`, шардинг `a./k./z.t.me`, `pmt.me` |
| Swiftgram (оставлено сознательно) | `api.swiftgram.app`, `my.swiftgram.app`, `raw.githubusercontent.com` |
| Наш релей | `push.czechcloud.info` |
| Перевод | `translate.google.com` |
| Системное | `maps.apple.com`, `itunes.apple.com`, `dns.google.com` (DoH в MtProtoKit) |

Нет ни одного `workers.dev`, `api.day.app`, `update.json`, `ayugram-push`, `mapix3`.

**Отличие от официального Swiftgram.** В `Swiftgram/` 275 файлов: 206 совпадают байт в байт,
69 отличаются — 16 добавлены нами, 2 удалены (`SGGHSettings`), 52 изменены (15 кода и BUILD,
37 файлов локализации). Все 15 изменённых файлов прочитаны построчно:

| Файл | Изменение | Оценка |
|---|---|---|
| `SGAppGroupIdentifier` | фолбэк контейнера без app group | нужно для сайдлоада |
| `SGDBReset`, `SGLogger` | используют тот же фолбэк | безобидно |
| `SGStatus`, `SGSimpleSettings` | статус зажимается в ≥2, чтобы remote-флаг не отключал клиент | безобидно |
| `SGItemListUI`, `SliderPercentageItem` | новый case слайдера, переход на API `neighbors` | UI |
| `SGProUI/AppBadgeSelectorController` | выбор бейджа из таблицы стилей | UI |
| `SGPayWall` | убран блок текста | UI |
| `SGSettingsController` | убран лишний weak-capture | безобидно |
| `SGIQTP` | `internal import TelegramApi` | совместимость |
| `FLEX.BUILD`, `Playground/BUILD`, `SGLogging/BUILD`, `SGSettingsUI/BUILD` | зависимости и `load(...)` | сборка |

**Чего эти проверки не доказывают.** Отсутствие закладки в 146 МБ чужого кода. Аудит по шаблонам
и CodeQL — не доказательство, а снижение вероятности. Утверждать можно только перечисленное выше.

**Известные остаточные каналы:** бэкенд Swiftgram (`settings`, `regdate/<id>`, `validate`),
загрузка файлов перевода с `raw.githubusercontent.com` (штатное поведение Swiftgram, файл
байт-в-байт их), Google-перевод по кнопке, свой релей.

## 7. Сборка

### Локально (macOS, Apple Silicon)

Xcode 27.1 обязателен: он существует только под arm64, на Intel не запускается, macOS 27 на Intel
не ставится. `Make.py` сверяет версию и падает при несовпадении.

```bash
python3 build-system/Make/Make.py --bazel=<bazel-9.2.0-darwin-arm64> generateProject \
    --configurationPath=build-input/configuration.json \
    --xcodeManagedCodesigning --buildNumber=<N> --disableProvisioningProfiles
python3 build-system/Make/Make.py --bazel=<...> build --configuration=release_arm64 \
    --configurationPath=build-input/configuration.json --buildNumber=<N> --continueOnError
```

Выход: `bazel-bin/Telegram/Swiftgram.ipa`.

### CI

`.github/workflows/ayugram-ios.yml`, `runs-on: xcode-27`, лимит 6 ч. Шаги: checkout с сабмодулями →
выбор Xcode из `versions.json` → очистка диска → Metal toolchain → восстановление кэша Bazel →
проверки исходников → сборка → сохранение кэша → загрузка артефакта → удаление файлов с секретами.

- номер сборки: `200000 + run_number*100 + run_attempt`;
- build-job: `contents: read`, публикация — отдельная job с `contents: write`;
- сторонние actions пинятся по SHA, `checkout` с `persist-credentials: false`;
- секреты: `TELEGRAM_API_ID`, `TELEGRAM_API_HASH`, `APPLE_TEAM_ID`, `APP_BUNDLE_ID`.

Время: холодная 2–4 ч, тёплая по кэшу 10–60 мин. Проверки исходников падают за ~6 мин — это
дешёвая итерация.

## 8. Push (удалён из клиента)

Функция убрана по требованию заказчика: клиентский код, строка настроек и регистрация при
запуске удалены. Серверная часть (`push-server/`) осталась в репозитории как отдельный сервис,
но приложение её не использует.

Историческая схема, если понадобится вернуть — APNs форку недоступен: Telegram не имеет сертификата на наш bundle id. Схема:

```
Telegram ──web push (RFC 8291, aes128gcm)──► свой релей ──► Bark ──► баннер
                                                 ▲
                     приложение: POST /register (id, приватный ключ, auth, ключ Bark)
```

- клиент генерирует P-256 пару и 16-байтовый `auth`, приватный ключ — в Keychain;
- регистрируется у Telegram как Web Push (`registerDevice`, tokenType 10);
- релей расшифровывает тело (ECDH P-256 + HKDF + aes128gcm) и пересылает текст в Bark;
- пока приложение на экране, клиент каждые 45 с шлёт `/active`, релей такие пуши отбрасывает.

Развёртывание и грабли — `docs/PUSH.md`; промт для агента на сервере — `docs/PUSH-SERVER-PROMPT.md`.

Ограничения: баннер от Bark, не от AyuGram; звонки в фоне не работают (нужен PushKit + CallKit);
текст видят свой сервер и Bark; механизм web push неофициальный.

## 9. Как добавить фичу

1. Модуль `Swiftgram/Ayu<Имя>` или файл в существующем `Ayu*`.
2. Публичный API с префиксом `ayuGram*` — чтобы хук был одной строкой.
3. Хук в апстриме: одна-две строки, всегда с проверкой настройки.
4. Тумблер в `AyuGramSettings` + строка в `AyuGramSettingsScreen` + ключи в `SGStrings`.
5. Проверка в `ci/ayugram_*_checks.py`, если фича критична.
6. Запись в §4 и §5 этого файла.

## 10. Что ломается и как чинить

| Симптом | Причина | Лечение |
|---|---|---|
| `cannot convert 'Int32' to 'ItemCacheCollectionId'` | константа коллекции кэша объявлена `Int32` | `ItemCacheCollectionId` (= Int64) |
| `type 'X' does not conform to 'Equatable'` | `ItemListNodeEntry` наследует `Comparable`; не все payload-ы Equatable | сделать вложенные структуры `Equatable` |
| `cannot convert 'Int32' to 'Int'` | `section.rawValue` это `Int32`, `id` — `Int` | `Int(section.rawValue)` |
| `call can throw, but it is not marked with 'try'` | `P256.KeyAgreement.PrivateKey(rawRepresentation:)` | `try?` |
| `consecutive statements on a line must be separated by ';'` | аннотирован один параметр в списке замыкания | взять весь список в скобки |
| `AssertionError: <ключ>` | новый ключ настроек не в allowlist | добавить в `NEW_KEYS` (`ci/ayugram_ghost_checks.py`) |
| `assert after.count('…') == N` | проверка ищет дословную строку | не переформатировать её или поправить проверку |
| `xcodebuild -version` mismatch | Xcode на раннере ≠ `versions.json` | взять нужный образ |
| джоба умирает по диску | кэши Xcode/симуляторов | шаг очистки перед сборкой |
| логи `BlobNotFound` | джоба не завершилась | ждать |

## 11. Известные ограничения

- сборка не подписана: ставить через AltStore/Sideloadly/TrollStore;
- push работает только через свой релей и Bark, звонки в фоне — нет;
- `api_id` чужой (официальный Telegram-iOS): своё имя в сессиях только со своей парой;
- `SGGHSettings` удалён, загрузка локалей с GitHub осталась (поведение Swiftgram);
- `ci/ayugram_compatibility.py::check_silent_video` — мёртвая ветка с гардом, оставлена для истории;
- CodeQL: алерты только в вендоренном коде (`third-party/ffmpeg`, `webrtc`, `libjxl`).
