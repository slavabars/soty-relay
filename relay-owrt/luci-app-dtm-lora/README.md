**Русский** · [English](README.en.md)

# luci-app-dtm-lora — панель LoRa-шлюза Soty

`luci-app-dtm-lora` — noarch-пакет LuCI для `dtm_lora_gw`. Он показывает состояние Meshtastic-узла (Heltec V3/V4), метрики кадров и байт, режим USB/Wi-Fi, модель, прошивку, регион и пресет. В настройках — только параметры шлюза; релей настраивается на отдельной странице.

## Установка

```sh
opkg install dtm_lora_gw_<version>-1_<arch>.ipk
opkg install luci-app-dtm-lora_<version>-1_all.ipk
```

После установки: **LuCI → Services → Soty radio**. Настройки релея — на отдельной странице **Soty relay** (или в `/etc/config/dtm_relay`); внизу страницы радио есть ссылка на неё. Страница радио не меняет `dtm_relay` и не перезапускает релей.

## Что настраивается

| Опция | По умолчанию | Что делает |
| --- | --- | --- |
| `enabled` | `1` | Запускать шлюз при загрузке |
| `connection` | `usb` | `usb` — Heltec подключён к роутеру; `wifi` — шлюз подключается к TCP 4403 узла |
| `device` | `/dev/ttyACM0` | Последовательное устройство Heltec V3/V4 |
| `baud` | `115200` | Номинальная скорость USB/UART |
| `host` | пусто | Адрес Meshtastic-узла в режиме Wi-Fi |
| `device_port` | `4403` | TCP-порт узла Meshtastic |
| `listen` | `0.0.0.0` | Адрес локального API для приложения |
| `port` | `4403` | Порт локального API |
| `status_listen` | `127.0.0.1` | Адрес read-only `/status` для панели |
| `status_port` | `4404` | Порт `/status`; `0` отключает метрики |
| `max_frame` | `4096` | Потолок кадра |
| `reconnect` | `2s` | Пауза перед переподключением |

Страница радио пишет только `dtm_lora_gw`: «Сохранить и применить» записывает конфиг и перезапускает шлюз, «Сохранить» только записывает. Порт релея, федерация и seeds настраиваются на странице **Soty relay**, чтобы одно и то же поле не редактировалось с двух страниц.

## Heltec V3/V4

Поддерживаются оба варианта: ESP32-S3 native USB (`303a:1001`), CP210x (`10c4:ea60`) и CH340 (`1a86:7523/55d4`). Модель в панели берётся из `my_info`/metadata (`HELTEC_V3` или `HELTEC_V4`), а не только из USB VID. В режиме Wi-Fi узел должен быть в той же сети и отдавать TCP 4403.

## Безопасность

Шлюз передаёт только непрозрачные конверты Soty и не хранит ключи или plaintext. `/status` слушает loopback и отдаёт только метрики устройства, без полезной нагрузки. Не пробрасывайте `4403` в интернет: API Meshtastic не аутентифицирован. Панель не читает Ed25519 seed релея.

## Сборка

```sh
cd host/relay-owrt
VERSION=X.Y.Z+N ./openwrt/build-lora-gw-ipk.sh all
VERSION=X.Y.Z+N ./openwrt/build-lora-luci-ipk.sh
VERSION=X.Y.Z+N ./openwrt/verify-lora-luci-ipk.sh
```

Пакет LuCI входит в router bundle `dtm_relay-X.Y.Z+N-ipk.tar.gz` вместе с `dtm_lora_gw`; аппаратная проверка T-121 остаётся отдельной.

## Проверка

```sh
node luci-app-dtm-lora/test/render.test.js
```

Тест поднимает обе страницы в Node с заглушками LuCI (`E`, `form`, `uci`, `fs`) на реальном ответе `/status` и падает, если страница не рендерится, теряет метрики Heltec или ломает валидаторы. `verify-lora-luci-ipk.sh` запускает его вместе с проверкой `.ipk`.
