#!/bin/bash
# AI Traffic Router: ставит обе службы «ИИ только через Happ». Решение Влада 07.10.2026.
#   boot-lock — с правами администратора, с загрузки Мака: правило файрвола для Anthropic
#               и ворота для ChatGPT, Gemini, Perplexity, Grok, Copilot, ElevenLabs;
#   guard     — служба пользователя: закрывает нейросети, когда Happ выключен.
# Заодно снимает прежние службы com.lifeos.ai-boot-lock и com.lifeos.ai-vpn-guard (до 07.10 — папка ai-vpn-only).
#   sudo bash install.sh          — поставить
#   sudo bash install.sh remove   — снять всё
set -e
[ "$(id -u)" = 0 ] || { echo "Нужен пароль администратора: sudo bash $0"; exit 1; }
SRC="$(cd "$(dirname "$0")" && pwd)"
U=$(stat -f %u /dev/console)
UH=$(dscl . -read "/Users/$(id -un "$U")" NFSHomeDirectory | sed 's/^NFSHomeDirectory: //')
PLIST=/Library/LaunchDaemons/com.lifeos.traffic-router.boot-lock.plist
BIN=/usr/local/libexec/lifeos-traffic-router-boot-lock.py
GPLIST="$UH/Library/LaunchAgents/com.lifeos.traffic-router.guard.plist"
DIR="/Library/Application Support/LifeOS"
ANCHOR=com.apple/250.lifeos-ai-anthropic

# При первом ручном переходе тоже оставляем выключенный сторож выключенным.
preserve_guard=0
if [ "$1" != --update ] && [ -f "$GPLIST" ] && launchctl print-disabled "gui/$U" | grep -Eq '"com[.]lifeos[.]traffic-router[.]guard" => (true|disabled)'; then
  preserve_guard=1
fi
# прежние имена
launchctl bootout system/com.lifeos.ai-boot-lock 2>/dev/null || true
rm -f /Library/LaunchDaemons/com.lifeos.ai-boot-lock.plist /usr/local/libexec/lifeos-ai-boot-lock.py
launchctl bootout "gui/$U/com.lifeos.ai-vpn-guard" 2>/dev/null || true
rm -f "$UH/Library/LaunchAgents/com.lifeos.ai-vpn-guard.plist"

launchctl bootout system "$PLIST" 2>/dev/null || true
launchctl bootout "gui/$U" "$GPLIST" 2>/dev/null || true
if [ "$1" = "remove" ]; then
  pfctl -a "$ANCHOR" -F rules 2>/dev/null || true
  rm -f "$PLIST" "$BIN" "$GPLIST"
  echo "AI Traffic Router снят: правило для Anthropic убрано, ворота и сторож выключены."
  exit 0
fi

# сначала сторож: служба администратора при старте смотрит, работает ли он
# __HOME__ и __KIT__ в файлах комплекта — папка пользователя и папка самого комплекта
T() { /usr/bin/python3 -c 'import sys; print(open(sys.argv[1]).read().replace("__HOME__", sys.argv[2]).replace("__KIT__", sys.argv[3]), end="")' "$1" "$UH" "$SRC"; }
sudo -u "#$U" mkdir -p "$UH/Library/LaunchAgents" "$UH/Library/Logs"
T "$SRC/com.lifeos.traffic-router.guard.plist" | sudo -u "#$U" tee "$GPLIST" >/dev/null
if [ "$preserve_guard" = 1 ] || { [ "$1" = --update ] && [[ "$2" = ??0 ]]; }; then
  launchctl disable "gui/$U/com.lifeos.traffic-router.guard"
else
  launchctl enable "gui/$U/com.lifeos.traffic-router.guard"
  launchctl bootstrap "gui/$U" "$GPLIST"
fi

mkdir -p /usr/local/libexec "$DIR"
[ -f "$DIR/traffic-router.json" ] || echo '{"firewall": true, "boot_gate": true}' > "$DIR/traffic-router.json"
chown root:wheel "$DIR/traffic-router.json"; chmod 644 "$DIR/traffic-router.json"
T "$SRC/boot-lock.py" > "$BIN.new"
install -o root -g wheel -m 755 "$BIN.new" "$BIN"
rm -f "$BIN.new"
install -o root -g wheel -m 644 "$SRC/com.lifeos.traffic-router.boot-lock.plist" "$PLIST"
# Первая установка посреди дня — как перезапуск службы: ворота нужны только после загрузки Мака,
# днём закрывает сторож. Иначе установка закрыла бы Claude, из которого её запустили (Codex 11.12.2026).
# Файл от прошлой загрузки (снятие → перезагрузка → установка) — тоже первая установка в этой загрузке.
B=$(sysctl -n kern.boottime | sed -E 's/^\{ sec = ([0-9]+),.*/\1/')
if ! grep -qE "\"boot\": $B[,}]" "$DIR/traffic-router-status.json" 2>/dev/null; then
  echo "{\"boot\": $B, \"gate\": \"skipped\", \"gate_since\": \"$(date '+%Y-%m-%d %H:%M:%S')\"}" > "$DIR/traffic-router-status.json"
fi
sleep 2
launchctl bootstrap system "$PLIST"
sleep 3
if [ "$1" = --update ]; then
  # В старом файле статуса ещё несколько секунд может быть «всё работает».
  /usr/bin/python3 -I - "$DIR/traffic-router-status.json" "$2" <<'CHECK_SERVICE'
import json, re, subprocess, sys, time
from pathlib import Path

status, switches = Path(sys.argv[1]), sys.argv[2]
for _ in range(15):
    result = subprocess.run(["/bin/launchctl", "print", "system/com.lifeos.traffic-router.boot-lock"],
                            capture_output=True, text=True, timeout=3)
    pid = re.search(r"^ *pid = ([0-9]+)$", result.stdout.expandtabs(), re.M)
    try:
        info = json.loads(status.read_bytes())
    except (OSError, ValueError):
        info = {}
    if (pid and info.get("pid") == int(pid[1]) and time.time() - status.stat().st_mtime < 6
            and info.get("firewall") == (switches[0] == "1")
            and info.get("boot_gate") == (switches[1] == "1")):
        break
    time.sleep(1)
else:
    sys.exit("Не удалось подтвердить запуск новой службы защиты.")
CHECK_SERVICE
fi
if [ "$1" = --update ] && [[ "$2" = 0?? ]]; then exit 0; fi
echo "--- правило файрвола:"
pfctl -a "$ANCHOR" -sr 2>/dev/null
echo "--- журнал:"
tail -3 /Library/Logs/lifeos-traffic-router.log
tail -2 "$UH/Library/Logs/traffic-router-guard.log" 2>/dev/null || true
echo "--- проверка: запрос к Anthropic мимо Happ (через Wi-Fi) должен не пройти"
C() { curl -s -m 6 --noproxy '*' --resolve api.anthropic.com:443:160.79.104.10 -o /dev/null "$@" https://api.anthropic.com; }
# Проверка не прошла — установка не «готово» (Codex 11.12.2026): окно установки скажет об этом
# сетевая карта, на которой сейчас есть связь (Wi-Fi или кабель)
EN=""; for i in $(ifconfig -l); do case $i in en*) ifconfig "$i" | grep -q 'status: active' && { EN=$i; break; };; esac; done
if [ -z "$EN" ]; then echo "Не удалось проверить прямой выход: нет активной сетевой карты. Повтори через «Проверить обход»."
elif C --interface "$EN"; then echo "ПЛОХО: запрос к Anthropic прошёл мимо Happ через $EN — защита не работает"; exit 1
elif [ "$?" -eq 7 ]; then echo "Соединение мимо Happ ($EN) отклонено"
else echo "Не удалось проверить прямой выход через $EN. Повтори через «Проверить обход»."; fi
if C; then echo "хорошо: через Happ проходит"; else echo "ПЛОХО: через Happ не прошёл — включён ли Happ?"; exit 1; fi
# Claude Code и Codex ходят через прокси Happ, а не через TUN — проверить и его (Codex 11.12.2026)
if curl -s -m 6 -x http://127.0.0.1:10809 -o /dev/null https://api.anthropic.com; then echo "хорошо: прокси Happ 127.0.0.1:10809 пропускает"
else echo "ПЛОХО: прокси Happ 127.0.0.1:10809 не пропускает — Claude Code и Codex не выйдут в сеть. Включён ли в Happ прокси без пароля?"; exit 1; fi
