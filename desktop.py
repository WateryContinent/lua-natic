"""Destination handling and game-free desktop runtime packaging."""
import argparse
import hashlib
import json
import os
from pathlib import Path
import plistlib
import shutil
import stat
import subprocess
import sys
import tempfile
import zipfile
from branding import ICONS, choose_icon, install_artwork, set_windows_icon


NAMES = {'folder': 'Lua-natic.love', 'macos': 'Lua-natic.app', 'windows': 'Lua-natic', 'ios': 'Lua-natic-iOS'}
OUTPUT_FOLDERS = {'folder': 'game', 'macos': 'macos', 'windows': 'windows', 'ios': 'xcode'}


def path_value(value, relative_to=None):
    text = str(value).strip()
    if len(text) >= 2 and text[0] == text[-1] and text[0] in "\"'":
        text = text[1:-1]
    if not text:
        raise ValueError('Please enter a path.')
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
    subprocess.run(['/usr/bin/ditto', '-x', '-k', str(runtime), str(unpacked)], check=True)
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
    subprocess.run(['/usr/bin/codesign', '--force', '--deep', '--sign', '-', str(app)], check=True)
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


def main(api):
    import traceback

    root = Path(api.__file__).resolve().parent
    try:
        if (root / 'dist').is_symlink():
            raise ValueError('The dist folder is a symbolic link. Use a normal folder next '
                             'to the installer so rebuilding cannot affect another location.')
        with BuildTransaction(root / 'dist'):
            return _main(api)
    except (KeyboardInterrupt, EOFError):
        print('\nBuild cancelled.')
        raise SystemExit(130)
    except Exception as error:
        report = traceback.format_exc()
        # Never include environment tokens in the diagnostic file or output.
        import os
        import errno
        message = str(error)
        if isinstance(error, OSError) and error.errno == errno.ENOSPC:
            message = 'Not enough disk space to finish the build. Free space on the destination drive and try again.'
        for name in ('GH_TOKEN', 'GITHUB_TOKEN'):
            token = os.environ.get(name)
            if token:
                report = report.replace(token, '[redacted]')
                message = message.replace(token, '[redacted]')
        print('\nBuild failed: ' + message)
        log = root / 'cache' / 'installer-last-error.txt'
        try:
            log.parent.mkdir(parents=True, exist_ok=True)
            log.write_text(report, encoding='utf-8')
        except OSError:
            print('Could not save the installer error log.')
        else:
            print('Error log: ' + str(log))
        print('Your original game has not been modified.')
        raise SystemExit(1)


def _main(api):
    parser = argparse.ArgumentParser(description='Create a Lua-natic game folder, desktop app, or iOS Xcode workspace.')
    parser.add_argument('--version', action='version', version=api.installer_version())
    parser.add_argument('--target', choices=NAMES, default='folder')
    parser.add_argument('--icon', choices=ICONS, default='cryptid-1', help='App icon (default: cryptid-1).')
    parser.add_argument('--game')
    location = parser.add_mutually_exclusive_group()
    location.add_argument('--output', help='Legacy option; output is always created under dist/ beside the installer.')
    location.add_argument('--destination', help='Legacy option; output is always created under dist/ beside the installer.')
    parser.add_argument('--interactive', action='store_true')
    parser.add_argument('--plain', action='store_true')
    parser.add_argument('--dry-run', action='store_true')
    parser.add_argument('--list-mods', action='store_true')
    parser.add_argument('--scan-mods', action='store_true', help='Scan the mods folder beside the installer, then exit.')
    parser.add_argument('--no-local-mods', action='store_true', help='Do not include mods from the local drop folder.')
    parser.add_argument('--identity', default='luanatic')
    choices = parser.add_mutually_exclusive_group()
    choices.add_argument('--mods-dir')
    choices.add_argument('--download-mods', choices=['core', 'all'])
    choices.add_argument('--select-mods', nargs='+')
    args = parser.parse_args()
    root = Path(api.__file__).resolve().parent
    catalog = json.loads((root / 'cache' / 'mods' / 'mod-sources.json').read_text())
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
    if args.scan_mods:
        api.local_mod_choose(root / 'mods', api, create=not args.dry_run)
        return
    interactive = args.interactive or len(sys.argv) == 1 or (args.plain and not args.game)
    if interactive and not sys.stdin.isatty():
        parser.error('Use --game when running without a terminal. Output is created under dist/ beside the installer.')
    if interactive:
        print(api.banner('LUA-NATIC ' + api.installer_version(), 'Build your game'))
        if '--target' not in sys.argv:
            print('1. Game folder (Switch or Linux)\n2. Windows .exe and DLLs\n3. Mac .app\n4. iOS / Xcode workspace')
            while True:
                answer = input('Build type [1]: ').strip() or '1'
                if answer in ('1', '2', '3', '4'):
                    args.target = ('folder', 'windows', 'macos', 'ios')[int(answer) - 1]
                    break
                print('Choose 1, 2, 3, or 4.')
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
    if args.target == 'ios':
        require_ios_tools(root)
    output = destination(args, root)
    dist = root / 'dist'
    if dist.is_symlink() or (dist.exists() and not dist.is_dir()):
        raise ValueError(f'The output must be a normal folder, not a file or symlink: {dist}')
    platform_dist = dist / OUTPUT_FOLDERS[args.target]
    if platform_dist.is_symlink() or (platform_dist.exists() and not platform_dist.is_dir()):
        raise ValueError(f'The platform output must be a normal folder, not a file or symlink: {platform_dist}')
    for input_path in (source, mods):
        if input_path is not None:
            input_path = input_path.resolve()
            if input_path == dist or dist in input_path.parents or input_path in dist.parents:
                raise ValueError('Keep your input game and mods outside dist so rebuilding cannot delete them.')
    occupied = platform_dist.exists() and next(platform_dist.iterdir(), None) is not None
    check_output(output, source, mods, root, args.target, replace_existing=True)
    if not api.re.fullmatch(r'[A-Za-z0-9_-]{1,64}', args.identity):
        raise ValueError('Save identity must use 1-64 letters, digits, underscores, or hyphens.')
    selected = args.select_mods or ([e['directory'] for e in entries] if args.download_mods == 'all'
                                  else [e['directory'] for e in catalog['core']] if args.download_mods == 'core' or interactive
                                  else ['Steamodded'])
    if interactive and not mods:
        selected = api.choose_mods(selected, entries, plain=args.plain)
    selected = api.resolve_mods(selected, entries)
    local_selection = []
    if mods:
        print('WARNING: ' + api.LOCAL_MOD_WARNING)
        print('Using --mods-dir only; the local drop folder is not added to this build.')
    elif not args.no_local_mods:
        local_selection = api.local_mod_choose(root / 'mods', api, reserved=selected,
                                            interactive=interactive, create=not args.dry_run)
    if args.download_mods == 'all':
        for entry in unavailable.values():
            print('Skipping ' + entry['directory'] + ': ' + entry['unavailable_reason'])
    if interactive and not any(value == '--icon' or value.startswith('--icon=') for value in sys.argv):
        args.icon = choose_icon(args.icon)
    print(f'\nGame:   {source.resolve()}\nOutput: {output}\nType:   {args.target}\nSaves:  {args.identity}')
    print('Mods:   ' + (str(mods) if mods else ', '.join(e['directory'] for e in entries if e['directory'] in selected)))
    if local_selection:
        print('Local:  ' + ', '.join(item['name'] for item in local_selection))
    print('The output will be created at exactly the path above.')
    if occupied:
        print(f'WARNING: All contents of {platform_dist} will be deleted only if you confirm below.')
        print('Other platform folders and older exports directly under dist will be kept.')
    print('Icon:   ' + ICONS[args.icon][0])
    if args.target == 'ios':
        print('Xcode:  ' + str(output / 'Lua-natic.xcworkspace'))
        print('Prepares Apple source and dependencies. Select your signing team in Xcode; no build or device launch is performed.')
    for entry in entries:
        if entry['directory'] in selected and entry.get('compatibility_warning') and not mods:
            print('\nCompatibility warning: ' + entry['compatibility_warning'])
            print('This installs the mod files only; its own dependency checks remain in place.')
    if args.dry_run:
        print('Preview only; no output or downloads created.')
        return
    if occupied:
        if not sys.stdin.isatty():
            raise ValueError(f'{platform_dist} is not empty. Run in a terminal to confirm deleting this platform folder.')
        if input(f'Delete EVERYTHING in {platform_dist} and rebuild this platform? [y/N]: ').strip().lower() not in ('y', 'yes'):
            print('Cancelled. Existing files kept.')
            return
        remove_build_path(platform_dist)
    elif interactive and input('Create it here? [y/N]: ').strip().lower() not in ('y', 'yes'):
        print('Cancelled. No output created.')
        return
    output.parent.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(prefix='.lua-natic-', dir=output.parent) as temporary_path:
        temporary = Path(temporary_path)
        game = temporary / 'game'
        game.mkdir()
        print(api.heading('1/3 Copying your game'))
        api.copy_game(source, game)
        for name in ('main.lua', 'game.lua', 'conf.lua', *api.GAME_DIRS):
            if not (game / name).exists():
                raise ValueError(f'Game input is missing {name}.')
        mod_output = game / 'mods'
        mod_output.mkdir()
        print(api.heading('2/3 Preparing mods'))
        records = []
        if mods:
            api.copy_tree(mods, mod_output)
        else:
            records = api.install_downloads([e['directory'] for e in entries if e['directory'] in selected], mod_output)
        local_records = api.local_mod_install(local_selection, mod_output, api)
        print(api.heading('3/3 Installing Lua-natic and packaging'))
        changes = api.configure(game, args.identity, args.target)
        install_artwork(root, game, args.icon)
        report = {'format': 1, 'loader_version': api.installer_version(), 'save_identity': args.identity,
                  'target': args.target, 'output': str(output), 'icon': args.icon, 'downloads': records,
                  'local_mods': local_records,
                  'compatibility_changes': changes, 'contains_user_game_files': True}
        (game / 'lua-natic-install.json').write_text(json.dumps(report, indent=2) + '\n')
        result = package_game(game, temporary, args.target, root, args.icon)
        if output.exists() or output.is_symlink():
            raise ValueError(f'Output appeared during installation; refusing to replace it: {output}')
        result.rename(output)
    print(f'\nCreated: {output}')
    if args.target == 'windows':
        print(f'Launch:  {output / "Lua-natic.exe"}\nKeep the DLLs beside the executable.')
    elif args.target == 'ios':
        print(f'Open:    {output / "Lua-natic.xcworkspace"}')
        print('Choose Lua-natic iOS, your signing team, and your physical iPhone/iPad in Xcode, then press Run.')
