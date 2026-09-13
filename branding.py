"""Install supplied artwork and update Windows icon resources without host tools."""
from pathlib import Path
import shutil
import struct
import subprocess
import tempfile


ICONS = {
    'baron-mime': ('Baron/Mime', 'LuaNaticBaronMime'),
    'photochad': ('Photochad', 'LuaNaticPhotochad'),
    'cryptid-1': ('Cryptid 1', 'LuaNaticCryptid1'),
    'cryptid-2': ('Cryptid 2', 'LuaNaticCryptid2'),
    'soul-perko': ('Soul/Perko', 'LuaNaticSoulPerko'),
}


def choose_icon(default):
    print('\nChoose an app icon:')
    options = list(ICONS)
    for number, name in enumerate(options, 1):
        print(f' {number}. {ICONS[name][0]}' + (' (default)' if name == default else ''))
    while True:
        choice = input(f'Icon [{options.index(default) + 1}]: ').strip()
        if not choice:
            return default
        if choice.isdecimal() and 1 <= int(choice) <= len(options):
            return options[int(choice) - 1]
        if choice in ICONS:
            return choice
        print('Choose a number from 1 to 5.')


def create_macos_icon(source, destination):
    """Bake a rounded, inset Mac icon using built-in macOS tools."""
    script = r'''
ObjC.import('AppKit');
function run(args) {
    var source = $.NSImage.alloc.initWithContentsOfFile(args[0]);
    if (!source) throw new Error('Could not open the app icon');
    var image = $.NSImage.alloc.initWithSize($.NSMakeSize(1024, 1024));
    image.lockFocus;
    $.NSGraphicsContext.currentContext.imageInterpolation = $.NSImageInterpolationHigh;
    $.NSColor.clearColor.set;
    $.NSRectFill($.NSMakeRect(0, 0, 1024, 1024));
    var bounds = $.NSMakeRect(100, 100, 824, 824);
    $.NSBezierPath.bezierPathWithRoundedRectXRadiusYRadius(bounds, 184, 184).addClip;
    source.drawInRectFromRectOperationFraction(bounds, $.NSZeroRect,
        $.NSCompositingOperationSourceOver, 1);
    image.unlockFocus;
    var bitmap = $.NSBitmapImageRep.imageRepWithData(image.TIFFRepresentation);
    var data = bitmap.representationUsingTypeProperties($.NSPNGFileType, $({}));
    if (!data.writeToFileAtomically(args[1], true)) throw new Error('Could not write the Mac icon');
}
'''
    master = destination / 'icon-macos.png'
    subprocess.run(['/usr/bin/osascript', '-l', 'JavaScript', '-e', script,
                    str(source), str(master)], check=True, capture_output=True, text=True)
    with tempfile.TemporaryDirectory(prefix='lua-natic-icon-') as temporary:
        iconset = Path(temporary) / 'Lua-natic.iconset'
        iconset.mkdir()
        for size in (16, 32, 128, 256, 512):
            for density in (1, 2):
                name = f'icon_{size}x{size}' + ('@2x' if density == 2 else '') + '.png'
                pixels = str(size * density)
                subprocess.run(['/usr/bin/sips', '-z', pixels, pixels, str(master),
                                '--out', str(iconset / name)], check=True, stdout=subprocess.DEVNULL)
        subprocess.run(['/usr/bin/iconutil', '-c', 'icns', str(iconset),
                        '-o', str(destination / 'icon.icns')], check=True)


def install_artwork(root, game, choice, target=None):
    source = root / 'assets' / 'branding'
    destination = game / 'portable_loader' / 'branding'
    destination.mkdir(parents=True, exist_ok=True)
    shutil.copyfile(source / 'logo.png', destination / 'logo.png')
    for extension in ('png', 'ico', 'icns'):
        shutil.copyfile(source / 'icons' / choice / f'icon.{extension}', destination / f'icon.{extension}')
    if target in ('macos', 'ios'):
        try:
            create_macos_icon(source / 'icons' / choice / 'icon.png', destination)
        except (OSError, subprocess.CalledProcessError) as error:
            # Rounding is cosmetic. Restore both icon paths if conversion fails.
            shutil.copyfile(source / 'icons' / choice / 'icon.icns', destination / 'icon.icns')
            (destination / 'icon-macos.png').unlink(missing_ok=True)
            print('  Could not round the Mac icon; continuing with the original icon.')
            detail = getattr(error, 'stderr', None)
            if detail:
                print('  ' + detail.strip().splitlines()[-1])
    shutil.copyfile(root / 'loader/portable_loader/branding.lua', game / 'portable_loader/branding.lua')
    shutil.copyfile(root / 'loader/portable_loader/settings.lua', game / 'portable_loader/settings.lua')
    shutil.copyfile(root / 'loader/portable_loader/music.lua', game / 'portable_loader/music.lua')
    music = game / 'portable_loader/music'
    music.mkdir(parents=True, exist_ok=True)
    shutil.copyfile(root / 'assets/music/main-menu.wav', music / 'main-menu.wav')
    shutil.copyfile(root / 'loader/portable_loader/save_profiles.lua', game / 'portable_loader/save_profiles.lua')
    shutil.copyfile(destination / 'icon.png', game / 'resources/icon.png')
    (destination / 'choice.txt').write_text(choice + '\n')
    (game / 'lua-natic-icon.xcconfig').write_text(
        '// Selected by the Lua-natic installer.\n'
        f'ASSETCATALOG_COMPILER_APPICON_NAME = {ICONS[choice][1]}\n')


def set_windows_icon(executable, icon):
    """Preserve the PE's existing resources, adding a replacement resource section."""
    data = bytearray(Path(executable).read_bytes())
    ico = Path(icon).read_bytes()
    u16 = lambda offset: struct.unpack_from('<H', data, offset)[0]
    u32 = lambda offset: struct.unpack_from('<I', data, offset)[0]
    align = lambda value, boundary: (value + boundary - 1) // boundary * boundary
    if data[:2] != b'MZ':
        raise ValueError('The Windows runtime is not a PE executable.')
    pe = u32(0x3c)
    if data[pe:pe + 4] != b'PE\0\0':
        raise ValueError('The Windows runtime has an invalid PE header.')
    count = u16(pe + 6)
    optional = pe + 24
    magic = u16(optional)
    if magic not in (0x10b, 0x20b):
        raise ValueError('Unsupported Windows executable format.')
    directories = optional + (112 if magic == 0x20b else 96)
    section_alignment, file_alignment = u32(optional + 32), u32(optional + 36)
    table = optional + u16(pe + 20)
    sections = []
    for index in range(count):
        header = table + index * 40
        virtual_size, rva, raw_size, raw = struct.unpack_from('<IIII', data, header + 8)
        sections.append((rva, virtual_size, raw, raw_size))
    new_header = table + count * 40
    first_raw = min(s[2] for s in sections if s[3])
    if new_header + 40 > min(first_raw, u32(optional + 60)):
        raise ValueError('This Windows runtime has no room for an icon resource section.')

    def file_offset(rva):
        for start, virtual_size, raw, raw_size in sections:
            if start <= rva < start + max(virtual_size, raw_size):
                return raw + rva - start
        raise ValueError('Invalid resource address in the Windows runtime.')

    resources = {}
    resource_rva = u32(directories + 16)
    if resource_rva:
        base = file_offset(resource_rva)
        def read_directory(offset, depth=0):
            if depth > 8:
                raise ValueError('Invalid nested Windows resources.')
            result = {}
            named, numbered = struct.unpack_from('<HH', data, base + offset + 12)
            for index in range(named + numbered):
                key, value = struct.unpack_from('<II', data, base + offset + 16 + index * 8)
                if key & 0x80000000:
                    name_offset = base + (key & 0x7fffffff)
                    length = u16(name_offset)
                    key = bytes(data[name_offset + 2:name_offset + 2 + 2 * length]).decode('utf-16le')
                if value & 0x80000000:
                    result[key] = read_directory(value & 0x7fffffff, depth + 1)
                else:
                    address, size, codepage, _ = struct.unpack_from('<IIII', data, base + value)
                    start = file_offset(address)
                    result[key] = (bytes(data[start:start + size]), codepage)
            return result
        resources = read_directory(0)
    reserved, kind, image_count = struct.unpack_from('<HHH', ico)
    if reserved or kind != 1 or not image_count:
        raise ValueError('Invalid application icon file.')
    images = {}
    group = bytearray(struct.pack('<HHH', 0, 1, image_count))
    for index in range(image_count):
        offset = 6 + index * 16
        width, height, colours, reserved, planes, bits, size, address = struct.unpack_from('<BBBBHHII', ico, offset)
        image_id = index + 1
        images[image_id] = {1033: (ico[address:address + size], 0)}
        group.extend(struct.pack('<BBBBHHIH', width, height, colours, reserved, planes, bits, size, image_id))
    groups = resources.get(14, {})
    resources[3] = images
    resources[14] = {key: {language: (bytes(group), 0) for language in languages}
                     for key, languages in groups.items()} if groups else {1: {1033: (bytes(group), 0)}}

    new_rva = align(max(rva + max(size, raw_size) for rva, size, _, raw_size in sections), section_alignment)
    blob = bytearray()
    leaves = []
    def allocate(size, alignment=4):
        offset = align(len(blob), alignment)
        blob.extend(b'\0' * (offset + size - len(blob)))
        return offset
    def emit_directory(tree):
        keys = sorted(tree, key=lambda key: (0, key) if isinstance(key, str) else (1, key))
        start = allocate(16 + 8 * len(keys))
        named = sum(isinstance(key, str) for key in keys)
        struct.pack_into('<HH', blob, start + 12, named, len(keys) - named)
        for index, key in enumerate(keys):
            key_value = key
            if isinstance(key, str):
                encoded = key.encode('utf-16le')
                name_offset = allocate(2 + len(encoded), 2)
                struct.pack_into('<H', blob, name_offset, len(encoded) // 2)
                blob[name_offset + 2:name_offset + 2 + len(encoded)] = encoded
                key_value = name_offset | 0x80000000
            value = tree[key]
            if isinstance(value, dict):
                value_offset = emit_directory(value) | 0x80000000
            else:
                value_offset = allocate(16)
                leaves.append((value_offset, value))
            struct.pack_into('<II', blob, start + 16 + index * 8, key_value, value_offset)
        return start
    emit_directory(resources)
    for entry, (content, codepage) in leaves:
        offset = allocate(len(content))
        blob[offset:offset + len(content)] = content
        struct.pack_into('<IIII', blob, entry, new_rva + offset, len(content), codepage, 0)
    raw_start = align(len(data), file_alignment)
    raw_size = align(len(blob), file_alignment)
    data.extend(b'\0' * (raw_start + raw_size - len(data)))
    data[raw_start:raw_start + len(blob)] = blob
    struct.pack_into('<8sIIIIIIHHI', data, new_header, b'.lnicon\0', len(blob), new_rva,
                     raw_size, raw_start, 0, 0, 0, 0, 0x40000040)
    struct.pack_into('<H', data, pe + 6, count + 1)
    struct.pack_into('<I', data, optional + 8, u32(optional + 8) + raw_size)
    struct.pack_into('<I', data, optional + 56, align(new_rva + len(blob), section_alignment))
    struct.pack_into('<I', data, optional + 64, 0)  # Changed files have no valid PE checksum/signature.
    struct.pack_into('<II', data, directories + 16, new_rva, len(blob))
    struct.pack_into('<II', data, directories + 32, 0, 0)
    Path(executable).write_bytes(data)
