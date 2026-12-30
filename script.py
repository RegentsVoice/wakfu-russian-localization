import argparse
import contextlib
import datetime
import hashlib
import json
import os
from pathlib import Path
import re
import shutil
import stat
import subprocess
import sys
import tempfile
import urllib.request
import uuid
import zipfile

PRODUCT = "WAKFU Russian Community Localization"
STATE = ".wakfu-russian-state.json"
BACKUP = "WAKFU_Russian_backup"
FONTS = ("asul.ttf", "asulb.ttf", "bagnard.ttf", "coprgtb.ttf", "coprgtl.ttf", "fondamento.ttf")
TEXT = Path("contents/i18n/texts_en.properties")
I18N = Path("contents/i18n/i18n_en.jar")
GUI = Path("contents/gui_jar/gui.jar")
FONT_DIR = Path("contents/gui_jar/theme/fonts")
TARGETS = (I18N, GUI, TEXT, Path(STATE), *(FONT_DIR / name for name in FONTS))
PACKAGE_FILES = (Path("app/version"), Path("app") / TEXT, *(Path("app") / FONT_DIR / name for name in FONTS))
BASE = "https://raw.githubusercontent.com/RegentsVoice/wakfu-russian-localization/main"


def status(message, kind="Info"):
    print(f"[{kind}] {message}", flush=True)


def ask(message):
    if sys.stdin.isatty():
        return input(message + " ")
    try:
        with open("/dev/tty", encoding="utf-8") as tty:
            print(message + " ", end="", flush=True)
            return tty.readline().rstrip("\n")
    except OSError:
        raise RuntimeError("Требуется интерактивный терминал или параметры --game-path и --action.")


def game_root(path):
    return (path / I18N).is_file() and (path / GUI).is_file()


def candidates_at(path):
    for relative in ("", "game", "Wakfu.app", "WAKFU.app", "Contents/Resources",
                     "Contents/Data/Wakfu.app/Contents/Resources",
                     "Wakfu.app/Contents/Resources", "WAKFU.app/Contents/Resources",
                     "game/Wakfu.app/Contents/Resources"):
        candidate = path / relative
        if game_root(candidate):
            yield candidate.resolve()


def discover(home=None, platform=None, env=None):
    home = Path.home() if home is None else Path(home)
    platform = sys.platform if platform is None else platform
    env = os.environ if env is None else env
    data = Path(env.get("XDG_DATA_HOME", str(home / ".local/share")))
    config = Path(env.get("XDG_CONFIG_HOME", str(home / ".config")))
    steam = [home / ".steam/steam", home / ".steam/root", data / "Steam",
             home / ".var/app/com.valvesoftware.Steam/data/Steam",
             home / ".var/app/com.valvesoftware.Steam/.local/share/Steam",
             home / "snap/steam/common/.local/share/Steam"]
    roots = [home, home / "Games", home / ".ankama", data, config,
             data / "Ankama", config / "Ankama", config / "Ankama/zaap",
             config / "Ankama/zaap-steam", data / "Ankama/zaap-steam",
             config / "zaap", config / "zaapi", data / "zaap", data / "zaapi",
             data / "Ankama Launcher 2", config / "Ankama Launcher 2",
             home / ".var/app/com.valvesoftware.Steam/config/Ankama/zaap-steam"]
    if platform == "darwin":
        support = home / "Library/Application Support"
        steam = [support / "Steam"]
        roots = [home, home / "Applications", Path("/Applications"), support,
                 support / "Ankama", support / "Ankama/zaap", support / "Ankama/zaap-steam",
                 support / "zaap", support / "zaapi", support / "Ankama Launcher",
                 support / "Ankama Launcher 2"]
    locations = []
    for root in roots:
        locations.extend(root / name for name in ("Wakfu", "WAKFU", "wakfu", "Wakfu.app", "WAKFU.app"))
    libraries = list(steam)
    for root in steam:
        vdf = root / "steamapps/libraryfolders.vdf"
        if vdf.is_file():
            for value in re.findall(r'"path"\s*"((?:\\.|[^"\\])*)"', vdf.read_text(encoding="utf-8", errors="replace")):
                libraries.append(Path(value.replace(r"\\", "\\").replace(r'\"', '"')))
    for library in libraries:
        locations.extend(library / "steamapps/common" / name for name in ("Wakfu", "WAKFU", "wakfu"))
    return list(dict.fromkeys(candidate for path in locations for candidate in candidates_at(path)))


def select_game(value):
    if value:
        valid = list(candidates_at(Path(value.strip('"')).expanduser()))
    else:
        valid = discover()
    if value and not valid:
        raise RuntimeError("Указанная папка не содержит клиент WAKFU.")
    if not valid:
        value = ask("Укажите корневую папку WAKFU (Enter — выход):")
        if not value:
            return None
        valid = list(candidates_at(Path(value.strip('"')).expanduser()))
    if not valid:
        raise RuntimeError("Папка WAKFU не распознана: необходимы оба JAR-файла в contents.")
    if len(valid) == 1:
        return valid[0]
    for index, path in enumerate(valid, 1):
        print(f"  {index}. {path}")
    choice = ask("Выберите номер установки:")
    if not choice.isdigit() or not 1 <= int(choice) <= len(valid):
        raise RuntimeError("Не выбран корректный путь к игре.")
    return valid[int(choice) - 1]


def safe_path(root, relative):
    path = root
    for part in relative.parts:
        path = path / part
        if path.is_symlink():
            raise RuntimeError(f"Ссылка в пути: {path}. Операция остановлена.")
    return path


def validate_game(root):
    for relative in TARGETS:
        path = safe_path(root, relative)
        if path.exists() and not path.is_file():
            raise RuntimeError(f"Ожидался файл: {path}")
    for relative in (I18N, GUI):
        with zipfile.ZipFile(root / relative):
            pass


def assert_closed(root):
    if sys.platform not in ("linux", "darwin"):
        return
    try:
        result = subprocess.run(["ps", "-axww", "-o", "comm=", "-o", "args="],
                                capture_output=True, text=True, check=True)
    except (OSError, subprocess.SubprocessError) as exc:
        raise RuntimeError("Не удалось проверить процессы. Закройте игру и лаунчер.") from exc
    for line in result.stdout.splitlines():
        fields = line.strip().split(None, 1)
        if not fields:
            continue
        name = Path(fields[0]).name.lower()
        command = fields[1] if len(fields) > 1 else ""
        if name in ("wakfu", "wakfu-client", "wakfuclient", "wakfu-launcher", "zaap", "zaapi", "ankama-launcher", "ankama launcher"):
            raise RuntimeError("Закройте WAKFU и лаунчер. Файлы игры не изменены.")
        if name in ("java", "javaw") and (str(root) in command or re.search(r"com\.ankama\.wakfu|wakfu(?:-client|client)?\.jar", command, re.I)):
            raise RuntimeError("Обнаружен запущенный WAKFU. Закройте игру и лаунчер.")


def digest(path):
    with path.open("rb") as stream:
        return stream_hash(stream)


def stream_hash(stream):
    sha = hashlib.sha256()
    for block in iter(lambda: stream.read(1024 * 1024), b""):
        sha.update(block)
    return sha.hexdigest()


def entry_hash(path, name):
    with zipfile.ZipFile(path) as archive, archive.open(name) as stream:
        return stream_hash(stream)


def read_state(root):
    path = safe_path(root, Path(STATE))
    if not path.exists():
        return None
    try:
        state = json.loads(path.read_text(encoding="utf-8-sig"))
        if not isinstance(state["BackupDirectory"], str) or not all(
                isinstance(state[key], bool) for key in ("TextsFileExisted", "FontsDirExisted")):
            raise ValueError()
        return state
    except (ValueError, KeyError, TypeError) as exc:
        raise RuntimeError("Файл состояния повреждён. Сохраните резервную копию для ручной проверки.") from exc


def validate_backup(root, state):
    path = Path(state["BackupDirectory"])
    if path.parent != root or not re.fullmatch(r"WAKFU_Russian_backup(?:_[A-Za-z0-9_-]+)?", path.name):
        raise RuntimeError("Недопустимый путь резервной копии.")
    safe_path(root, Path(path.name))
    if not path.is_dir() or (path / ".incomplete").exists() or (path / ".restored").exists():
        raise RuntimeError("Резервная копия отсутствует или не завершена.")
    for name in ("i18n_en.jar", "gui.jar", "texts_en.properties", "fonts", *(f"fonts/{name}" for name in FONTS)):
        safe_path(root, Path(path.name) / name)
    for name in ("i18n_en.jar", "gui.jar"):
        if not (path / name).is_file():
            raise RuntimeError(f"В резервной копии отсутствует {name}.")
        with zipfile.ZipFile(path / name):
            pass
    if state["TextsFileExisted"] and not (path / "texts_en.properties").is_file():
        raise RuntimeError("В резервной копии отсутствует исходный текст.")
    if state["FontsDirExisted"] and not (path / "fonts").is_dir():
        raise RuntimeError("В резервной копии отсутствует папка исходных шрифтов.")
    return path


def find_backup(root):
    for path in sorted(root.glob(BACKUP + "*"), reverse=True):
        if not re.fullmatch(r"WAKFU_Russian_backup(?:_[A-Za-z0-9_-]+)?", path.name):
            continue
        if path.is_symlink() or not path.is_dir() or (path / ".incomplete").exists() or (path / ".restored").exists():
            continue
        if (path / "i18n_en.jar").is_file() and (path / "gui.jar").is_file():
            return {"BackupDirectory": str(path), "TextsFileExisted": (path / "texts_en.properties").is_file(),
                    "FontsDirExisted": (path / "fonts").is_dir()}
    return None


def create_backup(root):
    path = root / BACKUP
    if path.exists() or path.is_symlink():
        path = root / (BACKUP + "_" + uuid.uuid4().hex)
    path.mkdir()
    marker = path / ".incomplete"
    marker.touch()
    state = {"BackupDirectory": str(path), "TextsFileExisted": (root / TEXT).is_file(),
             "FontsDirExisted": (root / FONT_DIR).is_dir()}
    shutil.copy2(root / I18N, path / "i18n_en.jar")
    shutil.copy2(root / GUI, path / "gui.jar")
    if state["TextsFileExisted"]:
        shutil.copy2(root / TEXT, path / "texts_en.properties")
    if state["FontsDirExisted"]:
        (path / "fonts").mkdir()
        for name in FONTS:
            source = root / FONT_DIR / name
            if source.is_file():
                shutil.copy2(source, path / "fonts" / name)
    marker.unlink()
    return state


def remove_backup(root, state):
    path = validate_backup(root, state)
    for entry in path.rglob("*"):
        if entry.is_symlink():
            raise RuntimeError("Резервная копия содержит ссылку, удаление остановлено.")
    shutil.rmtree(path)


def atomic_copy(source, destination):
    destination.parent.mkdir(parents=True, exist_ok=True)
    fd, name = tempfile.mkstemp(prefix=".wakfu-", dir=destination.parent)
    os.close(fd)
    temp = Path(name)
    try:
        shutil.copy2(source, temp)
        os.replace(temp, destination)
    finally:
        if temp.exists():
            temp.unlink()


def replace_entries(path, entries):
    fd, name = tempfile.mkstemp(prefix=".wakfu-", suffix=".jar", dir=path.parent)
    os.close(fd)
    temp = Path(name)
    try:
        with zipfile.ZipFile(path) as old, zipfile.ZipFile(temp, "w", allowZip64=True) as new:
            new.comment = old.comment
            for info in old.infolist():
                if info.filename in entries:
                    continue
                with old.open(info) as source, new.open(info, "w") as target:
                    shutil.copyfileobj(source, target)
            for entry, source in entries.items():
                new.write(source, entry, compress_type=zipfile.ZIP_DEFLATED)
        os.chmod(temp, stat.S_IMODE(path.stat().st_mode))
        os.replace(temp, path)
    finally:
        if temp.exists():
            temp.unlink()


@contextlib.contextmanager
def transaction(root):
    directory = Path(tempfile.mkdtemp(prefix=".wakfu-transaction-", dir=root))
    snapshots = {}
    fonts_existed = (root / FONT_DIR).is_dir()
    keep = False
    try:
        for index, relative in enumerate(TARGETS):
            path = root / relative
            snapshots[relative] = directory / str(index) if path.is_file() else None
            if snapshots[relative]:
                shutil.copy2(path, snapshots[relative])
        (directory / "manifest.json").write_text(json.dumps({str(k): str(v) if v else None for k, v in snapshots.items()}), encoding="utf-8")
        try:
            yield
        except BaseException:
            status("Операция прервана. Возвращаем предыдущее состояние.", "Warning")
            for relative, snapshot in snapshots.items():
                try:
                    path = safe_path(root, relative)
                    if snapshot:
                        atomic_copy(snapshot, path)
                    elif path.is_file():
                        path.unlink()
                except (OSError, RuntimeError):
                    keep = True
                    status(f"Не удалось восстановить {relative}", "Error")
            if fonts_existed and not (root / FONT_DIR).is_dir():
                (root / FONT_DIR).mkdir(parents=True, exist_ok=True)
            elif not fonts_existed and (root / FONT_DIR).is_dir() and not any((root / FONT_DIR).iterdir()):
                (root / FONT_DIR).rmdir()
            if keep:
                status(f"Копии для ручного восстановления: {directory}", "Warning")
            raise
    finally:
        if not keep:
            shutil.rmtree(directory)


def verify(root, package):
    if entry_hash(root / I18N, TEXT.name) != digest(package / TEXT):
        return False
    for name in FONTS:
        expected = digest(package / FONT_DIR / name)
        if entry_hash(root / GUI, "theme/fonts/" + name) != expected or digest(root / FONT_DIR / name) != expected:
            return False
    return True


def install(root, package, version, state):
    new = state is None
    if new:
        try:
            if verify(root, package):
                raise RuntimeError("Перевод уже установлен, но исходная копия отсутствует.")
        except (OSError, KeyError):
            pass
        state = create_backup(root)
    validate_backup(root, state)
    try:
        with transaction(root):
            status("Установка текста", "Step")
            replace_entries(root / I18N, {TEXT.name: package / TEXT})
            status("Установка шрифтов", "Step")
            entries = {}
            for name in FONTS:
                source = package / FONT_DIR / name
                atomic_copy(source, root / FONT_DIR / name)
                entries["theme/fonts/" + name] = source
            replace_entries(root / GUI, entries)
            status("Проверка контрольных сумм", "Step")
            if not verify(root, package):
                raise RuntimeError("Контрольные суммы не совпали.")
            state.update(Product=PRODUCT, Version=version, InstalledAt=datetime.datetime.now().astimezone().isoformat(),
                         I18nJarHash=digest(root / I18N), GuiJarHash=digest(root / GUI))
            (root / STATE).write_text(json.dumps(state, ensure_ascii=False, indent=2), encoding="utf-8")
    except BaseException:
        if new and not any(root.glob(".wakfu-transaction-*")):
            remove_backup(root, state)
        raise
    status("Перевод установлен.", "OK")


def restore(root, state):
    if state is None:
        raise RuntimeError("Резервная копия не найдена. Используйте проверку файлов игры.")
    path = validate_backup(root, state)
    with transaction(root):
        atomic_copy(path / "i18n_en.jar", root / I18N)
        atomic_copy(path / "gui.jar", root / GUI)
        if state["TextsFileExisted"]:
            atomic_copy(path / "texts_en.properties", root / TEXT)
        elif (root / TEXT).is_file():
            (root / TEXT).unlink()
        for name in FONTS:
            source = path / "fonts" / name
            target = root / FONT_DIR / name
            if state["FontsDirExisted"] and source.is_file():
                atomic_copy(source, target)
            elif target.is_file():
                target.unlink()
        if not state["FontsDirExisted"] and (root / FONT_DIR).is_dir() and not any((root / FONT_DIR).iterdir()):
            (root / FONT_DIR).rmdir()
        if (root / STATE).exists():
            (root / STATE).unlink()
    try:
        remove_backup(root, state)
    except (OSError, RuntimeError) as exc:
        status(f"Исходники восстановлены, резервная копия сохранена: {exc}", "Warning")
        (path / ".restored").touch()
    status("Оригиналы восстановлены.", "OK")


def version_tuple(value):
    if not re.fullmatch(r"\d+(?:\.\d+){1,3}", value or ""):
        return ()
    return tuple(int(part) for part in value.split("."))


def download(relative, request):
    url = f"{BASE}/{relative.as_posix()}?request={request}"
    with urllib.request.urlopen(url, timeout=60) as response:
        return response.read()


def main():
    parser = argparse.ArgumentParser(description=PRODUCT)
    parser.add_argument("--game-path")
    parser.add_argument("--action", choices=("install", "restore"))
    parser.add_argument("--remote", action="store_true", help=argparse.SUPPRESS)
    args = parser.parse_args()
    print(PRODUCT)
    root = select_game(args.game_path)
    if root is None:
        return
    validate_game(root)
    status(f"WAKFU найдена: {root}", "OK")
    state = read_state(root) or find_backup(root)
    if state:
        validate_backup(root, state)
        for key, relative in (("I18nJarHash", I18N), ("GuiJarHash", GUI)):
            if key in state and digest(root / relative) != state[key]:
                raise RuntimeError("Файлы игры изменились после установки перевода. Не применяйте старую копию: сначала проверьте оригиналы в Steam или лаунчере.")
    local = Path(__file__).resolve().parent
    request = uuid.uuid4().hex
    version = ""
    if args.action != "restore":
        try:
            version = (download(Path("app/version"), request).decode("utf-8-sig") if args.remote
                       else (local / "app/version").read_text(encoding="utf-8-sig")).strip()
            if not version_tuple(version):
                raise ValueError("Некорректная версия пакета")
        except (OSError, ValueError):
            if not state or args.action == "install":
                raise
            status("Не удалось проверить версию пакета.", "Warning")
    if args.action:
        action = args.action
    else:
        installed = state.get("Version") if state else None
        if state:
            status(f"Установленная версия: {installed or 'неизвестна'}")
        else:
            status("Русификатор не установлен.")
        if version:
            status(f"Версия пакета: {version}")
        update = bool(state and version and version_tuple(version) > version_tuple(installed))
        action = "install" if not state or update else "restore"
        label = "Обновить русификатор" if update else ("Установить русификатор" if not state else "Восстановить оригиналы")
        default = "1" if action == "install" else "0"
        print(f"  1. {label}\n  0. Выход")
        choice = ask(f"Выберите действие [{default}]:") or default
        if choice == "0":
            return
        if choice != "1":
            raise RuntimeError("Неизвестный пункт меню.")
    assert_closed(root)
    if action == "restore":
        restore(root, state)
        return
    if not version:
        raise RuntimeError("Не удалось получить версию пакета.")
    with tempfile.TemporaryDirectory(prefix="wakfu-package-") as directory:
        package_root = Path(directory) if args.remote else local
        if args.remote:
            for relative in PACKAGE_FILES:
                status(f"Загрузка {relative}", "Step")
                destination = package_root / relative
                destination.parent.mkdir(parents=True, exist_ok=True)
                destination.write_bytes(download(relative, request))
            if (package_root / "app/version").read_text(encoding="utf-8-sig").strip() != version:
                raise RuntimeError("Версия изменилась во время загрузки. Повторите запуск.")
        for relative in PACKAGE_FILES:
            if not (package_root / relative).is_file():
                raise RuntimeError(f"В пакете отсутствует {relative}")
        assert_closed(root)
        install(root, package_root / "app", version, state)


if __name__ == "__main__":
    try:
        main()
    except (Exception, KeyboardInterrupt) as exc:
        status(str(exc) or "Операция отменена.", "Error")
        sys.exit(1)
