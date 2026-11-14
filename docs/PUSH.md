# Push-уведомления через свой сервер и Bark

Платный Apple Developer **не нужен**: APNs-доставку делает приложение Bark, у которого свой
сертификат из App Store. Наш сервер только расшифровывает пуш от Telegram и пересылает текст в
Bark.

```
Telegram ──web push, RFC 8291──► твой сервер ──► api.day.app ──► Bark ──► баннер
                                      ▲
              приложение: POST /register (id, приватный ключ, auth, ключ Bark)
```

Почему так, а не APNs: Telegram не может слать пуши форку (нет сертификата на наш bundle id),
но умеет Web Push (token type 10) на любой HTTPS-эндпоинт. Клиент регистрирует у Telegram наш
адрес `/push/<id>`, а сервер расшифровывает тело и зовёт Bark.

---

## Шаг 1. Bark на телефоне

1. Установить Bark из App Store (id `1403753865`), открыть, разрешить уведомления.
2. На главном экране Bark скопировать **ключ устройства** — строка вида `aBcD1234efGh...`
   (или из ссылки `https://api.day.app/<ключ>/...`).
3. Проверить, что пуши вообще доходят: в Bark есть кнопка тестового уведомления.

Ключ — это единственный секрет, который нужен серверу.

## Шаг 2. Сервер

Требуется: домен, валидный TLS-сертификат (Telegram принимает только https), Node 18+.

```bash
# на сервере
mkdir -p /opt/ayugram-push && cd /opt/ayugram-push
# скопировать сюда push-server/server.js
node --version            # должно быть >= 18
BARK_KEY=<ключ из Bark> PORT=8080 node server.js
```

Проверка: `curl http://127.0.0.1:8080/health` → `{"ok":true,"subscriptions":0,"barkKey":true}`.

### TLS

Проще всего Caddy — сам получит сертификат:

```bash
caddy reverse-proxy --from push.example.com --to 127.0.0.1:8080
```

Проверка снаружи: `curl https://push.example.com/health`.

### Автозапуск (systemd)

```ini
# /etc/systemd/system/ayugram-push.service
[Unit]
Description=AyuGram push relay
After=network.target

[Service]
WorkingDirectory=/opt/ayugram-push
Environment=BARK_KEY=<ключ из Bark>
Environment=PORT=8080
ExecStart=/usr/bin/node /opt/ayugram-push/server.js
Restart=always
RestartSec=5

[Install]
WantedBy=multi-user.target
```

```bash
systemctl enable --now ayugram-push
journalctl -u ayugram-push -f      # смотреть логи
```

Ключ Bark можно не задавать в окружении, а присылать с устройства — тогда один сервер
обслуживает несколько телефонов (см. `/register`).

## Шаг 3. Приложение

Адрес релея запечён в сборку (`AyuGramPushConfig.compiledBaseURL`), ключ Bark вводится на
устройстве: **Настройки AyuGram → «Уведомления» → «Push через Bark»** → адрес и ключ → OK.
Адрес можно не заполнять, если он совпадает с запечённым; ключ можно не заполнять, если он
задан в окружении сервера (`BARK_KEY`).

Ключ хранится в Keychain (`ayuGramSetBarkKey` / `ayuGramBarkKey`), адрес — в UserDefaults,
и он перекрывает запечённый. Пересборка после смены адреса не нужна.
Entitlement `aps-environment` **не нужен** — APNs тут не используется.

### Текущее развёртывание

| Параметр | Значение |
|---|---|
| Релей | `https://push.czechcloud.info` |
| TLS | домен + Caddy (контейнер `searxng-caddy`, второй виртуальный хост) |
| upstream | `reverse_proxy 172.18.0.1:8080` → systemd `ayugram-push` |
| порт | слушает `172.18.0.1:8080`, наружу закрыт (ufw + привязка к docker-интерфейсу) |
| ключ Bark | задан в `/etc/ayugram-push.env`, права 600, владелец `ayupush` |
| сервис | `systemctl status ayugram-push`, `journalctl -u ayugram-push -f` |

Особенности этого хоста, которые надо помнить при переустановке:
- `server.js` — ES-модуль, рядом обязателен `package.json` с `{"type":"module"}`, иначе
  `node --check` и запуск падают на `import`;
- `HOST=172.18.0.1`, а не `127.0.0.1`: из контейнера Caddy loopback — это сам контейнер;
- нужен разрешающий ufw-маршрут из docker-сети:
  `ufw allow from 172.18.0.0/16 to 172.18.0.1 port 8080 proto tcp`;
- после правки `Caddyfile` контейнер держит старый inode: `docker compose up -d --force-recreate caddy`.

## Шаг 4. Проверка end-to-end

1. `curl https://push.example.com/health` → `subscriptions: 0`.
2. Запустить приложение, залогиниться. В логах сервера: `registered <id> (1 total)`.
3. Закрыть приложение, написать себе сообщение с другого аккаунта.
4. В логах: `push <id>: <имя> — <текст>`, следом ничего (успех) или `bark 4xx: ...`.
5. На телефоне — баннер от Bark; тап открывает чат в AyuGram (`tg://openmessage?...`),
   если Telegram прислал `chat_id` и `msg_id`.

## Что видно и кому

| Кто | Что видит |
|---|---|
| Telegram | адрес эндпоинта и зашифрованное тело |
| твой сервер | текст уведомления в открытом виде |
| Bark (`api.day.app`) | текст уведомления |
| Apple | факт доставки в Bark |

Если текст не должен уходить в Bark — в `readPushPayload` заменить тело на «Новое сообщение»,
оставив только отправителя.

## Что не работает

- **звонки в фоне** — нужен PushKit + CallKit, отдельный entitlement и своя APNs-доставка;
- **бейдж на иконке AyuGram** — бейдж ставит Bark на свою иконку;
- **ответ из уведомления** — текст уходит в Bark, а не в наше расширение;
- пока приложение открыто, баннеры не нужны: сообщения приходят по сокету.

## Если сервер лёг

Уведомлений не будет, но переписка не потеряется: сообщения догрузятся при следующем открытии
приложения. Telegram повторяет доставку web push ограниченное время, поэтому сервер стоит держать
на `Restart=always`.

## Ограничение механизма

Web push для сторонних клиентов — неофициальный путь (им пользуется веб-клиент Telegram).
Если Telegram его прикроет, останется только свой APNs-ключ с платным аккаунтом Apple —
см. историю в `AYUGRAM-REWRITE.md`.
