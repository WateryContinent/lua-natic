#!/usr/bin/env python3
"""Prepare a local, user-supplied game. No game files ship with this program."""

import argparse
import base64
import hashlib
import io
import json
import os
from pathlib import Path, PurePosixPath
import re
import shutil
import stat
import sys
import tarfile
import tempfile
from urllib.parse import quote
from urllib.request import Request, urlopen
import zipfile


ROOT = Path(__file__).resolve().parent
MODULES = ("runtime", "patches", "filesystem", "regex", "toml", "compatibility")
GAME_DIRS = {"engine", "functions", "localization", "resources"}
NATIVE_SUFFIXES = {".dll", ".dylib", ".so", ".exe", ".nro", ".nsp", ".xci"}
MAX_DOWNLOAD = 128 * 1024 * 1024
MAX_EXPANDED = 1024 * 1024 * 1024


def ignored(name):
    return name.startswith("._") or name in {".DS_Store", "__MACOSX", ".git", ".github"}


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


def download(url):
    request = Request(url, headers={"User-Agent": "portable-balatro-installer"})
    with urlopen(request, timeout=60) as response:
        data = response.read(MAX_DOWNLOAD + 1)
    if len(data) > MAX_DOWNLOAD:
        raise ValueError("Download exceeds the 128 MiB limit")
    return data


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


def install_downloads(selection, mods_dir):
    registry = json.loads((ROOT / "mod-sources.json").read_text(encoding="utf-8"))
    entries = registry["core"] + (registry["extras"] if selection == "all" else [])
    records = []
    for item in entries:
        destination = mods_dir / item["directory"]
        destination.mkdir()
        repo = item["repository"]
        print("Downloading " + item["directory"], flush=True)
        record = dict(item)
        if "tree" in item:
            url = "https://api.github.com/repos/" + repo + "/git/trees/" + item["tree"] + "?recursive=1"
            tree = json.loads(download(url))
            if tree.get("truncated"):
                raise ValueError("Incomplete deck-skin source tree")
            blobs = []
            for member in tree["tree"]:
                parts = safe_parts(member["path"])
                if any(ignored(part) for part in parts) or member["type"] != "blob":
                    continue
                if member.get("mode") not in {"100644", "100755"}:
                    raise ValueError("Deck-skin links are not supported")
                url = "https://api.github.com/repos/" + repo + "/git/blobs/" + member["sha"]
                blob = json.loads(download(url))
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
            url = "https://api.github.com/repos/" + repo + "/tarball/" + quote(item["ref"], safe="")
            data = download(url)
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


def configure(stage, identity):
    report = []
    loader = stage / "portable_loader"
    loader.mkdir(exist_ok=True)
    shutil.copyfile(stage / "main.lua", loader / "base_main.lua")
    report.append({"file": "portable_loader/base_main.lua", "https_imports_guarded": protect_imports(loader / "base_main.lua", "https")})
    http = stage / "engine" / "http_manager.lua"
    if http.is_file():
        report.append({"file": "engine/http_manager.lua", "https_imports_guarded": protect_imports(http, "https")})
    for module in MODULES:
        shutil.copyfile(ROOT / "loader" / "portable_loader" / (module + ".lua"), loader / (module + ".lua"))
    shutil.copyfile(ROOT / "loader" / "main.lua", stage / "main.lua")
    with (stage / "conf.lua").open("a", encoding="utf-8") as output:
        output.write(
            "\n-- portable-balatro: isolated save identity\n"
            "local portable_original_conf = love.conf\n"
            "function love.conf(t)\n"
            "    if portable_original_conf then portable_original_conf(t) end\n"
            "    t.identity = '" + identity + "'\n"
            "    t.appendidentity = true\n"
            "end\n"
        )
    for mod in (stage / "mods").iterdir():
        if not mod.is_dir() or ignored(mod.name):
            continue
        # Identify Steamodded by its core module layout, not the folder name.
        core = mod / "src" / "core.lua"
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
            state = inject_function_guard(index, r"SMODS\." + name + r"\s*=\s*function\([^\n)]*\)", "portable-balatro: offline-" + name, body)
            report.append({"file": str(index.relative_to(stage)), "guard": name, "status": state})
        state = inject_function_guard(
            utils, r"function\s+SMODS\.restart_game\s*\(\s*\)", "portable-balatro: manual-restart",
            "        sendWarnMessage('Closing game; please reopen it manually', 'Restart')\n"
            "        love.event.quit()\n"
            "        return",
        )
        report.append({"file": str(utils.relative_to(stage)), "guard": "restart", "status": state})
    return report


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--game", required=True, type=Path, help="Your game directory, .love archive, or macOS .app")
    parser.add_argument("--output", type=Path, default=ROOT / "dist" / "Balatro.love")
    group = parser.add_mutually_exclusive_group()
    group.add_argument("--mods-dir", type=Path, help="Copy your own mods, without downloading")
    group.add_argument("--download-mods", choices=("core", "all"), help="Opt in to downloads from listed upstream repositories")
    parser.add_argument("--identity", default="BalatroNative", help="Separate LOVE save identity")
    args = parser.parse_args()
    if not re.fullmatch(r"[A-Za-z0-9_-]{1,64}", args.identity):
        parser.error("Identity must be 1-64 letters, digits, underscores or hyphens")
    source = args.game.expanduser().resolve()
    output = args.output.expanduser().resolve()
    if output.exists() or args.output.expanduser().is_symlink():
        parser.error("Output already exists; choose a new directory")
    if output == source or source in output.parents or output in source.parents:
        parser.error("Input and output must not overlap")
    if output == ROOT or (ROOT in output.parents and ROOT / "dist" not in output.parents):
        parser.error("Repository-local output must be inside ignored dist/")
    if args.mods_dir:
        mods_source = args.mods_dir.expanduser().resolve()
        if not mods_source.is_dir():
            parser.error("--mods-dir must be an existing directory")
        if output == mods_source or mods_source in output.parents or output in mods_source.parents:
            parser.error("Mods input and output must not overlap")
    output.parent.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(prefix=".portable-balatro-", dir=output.parent) as temporary:
        stage = Path(temporary) / "game"
        stage.mkdir()
        copy_game(source, stage)
        if not all((stage / name).is_file() for name in ("main.lua", "conf.lua", "game.lua")):
            raise ValueError("Input did not provide the required game files")
        if not all((stage / name).is_dir() for name in GAME_DIRS):
            raise ValueError("Input is missing game resource/code directories")
        mods = stage / "mods"
        mods.mkdir()
        records = []
        if args.mods_dir:
            copy_tree(mods_source, mods)
        elif args.download_mods:
            records = install_downloads(args.download_mods, mods)
        changes = configure(stage, args.identity)
        (stage / "portable-install.json").write_text(json.dumps({
            "format": 1, "save_identity": args.identity, "downloads": records,
            "compatibility_changes": changes, "contains_user_game_files": True,
        }, indent=2) + "\n", encoding="utf-8")
        if output.exists():
            raise ValueError("Output appeared during setup; refusing to replace it")
        os.rename(stage, output)
    print("Prepared: " + str(output))
    print("Contains your game files: do not publish this output.")
    print("No game launched. Steam/platform initialization was not modified.")


if __name__ == "__main__":
    try:
        main()
    except (OSError, ValueError, KeyError, tarfile.TarError, zipfile.BadZipFile) as error:
        print("Setup failed: " + str(error), file=sys.stderr)
        sys.exit(1)
