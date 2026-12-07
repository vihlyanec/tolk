#!/usr/bin/env python3
"""Package the Xcode project and local installer inside the Mac app's signature."""

import argparse
import hashlib
import json
from pathlib import Path, PurePosixPath
import re
import stat
import subprocess
import sys
import zipfile

ROOT = Path(__file__).resolve().parents[1]
BUNDLE_ID = 'local.takt.phone'
CONFIG = 'Sources/TolkPhone/TolkPhone.xcconfig'
INSTALLER = 'scripts/install_iphone_release.py'
FIXED_FILES = {
    'TolkPhone.xcodeproj/project.pbxproj',
    'TolkPhone.xcodeproj/xcshareddata/xcschemes/TolkPhone.xcscheme',
    'TolkPhone-Info.plist',
    CONFIG,
    'Sources/TolkPhone/Assets.xcassets/Contents.json',
    'Sources/TolkPhone/Assets.xcassets/AppIcon.appiconset/Contents.json',
    'Sources/TolkPhone/Assets.xcassets/AppIcon.appiconset/Tolk.png',
    'Sources/CSQLite/module.modulemap',
    'Sources/CSQLite/shim.h',
    INSTALLER,
}
SWIFT_DIRS = ('Sources/TolkPhone', 'Sources/TaktCore')
INPUT_PATHS = ('TolkPhone.xcodeproj', 'TolkPhone-Info.plist', *SWIFT_DIRS, 'Sources/CSQLite', INSTALLER)


def included(name):
    path = PurePosixPath(name)
    return name in FIXED_FILES or (
        any(path.is_relative_to(directory) for directory in SWIFT_DIRS)
        and path.suffix == '.swift'
        and all(not part.startswith('.') and part != 'xcuserdata' for part in path.parts)
        and '\\' not in name
    )


def git(root, *args):
    return subprocess.run(['git', *args], cwd=root, check=True, stdout=subprocess.PIPE).stdout


def collect_sources(root, commit):
    if commit:
        revision = git(root, 'rev-parse', '--verify', '--end-of-options', f'{commit}^{{commit}}').decode().strip()
        listing = git(root, 'ls-tree', '-r', '-z', revision, '--', *INPUT_PATHS)
        names = []
        for line in listing.decode().split('\0'):
            if not line:
                continue
            details, name = line.split('\t', 1)
            if included(name):
                if details.split()[0] not in {'100644', '100755'}:
                    raise ValueError(f'Требуется обычный файл в Git: {name}')
                names.append(name)
        if not names:
            raise ValueError('В выбранном коммите нет исходников iPhone')
        return {name: git(root, 'cat-file', 'blob', f'{revision}:{name}') for name in names}

    listing = git(root, 'ls-files', '-z', '--cached', '--others', '--exclude-standard', '--', *INPUT_PATHS)
    sources = {}
    for name in set(listing.decode().split('\0')):
        if included(name):
            path = root / name
            if path.resolve() != path or not stat.S_ISREG(path.lstat().st_mode):
                raise ValueError(f'Требуется обычный файл: {name}')
            sources[name] = path.read_bytes()
    return sources


def package(root, destination, commit=None):
    sources = collect_sources(root.resolve(), commit)
    missing = FIXED_FILES - sources.keys()
    if missing:
        raise ValueError('Не найдены файлы для обновления iPhone: ' + ', '.join(sorted(missing)))
    for directory in SWIFT_DIRS:
        if not any(name.startswith(directory + '/') and name.endswith('.swift') for name in sources):
            raise ValueError(f'Нет исходников Swift в {directory}')

    settings = re.findall(r'^[ \t]*(PRODUCT_BUNDLE_IDENTIFIER|MARKETING_VERSION|CURRENT_PROJECT_VERSION)[ \t]*=[ \t]*(\S+)[ \t]*$',
                          sources[CONFIG].decode(), re.MULTILINE)
    values = dict(settings)
    version = values.get('MARKETING_VERSION', '')
    build = values.get('CURRENT_PROJECT_VERSION', '')
    if (len(settings) != 3 or values.get('PRODUCT_BUNDLE_IDENTIFIER') != BUNDLE_ID
            or not re.fullmatch(r'[0-9]+\.[0-9]+(?:\.[0-9]+)?', version)
            or not re.fullmatch(r'[1-9][0-9]{0,3}', build)):
        raise ValueError('Проверьте идентификатор, версию и номер сборки в TolkPhone.xcconfig')

    installer = sources.pop(INSTALLER)
    destination.mkdir()
    archive_path = destination / 'TolkPhone.zip'
    with zipfile.ZipFile(archive_path, 'w') as archive:
        for name, content in sorted(sources.items()):
            entry = zipfile.ZipInfo(name)
            entry.create_system = 3
            entry.external_attr = (stat.S_IFREG | 0o644) << 16
            archive.writestr(entry, content)
    manifest = dict(schema=1, bundle_id=BUNDLE_ID, version=version, build=int(build),
                    sha256=hashlib.sha256(archive_path.read_bytes()).hexdigest())
    (destination / 'manifest.json').write_text(json.dumps(manifest, indent=2) + '\n', encoding='utf-8')
    (destination / 'install.py').write_bytes(installer)


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description='Вложить обновление iPhone в сборку Mac')
    parser.add_argument('destination', type=Path)
    parser.add_argument('--commit')
    args = parser.parse_args()
    try:
        package(ROOT, args.destination, args.commit)
    except (OSError, ValueError, subprocess.CalledProcessError, zipfile.BadZipFile) as error:
        sys.exit(f'Ошибка подготовки обновления iPhone: {error}')
