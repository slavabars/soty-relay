#!/bin/sh
# Install the Soty LAN relay (dtm_relay) on a generic Linux system.
#
#   sudo ./install-linux.sh
#   sudo ./install-linux.sh --announce wss://relay.example.com/soty-ws
#   sudo ./install-linux.sh --port 3200 --max-connections 256
#   sudo ./install-linux.sh --uninstall [--purge]
#
# The script ships inside dtm_relay_linux.tar.gz next to bin/ and
# SHA256SUMS, so it never downloads anything. It verifies the checksum,
# picks the binary for this machine, creates the dtm-relay user, writes
# /etc/default/dtm-relay and the systemd unit, then enables the service.
#
# --root DIR stages the whole install under DIR for tests: no user is
# created, systemd is not touched and no path outside DIR is written.
set -eu

SERVICE="dtm_relay"
PORT=3100
LISTEN="0.0.0.0"
ANNOUNCE=""
IDENTITY=""
RETENTION_DAYS=30
MAX_CONNECTIONS=128
STORAGE="memory"
PATH_DIR="/tmp/dtm-relay"
FEDERATION=0
SEEDS=""
ROOT=""
PLATFORM=""
VERIFY=1
DRY_RUN=0
UNINSTALL=0
PURGE=0
FORCE_CONFIG=0

DIR="$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)"

die() { echo "error: $*" >&2; exit 1; }
log() { echo "==> $*"; }
run() {
	if [ "$DRY_RUN" -eq 1 ]; then
		echo "    would: $*"
	else
		"$@"
	fi
}

usage() {
	cat <<'EOF'
Soty LAN relay installer (dtm_relay) for generic Linux.

  sudo ./install-linux.sh
  sudo ./install-linux.sh --announce wss://relay.example.com/soty-ws
  sudo ./install-linux.sh --uninstall [--purge]

Флаги:
  --port N               порт WebSocket (default: 3100)
  --listen ADDR          адрес bind (default: 0.0.0.0)
  --announce URL         публичный ws://… или wss://… для приглашения
                         (default: ws://<LAN-адрес>:<port>/ws)
  --identity PATH        путь к ключу Ed25519 (default: /var/lib/dtm-relay/identity)
  --retention-days N     срок хранения (default: 30)
  --max-connections N    потолок сокетов (default: 128, максимум 512)
  --storage memory|disk  очередь в RAM или журнал на диске (default: memory)
  --path DIR             каталог журнала для --storage disk
  --federation           включить федерацию (нужен --seed)
  --seed URL[|pk]        seed федерации, можно повторять
  --platform NAME        не определять архитектуру (amd64, arm64, armv6, riscv64)
  --force-config         перезаписать /etc/default/dtm-relay
  --no-verify            не сверять SHA-256
  --root DIR             staging-установка под DIR (для тестов)
  --dry-run              только показать, что будет сделано
  --uninstall            остановить и удалить службу и бинарь
  --purge                вместе с --uninstall удалить ключ и настройки
  -h, --help             эта справка
EOF
}

while [ $# -gt 0 ]; do
	case "$1" in
		--port) PORT="$2"; shift 2 ;;
		--listen) LISTEN="$2"; shift 2 ;;
		--announce) ANNOUNCE="$2"; shift 2 ;;
		--identity) IDENTITY="$2"; shift 2 ;;
		--retention-days) RETENTION_DAYS="$2"; shift 2 ;;
		--max-connections) MAX_CONNECTIONS="$2"; shift 2 ;;
		--storage) STORAGE="$2"; shift 2 ;;
		--path) PATH_DIR="$2"; shift 2 ;;
		--federation) FEDERATION=1; shift ;;
		--seed) SEEDS="$SEEDS $2"; shift 2 ;;
		--platform) PLATFORM="$2"; shift 2 ;;
		--force-config) FORCE_CONFIG=1; shift ;;
		--no-verify) VERIFY=0; shift ;;
		--root) ROOT="$2"; shift 2 ;;
		--dry-run) DRY_RUN=1; shift ;;
		--uninstall) UNINSTALL=1; shift ;;
		--purge) PURGE=1; shift ;;
		-h|--help) usage; exit 0 ;;
		*) die "неизвестный флаг: $1 (--help)" ;;
	esac
done

[ "$(uname -s)" = "Linux" ] || die "этот установщик только для Linux"

# Every usage error must be caught before anything is written to disk, so a
# typo cannot leave a half-installed relay behind.
case "$PORT" in
	''|*[!0-9]*) die "порт должен быть числом: $PORT" ;;
esac
[ "$PORT" -ge 1 ] && [ "$PORT" -le 65535 ] || die "порт вне диапазона: $PORT"
case "$MAX_CONNECTIONS" in
	''|*[!0-9]*) die "max-connections должен быть числом: $MAX_CONNECTIONS" ;;
esac
[ "$MAX_CONNECTIONS" -ge 1 ] && [ "$MAX_CONNECTIONS" -le 512 ] ||
	die "max-connections вне диапазона 1..512: $MAX_CONNECTIONS"
case "$RETENTION_DAYS" in
	''|*[!0-9]*) die "retention-days должен быть числом: $RETENTION_DAYS" ;;
esac
[ "$RETENTION_DAYS" -ge 1 ] || die "retention-days должен быть больше нуля"
case "$STORAGE" in
	memory|disk) ;;
	*) die "storage: memory или disk, не '$STORAGE'" ;;
esac
if [ "$FEDERATION" -eq 1 ] && [ -z "$SEEDS" ]; then
	die "--federation без --seed бесполезен: укажи seed URL"
fi

# --- platform ----------------------------------------------------------------
detect_platform() {
	case "$(uname -m)" in
		x86_64|amd64) echo amd64 ;;
		aarch64|arm64) echo arm64 ;;
		armv6l|armv7l|armv8l|arm) echo armv6 ;;
		riscv64) echo riscv64 ;;
		*) echo "" ;;
	esac
}

if [ -z "$PLATFORM" ]; then
	PLATFORM="$(detect_platform)"
fi
[ -n "$PLATFORM" ] || die "нет готового бинарника для $(uname -m): собери из исходников (host/relay-owrt)"
case "$PLATFORM" in
	amd64|arm64|armv6|riscv64) ;;
	*) die "неизвестная платформа '$PLATFORM' (amd64, arm64, armv6, riscv64)" ;;
esac
[ -f "$DIR/bin/dtm_relay-$PLATFORM" ] ||
	die "в архиве нет bin/dtm_relay-$PLATFORM; распакуй dtm_relay_linux.tar.gz целиком"

# --- paths -------------------------------------------------------------------
if [ -n "$ROOT" ]; then
	ROOT="${ROOT%/}"
	BIN="$ROOT/usr/local/bin/dtm_relay"
	UNIT="/etc/systemd/system/$SERVICE.service"
	UNIT_FILE="$ROOT$UNIT"
	CONF_FILE="$ROOT/etc/default/$SERVICE"
	STATE="$ROOT/var/lib/dtm-relay"
else
	BIN="/usr/local/bin/dtm_relay"
	UNIT_FILE="/etc/systemd/system/$SERVICE.service"
	CONF_FILE="/etc/default/$SERVICE"
	STATE="/var/lib/dtm-relay"
fi
[ -n "$IDENTITY" ] || IDENTITY="$STATE/identity"

if [ "$UNINSTALL" -eq 1 ]; then
	[ -n "$ROOT" ] || [ "$(id -u)" -eq 0 ] || die "--uninstall требует root"
	log "останавливаю $SERVICE"
	if [ -z "$ROOT" ] && command -v systemctl >/dev/null 2>&1; then
		run systemctl disable --now "$SERVICE" 2>/dev/null || true
	fi
	run rm -f "$UNIT_FILE" "$BIN"
	if [ -z "$ROOT" ] && command -v systemctl >/dev/null 2>&1; then
		run systemctl daemon-reload 2>/dev/null || true
	fi
	if [ "$PURGE" -eq 1 ]; then
		log "удаляю ключ и настройки (--purge)"
		run rm -f "$CONF_FILE"
		run rm -rf "$STATE"
		[ -z "$ROOT" ] || run rmdir "$ROOT/var/lib" 2>/dev/null || true
	else
		log "ключ сохранён: $IDENTITY (удалить: --purge)"
	fi
	log "готово"
	exit 0
fi

[ -n "$ROOT" ] || [ "$(id -u)" -eq 0 ] || die "установка требует root: sudo $0 ... (или --root DIR для теста)"

# --- checksum ----------------------------------------------------------------
if [ "$VERIFY" -eq 1 ]; then
	command -v sha256sum >/dev/null 2>&1 || die "нужен sha256sum (--no-verify, чтобы пропустить)"
	[ -f "$DIR/SHA256SUMS" ] || die "нет SHA256SUMS рядом со скриптом"
	log "проверяю SHA-256"
	( cd "$DIR" && sha256sum -c SHA256SUMS >/dev/null ) ||
		die "SHA-256 не совпал: архив повреждён или подменён"
fi

# --- install -----------------------------------------------------------------
log "платформа $PLATFORM, бинарь $BIN"
run mkdir -p "$(dirname "$BIN")"
if [ "$DRY_RUN" -eq 0 ]; then
	cp "$DIR/bin/dtm_relay-$PLATFORM" "$BIN"
	chmod 0755 "$BIN"
fi

if [ -z "$ROOT" ]; then
	if ! id -u dtm-relay >/dev/null 2>&1; then
		log "создаю системного пользователя dtm-relay"
		run useradd --system --no-create-home --home-dir "$STATE" \
			--shell /usr/sbin/nologin dtm-relay
	fi
	run mkdir -p "$STATE"
	run chown dtm-relay:dtm-relay "$STATE"
	run chmod 0700 "$STATE"
fi

if [ -z "$ANNOUNCE" ]; then
	lan_ip="$(ip -4 route get 192.0.2.1 2>/dev/null |
		awk '{ for (i = 1; i <= NF; i++) if ($i == "src") { print $(i + 1); exit } }')"
	[ -n "$lan_ip" ] || lan_ip="$(hostname -I 2>/dev/null | awk '{ print $1 }')"
	[ -n "$lan_ip" ] || lan_ip="127.0.0.1"
	ANNOUNCE="ws://$lan_ip:$PORT/ws"
fi

if [ "$FEDERATION" -eq 1 ]; then
	EXTRA_ARGS="--federation"
	for seed in $SEEDS; do
		EXTRA_ARGS="$EXTRA_ARGS --seed $seed"
	done
else
	EXTRA_ARGS=""
fi

if [ -f "$CONF_FILE" ] && [ "$FORCE_CONFIG" -eq 0 ]; then
	log "конфиг уже есть, не трогаю: $CONF_FILE (--force-config, чтобы перезаписать)"
else
	log "пишу $CONF_FILE"
	if [ "$DRY_RUN" -eq 0 ]; then
		mkdir -p "$(dirname "$CONF_FILE")"
		cat > "$CONF_FILE" <<EOF
# Managed by install-linux.sh. Edit, then: systemctl restart $SERVICE
# An empty ANNOUNCE falls back to ws://<listen>:<port>/ws, which is only
# usable on loopback; the installer writes the detected LAN address.
LISTEN=$LISTEN
PORT=$PORT
ANNOUNCE=$ANNOUNCE
IDENTITY=$IDENTITY
RETENTION_DAYS=$RETENTION_DAYS
MAX_CONNECTIONS=$MAX_CONNECTIONS
STORAGE=$STORAGE
PATH_DIR=$PATH_DIR
# Federation is off unless this carries "--federation --seed <url>".
EXTRA_ARGS=$EXTRA_ARGS
EOF
	fi
fi

log "ставлю unit $UNIT_FILE"
if [ "$DRY_RUN" -eq 0 ]; then
	mkdir -p "$(dirname "$UNIT_FILE")"
	cp "$DIR/dtm_relay.service" "$UNIT_FILE"
	chmod 0644 "$UNIT_FILE"
fi

if [ -z "$ROOT" ]; then
	if command -v systemctl >/dev/null 2>&1; then
		run systemctl daemon-reload
		run systemctl enable "$SERVICE"
		run systemctl restart "$SERVICE"
	else
		log "systemctl не найден: запусти вручную: $BIN --port $PORT --announce $ANNOUNCE --identity $IDENTITY"
	fi
else
	log "staging в $ROOT: systemd не трогаю"
fi

log "готово"
cat <<EOF

  бинарь:   $BIN
  конфиг:   $CONF_FILE
  unit:     $UNIT_FILE
  ключ:     $IDENTITY   (НЕ удалять: клиенты пиннят этот ключ)

  статус:   systemctl status $SERVICE
  приглашение:
    journalctl -u $SERVICE -n 50 | grep 'soty://host'
EOF
