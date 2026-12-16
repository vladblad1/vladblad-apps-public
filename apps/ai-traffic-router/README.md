# AI Traffic Router

[По-русски](#по-русски) · [Specification (RU)](spec.md) · [Mac](mac/) · [Windows](windows/)

Keeps AI apps — Claude, ChatGPT, Gemini, Perplexity, Grok, Copilot, ElevenLabs — on your VPN. If the VPN drops, AI apps close and the firewall blocks direct connections to Anthropic and ElevenLabs. When the VPN has been stable for 15 seconds, the apps reopen. Built for the **Happ** VPN client in TUN mode.

| Platform | Status |
|---|---|
| macOS 15+ (Apple silicon and Intel) | ready — [install guide](mac/README.md) |
| Windows 10/11 | beta: passed all 11 checks on a test Windows 11 with stand-ins for Happ and Claude; needs a volunteer with real Happ — [install guide](windows/README.md) |

Starting with 1.1.0, the menu bar or tray checks GitHub daily and asks before installing. Upgrade older copies manually once. [Releases](https://github.com/vladblad1/vladblad-apps-public/releases)

## По-русски

**Пользователям прежних версий нужно один раз повторить установку.** Начиная с 1.1.0, программа раз в сутки проверяет GitHub и предлагает обновиться. Установка начинается только по кнопке «Обновить». [Как обновить на Маке](mac/README.md#обновление) · [Как обновить на Windows](windows/README.md#как-обновить) · [Скачать выпуск](https://github.com/vladblad1/vladblad-apps-public/releases)

Программа следит, чтобы нейросети — Claude, ChatGPT, Gemini, Perplexity, Grok, Copilot, ElevenLabs — выходили в интернет только через VPN Happ. Запросы к Claude и ElevenLabs мимо VPN не пропускает файрвол, остальные программы нейросетей закрываются, пока VPN не работает.

Пример: ты сидишь в Claude, VPN на минуту отключился. Без программы Claude в эту минуту отправит запрос с твоего настоящего адреса; Anthropic работает не во всех странах и за такие запросы может заблокировать аккаунт. С программой Claude закроется сам, а запрос к Anthropic мимо VPN не пропустит файрвол компьютера. VPN снова работает 15 секунд подряд — Claude запустится снова.

| Система | Что есть |
|---|---|
| Мак (macOS 15 и новее) | готово — [как поставить](mac/README.md) |
| Windows 10 и 11 | проверочная версия: на тестовой Windows 11 с заменителями Happ и Claude прошли все 11 проверок; с настоящим Happ ещё не проверена — [как поставить](windows/README.md) |

Полное описание правил и одиннадцать проверок, по которым видно, что программа работает, — [spec.md](spec.md). По нему можно попробовать собрать версию для другой системы своей нейросетью.
