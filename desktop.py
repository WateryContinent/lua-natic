"""Destination handling and game-free desktop runtime packaging."""
import argparse
import hashlib
import json
import os
from pathlib import Path
import plistlib
import shutil
import subprocess
import sys
import tempfile
import zipfile
from branding import ICONS, choose_icon, install_artwork, set_windows_icon


NAMES = {'folder': 'Lua-natic.love', 'macos': 'Lua-natic.app', 'windows': 'Lua-natic'}


def path_value(value):
    text = str(value).strip()
    if len(text) >= 2 and text[0] == text[-1] and text[0] in "\"'":
        text = text[1:-1]
    if not text:
        raise ValueError('Please enter a path.')
    return Path(os.path.expandvars(os.path.expanduser(text))).absolute()


def destination(args, root):
    if args.destination:
        return path_value(args.destination) / NAMES[args.target]
    if args.output:
        output = path_value(args.output)
        if output.is_dir() and output.suffix.lower() not in ('.app', '.love'):
            print(f'Using this folder as the destination: {output}')
            return output / NAMES[args.target]
        if args.target == 'macos':
            return output.parent / NAMES['macos']
        return output
    return root / 'dist' / NAMES[args.target]


def check_output(output, source, mods, root, target):
    output = output.resolve()
    if output.exists() or output.is_symlink():
        raise ValueError(f'Already exists: {output}\nChoose another name; existing files will not be replaced.')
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


def package_game(game, temporary, target, root):
    if target == 'folder':
        return game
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
    subprocess.run(['/usr/bin/ditto', '-x', '-k', str(runtime), str(unpacked)], check=True)
    apps = list(unpacked.glob('*.app'))
    if len(apps) != 1:
        raise ValueError('Expected one application in the Mac runtime archive.')
    app = apps[0]
    resources = app / 'Contents' / 'Resources'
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
    subprocess.run(['/usr/bin/codesign', '--force', '--deep', '--sign', '-', str(app)], check=True)
    return app


def main(api):
    parser = argparse.ArgumentParser(description='Create a Lua-natic game folder, Mac app, or Windows app.')
    parser.add_argument('--version', action='version', version=api.installer_version())
    parser.add_argument('--target', choices=NAMES, default='folder')
    parser.add_argument('--icon', choices=ICONS, default='cryptid-1', help='App icon (default: cryptid-1).')
    parser.add_argument('--game')
    location = parser.add_mutually_exclusive_group()
    location.add_argument('--output', help='New output path; Mac app names are fixed to Lua-natic.app. An existing ordinary folder is treated as a destination.')
    location.add_argument('--destination', help='Parent folder in which to create the output.')
    parser.add_argument('--interactive', action='store_true')
    parser.add_argument('--plain', action='store_true')
    parser.add_argument('--dry-run', action='store_true')
    parser.add_argument('--list-mods', action='store_true')
    parser.add_argument('--identity', default='BalatroNative')
    choices = parser.add_mutually_exclusive_group()
    choices.add_argument('--mods-dir')
    choices.add_argument('--download-mods', choices=['core', 'all'])
    choices.add_argument('--select-mods', nargs='+')
    args = parser.parse_args()
    root = api.ROOT.resolve()
    catalog = json.loads((root / 'mod-sources.json').read_text())
    entries = catalog['core'] + catalog['extras']
    unavailable = {entry['directory']: entry for entry in entries if entry.get('unavailable_reason')}
    for requested in args.select_mods or []:
        if requested in unavailable:
            raise ValueError(unavailable[requested]['unavailable_reason'])
    if args.list_mods:
        for entry in entries:
            print(f"{entry['directory']}: {entry.get('label', entry['directory'])}" +
                  (' (required)' if entry['directory'] == 'Steamodded' else ''))
        return
    interactive = args.interactive or len(sys.argv) == 1 or (args.plain and not args.game)
    if interactive and not sys.stdin.isatty():
        parser.error('Use --game and --destination when running without a terminal.')
    if interactive:
        print(f'Lua-natic {api.installer_version()}\nYour original game will stay untouched.\n')
        if '--target' not in sys.argv:
            print('1. Game folder (Switch, Linux, or Xcode)\n2. Windows .exe and DLLs\n3. Mac .app')
            while True:
                answer = input('Build type [1]: ').strip() or '1'
                if answer in ('1', '2', '3'):
                    args.target = ('folder', 'windows', 'macos')[int(answer) - 1]
                    break
                print('Choose 1, 2, or 3.')
        while True:
            try:
                if not args.game:
                    args.game = str(api.prompt_path('Original game file or folder', None))
                source = path_value(args.game)
                api.validate_game_path(source)
                break
            except (ValueError, OSError) as error:
                print(error)
                args.game = None
    elif not args.game:
        parser.error('Supply --game, or run without arguments for the menu.')
    else:
        source = path_value(args.game)
        api.validate_game_path(source)
    mods = path_value(args.mods_dir) if args.mods_dir else None
    if mods:
        api.require_local_steamodded(mods)
    if args.target == 'macos' and sys.platform != 'darwin':
        raise ValueError('Mac app packaging requires macOS. Windows and game-folder outputs are cross-platform.')
    output = destination(args, root)
    if interactive and not (args.output or args.destination):
        while True:
            try:
                parent = api.prompt_path('Destination folder', output.parent)
                name = NAMES[args.target]
                print(f'Output name: {name}')
                output = check_output(path_value(parent) / name, source, mods, root, args.target)
                break
            except (OSError, ValueError) as error:
                print(error)
    else:
        output = check_output(output, source, mods, root, args.target)
    if not api.re.fullmatch(r'[A-Za-z0-9_-]{1,64}', args.identity):
        raise ValueError('Save identity must use 1-64 letters, digits, underscores, or hyphens.')
    selected = args.select_mods or ([e['directory'] for e in entries] if args.download_mods == 'all'
                                  else [e['directory'] for e in catalog['core']] if args.download_mods == 'core' or interactive
                                  else ['Steamodded'])
    if interactive and not mods:
        selected = api.choose_mods(selected, entries, plain=args.plain)
    selected = api.resolve_mods(selected, entries)
    if args.download_mods == 'all':
        for entry in unavailable.values():
            print('Skipping ' + entry['directory'] + ': ' + entry['unavailable_reason'])
    if interactive and not any(value == '--icon' or value.startswith('--icon=') for value in sys.argv):
        args.icon = choose_icon(args.icon)
    print(f'\nGame:   {source.resolve()}\nOutput: {output}\nType:   {args.target}\nSaves:  {args.identity}')
    print('Mods:   ' + (str(mods) if mods else ', '.join(e['directory'] for e in entries if e['directory'] in selected)))
    print('The output will be created at exactly the path above. Nothing existing will be replaced.')
    print('Icon:   ' + ICONS[args.icon][0])
    if args.dry_run:
        print('Preview only; no output or downloads created.')
        return
    if interactive and input('Create it here? [y/N]: ').strip().lower() not in ('y', 'yes'):
        print('Cancelled. No output created.')
        return
    output.parent.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(prefix='.lua-natic-', dir=output.parent) as temporary_path:
        temporary = Path(temporary_path)
        game = temporary / 'game'
        game.mkdir()
        print('\n1/3 Copying your game...')
        api.copy_game(source, game)
        for name in ('main.lua', 'game.lua', 'conf.lua', *api.GAME_DIRS):
            if not (game / name).exists():
                raise ValueError(f'Game input is missing {name}.')
        mod_output = game / 'mods'
        mod_output.mkdir()
        print('2/3 Preparing mods...')
        records = []
        if mods:
            api.copy_tree(mods, mod_output)
        else:
            records = api.install_downloads([e['directory'] for e in entries if e['directory'] in selected], mod_output)
        print('3/3 Installing Lua-natic and packaging...')
        changes = api.configure(game, args.identity)
        install_artwork(root, game, args.icon)
        report = {'format': 1, 'loader_version': api.installer_version(), 'save_identity': args.identity,
                  'target': args.target, 'output': str(output), 'icon': args.icon, 'downloads': records,
                  'compatibility_changes': changes, 'contains_user_game_files': True}
        (game / 'lua-natic-install.json').write_text(json.dumps(report, indent=2) + '\n')
        result = package_game(game, temporary, args.target, root)
        if output.exists() or output.is_symlink():
            raise ValueError(f'Output appeared during installation; refusing to replace it: {output}')
        result.rename(output)
    print(f'\nCreated: {output}')
    if args.target == 'windows':
        print(f'Launch:  {output / "Lua-natic.exe"}\nKeep the DLLs beside the executable.')
