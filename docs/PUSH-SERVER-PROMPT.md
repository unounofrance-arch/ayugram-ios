# Промт для агента на сервере

Скопировать целиком, заполнить три переменные в начале и отдать агенту на сервере (Linux, root/sudo).

---

```
Ты — инженер, который поднимает push-релей для iOS-клиента AyuGram на этом сервере.
Работай автономно, ничего не спрашивай, в конце отчитайся по форме из последнего раздела.

ПЕРЕМЕННЫЕ — заполни перед запуском:
  DOMAIN=<твой домен, например push.example.com; если домена нет — оставь пустым>
  BARK_KEY=<ключ устройства из приложения Bark, например aBcD1234efGh>
  PORT=8080

ЧТО ДОЛЖНО ПОЛУЧИТЬСЯ
Telegram умеет доставлять уведомления на произвольный HTTPS-эндпоинт (Web Push, RFC 8291).
Сервис принимает это зашифрованное тело, расшифровывает его и пересылает текст в Bark —
приложение в App Store, у которого свой APNs-сертификат. Платный Apple Developer не нужен.

ШАГ 1. Проверить окружение
  node --version            # нужен >= 18; если нет — поставить (apt install -y nodejs npm,
                            # либо curl -fsSL https://deb.nodesource.com/setup_20.x | bash -)
  systemctl --version       # systemd должен быть
  ss -ltnp | grep -E ':(80|443|8080)\b' || true

ШАГ 2. Развернуть сервис
  mkdir -p /opt/ayugram-push && cd /opt/ayugram-push
  curl -fsSL -o server.js \
    https://raw.githubusercontent.com/unoczechone-code/AyuGram-iOS/rewrite/push-server/server.js
  # проверить целостность — sha256 должен совпасть:
  echo "375c545d21118cfb813d433e75a2794892026df15110e0769d81fd263054d808  server.js" | sha256sum -c -
  node --check server.js
  useradd --system --no-create-home --shell /usr/sbin/nologin ayupush || true
  chown -R ayupush:ayupush /opt/ayugram-push

  # ключ Bark — в файл с правами 600, не в командную строку
  install -m 600 -o ayupush -g ayupush /dev/null /etc/ayugram-push.env
  printf 'BARK_KEY=%s\nPORT=%s\n' 'BARK_KEY_ЗНАЧЕНИЕ' '8080' > /etc/ayugram-push.env

ШАГ 3. systemd
  cat > /etc/systemd/system/ayugram-push.service <<'EOF'
[Unit]
Description=AyuGram push relay (Bark)
After=network.target

[Service]
User=ayupush
Group=ayupush
WorkingDirectory=/opt/ayugram-push
EnvironmentFile=/etc/ayugram-push.env
ExecStart=/usr/bin/node /opt/ayugram-push/server.js
Restart=always
RestartSec=5
NoNewPrivileges=true
PrivateTmp=true
ProtectSystem=strict
ProtectHome=true

[Install]
WantedBy=multi-user.target
EOF
  systemctl daemon-reload
  systemctl enable --now ayugram-push
  sleep 2
  systemctl is-active ayugram-push
  journalctl -u ayugram-push -n 20 --no-pager

ШАГ 4. HTTPS

  Вариант A — есть домен, порты 80/443 доступны:
    apt install -y debian-keyring debian-archive-keyring apt-transport-https curl
    curl -1sLf https://dl.cloudsmith.io/public/caddy/stable/gpg.key | gpg --dearmor -o /usr/share/keyrings/caddy-stable-archive-keyring.gpg
    curl -1sLf https://dl.cloudsmith.io/public/caddy/stable/debian.deb.txt | tee /etc/apt/sources.list.d/caddy-stable.list
    apt update && apt install -y caddy
    cat > /etc/caddy/Caddyfile <<EOF
DOMAIN_ЗНАЧЕНИЕ {
    reverse_proxy 127.0.0.1:8080
}
EOF
    systemctl reload caddy
    # DNS-запись A/AAAA на этот сервер должна уже указывать

  Вариант B — домена нет или сервер за NAT: Cloudflare Tunnel, публичный https без открытых портов
    curl -L -o /usr/local/bin/cloudflared https://github.com/cloudflare/cloudflared/releases/latest/download/cloudflared-linux-amd64
    chmod +x /usr/local/bin/cloudflared
    cloudflared tunnel --url http://127.0.0.1:8080 --no-autoupdate > /var/log/cloudflared.log 2>&1 &
    sleep 10
    grep -oE 'https://[a-z0-9-]+\.trycloudflare\.com' /var/log/cloudflared.log | head -1
    # этот адрес и есть базовый URL; он живёт, пока живёт процесс — для постоянного
    # использования нужен именованный туннель с токеном

ШАГ 5. Проверки (обязательно выполнить и приложить вывод)
  BASE=<итоговый https-адрес без слэша на конце>
  curl -fsS "$BASE/health"
  # ожидается: {"ok":true,"subscriptions":0,"barkKey":true}

  # проверка регистрации подписки (ключи фиктивные, только проверка контракта):
  curl -fsS -X POST "$BASE/register" -H 'content-type: application/json' \
    -d '{"id":"smoketest","privateKey":"AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA","auth":"AAAAAAAAAAAAAAAAAAAAAA"}'
  # ожидается: {"ok":true}

  # проверка, что эндпоинт push отвечает и не падает на мусоре:
  curl -fsS -X POST "$BASE/push/smoketest" --data-binary 'garbage'
  # ожидается: {"ok":true,"skipped":"decrypt"} и строка 'decrypt failed' в журнале

  # проверка Bark напрямую (должен прийти баннер на телефон):
  curl -fsS -X POST "https://api.day.app/BARK_KEY_ЗНАЧЕНИЕ" \
    -H 'content-type: application/json' \
    -d '{"title":"AyuGram","body":"Проверка релея"}'

  # убрать тестовую подписку
  systemctl restart ayugram-push

ШАГ 6. Безопасность
  - не печатать BARK_KEY в чат, логи и историю команд;
  - наружу открыт только 443 (или туннель); 8080 привязан к 127.0.0.1 —
    добавь в unit строку Environment=HOST=127.0.0.1 и закрой порт файрволом (ufw deny 8080);
  - ufw allow 80,443/tcp; ufw deny 8080;
  - ничего кроме этого сервиса не устанавливать.

ЧТО ВЕРНУТЬ В ОТЧЁТЕ
  1. BASE URL (полный https-адрес);
  2. вывод curl "$BASE/health";
  3. systemctl is-active ayugram-push и последние 20 строк journalctl;
  4. какой вариант TLS использован (A: домен+Caddy, B: туннель) и что именно проксирует;
  5. подтверждение, что sha256 server.js совпал;
  6. пришёл ли тестовый баннер Bark (да/нет);
  7. всё, что пришлось менять в шагах и почему.
```
