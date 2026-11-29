# AyuGram-iOS — что было и что стало

Документ описывает каждый изменённый модуль: что делал исходный код форка, что делает
переписанный, и чем это проверено. Ведётся по мере работы; расхождения с кодом считаются
багом документации.

База: `Swiftgram/Telegram-iOS@cf8b23beaaac4126a396337ac2d5be13f9f76b66` (GPL-2.0), ветка
`main` в `unounofrance-arch/ayugram-ios`.

## 1. Идентичность для Telegram

| Параметр | Значение | Откуда |
|---|---|---|
| api_id / api_hash | пара официального клиента Telegram-iOS, лежит в `build-input/configuration.json` | секреты репозитория |
| app_version | `CFBundleShortVersionString` = 13.2, без приписок | `AppDelegate.swift` |
| device_model | `platformString()` (например iPhone15,3) | MTProtoKit, не менялось |
| CFBundleDisplayName | AyuGram | брендинг |
| bundle id | задаётся секретом `APP_BUNDLE_ID` | CI |

Следствие, записанное честно: в «Активных сеансах» запись будет выглядеть как обычный
клиент Telegram-iOS, а не Swiftgram. Своя пара выдаётся только на my.telegram.org.

## 2. Удалено полностью (сеть и удалённое управление)

| Что было | Почему убрано |
|---|---|
| `push-relay/`, `AyuGramWebPush`, Bark | сторонний push-релей: видел текст уведомлений |
| `update.json` + установка IPA из манифеста | удалённое обновление и запуск чужого кода |
| remote `banned`/`blocked` из сети | дистанционное отключение приложения |
| keep-alive с тихим WAV | трюк с audio-session для работы в фоне |
| импорт истории чата | позволяет подделать входящие (автор, таймстампы) |
| `ci/ayugram_scam_report.py` и его тесты | отправка данных о пользователях наружу |
| бэкенд Swiftgram (`api.swiftgram.app`, `my.swiftgram.app`) | по прямому указанию заказчика удалён, затем **возвращён** — см. §4 |

## 3. Переписано своим кодом

45 файлов `Ayu*` в исходном дереве. Переписаны все поставляемые: 43 из 45 отличаются от
исходного коммита. Два оставшихся — `ci/tests/AyuGramClientBadgesTests.swift` и
`ci/tests/AyuGramSilentVideoTests.swift`, это тесты CI, в приложение не входят.

| Модуль | Было | Стало |
|---|---|---|
| `AyuOfflineGuard` | обёртка над сетевым флагом | локальная проверка соединения |
| `AyuGramDeferredReads` | список отложенных прочтений | то же, ключ кэша типизирован `ItemCacheCollectionId`, ёмкость 500, сброс порциями по 100 |
| `AyuGramManualReceipts` | ручная отправка чеков | тот же API, состояние в одном месте |
| `AyuGramGhostSending` | подмена отправки | зеркала вложений через ItemCache, без сети |
| `AyuGramContentProtection` | `ayuGramSuppressesScreenshotNotices() -> true` | восстановлено по требованию заказчика: уведомления о скриншотах в secret chats не уходят |
| `AyuGramRetainedMessages` | сохранение копий | копия срезает `Autoremove`/`Autoclear`, чтобы не истечь повторно |
| `AyuGramMessageHistory` | хранилище удалённых | `ayuGramIsRetainable` снова пускает secret chats и таймерный контент |
| `AyuGramDeletedChats` | список чатов с удалёнными | тот же список, другой обход |
| `AyuGramChatExport` | экспорт в WhatsApp-формат | секретные чаты выгружаются из локального стора, protected-контент включён, лимитов нет, переводы строк настоящие |
| `AyuGramSettingsScreen` + `AyuGramSettings` | экран настроек | тумблеры реальные; `messageHistory`, `savePhotos` больше не `get { true } set {}` |
| `AyuGramHistoryController` | список записей | фильтры, счётчики, поиск — в одном редьюсере |
| `AyuGramDeletedChatsController` | список чатов | без изменений поведения |
| `AyuGramDeletedChatViewer` | чат только для чтения | `ChatCustomContentsProtocol` с фильтром по тексту и автору |
| `AyuGramHistoryCardItem` | карточка записи | геометрия та же; шапка, текст и медиа разложены по трём методам, пара цветов аватара отдаётся одной функцией, декодирование кадра видео вынесено в отдельный метод |
| `AyuGramSettingsHeroItem` | шапка настроек | та же вёрстка |
| `AyuGramSessionLog` | журнал сессий | без id аккаунтов и чатов |
| `AyuGramClientBadges` | бейджи клиентов | `refresh()` восстановлен, словарь пополняется |
| `AyuGramGhostButton` | кнопка-призрак 30×30 | глиф рисуется кодом |
| `AyuGramAppBadge` | 8 стилей бейджа | палитры в таблице, крапинки через seeded-генератор, мёртвые ветки убраны |
| `AyuPinnedCountSliderItem` | слайдер 5…30 | диапазон и геометрия те же, мёртвая ветка «батарейки» удалена |
| `AyuGramPeekOnline` | подглядывание онлайна | «мост» стал структурой, запрос присутствия один на все источники, восстановление приватности гарантировано после запроса |
| `AyuLocalPinnedChats`, `AyuGramIconSettings`, `AyuGramAppearanceEntry`, `AyuGramHooks`, `AyuGramLinks`, `AyuGramEmojiLinks`, `AyuGramNotifiedMessages`, `AyuGramDeletedReplies` | разные | переписаны, поведение сохранено |

## 4. Swiftgram

По указанию заказчика бэкенд Swiftgram оставлен целиком: `SGAPI`, удалённые настройки,
reg-date, `my.swiftgram.app` для бота-настроек, Google-перевод, Pro, IAP, content analysis.
Вырезаны только push-релей, `update.json`, установка IPA и импорт чата.

## 5. Безопасность: что проверялось

- **Строки в бинарях.** Скрипт `ipa_binary_scan.py` проходит все Mach-O в IPA, тянет строки и
  собирает хосты. В первой сборке нашлись сторонний push-релей на `*.workers.dev`,
  `raw.githubusercontent.com` (update.json), `api.swiftgram.app`, `my.swiftgram.app`. Первые два
  устранены удалением кода; вторые два остаются сознательно (см. §4).
- **Вызовы.** По дереву: нет `URLSession` к не-телеграмовским хостам, нет `SecItem` на чужие
  сервисы, нет `dlopen`/`dlsym`/`NSClassFromString` с внешними строками, нет `posix_spawn`,
  нет `eval`/`JSContext` вне мини-аппов.
- **Заглушки настроек.** Ни одного `get { true } set {}` в наших файлах; `messageHistory` и
  `savePhotos` стали настоящими полями.
- **Логи.** Из `AyuGramSessionLog` и соседних убраны id аккаунтов, чатов и сообщений.
- **CodeQL.** default setup на форке (swift, c-cpp, python): алерты только в вендоренном коде
  (`third-party/ffmpeg`, `webrtc`, `libjxl`), в наших файлах — 0.
- **Хосты, которые остаются сознательно** (бэкенд Swiftgram сохранён по указанию заказчика):
  `api.swiftgram.app`, `my.swiftgram.app`, `raw.githubusercontent.com` (настройки `SGGHSettings`
  и локали `SGStrings`), `translate.googleapis.com`. В строгом режиме §0 из них не должно быть
  ни одного — расхождение зафиксировано в `docs/MAINTAINING.md` §8 вместе со способом убрать.

Чего эти проверки не доказывают: отсутствие закладки в чужом коде. Аудит по шаблонам и CodeQL —
не формальное доказательство. Единственное, что можно утверждать по факту: сеть идёт только к
Telegram и к бэкенду Swiftgram, опасных вызовов не найдено.

## 6. Открытые пункты

1. `ci/tests/AyuGramClientBadgesTests.swift`, `ci/tests/AyuGramSilentVideoTests.swift` — тесты,
   не поставляемый код; оставлены как есть.
2. Урок при удалении «мёртвого» кода: проверять настоящее имя символа, а не догадку.
   `AyuGramPeekOnline` выглядел неиспользуемым по грепу `ayuGramPeekOnline`, но вызывается как
   `ayuPeekOnline` из `TelegramEnginePeers` и `PeerInfoScreenPerformButtonAction`.

## 7. Сборка

`.github/workflows/ayugram-ios.yml`, `runs-on: xcode-27`, лимит 6 ч, кэш
`~/telegram-bazel-cache` (restore + save даже при падении), сборка без подписи,
артефакт `bazel-bin/Telegram/Swiftgram.ipa`. Номер сборки: `200000 + run_number*100 + run_attempt`.
Права: build-job — `contents: read`, публикация — отдельная job с `contents: write`.
