"""Discover user-supplied mods without executing their code."""
from contextlib import contextmanager
import json
from pathlib import Path
import re
import shutil
import stat
import tempfile
import zipfile

WARNING = ('Manually added mods may work, but compatibility with Lua-natic is not guaranteed. '
           'Their dependencies are not installed automatically. Only add mods you trust; '
           'mods can execute code when the game starts.')
CATALOG_IDS = {'HandyBalatro': 'Handy', 'Banner': 'banner'}


def metadata(source, api):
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


def mod_root(source, api):
    for _ in range(4):
        data = metadata(source, api)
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
def prepared(path, api):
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
            yield mod_root(root, api)
    elif path.is_dir() or path.suffix.lower() == '.lua':
        yield mod_root(path, api)
    else:
        raise ValueError('Use a mod folder, .zip, or .lua file.')


def scan(folder, api, reserved=()):
    if folder.is_symlink() or (folder.exists() and not folder.is_dir()):
        raise ValueError('The local mods path must be a normal folder: ' + str(folder))
    results, notices, seen = [], [], set()
    if not folder.exists():
        return results, notices
    blocked = {CATALOG_IDS.get(name, name).casefold() for name in reserved} | {'steamodded'}
    for path in sorted(folder.iterdir(), key=lambda item: item.name.casefold()):
        if api.ignored(path.name) or path.name.startswith('.'):
            continue
        try:
            with prepared(path, api) as (_, data):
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


def choose(folder, api, reserved=(), interactive=False, create=True):
    if folder.is_symlink() or (folder.exists() and not folder.is_dir()):
        raise ValueError('The local mods path must be a normal folder: ' + str(folder))
    if create:
        folder.mkdir(parents=True, exist_ok=True)
    disabled = set()
    while True:
        items, notices = scan(folder, api, reserved)
        print('\nLocal mods: ' + str(folder))
        print('Drop mod folders, ZIPs or Lua files here. Native libraries are not included.')
        print('WARNING: ' + WARNING)
        for notice in notices:
            print('  ' + notice)
        if not interactive:
            for item in items:
                print('  ' + item['name'] + ' (' + item['version'] + ')')
            return items
        while True:
            if not items:
                print('  No additional mods detected.')
            for number, item in enumerate(items, 1):
                mark = ' ' if item['path'] in disabled else 'x'
                print(f" {number}. [{mark}] {item['name']} ({item['version']})")
            answer = input('Number: tick/untick | R: rescan | A: all | N: none | Enter: continue | Q: cancel\n> ').strip().lower()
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
                print('Choose a listed number, R, A, N, Enter or Q.')


def install(items, destination, api):
    records = []
    existing = {item.name.casefold() for item in destination.iterdir()}
    for item in items:
        with prepared(Path(item['path']), api) as (source, data):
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
            print('  Added local mod: ' + data['name'])
    return records
