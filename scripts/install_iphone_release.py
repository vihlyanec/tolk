#!/usr/bin/env python3
"""Install the iPhone payload from this already installed, signed Mac bundle."""

import argparse
import fcntl
import hashlib
import json
import os
import plistlib
import re
import shutil
import stat
import subprocess
import tempfile
from datetime import datetime, timedelta, timezone
from pathlib import Path, PurePosixPath
from zipfile import ZipFile


BUNDLE_ID = 'local.takt.phone'
RENEW_BEFORE = timedelta(days=1)
RETRY_AFTER = timedelta(minutes=15)
APP_FILTER = f"bundleIdentifier == '{BUNDLE_ID}'"
PROJECT_FILES = {'TolkPhone-Info.plist', 'TolkPhone.xcodeproj/project.pbxproj'}
PAYLOAD_DIRECTORIES = ('TolkPhone.xcodeproj/xcshareddata/', 'Sources/TolkPhone/', 'Sources/TaktCore/', 'Sources/CSQLite/')


class UpdateError(Exception):
    pass


def run(command, failure, timeout=30):
    environment = {
        'PATH': '/usr/bin:/bin:/usr/sbin:/sbin', 'HOME': str(Path.home()),
        'TMPDIR': tempfile.gettempdir(),
    }
    xcode = Path('/Applications/Xcode.app/Contents/Developer')
    if xcode.is_dir():
        environment['DEVELOPER_DIR'] = str(xcode)
    try:
        result = subprocess.run(command, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL,
                                env=environment, timeout=timeout, check=False)
    except (OSError, subprocess.TimeoutExpired) as error:
        raise UpdateError(failure) from error
    if result.returncode:
        raise UpdateError(failure)
    return result.stdout


def device_command(arguments, failure, timeout=15):
    data = run(['/usr/bin/xcrun', 'devicectl', *arguments, '--timeout', str(timeout), '--json-output', '-'],
               failure, timeout + 5)
    try:
        return json.loads(data)['result']
    except (ValueError, KeyError) as error:
        raise UpdateError(failure) from error


def connected_phones():
    response = device_command(['list', 'devices'], 'Откройте Xcode, чтобы проверить подключение iPhone.')
    return [phone for phone in response.get('devices', [])
            if phone.get('hardwareProperties', {}).get('productType', '').startswith('iPhone')
            and phone.get('hardwareProperties', {}).get('udid')
            and phone.get('connectionProperties', {}).get('pairingState') == 'paired'
            and phone.get('connectionProperties', {}).get('tunnelState') in ('connected', 'disconnected')]


def app_on(phone):
    response = device_command(['device', 'info', 'apps', '--device', phone['identifier'], '--filter', APP_FILTER],
                              'Ожидаем доступ к приложениям на iPhone. Попробуйте разблокировать телефон.')
    return next((app for app in response.get('apps', [])
                 if app.get('bundleIdentifier') == BUNDLE_ID and app.get('builtByDeveloper')), None)


def profile(path):
    return plistlib.loads(run(['/usr/bin/security', 'cms', '-D', '-i', str(path)], 'Не удалось прочитать профиль подписи.'))


def profile_matches(value, udid, team=None):
    teams = value.get('TeamIdentifier', [])
    entitlements = value.get('Entitlements', {})
    identifier = entitlements.get('application-identifier', '')
    return (len(teams) == 1 and (team is None or teams[0] == team)
            and entitlements.get('com.apple.developer.team-identifier') == teams[0]
            and identifier.partition('.')[2] == BUNDLE_ID and entitlements.get('get-task-allow') is True
            and udid in value.get('ProvisionedDevices', []))


def development_team(udid):
    library = Path.home() / 'Library'
    folders = [library / 'MobileDevice/Provisioning Profiles', library / 'Developer/Xcode/UserData/Provisioning Profiles']
    teams = set()
    for folder in folders:
        for path in folder.glob('*.mobileprovision'):
            try:
                value = profile(path)
                if profile_matches(value, udid):
                    teams.add(value['TeamIdentifier'][0])
            except (UpdateError, ValueError, plistlib.InvalidFileException):
                continue
    if len(teams) != 1:
        raise UpdateError('Не удалось однозначно определить команду подписи. Запустите «Толк» на этом iPhone через Xcode.')
    return teams.pop()


def select_phone(phones, state):
    if state.get('udid'):
        phone = next((phone for phone in phones if phone['hardwareProperties']['udid'] == state['udid']), None)
        return (phone, app_on(phone)) if phone is not None else (None, None)
    if len(phones) > 1:
        raise UpdateError('Для первого подключения оставьте доступным один сопряжённый iPhone.')
    if not phones:
        return (None, None)
    return phones[0], app_on(phones[0])


def read_manifest(resources):
    try:
        value = json.loads((resources / 'manifest.json').read_bytes())
        if (value.get('schema') != 1 or value.get('bundle_id') != BUNDLE_ID
                or not re.fullmatch(r'\d+\.\d+(?:\.\d+)?', value.get('version', ''))
                or type(value.get('build')) is not int or value['build'] <= 0
                or not re.fullmatch(r'[0-9a-f]{64}', value.get('sha256', ''))):
            raise ValueError('unsupported manifest')
        return value
    except (OSError, TypeError, ValueError) as error:
        raise UpdateError('Не удалось прочитать версию iPhone из обновления «Толка».') from error


def extract_payload(resources, manifest, destination):
    archive_path = resources / 'TolkPhone.zip'
    digest = hashlib.sha256(archive_path.read_bytes()).hexdigest()
    if digest != manifest['sha256']:
        raise UpdateError('Архив iPhone не совпадает с архивом из подписанной сборки Mac.')
    with ZipFile(archive_path) as archive:
        entries = archive.infolist()
        names = {entry.filename for entry in entries}
        if (not PROJECT_FILES.issubset(names) or len(names) != len(entries)
                or sum(entry.file_size for entry in entries) > 32_000_000):
            raise UpdateError('Некорректный архив проекта iPhone.')
        for entry in entries:
            name = entry.filename
            path = PurePosixPath(name)
            if (path.as_posix() != name or path.is_absolute() or '..' in path.parts or '\\' in name
                    or stat.S_IFMT(entry.external_attr >> 16) not in (0, stat.S_IFREG)
                    or (name not in PROJECT_FILES and not name.startswith(PAYLOAD_DIRECTORIES))):
                raise UpdateError('Архив проекта iPhone содержит неподдерживаемый путь.')
            target = destination.joinpath(*path.parts)
            target.parent.mkdir(parents=True, exist_ok=True)
            with archive.open(entry) as source, target.open('xb') as output:
                shutil.copyfileobj(source, output)


def build_number(app):
    try:
        number = int(app['bundleVersion'])
        if number > 0:
            return number
    except (KeyError, TypeError, ValueError):
        pass
    raise UpdateError('Xcode не вернул номер установленной сборки iPhone.')


def read_date(value):
    return datetime.fromisoformat(value) if value else datetime.min.replace(tzinfo=timezone.utc)


def write_state(path, state):
    with tempfile.NamedTemporaryFile(mode='w', dir=path.parent, delete=False) as file:
        temporary = Path(file.name)
        json.dump(state, file)
    try:
        temporary.replace(path)
    finally:
        temporary.unlink(missing_ok=True)


def build_iphone(project, manifest, udid, team):
    derived = project / 'Build'
    run(['/usr/bin/xcodebuild', '-project', str(project / 'TolkPhone.xcodeproj'), '-scheme', 'TolkPhone',
         '-configuration', 'Debug', '-destination', f'id={udid}', '-derivedDataPath', str(derived),
         '-allowProvisioningUpdates', f'DEVELOPMENT_TEAM={team}', 'build'],
        'Xcode не собрал iPhone-версию. Проверьте подключение и вход в аккаунт в Xcode.', 600)
    app = derived / 'Build/Products/Debug-iphoneos/TolkPhone.app'
    run(['/usr/bin/codesign', '--verify', '--deep', '--strict', str(app)], 'Не прошла проверка подписи iPhone-сборки.')
    info = plistlib.loads((app / 'Info.plist').read_bytes())
    value = profile(app / 'embedded.mobileprovision')
    expires = value['ExpirationDate'].replace(tzinfo=timezone.utc)
    if (info.get('CFBundleIdentifier') != BUNDLE_ID or info.get('CFBundleVersion') != str(manifest['build'])
            or info.get('CFBundleShortVersionString') != manifest['version']
            or not profile_matches(value, udid, team) or expires <= datetime.now(timezone.utc)):
        raise UpdateError('Версия или подпись сборки не совпала с подключением iPhone.')
    return app, expires


def update(resources, state_path, inspect=False, manual=False):
    manifest = read_manifest(resources)
    state = json.loads(state_path.read_bytes()) if state_path.exists() else {}
    now = datetime.now(timezone.utc)
    phone, installed = select_phone(connected_phones(), state)
    if phone is None:
        return 'Ожидаем сопряжённый iPhone. Оставьте его в той же сети, что и Mac.'
    if installed is None:
        return 'На iPhone пока нет «Толка», установленного через Xcode.'
    udid = phone['hardwareProperties']['udid']
    installed_build = build_number(installed)
    packaged_build = manifest['build']
    if installed_build > packaged_build:
        return 'На iPhone установлена более новая сборка «Толка».'
    if installed_build == packaged_build and installed.get('version') != manifest['version']:
        raise UpdateError('Версия установленного приложения не совпадает с номером сборки.')
    installed_expiry = read_date(state.get('expires')) if state.get('build') == installed_build else read_date(None)
    if installed_build == packaged_build and installed_expiry > now + RENEW_BEFORE:
        return f'«Толк» {manifest["version"]} на iPhone. Подпись действует до {installed_expiry.astimezone():%d.%m, %H:%M}.'
    team = state.get('team') or development_team(udid)
    if not re.fullmatch(r'[A-Z0-9]{10}', team):
        raise UpdateError('Некорректная команда подписи iPhone.')
    if inspect:
        return f'iPhone доступен, подпись настроена. К установке готова версия {manifest["version"]}.'
    if not manual and state.get('attempt_build') == packaged_build and read_date(state.get('retry_after')) > now:
        return 'Следующая попытка обновления запланирована.'

    run(['/usr/bin/codesign', '--verify', '--deep', '--strict', str(resources.parents[2])],
        'Не прошла проверка подписи установленного «Толка» для Mac.')
    state.update(udid=udid, team=team, attempt_build=packaged_build, retry_after=(now + RETRY_AFTER).isoformat())
    write_state(state_path, state)
    with tempfile.TemporaryDirectory(prefix='tolk-phone-update-') as workspace:
        project = Path(workspace)
        extract_payload(resources, manifest, project)
        app, expiry = build_iphone(project, manifest, udid, team)
        if installed_build == packaged_build and expiry <= installed_expiry:
            return 'Xcode пока не выдал новый профиль. Повторим попытку перед истечением подписи.'
        current = app_on(phone)
        if current is None or build_number(current) != installed_build:
            return 'Версия на iPhone изменилась во время сборки. Обновление проверим снова.'
        failure = 'iPhone не принял сборку. Проверьте сеть и разблокируйте телефон.'
        run(['/usr/bin/xcrun', 'devicectl', 'device', 'install', 'app', '--device', phone['identifier'],
             '--timeout', '90', str(app)], failure, 95)
        observed = app_on(phone)
        if not observed or build_number(observed) != packaged_build or observed.get('version') != manifest['version']:
            raise UpdateError('Установка не подтверждена. Проверим версию при следующем подключении iPhone.')
    state.update(build=packaged_build, expires=expiry.isoformat(), retry_after=None)
    write_state(state_path, state)
    return f'«Толк» {manifest["version"]} установлен на iPhone.'


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument('--state-dir', type=Path, required=True)
    parser.add_argument('--inspect', action='store_true')
    parser.add_argument('--manual', action='store_true')
    arguments = parser.parse_args()
    resources = Path(__file__).resolve().parent
    try:
        arguments.state_dir.mkdir(mode=0o700, parents=True, exist_ok=True)
        with (arguments.state_dir / 'lock').open('a') as lock:
            fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
            result = update(resources, arguments.state_dir / 'state.json', arguments.inspect, arguments.manual)
    except BlockingIOError:
        result = 'Обновление iPhone уже выполняется.'
    except UpdateError as error:
        result = str(error)
    except (OSError, ValueError, KeyError, TypeError):
        result = 'Не удалось прочитать или сохранить данные обновления iPhone.'
    print(result)


if __name__ == '__main__':
    main()
