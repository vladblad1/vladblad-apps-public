# AI Traffic Router

[По-русски](#по-русски) · [Specification (RU)](spec.md) · [Mac](mac/) · [Windows](windows/)

Keeps AI apps — Claude, ChatGPT, Gemini, Perplexity, Grok, Copilot, ElevenLabs — on your VPN. If the VPN drops, AI apps close and the firewall blocks direct connections to Anthropic. When the VPN has been stable for 15 seconds, the apps reopen. Built for the **Happ** VPN client in TUN mode.

| Platform | Status |
|---|---|
| macOS 15+ (Apple silicon and Intel) | ready — [install guide](mac/README.md) |
| Windows | not built yet — [build your own from the spec](windows/README.md) |

## По-русски

Программа следит, чтобы нейросети — Claude, ChatGPT, Gemini, Perplexity, Grok, Copilot, ElevenLabs — выходили в интернет только через VPN Happ.

Пример: ты сидишь в Claude, VPN на минуту отвалился. Без программы Claude в эту минуту отправит запрос с твоего настоящего адреса, и аккаунт могут заблокировать. С программой Claude закроется сам, а запрос к Anthropic мимо VPN не выпустит файрвол компьютера. VPN вернулся и держится 15 секунд — Claude откроется снова.

| Система | Что есть |
|---|---|
| Мак (macOS 15 и новее) | готово — [как поставить](mac/README.md) |
| Windows | готовой версии нет — [как собрать по описанию](windows/README.md) |

Полное описание правил и десять проверок, по которым видно, что программа работает, — [spec.md](spec.md). По нему нейросеть соберёт версию для другой системы.
