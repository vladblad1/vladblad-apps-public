#!/bin/bash
# Двойной щелчок в Finder: ставит или обновляет AI Traffic Router (спросит пароль от Мака)
# и открывает его окно. Решение Влада 07.10.2026.
D="$(cd "$(dirname "$0")" && pwd)"
echo "Сейчас Мак спросит пароль. Буквы при вводе не видны — так и должно быть. Потом Enter."
if ! sudo bash "$D/install.sh"; then
  echo
  echo "УСТАНОВКА НЕ УДАЛАСЬ — смотри строки выше. Окно не закрывай, покажи его Claude."
  exit 1
fi
open -a "$HOME/Applications/AI Traffic Router.app" 2>/dev/null
# Профиль браузеров устарел (в нём нет новых сайтов нейросетей) — открыть новый в Настройках.
if ! /usr/bin/python3 - "$D" <<'PY2'
import base64, plistlib, re, sys
want = set(re.findall(r'"([^"]+)"', open(sys.argv[1] + "/ai-domains.pac").read().split("[", 1)[1].split("]", 1)[0]))
try:
    url = plistlib.load(open("/Library/Managed Preferences/com.google.Chrome.plist", "rb"))["ProxySettings"]["ProxyPacUrl"]
    have = set(re.findall(r'"([^"]+)"', base64.b64decode(url.split("base64,", 1)[1]).decode()))
except Exception:
    have = set()
import os
brave = os.path.exists("/Library/Managed Preferences/com.brave.Browser.plist")  # Brave без профиля с 08.10
sys.exit(0 if want <= have and not brave else 1)
PY2
then
  open "$D/browsers-ai-via-happ.mobileconfig"
  open "x-apple.systempreferences:com.apple.Profiles-Settings.extension"
  echo
  echo "Открылись Системные настройки → Профили: дважды щёлкни «ИИ в браузерах и окне Codex — только через Happ» и нажми «Установить»."
fi
echo
echo "Готово. Это окно Терминала можно закрыть."
