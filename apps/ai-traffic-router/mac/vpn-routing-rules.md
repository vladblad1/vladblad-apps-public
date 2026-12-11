# Правила маршрутов Happ (как у автора)

Happ — VPN-программа. Эти правила решают, какой сайт идёт через VPN, какой напрямую, а какой блокируется. AI Traffic Router их не ставит: они вводятся в самом Happ, в разделе маршрутов (Routing). Ключей и подписки VPN здесь нет — подписку берёшь свою.

## Общие настройки Happ

| Настройка | Значение | Зачем |
|---|---|---|
| Режим | TUN, движок xray | весь трафик Мака проходит через Happ, а не только браузер |
| Раздельный прокси для программ (Per-App Proxy) | выключен | иначе часть программ пойдёт мимо VPN |
| HTTP-прокси | 127.0.0.1, порт 10809 | на этот адрес смотрят AI Traffic Router, браузеры и Claude Code |
| Профиль маршрутов | свой, «весь остальной трафик — через VPN» (Global proxy включён) | сайт, которого нет в списках ниже, идёт через VPN |
| Стратегия доменов | IPIfNonMatch | если домен не нашёлся в списках, Happ сверяет его адрес |

## Через VPN (Proxy sites)

- `geosite:google-play`
- `geosite:github`
- `geosite:twitch-ads`
- `geosite:youtube`
- `geosite:telegram`

Всё, чего нет в списке «напрямую», тоже идёт через VPN — список выше нужен, чтобы эти сервисы шли через VPN наверняка.

## Напрямую, мимо VPN (Direct sites)

- `geosite:private` — локальная сеть (роутер, принтер)
- `geosite:category-ru` — российские сайты
- `geosite:whitelist`
- `geosite:microsoft`
- `geosite:apple`
- `geosite:epicgames`, `geosite:riot`, `geosite:escapefromtarkov`, `geosite:steam`, `geosite:faceit` — игры
- `geosite:twitch`
- `geosite:pinterest`

Адреса напрямую (Direct IP): `geoip:private`, `geoip:direct`.

## Блокировать (Block sites)

- `geosite:win-spy` — слежка Windows
- `geosite:torrent`
- `geosite:category-ads` — реклама

## Свои адреса (DNS hosts)

| Домен | Адрес |
|---|---|
| lkfl2.nalog.ru | 213.24.64.175 |
| lknpd.nalog.ru | 213.24.64.181 |

Это личный кабинет налоговой РФ: без этих строк он у автора не открывался через Happ. Не нужен — не ставь.

## Нейросети

Отдельных строк для нейросетей в Happ нет: они не входят в «напрямую», значит, идут через VPN. Чтобы они не ушли мимо VPN, когда Happ упал, — для этого и стоит AI Traffic Router.
