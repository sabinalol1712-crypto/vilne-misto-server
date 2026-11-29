#!/usr/bin/env bash
# Установка и обновление сервера «Вільне Місто» на VPS Hetzner (Ubuntu/Debian).
# В консоли сервера:
#   curl -fsSL https://raw.githubusercontent.com/sabinalol1712-crypto/vilne-misto-server/main/install-hetzner.sh | sudo bash
# Обновление игры: загрузи новый VilneMisto-server.zip в репозиторий и выполни ту же команду.
# Промокоды, пароль админа и порт сохраняются. Если порт 8080 занят другой программой
# (например, сервером другой игры), скрипт сам возьмёт свободный: 8081, 8082 …
set -euo pipefail

fail() { echo; echo "ОШИБКА: $*"; exit 1; }

# node годится, если запускается от пользователя vilne и версия >= 18
node_ok() {
  [ -n "${1:-}" ] && [ -x "$1" ] || return 1
  runuser -u vilne -- "$1" -e 'process.exit(+process.versions.node.split(".")[0] >= 18 ? 0 : 1)' >/dev/null 2>&1
}

# свободен ли порт: пробуем занять его так же, как это делает сервер игры
port_free() {
  "$NODE_BIN" -e 'const s=require("net").createServer();s.once("error",()=>process.exit(1));s.listen(+process.argv[1],"0.0.0.0",()=>s.close(()=>process.exit(0)))' "$1" >/dev/null 2>&1
}

# кто держит порт: " (node, pid 123, папка /root/x)"
who_port() {
  command -v ss >/dev/null 2>&1 || return 0
  local l pid name cwd
  l=$(ss -ltnp "sport = :$1" 2>/dev/null | sed -n 2p) || true
  pid=$(printf '%s' "$l" | sed -n 's/.*pid=\([0-9]*\).*/\1/p') || true
  name=$(printf '%s' "$l" | sed -n 's/.*users:(("\([^"]*\)".*/\1/p') || true
  [ -n "$pid" ] || return 0
  cwd=$(readlink "/proc/$pid/cwd" 2>/dev/null) || true
  printf ' (%s, pid %s%s)' "${name:-?}" "$pid" "${cwd:+, папка $cwd}"
}

main() {
RAW="${RAW:-https://raw.githubusercontent.com/sabinalol1712-crypto/vilne-misto-server/main}"
ZIP_NAME="${ZIP_NAME:-VilneMisto-server.zip}"
DIR="${DIR:-/opt/vilne-misto}"
SVC=vilne-misto
UNIT="${UNIT:-/etc/systemd/system/$SVC.service}"
[ "$(id -u)" -eq 0 ] || { echo "Запусти от root: добавь sudo перед bash"; exit 1; }
cd /

echo "== Пакеты"
export DEBIAN_FRONTEND=noninteractive NEEDRESTART_SUSPEND=1
apt-get update -y >/dev/null 2>&1 || true
apt-get install -y curl unzip ca-certificates >/dev/null || fail "не удалось установить пакеты (apt-get)"
id -u vilne >/dev/null 2>&1 || useradd --system --home-dir "$DIR" --shell /usr/sbin/nologin vilne

NODE_BIN=$(command -v node || true)
if ! node_ok "$NODE_BIN"; then
  echo "== Node.js 20"
  curl -fsSL https://deb.nodesource.com/setup_20.x | bash - >/dev/null 2>&1 || fail "не удалось подключить репозиторий Node.js"
  apt-get install -y nodejs >/dev/null || fail "не удалось установить Node.js"
  NODE_BIN=/usr/bin/node
  node_ok "$NODE_BIN" || fail "Node.js не запускается: $NODE_BIN"
fi
echo "   Node.js $("$NODE_BIN" -v): $NODE_BIN"

echo "== Игра из GitHub ($ZIP_NAME)"
TMP=$(mktemp -d); trap 'rm -rf "$TMP"' EXIT
curl -fsSL "$RAW/$ZIP_NAME?nocache=$(date +%s)" -o "$TMP/game.zip" || fail "не нашёл $ZIP_NAME в репозитории — загрузи его на GitHub"
unzip -q "$TMP/game.zip" -d "$TMP/x" || fail "архив $ZIP_NAME повреждён"
F=$(find "$TMP/x" -name server.js -type f -print -quit)
[ -n "$F" ] || fail "в архиве нет server.js"
SRC=$(dirname "$F")
[ -f "$SRC/public/index.html" ] || fail "в архиве нет public/index.html"
systemctl stop "$SVC" >/dev/null 2>&1 || true
mkdir -p "$DIR/public" "$DIR/data"
cp -f "$SRC"/*.js "$DIR/"
cp -f "$SRC"/package.json "$SRC"/README.txt "$DIR/" 2>/dev/null || true
cp -rf "$SRC/public/." "$DIR/public/"
chmod 755 "$DIR"; chmod -R a+rX "$DIR/public" "$DIR"/*.js
chown -R vilne:vilne "$DIR/data"; chmod 700 "$DIR/data"

echo "== Порт"
OLD=$(sed -n 's/^Environment=PORT=\([0-9][0-9]*\).*/\1/p' "$UNIT" 2>/dev/null | head -n 1) || true
WANT="${PORT:-${OLD:-8080}}"
PORT=""
for p in "$WANT" $(seq 8080 8099); do
  if port_free "$p"; then PORT="$p"; break; fi
done
[ -n "$PORT" ] || fail "порты 8080–8099 заняты другими программами"
if [ "$PORT" = "$WANT" ]; then echo "   $PORT"
else echo "   $WANT занят другой программой$(who_port "$WANT") → беру свободный $PORT"; fi

echo "== Служба (автозапуск и перезапуск при сбое)"
cat > "$UNIT" <<UNIT_EOF
[Unit]
Description=Vilne Misto game server
After=network-online.target
Wants=network-online.target
StartLimitIntervalSec=0

[Service]
WorkingDirectory=$DIR
ExecStart=$NODE_BIN server.js
Environment=PORT=$PORT
User=vilne
Restart=always
RestartSec=3
NoNewPrivileges=true

[Install]
WantedBy=multi-user.target
UNIT_EOF
systemctl daemon-reload
systemctl enable "$SVC" >/dev/null 2>&1 || true
systemctl restart "$SVC"
UFW=$(ufw status 2>/dev/null) || true
case "$UFW" in *"Status: active"*) ufw allow "$PORT"/tcp >/dev/null 2>&1 || true ;; esac

OK=0
for _ in $(seq 1 20); do
  if curl -fs -o /dev/null --max-time 2 "http://127.0.0.1:$PORT/" 2>/dev/null; then OK=1; break; fi
  sleep 1
done
if [ "$OK" != 1 ]; then
  echo
  echo "Сервер не запустился. Причина (последние строки журнала):"
  journalctl -u "$SVC" -n 15 --no-pager -o cat 2>/dev/null || true
  exit 1
fi

IP=$(curl -fsS --max-time 5 https://api.ipify.org 2>/dev/null) || IP=$(hostname -I | awk '{print $1}')
PASS=$(sed -n 's/.*"password": *"\([^"]*\)".*/\1/p' "$DIR/data/admin.json" 2>/dev/null) || true
echo
echo "Готово! Сервер «Вільне Місто» работает."
echo "  Адрес для APK:      $IP:$PORT"
echo "  Игра в браузере:    http://$IP:$PORT"
echo "  Админка промокодов: http://$IP:$PORT/admin"
if [ -n "$PASS" ]; then echo "  Пароль админа:      $PASS"; fi
echo "  Статус:             systemctl status $SVC"
echo "  Если в Hetzner Cloud включён Firewall — открой там порт $PORT (TCP)."
}

# весь скрипт читается целиком до запуска — безопасно для «curl … | sudo bash»
main "$@" </dev/null
