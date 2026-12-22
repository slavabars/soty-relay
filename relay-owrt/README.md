**Русский** · [English](README.en.md)

# dtm_relay — релей Soty для OpenWrt и обычного Linux

`dtm_relay` — это LAN-релей и трекер Soty для роутера с OpenWrt или обычного Linux (Raspberry Pi, NAS, mini-PC). Он принимает только непрозрачные зашифрованные конверты, хранит их для офлайн-доставки, отдаёт подписчикам и отвечает на запросы трекера. Протокол WebSocket побайтово совместим с `dtm_host`, поэтому приложение подключается к роутеру тем же приглашением `soty://host?...`, что и к интернет-релею.

Роутер нужен, когда интернета нет: устройства в одной локальной сети обмениваются сообщениями через него, не теряя историю при уходе отправителя в офлайн.

## Зачем отдельная реализация на Go

`dart compile exe` собирает бинарь под glibc и не поддерживает musl, а типовой роутер работает на musl/mipsel (MT7621) или musl/aarch64. Поэтому `dtm_host` на роутер не переносится. `dtm_relay` собирается статически (`CGO_ENABLED=0`) и не зависит от разделяемых библиотек роутера.

Для mips/mipsle обязателен `GOMIPS=softfloat`: у большинства таких SoC нет FPU. `openwrt/build-ipk.sh` уже передаёт нужные флаги.

## Сборка

```sh
cd host/relay-owrt
make test          # go test ./...
make               # vet + test + локальный бинарь в dist/
make ipk           # .ipk для mipsel_24kc, mips_24kc, aarch64, armv7, x86_64

# релизный bundle: 5 архитектур relay + 5 LoRa + 2 LuCI + SHA256SUMS + README.txt
VERSION=X.Y.Z+N ./openwrt/build-bundle.sh

# только LuCI-панель
VERSION=X.Y.Z+N ./openwrt/build-luci-ipk.sh

# LoRa-шлюз: USB Meshtastic -> TCP 4403 на LAN
VERSION=X.Y.Z+N ./openwrt/build-lora-gw-ipk.sh aarch64_cortex-a53
VERSION=X.Y.Z+N ./openwrt/verify-lora-gw-ipk.sh   # allowlist, ELF, версия

# Linux-ассет: amd64, arm64, armv6, riscv64 + install-linux.sh + systemd
VERSION=X.Y.Z+N ./linux/build-linux-tar.sh
```

Один пакет: `openwrt/build-ipk.sh mipsel_24kc` → `dist/dtm_relay_<version>-1_<arch>.ipk`. Зависимостей у пакета нет: бинарь статический. Формат `.ipk` — gzip-tar (`debian-binary`, `control.tar.gz`, `data.tar.gz`), как его читает opkg в OpenWrt 24.10+; на более старых релизах используйте buildroot-пакет (там формат собирает сама OpenWrt).

`openwrt/Makefile` — канонический пакет для OpenWrt buildroot (feed). Проверенный на обычном Linux путь — `build-ipk.sh`; buildroot-версия требует SDK и раскладки, где исходники лежат рядом с каталогом `openwrt/`.

## Установка

Сначала сделайте и проверьте бекап. Без скачанной копии бекапа установка на рабочий роутер недопустима.

```sh
sysupgrade -b /tmp/soty-backup.tar.gz
tar -czf /tmp/soty-overlay-backup.tar.gz -C / overlay/upper
scp root@192.168.1.1:/tmp/soty-backup.tar.gz /tmp/soty-overlay-backup.tar.gz .
sha256sum /tmp/soty-backup.tar.gz /tmp/soty-overlay-backup.tar.gz
```

Релизный `dtm_relay-X.Y.Z+N-ipk.tar.gz` содержит пять `.ipk` релея (`aarch64_cortex-a53`, `arm_cortex-a7_neon-vfpv4`, `mips_24kc`, `mipsel_24kc`, `x86_64`), пять `.ipk` шлюза `dtm_lora_gw` для тех же архитектур, две noarch-панели LuCI (`luci-app-dtm-relay`, `luci-app-dtm-lora`), `SHA256SUMS` и `README.txt`. Установите свой пакет под архитектуру роутера:

```sh
tar -xzf dtm_relay-X.Y.Z+N-ipk.tar.gz
sha256sum -c SHA256SUMS
opkg install dtm_relay_X.Y.Z+N-1_aarch64_cortex-a53.ipk
opkg install luci-app-dtm-relay_X.Y.Z+N-1_all.ipk
# при необходимости радио на USB-узле:
opkg install dtm_lora_gw_X.Y.Z+N-1_aarch64_cortex-a53.ipk
opkg install luci-app-dtm-lora_X.Y.Z+N-1_all.ipk
```

Для OpenWrt 25.12 те же пакеты ставятся из apk-feed через `sh install-router.sh` (флаг `--lora` добавляет шлюз и панель) или вручную через `apk add`; версии там в формате `X.Y.Z-rN`.

Базовая настройка UCI и включение службы:

```sh
uci set dtm_relay.relay.enabled='1'
uci set dtm_relay.relay.port='3100'
uci set dtm_relay.relay.identity='/etc/dtm-relay/identity'
uci set dtm_relay.relay.retention_days='30'
uci set dtm_relay.relay.storage='memory'
uci commit dtm_relay
/etc/init.d/dtm_relay enable
/etc/init.d/dtm_relay start
```

Полный список опций — в разделе «Настройки UCI» ниже; менять `identity` без переноса файла нельзя. После установки ключ лежит в `/etc/dtm-relay/identity` (права `0600`, каталог `0700`). Сохраните его зашифрованную копию отдельно от роутера; при переустановке или откате переносите этот же файл обратно, а не создавайте новый. Потеря ключа означает `IDENTITY CHANGED` у всех клиентов, которые уже добавили релей; повреждённый файл — ошибка запуска, а не повод сгенерировать новый ключ.

В логе и на stdout будет приглашение:

```text
soty://host?addr=ws%3A%2F%2F192.168.1.1%3A3100%2Fws&pk=<ed25519>
```

Его можно отправить контакту или открыть на устройстве. Приложение добавляет релей по deep link и подписывается на него. Если `announce` пуст, init-скрипт подставляет адрес `br-lan` (запасной вариант — адрес из UCI); при ручном запуске бинарь по умолчанию даёт `ws://127.0.0.1:<port>/ws`, поэтому для LAN укажите `--announce` явно.

Порт слушается на `0.0.0.0`, но рассчитан на локальную сеть; зона `lan` в OpenWrt по умолчанию принимает входящие, отдельное правило нужно только если вы ужесточили firewall. Не пробрасывайте `ws://` в интернет: публичный релей должен быть за `wss://` (nginx), иначе трафик можно читать и подменять на пути, хотя содержимое конвертов всё равно зашифровано.

## Пакетный feed (repo.soty.su)

Для OpenWrt 24.10 пакеты публикуются как подписанный opkg-feed:

```sh
wget -O /tmp/install-soty.sh https://repo.soty.su/install-router.sh
sh /tmp/install-soty.sh            # dtm_relay + luci-app-dtm-relay
sh /tmp/install-soty.sh --lora     # плюс dtm_lora_gw + luci-app-dtm-lora
```

Или вручную:

```sh
echo 'src/gz soty https://repo.soty.su/opkg/24.10/aarch64_cortex-a53' \
  >> /etc/opkg/customfeeds.conf
opkg update
opkg install dtm_relay luci-app-dtm-relay
```

Индекс подписан `usign`; отпечаток ключа `9efdbe2602b02dc0`, публичный ключ —
`https://repo.soty.su/opkg/soty.pub`. `opkg update` на Routerich проверяет
подпись (`Signature check passed`).

Сборка и публикация feed:

```sh
cd host/relay-owrt
VERSION=X.Y.Z+N ./openwrt/build-feed.py --version X.Y.Z+N \
  --sign-key ../../repo-keys/opkg.key \
  --public-key ../../repo-keys/opkg.pub --usign /path/to/usign
cd ../.. && scripts/deploy-repo-feed.sh
```
`usign` есть в OpenWrt (`/usr/bin/usign`); на Linux-хосте его можно собрать из `github.com/openwrt/usign` и передать путь через `--usign`.


Приватный ключ лежит в `repo-keys/` внутри проекта, исключён из Git и не
публикуется на GitHub; сделайте резервную копию. Деплой идёт на SFTP-only
`repo@soty.su` в `~/web/repo.soty.su/public_html`.

### OpenWrt 25.12 (apk)

Для 25.12 те же пакеты публикуются как apk-feed:

```sh
wget -O /tmp/install-soty.sh https://repo.soty.su/install-router.sh
sh /tmp/install-soty.sh          # установщик сам выбирает apk
sh /tmp/install-soty.sh --lora
```

Вручную:

```sh
echo 'https://repo.soty.su/apk/25.12/aarch64_cortex-a53/packages.adb' \
  >> /etc/apk/repositories.d/customfeeds.list
wget -O /etc/apk/keys/soty-25.12.pem \
  https://repo.soty.su/apk/25.12/soty-25.12.pem
apk update
apk add dtm_relay luci-app-dtm-relay
```

Версия apk-пакетов `X.Y.Z-rN` (`1.7.24-r42` для `1.7.24+42`): apk не
принимает `+` в версии. Индекс `packages.adb` подписан ключом
`soty-25.12.pem`; хеши пакетов входят в подписанный индекс.

Сборка (нужен SDK 25.12; бинарники уже лежат в `dist/<arch>/`):

```sh
SDK=/path/to/openwrt-sdk-25.12 VERSION=X.Y.Z+N ./openwrt/build-apk-feed.sh
```

Скрипт собирает `dtm_relay`, `dtm_lora_gw` и обе noarch-панели для пяти
архитектур, подписывает индексы и кладёт всё в `dist/feed/apk/25.12/`.

## Обычный Linux (systemd)

Тот же релей ставится на Raspberry Pi, NAS, mini-PC, старый ТВ-бокс или тонкий клиент. Релизный ассет `dtm_relay_linux.tar.gz` содержит четыре статических бинаря без зависимостей, установщик и systemd unit:

```sh
tar -xzf dtm_relay_linux.tar.gz
sha256sum -c SHA256SUMS
sudo ./install-linux.sh
```

Установщик сам определяет платформу (`amd64`, `arm64`, `armv6`, `riscv64`), сверяет SHA-256 **до** любой записи на диск, создаёт системного пользователя `dtm-relay`, ставит бинарь в `/usr/local/bin/dtm_relay`, пишет `/etc/default/dtm_relay` и `/etc/systemd/system/dtm_relay.service`, затем делает `enable` и `restart`.

| Что | Где |
| --- | --- |
| Ключ Ed25519 | `/var/lib/dtm-relay/identity` (0700, владелец `dtm-relay`) |
| Настройки | `/etc/default/dtm-relay` |
| Unit | `/etc/systemd/system/dtm_relay.service` |
| Статус и приглашение | `systemctl status dtm_relay`, `journalctl -u dtm_relay \| grep 'soty://host'` |

Переустановка сохраняет ключ и уже отредактированный `/etc/default/dtm_relay`; `--force-config` перезаписывает настройки, `--uninstall` удаляет службу и оставляет ключ, и только `--uninstall --purge` его удаляет. `--root DIR` разворачивает всё в каталог без root и без systemd — так установщик тестируется в `linux/install-linux_test.sh`.

`armv6` — единственная 32-битная ARM-сборка: Go на `linux/arm` всегда использует softfp ABI, поэтому один бинарь работает и на armv6, и на armv7, и на armv8l. `--federation --seed 'wss://…'` включает федерацию и попадает в `EXTRA_ARGS` конфига; по умолчанию релей обслуживает только свою сеть.

Публичный релей и здесь ставится за `wss://`: unit слушает `0.0.0.0:3100` без capabilities, порт 80/443 — задача nginx. Диск для журнала (`--storage disk`) монтируется отдельно, и каталог нужно добавить в `ReadWritePaths=` юнита, потому что `ProtectSystem=strict` делает остальную файловую систему только для чтения.

## LoRa-шлюз (dtm_lora_gw)

`dtm_lora_gw` — отдельный пакет для OpenWrt: USB-узел Meshtastic (Heltec V4 и подобные) превращается в чистый TCP Stream API на LAN, как если бы у узла был включён Wi-Fi. Приложение подключается к `<router>:4403` тем же Meshtastic-клиентом, что и к Wi-Fi узлу; Soty-конверты идут opaque-байтами через `PRIVATE_APP`, шлюз не видит plaintext и не хранит ключи. Это не релей: конверты он не хранит и не пересылает.

```sh
cd host/relay-owrt
VERSION=X.Y.Z+N ./openwrt/build-lora-gw-ipk.sh aarch64_cortex-a53
# все архитектуры: ./openwrt/build-lora-gw-ipk.sh all

opkg install dtm_lora_gw_X.Y.Z+N-1_aarch64_cortex-a53.ipk
opkg install luci-app-dtm-lora_X.Y.Z+N-1_all.ipk
uci set dtm_lora_gw.gw.enabled='1'
uci commit dtm_lora_gw
/etc/init.d/dtm_lora_gw enable
/etc/init.d/dtm_lora_gw start
```

Проверка с ноутбука в той же LAN:

```sh
meshtastic --host 192.168.1.1:4403 --info
logread | grep dtm_lora_gw
```

Шлюз держит `/dev/ttyACM0`, выкидывает текстовый консольный вывод Meshtastic и переоткрывает устройство после USB-reset. Одновременно обслуживается один клиент — как у самого Meshtastic-узла. Порт 4403 нельзя пробрасывать в интернет: API не аутентифицирован и позволяет менять настройки радио. Пакет входит в router bundle `dtm_relay-X.Y.Z+N-ipk.tar.gz` вместе с `dtm_relay`; отдельные `.ipk` в релиз не прикладываются.

Радио в Soty передаёт только текст: фото, голосовые сообщения и файлы по LoRa не отправляются. Аппаратная проверка T-121 пройдена на реальных Heltec V4 (EU_868, MediumFast): в сценарии «только радио» входящие конверты сохранены с `source=lora` и `hops=3`, чек вернулся по радио; в сценарии «радио плюс релей-роутер» доставка шла через `source=host`, статус объединил `lora,host`, счётчики релея и обоих шлюзов выросли, тексты расшифрованы.

| Опция | По умолчанию | Что делает |
| --- | --- | --- |
| `enabled` | `1` | Запускать ли шлюз |
| `device` | `/dev/ttyACM0` | Последовательное устройство Meshtastic |
| `baud` | `115200` | Номинальная скорость; для USB CDC не важна |
| `listen` | `0.0.0.0` | Адрес прослушивания; только LAN |
| `port` | `4403` | TCP-порт Meshtastic Stream API |
| `max_frame` | `4096` | Потолок одного кадра |
| `reconnect` | `2s` | Пауза перед повторным открытием после USB-reset |

## Настройки UCI

| Опция | По умолчанию | Что делает |
| --- | --- | --- |
| `enabled` | `1` | Запускать ли релей |
| `port` | `3100` | Порт WebSocket `/ws` |
| `announce` | авто | Публичный `ws://`/`wss://` URL; пусто — init-скрипт подставляет LAN-адрес роутера (`ws://<lan-ip>:<port>/ws`) |
| `identity` | `/etc/dtm-relay/identity` | Файл Ed25519-seed, права `0600` |
| `retention_days` | `30` | Сколько держать конверты подписанных получателей |
| `max_connections` | `128` | Потолок одновременных сокетов (жёсткий максимум — 512) |
| `storage` | `memory` | `memory` (RAM) или `disk` (журнал на USB) |
| `path` | `/tmp/dtm-relay` | Каталог журнала для `storage=disk` |
| `federation` | `0` | Upstream-bridge к seed-релеям, по умолчанию выключен |
| `seeds` | пусто | Seed-адреса через пробел, каждый `url` или `url\|pk` |

## Хранение и идентичность

По умолчанию очередь живёт в RAM. Это осознанный выбор: флеш роутера изнашивается, а 30-дневное хранение на 128 МиБ памяти всё равно невозможно. При перезагрузке очередь теряется, зато подписки и устройства переподключаются сами.

`storage=disk` включает append-only журнал `envelopes.ndjson` в `path` (например, на USB-накопителе). Журнал переписывается при prune и при остановке, поэтому не растёт бесконечно. `fsync` на каждую запись не делается: при внезапном отключении питания последние конверты могут потеряться, это допустимая цена за ресурс флеша.

Идентичность всегда лежит в `/etc` (по умолчанию `/etc/dtm-relay/identity`) и **никогда не удаляется**: клиенты пиннят Ed25519-ключ, и его потеря означает `IDENTITY CHANGED` для всех, кто добавил этот релей. Файл создаётся с правами `0600`, каталог — `0700`. Повреждённый файл — ошибка запуска, а не повод сгенерировать новый ключ.

В памяти действуют жёсткие потолки: не более 20 000 конвертов и 32 МиБ; самые старые вытесняются первыми. Это кэш, а не обещание хранения: подписанные Merkle-корни prune покрывают только возрастную и оконную очистку.

## Федерация

По умолчанию релей обслуживает только свою LAN и **не открывает исходящих соединений**. Это важно для роутера: он не должен превращаться в открытый ретранслятор без ведома владельца.

Федерация включается явно:

```sh
uci set dtm_relay.relay.federation='1'
uci set dtm_relay.relay.seeds='wss://soty.su/soty-ws|fad55cc7...'
uci commit dtm_relay
/etc/init.d/dtm_relay restart
```

Роутер за NAT не может быть принят интернет-хостом как федеративный узел: `dtm_host` проверяет, что `announce` резолвится в адрес сокета, а у роутера там LAN-адрес. Поэтому `dtm_relay` работает как **upstream-клиент** seed-хоста:

- подписывает seed на X25519-ключи устройств своей LAN (до 16 ключей) через `SUBSCRIBE`;
- получает от seed конверты и live-срезы для этих ключей и отдаёт их локальным подписчикам;
- публикует сообщения LAN-устройств наверх через `PUBLISH`/`PUBLISH_LIVE`, чтобы они дошли до интернет-устройств.

С `federation=0` роутер не делает исходящих соединений и обслуживает только LAN. С `federation=1` и заданном seed работает bridge; публичный адрес и порт роутера не нужны. Seed лучше пиннить: `wss://soty.su/soty-ws|<ed25519>`. Ограничение: 16 LAN-ключей на один seed; для большего числа устройств нужен второй seed или будущее расширение протокола.

## Эндпоинты

| Путь | Назначение |
| --- | --- |
| `/ws` | Протокол релея и трекера (WebSocket) |
| `/status` | Агрегированные счётчики и здоровье процесса, без ключей и адресов |
| `/healthz` | `{"ok":true}` |
| `/directory` | Публичная запись релея: свой адрес и Ed25519, плюс федеративные члены, доступные из интернета |

## Безопасность и лимиты

- Конверты непрозрачны: релей проверяет подпись и id, но никогда не расшифровывает и не логирует ciphertext или plaintext.
- Порядок проверки фиксирован: rate limit → clock skew → Ed25519 → id → dedup.
- Все числа скопированы из `app-src/lib/core/security_limits.dart` в `internal/limits`; расхождение видно в диффе. Кадр — 256 КиБ, ключей подписки — 16 на соединение, элементов gossip — 256, hop ceiling — 3, presence — 64 ключа, известных пиров — 8192.
- Дубликаты по id отбрасываются, окно `since` подрезается 30 днями, подписки и пиры имеют TTL.
- В `/status` нет идентичности, адресов клиентов и метаданных конвертов.
- `federation=1` открывает **только исходящие** соединения к seed. Входящий клиент не получает федеративных прав, даже если назовёт публичный Ed25519 seed-хоста: одного знания ключа недостаточно. Inbound-федерация по умолчанию выключена.
- Seed может читать только конверты для X-ключей, на которые роутер его подписал (до 16), а не весь store.
- Не пробрасывайте порт 3100 из WAN. На Routerich зона `wan` имеет `input REJECT`, правил/редиректов для 3100 нет; проверка с публичного IP не соединяется.
- Если на роутере включён UPnP, любое LAN-устройство может попросить проброс порта; сам релей UPnP не использует. Отключите UPnP, если он не нужен.

## LuCI

Пакет `luci-app-dtm-relay` добавляет в LuCI страницу **Services → Soty relay**: состояние службы, метрики, `Start`/`Stop`/`Restart` и форму UCI. Метрики берутся из локального `/status` через helper `/usr/libexec/dtm-relay-status`; seed не читается. Пакет noarch, ставится рядом с релеем и не требует изменения протокола. Подробности — в [`luci-app-dtm-relay/README.md`](luci-app-dtm-relay/README.md).

## Проверка

```sh
go test ./...
python3 ../../scripts/host_probe.py ws://192.168.1.1:3100/ws <pinned-ed25519>

# Linux-ассет: allowlist, ELF, версия, тесты установщика, живой /status
../../scripts/verify_linux_tar.sh dist/dtm_relay_linux.tar.gz --version X.Y.Z+N
```

`verify_linux_tar.sh` дополнительно запускает каждый бинарь: свой — напрямую, чужие — через `qemu-*-static`, если установлен `qemu-user-static`, и требует от `/status` `ok:true` и версию. Без qemu чужие архитектуры проверяются только по ELF и встроенной строке версии.

`host_probe.py` выполняет тот же handshake и проверку ключа, что приложение при добавлении релея. Для сквозной проверки с настоящим кодом приложения (не только Go-клиентом) есть `../tool/interop_relay.dart`: он подключается к запущенному релею, подписывается, публикует и принимает конверт, созданный `createEnvelopeForPubKey`, и проверяет presence, `PEER_LIST` и live-доставку.

## Бекап перед тестом на роутере

Любой тест на рабочем роутере начинается с проверенного бекапа: `sysupgrade -b`, копия overlay upper, `/etc`, список пакетов и SHA-256. Установка допускается только после того, как бекап скачан и сверен; откат должен вернуть те же `uci export` и `opkg list-installed`. Готовый bundle публикуется в релизах Soty как `dtm_relay-X.Y.Z+N-ipk.tar.gz`, отдельные `.ipk` в релиз не прикладываются.

## Что не входит в эту версию

- Медиа по радио и режим `bridge` шлюза (`dtm_lora_gw`) — отдельные задачи; режим `modem` уже собирается и входит в router bundle.
- TLS-терминация на самом роутере: `wss://` настраивается nginx, релей остаётся на loopback.
- Полноценная замена `dtm_host` на сервере: у серверного хоста SQLite, Merkle-аудит и больший потолок соединений; роутер обслуживает одну LAN.
