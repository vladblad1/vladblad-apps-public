#!/usr/bin/python3
"""AI Traffic Router, часть с правами администратора: работает с загрузки Мака.

Решение Влада 07.10.2026 после случая: при перезагрузке macOS открыла Claude
раньше, чем включился Happ, а сторож guard.py (служба пользователя) стартует
только после входа — последним. Разбор —, дыра 2.

Две работы, каждая со своим выключателем в программе AI Traffic Router
(настройки — CONFIG, меняются только с паролем администратора):
1. firewall — файрвол macOS (pf) не выпускает к сети Anthropic (160.79.104.0/23,
   2607:6bc0::/48 — claude.ai, api.anthropic.com, claude.com) ни одного пакета
   мимо туннеля Happ. Правило запрещает выход к этим адресам через все сетевые
   карты, кроме utun (туннели) и lo0; список карт перечитывается раз в 2 с,
   новую карту (модем, телефон по проводу) правило накрывает за 2 с.
   Пропало правило (кто-то перезагрузил pf) — возвращает.
   С 07.10.2026 так же закрыт ElevenLabs (Влад: «сайт в браузере и скрипт может
   обращаться к ним по апи»): у него своих сетей нет, адреса — у Google Cloud,
   поэтому служба спрашивает DNS про ELEVEN_HOSTS раз в 10 минут в отдельном потоке
   и ставит найденные адреса вторым правилом.
2. boot_gate — ворота при загрузке: с загрузки Мака до первого подтверждения связи через
   Happ (STABLE секунд подряд и CONFIRM_OK проверок прокси) закрывает приложения
   Claude (с его сессиями Claude Code), ChatGPT, ChatGPT Atlas, Gemini, Perplexity,
   Grok, Copilot, ElevenLabs и Codex Computer Use,
   как только они появились, — проверка 10 раз в секунду. Ворота не открываются
   раньше, чем Влад вошёл в систему LOGIN_GRACE секунд назад и сторож guard.py
   работает (если сторож не выключен): macOS открывает прежние окна сразу после входа.
   Обратно их не открывает: Влад откроет сам. Claude добавлен 07.10.2026 по слову Влада:
   «он тоже не должен автоматически загружаться… я его сам должен руками запускать».
   После ворот работу берёт guard.py.

Состояние раз в 2 с пишется в STATUS — его читает программа AI Traffic Router.

Ставит Влад: двойной щелчок по scripts/traffic-router/install.command (копия скрипта
лежит в /usr/local/libexec, чтобы файл, который запускается от администратора,
нельзя было подменить без пароля).

  boot-lock.py           — работать (так запускает launchd)
  boot-lock.py --check   — показать состояние без изменений
"""
import datetime
import json
import os
import re
import signal
import socket
import ssl
import subprocess
import sys
import threading
import time

TARGETS = (
    "/Applications/Claude.app/",
    "__HOME__/Library/Application Support/Claude/claude-code/",
    "/Applications/ChatGPT.app/",
    "/Applications/ChatGPT Atlas.app/",
    "/Applications/Gemini.app/",
    "/Applications/Antigravity.app/",
    "/Library/Application Support/LifeOS/AntigravityGate/current/Antigravity.app/",
    "/Applications/Perplexity.app/",
    "/Applications/Grok.app/",
    "/Applications/Copilot.app/",
    "/Applications/Microsoft Copilot.app/",
    # ElevenLabs (Влад 07.10.2026): программа ElevenLabs и читалка ElevenReader
    "/Applications/ElevenLabs.app/",
    "/Applications/ElevenReader.app/",
    "__HOME__/.codex/computer-use/",
    "__HOME__/.codex/plugins/",
)
ANCHOR = "com.apple/250.lifeos-ai-anthropic"
ANTHROPIC = "{ 160.79.104.0/23, 2607:6bc0::/48 }"
ANTHROPIC_NETS = {"160.79.104.0/23", "2607:6bc0::/48"}
ELEVEN_HOSTS = ("api.elevenlabs.io", "api.us.elevenlabs.io", "api.eu.residency.elevenlabs.io",
                "api.in.residency.elevenlabs.io", "elevenlabs.io", "elevenreader.io", "11.ai")
ELEVEN_EVERY = 60    # с, как часто переспрашивать DNS
ELEVEN_KEEP = 30 * 86400  # с: адрес, которого DNS не давал месяц, из правила убирается
ELEVEN = []          # адреса ElevenLabs; пишет поток eleven_loop, читает pf_keep
LOG = "/Library/Logs/lifeos-traffic-router.log"
DIR = "/Library/Application Support/LifeOS"
CONFIG = DIR + "/traffic-router.json"
STATUS = DIR + "/traffic-router-status.json"
ELEVEN_SEEN = DIR + "/traffic-router-eleven-seen.json"
PROXY = ("127.0.0.1", 10809)
PROBE_HOST = "api.anthropic.com"
STABLE = 15
CONFIRM_OK = 3
GATE_TICK = 0.1
KEEP_TICK = 2.0
LOGIN_GRACE = 30
GUARD = "scripts/traffic-router/guard.py"
GUARD_LABEL = "com.lifeos.traffic-router.guard"
GUARD_PLIST = "__HOME__/Library/LaunchAgents/" + GUARD_LABEL + ".plist"

status = {"gate": "closed", "gate_since": None}


def now():
    return datetime.datetime.now().strftime("%Y-%m-%d %H:%M:%S")


def log(msg):
    with open(LOG, "a") as f:
        f.write(now() + " " + msg + "\n")


def run(*cmd, inp=None):
    try:
        return subprocess.run(cmd, input=inp, capture_output=True, text=True, timeout=15)
    except subprocess.TimeoutExpired:
        return subprocess.CompletedProcess(cmd, 124, "", "timeout")


def config():
    c = {"firewall": True, "boot_gate": True}
    try:
        c.update(json.load(open(CONFIG)))
    except (OSError, ValueError):
        pass
    return c


def write_status(**kw):
    status.update(kw, updated=now(), pid=os.getpid())
    tmp = STATUS + ".tmp"
    try:
        with open(tmp, "w") as f:
            json.dump(status, f, ensure_ascii=False)
        os.chmod(tmp, 0o644)
        os.replace(tmp, STATUS)
    except OSError:
        pass


def vpn_state():
    try:
        s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
        s.connect(("1.1.1.1", 53))
        ip = s.getsockname()[0]
        s.close()
    except OSError:
        return "offline"
    cur = None
    for line in run("/sbin/ifconfig").stdout.splitlines():
        if line and not line[0].isspace():
            cur = line.split(":", 1)[0]
        elif line.strip().startswith(f"inet {ip} "):
            return "up" if cur.startswith("utun") else "down"
    return "down"


def proxy_ok():
    try:
        raw = socket.create_connection(PROXY, timeout=3)
        raw.sendall(f"CONNECT {PROBE_HOST}:443 HTTP/1.1\r\nHost: {PROBE_HOST}:443\r\n\r\n".encode())
        if b" 200" not in raw.recv(1024).split(b"\r\n", 1)[0]:
            raw.close()
            return False
        ssl.create_default_context().wrap_socket(raw, server_hostname=PROBE_HOST).close()
        return True
    except (OSError, ssl.SSLError):
        return False


def outer_ifaces():
    return [i for i in run("/sbin/ifconfig", "-l").stdout.split()
            if i != "lo0" and not i.startswith("utun")]


def eleven_resolve():
    found = set()
    for h in ELEVEN_HOSTS:
        try:
            found |= {ai[4][0] for ai in socket.getaddrinfo(h, 443, proto=socket.IPPROTO_TCP)}
        except OSError:
            pass
    # подменные адреса DNS туннеля (198.18.0.0/15) и местные в правило не брать
    return sorted(a for a in found if not re.match(r"(198\.1[89]\.|127\.|10\.|192\.168\.|::1$|fe80:)", a))


def eleven_seen_load():
    try:
        d = json.load(open(ELEVEN_SEEN))
        return {str(k): float(v) for k, v in d.items()}
    except (OSError, ValueError, AttributeError, TypeError):
        return {}


def eleven_seen_save(seen):
    tmp = ELEVEN_SEEN + ".tmp"
    try:
        with open(tmp, "w") as f:
            json.dump(seen, f)
        os.replace(tmp, ELEVEN_SEEN)
    except OSError:
        pass


def eleven_merge(seen, got, t):
    """DNS ElevenLabs отдаёт за раз часть адресов и меняет их (20.11.2026: в правиле пять,
    а скрипт получил шестой — 34.8.184.191 — и прошёл мимо Happ). Поэтому адреса копятся:
    в правиле все, что DNS давал за последний месяц, а не только последний ответ."""
    seen = dict(seen)
    for a in got:
        seen[a] = t
    return {a: ts for a, ts in seen.items() if t - ts <= ELEVEN_KEEP}


def eleven_loop():
    """DNS может думать секундами — отдельный поток, чтобы ворота не ждали."""
    global ELEVEN
    seen = eleven_seen_load()
    while True:
        try:
            got = eleven_resolve()
        except Exception as e:  # поток не должен умереть молча
            log(f"ElevenLabs: адреса не получены: {e}")
            got = []
        merged = eleven_merge(seen, got, time.time())
        if got or set(merged) != set(seen):
            eleven_seen_save(merged)
        seen = merged
        ELEVEN = sorted(seen)
        time.sleep(ELEVEN_EVERY if got else 30)


def rules(ifaces, eleven):
    """Адреса — в именованных таблицах: без них pfctl склеивает Anthropic и ElevenLabs
    в безымянную таблицу, и по тексту правила уже не понять, что Anthropic в нём есть (08.10.2026)."""
    on = "{ " + " ".join(ifaces) + " }"
    r = "table <lifeos_anthropic> const " + ANTHROPIC + "\n"
    if eleven:
        r += "table <lifeos_eleven> const { " + ", ".join(eleven) + " }\n"
    r += f"block return out quick on {on} from any to <lifeos_anthropic>\n"
    if eleven:
        r += f"block return out quick on {on} from any to <lifeos_eleven>\n"
    return r


def pf_tables():
    t = {}
    for name in ("lifeos_anthropic", "lifeos_eleven"):
        out = run("/sbin/pfctl", "-a", ANCHOR, "-t", name, "-T", "show").stdout
        t[name] = sorted(x.strip() for x in out.splitlines() if x.strip())
    return t


def pf_whole(loaded, tables, eleven):
    """В якоре стоит всё: правило с таблицей Anthropic и обе её сети, адреса ElevenLabs."""
    if "<lifeos_anthropic>" not in loaded or not ANTHROPIC_NETS <= set(tables["lifeos_anthropic"]):
        return False
    return not eleven or ("<lifeos_eleven>" in loaded and set(eleven) <= set(tables["lifeos_eleven"]))


def pf_keep(state):
    """Держит правило в якоре по выключателю firewall; state — словарь между вызовами."""
    want = config()["firewall"]
    loaded = run("/sbin/pfctl", "-a", ANCHOR, "-sr").stdout
    tables = pf_tables()
    if not want:
        if loaded.strip() or any(tables.values()):
            run("/sbin/pfctl", "-a", ANCHOR, "-F", "rules")
            run("/sbin/pfctl", "-a", ANCHOR, "-F", "Tables")
            log("pf: правило снято — файрвол выключен в AI Traffic Router")
        state["ifaces"] = None
        state["eleven"] = None
        loaded = ""
    else:
        ifaces = outer_ifaces()
        eleven = list(ELEVEN)
        whole = pf_whole(loaded, tables, eleven)
        if ifaces != state.get("ifaces") or eleven != state.get("eleven") or not whole:
            r = run("/sbin/pfctl", "-o", "none", "-a", ANCHOR, "-f", "-", inp=rules(ifaces, eleven))
            if r.returncode:
                log("pf: правило не встало: " + r.stderr.strip()[-300:])
            else:
                if state.get("ifaces") is None or not whole:
                    log(f"pf: правило стоит, карт {len(ifaces)}")
                if eleven != state.get("eleven"):
                    log(f"pf: адреса ElevenLabs в правиле: {', '.join(eleven) or 'нет'}")
                state["eleven"] = eleven
            state["ifaces"] = ifaces
            loaded = run("/sbin/pfctl", "-a", ANCHOR, "-sr").stdout
            tables = pf_tables()
        if "Status: Enabled" not in run("/sbin/pfctl", "-s", "info").stdout:
            run("/sbin/pfctl", "-E")
            log("pf: был выключен — включил")
    write_status(firewall=want, boot_gate=config()["boot_gate"],
                 pf_enabled="Status: Enabled" in run("/sbin/pfctl", "-s", "info").stdout,
                 rule=loaded.strip(), tables=tables if want else {}, ifaces=state.get("ifaces") or [],
                 eleven=state.get("eleven") or [] if want else [],
                 anchor_called='anchor "com.apple/*"' in run("/sbin/pfctl", "-sr").stdout)


def targets():
    out = run("/bin/ps", "-axo", "pid=,command=").stdout
    found = []
    for line in out.splitlines():
        pid, _, cmd = line.strip().partition(" ")
        if pid.isdigit() and cmd.lstrip().startswith(TARGETS):
            found.append((int(pid), cmd.strip()))
    return found


def name_of(cmd):
    return cmd.split(" chrome-extension:")[0].split("/Contents/")[0].rstrip("/").rsplit("/", 1)[-1]


def logged_in():
    return os.stat("/dev/console").st_uid != 0


def guard_running():
    """Сторож запущен как служба launchd, а не просто где-то упомянут в списке процессов."""
    uid = os.stat("/dev/console").st_uid
    out = run("/bin/launchctl", "print", f"gui/{uid}/{GUARD_LABEL}").stdout
    return "state = running" in out and GUARD in out


def boot_id():
    """Время загрузки Мака из kern.boottime — одно на всю загрузку."""
    m = re.search(r"sec = (\d+)", run("/usr/sbin/sysctl", "-n", "kern.boottime").stdout)
    return int(m.group(1)) if m else None


def previous_status():
    try:
        return json.load(open(STATUS))
    except (OSError, ValueError):
        return {}


def guard_required():
    """Сторож выключен в AI Traffic Router (служба отключена или снята) — ворота его не ждут."""
    if not os.path.exists(GUARD_PLIST):
        return False
    uid = os.stat("/dev/console").st_uid
    off = run("/bin/launchctl", "print-disabled", f"gui/{uid}").stdout
    return f'"{GUARD_LABEL}" => disabled' not in off and f'"{GUARD_LABEL}" => true' not in off


def keep_forever(pf):
    while True:
        time.sleep(KEEP_TICK)
        pf_keep(pf)


def same_boot(prev, boot):
    """Файл состояния написан в эту же загрузку Мака. Прежняя версия службы поля boot
    не пишет — тогда по времени решения о воротах: позже загрузки — эта загрузка."""
    if boot is None:
        return False
    if "boot" in prev:
        return prev["boot"] == boot
    try:
        since = time.mktime(time.strptime(prev.get("gate_since") or "", "%Y-%m-%d %H:%M:%S"))
    except ValueError:
        return False
    return since >= boot


def restart_in_same_boot(prev, boot):
    """Служба перезапущена посреди дня (переустановка, падение), а ворота в эту загрузку
    уже открылись, не понадобились или выключены — снова не закрывать.
    Загрузка узнаётся по kern.boottime (Codex 07.10.2026: время с загрузки причину запуска не определяет)."""
    return same_boot(prev, boot) and prev.get("gate") in ("open", "skipped", "off")


def main():
    if "--check" in sys.argv:
        print("настройки:", config())
        print("Happ:", vpn_state(), "| прокси:", "проходит" if proxy_ok() else "НЕ проходит")
        print("pf:", [l for l in run("/sbin/pfctl", "-s", "info").stdout.splitlines() if "Status" in l])
        print("правило:", run("/sbin/pfctl", "-a", ANCHOR, "-sr").stdout.strip() or "нет")
        print("сторож нужен:", guard_required(), "| работает:", guard_running())
        for pid, cmd in targets():
            print(" ворота закрыли бы:", pid, cmd[:100])
        return

    os.makedirs(DIR, exist_ok=True)
    log("старт")
    prev, boot = previous_status(), boot_id()
    # до решения о воротах файл состояния хранит прежнее решение этой загрузки:
    # упадёт служба раньше — следующий запуск не примет новую загрузку за старую и наоборот
    if same_boot(prev, boot):
        status.update(boot=boot, gate=prev.get("gate", "closed"), gate_since=prev.get("gate_since"))
    else:
        status["boot"] = None
    # сохранённые адреса — до первого pf_keep, чтобы перезапуск службы не снимал правило ElevenLabs
    ELEVEN[:] = sorted(eleven_seen_load())
    threading.Thread(target=eleven_loop, daemon=True).start()
    pf = {}
    pf_keep(pf)
    if not config()["boot_gate"]:
        log("ворота выключены в AI Traffic Router")
        write_status(boot=boot, gate="off", gate_since=now())
        keep_forever(pf)
    if restart_in_same_boot(prev, boot):
        # служба перезапущена посреди дня (переустановка, падение): Happ работает,
        # сторож на месте — ворота не нужны, окна Влада не трогаем (случай 07.10.2026)
        log(f"ворота не нужны: в эту загрузку они уже {prev.get('gate')}, служба перезапущена посреди дня")
        write_status(boot=boot, gate="skipped", gate_since=now())
        keep_forever(pf)
    write_status(boot=boot, gate="closed", gate_since=now())
    ok_since, ok_streak, last_pf, login_at = None, 0, time.monotonic(), None
    while True:  # ворота
        victims = targets()
        for pid, _ in victims:
            try:
                os.kill(pid, signal.SIGKILL)
            except ProcessLookupError:
                pass
        if victims:
            log("ворота: закрыл " + ", ".join(sorted({name_of(c) for _, c in victims})))
        if time.monotonic() - last_pf >= KEEP_TICK:
            last_pf = time.monotonic()
            pf_keep(pf)
            if not config()["boot_gate"]:
                log("ворота открыты: выключены в AI Traffic Router")
                write_status(boot=boot, gate="off", gate_since=now())
                break
            login_at = (login_at or time.monotonic()) if logged_in() else None
            if vpn_state() == "up":
                # 15 с считаются от первой удачной проверки подряд, а не от появления VPN
                if proxy_ok():
                    ok_streak += 1
                    ok_since = ok_since or time.monotonic()
                else:
                    ok_since, ok_streak = None, 0
                if (ok_streak >= CONFIRM_OK and time.monotonic() - ok_since >= STABLE
                        and login_at and time.monotonic() - login_at >= LOGIN_GRACE
                        and (guard_running() or not guard_required())):
                    log(f"ворота открыты: связь через Happ держится {STABLE} с, проверок {ok_streak}")
                    write_status(boot=boot, gate="open", gate_since=now())
                    break
            else:
                ok_since, ok_streak = None, 0
        time.sleep(GATE_TICK)
    keep_forever(pf)


if __name__ == "__main__":
    main()
