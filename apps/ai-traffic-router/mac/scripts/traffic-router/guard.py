#!/usr/bin/python3
"""AI Traffic Router, сторож «ИИ только через Happ» для программ, которые прокси не слушают.

Приложение Claude (окно чата), окно Codex в ChatGPT.app, Codex Computer Use,
ChatGPT Atlas и расширение «ChatGPT for Chrome» ходят в интернет напрямую. Пока Happ включён в режиме
TUN, весь трафик Мака идёт через него — утечки нет. Happ выключен — сторож
сразу закрывает эти программы и не даёт им работать, пока Happ не вернётся;
вернулся — открывает закрытые приложения обратно только после того, как связь
через Happ держится STABLE секунд подряд и за это время прошла CONFIRM_OK
проверок «прокси Happ довёл шифрованное соединение до api.anthropic.com»
(Влад 04.10.2026: сторож открывал их сразу, Happ ещё моргал, и Claude видел
обрыв связи). Пока проверка не прошла, сторож их не открывает и не трогает
открытые вручную (Claude догоняет пропущенные плановые запуски при старте). Решение Влада 04.10.2026

Признак «Happ включён»: маршрут в интернет идёт через интерфейс utun
с адресом IPv4 (у Happ — 169.254.10.2). Проверка — один системный вызов,
без запуска программ; реакция — на событие смены маршрута и раз в секунду
(при выключенном Happ — четыре раза в секунду).

Ставится вместе со всем AI Traffic Router: двойной щелчок по scripts/traffic-router/install.command;
выключатель — в программе AI Traffic Router (без пароля, служба пользователя).

  guard.py           — работать (так запускает launchd)
  guard.py --check   — показать состояние и что сторож закрыл бы сейчас
"""
import datetime
import os
import re
import select
import signal
import socket
import ssl
import subprocess
import sys
import time

HOME = os.path.expanduser("~")
TARGETS = (
    "/Applications/Claude.app/",
    # встроенный Claude Code внутри Claude.app (сессии Code) — Codex 07.10.2026
    HOME + "/Library/Application Support/Claude/claude-code/",
    "/Applications/ChatGPT.app/",
    "/Applications/ChatGPT Atlas.app/",
    # Gemini, Perplexity, Grok, Copilot — Влад 07.10.2026 (DeepSeek пусть ходит напрямую)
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
    HOME + "/.codex/computer-use/",
    HOME + "/.codex/plugins/",
)
LOG = HOME + "/Library/Logs/traffic-router-guard.log"
TICK = 1.0        # Happ включён: проверка раз в секунду и по событию маршрута
TICK_DOWN = 0.25  # Happ выключен: запущенную заново программу закрыть быстрее
PROXY = ("127.0.0.1", 10809)
PROBE_HOST = "api.anthropic.com"
STABLE = 15       # секунд подряд Happ включён, прежде чем открывать приложения
CONFIRM_OK = 3    # и столько успешных проверок через прокси подряд
HAPP_DOMAIN = "com.happ"
AUTH_KEY = "Preferences.ProxyAuth.httpAuthMode"
AUTH_EVERY = 1.0    # читать режим пароля Happ не чаще раза в секунду
EPISODE = 600       # 10 минут режим держится сам — следующий откат уже новый эпизод
PROBE_EVERY = 60    # при включённом Happ проверять вход для программ раз в минуту
AUTH_RETRY_MAX = 30.0   # Happ упрямо возвращает пароль или запись не проходит — пробую не чаще раза в 30 с
REASON_TEXT = {
    "ok": "снова пропускает",
    "auth": "Happ требует пароль",
    "noanswer": "не отвечает",
    "tls": "шифрованное соединение до Anthropic не прошло",
}
AUTH_NOTICE = ("Happ требует пароль для программ. Настройку я вернул, заработает после "
               "перезапуска Happ — перезапусти его, когда будешь не на созвоне")

_iface_cache = {}


def log(msg):
    line = datetime.datetime.now().strftime("%Y-%m-%d %H:%M:%S ") + msg
    with open(LOG, "a") as f:
        f.write(line + "\n")


def iface_of(ip):
    """Имя интерфейса, которому принадлежит адрес; кэш обновляется при новом адресе."""
    if ip not in _iface_cache:
        try:
            out = subprocess.run(["/sbin/ifconfig"], capture_output=True, text=True, timeout=10).stdout
        except subprocess.TimeoutExpired:
            return "?"
        cur = None
        _iface_cache.clear()
        for line in out.splitlines():
            if line and not line[0].isspace():
                cur = line.split(":", 1)[0]
            elif line.strip().startswith("inet ") and cur:
                _iface_cache[line.split()[1]] = cur
        _iface_cache.setdefault(ip, "?")
    return _iface_cache[ip]


def vpn_state():
    """'up' — интернет идёт через utun; 'down' — напрямую; 'offline' — сети нет."""
    try:
        s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
        s.connect(("1.1.1.1", 53))
        ip = s.getsockname()[0]
        s.close()
    except OSError:
        return "offline", ""
    name = iface_of(ip)
    return ("up" if name.startswith("utun") else "down"), f"{ip} {name}"


def probe(proxy=None):
    """Почему не проходит связь через внутренний вход Happ для программ (12.11.2026):
    'ok' — шифрованное соединение с api.anthropic.com дошло до конца;
    'auth' — Happ требует пароль (ответ 407); 'noanswer' — вход не отвечает или отвечает
    не так; 'tls' — вход пустил, а шифрованное соединение до Anthropic не прошло."""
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


def auth_mode():
    """Режим пароля на внутреннем входе Happ: строка из настроек; '' — ключа нет;
    None — настроек Happ нет вовсе (тогда ничего не пишем)."""
    r = subprocess.run(["/usr/bin/defaults", "read", HAPP_DOMAIN, AUTH_KEY],
                       capture_output=True, text=True, timeout=3)
    if r.returncode == 0:
        return r.stdout.strip()
    dom = subprocess.run(["/usr/bin/defaults", "read", HAPP_DOMAIN],
                         capture_output=True, text=True, timeout=3)
    return "" if dom.returncode == 0 else None


def write_disable():
    return subprocess.run(["/usr/bin/defaults", "write", HAPP_DOMAIN, AUTH_KEY, "-string", "disable"],
                          capture_output=True, timeout=3).returncode == 0


class AuthKeeper:
    """Держит Happ без пароля для программ (решение Влада 12.11.2026): видит в настройках
    не 'disable' — пишет 'disable' обратно, Happ не перезапускает. Ядро Happ применит
    режим только при следующем своём запуске, поэтому возвращать надо сразу.
    Уведомление — одно за эпизод; эпизод кончается, когда режим EPISODE секунд держится сам."""

    def __init__(self, read=None, write=None, say=None, clock=time.monotonic):
        self.read = read or auth_mode
        self.write = write or write_disable
        self.say = say or quiet
        self.clock = clock
        self.last_check = None
        self.last_fix = None   # когда последний раз возвращал; None — эпизода нет
        self.fixes = 0         # сколько раз вернул за эпизод
        self.wait = AUTH_EVERY # пауза между попытками; растёт до AUTH_RETRY_MAX, пока запись не держится

    def tick(self):
        t = self.clock()
        if self.last_check is not None and t - self.last_check < self.wait:
            return
        self.last_check = t
        try:
            mode = self.read()
        except (subprocess.TimeoutExpired, OSError):
            return
        if mode is None or mode == "disable":
            if self.last_fix is not None and t - self.last_fix >= EPISODE:
                log(f"режим без пароля держится сам — эпизод закончен, за эпизод возвращал раз: {self.fixes}")
                self.last_fix = None
                self.fixes = 0
            self.wait = AUTH_EVERY
            return
        try:
            after = self.read() if self.write() else None
        except (subprocess.TimeoutExpired, OSError):
            after = None
        first = self.last_fix is None
        self.fixes += 1
        if first:
            if after == "disable":
                log(f"Happ включил пароль для программ (было: {mode or 'пусто'}) — вернул disable, Happ не трогал")
            else:
                log(f"Happ включил пароль для программ (было: {mode or 'пусто'}) — вернуть не удалось, сейчас: {after}")
            self.say("Happ снова включил пароль для программ — я вернул как было, VPN не трогал"
                     if after == "disable" else
                     "Happ включил пароль для программ, вернуть не удалось — нейросети могут потерять связь")
        self.wait = AUTH_EVERY if (first and after == "disable") else min(self.wait * 2, AUTH_RETRY_MAX)
        self.last_fix = t


class ProbeWatch:
    """Раз в PROBE_EVERY секунд при включённом Happ проверяет вход для программ.
    Ответ «нужен пароль» — строка в журнал и одно уведомление за эпизод
    (эпизод кончается, когда проверка снова прошла)."""

    def __init__(self, check=None, say=None, clock=time.monotonic):
        self.check = check or probe
        self.say = say or quiet
        self.clock = clock
        self.last = None
        self.reason = None
        self.auth_said = False   # уведомление о пароле уже было; сбрасывается, когда проверка прошла

    def tick(self, fresh=None):
        """fresh — результат проверки, которую уже сделал цикл; None — проверить по расписанию."""
        t = self.clock()
        if fresh is None:
            if self.last is not None and t - self.last < PROBE_EVERY:
                return self.reason
            fresh = self.check()
        self.last = t
        if fresh != self.reason:
            if fresh != "ok" or self.reason is not None:
                log("вход Happ для программ: " + REASON_TEXT[fresh])
            if fresh == "auth" and not self.auth_said:
                self.say(AUTH_NOTICE)
                self.auth_said = True
        if fresh == "ok":
            self.auth_said = False
        self.reason = fresh
        return fresh


def targets():
    try:
        out = subprocess.run(["/bin/ps", "-U", str(os.getuid()), "-o", "pid=,command="],
                             capture_output=True, text=True, timeout=10).stdout
    except subprocess.TimeoutExpired:
        return []
    found = []
    for line in out.splitlines():
        pid, _, cmd = line.strip().partition(" ")
        if pid.isdigit() and int(pid) != os.getpid() and cmd.lstrip().startswith(TARGETS):
            found.append((int(pid), cmd.strip()))
    return found


def kill_all():
    victims = targets()
    for pid, _ in victims:
        try:
            os.kill(pid, signal.SIGKILL)
        except ProcessLookupError:
            pass
    return victims


def bundle_of(cmd):
    if cmd.startswith("/Library/Application Support/LifeOS/AntigravityGate/current/Antigravity.app/Contents/MacOS/"):
        return "/Applications/Antigravity.app"
    m = re.match(r"(/Applications/[^/]+\.app)/Contents/MacOS/", cmd)
    return m.group(1) if m else None


def name_of(cmd):
    """Короткое имя для журнала: X.app или папка ~/.codex/<папка>."""
    m = re.search(r"/([^/]+\.app)/", cmd)
    if m:
        return m.group(1)
    m = re.match(re.escape(HOME) + r"/\.codex/([^/ ]+)", cmd)
    return "~/.codex/" + m.group(1) if m else cmd.split()[0].rsplit("/", 1)[-1]


def quiet(text):
    """События про пароль Happ — только в журнал, он виден в окне AI Traffic Router;
    всплывающих уведомлений нет (слово Влада 12.11.2026: «чтобы я этих уведомлений не видел»)."""


def notify(text):
    subprocess.Popen(["/usr/bin/osascript", "-e",
                      f'display notification "{text}" with title "Happ"'],
                     stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)


def route_monitor():
    return subprocess.Popen(["/sbin/route", "-n", "monitor"], stdout=subprocess.PIPE,
                            stderr=subprocess.DEVNULL)


def main():
    if "--check" in sys.argv:
        state, where = vpn_state()
        print("Happ:", state, where)
        r = probe()
        print("вход Happ для программ до", PROBE_HOST + ":",
              "проходит" if r == "ok" else "НЕ проходит — " + REASON_TEXT[r])
        print("режим пароля Happ:", auth_mode())
        for pid, cmd in targets():
            print(" закрыл бы:", pid, cmd[:110])
        return

    log("старт")
    mon = route_monitor()
    last = None
    closed = set()  # приложения, которые сторож закрыл и откроет, когда связь через Happ подтвердится
    ok_since = None  # с первой удачной проверки подряд: 15 с считаются от связи, а не от появления VPN
    ok_streak = 0
    keeper = AuthKeeper()
    watch = ProbeWatch()
    while True:
        if mon.poll() is not None:
            mon = route_monitor()
        ready, _, _ = select.select([mon.stdout], [], [], TICK_DOWN if last == "down" else TICK)
        if ready:
            os.read(mon.stdout.fileno(), 65536)
        state, where = vpn_state()
        if state != last:
            log(f"Happ: {state} ({where})")
            if state == "down":
                notify("Happ выключен: нейросети закрыты до его включения")
            elif state == "up" and closed:
                log("Happ вернулся — проверяю связь, прежде чем открывать приложения")
            ok_since, ok_streak = None, 0
            last = state
        if state == "up" and closed:
            if watch.tick(probe()) == "ok":
                ok_streak += 1
                ok_since = ok_since or time.monotonic()
            else:
                ok_since, ok_streak = None, 0
            if ok_streak >= CONFIRM_OK and time.monotonic() - ok_since >= STABLE:
                opened = []
                for app in sorted(closed):
                    try:
                        if subprocess.run(["/usr/bin/open", "-g", app], timeout=30).returncode == 0:
                            opened.append(app)
                        else:
                            log(f"не открылся, попробую снова: {app}")
                    except subprocess.TimeoutExpired:
                        log(f"не открылся за 30 с, попробую снова: {app}")
                if opened:
                    log(f"связь через Happ держится {STABLE} с, проверок {ok_streak} — открыл: {', '.join(opened)}")
                    notify("Happ включён и связь проверена: снова открыл " + ", ".join(a.rsplit('/', 1)[-1][:-4] for a in opened))
                closed.difference_update(opened)
        elif state == "up":
            watch.tick()
        if state == "down":
            victims = kill_all()
            closed.update(b for b in (bundle_of(c) for _, c in victims) if b)
            if victims:
                names = sorted({name_of(c) for _, c in victims})
                log(f"закрыл {len(victims)}: {', '.join(names)}")
        keeper.tick()   # после закрытия: зависший defaults не задерживает закрытие нейросетей


if __name__ == "__main__":
    main()
