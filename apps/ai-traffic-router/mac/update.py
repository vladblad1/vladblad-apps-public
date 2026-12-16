#!/usr/bin/python3
"""Обновление открытой версии для Mac. Без прав администратора до явной установки."""
import base64
import contextlib
import fcntl
import hashlib
import json
import os
from pathlib import Path
import re
import shutil
import signal
import stat
import subprocess
import sys
import tempfile
import time
import urllib.parse
import urllib.request
import zipfile

ROOT = Path(__file__).resolve().parent
HOME = Path.home()
APP = HOME / "Applications/AI Traffic Router.app"
DATA = HOME / "Library/Application Support/AI Traffic Router/Updates"
REPO = "vladblad1/vladblad-apps-public"
FEED = f"https://raw.githubusercontent.com/{REPO}/main/apps/ai-traffic-router/releases/mac.json"
DAY = 86400
MAX = 16 * 1024 * 1024
VERSION = (ROOT / "version.txt").read_text().strip()


class UpdateError(Exception):
    pass


def require(condition, message):
    if not condition:
        raise UpdateError(message)


def number(value):
    require(isinstance(value, str) and re.fullmatch(r"(?:0|[1-9][0-9]{0,5})(?:\.(?:0|[1-9][0-9]{0,5})){2}", value),
            "Некорректный номер версии.")
    return tuple(map(int, value.split(".")))


def read(path):
    try:
        obj = json.loads(path.read_bytes())
        return obj if isinstance(obj, dict) else {}
    except (OSError, ValueError):
        return {}


def write(path, obj):
    path.parent.mkdir(mode=0o700, parents=True, exist_ok=True)
    with tempfile.NamedTemporaryFile(dir=path.parent, delete=False) as tmp:
        tmp.write(json.dumps(obj, ensure_ascii=False).encode())
        tmp.flush()
        os.fsync(tmp.fileno())
    os.replace(tmp.name, path)


def safe_url(url):
    u = urllib.parse.urlsplit(url)
    require(u.scheme == "https" and u.hostname in {
        "github.com", "api.github.com", "raw.githubusercontent.com", "release-assets.githubusercontent.com",
        "objects.githubusercontent.com", "github-releases.githubusercontent.com"
    } and not u.username and u.port in (None, 443), "Адрес загрузки вне GitHub.")


class Redirect(urllib.request.HTTPRedirectHandler):
    def redirect_request(self, req, fp, code, msg, headers, newurl):
        safe_url(newurl)
        return super().redirect_request(req, fp, code, msg, headers, newurl)


def fetch(url, limit):
    safe_url(url)
    req = urllib.request.Request(url, headers={"User-Agent": "AI-Traffic-Router/" + VERSION, "Cache-Control": "no-cache"})
    with urllib.request.build_opener(Redirect()).open(req, timeout=12) as res:
        data = res.read(limit + 1)
        require(res.status == 200 and 0 < len(data) <= limit, "Недопустимый ответ GitHub.")
        return data


def asset_url(version):
    return f"https://github.com/{REPO}/releases/download/ai-traffic-router-v{version}/AI-Traffic-Router-mac-{version}.zip"


def manifest():
    envelope = json.loads(fetch(FEED, 32768))
    payload = base64.b64decode(envelope["payload"], validate=True)
    info = json.loads(payload)
    require(info["app"] == "ai-traffic-router" and info["platform"] == "mac", "Выпуск для другой программы или системы.")
    version = info["version"]
    number(version)
    require(type(info["size"]) == int and 0 < info["size"] <= MAX and re.fullmatch("[0-9a-f]{64}", info["sha256"]),
            "Неверный размер или контрольная сумма.")
    for key in ("changes", "fixes"):
        require(isinstance(info[key], str) and 0 < len(info[key]) <= 1200 and all(c.isprintable() or c == "\n" for c in info[key]),
                "Неверное описание выпуска.")
    require(info["admin"] is True and info["interruption"] is True, "Не указаны условия установки.")
    verify_release(info, payload)
    return {k: info[k] for k in ("version", "changes", "fixes", "admin", "interruption", "sha256", "size")}


def verify_release(info, payload):
    tag = "ai-traffic-router-v" + info["version"]
    release = json.loads(fetch(f"https://api.github.com/repos/{REPO}/releases/tags/{tag}", 512000))
    require(release["tag_name"] == tag and not release["draft"] and not release["prerelease"]
            and release["author"]["id"] == 310193250, "Не удалось подтвердить автора выпуска.")
    require("mac:" + hashlib.sha256(payload).hexdigest() in release["body"].splitlines(),
            "Описание выпуска отличается от подтверждённого автором.")
    require(any(a["browser_download_url"] == asset_url(info["version"]) and a["uploader"]["id"] == 310193250
                and a["digest"] == "sha256:" + info["sha256"] and a["size"] == info["size"]
                for a in release["assets"]), "Архив не совпадает с выпуском автора.")


def unpack(info, target):
    data = fetch(asset_url(info["version"]), info["size"])
    require(len(data) == info["size"] and hashlib.sha256(data).hexdigest() == info["sha256"],
            "Повреждённый архив. Установка отменена.")
    import io
    with zipfile.ZipFile(io.BytesIO(data)) as archive:
        items = archive.infolist()
        require(0 < len(items) <= 300 and sum(x.file_size for x in items) <= MAX * 3, "Слишком большой архив.")
        seen = set()
        for item in items:
            name = item.filename
            require(name.startswith("mac/") and re.fullmatch(r"[a-zA-Z0-9_./-]+", name)
                    and not any(s in ("", ".", "..") for s in name.split("/"))
                    and name.casefold() not in seen and stat.S_IFMT(item.external_attr >> 16) in (0, stat.S_IFREG),
                    "Недопустимый путь в архиве.")
            seen.add(name.casefold())
            path = target / name
            path.parent.mkdir(parents=True, exist_ok=True)
            with path.open("xb") as out:
                out.write(archive.read(item))
            path.chmod(0o700 if name.endswith((".command", ".sh")) else 0o600)
    kit = target / "mac"
    require((kit / "version.txt").read_text().strip() == info["version"]
            and all((kit / f).is_file() for f in ("setup.command", "update.py", "scripts/traffic-router/install.sh",
                                                 "scripts/traffic-router/app/build.sh", "CHECKLIST.md")),
            "В архиве не хватает файлов или не совпадает версия.")
    return kit


def status(force=False):
    now = time.time()
    cache = read(DATA / "check.json")
    stamp = cache.get("stamp")
    due = not isinstance(stamp, (float, int)) or not 0 <= now - stamp < (3600 if cache.get("failed") else DAY)
    if force or due:
        try:
            info = manifest()
        except Exception:
            write(DATA / "check.json", {"stamp": now, "failed": True})
            raise
        cache = {"stamp": now, "info": info}
        write(DATA / "check.json", cache)
    require(not cache.get("failed"), "Не удалось проверить выпуск на GitHub. Повторю через час.")
    info = cache["info"]
    later = read(DATA / "later.json")
    if force:
        write(DATA / "later.json", {})
    deferred = (not force and later.get("version") == info["version"]
                and 0 < later.get("until", 0) - now <= DAY)
    return dict(info, token=fingerprint(info), available=number(info["version"]) > number(VERSION), deferred=deferred)


def offer(version):
    info = read(DATA / "check.json").get("info", {})
    require(number(version) > number(VERSION) and info.get("version") == version,
            "Список версий изменился. Проверь обновления ещё раз.")
    return info


def terminal(version, displayed):
    import shlex
    # Привязываем согласие к описанию, условиям и содержимому показанного выпуска.
    token = fingerprint(offer(version))
    require(token == displayed, "Выпуск изменился. Проверь обновления ещё раз.")
    handle, name = tempfile.mkstemp(dir=DATA, prefix="update-", suffix=".command")
    with os.fdopen(handle, "w") as stream:
        stream.write('#!/bin/bash\n/bin/rm -f -- "$0"\nexec /usr/bin/python3 -I ' +
                     shlex.quote(str(ROOT / "update.py")) + ' apply ' + version + ' ' + token + '\n')
    os.chmod(name, 0o700)
    try:
        subprocess.run(["/usr/bin/open", "-a", "Terminal", name], check=True)
    except Exception:
        os.unlink(name)
        raise
    return {"message": "Продолжи в Терминале. Дождись результата проверки защиты."}


def fingerprint(info):
    return hashlib.sha256(json.dumps(info, sort_keys=True).encode()).hexdigest()


def run(*args, timeout=180, capture=False):
    return subprocess.run([str(x) for x in args], check=True, timeout=timeout,
                          stdout=subprocess.PIPE if capture else None)


def healthy(expected=None):
    check = run("/bin/bash", ROOT / "setup.command", "--check-update", capture=True)
    match = re.search(rb"^UPDATE_SWITCHES=([01]{3})$", check.stdout, re.M)
    require(match, "Не удалось сверить выключатели защиты.")
    switches = match[1].decode()
    require(expected is None or switches == expected, "Изменилось положение выключателей.")
    if switches[0] == "1":
        result = run("/usr/bin/python3", "-I", ROOT / "scripts/traffic-router/app/state.py", "test", capture=True)
        require(json.loads(result.stdout).get("ok") is True, "Не прошла проверка обхода Happ.")
    return switches


def stop_app():
    pattern = "^" + re.escape(str(APP / "Contents/MacOS/TrafficRouter")) + "( |$)"
    result = subprocess.run(["/usr/bin/pkill", "-u", str(os.getuid()), "-f", pattern])
    require(result.returncode in (0, 1), "Не удалось остановить программу.")


def start_app():
    run("/usr/bin/open", "-n", "-g", APP, "--args", "--background")


def activate(switches):
    run("/usr/bin/sudo", "-n", "/bin/bash", ROOT / "scripts/traffic-router/install.sh", "--update", switches)
    healthy(switches)


def replace(kit, app, switches):
    old = kit.parent / "previous"
    old_app = app.parent / "previous.app"
    services = False
    try:
        stop_app()
        ROOT.rename(old)
        kit.rename(ROOT)
        APP.rename(old_app)
        app.rename(APP)
        services = True
        activate(switches)
        start_app()
    except BaseException as failure:
        for sig in (signal.SIGINT, signal.SIGHUP, signal.SIGTERM):
            signal.signal(sig, signal.SIG_IGN)
        print("Обновление прервалось. Возвращаю прежнюю версию…", flush=True)
        try:
            for backup, live, candidate in ((old, ROOT, kit), (old_app, APP, app)):
                if backup.exists():
                    if live.exists():
                        live.rename(candidate)
                    backup.rename(live)
            if services:
                activate(switches)
        except BaseException as rollback_error:
            if not old.exists() and not old_app.exists():
                raise UpdateError("Файлы прежней версии восстановлены, но защита не прошла проверку. "
                                  "Закрой нейросети и проверь Happ и состояние служб под щитом.") from rollback_error
            raise UpdateError("Не удалось подтвердить восстановление защиты. Не открывай нейросети. "
                              "Повтори установку прежней версии из GitHub. Папки с копиями: "
                              + str(kit.parent) + " и " + str(app.parent)) from rollback_error
        finally:
            if APP.is_dir():
                with contextlib.suppress(Exception):
                    start_app()
        raise UpdateError("Обновление отменено. Восстановлена версия " + VERSION + ".") from failure


def interrupted(*_):
    raise InterruptedError()


def apply(version, token):
    require(ROOT == HOME / ".ai-traffic-router" and APP.is_dir() and not APP.is_symlink()
            and os.getuid() != 0 and os.stat("/dev/console").st_uid == os.getuid(),
            "Запусти обновление из установленной программы под своей учётной записью.")
    require(number(version) > number(VERSION), "Эта версия уже установлена или устарела.")
    print("Снова сверяю выпуск с GitHub…", flush=True)
    info = manifest()
    require(info["version"] == version and fingerprint(info) == token,
            "Выпуск изменился. Проверь обновления и прочитай новое описание.")
    work = Path(tempfile.mkdtemp(prefix=".ai-router-", dir=ROOT.parent))
    apps = None
    keep = False
    try:
        kit = unpack(info, work)
        for name in ("browsers-ai-via-happ.mobileconfig", "com.lifeos.traffic-router.menubar.plist"):
            relative = Path("scripts/traffic-router") / name
            require((ROOT / relative).read_bytes() == (kit / relative).read_bytes(),
                    "Изменился профиль браузеров или автозапуск. Нужна ручная установка по инструкции.")
        print("Архив проверен. Собираю программу отдельно от работающей версии…", flush=True)
        apps = Path(tempfile.mkdtemp(prefix=".ai-router-", dir=APP.parent))
        app = apps / APP.name
        run("/bin/bash", kit / "scripts/traffic-router/app/build.sh", "--stage", app, timeout=900)
        run("/usr/bin/codesign", "--verify", "--deep", "--strict", app)
        try:
            switches = healthy()
        except Exception as error:
            raise UpdateError("Защита не прошла проверку до установки. Прежняя версия на месте. "
                              "Запусти bash ~/.ai-traffic-router/setup.command --check и «Проверить обход».") from error
        print("Нужны права администратора для перезапуска служб. Возможен перерыв в связи.", flush=True)
        run("/usr/bin/sudo", "-v")
        for sig in (signal.SIGHUP, signal.SIGTERM):
            signal.signal(sig, interrupted)
        keep = True
        try:
            replace(kit, app, switches)
        except UpdateError:
            keep = (work / "previous").exists() or (apps / "previous.app").exists()
            raise
        keep = False
        print("Установлена версия " + version + ". Проверки включённых функций прошли.")
        if switches != "111":
            print("Часть защиты осталась выключенной. Проверь раздел «Выключатели».")
    finally:
        if not keep:
            shutil.rmtree(work, ignore_errors=True)
            if apps:
                shutil.rmtree(apps, ignore_errors=True)


@contextlib.contextmanager
def lock():
    DATA.mkdir(mode=0o700, parents=True, exist_ok=True)
    with (DATA / "update.lock").open("a") as handle:
        try:
            fcntl.flock(handle, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except BlockingIOError:
            raise UpdateError("Обновление уже выполняется. Дождись его окончания.")
        yield


def main(args):
    applying = args[:1] == ["apply"]
    try:
        with lock():
            require((ROOT / "version.txt").read_text().strip() == VERSION, "Версия уже изменилась.")
            if args in (["status"], ["check"]):
                result = status(args[0] == "check")
            elif len(args) == 2 and args[0] == "later":
                offer(args[1])
                write(DATA / "later.json", {"version": args[1], "until": time.time() + DAY})
                result = {"message": "Напомню об обновлении через сутки."}
            elif len(args) == 3 and args[0] == "install":
                result = terminal(args[1], args[2])
            elif applying and len(args) == 3:
                apply(*args[1:])
                return 0
            else:
                raise UpdateError("Неизвестная команда.")
        result.update(ok=True, current=VERSION)
    except (Exception, KeyboardInterrupt) as error:
        message = str(error) if isinstance(error, UpdateError) else (
            "Установка прервана. Проверь состояние защиты." if applying else
            "Не удалось проверить обновления. Проверь связь с GitHub и повтори попытку.")
        if applying:
            print(message)
            return 1
        result = {"ok": False, "message": message, "current": VERSION}
    print(json.dumps(result, ensure_ascii=False))
    return 0 if result["ok"] else 1


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
