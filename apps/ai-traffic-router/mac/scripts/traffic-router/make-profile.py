#!/usr/bin/env python3
"""Профиль для браузеров: сайты и расширения ИИ ходят только через прокси Happ.

Решение Влада 04.10.2026 («делаем»), разбор —
Политика Chromium ProxySettings: обязательный PAC (ProxyPacMandatory) — адреса ИИ
идут на 127.0.0.1:10809 без запасного DIRECT; Happ выключен — эти сайты не открываются,
остальные сайты идут как раньше. Действует на Google Chrome и Chrome Canary,
включая расширения (Claude, ChatGPT, tl;dv, DeepL): расширение ходит через сеть браузера.

Запуск: python3 scripts/traffic-router/make-profile.py  → рядом browsers-ai-via-happ.mobileconfig
Brave без профиля — решение Влада 08.10.2026: там он включает расширение свой VPN-плагин, а Chrome
отдаёт право выбирать путь в интернет одному хозяину — профилю или расширению.
Ставит Влад: двойной щелчок по файлу → Системные настройки → Профили → «Установить».
"""
import base64, plistlib, uuid
from pathlib import Path

PROXY = "PROXY 127.0.0.1:10809"
AI_DOMAINS = [
    # Anthropic
    "anthropic.com", "claude.ai", "claude.com", "claudeusercontent.com",
    "claudemcpcontent.com", "claude.app",  # Codex 07.10.2026: окна MCP и предпросмотр
    # OpenAI
    "openai.com", "chatgpt.com", "oaistatic.com", "oaiusercontent.com",
    # Google: только нейросети — Gmail, Документы, Календарь, Диск идут напрямую (Влад 07.10.2026)
    "gemini.google.com", "notebooklm.google.com", "notebooklm.google", "aistudio.google.com",
    "antigravity.google", "antigravity.google.com",
    # Perplexity, Grok, Copilot (Влад 07.10.2026; DeepSeek пусть ходит напрямую)
    "perplexity.ai", "pplx.ai", "grok.com", "x.ai", "copilot.microsoft.com",
    # ElevenLabs: сайт, читалка ElevenReader, ассистент 11.ai (Влад 07.10.2026)
    "elevenlabs.io", "elevenreader.io", "11.ai",
    # расширения из профилей браузеров Влада
    "tldv.io", "deepl.com",
]

pac = (
    "function FindProxyForURL(url, host) {\n"
    f"  var d = {AI_DOMAINS!r};\n".replace("'", '"')
    + "  for (var i = 0; i < d.length; i++) {\n"
    f'    if (host == d[i] || dnsDomainIs(host, "." + d[i])) return "{PROXY}";\n'
    "  }\n"
    '  return "DIRECT";\n'
    "}\n"
)
pac_url = "data:application/x-ns-proxy-autoconfig;base64," + base64.b64encode(pac.encode()).decode()

BROWSERS = {
    "com.google.Chrome": "Google Chrome",
    "com.google.Chrome.canary": "Chrome Canary",
}
ns = uuid.UUID("6b0c1b9e-0d3c-4c55-9a3e-0b1a5c0f0a01")
payloads = []
for domain, name in BROWSERS.items():
    payloads.append({
        "PayloadType": domain,
        "PayloadVersion": 1,
        "PayloadIdentifier": f"local.lifeos.ai-via-happ.{domain}",
        "PayloadUUID": str(uuid.uuid5(ns, domain)).upper(),
        "PayloadDisplayName": f"{name}: ИИ только через Happ",
        "ProxySettings": {
            "ProxyMode": "pac_script",
            "ProxyPacUrl": pac_url,
            "ProxyPacMandatory": True,
        },
    })
# Окно Codex в ChatGPT.app (bundle id com.openai.codex) — встроенный Chromium, читает те же политики.
# Весь его HTTP — через прокси Happ (04.10.2026, Влад: «проверяй окно Codex»): без этого окно идёт
# туннелем Happ, а при выключенном Happ — напрямую, пока сторож его не закроет.
payloads.append({
    "PayloadType": "com.openai.codex",
    "PayloadVersion": 1,
    "PayloadIdentifier": "local.lifeos.ai-via-happ.com.openai.codex",
    "PayloadUUID": str(uuid.uuid5(ns, "com.openai.codex")).upper(),
    "PayloadDisplayName": "Окно Codex: всё через Happ",
    "ProxySettings": {
        "ProxyMode": "fixed_servers",
        "ProxyServer": "127.0.0.1:10809",
        "ProxyBypassList": "<local>;localhost;127.0.0.1;::1",
    },
})
profile = {
    "PayloadType": "Configuration",
    "PayloadVersion": 1,
    "PayloadIdentifier": "local.lifeos.ai-via-happ",
    "PayloadUUID": str(uuid.uuid5(ns, "profile-v3-ai-sites")).upper(),
    "PayloadDisplayName": "ИИ в браузерах и окне Codex — только через Happ",
    "PayloadDescription": "Claude, ChatGPT, tl;dv, DeepL в Chrome и Canary, а также окно Codex в ChatGPT ходят только через прокси Happ (127.0.0.1:10809). Happ выключен — эти сайты не открываются. Удалить: Системные настройки → Профили.",
    "PayloadOrganization": "Life OS",
    "PayloadScope": "System",
    "PayloadRemovalDisallowed": False,
    "PayloadContent": payloads,
}
out = Path(__file__).with_name("browsers-ai-via-happ.mobileconfig")
out.write_bytes(plistlib.dumps(profile))
(Path(__file__).with_name("ai-domains.pac")).write_text(pac)
print(out)
