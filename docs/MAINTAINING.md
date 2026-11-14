# AyuGram-iOS — как поддерживать этот проект

Практическое руководство: что где лежит, как собрать, как добавить фичу, что ломается и
почему. Дополняет `AYUGRAM-REWRITE.md` (там «было / стало» по модулям).

---

## 1. Что это за дерево

Форк `Swiftgram/Telegram-iOS` (GPL-2.0), в котором поверх апстрима лежат модули форка:
`Swiftgram/SG*` — фичи Swiftgram, `Ayu*` — фичи AyuGram. Сборка — Bazel через
`build-system/Make/Make.py`, проект генерируется из `versions.json` и `MODULE.bazel`.

```
Telegram/              приложение (AppDelegate, Info.plist, ассеты иконок)
Swiftgram/             модули форка: SG* (Swiftgram) и Ayu* (AyuGram)
submodules/            TelegramCore, TelegramUI, Postbox, Display, GalleryUI, ...
third-party/           td, webrtc, tgcalls, dav1d, libvpx (вендорено, не трогаем)
build-system/Make/     Make.py — генерация проекта и сборка
build-input/           configuration.json (api_id/hash, bundle id) — генерируется CI
ci/                    проверки исходников и сборка в GitHub Actions
docs/                  эта документация
AYUGRAM-REWRITE.md     журнал «было / стало» по каждому модулю
```

Ключевое правило: **фичи живут в своих модулях**, а не патчами в глубине апстрима. Хуки в
апстриме — короткие, в одну-две строки, с вызовом функции из `Ayu*`/`SG*`. Если правка
апстрима больше пяти строк — это повод вынести её в модуль.

## 2. Идентичность клиента

| Параметр | Где задаётся |
|---|---|
| `api_id` / `api_hash` | секреты репозитория → `build-input/configuration.json` |
| `CFBundleShortVersionString` | `versions.json` / `Telegram/Info.plist`, в сессии уходит как `app_version` |
| `CFBundleDisplayName` = AyuGram | `Telegram/Info.plist` |
| bundle id | секрет `APP_BUNDLE_ID` |
| `device_model` | `platformString()` в MTProtoKit, не переопределяется |

В «Активных сеансах» запись выглядит как обычный клиент Telegram-iOS: имя приложения берётся
из пары `api_id`, а не из `CFBundleDisplayName`. Чтобы там появилось «AyuGram», нужна **своя**
пара с my.telegram.org — тогда же меняется и запись в списке устройств.

## 3. Сборка

### Локально (macOS)

```bash
python3 build-system/Make/Make.py --bazel=<bazel-9.2.0-darwin-arm64> generateProject \
    --configurationPath=build-input/configuration.json \
    --xcodeManagedCodesigning --buildNumber=<N> --disableProvisioningProfiles
python3 build-system/Make/Make.py --bazel=<...> build --configuration=release_arm64 \
    --configurationPath=build-input/configuration.json --buildNumber=<N> --continueOnError
```

Выход: `bazel-bin/Telegram/Swiftgram.ipa`.

### Обязательные строки в `.bazelrc`

Без них сборка не проходит: отключение профилей, отключение legacy signing, `--jobs=2`,
`--worker_max_instances=SwiftCompile=1`, `PATH` для action env, снятие лимита на размер
вывода, `-no-warnings-as-errors` для rules_swift.

### Патч rules_apple

`build-system/bazel-rules/rules_apple/apple/internal/ios_rules.bzl`: `provisioning_profile_partial`
загейтен на `platform.is_device and "disable_legacy_signing" not in features`. Без этого профиль
вшивается в бандл несмотря на флаг, и IPA перестаёт быть unsigned. Скрипт сверяет SHA256 файла
до патча и возвращает файл в `finally`.

### CI

`.github/workflows/ayugram-ios.yml`, `runs-on: xcode-27`, лимит 6 ч, кэш
`~/telegram-bazel-cache` (restore + save даже при падении), перед сборкой чистка диска
(лишние Xcode, симулятор-рантаймы, Android/dotnet кэши), `ccache` и Metal toolchain.

- номер сборки: `200000 + run_number*100 + run_attempt` — уникален, чтобы апдейты сравнивались;
- build-job имеет `contents: read`; публикация — отдельная job с `contents: write`;
- сторонние actions пинятся по SHA, `checkout` с `persist-credentials: false`;
- конфиг с секретами: `chmod 600`, удаление в `finally` и в `always()`-шаге.

Холодная сборка 1.5–4 ч, тёплая по кэшу ~80 мин. Проверки исходников падают за ~6 мин — это
дешёвая итерация, используйте её: сначала прогоняйте `ci/ayugram_ci.py`, потом ждите сборку.

## 4. Проверки исходников (`ci/`)

| Файл | Что проверяет |
|---|---|
| `ayugram_ci.py` | точка входа: порядок проверок и запуск сборки |
| `ayugram_ghost_checks.py` | ghost mode: наличие вызовов в точках отправки, ключи настроек |
| `ayugram_history_checks.py` | история: Postbox-атрибут, сохранение медиа, экспорт; плюс компиляция `HistoryTests.swift` и typecheck UI-файлов под iOS 13 SDK |
| `ayugram_profile_checks.py` | идентичность, `app_version`, отсутствие лишних хостов |
| `ayugram_compatibility.py` | совместимость с апстримом: символы, которые мы используем |
| `tests/` | 27 python-тестов |

Проверки — это **литеральные** утверждения по тексту файлов (`assert 'фрагмент' in text`).
Отсюда правило: переписывая файл, не меняйте дословно те строки, которые ищет проверка —
либо обновляйте проверку вместе с кодом. Именно на этом падали прогоны: `flushDeferredReads |> then(`,
`if file.isVoice { return "ogg" }`, ключ `HistorySaveMedia` в allowlist.

Локально:

```bash
python -m unittest discover -s ci/tests -p 'test_*.py'
```

## 5. Карта фич

### Ghost mode (`submodules/TelegramCore/Sources/TelegramEngine/Messages/`)

| Файл | Роль |
|---|---|
| `AyuGramDeferredReads` | отложенные прочтения: копятся локально, отправляются пачкой по тумблеру |
| `AyuGramManualReceipts` | ручная отправка чеков |
| `AyuGramGhostSending` | зеркала вложений, отправка без «печатает» |
| `AyuOfflineGuard` | локальная проверка соединения |

Точки в апстриме: `ManagedAccountPresence`, `ManagedLocalInputActivities`,
`SynchronizePeerReadState`, `ApplyMaxReadIndexInteractively`,
`ManagedSynchronizeViewStoriesOperations`, `ManagedConsumePersonalMessagesActions`.
Каждый пункт — отдельный тумблер в `AyuGramSettings`.

### История сообщений

`AyuGramMessageHistory` (Postbox-атрибут `AyuHistoryMessageAttribute`), `AyuGramRetainedMessages`
(копии вложений в отдельной папке), `AyuGramDeletedChats` (какие чаты отслеживаются).
`ayuGramIsRetainable` решает, что попадает в хранилище: сейчас — всё, кроме action-сообщений,
включая секретные чаты и таймерный контент; у сохранённой копии срезаются
`Autoremove`/`Autoclear`, чтобы она не истекла повторно.

### Экспорт

`Swiftgram/SGSettingsUI/Sources/AyuGramChatExport.swift`: формат WhatsApp (`_chat.txt` + медиа в
zip). Секретные чаты выгружаются из локального стора (`ayuGramLocalChatMessages`), protected-контент
включён, лимитов нет. Импорт истории сознательно отсутствует: он позволяет подделать входящие.

### UI

`AyuGramSettingsScreen`, `AyuGramHistoryController` (+ `AyuGramHistoryCardItem`,
`AyuGramHistoryHeroItem`), `AyuGramDeletedChatsController`, `AyuGramDeletedChatViewer`,
`AyuPinnedCountSliderItem`, `AyuGramAppBadge`, `AyuGramGhostButton`, `AyuGramClientBadges`.

Правило вёрстки: узлы `ListViewItemNode` раскладываются в одном проходе
`layoutHistory(_:params:)`, без `asyncLayout` и без промежуточных состояний. Если строка стала
сложной — делите на методы (`layoutHeader`, `layoutBody`, `layoutMedia`), а не на подклассы.

### Настройки

`Swiftgram/SGSimpleSettings/Sources/AyuGramSettings.swift` — хранилище, `AyuGramSettingsScreen` —
экран. **Каждая настройка обязана реально работать**: `get { true } set {}` запрещён, это
проверяется грепом. Секреты — только Keychain.

## 6. Как добавить фичу

1. Новый модуль `Swiftgram/Ayu<Имя>` или файл в существующем `Ayu*`-модуле.
2. Публичный API — функции с префиксом `ayuGram*`, чтобы хук в апстриме был одной строкой.
3. Хук в апстриме: одна-две строки, всегда с проверкой настройки.
4. Тумблер в `AyuGramSettings` + строка в `AyuGramSettingsScreen` + ключи в `SGStrings` для
   всех локалей.
5. Проверка в `ci/ayugram_*_checks.py`, если фича критична (ghost, история, экспорт).
6. Запись в `AYUGRAM-REWRITE.md`: что было, что стало, чем проверено.

## 7. Что ломается и как чинить

| Симптом | Причина | Лечение |
|---|---|---|
| `cannot convert value of type 'Int32' to expected argument type 'ItemCacheCollectionId'` | константа коллекции кэша объявлена не тем типом | `ItemCacheCollectionId` (= Int64) |
| `AssertionError: HistorySaveMedia` | новый ключ настроек не в allowlist проверки | добавить ключ в `NEW_KEYS` |
| `assert after.count('flushDeferredReads |> then(') == 2` | переформатировали вызов | вернуть точную форму строки или поправить проверку |
| `xcodebuild -version` mismatch | Xcode на образе ≠ `versions.json` | взять образ с нужным Xcode или ослабить проверку |
| джоба умирает по диску | кэши Xcode/симуляторов/Android | шаг очистки перед сборкой |
| логи джобы `BlobNotFound` | джоба ещё не завершилась | это нормально, ждать |
| предупреждения компилятора валят раннер | вывод в мегабайтах | фильтровать: ошибки + прогресс раз в 60 с |

## 8. Сеть: что и куда

Разрешено и остаётся:

| Хост | Зачем |
|---|---|
| `*.telegram.org`, `t.me` | сам Telegram |
| `api.swiftgram.app`, `my.swiftgram.app` | бэкенд Swiftgram (сохранён по указанию заказчика) |
| `raw.githubusercontent.com` | настройки Swiftgram (`SGGHSettings`) и локали (`SGStrings`) |
| `translate.googleapis.com` | перевод сообщений (Swiftgram) |

Удалено навсегда: push-релей `*.workers.dev`, `update.json` + установка IPA из манифеста,
Bark и прочие push-сервисы, remote `banned`/`blocked`, keep-alive с тихим WAV, импорт чата.

**Важно про `SGGHSettings`:** это скачиваемый JSON, который может менять поведение приложения —
то есть тот самый remote config, который запрещён в §0 исходного задания. Он остаётся только
потому, что бэкенд Swiftgram велено сохранить целиком. Если нужно вернуться к строгому режиму —
удалить `SGGHSettings` и вызовы `fetchSGGHSettings`, это одна зависимость.

## 9. Приёмка IPA

1. zip цел, ровно один `Payload/*.app/Info.plist`;
2. `CFBundleSupportedPlatforms` содержит `iPhoneOS`;
3. исполняемый файл непустой, `CFBundleIdentifier` совпадает, `CFBundleDisplayName = AyuGram`;
4. `embedded.mobileprovision` отсутствует;
5. SHA256 посчитан и записан в `build-manifest.json`;
6. скан **всех** Mach-O (не только главного бинаря: код лежит в
   `TelegramCoreFramework`, `TelegramUIFramework`, `PostboxFramework`; главный бинарь ~136 КБ)
   → список хостов должен совпасть с §8.

## 10. Стиль кода

- без `!` и без `try!` в новом коде;
- опциональные биндинги — с явным `= self.x`, если файл компилируется под старый Swift;
- никаких заглушек в настройках, никаких «временных» `return true`;
- комментарий объясняет **почему**, а не что;
- имена: `ayuGram<Что>` для публичного API, `ayu<что>` для приватного.

## 11. Журнал решений

| Решение | Причина |
|---|---|
| фичи — в отдельных модулях `Ayu*` | апстрим обновляем без конфликтов |
| скриншоты в secret chats не уведомляются | требование заказчика |
| история хранит секретные чаты и таймерный контент | требование заказчика |
| экспорт без лимитов, включая protected | требование заказчика |
| импорта истории нет | позволяет подделать входящие сообщения |
| `api_id` — официальная пара Telegram-iOS | своя пара выдаётся только на my.telegram.org |
