#!/usr/bin/env bash
# Установка и обновление сервера «Вільне Місто» на VPS Hetzner (Ubuntu/Debian).
# 1) Загрузи в GitHub-репозиторий vilne-misto-server файлы VilneMisto-server.zip и install-hetzner.sh
# 2) В консоли сервера:  curl -fsSL https://raw.githubusercontent.com/sabinalol1712-crypto/vilne-misto-server/main/install-hetzner.sh | sudo bash
# Обновление игры: загрузи новый ZIP в репозиторий (с тем же именем) и выполни ту же команду. Промокоды и пароль сохраняются.
set -euo pipefail
RAW="${RAW:-https://raw.githubusercontent.com/sabinalol1712-crypto/vilne-misto-server/main}"
ZIP_NAME="${ZIP_NAME:-VilneMisto-server.zip}"
DIR="${DIR:-/opt/vilne-misto}"
PORT="${PORT:-8080}"
[ "$(id -u)" -eq 0 ] || { echo "Запусти от root: добавь sudo перед bash"; exit 1; }
echo "== Пакеты"
export DEBIAN_FRONTEND=noninteractive
apt-get update -y >/dev/null
apt-get install -y curl unzip ca-certificates >/dev/null
NODE_MAJOR=$(command -v node >/dev/null && node -p 'process.versions.node.split(".")[0]' || echo 0)
if [ "$NODE_MAJOR" -lt 18 ]; then
  echo "== Node.js 20"
  curl -fsSL https://deb.nodesource.com/setup_20.x | bash - >/dev/null
  apt-get install -y nodejs >/dev/null
fi
echo "== Игра из GitHub ($ZIP_NAME)"
TMP=$(mktemp -d); trap 'rm -rf "$TMP"' EXIT
curl -fsSL "$RAW/$ZIP_NAME?nocache=$(date +%s)" -o "$TMP/game.zip" || { echo "Не нашёл $ZIP_NAME в репозитории — загрузи его на GitHub"; exit 1; }
unzip -q "$TMP/game.zip" -d "$TMP/x"
SRC=$(dirname "$(find "$TMP/x" -name server.js -type f | head -n 1)")
[ -f "$SRC/server.js" ] || { echo "В архиве нет server.js"; exit 1; }
mkdir -p "$DIR/public" "$DIR/data"
cp -f "$SRC"/*.js "$DIR/" 2>/dev/null || true
cp -f "$SRC"/package.json "$SRC"/README.txt "$DIR/" 2>/dev/null || true
cp -rf "$SRC/public/." "$DIR/public/"
id -u vilne >/dev/null 2>&1 || useradd --system --home-dir "$DIR" --shell /usr/sbin/nologin vilne
chown -R vilne:vilne "$DIR/data"
echo "== Служба (автозапуск и перезапуск при сбое)"
cat > /etc/systemd/system/vilne-misto.service <<UNIT
[Unit]
Description=Vilne Misto game server
After=network-online.target
Wants=network-online.target

[Service]
WorkingDirectory=$DIR
ExecStart=$(command -v node) server.js
Environment=PORT=$PORT
User=vilne
Restart=always
RestartSec=3
NoNewPrivileges=true

[Install]
WantedBy=multi-user.target
UNIT
systemctl daemon-reload
systemctl enable vilne-misto >/dev/null 2>&1
systemctl restart vilne-misto
if command -v ufw >/dev/null 2>&1 && ufw status | grep -q "Status: active"; then ufw allow "$PORT"/tcp >/dev/null; fi
sleep 3
systemctl is-active --quiet vilne-misto || { echo "Сервер не запустился, смотри: journalctl -u vilne-misto -n 50"; exit 1; }
IP=$(curl -fsS --max-time 5 https://api.ipify.org 2>/dev/null || hostname -I | awk '{print $1}')
PASS=$(sed -n 's/.*"password": *"\([^"]*\)".*/\1/p' "$DIR/data/admin.json" 2>/dev/null || true)
echo
echo "Готово! Сервер «Вільне Місто» работает."
echo "  Адрес для APK:      $IP:$PORT"
echo "  Игра в браузере:    http://$IP:$PORT"
echo "  Админка промокодов: http://$IP:$PORT/admin"
[ -n "$PASS" ] && echo "  Пароль админа:      $PASS"
echo "  Статус:             systemctl status vilne-misto"
