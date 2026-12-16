#!/usr/bin/python3
"""AI Traffic Router: состояние и выключатели для окна программы (Влад, 07.10.2026).

Окно AI Traffic Router.app зовёт этот файл и показывает его ответ (JSON):
  state.py list                      — всё состояние: Happ, службы, выключатели, нейросети,
                                       профиль браузеров, правила Happ, журнал
  state.py test                      — проверка обхода: запрос к Anthropic через каждую сетевую
                                       карту мимо Happ (должен не пройти) и через Happ (должен пройти)
  state.py set firewall|boot_gate on|off — выключатель службы администратора (спросит пароль)
  state.py guard on|off              — выключатель сторожа (без пароля)
  state.py stage-build <путь.dmg>    — принять сборку Antigravity без запуска
  state.py approve-build <код разрешения> — разрешить показанную сборку
Сам ничего не меняет без команды; читает файлы служб из scripts/traffic-router.
"""
import base64
import datetime
import json
import os
import plistlib
import re
import socket
import ssl
import stat
import subprocess
import sys
import time

HOME = os.path.expanduser("~")
UID = os.getuid()
DIR = "/Library/Application Support/LifeOS"
CONFIG = DIR + "/traffic-router.json"
STATUS = DIR + "/traffic-router-status.json"
BUILD_GATE = DIR + "/AntigravityGateTools/build-gate.pyz"
MANAGED_ANTIGRAVITY = DIR + "/AntigravityGate/current/Antigravity.app"
DAEMON_PLIST = "/Library/LaunchDaemons/com.lifeos.traffic-router.boot-lock.plist"
BOOT_LOCK_COPY = "/usr/local/libexec/lifeos-traffic-router-boot-lock.py"
OLD_DAEMON_PLIST = "/Library/LaunchDaemons/com.lifeos.ai-boot-lock.plist"
GUARD_LABEL = "com.lifeos.traffic-router.guard"
GUARD_PLIST = HOME + "/Library/LaunchAgents/" + GUARD_LABEL + ".plist"
GUARD_SCRIPT = "scripts/traffic-router/guard.py"
LOGS = ("/Library/Logs/lifeos-traffic-router.log", HOME + "/Library/Logs/traffic-router-guard.log")
ANCHOR = "com.apple/250.lifeos-ai-anthropic"
PROXY = ("127.0.0.1", 10809)
PROBE_HOST = "api.anthropic.com"
PROBE_IP = "160.79.104.10"
HAPP_ROUTING = HOME + "/Library/Preferences/Happ/routing.json"
STALE = 10

# что держит каждую программу и какие её сайты должны быть в профиле браузеров;
# DeepSeek ходит напрямую — решение Влада 07.10.2026
APPS = [
    ("Claude", ["Claude.app"], ["firewall", "boot_gate", "guard", "browser"], ["claude.ai", "claude.com"]),
    ("ChatGPT", ["ChatGPT.app"], ["boot_gate", "guard", "browser"], ["chatgpt.com", "openai.com"]),
    ("ChatGPT Atlas", ["ChatGPT Atlas.app"], ["boot_gate", "guard"], []),
    ("Gemini", ["Gemini.app"], ["boot_gate", "guard", "browser"], ["gemini.google.com"]),
    ("Antigravity", ["Antigravity.app"], ["boot_gate", "guard", "browser"], ["antigravity.google", "antigravity.google.com"]),
    ("Perplexity", ["Perplexity.app"], ["boot_gate", "guard", "browser"], ["perplexity.ai"]),
    ("Grok", ["Grok.app"], ["boot_gate", "guard", "browser"], ["grok.com"]),
    ("Copilot", ["Copilot.app", "Microsoft Copilot.app"], ["boot_gate", "guard", "browser"], ["copilot.microsoft.com"]),
    ("ElevenLabs", ["ElevenLabs.app", "ElevenReader.app"], ["firewall_api", "boot_gate", "guard", "browser"],
     ["elevenlabs.io", "elevenreader.io", "11.ai"]),
    ("Codex: управление Маком", [HOME + "/.codex/computer-use"], ["boot_gate", "guard"], []),
    ("DeepSeek", ["DeepSeek.app"], [], []),
]
PROTECTION = {
    "firewall": "файрвол",
    "firewall_api": "файрвол (скрипты по API)",
    "boot_gate": "ворота при загрузке",
    "guard": "сторож",
    "browser": "сайт в браузерах",
}

BROWSERS = [
    ("Google Chrome", "com.google.Chrome"),
    ("Chrome Canary", "com.google.Chrome.canary"),
    ("Brave", "com.brave.Browser"),
]
# Brave оставлен без профиля намеренно: в нём можно держать свой VPN-плагин
NO_PROFILE = {"com.brave.Browser": "без профиля (так задумано)"}

TAGS = {
    "geosite:private": "локальная сеть (роутер, принтер)",
    "geosite:category-ru": "российские сайты",
    "geosite:whitelist": "белый список российских сервисов",
    "geosite:microsoft": "Microsoft",
    "geosite:apple": "Apple (App Store, iCloud)",
    "geosite:epicgames": "Epic Games",
    "geosite:riot": "Riot Games",
    "geosite:escapefromtarkov": "Escape from Tarkov",
    "geosite:steam": "Steam",
    "geosite:twitch": "Twitch",
    "geosite:pinterest": "Pinterest",
    "geosite:faceit": "FACEIT",
    "geosite:google-play": "Google Play",
    "geosite:github": "GitHub",
    "geosite:twitch-ads": "реклама Twitch",
    "geosite:youtube": "YouTube",
    "geosite:telegram": "Telegram",
    "geosite:win-spy": "слежка Windows",
    "geosite:torrent": "торрент-трекеры",
    "geosite:category-ads": "реклама",
    "geoip:private": "локальные адреса",
    "geoip:direct": "российские IP-адреса",
}


def now():
    return datetime.datetime.now().strftime("%H:%M:%S")


def run(*cmd, timeout=10):
    try:
        return subprocess.run(cmd, capture_output=True, text=True, timeout=timeout)
    except subprocess.TimeoutExpired:
        return subprocess.CompletedProcess(cmd, 124, "", "timeout")


def read_json(path, default):
    try:
        return json.load(open(path))
    except (OSError, ValueError):
        return default


def config():
    c = {"firewall": True, "boot_gate": True}
    c.update(read_json(CONFIG, {}))
    return c


# ---------- Happ ----------

def ifaces_with_ipv4():
    out, cur, res = run("/sbin/ifconfig").stdout, None, {}
    for line in out.splitlines():
        if line and not line[0].isspace():
            cur = line.split(":", 1)[0]
        elif line.strip().startswith("inet ") and cur:
            res.setdefault(cur, line.split()[1])
    return res


def default_route():
    try:
        s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
        s.connect(("1.1.1.1", 53))
        ip = s.getsockname()[0]
        s.close()
    except OSError:
        return None, None
    for iface, addr in ifaces_with_ipv4().items():
        if addr == ip:
            return iface, ip
    return "?", ip


def probe(proxy=None):
    """Связь через внутренний вход Happ для программ (12.11.2026): 'ok'; 'auth' — Happ требует
    пароль (ответ 407); 'noanswer' — вход не отвечает; 'tls' — шифрованное соединение не прошло.
    Та же проверка, что в guard.py: окно лежит отдельно от папки проекта и его не импортирует."""
    try:
        raw = socket.create_connection(proxy or PROXY, timeout=3)
        raw.settimeout(4)
    except OSError:
        return "noanswer"
    try:
        raw.sendall(f"CONNECT {PROBE_HOST}:443 HTTP/1.1\r\nHost: {PROBE_HOST}:443\r\n\r\n".encode())
        # весь ответ входа до пустой строки, но не дольше 4 с в сумме: иначе остаток
        # заголовков попадёт в шифрованное соединение, а медленный ответ задержит цикл
        buf, deadline = b"", time.monotonic() + 4
        while b"\r\n\r\n" not in buf and len(buf) < 8192:
            left = deadline - time.monotonic()
            if left <= 0:
                break
            raw.settimeout(left)
            chunk = raw.recv(1024)
            if not chunk:
                break
            buf += chunk
        raw.settimeout(4)
        first = buf.split(b"\r\n", 1)[0]
        if b" 200" in first and b"\r\n\r\n" not in buf:
            first = b""   # заголовки не дочитаны — считаем, что вход не ответил как надо
    except OSError:
        raw.close()
        return "noanswer"
    if b" 407" in first:
        raw.close()
        return "auth"
    if b" 200" not in first:
        raw.close()
        return "noanswer"
    try:
        ssl.create_default_context().wrap_socket(raw, server_hostname=PROBE_HOST).close()
        return "ok"
    except (OSError, ssl.SSLError):
        raw.close()
        return "tls"


def proxy_ok():
    return probe() == "ok"


PROBE_NOTE = {
    "ok": "Anthropic отвечает",
    "auth": "Happ требует пароль",
    "noanswer": "внутренний вход Happ для программ не отвечает",
    "tls": "шифрованное соединение до Anthropic не прошло",
}
def auth_status():
    """Строка окна «Пароль Happ для программ»: что стоит в настройках сейчас и
    когда сторож последний раз возвращал режим без пароля (по его журналу)."""
    r = run("/usr/bin/defaults", "read", "com.happ", "Preferences.ProxyAuth.httpAuthMode")
    mode = r.stdout.strip() if r.returncode == 0 else ""
    events = []
    try:
        tail = run("/usr/bin/tail", "-n", "3000", LOGS[1]).stdout.splitlines()
    except OSError:
        tail = []
    for l in tail:
        if "Happ включил пароль для программ" in l:
            events.append({"time": l[:16], "text": l[20:]})
    last = events[-1]["time"] if events else ""
    if mode == "disable":
        text = "выключен, держит сторож" + (f"; последний раз Happ включал его {last[8:10]}.{last[5:7]} в {last[11:16]}" if last else "")
    else:
        text = "Happ включил пароль — сторож вернёт за секунду, если работает"
    return {"mode": mode, "ok": mode == "disable", "text": text, "count": len(events), "events": events[-5:]}


AUTH_TEXT = ("Happ требует пароль для программ. Настройку я вернул, заработает после перезапуска Happ — "
             "перезапусти его, когда будешь не на созвоне.")
AUTH_NO_GUARD = ("Happ требует пароль для программ. В настройках пароль уже выключен — заработает после "
                 "перезапуска Happ, перезапусти его, когда будешь не на созвоне. Сторож сейчас не работает.")
AUTH_STUCK = ("Happ требует пароль для программ, а вернуть настройку не вышло: сторож не работает "
              "или запись не прошла. Перезапуск Happ сейчас не поможет.")


def happ_routing():
    """Активный профиль маршрутов Happ: подписка из настроек → выбранный профиль."""
    d = read_json(HAPP_ROUTING, {})
    last = run("/usr/bin/defaults", "read", "com.happ", "Preferences.lastSubscription").stdout.strip()
    subs = d.get("subConfigs") or []
    sub = next((s for s in subs if str(s.get("subscriptionId")) == last), None) \
        or next((s for s in subs if s.get("enabled") and s.get("selectedProfile")), None) \
        or (subs[0] if subs else {})
    name = sub.get("selectedProfile") or d.get("activeRoutingName") or ""
    sid = sub.get("subscriptionId")
    for r in d.get("routings") or []:
        if r.get("name") == name and (sid is None or r.get("subscriptionId") == sid):
            return r
    for r in d.get("routings") or []:
        if r.get("name") == name:
            return r
    return None


def tag_items(tags):
    return [{"tag": t, "text": TAGS.get(t, t.split(":", 1)[-1])} for t in tags]


def routes():
    r = happ_routing()
    if not r:
        return {"profile": "", "found": False, "groups": []}
    groups = [
        {"id": "proxy", "title": "Всегда через VPN", "items": tag_items(r.get("proxySites", []) + r.get("proxyIp", []))},
        {"id": "direct", "title": "Напрямую, мимо VPN", "items": tag_items(r.get("directSites", []) + r.get("directIp", []))},
        {"id": "block", "title": "Заблокировано", "items": tag_items(r.get("blockSites", []) + r.get("blockIp", []))},
    ]
    hosts = r.get("dnsHosts") or {}
    if hosts:
        groups.append({"id": "hosts", "title": "Свои адреса сайтов",
                       "items": [{"tag": h, "text": f"{h} → {ip}"} for h, ip in hosts.items()]})
    return {
        "profile": r.get("name", ""),
        "found": True,
        "rest": "Всё остальное — через VPN" if r.get("globalProxy") else "Всё остальное — напрямую",
        "updated": r.get("lastGeoSiteString", ""),
        "groups": [g for g in groups if g["items"]],
    }


# ---------- службы ----------

def ps():
    return run("/bin/ps", "-axo", "command=").stdout


def guard_state(procs):
    off = run("/bin/launchctl", "print-disabled", f"gui/{UID}").stdout
    disabled = f'"{GUARD_LABEL}" => disabled' in off or f'"{GUARD_LABEL}" => true' in off
    return {
        "installed": os.path.exists(GUARD_PLIST),
        "enabled": os.path.exists(GUARD_PLIST) and not disabled,
        "running": GUARD_SCRIPT in procs,
    }


def service_state():
    st = read_json(STATUS, None)
    age = None
    if st and st.get("updated"):
        try:
            age = (datetime.datetime.now() - datetime.datetime.strptime(st["updated"], "%Y-%m-%d %H:%M:%S")).total_seconds()
        except ValueError:
            pass
    return {
        "installed": os.path.exists(DAEMON_PLIST),
        "old_installed": os.path.exists(OLD_DAEMON_PLIST),
        "running": age is not None and age <= STALE,
        "age": int(age) if age is not None else None,
        "gate": (st or {}).get("gate", ""),
        "gate_since": (st or {}).get("gate_since") or "",
        "pf_enabled": bool((st or {}).get("pf_enabled")),
        "rule": (st or {}).get("rule", ""),
        "anchor_called": (st or {}).get("anchor_called", True),  # прежняя служба поле не пишет
        "ifaces": (st or {}).get("ifaces", []),
        "eleven": (st or {}).get("eleven", []),
        "tables": (st or {}).get("tables"),   # None — служба старше 08.10, таблиц не пишет
    }


GATE_TEXT = {
    "closed": "закрыты: ждут, пока Happ подключится",
    "open": "открылись после подключения Happ",
    "skipped": "не понадобились: служба перезапущена при работающем Happ",
    "off": "выключены",
}


def app_rows(procs, cfg, guard, svc, browser, approval=None):
    rows = []
    on = {"firewall": cfg["firewall"] and svc["running"] and rule_ok(svc),
          "boot_gate": cfg["boot_gate"] and svc["running"],
          "guard": guard["running"],
          "firewall_api": cfg["firewall"] and svc["running"] and eleven_ok(svc)}
    gate_on = on["boot_gate"]
    try:
        gate_code = open(BOOT_LOCK_COPY).read()
    except OSError:
        gate_code = ""
    profile = set(browser["domains"])
    for name, bundles, prot, sites in APPS:
        paths = [b if b.startswith("/") else "/Applications/" + b for b in bundles]
        if name == "Antigravity":
            paths.append(MANAGED_ANTIGRAVITY)
        installed = any(os.path.exists(p) for p in paths)
        if name == "Antigravity" and approval and approval["state"] in ("pending", "approved"):
            installed = True
        running = any(p.rstrip("/") + "/" in procs for p in paths)
        # сайт в браузерах держит профиль: все сайты программы есть в установленном профиле
        on["browser"] = bool(sites) and set(sites) <= profile
        # ворота знают только программы из установленной копии службы, а не из папки проекта
        on["boot_gate"] = gate_on and any(p.rstrip("/") + "/" in gate_code for p in paths)
        rows.append({
            "name": name,
            "installed": installed,
            "running": running,
            "direct": not prot,
            "protections": [{"id": p, "title": PROTECTION[p], "on": on[p]} for p in prot],
        })
    return rows


def browser_state():
    res, domains = [], []
    for title, bid in BROWSERS:
        p = f"/Library/Managed Preferences/{bid}.plist"
        try:
            d = plistlib.load(open(p, "rb"))
        except (OSError, plistlib.InvalidFileException):
            d = {}
        url = (d.get("ProxySettings") or {}).get("ProxyPacUrl", "")
        app = {"com.google.Chrome": "Google Chrome", "com.google.Chrome.canary": "Google Chrome Canary",
               "com.brave.Browser": "Brave Browser"}[bid]
        res.append({"name": title, "profile": bool(url), "installed": os.path.exists(f"/Applications/{app}.app"),
                    "note": "" if url else NO_PROFILE.get(bid, "")})
        if url and not domains and "base64," in url:
            pac = base64.b64decode(url.split("base64,", 1)[1]).decode("utf-8", "replace")
            m = re.search(r"var d = \[(.*?)\];", pac, re.S)
            if m:
                domains = re.findall(r'"([^"]+)"', m.group(1))
    return {"browsers": res, "domains": domains}


def journal(n=60):
    lines = []
    for path, who in zip(LOGS, ("служба", "сторож")):
        try:
            tail = run("/usr/bin/tail", "-n", str(n), path).stdout.splitlines()
        except OSError:
            tail = []
        for l in tail:
            if re.match(r"\d{4}-\d\d-\d\d \d\d:\d\d:\d\d ", l):
                lines.append({"time": l[:19], "who": who, "text": l[20:]})
    lines.sort(key=lambda x: x["time"], reverse=True)
    return lines[:n]


def eleven_ok(svc):
    """Адреса ElevenLabs, которые служба нашла в DNS, все стоят в правиле блокировки."""
    if not svc["eleven"]:
        return False
    if svc.get("tables") is not None:
        return "to <lifeos_eleven>" in svc["rule"] and set(svc["eleven"]) <= set(svc["tables"].get("lifeos_eleven", []))
    return all(re.search(r"to %s(\s|$)" % re.escape(ip), svc["rule"]) for ip in svc["eleven"])


def rule_ok(svc):
    """Правило стоит по-настоящему: pf включён, обе сети Anthropic в правиле блокировки."""
    lines = [l for l in svc["rule"].splitlines() if l.strip()]
    blocking = all(l.startswith("block ") and " out " in l and " proto " not in l and " port " not in l
                   for l in lines)
    if svc.get("tables") is not None:
        nets = {"160.79.104.0/23", "2607:6bc0::/48"} <= set(svc["tables"].get("lifeos_anthropic", []))
        anthropic = nets and any("to <lifeos_anthropic>" in l for l in lines)
    else:
        anthropic = any("to 160.79.104.0/23" in l for l in lines) and any("to 2607:6bc0::/48" in l for l in lines)
    return svc["pf_enabled"] and svc["anchor_called"] and bool(lines) and blocking and anthropic


def overall(svc, cfg, guard, happ_up, reason="ok", mode="disable"):
    """reason — итог probe(); mode — режим пароля в настройках Happ. Пароль на входе Happ
    важнее всего остального: нейросети без связи, хотя VPN включён. «Настройку я вернул» —
    только когда сторож работает и в настройках уже стоит режим без пароля."""
    if happ_up and reason == "auth":
        if mode != "disable":
            return "bad", AUTH_STUCK
        return "bad", AUTH_TEXT if guard.get("running") else AUTH_NO_GUARD
    if svc["old_installed"] and not svc["installed"]:
        return "bad", "Стоит прежняя версия защиты. Нужна установка AI Traffic Router."
    if not svc["installed"]:
        return "bad", "AI Traffic Router не установлен."
    if not svc["running"]:
        return "bad", "Служба AI Traffic Router не отвечает: правило для Anthropic может не стоять."
    off = [t for k, t in (("firewall", "файрвол"), ("boot_gate", "ворота")) if not cfg[k]]
    if not guard["running"]:
        off.append("сторож")
    if cfg["firewall"] and not rule_ok(svc):
        return "bad", "Файрвол включён, но правило для Anthropic не действует (pf выключен или правило неполное)."
    if off:
        return "warn", "Выключено: " + ", ".join(off) + "."
    if not happ_up:
        return "warn", "Happ выключен: нейросети не откроются, пока он не подключится."
    if reason == "noanswer":
        return "warn", "Happ включён, но внутренний вход Happ для программ не отвечает: нейросети могут остаться без связи."
    if reason == "tls":
        return "warn", "Happ включён, но шифрованное соединение до Anthropic через него не прошло."
    return "ok", "Всё работает: нейросети ходят только через Happ."


def gate_installed():
    path = BUILD_GATE
    try:
        while path != "/":
            mode = os.lstat(path)
            right_type = stat.S_ISREG(mode.st_mode) if path == BUILD_GATE else stat.S_ISDIR(mode.st_mode)
            if not right_type or mode.st_uid != 0 or mode.st_mode & 0o022:
                return False
            if os.geteuid() != 0 and os.access(path, os.W_OK):
                return False
            path = os.path.dirname(path)
    except OSError:
        return False
    return True


def build_status():
    unavailable = {"state": "unavailable", "detail": "Управление сборками недоступно."}
    if not os.path.lexists(BUILD_GATE):
        return None  # одобрение сборок Antigravity не ставили — строки о нём нет
    if not gate_installed():
        return unavailable
    result = run("/usr/bin/python3", "-I", BUILD_GATE, "status", timeout=15)
    try:
        status = json.loads(result.stdout)
        if result.returncode or not isinstance(status, dict) or not isinstance(status.get("detail"), str):
            return unavailable
        if status.get("state") == "unmanaged":
            return {"state": "unavailable", "detail": "Управление обновлениями Antigravity ещё не настроено."}
        if status.get("state") == "error":
            return {"state": "unavailable", "detail": status["detail"] or unavailable["detail"]}
        if status.get("state") not in ("pending", "approved", "empty", "unavailable"):
            return unavailable
        if not status["detail"].strip():
            status["detail"] = {
                "pending": "Запуск этой сборки закрыт до твоего подтверждения.",
                "approved": "Ты разрешил запуск этой сборки.",
                "empty": "Импортируй установочный образ Antigravity.",
                "unavailable": unavailable["detail"],
            }[status["state"]]
        return status
    except ValueError:
        return unavailable


def cmd_list():
    procs = ps()
    browser = browser_state()
    cfg = config()
    svc = service_state()
    guard = guard_state(procs)
    iface, addr = default_route()
    happ_up = bool(iface and iface.startswith("utun"))
    reason = probe()
    pok = reason == "ok"
    auth = auth_status()
    level, text = overall(svc, cfg, guard, happ_up, reason, auth["mode"])
    # зелёный щит — только когда стоит и профиль браузеров, и правило ElevenLabs (Codex 11.12.2026)
    no_profile = [b["name"] for b in browser["browsers"] if b["installed"] and not b["profile"] and not b["note"]]
    if level == "ok" and no_profile:
        level, text = "warn", "Профиль браузеров не установлен: " + ", ".join(no_profile) + " ходят к нейросетям мимо Happ."
    elif level == "ok" and cfg["firewall"] and not eleven_ok(svc):
        level, text = "warn", "Адреса ElevenLabs ещё не найдены или не стоят в правиле файрвола."
    approval = build_status()
    if approval and approval["state"] == "unavailable" and level == "ok":
        level, text = "warn", "Статус защиты сборки Antigravity недоступен."
    r = routes()
    switches = [
        {"id": "firewall", "title": "Файрвол: Anthropic только через Happ",
         "detail": "Claude, claude.ai и api.anthropic.com не получают ни одного пакета мимо VPN. "
                   "Выключить — Claude начнёт ходить напрямую, если Happ отключится.",
         "on": cfg["firewall"], "admin": True, "available": svc["installed"]},
        {"id": "boot_gate", "title": "Ворота при загрузке Мака",
         "detail": "После перезагрузки Claude, ChatGPT, Gemini, Antigravity, Perplexity, Grok, Copilot и ElevenLabs закрываются, "
                   "пока Happ не подключится; обратно их открываешь ты сам. Сейчас ворота " + GATE_TEXT.get(svc["gate"], "в неизвестном состоянии")
                   + (f" ({svc['gate_since'][11:16]})" if svc["gate_since"] else "") + ".",
         "on": cfg["boot_gate"], "admin": True, "available": svc["installed"]},
        {"id": "guard", "title": "Сторож",
         "detail": "Днём закрывает Claude, ChatGPT и другие нейросети, если Happ выключился, "
                   "и не даёт открыть их, пока связь не вернётся.",
         "on": guard["enabled"], "admin": False, "available": guard["installed"]},
    ]
    out = {
        "generated": now(),
        "level": level,
        "summary": text,
        "happ": {
            "up": happ_up,
            "iface": iface or "",
            "address": addr or "",
            "proxy": pok,
            "proxy_reason": reason,
            "proxy_note": PROBE_NOTE[reason],
            "auth": auth,
            "profile": r.get("profile", ""),
            "rest": r.get("rest", ""),
        },
        "service": {**svc, "guard_running": guard["running"]},
        "switches": switches,
        "apps": app_rows(procs, cfg, guard, svc, browser, approval),
        "build_approval": approval,
        "browser": browser,
        "routes": r,
        "journal": journal(),
    }
    print(json.dumps(out, ensure_ascii=False))


# ---------- действия ----------

def answer(ok, message, **kw):
    print(json.dumps({"ok": ok, "message": message, **kw}, ensure_ascii=False))


def cmd_build(action, value):
    if action == "stage":
        if not os.path.isabs(value) or not value.lower().endswith(".dmg"):
            return answer(False, "Выбери файл установщика Antigravity (.dmg).")
    elif action != "approve" or not re.fullmatch(r"[0-9a-f]{64}", value):
        return answer(False, "Не удалось распознать код разрешения этой сборки.")
    if not gate_installed():
        return answer(False, "Системная служба управления сборками недоступна.")
    # Имена файлов остаются аргументами, в том числе при пробелах и кавычках.
    script = '''
on run argv
    set invocation to "/usr/bin/python3 -I " & quoted form of (item 1 of argv) & " " & quoted form of (item 2 of argv) & " " & quoted form of (item 3 of argv)
    try
        -- В приложении сохраняются и JSON службы, и отдельный код её завершения.
        return do shell script (invocation & " 2>&1; result=$?; /bin/echo; /bin/echo $result") with administrator privileges with prompt "AI Traffic Router: управление сборкой Antigravity."
    on error reason number code
        if code is -128 then return "traffic-router-cancelled"
        error reason number code
    end try
end run'''
    result = run("/usr/bin/osascript", "-e", script, BUILD_GATE, action, value, timeout=900)
    if result.stdout.strip() == "traffic-router-cancelled":
        return answer(False, "Ты отменил действие в окне macOS.")
    if result.returncode:
        return answer(False, "Не удалось получить ответ от системной службы управления сборками.")
    output, _, code = result.stdout.strip().rpartition("\n")
    try:
        response = json.loads(output)
        if isinstance(response, dict) and isinstance(response.get("ok"), bool) and isinstance(response.get("message"), str):
            if not response["ok"] or code == "0":
                return answer(response["ok"], response["message"])
    except ValueError:
        pass
    answer(False, "Не удалось получить результат. Обнови состояние сборки.")


ELEVEN_PROBE = "api.elevenlabs.io"


def curl(*extra, host=PROBE_HOST, ip=PROBE_IP):
    """passed — сервер ответил; blocked — соединение отбито (код curl 7: правило «block return» шлёт отказ);
    error — что-то другое (тайм-аут, нет сетевой карты, сбой curl): ни блок, ни проход не доказан."""
    pin = ["--resolve", f"{host}:443:{ip}"] if ip else []
    r = run("/usr/bin/curl", "-s", "-m", "6", "--noproxy", "*", "-o", "/dev/null", "-w", "%{http_code}",
            *pin, *extra, f"https://{host}", timeout=10)
    if r.stdout not in ("", "000"):
        return "passed", r.returncode
    return ("blocked" if r.returncode == 7 else "error"), r.returncode


def cmd_test():
    rows = []
    # ElevenLabs — адрес из DNS, как его получит скрипт; Anthropic — закреплённый адрес из его сети
    for who, host, ip in (("Anthropic", PROBE_HOST, PROBE_IP), ("ElevenLabs", ELEVEN_PROBE, None)):
        start = len(rows)
        for iface, addr in sorted(ifaces_with_ipv4().items()):
            if iface == "lo0" or iface.startswith("utun") or addr.startswith("169.254."):
                continue
            res, code = curl("--interface", iface, host=host, ip=ip)
            title = f"{who} мимо Happ через {iface} ({addr})"
            if res == "error":
                title += f" — проверить не удалось (код curl {code})"
            rows.append({"title": title, "expect": "не пройти",
                         "passed": res == "passed", "good": res == "blocked"})
        if len(rows) == start:
            rows.append({"title": f"{who} — нет сетевой карты с IPv4 для прямой проверки",
                         "expect": "не пройти", "passed": False, "good": False})
        res, code = curl(host=host, ip=ip)
        title = f"{who} через Happ" + (f" — проверить не удалось (код curl {code})" if res == "error" else "")
        rows.append({"title": title, "expect": "пройти", "passed": res == "passed", "good": res == "passed"})
    good = all(r["good"] for r in rows)
    answer(good, "Пробы прошли на указанных сетевых картах. Для Anthropic проверен только IPv4." if good
           else "Есть расхождение — смотри строки с красной меткой.", rows=rows)


def cmd_set(key, val):
    if key not in ("firewall", "boot_gate") or val not in ("on", "off"):
        return answer(False, "Неизвестный выключатель")
    cfg = config()
    cfg[key] = val == "on"
    blob = base64.b64encode(json.dumps(cfg).encode()).decode()
    sh = (f"mkdir -p '{DIR}' && echo {blob} | /usr/bin/base64 -D > '{CONFIG}.tmp' && "
          f"chmod 644 '{CONFIG}.tmp' && mv '{CONFIG}.tmp' '{CONFIG}'")
    apple = 'do shell script "%s" with administrator privileges' % sh.replace("\\", "\\\\").replace('"', '\\"')
    r = run("/usr/bin/osascript", "-e", apple, timeout=120)
    if r.returncode:
        return answer(False, "Не изменил: пароль не введён или отменён")
    msg = {("firewall", "on"): "Файрвол включён", ("firewall", "off"): "Файрвол выключен",
           ("boot_gate", "on"): "Ворота при загрузке включены", ("boot_gate", "off"): "Ворота при загрузке выключены"}
    answer(True, msg[(key, val)] + ". Служба применит за 2 секунды.")


def cmd_guard(val):
    target = f"gui/{UID}/{GUARD_LABEL}"
    if val == "on":
        run("/bin/launchctl", "enable", target)
        r = run("/bin/launchctl", "bootstrap", f"gui/{UID}", GUARD_PLIST)
        ok = r.returncode == 0 or "already" in r.stderr.lower() or r.returncode == 37
        return answer(ok, "Сторож включён." if ok else "Сторож не запустился: " + r.stderr.strip()[-200:])
    run("/bin/launchctl", "bootout", target)
    run("/bin/launchctl", "disable", target)
    answer(True, "Сторож выключен. Включится снова, только когда включишь его здесь.")


def main():
    a = sys.argv[1:] or ["list"]
    if a[0] == "list":
        cmd_list()
    elif a[0] == "test":
        cmd_test()
    elif a[0] == "set" and len(a) == 3:
        cmd_set(a[1], a[2])
    elif a[0] == "guard" and len(a) == 2:
        cmd_guard(a[1])
    elif a[0] in ("stage-build", "approve-build") and len(a) == 2:
        cmd_build(a[0].split("-")[0], a[1])
    else:
        answer(False, "Неизвестная команда: " + " ".join(a))


if __name__ == "__main__":
    main()
