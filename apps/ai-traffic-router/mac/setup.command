#!/bin/bash
# AI Traffic Router — установка на свой Мак одним двойным щелчком.
# Что делает: проверяет, что всё нужное есть; копирует комплект в ~/.ai-traffic-router;
# собирает программу для строки меню; ставит две службы (спросит пароль от Мака);
# прописывает прокси Happ для Claude Code и Codex; открывает профиль для браузеров.
set -e
KIT="$(cd "$(dirname "$0")" && pwd)"
DEST="$HOME/.ai-traffic-router"
say() { printf '\n== %s\n' "$*"; }
stop() { printf '\nСТОП: %s\nОкно не закрывай — покажи его своему Claude Code.\n' "$*"; exit 1; }

say "Проверяю Мак"
v=$(sw_vers -productVersion); [ "${v%%.*}" -ge 15 ] || stop "нужна macOS 15 или новее, у тебя $v"
xcode-select -p >/dev/null 2>&1 || { xcode-select --install || true; stop "ставятся инструменты Apple (Command Line Tools). Дождись конца установки и запусти setup.command ещё раз"; }
command -v swiftc >/dev/null || stop "нет swiftc — переустанови Command Line Tools: xcode-select --install"
[ -d /Applications/Happ.app ] || stop "не найден Happ в папке «Программы». Поставь Happ, включи режим TUN и подключись"
nc -z -G 3 127.0.0.1 10809 2>/dev/null || stop "Happ не отвечает на 127.0.0.1:10809. Включи Happ (режим TUN, HTTP-прокси на порту 10809) и запусти ещё раз"

if [ "$KIT" != "$DEST" ]; then
  say "Копирую комплект в $DEST"
  mkdir -p "$DEST"
  rsync -a --delete "$KIT/scripts" "$DEST/"
  cp "$KIT"/README.md "$KIT"/CLAUDE.md "$KIT"/vpn-routing-rules.md "$KIT"/setup.command "$KIT"/remove.command "$DEST/" 2>/dev/null || true
fi
xattr -dr com.apple.quarantine "$DEST" 2>/dev/null || true
chmod +x "$DEST"/*.command "$DEST/scripts/traffic-router/"*.command "$DEST/scripts/traffic-router/"*.sh "$DEST/scripts/traffic-router/app/build.sh"

# Прежняя версия (Traffic Router, папка ~/.traffic-router): службы с теми же именами
# переставятся ниже на новую папку, старую программу из строки меню убираю.
if [ -d "$HOME/Applications/Traffic Router.app" ]; then
  say "Убираю прежнюю версию программы (Traffic Router)"
  pkill -x TrafficRouter 2>/dev/null || true
  rm -rf "$HOME/Applications/Traffic Router.app"
fi

say "Собираю программу AI Traffic Router (значок-щит в строке меню)"
bash "$DEST/scripts/traffic-router/app/build.sh"

say "Ставлю службы — сейчас Мак спросит пароль"
bash "$DEST/scripts/traffic-router/install.command"

say "Прописываю прокси Happ для Claude Code и Codex"
/usr/bin/python3 - <<'PY'
import json, os, shutil
env = {"HTTPS_PROXY": "http://127.0.0.1:10809", "HTTP_PROXY": "http://127.0.0.1:10809",
       "NO_PROXY": "localhost,127.0.0.1,::1"}
p = os.path.expanduser("~/.claude/settings.json")
os.makedirs(os.path.dirname(p), exist_ok=True)
data = {}
# копия — только с первого запуска; файла не было — копия пустая
if not os.path.exists(p + ".before-traffic-router"):
    shutil.copy(p, p + ".before-traffic-router") if os.path.exists(p) else open(p + ".before-traffic-router", "w").write("{}")
if os.path.exists(p):
    data = json.load(open(p))
data.setdefault("env", {}).update(env)
json.dump(data, open(p, "w"), ensure_ascii=False, indent=2)
print("Claude Code:", p)
c = os.path.expanduser("~/.codex")
os.makedirs(c, exist_ok=True)
e = os.path.join(c, ".env")
if not os.path.exists(e + ".before-traffic-router"):
    shutil.copy(e, e + ".before-traffic-router") if os.path.exists(e) else open(e + ".before-traffic-router", "w").close()
lines = [l for l in (open(e).read().splitlines() if os.path.exists(e) else [])
         if l.split("=", 1)[0] not in env]
lines += [f"{k}={v}" for k, v in env.items()]
open(e, "w").write("\n".join(lines) + "\n")
print("Codex:", e)
PY

say "Готово. Справа вверху в строке меню — щит AI Traffic Router. Зелёный — всё в порядке."
[ -d "$HOME/.traffic-router" ] && echo "Папка прежней версии ~/.traffic-router больше не нужна — её можно удалить."
exit 0
