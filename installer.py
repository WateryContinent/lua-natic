#!/usr/bin/env python3
"""lua-natic: prepare a local, user-supplied game. No game files ship with this program."""

import argparse
from contextlib import contextmanager
import base64
import hashlib
import io
import json
import os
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
MODULES = ("runtime", "patches", "filesystem", "regex", "toml", "compatibility", "drag_targets", "tap_inspect", "mobile_buttons", "touch_input", "banner_touch", "crash_info", "joker_display_rendering", "joker_display_settings", "backgrounds")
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
            print(note('R: rescan | A: all | N: none | Enter: continue | Q: cancel'))
            answer = input(bold('Number: ') + '> ').strip().lower()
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
                print(bad('Choose a listed number, R, A, N, Enter or Q.'))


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
    if source.is_dir() and source.suffix.lower() == ".app":
        source = source / "Contents" / "Resources" / "Balatro.love"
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
    headers = {"User-Agent": "lua-natic-installer"}
    if private:
        if urlparse(url).hostname != 'api.github.com':
            raise ValueError('Private downloads must use the GitHub API.')
        token = github_token()
        if not token:
            raise ValueError('LN-Wildcard is private. Sign in with gh auth login, set GH_TOKEN, '
                             'or untick LN-Wildcard and continue.')
        headers['Authorization'] = 'Bearer ' + token
    opener = build_opener(GithubRedirect(), GithubHTTPErrorHandler())
    for attempt in range(3):
        try:
            request = Request(url, headers=headers)
            with opener.open(request, timeout=60) as response:
                length = response.headers.get("Content-Length", "")
                expected = int(length) if length.isdecimal() else None
                if expected is not None and expected > MAX_DOWNLOAD:
                    raise ValueError("Download exceeds the 128 MiB limit")
                chunks, received, last_update = [], 0, 0.0
                while True:
                    chunk = response.read(min(256 * 1024, MAX_DOWNLOAD + 1 - received))
                    if not chunk:
                        break
                    chunks.append(chunk)
                    received += len(chunk)
                    if received > MAX_DOWNLOAD:
                        raise ValueError("Download exceeds the 128 MiB limit")
                    if sys.stdout.isatty() and time.monotonic() - last_update > 0.2:
                        done_mib = received / 1048576
                        if expected:
                            fraction = min(1.0, received / expected)
                            bar_width = 24
                            filled = int(bar_width * fraction)
                            bar = "#" * filled + "-" * (bar_width - filled)
                            line = (f"\r  Downloading [{cyan(bar)}] {fraction * 100:5.1f}%  "
                                    f"{done_mib:.1f} / {expected / 1048576:.1f} MiB    ")
                        else:
                            line = f"\r  Downloading... {done_mib:.1f} MiB    "
                        print(line, end="", flush=True)
                        last_update = time.monotonic()
                if sys.stdout.isatty():
                    print()
                if expected is not None and received != expected:
                    raise URLError("Download ended early")
                return b"".join(chunks)
        except (URLError, TimeoutError, ConnectionError) as error:
            retryable = not isinstance(error, HTTPError) or error.code in {408, 429, 500, 502, 503, 504}
            if not retryable or attempt == 2:
                raise OSError("Download failed. Check your connection or GitHub's rate limit and try again: " + str(error)) from error
            print("\n  " + warn(f"Connection interrupted; retrying ({attempt + 2}/3)..."), flush=True)
            time.sleep(attempt + 1)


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
        if (isinstance(info, dict) and all(info.get(key) == value for key, value in identity.items())
                and payload.stat().st_size <= MAX_DOWNLOAD):
            data = payload.read_bytes()
            if hashlib.sha256(data).hexdigest() == info.get("sha256"):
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
    registry = json.loads((ROOT / "cache" / "mods" / "mod-sources.json").read_text(encoding="utf-8"))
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
                "# Regular Show Deck\n\nArt: rynagon. Code: NyxForKicks.\n"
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
    selected = resolve_mods(initial, entries)
    while True:
        print(heading("Lua-natic setup"))
        print("    [x] " + bold("Lua-natic loader") + note(" (required)"))
        for number, item in enumerate(entries, 1):
            name = item["directory"]
            label = item.get("label", name)
            if name == "Steamodded":
                label += note(" (required)")
            mark = "x" if name in selected else " "
            print(f" {number:2}. [{mark}] {label}")
        print(note("\nEnter a number to tick/untick. Dependencies are selected automatically."))
        print(note("a = all | n = no mods | c = continue | q = cancel"))
        choice = input(bold("> ")).strip().lower()
        if choice == "q":
            raise SystemExit(0)
        if choice == "c":
            return [item["directory"] for item in entries if item["directory"] in selected]
        if choice == "a":
            selected = resolve_mods([item["directory"] for item in entries], entries)
            continue
        if choice == "n":
            selected = {"Steamodded"}
            continue
        if not choice.isdecimal() or not 1 <= int(choice) <= len(entries):
            print(bad("Choose one of the numbers shown, or a/n/c/q."))
            continue
        name = entries[int(choice) - 1]["directory"]
        if name == "Steamodded":
            print(warn("Steamodded is required by Lua-natic and cannot be unticked."))
            continue
        if name in selected:
            remaining = selected - {name}
            dependents = [other for other in sorted(remaining)
                          if name in resolve_mods([other], entries)]
            if dependents:
                print(warn("Required by " + ", ".join(dependents) + "; untick those first."))
            else:
                selected = remaining
        else:
            previous = selected.copy()
            selected = resolve_mods(selected | {name}, entries)
            added = selected - previous - {name}
            if added:
                print(note("Also selected: " + ", ".join(sorted(added))))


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
    if plain or not terminal_keys_available():
        return choose_mods_plain(initial, entries)
    selected = resolve_mods(initial, entries)
    current, notice = 0, ""
    width = max(40, min(90, shutil.get_terminal_size((80, 24)).columns - 2))
    print("\033[?1049h\033[?25l", end="", flush=True)
    try:
        while True:
            print("\033[H\033[2J", end="")
            print(bold("LUA-NATIC " + installer_version()) + note("  /  Step 3 - Choose mods"))
            print(cyan("-" * width))
            print("    [x] " + bold("Lua-natic loader") + note(" (always included)") + "\n")
            for index, item in enumerate(entries):
                mark = "x" if item["directory"] in selected else " "
                pointer = bold(cyan(">")) if index == current else " "
                label = item.get("label", item["directory"])
                if item["directory"] == "Steamodded":
                    label += note(" (required)")
                print(f" {pointer} [{mark}] {label}")
            item = entries[current]
            print("\n" + note(textwrap.fill(item.get("description", item.get("label", item["directory"])), width)))
            print("Requires: " + (", ".join(item.get("requires", [])) or "Lua-natic"))
            print(f"\n{len(selected)} mods selected. Downloads begin only after confirmation.")
            print(note("Up/Down: move | Space: tick | Enter: continue"))
            print(note("A: all | N: none | R: core preset | Q: cancel"))
            wrapped_notice = textwrap.fill(notice, width) if notice else ""
            print(warn(wrapped_notice) if notice else wrapped_notice, flush=True)
            key = read_menu_key()
            notice = ""
            if key in {"up", "k"}:
                current = (current - 1) % len(entries)
            elif key in {"down", "j"}:
                current = (current + 1) % len(entries)
            elif key in {"\r", "\n", "c"}:
                return [item["directory"] for item in entries if item["directory"] in selected]
            elif key == "q":
                raise SystemExit(0)
            elif key == "a":
                selected = resolve_mods([item["directory"] for item in entries], entries)
            elif key == "n":
                selected = {"Steamodded"}
            elif key == "r":
                selected = resolve_mods([item["directory"] for item in entries
                                         if item["directory"] in {"LN-Wildcard", "Steamodded", "Cryptid", "Amulet"}], entries)
            elif key == " ":
                name = entries[current]["directory"]
                if name == "Steamodded":
                    notice = "Steamodded is required by Lua-natic and cannot be unticked."
                    continue
                if name in selected:
                    others = selected - {name}
                    dependents = [other for other in sorted(others)
                                  if name in resolve_mods([other], entries)]
                    if dependents:
                        notice = "Untick " + ", ".join(dependents) + " first; they need " + name + "."
                    else:
                        selected = others
                else:
                    added = resolve_mods(selected | {name}, entries) - selected - {name}
                    selected = resolve_mods(selected | {name}, entries)
                    if added:
                        notice = "Also selected: " + ", ".join(sorted(added))
    finally:
        print("\033[?25h\033[?1049l", end="", flush=True)


def prompt_path(label, default=None):
    suffix = note(f" [{default}]") if default else ""
    raw = input(bold(label) + suffix + ": ").strip()
    if not raw:
        if default is None:
            raise ValueError("Please enter a path")
        return Path(default)
    if os.name != "nt" and (raw.startswith(("'", '"')) or "\\ " in raw):
        try:
            parts = shlex.split(raw)
            if len(parts) == 1:
                raw = parts[0]
        except ValueError:
            raise ValueError("The path has an unmatched quote") from None
    else:
        raw = raw.strip("\"'")
    return Path(os.path.expandvars(raw)).expanduser()


def validate_game_path(source):
    actual = source
    if source.is_dir() and source.suffix.lower() == ".app":
        actual = source / "Contents" / "Resources" / "Balatro.love"
    if actual.is_dir():
        missing = [name for name in ("main.lua", "game.lua", "conf.lua")
                   if not (actual / name).is_file()]
        missing += [name + "/" for name in sorted(GAME_DIRS)
                    if not (actual / name).is_dir()]
        if missing:
            raise ValueError("Not a complete game folder; missing " + ", ".join(missing))
    elif not actual.is_file() or not zipfile.is_zipfile(actual):
        raise ValueError("Choose an existing game folder, ZIP-compatible .love archive, or macOS .app")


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


def validate_paths(args):
    source = args.game.expanduser().resolve()
    output = args.output.expanduser().resolve()
    validate_game_path(source)
    if output.exists() or args.output.expanduser().is_symlink():
        raise ValueError("Output already exists; choose a new folder name")
    if output == source or source in output.parents or output in source.parents:
        raise ValueError("Input and output must not overlap")
    if output == ROOT or (ROOT in output.parents and ROOT / "dist" not in output.parents):
        raise ValueError("Repository-local output must be inside ignored dist/")
    for parent in output.parents:
        if parent.exists():
            if not parent.is_dir():
                raise ValueError("Output parent is not a folder: " + str(parent))
            break
    mods_source = None
    if args.mods_dir:
        mods_source = args.mods_dir.expanduser().resolve()
        require_local_steamodded(mods_source)
        if output == mods_source or mods_source in output.parents or output in mods_source.parents:
            raise ValueError("Mods input and output must not overlap")
    return source, output, mods_source


def planned_mods(args):
    registry = json.loads((ROOT / "cache" / "mods" / "mod-sources.json").read_text(encoding="utf-8"))
    entries = registry["core"] + registry["extras"]
    names = args.select_mods or []
    if args.download_mods:
        names = [item["directory"] for item in (entries if args.download_mods == "all" else registry["core"])]
    chosen = resolve_mods(names, entries)
    return [item for item in entries if item["directory"] in chosen]


def print_plan(args):
    print(heading("Step 4 - Review"))
    print(bold("Game:    ") + str(args.game.expanduser().resolve()))
    print(bold("Output:  ") + str(args.output.expanduser().resolve()))
    print(bold("Saves:   ") + args.identity + note(" (existing saves are not copied or deleted)"))
    print(bold("Loader:  ") + "Lua-natic " + installer_version() + note(" (required)"))
    if args.mods_dir:
        print(bold("Mods:    ") + "local folder " + str(args.mods_dir))
    else:
        entries = planned_mods(args)
        print(bold("Mods:    ") + (", ".join(item.get("label", item["directory"]) for item in entries) or "none"))
    command = [sys.executable, str(ROOT / "installer.py"), "--game", str(args.game.expanduser().resolve()),
               "--output", str(args.output.expanduser().resolve()), "--identity", args.identity]
    if args.mods_dir:
        command += ["--mods-dir", str(args.mods_dir.expanduser().resolve())]
    else:
        names = [item["directory"] for item in planned_mods(args)]
        if names:
            command += ["--select-mods"] + names
    print(note("\nSame setup without the menu:"))
    print(dim(subprocess.list2cmdline(command) if os.name == "nt" else shlex.join(command)))
    print(warn("\nYour original stays untouched. Do not publish the generated game folder."))


def interactive_setup(args):
    if args.mods_dir:
        require_local_steamodded(args.mods_dir.expanduser().resolve())
    print(banner("LUA-NATIC " + installer_version(), "A fresh modded copy. Your original stays yours."))
    print(heading("Step 1 - Choose your game"))
    print("Paste a path, or drag the game folder into this terminal.")
    while True:
        try:
            args.game = prompt_path("Game folder, .love archive, or .app", args.game)
            validate_game_path(args.game.expanduser().resolve())
            break
        except ValueError as error:
            print("  " + bad(str(error)))
    print(heading("Step 2 - Choose an output folder"))
    print("Use a new folder; existing folders are never overwritten.")
    while True:
        try:
            args.output = prompt_path("Output", args.output)
            validate_paths(args)
            break
        except ValueError as error:
            if args.mods_dir and not args.mods_dir.expanduser().is_dir():
                raise
            print("  " + bad(str(error)))
    if args.mods_dir:
        print(note("Lua-natic is required. Using local mods from: ") + str(args.mods_dir))
    else:
        registry = json.loads((ROOT / "cache" / "mods" / "mod-sources.json").read_text(encoding="utf-8"))
        entries = registry["core"] + registry["extras"]
        initial = args.select_mods
        if initial is None:
            initial = [item["directory"] for item in (
                entries if args.download_mods == "all" else registry["core"]
            )]
        args.select_mods = choose_mods(initial, entries, plain=args.plain)
        args.download_mods = None
    print_plan(args)
    if args.dry_run:
        return
    if input(bold("Create this game folder? [y/N]: ")).strip().lower() not in {"y", "yes"}:
        print(note("Cancelled. No files changed."))
        raise SystemExit(0)


def main():
    from desktop import main as desktop_main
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
