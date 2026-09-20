#!/usr/bin/env python3
"""lua-natic: prepare a local, user-supplied game. No game files ship with this program."""

import argparse
from contextlib import contextmanager
import base64
import hashlib
from functools import lru_cache
from http.client import IncompleteRead
import io
import json
import os
import plistlib
from branding import ICONS, choose_icon, install_artwork, set_windows_icon
from pathlib import Path, PurePosixPath
import re
import shlex
import shutil
import stat
import subprocess
import sys
import tarfile
import tempfile
import textwrap
import time
from urllib.error import HTTPError, URLError
from urllib.parse import quote, urlparse
from urllib.request import Request, urlopen, build_opener, HTTPRedirectHandler, HTTPDefaultErrorHandler
import zipfile


ROOT = Path(__file__).resolve().parent
MODULES = ("runtime", "patches", "filesystem", "regex", "toml", "compatibility", "drag_targets", "tap_inspect", "mobile_buttons", "touch_input", "banner_touch", "crash_info", "joker_display_rendering", "joker_display_settings", "backgrounds", "mod_storage", "mod_archive", "mod_network", "mod_worker", "mod_manager", "mod_manager_ui", "mod_json", "main_menu", "user_data", "save_backups", "mod_profiles", "shortcuts")
GAME_DIRS = {"engine", "functions", "localization", "resources"}
NATIVE_SUFFIXES = {".dll", ".dylib", ".so", ".exe", ".nro", ".nsp", ".xci"}
MAX_DOWNLOAD = 128 * 1024 * 1024
MAX_EXPANDED = 1024 * 1024 * 1024


# ---------------------------------------------------------------------------
# Console presentation helpers. Purely cosmetic: nothing here reads or writes
# game/mod files, touches the network, or changes any decision the installer
# makes. Colors are only ever applied on an interactive, capable terminal and
# fall back to plain ASCII everywhere else (piped output, log files, dumb
# terminals, legacy Windows consoles), so behavior for non-interactive use
# (including `desktop.py` driving this module programmatically) is unchanged.
# ---------------------------------------------------------------------------

def _windows_ansi_ready():
    if os.name != "nt":
        return True
    try:
        import ctypes
        kernel = ctypes.windll.kernel32
        handle = kernel.GetStdHandle(-11)
        mode = ctypes.c_ulong()
        if not kernel.GetConsoleMode(handle, ctypes.byref(mode)):
            return False
        return bool(kernel.SetConsoleMode(handle, mode.value | 0x0004))
    except (ImportError, AttributeError, OSError):
        return False


COLOR = bool(
    sys.stdout.isatty()
    and os.environ.get("NO_COLOR") is None
    and os.environ.get("TERM") != "dumb"
    and _windows_ansi_ready()
)


def _paint(code):
    if not COLOR:
        return lambda text: text
    return lambda text: "\033[" + code + "m" + text + "\033[0m"


bold = _paint("1")
dim = _paint("2")
red = _paint("31")
green = _paint("32")
yellow = _paint("33")
cyan = _paint("36")


def heading(text):
    """A short, bold section title with a rule underneath sized to match."""
    return "\n" + bold(text) + "\n" + cyan("-" * max(len(text), 8))


def banner(title, subtitle=""):
    line = cyan("=" * max(len(title), len(subtitle), 8))
    parts = [line, bold(title)]
    if subtitle:
        parts.append(dim(subtitle))
    parts.append(line)
    return "\n" + "\n".join(parts)


def note(text):
    return dim(text)


def good(text):
    return green(text)


def warn(text):
    return yellow(text)


def bad(text):
    return red(text)


LOCAL_MOD_WARNING = ('Manually added mods may work, but compatibility with Lua-natic is not guaranteed. '
           'Their dependencies are not installed automatically. Only add mods you trust; '
           'mods can execute code when the game starts.')
LOCAL_MOD_CATALOG_IDS = {'HandyBalatro': 'Handy', 'Banner': 'banner', 'LN-Wildcard': 'luanatic'}


def local_mod_metadata(source, api):
    if source.is_dir():
        if all((source / 'src' / name).is_file() for name in ('core.lua', 'index.lua', 'utils.lua')):
            return {'id': 'Steamodded', 'name': 'Steamodded', 'version': 'local'}
        candidates = []
        for path in sorted(source.iterdir()):
            if path.is_symlink() or not path.is_file() or api.ignored(path.name):
                continue
            if path.suffix.lower() == '.json' and path.stat().st_size <= 1024 * 1024:
                try:
                    data = json.loads(path.read_text(encoding='utf-8-sig'))
                except (ValueError, UnicodeError):
                    continue
                if isinstance(data, dict) and isinstance(data.get('id'), str) and ('name' in data or 'main_file' in data):
                    candidates.append({'id': data['id'], 'name': str(data.get('name', data['id'])),
                                       'version': str(data.get('version', 'local'))})
        if candidates:
            if len({item['id'].casefold() for item in candidates}) != 1:
                raise ValueError('Contains multiple mod IDs; put each mod in its own folder.')
            return candidates[0]
        files = [path for path in sorted(source.iterdir()) if path.suffix.lower() == '.lua']
    else:
        files = [source]
    found = []
    for path in files:
        if path.is_symlink() or not path.is_file() or api.ignored(path.name):
            continue
        with path.open('r', encoding='utf-8-sig', errors='replace') as stream:
            header = stream.read(65536)
        fields = dict(re.findall(r'(?m)^---\s*MOD_(ID|NAME|VERSION):\s*([^\r\n]+)', header))
        if fields.get('ID'):
            found.append({'id': fields['ID'].strip(), 'name': fields.get('NAME', fields['ID']).strip(),
                          'version': fields.get('VERSION', 'local').strip()})
    if found:
        if len({item['id'].casefold() for item in found}) != 1:
            raise ValueError('Contains multiple mod IDs; put each mod in its own folder.')
        return found[0]
    if source.is_dir() and ((source / 'lovely.toml').is_file()
                           or any((source / 'lovely').glob('*.toml'))):
        name = re.sub(r'[^A-Za-z0-9_-]', '_', source.name)
        return {'id': 'patch_' + name, 'name': source.name, 'version': 'Lovely patches'}
    return None


def local_mod_mod_root(source, api):
    for _ in range(4):
        data = local_mod_metadata(source, api)
        if data:
            if not re.fullmatch(r'[A-Za-z0-9_-]{1,128}', data['id']):
                raise ValueError('Unsupported mod ID: ' + data['id'])
            return source, data
        if not source.is_dir():
            break
        folders = [item for item in source.iterdir()
                   if item.is_dir() and not item.is_symlink() and not api.ignored(item.name)]
        if len(folders) != 1:
            break
        source = folders[0]
    raise ValueError('No mod metadata found. Use one mod folder/ZIP, or a Lua file with a MOD_ID header.')


@contextmanager
def local_mod_prepared(path, api):
    if path.is_symlink():
        raise ValueError('Symlinks are not supported: ' + str(path))
    if not path.exists():
        raise ValueError('Mod was removed; rescan before installing: ' + str(path))
    if path.is_file() and path.suffix.lower() == '.zip':
        with tempfile.TemporaryDirectory(prefix='lua-natic-mod-') as temporary:
            root = Path(temporary) / path.stem
            root.mkdir()
            total = 0
            with zipfile.ZipFile(path) as archive:
                if len(archive.infolist()) > 50000:
                    raise ValueError('Mod ZIP contains too many files.')
                for member in archive.infolist():
                    parts = api.safe_parts(member.filename)
                    if not parts or any(api.ignored(part) for part in parts):
                        continue
                    mode = stat.S_IFMT(member.external_attr >> 16)
                    if mode not in (0, stat.S_IFREG, stat.S_IFDIR):
                        raise ValueError('Links and special files are not supported in mod ZIPs.')
                    total += member.file_size
                    if total > api.MAX_EXPANDED:
                        raise ValueError('Mod ZIP exceeds the extraction limit.')
                    if Path(parts[-1]).suffix.lower() in api.NATIVE_SUFFIXES:
                        continue
                    target = root.joinpath(*parts)
                    if member.is_dir():
                        target.mkdir(parents=True, exist_ok=True)
                    else:
                        target.parent.mkdir(parents=True, exist_ok=True)
                        with archive.open(member) as src, target.open('xb') as dst:
                            shutil.copyfileobj(src, dst)
            yield local_mod_mod_root(root, api)
    elif path.is_dir() or path.suffix.lower() == '.lua':
        yield local_mod_mod_root(path, api)
    else:
        raise ValueError('Use a mod folder, .zip, or .lua file.')


def local_mod_scan(folder, api, reserved=()):
    if folder.is_symlink() or (folder.exists() and not folder.is_dir()):
        raise ValueError('The local mods path must be a normal folder: ' + str(folder))
    results, notices, seen = [], [], set()
    if not folder.exists():
        return results, notices
    blocked = {LOCAL_MOD_CATALOG_IDS.get(name, name).casefold() for name in reserved} | {'steamodded'}
    for path in sorted(folder.iterdir(), key=lambda item: item.name.casefold()):
        if api.ignored(path.name) or path.name.startswith('.'):
            continue
        try:
            with local_mod_prepared(path, api) as (_, data):
                key = data['id'].casefold()
                if key in blocked:
                    notices.append(path.name + ': skipped; the installer already supplies ' + data['id'] + '.')
                    continue
                if key in seen:
                    notices.append(path.name + ': duplicate mod ID ' + data['id'] + '; keep one copy and rescan.')
                    continue
                seen.add(key)
                results.append(dict(data, path=str(path)))
        except (OSError, ValueError, zipfile.BadZipFile, RuntimeError) as error:
            notices.append(path.name + ': ' + str(error))
    return results, notices


def local_mod_choose(folder, api, reserved=(), interactive=False, create=True):
    if folder.is_symlink() or (folder.exists() and not folder.is_dir()):
        raise ValueError('The local mods path must be a normal folder: ' + str(folder))
    if create:
        folder.mkdir(parents=True, exist_ok=True)
    disabled = set()
    while True:
        items, notices = local_mod_scan(folder, api, reserved)
        print(heading('Local mods') + '\n' + note(str(folder)))
        print('Drop mod folders, ZIPs or Lua files here. Native libraries are not included.')
        print(warn('! ') + LOCAL_MOD_WARNING)
        for notice in notices:
            print('  ' + warn('! ') + notice)
        if not interactive:
            for item in items:
                print('  ' + good('+ ') + item['name'] + note(' (' + item['version'] + ')'))
            return items
        while True:
            if not items:
                print('  ' + note('No additional mods detected.'))
            for number, item in enumerate(items, 1):
                mark = ' ' if item['path'] in disabled else 'x'
                print(f" {number}. [{mark}] {item['name']}" + note(' (' + item['version'] + ')'))
            print(note('R: rescan | O: open folder | A: all | N: none | Enter: continue | Q: cancel'))
            answer = input(bold('Number: ') + '> ').strip().lower()
            if answer == 'o':
                open_folder(folder)
                continue
            if answer == 'r':
                break
            if answer in ('', 'c'):
                return [item for item in items if item['path'] not in disabled]
            if answer == 'q':
                raise SystemExit(0)
            if answer == 'a':
                disabled.clear()
            elif answer == 'n':
                disabled.update(item['path'] for item in items)
            elif answer.isdecimal() and 1 <= int(answer) <= len(items):
                path = items[int(answer) - 1]['path']
                if path in disabled:
                    disabled.remove(path)
                else:
                    disabled.add(path)
            else:
                print(bad('Choose a listed number, R, O, A, N, Enter or Q.'))


def local_mod_install(items, destination, api):
    records = []
    existing = {item.name.casefold() for item in destination.iterdir()}
    for item in items:
        with local_mod_prepared(Path(item['path']), api) as (source, data):
            if data['id'] != item['id'] or data['version'] != item['version']:
                raise ValueError('Local mod metadata changed; rescan: ' + item['path'])
            if data['id'].casefold() in existing:
                raise ValueError('Refusing to overwrite an installed mod: ' + data['id'])
            target = destination / data['id']
            if source.is_dir():
                api.copy_tree(source, target)
            else:
                target.mkdir()
                shutil.copyfile(source, target / source.name)
            existing.add(data['id'].casefold())
            records.append(dict(item, directory=data['id'], source='local'))
            print('  ' + good('+ Added local mod: ') + data['name'])
    return records


DOWNLOAD_SETTINGS = {'timeout': 60, 'retries': 3, 'force': False}
TRANSFER_STATS = {'cache_hits': 0, 'downloads': 0, 'bytes': 0}


def format_bytes(size):
    value = float(size)
    for unit in ('B', 'KiB', 'MiB', 'GiB', 'TiB'):
        if value < 1024 or unit == 'TiB':
            return f'{value:.1f} {unit}'
        value /= 1024


def format_duration(seconds):
    seconds = max(0, int(seconds))
    minutes, seconds = divmod(seconds, 60)
    return f'{minutes}m {seconds:02}s' if minutes else f'{seconds}s'


def atomic_json(path, value):
    path = Path(path)
    path.parent.mkdir(parents=True, exist_ok=True)
    name = None
    try:
        with tempfile.NamedTemporaryFile(mode='w', encoding='utf-8', dir=path.parent,
                                         prefix='.' + path.name + '-', delete=False) as stream:
            name = stream.name
            json.dump(value, stream, indent=2)
            stream.write('\n')
            stream.flush()
            os.fsync(stream.fileno())
        os.replace(name, path)
    finally:
        if name and os.path.exists(name):
            os.unlink(name)


def load_catalog():
    path = ROOT / 'cache' / 'mods' / 'mod-sources.json'
    try:
        catalog = json.loads(path.read_text(encoding='utf-8'))
    except (OSError, ValueError) as error:
        raise ValueError(f'Cannot read the mod catalog at {path}: {error}') from error
    if not isinstance(catalog, dict) or any(not isinstance(catalog.get(key), list) for key in ('core', 'extras')):
        raise ValueError('The mod catalog needs core and extras lists.')
    entries = catalog['core'] + catalog['extras']
    seen = set()
    for entry in entries:
        if not isinstance(entry, dict):
            raise ValueError('Every catalog entry must be an object.')
        name, repo = entry.get('directory', ''), entry.get('repository', '')
        if not isinstance(name, str) or not re.fullmatch(r'[A-Za-z0-9_-]{1,128}', name):
            raise ValueError('Invalid catalog mod folder: ' + repr(name))
        if name.casefold() in seen:
            raise ValueError('Duplicate catalog mod folder: ' + name)
        seen.add(name.casefold())
        if not isinstance(repo, str) or not re.fullmatch(r'[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+', repo):
            raise ValueError('Invalid repository for ' + name)
        if not entry.get('unavailable_reason') and not (entry.get('ref') or entry.get('tree')):
            raise ValueError('Missing revision for ' + name)
        if not isinstance(entry.get('requires', []), list) or not all(isinstance(dep, str) for dep in entry.get('requires', [])):
            raise ValueError('Invalid dependencies for ' + name)
    names = {entry['directory'] for entry in entries}
    if 'Steamodded' not in names:
        raise ValueError('The catalog must include Steamodded.')
    for entry in entries:
        missing = set(entry.get('requires', [])) - names
        if missing:
            raise ValueError(entry['directory'] + ': missing catalog dependencies ' + ', '.join(sorted(missing)))
    return catalog


def preset_mods(name, catalog):
    entries = catalog['core'] + catalog['extras']
    if name == 'all':
        names = [item['directory'] for item in entries]
    elif name == 'core':
        names = [item['directory'] for item in catalog['core']]
    elif name == 'standard':
        preferred = {'Steamodded', 'JokerDisplay', 'HandyBalatro', 'CardSleeves', 'Banner', 'Saturn'}
        names = [item['directory'] for item in entries if item['directory'] in preferred]
    else:
        names = ['Steamodded']
    return resolve_mods(names, entries)


def toggle_mod(selected, name, entries):
    entry = next(item for item in entries if item['directory'] == name)
    if name == 'Steamodded':
        return selected, 'Steamodded is required.'
    if entry.get('unavailable_reason'):
        return selected, entry['unavailable_reason']
    if name in selected:
        remaining = selected - {name}
        dependents = [other for other in sorted(remaining) if name in resolve_mods([other], entries)]
        if dependents:
            return selected, 'Deselect ' + ', '.join(dependents) + ' first; they require ' + name + '.'
        return remaining, 'Deselected ' + name + '.'
    updated = resolve_mods(selected | {name}, entries)
    dependencies = sorted(updated - selected - {name})
    return updated, ('Also selected: ' + ', '.join(dependencies)) if dependencies else 'Selected ' + name + '.'


def locate_game_source(source):
    source = Path(source)
    if source.is_symlink():
        raise ValueError('Choose the actual game, not a symbolic link: ' + str(source))
    if source.is_dir() and source.suffix.lower() == '.app':
        resources = source / 'Contents' / 'Resources'
        candidates = [resources / 'Balatro.love', resources / 'game.love', resources / 'game', source / 'game']
        found = [path for path in candidates if path.exists()]
        if len(found) != 1:
            raise ValueError('Could not identify one game inside this app. Select its game folder or .love file directly.')
        source = found[0]
    if source.is_symlink():
        raise ValueError('The game payload must not be a symbolic link: ' + str(source))
    return source


def open_folder(path):
    path = Path(path).resolve()
    if sys.platform == 'darwin':
        subprocess.Popen(['open', str(path)])
    elif os.name == 'nt':
        os.startfile(str(path))
    elif shutil.which('xdg-open'):
        subprocess.Popen(['xdg-open', str(path)], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    else:
        print(str(path))


def installer_version():
    return (ROOT / "VERSION").read_text(encoding="utf-8").strip()


def ignored(name):
    return (name.startswith("._") or name in {".DS_Store", "__MACOSX", ".git", ".github"}
            or name.casefold() in {"os x appicon.icns", "os x appicon.appiconset"})


def safe_parts(name):
    if "\\" in name or "\x00" in name:
        raise ValueError("Unsafe archive filename")
    p = PurePosixPath(name)
    if p.is_absolute() or ".." in p.parts or any(":" in part for part in p.parts):
        raise ValueError("Archive path escapes destination")
    return p.parts


def copy_tree(source, destination):
    destination.mkdir(parents=True, exist_ok=True)
    for entry in source.iterdir():
        if ignored(entry.name):
            continue
        if entry.is_symlink():
            raise ValueError("Symlinks are not supported in game/mod inputs: " + str(entry))
        target = destination / entry.name
        if entry.is_dir():
            copy_tree(entry, target)
        elif entry.is_file() and entry.suffix.lower() not in NATIVE_SUFFIXES:
            shutil.copyfile(entry, target)  # Do not copy macOS extended attributes.


def game_member(parts):
    if not parts or any(ignored(part) for part in parts):
        return False
    if parts[0] in GAME_DIRS:
        return Path(parts[-1]).suffix.lower() not in NATIVE_SUFFIXES
    return len(parts) == 1 and (
        parts[0] == "version.jkr"
        or (parts[0].endswith(".lua") and parts[0] != "mod_bootstrap.lua")
    )


def copy_game(source, stage):
    source = locate_game_source(source)
    if source.is_dir():
        for name in ("main.lua", "game.lua", "conf.lua"):
            if not (source / name).is_file():
                raise ValueError("Missing game file: " + name)
        for entry in source.iterdir():
            if not game_member((entry.name,)):
                continue
            if entry.is_symlink():
                raise ValueError("Game input contains a symlink: " + str(entry))
            if entry.is_dir():
                copy_tree(entry, stage / entry.name)
            elif entry.is_file():
                shutil.copyfile(entry, stage / entry.name)
        # Reusing an existing portable build is explicit and local only.
        original = source / "portable_loader" / "base_main.lua"
        if original.is_file():
            if original.is_symlink():
                raise ValueError("Original entrypoint must not be a symlink")
            shutil.copyfile(original, stage / "main.lua")
        return
    if not source.is_file() or not zipfile.is_zipfile(source):
        raise ValueError("Expected a game directory or ZIP-compatible game archive")
    with zipfile.ZipFile(source) as archive:
        names = set(archive.namelist())
        prefixes = sorted({
            name[:-len("main.lua")] for name in names
            if (name == "main.lua" or name.endswith("/main.lua"))
            and name[:-len("main.lua")] + "game.lua" in names
            and name[:-len("main.lua")] + "conf.lua" in names
        })
        if len(prefixes) != 1:
            raise ValueError("Archive must contain exactly one game root")
        prefix = prefixes[0]
        total = 0
        for member in archive.infolist():
            if not member.filename.startswith(prefix):
                continue
            relative = member.filename[len(prefix):]
            parts = safe_parts(relative)
            portable_original = relative == "portable_loader/base_main.lua"
            if not game_member(parts) and not portable_original:
                continue
            if stat.S_ISLNK(member.external_attr >> 16):
                raise ValueError("Archive symlinks are not supported")
            target = stage.joinpath(*parts)
            if member.is_dir():
                target.mkdir(parents=True, exist_ok=True)
                continue
            total += member.file_size
            if total > MAX_EXPANDED:
                raise ValueError("Game archive exceeds the 1 GiB extraction limit")
            target.parent.mkdir(parents=True, exist_ok=True)
            with archive.open(member) as src, target.open("wb") as dst:
                shutil.copyfileobj(src, dst)
        original = stage / "portable_loader" / "base_main.lua"
        if original.is_file():
            shutil.copyfile(original, stage / "main.lua")


class GithubRedirect(HTTPRedirectHandler):
    def redirect_request(self, request, fp, code, msg, headers, newurl):
        if urlparse(newurl).scheme != 'https':
            raise ValueError('Refusing an insecure download redirect.')
        redirected = super().redirect_request(request, fp, code, msg, headers, newurl)
        if redirected and urlparse(newurl).hostname != 'api.github.com':
            redirected.remove_header('Authorization')
        return redirected


class GithubHTTPErrorHandler(HTTPDefaultErrorHandler):
    def http_error_default(self, request, response, code, message, headers):
        if urlparse(request.full_url).hostname == 'api.github.com':
            if code in (403, 429) and (code == 429 or headers.get('X-RateLimit-Remaining') == '0'):
                response.close()
                raise ValueError('GitHub download limit reached. Wait before retrying. '
                                 'Signing in with gh auth login can increase the API limit.')
            if request.has_header('Authorization') and code in (401, 403, 404):
                response.close()
                if code == 401:
                    raise ValueError('GitHub sign-in has expired or is invalid. Run gh auth login, '
                                     'or update GH_TOKEN, then try again.')
                raise ValueError('GitHub could not access this private mod or revision. '
                                 'Check that your GitHub account can open the repository, '
                                 'or deselect the mod and build without it.')
        return super().http_error_default(request, response, code, message, headers)


@lru_cache(maxsize=1)
def github_token():
    token = os.environ.get('GH_TOKEN') or os.environ.get('GITHUB_TOKEN')
    if not token and shutil.which('gh'):
        try:
            result = subprocess.run(['gh', 'auth', 'token', '--hostname', 'github.com'],
                                    capture_output=True, text=True, timeout=10)
            if result.returncode == 0:
                token = result.stdout.strip()
        except (OSError, subprocess.TimeoutExpired):
            pass
    return token


def download(url, private=False):
    if urlparse(url).scheme != 'https':
        raise ValueError('Downloads must use HTTPS.')
    headers = {'User-Agent': 'lua-natic-installer/' + installer_version()}
    host = urlparse(url).hostname
    token = github_token() if host == 'api.github.com' else None
    if private and host != 'api.github.com':
        raise ValueError('Private downloads must use the GitHub API.')
    if private and not token:
        raise ValueError('A selected mod is private. Sign in with gh auth login, set GH_TOKEN, or deselect it.')
    if token:
        headers['Authorization'] = 'Bearer ' + token
    opener = build_opener(GithubRedirect(), GithubHTTPErrorHandler())
    attempts = DOWNLOAD_SETTINGS['retries']
    for attempt in range(attempts):
        started = time.monotonic()
        try:
            with opener.open(Request(url, headers=headers), timeout=DOWNLOAD_SETTINGS['timeout']) as response:
                length = response.headers.get('Content-Length', '')
                expected = int(length) if length.isdecimal() else None
                if expected is not None and expected > MAX_DOWNLOAD:
                    raise ValueError('Download exceeds the 128 MiB limit')
                chunks, received, last_update = [], 0, 0.0
                while True:
                    chunk = response.read(min(256 * 1024, MAX_DOWNLOAD + 1 - received))
                    if not chunk:
                        break
                    chunks.append(chunk)
                    received += len(chunk)
                    if received > MAX_DOWNLOAD:
                        raise ValueError('Download exceeds the 128 MiB limit')
                    elapsed = max(0.01, time.monotonic() - started)
                    if sys.stdout.isatty() and time.monotonic() - last_update > 0.25:
                        speed = received / elapsed
                        if expected:
                            percent = min(100, received * 100 / expected)
                            progress = f'{percent:5.1f}%  {format_bytes(received)} / {format_bytes(expected)}'
                            eta = '  ETA ' + format_duration((expected - received) / max(1, speed))
                        else:
                            progress, eta = format_bytes(received), ''
                        line = '  ' + progress + '  ' + format_bytes(speed) + '/s' + eta
                        width = max(20, shutil.get_terminal_size((80, 24)).columns - 1)
                        print('\r' + line[:width].ljust(width), end='', flush=True)
                        last_update = time.monotonic()
                if sys.stdout.isatty():
                    print()
                if expected is not None and received != expected:
                    raise URLError('Download ended early')
                TRANSFER_STATS['downloads'] += 1
                TRANSFER_STATS['bytes'] += received
                return b''.join(chunks)
        except (URLError, TimeoutError, ConnectionError, IncompleteRead) as error:
            retryable = not isinstance(error, HTTPError) or error.code in {408, 429, 500, 502, 503, 504}
            if not retryable or attempt + 1 == attempts:
                raise OSError('Download failed after ' + str(attempt + 1) + ' attempt(s): ' + str(error)
                              + '. Completed downloads remain cached; rerun the same build to retry.') from error
            delay = min(8, 2 ** attempt)
            print('\n  ' + warn(f'Download interrupted. Retry {attempt + 2}/{attempts} in {delay}s.'), flush=True)
            time.sleep(delay)


def unpack_mod(data, destination):
    total = 0
    with tarfile.open(fileobj=io.BytesIO(data), mode="r:gz") as archive:
        for member in archive:
            parts = safe_parts(member.name)
            if len(parts) <= 1:
                continue
            parts = parts[1:]  # GitHub tarballs have one enclosing directory.
            if any(ignored(part) for part in parts):
                continue
            if not member.isdir() and not member.isfile():
                raise ValueError("Mod archive contains a link or special file")
            if Path(parts[-1]).suffix.lower() in NATIVE_SUFFIXES:
                continue
            target = destination.joinpath(*parts)
            if member.isdir():
                target.mkdir(parents=True, exist_ok=True)
                continue
            total += member.size
            if total > MAX_EXPANDED:
                raise ValueError("Mod archive exceeds extraction limit")
            target.parent.mkdir(parents=True, exist_ok=True)
            with archive.extractfile(member) as src, target.open("wb") as dst:
                shutil.copyfileobj(src, dst)


def checked_mod_revision(repository, ref, private=False):
    # Always contact upstream, even when this ref already has a cached archive.
    print("  " + note("Checking " + repository + " @ " + ref + "..."), flush=True)
    url = "https://api.github.com/repos/" + repository + "/commits/" + quote(ref, safe="")
    try:
        result = json.loads(download(url, private=private))
    except OSError as error:
        raise OSError("Could not check " + repository + " @ " + ref
                      + ". Cached mods were not used without a version check. " + str(error)) from error
    revision = result.get("sha") if isinstance(result, dict) else None
    if not isinstance(revision, str) or not re.fullmatch(r"[0-9a-f]{40,64}", revision):
        raise ValueError("GitHub returned an invalid revision for " + repository)
    return revision


def cached_mod_download(url, repository, revision, filename, private=False):
    parts = safe_parts(repository)
    if len(parts) != 2 or not re.fullmatch(r"[0-9a-f]{40,64}", revision):
        raise ValueError("Invalid mod cache identity")
    if len(safe_parts(filename)) != 1:
        raise ValueError("Invalid mod cache filename")
    directory = ROOT / "cache" / "mods" / parts[0] / parts[1] / revision
    payload = directory / filename
    metadata = directory / (filename + ".json")
    identity = {"url": url, "repository": repository, "revision": revision}
    try:
        info = json.loads(metadata.read_text(encoding="utf-8"))
        if (not DOWNLOAD_SETTINGS["force"] and isinstance(info, dict) and all(info.get(key) == value for key, value in identity.items())
                and payload.stat().st_size <= MAX_DOWNLOAD):
            data = payload.read_bytes()
            if hashlib.sha256(data).hexdigest() == info.get("sha256"):
                TRANSFER_STATS['cache_hits'] += 1
                print("  " + good("Using cached ") + repository + note(" (" + revision[:12] + ")"), flush=True)
                return data
    except (OSError, ValueError):
        pass

    data = download(url, private=private)
    info = dict(identity, sha256=hashlib.sha256(data).hexdigest())
    try:
        directory.mkdir(parents=True, exist_ok=True)
        # Publish completed files only; interrupted downloads never become hits.
        with tempfile.TemporaryDirectory(prefix=".download-", dir=directory) as temporary:
            temporary = Path(temporary)
            (temporary / "payload").write_bytes(data)
            (temporary / "metadata").write_text(json.dumps(info, indent=2) + "\n", encoding="utf-8")
            os.replace(temporary / "payload", payload)
            os.replace(temporary / "metadata", metadata)
    except OSError as error:
        print("  " + warn("Could not save the mod cache; continuing with this download: ") + str(error))
    return data


def install_downloads(selection, mods_dir):
    registry = load_catalog()
    available = registry["core"] + registry["extras"]
    if isinstance(selection, str):
        selection = [item["directory"] for item in (
            available if selection == "all" else registry["core"]
        )]
    selected = resolve_mods(selection, available)
    entries = [item for item in available if item["directory"] in selected]
    records = []
    for position, item in enumerate(entries, 1):
        destination = mods_dir / item["directory"]
        destination.mkdir()
        repo = item["repository"]
        print(f"  {cyan(f'[{position}/{len(entries)}]')} " + bold(item.get("label", item["directory"])), flush=True)
        record = dict(item)
        if "tree" in item:
            print("  " + note("Checking " + repo + " source tree..."), flush=True)
            url = "https://api.github.com/repos/" + repo + "/git/trees/" + item["tree"] + "?recursive=1"
            tree = json.loads(download(url))
            if tree.get("truncated"):
                raise ValueError("Incomplete deck-skin source tree")
            revision = tree.get("sha", "")
            if not re.fullmatch(r"[0-9a-f]{40,64}", revision):
                raise ValueError("GitHub returned an invalid source tree for " + repo)
            record["resolved_tree"] = revision
            blobs = []
            for member in tree["tree"]:
                parts = safe_parts(member["path"])
                if any(ignored(part) for part in parts) or member["type"] != "blob":
                    continue
                if member.get("mode") not in {"100644", "100755"}:
                    raise ValueError("Deck-skin links are not supported")
                url = "https://api.github.com/repos/" + repo + "/git/blobs/" + member["sha"]
                blob = json.loads(cached_mod_download(url, repo, revision, member["sha"] + ".blob"))
                if blob.get("encoding") != "base64":
                    raise ValueError("Unexpected GitHub blob encoding")
                data = base64.b64decode(blob["content"])
                target = destination.joinpath(*parts)
                target.parent.mkdir(parents=True, exist_ok=True)
                target.write_bytes(data)
                blobs.append({"path": member["path"], "sha256": hashlib.sha256(data).hexdigest()})
            record["files"] = blobs
            (destination / "SOURCE.md").write_text(
                "# " + item.get("label", item["directory"]) + "\n\n"
                "Source: https://github.com/" + repo + "\nTree: " + item["tree"] + "\n",
                encoding="utf-8",
            )
        else:
            revision = checked_mod_revision(repo, item["ref"], private=item.get('private', False))
            record["resolved_commit"] = revision
            url = "https://api.github.com/repos/" + repo + "/tarball/" + revision
            data = cached_mod_download(url, repo, revision, "source.tar.gz", private=item.get('private', False))
            unpack_mod(data, destination)
            record["sha256"] = hashlib.sha256(data).hexdigest()
        records.append(record)
    return records


def protect_imports(file, module):
    text = file.read_text(encoding="utf-8")
    quoted = "['\"]" + re.escape(module) + "['\"]"
    pattern = re.compile(
        r"(?m)^(?P<indent>[ \t]*)(?P<binding>(?:local[ \t]+)?[A-Za-z_]\w*)"
        r"[ \t]*=[ \t]*require[ \t]*(?:\([ \t]*" + quoted + r"[ \t]*\)|" + quoted + r")[ \t]*$"
    )

    def replacement(match):
        indent = match["indent"]
        api = "connect" if module == "socket" else "request"
        code = [
            "local __pb_ok, __pb_backend = pcall(require, '" + module + "')",
            "if not __pb_ok or type(__pb_backend) ~= 'table' or type(__pb_backend." + api + ") ~= 'function' then",
            "    print('Optional " + module + " backend unavailable; continuing offline')",
            "    return",
            "end",
            match["binding"] + " = __pb_backend",
        ]
        return "\n".join(indent + line for line in code)

    text, count = pattern.subn(replacement, text)
    file.write_text(text, encoding="utf-8")
    return count


def inject_function_guard(file, pattern, marker, body):
    text = file.read_text(encoding="utf-8")
    if marker in text:
        return "already present"
    text, count = re.subn(pattern, lambda m: m[0] + "\n    -- " + marker + "\n    do\n" + body + "\n    end\n", text, count=1)
    if count != 1:
        raise ValueError("Unsupported mod version: cannot locate guard target in " + file.name)
    file.write_text(text, encoding="utf-8")
    return "installed"


def configure_amulet(mod, stage, report):
    metadata = mod / "smods.json"
    if not metadata.is_file() or json.loads(metadata.read_text(encoding="utf-8")).get("id") != "Amulet":
        return
    bootstrap = mod / "talisman.lua"
    source = bootstrap.read_text(encoding="utf-8")
    marker = "-- Lua-natic: virtual Amulet mounts"
    if marker not in source:
        source, count = re.subn(
            r'\Alocal ffi = require\("ffi"\).*?(?=require\("talisman\.configinit"\))',
            marker + "\n"
            "assert(PORTABLE_LOVELY.mount_alias('talisman', _mod_dir_amulet .. '/talisman'))\n"
            "assert(PORTABLE_LOVELY.mount_alias('big-num', _mod_dir_amulet .. '/big-num'))\n\n",
            source, count=1, flags=re.S,
        )
        if count != 1:
            raise ValueError("Amulet's startup code changed; its portable mount adapter needs updating.")
        bootstrap.write_text(source, encoding="utf-8")
    report.append({"file": str(bootstrap.relative_to(stage)), "portable_mounts": True})

    numbers = mod / "big-num" / "omeganum.lua"
    source = numbers.read_text(encoding="utf-8")
    marker = "-- Lua-natic: table-backed numbers when FFI is unavailable"
    if marker not in source:
        source, imports = re.subn(
            r'local ffi = require\("ffi"\)',
            marker + '\nlocal ffi_available, ffi = pcall(require, "ffi")', source, count=1,
        )
        def portable_storage(match):
            native = match.group(0).replace("local TalismanOmega =", "TalismanOmega =").replace(
                "local TalismanOmega_sizeof =", "TalismanOmega_sizeof =")
            return (
                "local TalismanOmega, TalismanOmega_sizeof\nif ffi_available then\n"
                + native + "\nelse\n"
                "    TalismanOmega = function()\n"
                "        return setmetatable({asize = 0, number = 0, sign = 0, _nan = false, _inf = false}, OmegaMeta)\n"
                "    end\nend"
            )
        source, storage = re.subn(
            r'ffi\.cdef\[\[.*?\]\]\s*local TalismanOmega = ffi\.typeof\("struct TalismanOmega"\)\s*'
            r'local TalismanOmega_sizeof = assert\(ffi\.sizeof\("struct TalismanOmega"\)\)',
            portable_storage, source, count=1, flags=re.S,
        )
        source, copying = re.subn(
            r'ffi\.copy\(n,\s*self,\s*TalismanOmega_sizeof\)',
            "if ffi_available then\n        ffi.copy(n, self, TalismanOmega_sizeof)\n"
            "    else\n        n.asize, n.number, n.sign = self.asize, self.number, self.sign\n"
            "        n._nan, n._inf = self._nan, self._inf\n    end", source, count=1,
        )
        source, metatype = re.subn(
            r'ffi\.metatype\(TalismanOmega,\s*OmegaMeta\)',
            'if ffi_available then ffi.metatype(TalismanOmega, OmegaMeta) end', source, count=1,
        )
        if (imports, storage, copying, metatype) != (1, 1, 1, 1):
            raise ValueError("Amulet's number backend changed; its portable adapter needs updating.")
        numbers.write_text(source, encoding="utf-8")
    report.append({"file": str(numbers.relative_to(stage)), "ffi_optional": True})


def patch_steam(source):
    """Replace the known desktop bootstrap, not arbitrary Steam references."""
    pattern = re.compile(
        r"(?m)^[ \t]*--Steam integration\s*\n[ \t]*local os = love\.system\.getOS\(\)"
        r".*?^[ \t]*G\.STEAM = st\s*\n[ \t]*else\s*\n[ \t]*end", re.S)
    replacement = '''\t-- Lua-natic: Steam is optional in the standalone runtime.
    G.STEAM = nil
    do
        local ok, steam = pcall(require, 'luasteam')
        if ok and type(steam) == 'table' and type(steam.init) == 'function'
            and type(steam.shutdown) == 'function' then
            local initialized, ready = pcall(steam.init, steam)
            if initialized and ready then
                steam.send_control = {last_sent_time = -200, last_sent_stage = -1, force = false}
                G.STEAM = steam
            end
        end
    end'''
    source, count = pattern.subn(lambda _: replacement, source, count=1)
    if not count and re.search(r"require\s*(?:\(\s*)?['\"]luasteam['\"]", source) and 'Steam is optional' not in source:
        raise ValueError('Unrecognised Steam startup block. Please provide this game version before building it.')
    source = re.sub(r'if G\.STEAM then G\.STEAM:shutdown\(\) end',
                    'if G.STEAM and type(G.STEAM.shutdown) == "function" then G.STEAM:shutdown() end', source)
    return source, count


def configure(stage, identity, target=None):
    report = []
    loader = stage / "portable_loader"
    loader.mkdir(exist_ok=True)
    catalog = load_catalog()
    browser_catalog = {}
    for group in ('core', 'extras'):
        browser_catalog[group] = [dict(entry, repo=entry['repository'],
                                       id=LOCAL_MOD_CATALOG_IDS.get(entry['directory'], entry['directory']))
                                  for entry in catalog[group]]
    atomic_json(loader / 'mod-catalog.json', browser_catalog)
    shutil.copyfile(ROOT / "VERSION", loader / "version.txt")
    shutil.copyfile(stage / "main.lua", loader / "base_main.lua")
    original = loader / 'base_main.lua'
    patched, steam_changes = patch_steam(original.read_text(encoding='utf-8'))
    original.write_text(patched, encoding='utf-8')
    report.append({'file': 'portable_loader/base_main.lua', 'optional_steam_bootstrap': steam_changes})
    report.append({"file": "portable_loader/base_main.lua", "https_imports_guarded": protect_imports(loader / "base_main.lua", "https")})
    http = stage / "engine" / "http_manager.lua"
    if http.is_file():
        report.append({"file": "engine/http_manager.lua", "https_imports_guarded": protect_imports(http, "https")})
    for module in MODULES:
        shutil.copyfile(ROOT / "loader" / "portable_loader" / (module + ".lua"), loader / (module + ".lua"))
    shutil.copyfile(ROOT / "loader" / "main.lua", stage / "main.lua")
    with (stage / "conf.lua").open("a", encoding="utf-8") as output:
        output.write(
            "\n-- lua-natic: isolated save identity\n"
            "local portable_original_conf = love.conf\n"
            "function love.conf(t)\n"
            "    if portable_original_conf then portable_original_conf(t) end\n"
            "    t.title = 'Lua-natic'\n"
            "    t.window = t.window or {}\n"
            "    t.window.title = 'Lua-natic'\n"
            "    t.identity = '" + identity + "'\n"
            "    t.appendidentity = true\n"
            "end\n"
        )
    if target == "ios":
        with (stage / "conf.lua").open("a", encoding="utf-8") as output:
            output.write(
                "\n-- Lua-natic: Retina rendering with logical touch coordinates.\n"
                "local lua_natic_retina_conf = love.conf\n"
                "function love.conf(t)\n"
                "    if lua_natic_retina_conf then lua_natic_retina_conf(t) end\n"
                "    t.window = t.window or {}\n"
                "    t.window.highdpi = true\n"
                "    t.window.usedpiscale = true\n"
                "end\n"
            )
        report.append({"file": "conf.lua", "ios_highdpi": True, "ios_usedpiscale": True})
    for mod in (stage / "mods").iterdir():
        if not mod.is_dir() or ignored(mod.name):
            continue
        # Identify Steamodded by its core module layout, not the folder name.
        configure_amulet(mod, stage, report)
        core = mod / "src" / "core.lua"
        logging = mod / "src" / "preflight" / "logging.lua"
        if not logging.is_file():
            logging = mod / "src" / "logging.lua"
        index = mod / "src" / "index.lua"
        utils = mod / "src" / "utils.lua"
        if not all(p.is_file() for p in (core, logging, index, utils)):
            continue
        report.append({"file": str(logging.relative_to(stage)), "socket_imports_guarded": protect_imports(logging, "socket")})
        for name in ("fetch_index", "update_mod_files"):
            body = (
                "        SMODS.index = SMODS.index or {}\n"
                "        sendWarnMessage('Online mod updates are disabled in this portable build', 'Index')\n"
                "        return false"
            )
            state = inject_function_guard(index, r"SMODS\." + name + r"\s*=\s*function\([^\n)]*\)", "lua-natic: offline-" + name, body)
            report.append({"file": str(index.relative_to(stage)), "guard": name, "status": state})
        state = inject_function_guard(
            utils, r"function\s+SMODS\.restart_game\s*\(\s*\)", "lua-natic: manual-restart",
            "        sendWarnMessage('Closing game; please reopen it manually', 'Restart')\n"
            "        love.event.quit()\n"
            "        return",
        )
        report.append({"file": str(utils.relative_to(stage)), "guard": "restart", "status": state})
    return report


def resolve_mods(selection, entries):
    registry = {item["directory"]: item for item in entries}
    # Preserve older commands while installing only the replacement backend.
    selected = {"Amulet" if name == "Talisman" else name for name in selection} | {"Steamodded"}
    # Keep unavailable entries visible in the menu without enabling them.
    # Bulk selection skips them; explicit CLI requests are rejected by desktop.py.
    selected = {name for name in selected if not registry.get(name, {}).get("unavailable_reason")}
    pending = list(selected)
    while pending:
        name = pending.pop()
        if name not in registry:
            raise ValueError("Unknown mod: " + name)
        if registry[name].get("unavailable_reason"):
            raise ValueError(registry[name]["unavailable_reason"])
        for dependency in registry[name].get("requires", []):
            if dependency not in selected:
                selected.add(dependency)
                pending.append(dependency)
    return selected


def choose_mods_plain(initial, entries):
    selected, query = resolve_mods(initial, entries), ''
    catalog = load_catalog()
    while True:
        print(heading('Choose mods') + f'  {len(selected)} selected')
        for number, item in enumerate(entries, 1):
            name = item['directory']
            label = item.get('label', name)
            if query and query not in (name + ' ' + label).casefold():
                continue
            mark = 'x' if name in selected else ' '
            suffix = ' [required]' if name == 'Steamodded' else ' [unavailable]' if item.get('unavailable_reason') else ''
            print(f' {number:2}. [{mark}] {label}{suffix}')
        print(note('Numbers or mod IDs to toggle; comma-separated choices are accepted.'))
        print(note('R: core | S: standard | A: all | N: minimal | /text: filter | Enter: done | Q: cancel'))
        answer = input(bold('> ')).strip()
        command = answer.lower()
        if command == 'q':
            raise KeyboardInterrupt
        if command in {'', 'c'}:
            return [item['directory'] for item in entries if item['directory'] in selected]
        if command in {'r', 's', 'a', 'n'}:
            selected = preset_mods({'r': 'core', 's': 'standard', 'a': 'all', 'n': 'minimal'}[command], catalog)
            continue
        if answer.startswith('/'):
            query = answer[1:].strip().casefold()
            continue
        for token in answer.replace(',', ' ').split():
            if token.isdecimal() and 1 <= int(token) <= len(entries):
                name = entries[int(token) - 1]['directory']
            else:
                name = next((item['directory'] for item in entries if item['directory'].casefold() == token.casefold()), None)
            if not name:
                print(warn('Unknown choice: ' + token))
                continue
            selected, message = toggle_mod(selected, name, entries)
            print(note(message))


def terminal_keys_available():
    if not sys.stdin.isatty() or not sys.stdout.isatty() or os.environ.get("TERM") == "dumb":
        return False
    if os.name == "nt":
        try:
            import ctypes
            kernel = ctypes.windll.kernel32
            handle = kernel.GetStdHandle(-11)
            mode = ctypes.c_ulong()
            return bool(kernel.GetConsoleMode(handle, ctypes.byref(mode))
                        and kernel.SetConsoleMode(handle, mode.value | 4))
        except (ImportError, AttributeError, OSError):
            return False
    try:
        import termios
        termios.tcgetattr(sys.stdin.fileno())
        return True
    except (ImportError, OSError, ValueError):
        return False


def read_menu_key():
    if os.name == "nt":
        import msvcrt
        key = msvcrt.getwch()
        if key in {"\x00", "\xe0"}:
            return {"H": "up", "P": "down"}.get(msvcrt.getwch(), "")
        if key == "\x03":
            raise KeyboardInterrupt
        return key.lower()
    import select
    import termios
    import tty
    fd = sys.stdin.fileno()
    previous = termios.tcgetattr(fd)
    try:
        tty.setcbreak(fd)
        key = os.read(fd, 1).decode("utf-8", errors="ignore")
        if key == "\x1b":
            sequence = b""
            for _ in range(2):
                if select.select([fd], [], [], 0.08)[0]:
                    sequence += os.read(fd, 1)
            return {b"[A": "up", b"[B": "down", b"OA": "up", b"OB": "down"}.get(sequence, "")
        return key.lower()
    finally:
        termios.tcsetattr(fd, termios.TCSADRAIN, previous)


def choose_mods(initial, entries, plain=False):
    size = shutil.get_terminal_size((80, 24))
    if plain or size.columns < 54 or size.lines < 20 or not terminal_keys_available():
        return choose_mods_plain(initial, entries)
    selected = resolve_mods(initial, entries)
    catalog = load_catalog()
    current, notice, query = 0, '', ''
    print('\033[?1049h\033[?25l', end='', flush=True)
    try:
        while True:
            size = shutil.get_terminal_size((80, 24))
            width, height = max(30, size.columns - 2), max(3, size.lines - 14)
            visible = [item for item in entries if query in (item['directory'] + ' ' + item.get('label', '')).casefold()]
            current = min(current, max(0, len(visible) - 1))
            start = max(0, min(current - height // 2, len(visible) - height))
            print('\033[H\033[2J', end='')
            print(bold('LUA-NATIC ' + installer_version()) + ' / Choose mods')
            print(cyan('-' * min(width, 90)))
            print(f'{len(selected)} selected. Steamodded is always included.')
            print(note('Filter: ' + (query or 'all mods')))
            for index in range(start, min(len(visible), start + height)):
                item = visible[index]
                name = item['directory']
                label = item.get('label', name)
                suffix = ' (required)' if name == 'Steamodded' else ' (unavailable)' if item.get('unavailable_reason') else ''
                line = ('>' if index == current else ' ') + ' [' + ('x' if name in selected else ' ') + '] ' + label + suffix
                print(cyan(line[:width]) if index == current else line[:width])
            if not visible:
                print(note('No matching mods. Press / to change the filter.'))
            print()
            if visible:
                item = visible[current]
                print(note(textwrap.shorten(item.get('description', item.get('label', item['directory'])), width=width)))
                print(('Requires: ' + (', '.join(item.get('requires', [])) or 'Lua-natic'))[:width])
            print(note('Up/Down: move | Space: toggle | /: filter | Enter: done'))
            print(note('R: core | S: standard | A: all | N: minimal | Q: cancel'))
            print(warn(textwrap.shorten(notice, width=width)) if notice else '', flush=True)
            key = read_menu_key()
            notice = ''
            if key in {'up', 'k'} and visible:
                current = (current - 1) % len(visible)
            elif key in {'down', 'j'} and visible:
                current = (current + 1) % len(visible)
            elif key in {'\r', '\n', 'c'}:
                return [item['directory'] for item in entries if item['directory'] in selected]
            elif key == 'q':
                raise KeyboardInterrupt
            elif key in {'r', 's', 'a', 'n'}:
                selected = preset_mods({'r': 'core', 's': 'standard', 'a': 'all', 'n': 'minimal'}[key], catalog)
            elif key == '/':
                print('\033[?25h', end='', flush=True)
                query = input('Filter (blank shows all): ').strip().casefold()
                print('\033[?25l', end='', flush=True)
                current = 0
            elif key == ' ' and visible:
                selected, notice = toggle_mod(selected, visible[current]['directory'], entries)
    finally:
        print('\033[?25h\033[?1049l', end='', flush=True)


def prompt_path(label, default=None):
    suffix = note(f' [{default}]') if default else ''
    raw = input(bold(label) + suffix + ': ').strip()
    if raw.lower() in {'q', 'quit', 'cancel'}:
        raise KeyboardInterrupt
    if not raw:
        if default is None:
            raise ValueError('Please enter a path, or Q to cancel.')
        raw = str(default)
    return path_value(raw)


def validate_game_path(source):
    actual = locate_game_source(source)
    total, count = 0, 0
    if actual.is_dir():
        required = ('main.lua', 'game.lua', 'conf.lua')
        missing = [name for name in required if not (actual / name).is_file()]
        missing += [name + '/' for name in sorted(GAME_DIRS) if not (actual / name).is_dir()]
        if missing:
            raise ValueError('Not a complete game folder; missing ' + ', '.join(missing))
        for entry in actual.iterdir():
            if not game_member((entry.name,)):
                continue
            if entry.is_symlink():
                raise ValueError('Game files must not be symbolic links: ' + str(entry))
            if entry.is_file():
                total += entry.stat().st_size
                count += 1
            elif entry.is_dir():
                for parent, directories, files in os.walk(entry):
                    directories[:] = [name for name in directories if not ignored(name)]
                    for name in directories + files:
                        path = Path(parent) / name
                        if ignored(name):
                            continue
                        if path.is_symlink():
                            raise ValueError('Game files must not be symbolic links: ' + str(path))
                        if path.is_file() and path.suffix.lower() not in NATIVE_SUFFIXES:
                            total += path.stat().st_size
                            count += 1
        return {'payload': str(actual), 'files': count, 'bytes': total, 'kind': 'folder'}
    if not actual.is_file() or not zipfile.is_zipfile(actual):
        raise ValueError('Choose a game folder, .love/.zip archive, fused Windows .exe, or macOS .app.')
    with zipfile.ZipFile(actual) as archive:
        members = archive.infolist()
        if len(members) > 100000:
            raise ValueError('Game archive contains too many entries.')
        names = set(archive.namelist())
        prefixes = {name[:-8] for name in names if (name == 'main.lua' or name.endswith('/main.lua'))
                    and name[:-8] + 'game.lua' in names and name[:-8] + 'conf.lua' in names}
        if len(prefixes) != 1:
            raise ValueError('This archive does not contain one complete game. Choose the original game rather than a mod ZIP.')
        prefix = prefixes.pop()
        missing = [directory for directory in sorted(GAME_DIRS)
                   if not any(name.startswith(prefix + directory + '/') for name in names)]
        if missing:
            raise ValueError('Game archive is missing: ' + ', '.join(missing))
        seen = set()
        for member in members:
            if not member.filename.startswith(prefix):
                continue
            relative = member.filename[len(prefix):]
            parts = safe_parts(relative)
            if not game_member(parts) and relative != 'portable_loader/base_main.lua':
                continue
            key = '/'.join(parts).casefold().rstrip('/')
            if key in seen:
                raise ValueError('Duplicate game archive path: ' + relative)
            seen.add(key)
            if member.flag_bits & 1 or stat.S_IFMT(member.external_attr >> 16) not in (0, stat.S_IFREG, stat.S_IFDIR):
                raise ValueError('Encrypted entries, links, and special files are not supported in game archives.')
            if not member.is_dir():
                total += member.file_size
                count += 1
        if total > MAX_EXPANDED:
            raise ValueError('Game archive exceeds the 1 GiB extraction limit.')
    return {'payload': str(actual), 'files': count, 'bytes': total, 'kind': 'archive'}


def require_local_steamodded(source):
    if not source.is_dir():
        raise ValueError("--mods-dir must be an existing directory")
    required = ("core.lua", "index.lua", "utils.lua")
    frameworks = [mod for mod in source.iterdir()
                  if mod.is_dir() and not ignored(mod.name)
                  and all((mod / "src" / name).is_file() for name in required)
                  and any((mod / "src" / name).is_file()
                          for name in ("logging.lua", "preflight/logging.lua"))]
    if not frameworks:
        raise ValueError("Your local Mods folder must include Steamodded. Add it there, or omit --mods-dir to download it.")
    if len(frameworks) > 1:
        raise ValueError("Your local Mods folder contains multiple Steamodded installations: "
                         + ", ".join(sorted(mod.name for mod in frameworks))
                         + ". Keep one, or omit --mods-dir to download the pinned version.")


# Platform packaging and the interactive build workflow.
NAMES = {'folder': 'Lua-natic.love', 'macos': 'Lua-natic.app', 'windows': 'Lua-natic', 'ios': 'Lua-natic-iOS'}
OUTPUT_FOLDERS = {'folder': 'game', 'macos': 'macos', 'windows': 'windows', 'ios': 'xcode'}


def path_value(value, relative_to=None):
    from urllib.parse import unquote, urlparse

    text = str(value).strip().strip('\ufeff\u200b').strip()
    if text.lower().startswith('file:'):
        parsed = urlparse(text)
        if parsed.netloc not in ('', 'localhost'):
            raise ValueError('Choose a local file rather than a remote file URL.')
        text = unquote(parsed.path)
        if os.name == 'nt' and len(text) > 2 and text[0] == '/' and text[2] == ':':
            text = text[1:]
    elif os.name != 'nt' and (text.startswith(("'", '"')) or r'\ ' in text or r'\(' in text):
        try:
            parts = shlex.split(text)
        except ValueError as error:
            raise ValueError('The path has an unmatched quote. Drag the file into the terminal again.') from error
        if len(parts) != 1:
            raise ValueError('Choose one game or folder at a time.')
        text = parts[0]
    elif len(text) >= 2 and text[0] == text[-1] and text[0] in "\"'":
        text = text[1:-1]
    if not text or '\x00' in text or '\n' in text or '\r' in text:
        raise ValueError('Please enter a valid file or folder path.')
    path = Path(os.path.expandvars(os.path.expanduser(text)))
    if not path.is_absolute() and relative_to is not None:
        path = relative_to / path
    return path.absolute()


def destination(args, root):
    if args.output or args.destination:
        print('Output location is fixed to the platform folder under dist beside the installer.')
    return root / 'dist' / OUTPUT_FOLDERS[args.target] / NAMES[args.target]


def check_output(output, source, mods, root, target, replace_existing=False):
    output = output.resolve()
    if not replace_existing and (output.exists() or output.is_symlink()):
        raise ValueError(f'Already exists: {output}\nRun the installer interactively to confirm clearing this platform folder.')
    if target == 'macos' and output.name != NAMES['macos']:
        raise ValueError('The Mac application is always named Lua-natic.app. Choose its destination folder instead.')
    for input_path in (source, mods):
        if input_path is None:
            continue
        input_path = input_path.resolve()
        if output == input_path or output in input_path.parents or input_path in output.parents:
            raise ValueError('Keep the output separate from your input game and mods.')
    if root == output or root in output.parents:
        if root / 'dist' not in output.parents:
            raise ValueError('Inside this repository, put generated games under dist/.')
    ancestor = output.parent
    while not ancestor.exists():
        ancestor = ancestor.parent
    if not ancestor.is_dir():
        raise ValueError(f'Not a folder: {ancestor}')
    return output


def archive_game(game, archive):
    with zipfile.ZipFile(archive, 'w', compression=zipfile.ZIP_DEFLATED) as packed:
        for item in sorted(game.rglob('*')):
            if item.is_symlink():
                raise ValueError(f'Symlinks are not allowed in game files: {item}')
            if item.is_file():
                packed.write(item, item.relative_to(game).as_posix())


def require_ios_tools(root):
    if sys.platform != 'darwin':
        raise ValueError('Preparing an iOS Xcode workspace requires macOS.')
    missing = [name for name in ('node', 'cmake') if not shutil.which(name)]
    if missing:
        raise ValueError('iOS setup needs ' + ', '.join(missing) + ' installed and available in PATH. Install these and Xcode, then rerun setup.')
    if not (root / 'runtimes/lua-natic-apple-source.zip').is_file():
        raise ValueError('Missing runtimes/lua-natic-apple-source.zip. Download the complete Lua-natic repository.')


def extract_apple_source(archive_path, destination):
    destination.mkdir()
    base = destination.resolve()
    links = []
    total = 0
    with zipfile.ZipFile(archive_path) as archive:
        for member in archive.infolist():
            path = Path(member.filename)
            if path.is_absolute() or '..' in path.parts or '\\' in member.filename or ':' in member.filename:
                raise ValueError('Unsafe path in Apple source archive.')
            if any(part.casefold() in {'os x appicon.icns', 'os x appicon.appiconset'} for part in path.parts):
                continue
            target = destination / path
            if not target.resolve().is_relative_to(base):
                raise ValueError('Apple source archive path escapes its folder.')
            total += member.file_size
            if total > 512 * 1024 * 1024:
                raise ValueError('Apple source archive exceeds the 512 MiB extraction limit.')
            mode = member.external_attr >> 16
            if stat.S_ISLNK(mode):
                links.append((target, archive.read(member).decode('utf-8')))
            elif member.is_dir():
                target.mkdir(parents=True, exist_ok=True)
            else:
                target.parent.mkdir(parents=True, exist_ok=True)
                with archive.open(member) as source, target.open('wb') as output:
                    shutil.copyfileobj(source, output)
                if mode & 0o777:
                    target.chmod(mode & 0o777)
    # Create links last so no archive member can write through a symlink.
    for target, link in links:
        if Path(link).is_absolute() or not (target.parent / link).resolve().is_relative_to(base):
            raise ValueError('Apple source archive contains a link outside its folder.')
        target.parent.mkdir(parents=True, exist_ok=True)
        target.symlink_to(link)


def package_ios(game, temporary, root, icon):
    template = temporary / 'apple-source'
    print('  Extracting bundled Apple source...')
    extract_apple_source(root / 'runtimes/lua-natic-apple-source.zip', template)
    result = temporary / 'ios'
    result.mkdir()

    def ignore_apple_files(directory, names):
        ignored = {name for name in names if name.startswith('._') or name in {
            '.git', '.DS_Store', '__MACOSX', 'xcuserdata', 'DerivedData', 'build', 'downloads',
        } or name.endswith('.xcuserstate')}
        relative = Path(directory).relative_to(template).as_posix()
        # Recreate these links against the copied dependency tree, never the repo.
        if relative == 'love/platform/xcode/ios':
            ignored.add('libraries')
        if relative == 'love/platform/xcode/macosx':
            ignored.add('Frameworks')
        return ignored

    print('  Preparing the iOS source workspace...')
    shutil.copytree(template / 'love', result / 'love', symlinks=True, ignore=ignore_apple_files)
    # Native dependencies are fetched by setup, not bundled in the source ZIP.
    for name in ('setup.mjs', 'setup-ios.mjs', 'setup-macos.mjs', 'build.sh'):
        shutil.copyfile(template / name, result / name)
    shutil.copytree(template / 'scripts', result / 'scripts', ignore=ignore_apple_files)
    game.rename(result / 'game')
    try:
        subprocess.run([shutil.which('node'), str(template / 'setup.mjs'), str(result)], check=True)
        project_path = result / 'love/platform/xcode/love.xcodeproj/project.pbxproj'
        converted = subprocess.run(
            ['/usr/bin/plutil', '-convert', 'xml1', '-o', '-', str(project_path)],
            check=True, capture_output=True,
        )
        project = plistlib.loads(converted.stdout)
        objects = project['objects']
        for target in objects.values():
            if target.get('isa') != 'PBXNativeTarget' or target.get('name') not in ('love-ios', 'love-macosx'):
                continue
            for config in objects[target['buildConfigurationList']]['buildConfigurations']:
                settings = objects[config]['buildSettings']
                settings['LOVE_GAME_DIR'] = '$(SRCROOT)/../../../game'
                settings['PRODUCT_NAME'] = 'Lua-natic'
                settings['INFOPLIST_KEY_CFBundleDisplayName'] = 'Lua-natic'
                settings['INFOPLIST_KEY_CFBundleName'] = 'Lua-natic'
                settings['INFOPLIST_KEY_LSApplicationCategoryType'] = 'public.app-category.games'
                settings['ASSETCATALOG_COMPILER_APPICON_NAME'] = ICONS[icon][1]
                settings['CODE_SIGN_STYLE'] = 'Automatic'
                for key in ('DEVELOPMENT_TEAM', 'PROVISIONING_PROFILE', 'PROVISIONING_PROFILE_SPECIFIER'):
                    settings.pop(key, None)
        with project_path.open('wb') as stream:
            plistlib.dump(project, stream)
    except subprocess.CalledProcessError as error:
        raise ValueError('iOS workspace preparation failed. See the setup error above; no workspace was published.') from error
    (result / 'README.md').write_text(
        '# Lua-natic for iPhone and iPad\n\n'
        '1. Open Lua-natic.xcworkspace in Xcode.\n'
        '2. Choose the Lua-natic iOS scheme and your connected physical device.\n'
        '3. Under Signing & Capabilities, choose your development team. '
        'Change the bundle identifier if your team requires a unique one.\n'
        '4. Press Run to build and install. No simulators.\n\n'
        'The first build may fail with `Command PhaseScriptExecution failed with a nonzero exit code`. '
        'Try clicking Build again; the second attempt should work. If it keeps failing, '
        'check the build log for the underlying error.\n\n'
        'The game in game/ and the selected app icon are already configured. '
        'Keep this entire folder together; the workspace uses relative paths.\n\n'
        'Xcode, Node.js and CMake are required. This setup prepares source and dependencies; '
        'it does not compile, sign, install, or create an IPA.\n\n'
        'Other platform builds are kept separately. Back up this folder before confirming replacement of the Xcode export.\n',
        encoding='utf-8',
    )
    return result


def package_game(game, temporary, target, root, icon='cryptid-1'):
    if target == 'folder':
        return game
    if target == 'ios':
        return package_ios(game, temporary, root, icon)
    archive = temporary / 'game.love'
    archive_game(game, archive)
    runtime = root / 'runtimes' / f'love-11.5-{ "macos" if target == "macos" else "win64" }.zip'
    if not runtime.is_file():
        raise ValueError(f'Missing bundled runtime: {runtime}')
    if target == 'windows':
        result = temporary / 'windows'
        result.mkdir()
        with zipfile.ZipFile(runtime) as packed:
            for member in packed.infolist():
                parts = Path(member.filename).parts
                if member.is_dir() or len(parts) != 2 or parts[0] != 'love-11.5-win64':
                    continue
                if parts[1] in ('.', '..'):
                    raise ValueError('Invalid runtime archive path.')
                if parts[1].casefold() in {'lovec.exe', 'love.ico', 'game.ico'}:
                    continue
                with packed.open(member) as source, (result / parts[1]).open('wb') as dest:
                    shutil.copyfileobj(source, dest)
        engine = result / 'love.exe'
        if not engine.is_file():
            raise ValueError('Windows runtime archive is missing love.exe.')
        set_windows_icon(engine, game / 'portable_loader/branding/icon.ico')
        with (result / 'Lua-natic.exe').open('wb') as dest:
            for source in (engine, archive):
                with source.open('rb') as stream:
                    shutil.copyfileobj(stream, dest)
        engine.unlink()
        return result
    if sys.platform != 'darwin':
        raise ValueError('Create the Mac .app on macOS to preserve framework links and sign the bundle.')
    unpacked = temporary / 'runtime'
    run_command(['/usr/bin/ditto', '-x', '-k', str(runtime), str(unpacked)], 'Extracting the macOS runtime')
    apps = list(unpacked.glob('*.app'))
    if len(apps) != 1:
        raise ValueError('Expected one application in the Mac runtime archive.')
    app = apps[0]
    resources = app / 'Contents' / 'Resources'
    # The selected Lua-natic icon replaces LOVE's stock macOS application icon.
    for old_icon in resources.iterdir():
        if old_icon.name.casefold() == 'os x appicon.icns':
            old_icon.unlink()
    shutil.copyfile(archive, resources / 'game.love')
    shutil.copyfile(game / 'portable_loader/branding/icon.icns', resources / 'Lua-natic.icns')
    plist_path = app / 'Contents' / 'Info.plist'
    with plist_path.open('rb') as stream:
        settings = plistlib.load(stream)
    settings.update(CFBundleName='Lua-natic', CFBundleDisplayName='Lua-natic',
                    CFBundleIdentifier='org.lua-natic.game', NSHighResolutionCapable=True)
    settings['CFBundleIconFile'] = 'Lua-natic.icns'
    settings.pop('CFBundleIconName', None)
    with plist_path.open('wb') as stream:
        plistlib.dump(settings, stream)
    run_command(['/usr/bin/codesign', '--force', '--deep', '--sign', '-', str(app)], 'Signing the macOS app')
    return app


_raw_rmtree = shutil.rmtree
_active_build = None


class BuildTransaction:
    """Retain the previous platform output until its replacement is complete."""

    def __init__(self, dist):
        self.dist = Path(dist).resolve()
        self.backups = {}
        self.previous = None

    def __enter__(self):
        global _active_build
        self.previous, _active_build = _active_build, self
        return self

    def stage(self, path):
        from uuid import uuid4

        path = Path(path)
        if path.is_symlink():
            raise ValueError('Refusing to replace a linked build folder: ' + str(path))
        path = path.resolve()
        if path.parent != self.dist or path.name.startswith('.') or path in self.backups:
            return False
        backup = self.dist / ('.lua-natic-previous-' + uuid4().hex)
        path.rename(backup)
        self.backups[path] = backup
        return True

    def restore(self):
        from uuid import uuid4

        failures = []
        for path, backup in reversed(list(self.backups.items())):
            partial = None
            try:
                if path.exists() or path.is_symlink():
                    partial = self.dist / ('.lua-natic-incomplete-' + uuid4().hex)
                    path.rename(partial)
                backup.rename(path)
            except OSError as error:
                failures.append(str(backup) + ': ' + str(error))
                continue
            if partial:
                try:
                    if partial.is_symlink():
                        partial.unlink()
                    else:
                        _raw_rmtree(partial)
                except OSError:
                    print('Incomplete build kept at: ' + str(partial))
        if failures:
            raise RuntimeError('Could not restore the previous build automatically. '
                               'The backup was kept at:\n' + '\n'.join(failures))
        if self.backups:
            print('Previous build restored.')

    def __exit__(self, kind, error, trace):
        global _active_build
        _active_build = self.previous
        if kind is not None:
            self.restore()
            return False
        if any(not path.is_dir() for path in self.backups):
            self.restore()
            raise RuntimeError('The replacement build was not created. The previous build was restored.')
        for backup in self.backups.values():
            try:
                _raw_rmtree(backup)
            except OSError:
                print('Build complete. Previous build kept at: ' + str(backup))
        return False


def remove_build_path(path, *args, **kwargs):
    if _active_build and Path(path).exists() and _active_build.stage(path):
        return
    return _raw_rmtree(path, *args, **kwargs)


TARGET_LABELS = {'folder': 'Game folder', 'windows': 'Windows', 'macos': 'macOS app', 'ios': 'iOS / Xcode'}


def read_preferences(root):
    try:
        value = json.loads((root / 'cache/installer-preferences.json').read_text(encoding='utf-8'))
        if isinstance(value, dict) and value.get('format') == 1 and isinstance(value.get('targets'), dict):
            return value
    except (OSError, ValueError):
        pass
    return {'format': 1, 'targets': {}}


def restore_preferences(args, saved):
    for name in ('game', 'icon', 'identity', 'no_local_mods', 'local_mod_ids'):
        if getattr(args, name) is None and name in saved:
            setattr(args, name, saved[name])
    if not any((args.mods_dir, args.select_mods, args.download_mods, args.preset)):
        if saved.get('mods_dir'):
            args.mods_dir = saved['mods_dir']
        else:
            catalog = load_catalog()
            available = {entry['directory'] for entry in catalog['core'] + catalog['extras']}
            args.select_mods = [name for name in saved.get('selected', []) if name in available]


@contextmanager
def build_lock(root):
    path = root / 'cache/installer.lock'
    path.parent.mkdir(parents=True, exist_ok=True)
    if path.is_symlink():
        raise ValueError('The installer lock must not be a symbolic link.')
    stream = path.open('a+b')
    locked = False
    try:
        if os.name == 'nt':
            import msvcrt
            if path.stat().st_size == 0:
                stream.write(b'0')
                stream.flush()
            stream.seek(0)
            try:
                msvcrt.locking(stream.fileno(), msvcrt.LK_NBLCK, 1)
            except OSError as error:
                raise ValueError('Another installer is building here. Wait for it to finish or close it first.') from error
        else:
            import fcntl
            try:
                fcntl.flock(stream.fileno(), fcntl.LOCK_EX | fcntl.LOCK_NB)
            except OSError as error:
                raise ValueError('Another installer is building here. Wait for it to finish or close it first.') from error
        locked = True
        yield
    finally:
        if locked and os.name == 'nt':
            stream.seek(0)
            msvcrt.locking(stream.fileno(), msvcrt.LK_UNLCK, 1)
        stream.close()


class BuildLog:
    def __init__(self, console, stream, secrets):
        self.console, self.stream, self.secrets = console, stream, secrets

    def write(self, value):
        import re
        for secret in self.secrets:
            if secret:
                value = value.replace(secret, '[redacted]')
        result = self.console.write(value)
        if '\r' not in value:
            self.stream.write(re.sub(r'\x1b\[[0-9;?]*[A-Za-z]', '', value))
        return result

    def flush(self):
        self.console.flush()
        self.stream.flush()

    def isatty(self):
        return self.console.isatty()

    def fileno(self):
        return self.console.fileno()

    @property
    def encoding(self):
        return self.console.encoding


@contextmanager
def build_log(api, root):
    path = root / 'cache/installer-last-build.log'
    path.parent.mkdir(parents=True, exist_ok=True)
    with path.open('w', encoding='utf-8') as stream:
        original_out, original_err = sys.stdout, sys.stderr
        secrets = [api.github_token(), os.environ.get('GH_TOKEN'), os.environ.get('GITHUB_TOKEN')]
        sys.stdout = BuildLog(original_out, stream, secrets)
        sys.stderr = BuildLog(original_err, stream, secrets)
        try:
            print('Lua-natic ' + api.installer_version() + ' / ' + time.strftime('%Y-%m-%d %H:%M:%S'))
            yield path
        except BaseException as error:
            print('Stopped: ' + str(error))
            raise
        finally:
            sys.stdout, sys.stderr = original_out, original_err


@contextmanager
def build_step(api, number, label, timings):
    print(api.heading(f'{number}/5 {label}'), flush=True)
    start = time.monotonic()
    yield
    elapsed = time.monotonic() - start
    timings[label] = round(elapsed, 2)
    print(api.good('  [done] ') + api.format_duration(elapsed), flush=True)


def run_command(command, label):
    result = subprocess.run(command, capture_output=True, text=True)
    if result.returncode:
        detail = (result.stderr or result.stdout or '').strip()
        raise RuntimeError(label + ' failed (exit ' + str(result.returncode) + ').\n' + detail)
    if result.stdout.strip():
        print(result.stdout.strip())
    return result


def choose_target(api, current):
    targets = list(NAMES)
    print(api.heading('1. Build type'))
    for number, target in enumerate(targets, 1):
        print(f' {number}. {TARGET_LABELS[target]}' + (' [last/default]' if target == current else ''))
    while True:
        answer = input(f'Build type [{targets.index(current) + 1}] (Q cancels): ').strip().lower()
        if answer == 'q':
            raise KeyboardInterrupt
        if not answer:
            return current
        if answer in targets:
            return answer
        if answer.isdecimal() and 1 <= int(answer) <= len(targets):
            return targets[int(answer) - 1]
        print('Choose a listed number or platform name.')


def choose_game(api, current):
    print(api.heading('2. Game source'))
    print('Drag the game into this terminal or paste its path. Q cancels.')
    while True:
        try:
            source = api.prompt_path('Game', current)
            info = api.validate_game_path(source)
            return source, info
        except (ValueError, OSError, zipfile.BadZipFile) as error:
            print(api.bad(str(error)))
            current = None


def preflight(api, args, root, source, source_info, mods, selected, entries, local_selection):
    dist, platform = root / 'dist', root / 'dist' / OUTPUT_FOLDERS[args.target]
    for path in (dist, platform):
        if path.is_symlink() or (path.exists() and not path.is_dir()):
            raise ValueError('Output must be a normal directory: ' + str(path))
    for input_path in [source, mods] + [Path(item['path']) for item in local_selection]:
        if input_path is None:
            continue
        value = input_path.resolve()
        base = dist.resolve()
        if value == base or base in value.parents or value in base.parents:
            raise ValueError('Keep game and mod inputs outside dist: ' + str(input_path))
    if not api.re.fullmatch(r'[A-Za-z0-9_-]{1,64}', args.identity):
        raise ValueError('Save identity must use 1-64 letters, digits, underscores, or hyphens.')
    if args.icon not in ICONS:
        raise ValueError('Unknown app icon: ' + str(args.icon))
    required = [root / 'loader/main.lua', root / 'VERSION', root / 'assets/branding']
    required += [root / 'loader/portable_loader' / (name + '.lua') for name in api.MODULES]
    if args.target == 'macos':
        if sys.platform != 'darwin':
            raise ValueError('macOS app packaging requires a Mac. Choose Windows or a game folder on this host.')
        required += [root / 'runtimes/love-11.5-macos.zip', Path('/usr/bin/codesign'), Path('/usr/bin/ditto')]
    elif args.target == 'windows':
        required.append(root / 'runtimes/love-11.5-win64.zip')
    elif args.target == 'ios':
        require_ios_tools(root)
    missing = [str(path.relative_to(root)) if root in path.parents else str(path) for path in required if not path.exists()]
    if missing:
        raise ValueError('Installer files are missing: ' + ', '.join(missing))
    if mods:
        api.require_local_steamodded(mods)
    estimate = max(512 * 1024**2, source_info['bytes'] * 3 + (len(selected) + len(local_selection)) * 64 * 1024**2)
    if args.target == 'ios':
        estimate = max(estimate, 4 * 1024**3)
    free = shutil.disk_usage(root).free
    if free < estimate:
        raise ValueError('Estimated working space is ' + api.format_bytes(estimate) + ', but only '
                         + api.format_bytes(free) + ' is free. Free some space before building.')
    check_output(platform / NAMES[args.target], source, mods, root, args.target, replace_existing=True)
    return {'estimated_working_bytes': estimate, 'available_bytes': free}


def repeat_command(args, root, source, selected, local_selection):
    command = [sys.executable, str(root / 'installer.py'), '--game', str(source.resolve()),
               '--target', args.target, '--icon', args.icon, '--identity', args.identity]
    if args.mods_dir:
        command += ['--mods-dir', str(path_value(args.mods_dir).resolve())]
    else:
        command += ['--select-mods'] + sorted(selected)
    if args.no_local_mods or args.mods_dir:
        command += ['--no-local-mods']
    else:
        command += ['--local-mod-ids'] + [item['id'] for item in local_selection]
    command += ['--yes', '--replace']
    return subprocess.list2cmdline(command) if os.name == 'nt' else shlex.join(command)


def print_review(api, args, root, source, source_info, mods, selected, entries, local_selection, checks):
    output = root / 'dist' / OUTPUT_FOLDERS[args.target] / NAMES[args.target]
    print(api.heading('Review build'))
    rows = [('Version', api.installer_version()), ('Platform', TARGET_LABELS[args.target]),
            ('Game', str(source)), ('Output', str(output)), ('Icon', ICONS[args.icon][0]),
            ('Saves', args.identity + ' / ' + args.identity + '-cryptid')]
    for label, value in rows:
        print(f' {label:9} {value}')
    print(' Game data ' + str(source_info['files']) + ' files / ' + api.format_bytes(source_info['bytes']))
    print(' Mods      ' + (str(mods) if mods else ', '.join(item.get('label', item['directory']) for item in entries if item['directory'] in selected)))
    print(' Local     ' + (', '.join(item['name'] for item in local_selection) or 'none'))
    if checks:
        print(' Space     ' + api.format_bytes(checks['estimated_working_bytes']) + ' estimated / '
              + api.format_bytes(checks['available_bytes']) + ' free')
    print(api.note('Original game and save files are not modified. Other platform builds are kept.'))
    if output.parent.exists() and any(output.parent.iterdir()):
        print(api.warn('Replacing: all contents of ' + str(output.parent)))
        print(api.note('The previous build stays available until the replacement is ready.'))
    for entry in entries:
        if entry['directory'] in selected and not mods:
            if entry.get('private'):
                print(api.note(entry.get('label', entry['directory']) + ': private repository; GitHub sign-in required.'))
            if entry.get('compatibility_warning'):
                print(api.warn(entry['compatibility_warning']))


def local_choices(api, args, root, selected, interactive):
    if args.mods_dir or args.no_local_mods:
        return []
    if args.local_mod_ids is not None:
        items, notices = api.local_mod_scan(root / 'mods', api, reserved=selected)
        for notice in notices:
            print(api.warn(notice))
        requested = {name.casefold() for name in args.local_mod_ids}
        found = {item['id'].casefold() for item in items}
        if requested - found:
            raise ValueError('Selected local mods are missing or conflict with the catalog: '
                             + ', '.join(sorted(requested - found)) + '. Remove --local-mod-ids or rescan the mods folder.')
        return [item for item in items if item['id'].casefold() in requested]
    return api.local_mod_choose(root / 'mods', api, reserved=selected,
                                interactive=interactive and not args.yes, create=not args.dry_run)


def perform_build(api, args, root, source, source_info, mods, selected, entries, local_selection, preferences, replace_allowed):
    dist = root / 'dist'
    platform = dist / OUTPUT_FOLDERS[args.target]
    output = platform / NAMES[args.target]
    started, timings = time.monotonic(), {}
    with build_lock(root), build_log(api, root) as log_path:
        print('Source: ' + str(source))
        print('Output: ' + str(output))
        with build_step(api, 1, 'Preflight', timings):
            preflight(api, args, root, source, source_info, mods, selected, entries, local_selection)
            if not mods:
                private = [entry['directory'] for entry in entries if entry['directory'] in selected and entry.get('private')]
                if private and not api.github_token():
                    raise ValueError('GitHub sign-in is required for ' + ', '.join(private)
                                     + '. Run gh auth login or deselect those mods.')
            print('  Inputs, output paths, required tools, and estimated disk space checked.')
        dist.mkdir(parents=True, exist_ok=True)
        with tempfile.TemporaryDirectory(prefix='.lua-natic-build-', dir=dist) as temporary_path:
            temporary = Path(temporary_path)
            game = temporary / 'game'
            game.mkdir()
            mod_output = game / 'mods'
            mod_output.mkdir()
            with build_step(api, 2, 'Prepare mods', timings):
                if mods:
                    api.copy_tree(mods, mod_output)
                    records = []
                else:
                    records = api.install_downloads([entry['directory'] for entry in entries if entry['directory'] in selected], mod_output)
                local_records = api.local_mod_install(local_selection, mod_output, api)
            with build_step(api, 3, 'Copy game', timings):
                api.copy_game(source, game)
                for name in ('main.lua', 'game.lua', 'conf.lua', *api.GAME_DIRS):
                    if not (game / name).exists():
                        raise ValueError('Game input is missing ' + name + '.')
            command = repeat_command(args, root, source, selected, local_selection)
            report = {'format': 2, 'loader_version': api.installer_version(), 'save_identity': args.identity,
                      'target': args.target, 'output': str(output), 'icon': args.icon, 'downloads': records,
                      'local_mods': local_records, 'source': source_info, 'contains_user_game_files': True}
            with build_step(api, 4, 'Configure and package', timings):
                report['compatibility_changes'] = api.configure(game, args.identity, args.target)
                install_artwork(root, game, args.icon)
                api.atomic_json(game / 'lua-natic-install.json', report)
                result = package_game(game, temporary, args.target, root, args.icon)
                candidate = temporary / 'publish'
                candidate.mkdir()
                result.rename(candidate / NAMES[args.target])
                report['timings_seconds'] = timings.copy()
                report['transfer'] = api.TRANSFER_STATS.copy()
                api.atomic_json(candidate / 'build-report.json', report)
                (candidate / 'rebuild.txt').write_text(command + '\n', encoding='utf-8')
            with build_step(api, 5, 'Publish build', timings):
                # Do not remove the live platform output until every earlier stage succeeds.
                if platform.is_symlink() or (platform.exists() and not platform.is_dir()):
                    raise ValueError('The output changed during the build; refusing to replace it.')
                if platform.exists() and any(platform.iterdir()) and not replace_allowed:
                    raise ValueError('Files appeared in the output folder during the build. Run again and confirm replacement.')
                with BuildTransaction(dist):
                    if platform.exists():
                        remove_build_path(platform)
                    candidate.rename(platform)
        report['timings_seconds'] = timings
        report['elapsed_seconds'] = round(time.monotonic() - started, 2)
        report['transfer'] = api.TRANSFER_STATS.copy()
        try:
            api.atomic_json(platform / 'build-report.json', report)
            preferences['last_target'] = args.target
            preferences['targets'][args.target] = {
                'game': str(source.resolve()), 'icon': args.icon, 'identity': args.identity,
                'selected': [entry['directory'] for entry in entries if entry['directory'] in selected],
                'mods_dir': str(mods.resolve()) if mods else None, 'no_local_mods': bool(args.no_local_mods),
                'local_mod_ids': [item['id'] for item in local_selection]}
            api.atomic_json(root / 'cache/installer-preferences.json', preferences)
        except OSError as error:
            print(api.warn('Build succeeded, but its report/preferences could not be saved: ' + str(error)))
        print(api.banner('BUILD COMPLETE', api.format_duration(time.monotonic() - started)))
        print('Created: ' + str(output))
        if args.target == 'windows':
            print('Launch:  ' + str(output / 'Lua-natic.exe'))
        elif args.target == 'ios':
            print('Open:    ' + str(output / 'Lua-natic.xcworkspace'))
            print('Select your signing team and device in Xcode. No Xcode build was run.')
        print('Cache:   ' + str(api.TRANSFER_STATS['cache_hits']) + ' reused / '
              + api.format_bytes(api.TRANSFER_STATS['bytes']) + ' received')
        print('Report:  ' + str(platform / 'build-report.json'))
        print('Log:     ' + str(log_path))
        print('Repeat:  ' + str(platform / 'rebuild.txt'))
    if args.open:
        try:
            api.open_folder(platform)
        except OSError as error:
            print('Could not open the output folder: ' + str(error))
    return output


def desktop_main(api):
    import traceback
    import errno

    root = Path(api.__file__).resolve().parent
    try:
        return _main(api)
    except (KeyboardInterrupt, EOFError):
        print('\n' + api.warn('Cancelled. Your original game and saves were not modified.'))
        raise SystemExit(130)
    except Exception as error:
        report, message = traceback.format_exc(), str(error)
        if isinstance(error, OSError) and error.errno == errno.ENOSPC:
            message = 'Not enough disk space. Free space on the installer drive and retry; completed mod downloads are cached.'
        for token in (os.environ.get('GH_TOKEN'), os.environ.get('GITHUB_TOKEN'), api.github_token()):
            if token:
                report, message = report.replace(token, '[redacted]'), message.replace(token, '[redacted]')
        print('\n' + api.bad('Build failed: ') + message)
        path = root / 'cache/installer-last-error.txt'
        try:
            path.parent.mkdir(parents=True, exist_ok=True)
            path.write_text(report, encoding='utf-8')
        except OSError:
            print('Could not write the installer error log.')
        else:
            print('Error details: ' + str(path))
        print('Your original game and save files have not been modified.')
        raise SystemExit(1)


def _main(api):
    parser = argparse.ArgumentParser(description='Build Lua-natic for desktop, iOS, or a game folder.',
                                     formatter_class=argparse.ArgumentDefaultsHelpFormatter)
    parser.add_argument('--version', action='version', version=api.installer_version())
    parser.add_argument('--target', choices=NAMES, help='Build platform. Non-interactive default: folder.')
    parser.add_argument('--icon', choices=ICONS, help='App icon. Default: cryptid-1, or last saved choice.')
    parser.add_argument('--game', help='Game folder, .app, .love, ZIP, or fused .exe.')
    location = parser.add_mutually_exclusive_group()
    location.add_argument('--output', help='Legacy option; output remains under dist beside the installer.')
    location.add_argument('--destination', help='Legacy option; output remains under dist beside the installer.')
    parser.add_argument('--interactive', action='store_true', help='Show the setup and review menus.')
    parser.add_argument('--plain', action='store_true', help='Use numbered menus instead of cursor controls.')
    parser.add_argument('--dry-run', '--check', dest='dry_run', action='store_true', help='Check inputs and show the plan without downloads or output writes.')
    parser.add_argument('--list-mods', action='store_true')
    parser.add_argument('--scan-mods', action='store_true', help='Scan local mods and exit.')
    parser.add_argument('--no-local-mods', action='store_true', default=None, help='Exclude the local mods drop folder.')
    parser.add_argument('--local-mod-ids', nargs='*', help='Include only these IDs from the local drop folder.')
    parser.add_argument('--identity', help='Base save identity. Default: luanatic. Changing it selects different saves.')
    parser.add_argument('--last', action='store_true', help='Reuse the last successful build settings, optionally for --target.')
    parser.add_argument('--yes', action='store_true', help='Skip the final build prompt; replacement still requires --replace.')
    parser.add_argument('--replace', action='store_true', help='Allow replacing only the selected platform folder.')
    parser.add_argument('--open', action='store_true', help='Open the output folder when finished; does not launch the game.')
    parser.add_argument('--force-download', action='store_true', help='Redownload mod payloads rather than using cache hits.')
    parser.add_argument('--download-timeout', type=int, default=60, help='Network request timeout in seconds (5-300).')
    parser.add_argument('--retries', type=int, default=3, help='Maximum download attempts (1-5).')
    choices = parser.add_mutually_exclusive_group()
    choices.add_argument('--mods-dir', help='Use an existing mods directory instead of catalog downloads.')
    choices.add_argument('--download-mods', choices=['core', 'all'], help='Legacy preset selection.')
    choices.add_argument('--preset', choices=['minimal', 'standard', 'core', 'all'], help='Catalog mod preset.')
    choices.add_argument('--select-mods', nargs='+', help='Catalog mod IDs; dependencies are included automatically.')
    args = parser.parse_args()
    if not 5 <= args.download_timeout <= 300 or not 1 <= args.retries <= 5:
        parser.error('--download-timeout must be 5-300 and --retries must be 1-5.')
    api.DOWNLOAD_SETTINGS.update(timeout=args.download_timeout, retries=args.retries, force=args.force_download)
    api.TRANSFER_STATS.update(cache_hits=0, downloads=0, bytes=0)
    root = Path(api.__file__).resolve().parent
    catalog = api.load_catalog()
    entries = catalog['core'] + catalog['extras']
    if args.list_mods:
        print(api.heading('Available mods'))
        for entry in entries:
            suffix = ' [required]' if entry['directory'] == 'Steamodded' else ' [private]' if entry.get('private') else ''
            print(entry['directory'] + ': ' + entry.get('label', entry['directory']) + suffix)
            if entry.get('unavailable_reason'):
                print('  ' + entry['unavailable_reason'])
        return
    if args.scan_mods:
        api.local_mod_choose(root / 'mods', api, create=not args.dry_run)
        return
    preferences = read_preferences(root)
    interactive = args.interactive or len(sys.argv) == 1 or (args.plain and not args.game and not args.last)
    if interactive and not sys.stdin.isatty():
        parser.error('Use --game or --last when running without an interactive terminal.')
    explicit_target = args.target is not None
    if args.last:
        args.target = args.target or preferences.get('last_target')
        saved = preferences['targets'].get(args.target)
        if not isinstance(saved, dict):
            parser.error('No successful build settings saved for this platform. Run the installer once with --game or interactively.')
        restore_preferences(args, saved)
    default_target = 'macos' if sys.platform == 'darwin' else 'windows' if os.name == 'nt' else 'folder'
    args.target = args.target or (preferences.get('last_target', default_target) if interactive else 'folder')
    if args.target not in NAMES:
        args.target = default_target if interactive else 'folder'
    if interactive:
        print(api.banner('LUA-NATIC ' + api.installer_version(), 'Choose, review, build'))
        if not explicit_target and not args.last:
            args.target = choose_target(api, args.target)
        saved = preferences['targets'].get(args.target)
        if isinstance(saved, dict) and not args.game and not args.last:
            answer = input('Reuse the last successful ' + TARGET_LABELS[args.target] + ' setup? [Y/n]: ').strip().lower()
            if answer == 'q':
                raise KeyboardInterrupt
            if answer in {'', 'y', 'yes'}:
                restore_preferences(args, saved)
        source, source_info = choose_game(api, args.game)
    else:
        if not args.game:
            parser.error('Supply --game, use --last, or run without arguments for the setup menu.')
        source = path_value(args.game)
        source_info = api.validate_game_path(source)
    args.icon = args.icon or 'cryptid-1'
    args.identity = args.identity or 'luanatic'
    args.no_local_mods = bool(args.no_local_mods)
    for name in args.select_mods or []:
        unavailable = next((entry for entry in entries if entry['directory'] == name and entry.get('unavailable_reason')), None)
        if unavailable:
            raise ValueError(unavailable['unavailable_reason'])
    selected = api.resolve_mods(args.select_mods, entries) if args.select_mods else api.preset_mods(
        args.preset or args.download_mods or ('core' if interactive else 'minimal'), catalog)
    mods = path_value(args.mods_dir) if args.mods_dir else None
    if interactive and not args.yes and not mods:
        selected = set(api.choose_mods(selected, entries, plain=args.plain))
    if mods:
        print(api.warn(api.LOCAL_MOD_WARNING))
    local_selection = local_choices(api, args, root, selected, interactive)
    if interactive and not args.yes and not any(value == '--icon' or value.startswith('--icon=') for value in sys.argv):
        args.icon = choose_icon(args.icon)
    while True:
        issue, checks = None, None
        try:
            checks = preflight(api, args, root, source, source_info, mods, selected, entries, local_selection)
        except (ValueError, OSError) as error:
            issue = error
        print_review(api, args, root, source, source_info, mods, selected, entries, local_selection, checks)
        if issue:
            print(api.bad('Needs attention: ' + str(issue)))
        if args.dry_run:
            if issue:
                raise issue
            print(api.good('Preview complete. No output, downloads, or preferences written.'))
            print(api.note('Network access, signing, and Xcode builds were not tested.'))
            return
        if not interactive or args.yes:
            if issue:
                raise issue
            break
        print(api.note('B: build | G: game | T: platform | M: mods | L: local mods | I: icon | S: saves | Q: cancel'))
        answer = input('Review choice [B]: ').strip().lower() or 'b'
        if answer == 'q':
            raise KeyboardInterrupt
        if answer == 'b':
            if not issue:
                break
            continue
        if answer == 'g':
            source, source_info = choose_game(api, source)
        elif answer == 't':
            args.target = choose_target(api, args.target)
        elif answer == 'm':
            if mods:
                print('Using --mods-dir. Restart without that flag to choose catalog mods.')
            else:
                selected = set(api.choose_mods(selected, entries, plain=args.plain))
                detected, notices = api.local_mod_scan(root / 'mods', api, reserved=selected)
                valid = {item['id'] for item in detected}
                local_selection = [item for item in local_selection if item['id'] in valid]
                for notice in notices:
                    print(api.warn(notice))
        elif answer == 'l':
            if mods:
                print('Using --mods-dir only. The drop folder is not added to this build.')
            else:
                args.no_local_mods, args.local_mod_ids = False, None
                local_selection = local_choices(api, args, root, selected, True)
        elif answer == 'i':
            args.icon = choose_icon(args.icon)
        elif answer == 's':
            print(api.warn('Changing the identity opens different save profiles. Existing saves are not moved.'))
            args.identity = input('Save identity [' + args.identity + ']: ').strip() or args.identity
    platform = root / 'dist' / OUTPUT_FOLDERS[args.target]
    occupied = platform.exists() and any(platform.iterdir())
    replace_allowed = bool(args.replace)
    if occupied and not replace_allowed:
        if not interactive or not sys.stdin.isatty():
            raise ValueError('This platform already has a build. Use --yes --replace to replace it, or run interactively.')
        answer = input('Replace all contents of ' + str(platform) + ' once the new build is ready? [y/N]: ').strip().lower()
        if answer not in {'y', 'yes'}:
            print('Cancelled. Existing build kept.')
            return
        replace_allowed = True
    if occupied and not interactive and not args.yes:
        raise ValueError('Unattended replacement requires both --yes and --replace.')
    if args.output or args.destination:
        print(api.note('Output is fixed to dist/' + OUTPUT_FOLDERS[args.target] + ' beside the installer. Legacy destination flags are ignored.'))
    return perform_build(api, args, root, source, source_info, mods, selected, entries,
                         local_selection, preferences, replace_allowed)


def main():
    return desktop_main(sys.modules[__name__])


if __name__ == "__main__":
    try:
        main()
    except (KeyboardInterrupt, EOFError):
        print("\n" + warn("Setup cancelled."), file=sys.stderr)
        sys.exit(130)
    except (OSError, ValueError, KeyError, tarfile.TarError, zipfile.BadZipFile) as error:
        print(bad("Setup failed: ") + str(error), file=sys.stderr)
        sys.exit(1)
