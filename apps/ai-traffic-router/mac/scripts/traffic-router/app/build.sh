#!/bin/bash
# Собирает «AI Traffic Router.app» в ~/Applications: окно защиты «нейросети только
# через Happ» — выключатели, состояние, правила, журнал (Влад, 07.10.2026) — и щит
# в строке меню, который поднимается при входе в систему.
# Нужны только CommandLineTools (swiftc, iconutil, sips, codesign); Xcode не нужен.
set -euo pipefail

here="$(cd "$(dirname "$0")" && pwd)"
app="$HOME/Applications/AI Traffic Router.app"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT

swiftc -parse-as-library -swift-version 5 -O -target $(uname -m)-apple-macos15.0 \
  -module-name TrafficRouter "$here/traffic-router-app.swift" -o "$work/TrafficRouter"

swiftc -O -module-name MakeIcon "$here/make-icon.swift" -o "$work/make-icon"
"$work/make-icon" "$work/icon.png" branch
mkdir "$work/AppIcon.iconset"
for s in 16 32 128 256 512; do
  sips -z "$s" "$s" "$work/icon.png" --out "$work/AppIcon.iconset/icon_${s}x${s}.png" >/dev/null
  d=$((s * 2))
  sips -z "$d" "$d" "$work/icon.png" --out "$work/AppIcon.iconset/icon_${s}x${s}@2x.png" >/dev/null
done
iconutil -c icns "$work/AppIcon.iconset" -o "$work/AppIcon.icns"

if [ "${1:-}" = --stage ]; then
  app="${2:?Не задана папка для пробной сборки}"
  mkdir "$app"
elif [ "$#" -eq 0 ]; then
  pkill -x TrafficRouter 2>/dev/null || true
  rm -rf "$app"
else
  exit 2
fi
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
cp "$work/TrafficRouter" "$app/Contents/MacOS/TrafficRouter"
cp "$here/state.py" "$app/Contents/Resources/state.py"
cp "$work/AppIcon.icns" "$app/Contents/Resources/AppIcon.icns"

/usr/bin/python3 - "$app/Contents/Info.plist" <<'PY'
import plistlib, sys, time
plistlib.dump({
    "CFBundleName": "AI Traffic Router",
    "CFBundleDisplayName": "AI Traffic Router",
    "CFBundleIdentifier": "local.ai-traffic-router",
    "CFBundleExecutable": "TrafficRouter",
    "CFBundleIconFile": "AppIcon",
    "CFBundlePackageType": "APPL",
    "CFBundleShortVersionString": "1.1.0",
    "CFBundleVersion": time.strftime("%Y%m%d%H%M"),
    "LSMinimumSystemVersion": "15.0",
    "LSUIElement": True,
    "LSApplicationCategoryType": "public.app-category.utilities",
    "NSHighResolutionCapable": True,
}, open(sys.argv[1], "wb"))
PY

/usr/bin/codesign --force --deep -s - "$app"
if [ "${1:-}" = --stage ]; then exit 0; fi
/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -f "$app"

# Щит в строке меню при входе в систему: служба пользователя, пароль не нужен.
plist="$HOME/Library/LaunchAgents/com.lifeos.traffic-router.menubar.plist"
mkdir -p "$HOME/Library/LaunchAgents"
/usr/bin/python3 -c 'import sys; print(open(sys.argv[1]).read().replace("__HOME__", sys.argv[2]), end="")' "$here/../com.lifeos.traffic-router.menubar.plist" "$HOME" > "$plist"
launchctl bootout "gui/$(id -u)" "$plist" 2>/dev/null || true
launchctl bootstrap "gui/$(id -u)" "$plist"
echo "$app"
