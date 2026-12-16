#!/bin/bash
# AI Traffic Router — установка на свой Мак одним двойным щелчком.
# Что делает: проверяет, что всё нужное есть; копирует комплект в ~/.ai-traffic-router;
# собирает программу для строки меню; ставит две службы (спросит пароль от Мака);
# прописывает прокси Happ для Claude Code и Codex; открывает профиль для браузеров.
set -e
KIT="$(cd "$(dirname "$0")" && pwd)"
DEST="$HOME/.ai-traffic-router"
say() { printf '\n== %s\n' "$*"; }
stop() { printf '\nСТОП: %s\nОкно не закрывай — сверь причину с инструкцией. Не публикуй пароли или ключи.\n' "$*"; exit 1; }

# Проверка не вызывает установщик, не запрашивает пароль и не отключает VPN.
check_install() {
  say "Проверка установки AI Traffic Router"
  local status=0
  /usr/bin/python3 - "$DEST" "$1" <<'PY' || status=$?
import json
import plistlib
import subprocess
import sys
from pathlib import Path

home = Path.home()
kit = Path(sys.argv[1]) / "scripts/traffic-router"
state = home / "Applications/AI Traffic Router.app/Contents/Resources/state.py"
proxy = "http://127.0.0.1:10809"
expected = {"HTTPS_PROXY": proxy, "HTTP_PROXY": proxy, "NO_PROXY": "localhost,127.0.0.1,::1"}
pending = []

def report(title, ok, hint):
    if not ok:
        pending.append(title)
    print(("[OK] " if ok else "[!] ") + title + ("" if ok else " — " + hint), flush=True)

def proxy_set(values):
    return isinstance(values, dict) and all(values.get(k) == v for k, v in expected.items())

def profile_ok():
    # Сверяем правила всех получателей профиля, в том числе порт и обязательность прокси.
    profile = plistlib.loads((kit / "browsers-ai-via-happ.mobileconfig").read_bytes())
    targets = {p["PayloadType"]: p["ProxySettings"] for p in profile["PayloadContent"]}
    if not {"com.google.Chrome", "com.google.Chrome.canary", "com.openai.codex"} <= targets.keys():
        return False
    for name, wanted in targets.items():
        path = Path("/Library/Managed Preferences") / (name + ".plist")
        current = plistlib.loads(path.read_bytes()).get("ProxySettings")
        if not wanted or current != wanted:
            return False
    return True

try:
    matched = profile_ok()
except (OSError, ValueError, KeyError, TypeError, AttributeError, plistlib.InvalidFileException):
    matched = False
if not matched and sys.argv[2] == "install":
    print("Проверь и установи профиль «ИИ в браузерах и окне Codex — только через Happ».", flush=True)
    for item in (str(kit / "browsers-ai-via-happ.mobileconfig"),
                 "x-apple.systempreferences:com.apple.Profiles-Settings.extension"):
        try:
            subprocess.run(["open", item], check=True, timeout=10)
        except (OSError, subprocess.SubprocessError):
            print("Открой профиль вручную по шагам 4–5 в README.md.", flush=True)
            break
report("Профиль Chrome, Chrome Canary и Codex", matched,
       "подтверди профиль в «Управлении устройством». Если он уже установлен, сверь его с текущей версией (README.md, шаги 4–5).")
try:
    claude = json.loads((home / ".claude/settings.json").read_text()).get("env")
except (OSError, ValueError, AttributeError):
    claude = None
report("Прокси Claude Code", proxy_set(claude), "проверь env в ~/.claude/settings.json.")
try:
    lines = (home / ".codex/.env").read_text().splitlines()
    pairs = [line.split("=", 1) for line in lines if "=" in line and line.split("=", 1)[0].strip() in expected]
except (OSError, ValueError):
    pairs = []
report("Прокси Codex", len(pairs) == len(expected) and proxy_set(dict(pairs)), "проверь ~/.codex/.env.")

def routes_ok():
    # Привязка к выбранной подписке обязательна. У разных подписок бывают одинаковые имена.
    last = subprocess.run(["/usr/bin/defaults", "read", "com.happ", "Preferences.lastSubscription"],
                          capture_output=True, text=True, timeout=5, check=True).stdout.strip()
    doc = json.loads((home / "Library/Preferences/Happ/routing.json").read_text())
    sub = next(s for s in doc["subConfigs"] if str(s["subscriptionId"]) == last)
    if not sub.get("enabled") or sub.get("ignoreProfile") or sub.get("providerRoutingDisabled"):
        return False
    profile = next(r for r in doc["routings"] if r["name"] == sub["selectedProfile"]
                   and str(r.get("subscriptionId")) == last)
    if (not profile.get("globalProxy") or profile.get("domainStrategy") != "IPIfNonMatch"
            or profile.get("routingOrder") != "block-proxy-direct"
            or any(profile.get(k) for k in ("geoFilesError", "notAvailable", "geoIpFailed", "geoSiteFailed"))):
        return False
    # Сверяем категории по действию. Подписку и сам профиль программа не импортирует.
    for group, tags in {
        "proxySites": "google-play github twitch-ads youtube telegram",
        "directSites": "private category-ru whitelist microsoft apple epicgames riot escapefromtarkov steam twitch pinterest faceit",
        "directIp": "private direct",
        "blockSites": "win-spy torrent category-ads",
        "blockIp": "", "proxyIp": "",
    }.items():
        prefix = "geoip:" if group.endswith("Ip") else "geosite:"
        if set(profile.get(group, [])) != {prefix + t for t in tags.split()}:
            return False
    return True

try:
    routes_match = routes_ok()
except (OSError, ValueError, KeyError, TypeError, AttributeError, StopIteration, subprocess.SubprocessError):
    routes_match = False
report("22 правила ROS-X у выбранной подписки", routes_match,
       "сверь маршруты и справочники по vpn-routing-rules.md. При другом формате Happ проверь вручную.")

try:
    result = subprocess.run(["/usr/bin/python3", str(state), "list"], capture_output=True,
                            text=True, check=True, timeout=45)
    data = json.loads(result.stdout)
    svc, happ = data["service"], data["happ"]
    switches = {s["id"] for s in data["switches"] if s["on"] and s["available"]}
    report("Туннель и связь с Anthropic", happ["up"] and happ["proxy"], "проверь TUN и локальный прокси Happ.")
    if sys.argv[2] == "update":
        ids = ("firewall", "boot_gate", "guard")
        available = {s["id"] for s in data["switches"] if s["available"]}
        report("Службы и выбранные выключатели", set(ids) <= available and svc["running"]
               and svc["guard_running"] == ("guard" in switches), "проверь службы.")
        report("Состояние защиты", data["level"] == "ok" or
               (data["level"] == "warn" and data["summary"].startswith("Выключено: ") and not set(ids) <= switches),
               "проверь журнал.")
        print("UPDATE_SWITCHES=" + "".join("1" if k in switches else "0" for k in ids))
    else:
        report("Службы и три выключателя", svc["running"] and svc["guard_running"] and
               {"firewall", "boot_gate", "guard"} <= switches, "открой «Выключатели» и журнал под щитом.")
        report("Состояние защиты", data["level"] == "ok", data.get("summary") or "открой окно щита.")
except (OSError, ValueError, KeyError, TypeError, AttributeError, subprocess.SubprocessError):
    report("Состояние программы", False, "программа не ответила. Проверь установку и журнал под щитом.")

sys.exit(2 if pending else 0)
PY
  if [ "$status" -ne 0 ]; then
    echo "Автоматическая проверка не завершена. После исправлений повтори её командой ниже."
  else
    echo "Все семь пунктов выше прошли. Прямые соединения проверь отдельно по чек-листу."
  fi
  echo
  cat "$DEST/CHECKLIST.md" || return 1
  return "$status"
}

if [ "$#" -eq 1 ] && [ "$1" = "--check-update" ]; then
  check_install update
  exit $?
fi

if [ "$#" -gt 0 ]; then
  [ "$#" -eq 1 ] && [ "$1" = "--check" ] || stop "допустимый параметр: --check"
  [ -r "$DEST/CHECKLIST.md" ] || stop "сначала установи или обнови AI Traffic Router через setup.command без параметров"
  check_install check
  exit $?
fi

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
  cp "$KIT"/update.py "$KIT"/version.txt "$KIT"/CHECKLIST.md "$KIT"/README.md "$KIT"/CLAUDE.md "$KIT"/vpn-routing-rules.md "$KIT"/setup.command "$KIT"/remove.command "$DEST/"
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

check_install install
