#!/bin/bash
# AI Traffic Router — снять всё: службы, правило файрвола, программу в строке меню,
# прокси Happ из настроек Claude Code и Codex. Профиль браузеров снимается руками.
D="$HOME/.ai-traffic-router/scripts/traffic-router"
echo "Сейчас Мак спросит пароль. Буквы при вводе не видны — так и должно быть. Потом Enter."
sudo bash "$D/install.sh" remove || { echo "Снять службы не удалось — покажи это окно своему Claude Code."; exit 1; }
sudo rm -f "/Library/Application Support/LifeOS/traffic-router-eleven-seen.json"

M="$HOME/Library/LaunchAgents/com.lifeos.traffic-router.menubar.plist"
launchctl bootout "gui/$(id -u)" "$M" 2>/dev/null || true
pkill -x TrafficRouter 2>/dev/null || true
rm -rf "$M" "$HOME/Applications/AI Traffic Router.app" "$HOME/Applications/Traffic Router.app"

# прокси возвращается к тому, что было до установки (копия .before-traffic-router)
/usr/bin/python3 - <<'PY' || { echo "Прокси из настроек Claude Code и Codex убрать не удалось — покажи это окно своему Claude Code."; exit 1; }
import json, os
keys = ("HTTPS_PROXY", "HTTP_PROXY", "NO_PROXY")
# Копии нет — настройки уже возвращены прошлым снятием: файл не трогать (Codex 11.12.2026)
p = os.path.expanduser("~/.claude/settings.json")
b = p + ".before-traffic-router"
if os.path.exists(p) and os.path.exists(b):
    data = json.load(open(p))
    old = json.load(open(b)).get("env", {})
    env = data.setdefault("env", {})
    for k in keys:
        env.pop(k, None)
        if k in old:
            env[k] = old[k]
    json.dump(data, open(p, "w"), ensure_ascii=False, indent=2)
    os.remove(b)  # иначе после новой установки и снятия вернулись бы настройки первой установки
    print("Claude Code: прокси вернул как было до установки")
e = os.path.expanduser("~/.codex/.env")
b = e + ".before-traffic-router"
if os.path.exists(e) and os.path.exists(b):
    old = [l for l in open(b).read().splitlines() if l.split("=", 1)[0] in keys]
    lines = [l for l in open(e).read().splitlines() if l.split("=", 1)[0] not in keys] + old
    open(e, "w").write("\n".join(lines) + ("\n" if lines else ""))
    os.remove(b)
    print("Codex: прокси вернул как было до установки")
PY

echo
echo "Осталось одно: «Системные настройки» → «Профили» → профиль «ИИ в браузерах и окне Codex — только через Happ» → кнопка «−» (удалить)."
echo "Папку ~/.ai-traffic-router можно удалить."
echo "Пароль на прокси Happ остаётся выключенным: программа его выключала. Нужен пароль — включи его в настройках Happ."
