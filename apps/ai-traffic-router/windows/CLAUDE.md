# AI Traffic Router для Windows — инструкция для Claude Code

Ты ставишь пользователю AI Traffic Router на Windows: нейросети выходят в интернет только через VPN Happ. Описание правил — `../spec.md`, образец — версия для Мака в `../mac/`. Человек, скорее всего, не программист: команды выполняй сам, от него — только «Да» в окне Windows и пароль администратора.

**11.12.2026 все 11 проверок прошли на виртуальной Windows 11 ARM с заменителями Happ и Claude (`acceptance.md`); с настоящим Happ для Windows — ещё нет.** Перед установкой пройди «Шаг 0», после — `acceptance.md`. Нашёл расхождение — исправь в коде, отметь в `acceptance.md`, предложи правку автору хранилища.

## Устройство

| Файл | Что делает | От чьего имени |
|---|---|---|
| `program/common.ps1` | Чистая логика: правила, ворота, значок, PAC, правка настроек. Тесты — `tests/run-tests.ps1` | — |
| `program/system.ps1` | Обращения к Windows: сетевые карты, маршрут, проверка через прокси, процессы | — |
| `program/service.ps1` | Файрвол (2 правила брандмауэра), ворота при загрузке, адреса ElevenLabs | SYSTEM, задача «AI Traffic Router service» при загрузке |
| `program/guard.ps1` | Сторож: Happ упал — закрыть нейросети, вернулся — открыть | пользователь, задача «AI Traffic Router guard» при входе |
| `program/tray.ps1` | Значок у часов и окно | пользователь, автозапуск HKCU\…\Run |
| `program/setup.ps1` | Установка, снятие, переключатели | `install.cmd`, `remove.cmd` |

Данные: `%ProgramData%\AI Traffic Router\` (status.json, config.json, eleven.json, before.json, service.log), `%LOCALAPPDATA%\AI Traffic Router\` (guard.json, guard.log, пометка guard-off).

## Шаг 0. Проверить, что готово

1. Happ стоит, подключён, режим TUN.
2. `Test-NetConnection 127.0.0.1 -Port 10809` — `TcpTestSucceeded : True`.
3. Имя сетевой карты Happ: `Get-NetAdapter | Format-Table Name, InterfaceDescription`. В имени или описании должно быть одно из слов: wintun, happ, sing-box, singbox, xray, v2ray, tun2socks. Нет — добавь признак в `TunPatterns` в `program/common.ps1`. Слово «tun» само по себе не добавляй: под него попадает Teredo, через который IPv6-запрос к Anthropic уйдёт мимо VPN.
4. Пути программ нейросетей: запусти их и посмотри `Get-Process | Where-Object Path | Select-Object Name, Path`. Не совпадает с `Targets` в `common.ps1` — поправь шаблон.
5. Тесты: `powershell -NoProfile -ExecutionPolicy Bypass -File tests\run-tests.ps1` — последняя строка «провалилось: 0».

## Шаг 1. Установить

Запусти `install.cmd` (или `powershell -NoProfile -ExecutionPolicy Bypass -File program\setup.ps1 -Stage install`). Пользователь нажимает «Да» в окне Windows. Конец — строка «ХОРОШО».

## Шаг 2. Проверить

Пройди `acceptance.md` по порядку. Проверки с выключением Happ (3, 4, 5, 6, 7, 8, 10) — только после согласия пользователя: на это время у него пропадёт VPN.

## Правила (как у автора — не менять без слова пользователя)

- Правило брандмауэра с пустым списком адресов не включать: Windows понимает пустой список как «любой адрес».
- Под запретом — каждая сетевая карта, кроме TUN Happ, в том числе Hyper-V, WSL, Docker и Teredo.
- Сторож закрывает программы, только когда путь к Anthropic ушёл с TUN; неудачная проверка через прокси программы не закрывает.
- Программы открываются снова после 3 удачных проверок через прокси подряд и 15 секунд.
- Ворота открываются через 30 секунд после входа, когда Happ работает устойчиво и сторож жив (или выключен).
- Claude Code в терминале (тот же `claude.exe`) не закрывается: программы опознаются по полному пути, а не по имени.

## Журналы

`%ProgramData%\AI Traffic Router\service.log`, `%LOCALAPPDATA%\AI Traffic Router\guard.log`. Состояние — `status.json` и `guard.json` рядом.
