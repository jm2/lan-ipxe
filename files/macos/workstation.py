#!/usr/bin/env python3
"""macOS workstation reconciler; Python stdlib only, bootstrapped by Bash 3.2.

All mutations pass through apply-only methods. Importing this module has no effects.
Preview reads local receipts/plists and never executes package managers or user apps.
"""
import argparse
import contextlib
import datetime
import filecmp
import hashlib
import json
import os
from pathlib import Path
import platform
import plistlib
import re
import shutil
import signal
import stat
import subprocess
import sys
import tarfile
import tempfile
import time
import urllib.parse
import urllib.request
import uuid
import xml.parsers.expat
import zipfile

PAYLOAD = Path(__file__).resolve().parent
# Official vendor installers: (URL, shell, directory the installed command
# resolves into when that installer owns it).
NATIVE_CLIS = {
    'codex': ('https://chatgpt.com/codex/install.sh', '/bin/sh', '.codex/packages/standalone/releases'),
    'claude': ('https://claude.ai/install.sh', '/bin/bash', '.local/share/claude/versions'),
}


def strip_opencode_path(text, home):
    """Text without the PATH block OpenCode's installer appends (a blank
    line, "# opencode", then its export/fish_add_path line), or None when
    there is none. No other line is touched."""
    directory = str(home) + '/.opencode/bin'
    targets = {'export PATH=' + directory + ':$PATH', 'fish_add_path ' + directory}
    lines = text.splitlines(keepends=True)
    drop = set()
    for index, line in enumerate(lines):
        if line.rstrip('\n') in targets and index and lines[index - 1].rstrip('\n') == '# opencode':
            drop.update((index, index - 1))
            if index > 1 and not lines[index - 2].strip():
                drop.add(index - 2)
    if not drop:
        return None
    return ''.join(line for index, line in enumerate(lines) if index not in drop)


class Deferred(Exception):
    """A required user action or unsupported state, not an installer failure."""


def read_json(path, default=None):
    try:
        return json.loads(Path(path).read_text())
    except FileNotFoundError:
        return default


def read_plist(path):
    path = Path(path)
    try:
        with path.open('rb') as stream:
            return plistlib.load(stream)
    except FileNotFoundError:
        return {}
    except xml.parsers.expat.ExpatError as exc:
        # CFPropertyList/plutil accepts XML comments (such as "--" in flag
        # examples) that Python's strict expat parser rejects.
        plutil = Path('/usr/bin/plutil')
        if plutil.is_file():
            try:
                result = subprocess.run([str(plutil), '-convert', 'binary1', '-o', '-', '--', str(path)],
                                        stdin=subprocess.DEVNULL, capture_output=True, check=False, timeout=10)
                if result.returncode == 0:
                    return plistlib.loads(result.stdout)
            except (OSError, subprocess.SubprocessError, ValueError, plistlib.InvalidFileException,
                    xml.parsers.expat.ExpatError):
                pass
        raise plistlib.InvalidFileException(str(exc)) from exc


def merge_dict(old, desired):
    result = dict(old)
    for key, value in desired.items():
        result[key] = merge_dict(result.get(key, {}), value) if isinstance(value, dict) else value
    return result


def plist_equal(left, right):
    """Match CFPreferences numeric equality while keeping CFBoolean distinct from CFNumber."""
    if isinstance(left, bool) or isinstance(right, bool):
        return type(left) is type(right) and left == right
    if isinstance(left, (int, float)) and isinstance(right, (int, float)):
        return left == right
    if isinstance(left, dict) and isinstance(right, dict):
        return left.keys() == right.keys() and all(plist_equal(left[key], right[key]) for key in left)
    if isinstance(left, list) and isinstance(right, list):
        return len(left) == len(right) and all(plist_equal(a, b) for a, b in zip(left, right))
    return type(left) is type(right) and left == right


def cf_equal(left, right):
    """True when CoreFoundation's CFEqual treats two plist values as equal (including bool vs 0/1)."""
    if isinstance(left, (bool, int, float)) and isinstance(right, (bool, int, float)):
        return left == right
    if isinstance(left, dict) and isinstance(right, dict):
        return left.keys() == right.keys() and all(cf_equal(left[key], right[key]) for key in left)
    if isinstance(left, list) and isinstance(right, list):
        return len(left) == len(right) and all(cf_equal(a, b) for a, b in zip(left, right))
    return type(left) is type(right) and left == right


def managed_block(text, name, body):
    start, end = '# >>> lan-ipxe ' + name + ' >>>', '# <<< lan-ipxe ' + name + ' <<<'
    replacement = start + '\n' + body.rstrip() + '\n' + end
    if text.count(start) != text.count(end) or text.count(start) > 1:
        raise Deferred('Malformed/duplicate managed block: ' + name)
    if start in text:
        a, b = text.index(start), text.index(end) + len(end)
        if b < a:
            raise Deferred('Reversed managed block: ' + name)
        return text[:a] + replacement + text[b:]
    return text + ('\n' if text and not text.endswith('\n') else '') + replacement + '\n'


# A small JSONC lexer/parser gives value spans without discarding user comments.
TOKEN = re.compile(r'\s+|//[^\n]*|/\*[\s\S]*?\*/|"(?:[^"\\]|\\.)*"|-?\d+(?:\.\d+)?(?:[eE][+-]?\d+)?|true|false|null|[{}\[\]:,]')


def jsonc_members(text):
    tokens, pos = [], 0
    while pos < len(text):
        match = TOKEN.match(text, pos)
        if not match:
            raise Deferred('Invalid JSONC near character ' + str(pos))
        token = match.group()
        if not token.isspace() and not token.startswith(('//', '/*')):
            tokens.append((token, match.start(), match.end()))
        pos = match.end()
    index = 0
    members = {}

    def value(top=False):
        nonlocal index
        if index >= len(tokens):
            raise Deferred('Truncated JSONC')
        token = tokens[index][0]
        index += 1
        if token in ('{', '['):
            mapping = token == '{'
            close = '}' if mapping else ']'
            result = {} if mapping else []
            while index < len(tokens) and tokens[index][0] != close:
                if mapping:
                    key = json.loads(tokens[index][0]); index += 1
                    if not isinstance(key, str) or tokens[index][0] != ':':
                        raise Deferred('Invalid JSONC object key')
                    index += 1
                    if key in result:
                        raise Deferred('Duplicate JSONC key: ' + key)
                begin = tokens[index][1]
                item = value()
                finish = tokens[index - 1][2]
                if mapping:
                    result[key] = item
                    if top:
                        members[key] = (begin, finish, item)
                else:
                    result.append(item)
                if tokens[index][0] == close:
                    break
                if tokens[index][0] != ',':
                    raise Deferred('Expected JSONC comma')
                index += 1
            if index >= len(tokens):
                raise Deferred('Unclosed JSONC object/array')
            index += 1
            return result
        return json.loads(token)

    try:
        result = value(True)
        if not isinstance(result, dict) or index != len(tokens):
            raise Deferred('Settings must contain one JSONC object')
        return members, tokens
    except (IndexError, ValueError) as exc:
        raise Deferred('Cannot safely merge settings JSONC: ' + str(exc)) from exc


def merge_jsonc(text, desired):
    text = text if text.strip() else '{}\n'
    members, tokens = jsonc_members(text)
    replacements = []
    missing = []
    for key, value in desired.items():
        if key in members:
            a, b, old = members[key]
            if old != value:
                replacements.append((a, b, json.dumps(value, ensure_ascii=False)))
        else:
            missing.append(json.dumps(key) + ': ' + json.dumps(value, ensure_ascii=False))
    if missing:
        close = tokens[-1][1]
        comma = ',' if len(tokens) > 2 and tokens[-2][0] != ',' else ''
        # Insert a comma before a final line comment, never after it.
        if comma:
            at = tokens[-2][2]
            replacements.append((at, at, ','))
        replacements.append((close, close, '\n    ' + ',\n    '.join(missing) + '\n'))
    for a, b, value in sorted(replacements, reverse=True):
        text = text[:a] + value + text[b:]
    jsonc_members(text)
    return text


def sdk_versions(listing):
    """Only exact stable numeric paths; exclude previews, extensions, emulators.

    Reads `android sdk list --all` (stable channel only), whose rows start
    with a slash-separated package path; the semicolon form is accepted too.
    Returns slash-separated paths, which are also the SDK directories."""
    result = []
    for group, pattern in (('platforms', r'android-([0-9]+)'), ('build-tools', r'([0-9]+\.[0-9]+\.[0-9]+)'),
                           ('ndk', r'([0-9]+\.[0-9]+\.[0-9]+)')):
        matches = re.findall(r'^\s*' + group + r'[/;](' + pattern + r')(?=\s|$)', listing, re.M)
        if not matches:
            raise Deferred('Stable Android package unavailable: ' + group + '/' + pattern)
        result.append(group + '/' + max(matches, key=lambda item: tuple(map(int, item[1].split('.'))))[0])
    return result


def sdk_package(name):
    """SDK package path in the Android CLI's slash form (receipts may hold sdkmanager's semicolons)."""
    return name.replace(';', '/')


def installed_sdk_versions(root):
    result = {}
    for group, pattern in [('platforms', r'android-([0-9]+)'), ('build-tools', r'([0-9]+\.[0-9]+\.[0-9]+)'), ('ndk', r'([0-9]+\.[0-9]+\.[0-9]+)')]:
        candidates = []
        for path in (root / group).glob('*'):
            match = re.fullmatch(pattern, path.name)
            if match and (path / 'source.properties').is_file():
                candidates.append((tuple(map(int, match[1].split('.'))), group + '/' + path.name))
        if candidates:
            result[group] = max(candidates)[1]
    return result


def app_ids(app):
    """Primary and alternative bundle IDs in normalized lowercase form."""
    return {value.lower() for value in [app['id']] + app.get('alternatives', [])}


def dock_tile_key(item):
    data = item.get('tile-data', {})
    return data.get('bundle-identifier', '').lower(), data.get('file-data', {}).get('_CFURLString')


def dock_layout(existing, desired, managed):
    """Listed apps in listed order, reusing their existing tiles; other managed tiles
    are dropped; every unmanaged tile keeps its place after the listed tile before it.

    desired: [{'id', 'ids' (lowercase set), 'path'}]; managed: tile -> bool."""
    def matches(item, app):
        ident, uri = dock_tile_key(item)
        return ident in app['ids'] or uri == app['path'].as_uri() + '/'
    placed = [None] * len(desired)
    extra = {-1: []}
    anchor = -1
    for item in existing:
        index = next((i for i, app in enumerate(desired) if matches(item, app)), None)
        if index is not None:
            if placed[index] is None:  # later duplicates are dropped
                placed[index] = item
                anchor = index
            continue
        if not managed(item):
            extra.setdefault(anchor, []).append(item)
    result = list(extra[-1])
    for index, app in enumerate(desired):
        result.append(placed[index] or {'tile-type': 'file-tile', 'tile-data': {
            'bundle-identifier': app['id'], 'file-label': app['path'].stem,
            'file-type': 41, 'file-data': {'_CFURLString': app['path'].as_uri() + '/', '_CFURLStringType': 15}}})
        result.extend(extra.get(index, []))
    return result


def dock_folder_tile(path):
    """A Dock folder (persistent-others) shown as a folder icon, opening as a name-sorted grid."""
    return {'tile-type': 'directory-tile', 'tile-data': {
        'file-data': {'_CFURLString': path.as_uri() + '/', '_CFURLStringType': 15},
        'file-label': path.name, 'file-type': 2, 'arrangement': 1, 'displayas': 1, 'showas': 2}}


def bundle_entries(path):
    """Every entry of an app bundle, links not followed: (relative path, kind,
    size or link target, mode, mtime in ns), sorted."""
    root = str(path)
    entries = []
    for folder, dirs, files in os.walk(root):
        dirs.sort()
        for name in dirs + sorted(files):
            full = os.path.join(folder, name)
            info = os.lstat(full)
            if stat.S_ISLNK(info.st_mode):
                kind, size = 'l', os.readlink(full)
            elif stat.S_ISDIR(info.st_mode):
                kind, size = 'd', ''
            else:
                kind, size = 'f', str(info.st_size)
            entries.append((os.path.relpath(full, root), kind, size, stat.S_IMODE(info.st_mode), info.st_mtime_ns))
    return sorted(entries)


def bundle_stamp(path):
    """Cheap fingerprint of an installed bundle (names, sizes, link targets, modes
    and modification times; nothing is read): any replacement or self-update
    changes it."""
    lines = ('\0'.join(map(str, entry)) for entry in bundle_entries(path))
    return hashlib.sha256('\n'.join(lines).encode()).hexdigest()


def same_bundle(first, second):
    """True when two bundles hold the same entries and byte-identical files. A
    launcher stub can be identical across releases, so the main executable
    alone proves nothing."""
    try:
        a = [entry[:3] for entry in bundle_entries(first)]
        if a != [entry[:3] for entry in bundle_entries(second)]:
            return False
        return all(filecmp.cmp(os.path.join(first, rel), os.path.join(second, rel), shallow=False)
                   for rel, kind, _ in a if kind == 'f')
    except OSError:
        return False


def yamagi_data_root(home, environment):
    # yquake2 8.70, USE_XDG: existing ~/.yq2 takes precedence over XDG_DATA_HOME.
    legacy = home / '.yq2'
    if legacy.is_dir():
        return legacy
    return Path(environment.get('XDG_DATA_HOME', str(home / '.local/share'))) / 'YamagiQ2'


def extract_member(archive, member, destination):
    """Copy one named regular file out of a zip or tar.gz; archive paths are never trusted."""
    try:
        _extract_member(archive, member, destination)
    except (tarfile.TarError, zipfile.BadZipFile) as exc:
        raise RuntimeError('Unreadable archive: ' + str(exc)) from None


def _extract_member(archive, member, destination):
    if zipfile.is_zipfile(archive):
        with zipfile.ZipFile(archive) as bundle:
            info = bundle.getinfo(member)
            if info.is_dir() or (info.external_attr >> 16) & 0o170000 == 0o120000:
                raise RuntimeError('Archive member is not a regular file: ' + member)
            with bundle.open(info) as source, open(destination, 'wb') as target:
                shutil.copyfileobj(source, target)
        return
    with tarfile.open(archive, 'r:gz') as bundle:
        info = bundle.getmember(member)
        if not info.isfile():
            raise RuntimeError('Archive member is not a regular file: ' + member)
        with bundle.extractfile(info) as source, open(destination, 'wb') as target:
            shutil.copyfileobj(source, target)


def power_values(text):
    sections, current = {}, None
    for line in text.splitlines():
        if line.strip() in ('AC Power:', 'Battery Power:'):
            current = line.strip(); sections[current] = {}
        elif current:
            match = re.match(r'\s*(\w+)\s+(\d+)\s*$', line)
            if match:
                sections[current][match[1]] = int(match[2])
    return sections


COMMAND_LINE_TOOLS = Path('/Library/Developer/CommandLineTools')
# CLT ships clang directly in usr/bin; Xcode.app keeps it in its default toolchain.
CLANG_LAYOUTS = ('usr/bin/clang', 'Toolchains/XcodeDefault.xctoolchain/usr/bin/clang')


def developer_clang(root):
    """Return the clang binary inside a developer directory, or None. Never executes anything."""
    if not root:
        return None
    for relative in CLANG_LAYOUTS:
        candidate = Path(root) / relative
        if candidate.is_file() and os.access(candidate, os.X_OK):
            return candidate
    return None


def developer_tools_problem(selected, command_line_tools=COMMAND_LINE_TOOLS):
    """Explain why the xcode-select'ed directory cannot compile, or return None when usable."""
    selected = (selected or '').strip()
    if developer_clang(selected):
        return None
    if developer_clang(command_line_tools):
        what = 'is not set' if not selected else (
            selected + (' has no clang' if Path(selected).is_dir() else ' no longer exists'))
        return f'Developer directory {what}; run: sudo xcode-select --switch {command_line_tools}'
    return 'Complete Apple Command Line Tools installation, then rerun'


class Workstation:
    def __init__(self, args, home=None, prefix=None, applications=None):
        self.args = args
        self.preview = args.check or args.dry_run
        self.home = Path(home or Path.home())
        self.prefix = Path(prefix or '/opt/homebrew')
        self.applications = Path(applications or '/Applications')
        self.system_applications = Path('/System/Applications')
        self.command_line_tools = COMMAND_LINE_TOOLS
        self.system = Path('/')
        self.root_uid = 0
        self.state = self.home / 'Library/Application Support/lan-ipxe/workstation'
        self.manifest = read_json(PAYLOAD / 'manifest.json')
        self.events = []
        self.restart = set()
        self.brew = self.prefix / 'bin/brew'
        self.env = dict(os.environ, HOMEBREW_NO_AUTO_UPDATE='1', HOMEBREW_NO_INSTALL_CLEANUP='1',
                        HOMEBREW_NO_ANALYTICS='1', PATH=str(self.prefix / 'bin') + ':' + os.environ.get('PATH', ''))
        self.apps = self.scan_apps()
        self.outdated = set()
        self.updated = False
        self.receipts = read_json(self.state / 'receipts.json', {})
        self.original_receipts = json.dumps(self.receipts, sort_keys=True)
        self.run_id = datetime.datetime.now().strftime('%Y%m%d-%H%M%S') + '-' + str(os.getpid())
        self.live_log = None

    def emit(self, kind, label, detail=''):
        event = {'status': kind, 'item': label, 'detail': detail}
        self.events.append(event)
        print(f'{kind:8} {label}' + (': ' + detail if detail else ''), flush=True)
        if self.live_log is not None:
            with self.live_log.open('a') as stream:
                stream.write(json.dumps(event) + '\n')

    def attempt(self, label, function, *args):
        if not self.preview:
            self.emit('START', label)
        try:
            return function(*args)
        except Deferred as exc:
            self.emit('MANUAL', label, str(exc))
        except (OSError, ValueError, RuntimeError, KeyError, StopIteration, subprocess.SubprocessError, plistlib.InvalidFileException) as exc:
            self.emit('FAILED', label, str(exc) or type(exc).__name__)
        return None

    def command(self, argv, *, mutate=False, capture=True, check=True, env=None, timeout=120, cwd=None):
        if mutate and self.preview:
            raise RuntimeError('Preview attempted a mutation: ' + str(argv[0]))
        args = [str(arg) for arg in argv]
        # Captured checks must never wait on hidden input or leave descendants
        # holding their output pipes open. Interactive installers retain the TTY.
        process = subprocess.Popen(args, stdin=subprocess.DEVNULL if capture else None,
                                   stdout=subprocess.PIPE if capture else None,
                                   stderr=subprocess.PIPE if capture else None,
                                   start_new_session=capture, env=env or self.env, cwd=cwd, text=True)
        started = time.monotonic()
        while True:
            elapsed = time.monotonic() - started
            interval = max(0.01, min(30, timeout - elapsed)) if capture else 30
            try:
                stdout, stderr = process.communicate(timeout=interval)
                break
            except subprocess.TimeoutExpired:
                if capture and time.monotonic() - started >= timeout:
                    with contextlib.suppress(ProcessLookupError):
                        os.killpg(process.pid, signal.SIGKILL)
                    # A helper that deliberately detached from the process group
                    # must not keep this cleanup waiting on an inherited pipe.
                    try:
                        process.communicate(timeout=5)
                    except subprocess.TimeoutExpired:
                        process.stdout.close(); process.stderr.close()
                    raise RuntimeError(f'{Path(args[0]).name} timed out after {timeout:g}s; later steps will continue') from None
                self.emit('WAIT', Path(args[0]).name, f'still running after {int(time.monotonic() - started)}s')
            except KeyboardInterrupt:
                if capture:
                    with contextlib.suppress(ProcessLookupError):
                        os.killpg(process.pid, signal.SIGKILL)
                    process.wait(timeout=5)
                raise
        result = subprocess.CompletedProcess(args, process.returncode, stdout, stderr)
        if check and result.returncode:
            # Do not echo arbitrary command output (may include private paths/config).
            raise RuntimeError(f'{Path(argv[0]).name} failed with exit {result.returncode}')
        return result

    def fetch(self, url, destination=None):
        if self.preview:
            raise RuntimeError('Preview attempted network access')
        if urllib.parse.urlparse(url).scheme != 'https':
            raise ValueError('Download must use HTTPS')
        request = urllib.request.Request(url, headers={'User-Agent': 'lan-ipxe-macos-workstation'})
        with urllib.request.urlopen(request, timeout=120) as response:
            if urllib.parse.urlparse(response.url).scheme != 'https':
                raise ValueError('Refusing insecure download redirect')
            if destination:
                with Path(destination).open('wb') as stream:
                    shutil.copyfileobj(response, stream)
                return None
            return response.read()

    def file(self, path, content, mode=0o644):
        path = Path(path)
        if isinstance(content, str):
            content = content.encode()
        if path.is_symlink():
            raise Deferred('Managed file is a symlink; preserve and reconcile manually: ' + str(path))
        if path.exists() and path.stat().st_uid != os.getuid():
            raise Deferred('Managed file is owned by another user: ' + str(path))
        old = path.read_bytes() if path.exists() else None
        if old == content and path.stat().st_mode & 0o777 == mode:
            return False
        if self.preview:
            self.emit('DRIFT', str(path), 'merge/update managed content')
            return True
        path.parent.mkdir(parents=True, exist_ok=True)
        if old is not None:
            self.backup(path, old)
        fd, temporary = tempfile.mkstemp(prefix='.' + path.name + '.', dir=path.parent)
        try:
            with os.fdopen(fd, 'wb') as stream:
                os.fchmod(stream.fileno(), mode)
                stream.write(content)
                stream.flush(); os.fsync(stream.fileno())
            os.replace(temporary, path)
        finally:
            if os.path.exists(temporary):
                os.unlink(temporary)
        self.emit('CHANGED', str(path))
        return True

    def backup(self, path, content):
        if self.preview:
            raise RuntimeError('Preview attempted backup')
        folder = self.state / 'backups' / self.run_id
        folder.mkdir(parents=True, exist_ok=True, mode=0o700)
        target = folder / (hashlib.sha256(str(path).encode()).hexdigest()[:12] + '-' + Path(path).name)
        if not target.exists():
            with target.open('xb') as stream:
                os.chmod(target, 0o600); stream.write(content)

    def link(self, path, target):
        path, target = Path(path), Path(target)
        if path.is_symlink() and path.resolve() == target.resolve():
            return
        prior = self.receipts.get('links', {}).get(str(path))
        if (path.exists() or path.is_symlink()) and not (path.is_symlink() and os.readlink(path) == prior):
            raise Deferred('Command/path collision: ' + str(path))
        if not target.exists():
            raise Deferred('Link target missing: ' + str(target))
        if self.preview:
            self.emit('DRIFT', str(path), 'link to ' + str(target)); return
        path.parent.mkdir(parents=True, exist_ok=True)
        temporary = path.with_name('.' + path.name + '.' + uuid.uuid4().hex)
        try:
            temporary.symlink_to(target); os.replace(temporary, path)
        finally:
            if temporary.is_symlink():
                temporary.unlink()
        self.receipts.setdefault('links', {})[str(path)] = str(target)
        self.emit('CHANGED', str(path), 'public command/link')

    def scan_apps(self, roots=None):
        result = []
        for root in roots or (self.applications, self.home / 'Applications'):
            if not root.exists():
                continue
            # One nested level includes ETLegacy without traversing bundle contents.
            paths = list(root.glob('*.app')) + list(root.glob('*/*.app'))
            for path in paths:
                if path.is_symlink():  # Games-folder links, not installs
                    continue
                try:
                    info = read_plist(path / 'Contents/Info.plist')
                    if info.get('CFBundleIdentifier'):
                        result.append({'path': path, 'id': info['CFBundleIdentifier'],
                                       'version': info.get('CFBundleShortVersionString') or info.get('CFBundleVersion', 'unknown'),
                                       'store': (path / 'Contents/_MASReceipt/receipt').exists(), 'info': info})
                except (OSError, ValueError, plistlib.InvalidFileException):
                    continue
        return result

    def app_for(self, app):
        ids = app_ids(app)
        matches = [a for a in self.apps if a['id'].lower() in ids]
        if len(matches) > 1:
            raise Deferred('Multiple apps share bundle ID ' + app['id'])
        return matches[0] if matches else None

    def formula_installed(self, name):
        # A tapped formula (user/tap/name) installs under its short name.
        name = name.rsplit('/', 1)[-1]
        canonical = self.manifest['aliases'].get(name, name)
        # opt aliases also accommodate future current Python versions offline.
        roots = [self.prefix / 'Cellar' / canonical, self.prefix / 'opt' / name]
        return any(root.exists() and (list(root.glob('*/INSTALL_RECEIPT.json')) or
                                     (root / 'INSTALL_RECEIPT.json').is_file()) for root in roots)

    def tap_installed(self, tap):
        user, repo = tap.split('/', 1)
        return (self.prefix / 'Library/Taps' / user / ('homebrew-' + repo.removeprefix('homebrew-'))).is_dir()

    def trust_package(self, name, kind):
        # Homebrew 7+ refuses `brew info`/`outdated` on untrusted vendor taps;
        # trust only the exact manifest-approved formula or cask.
        result = self.command([self.brew, 'trust', '--' + kind, name], mutate=True, check=False)
        if result.returncode and 'Unknown command: brew trust' not in (result.stderr or ''):
            raise RuntimeError(f'{self.brew.name} failed with exit {result.returncode}')

    def prepare_brew(self):
        if self.preview:
            self.emit('CURRENT' if self.brew.exists() else 'DRIFT', 'Homebrew', 'offline installed-state inspection; upstream versions are not checked')
            return
        if not self.brew.exists():
            raise RuntimeError('Homebrew bootstrap did not produce native brew')
        snapshot = self.command([self.brew, 'info', '--json=v2', '--installed']).stdout
        self.file(self.state / 'snapshots' / (self.run_id + '.json'), snapshot, 0o600)
        if not self.args.no_upgrade:
            self.command([self.brew, 'update'], mutate=True, capture=False)
            formulae = self.manifest['formulae']['core'] + (
                self.manifest['formulae']['full'] if self.args.profile == 'full' else [])
            casks = [app['cask'] for app in self.selected_apps() if '/' in app.get('cask', '')]
            for kind, names in (('formula', formulae), ('cask', casks)):
                for name in names:
                    if '/' in name and self.tap_installed(name.rsplit('/', 1)[0]):
                        self.trust_package(name, kind)
            data = json.loads(self.command([self.brew, 'outdated', '--json=v2']).stdout)
            self.outdated = {item.get('name', item.get('token')) for group in data.values() for item in group}
        self.updated = True

    def cask_installed(self, name):
        # A tapped cask (user/tap/name) installs under its short name.
        return (self.prefix / 'Caskroom' / name.rsplit('/', 1)[-1] / '.metadata').is_dir()

    def package(self, name, kind='formula', *, present=True):
        installed = self.formula_installed(name) if kind == 'formula' else self.cask_installed(name)
        ready = installed and present
        if self.preview:
            self.emit('CURRENT' if ready else 'DRIFT', kind + ' ' + name)
            return
        if not self.updated:
            raise Deferred('Package metadata preparation failed')
        canonical = self.manifest['aliases'].get(name, name)
        if ready and (self.args.no_upgrade or not {name, canonical} & self.outdated):
            self.emit('CURRENT', kind + ' ' + name); return
        if '/' in name:
            tap = name.rsplit('/', 1)[0]
            if not installed or not self.tap_installed(tap):
                # Vendor taps are not tapped implicitly by every brew command.
                self.command([self.brew, 'tap', tap], mutate=True, capture=False)
            self.trust_package(name, kind)
        data = json.loads(self.command([self.brew, 'info', '--json=v2', '--' + kind, name]).stdout)
        info = data['formulae' if kind == 'formula' else 'casks'][0]
        if info.get('disabled') or info.get('deprecated'):
            raise Deferred('Homebrew has disabled/deprecated ' + name)
        if kind == 'formula' and '/' not in name:
            # Vendor tap formulae install the vendor's own checksummed release instead of a bottle.
            bottles = info.get('bottle', {}).get('stable', {}).get('files', {})
            if not any(key == 'all' or key.startswith('arm64_') and key != 'arm64_linux' for key in bottles):
                raise Deferred('No validated Apple Silicon bottle for ' + name)
        if kind == 'cask' and ready and info.get('auto_updates'):
            self.emit('CURRENT', name, 'native app updater retained'); return
        if kind == 'cask' and 'Rosetta' in (info.get('caveats') or ''):
            self.rosetta()
        operation = 'reinstall' if installed and not present else ('upgrade' if installed else 'install')
        self.command([self.brew, operation, '--no-ask', '--' + kind, name], mutate=True, capture=False)
        okay = self.formula_installed(name) if kind == 'formula' else self.cask_installed(name)
        if not okay:
            raise RuntimeError('Package postcondition missing: ' + name)
        self.emit('CHANGED', kind + ' ' + name, operation)

    def rosetta(self):
        receipt = self.command(['/usr/sbin/pkgutil', '--pkg-info', 'com.apple.pkg.RosettaUpdateAuto'], check=False)
        if receipt.returncode:
            if not sys.stdin.isatty():
                raise Deferred('Selected Intel app requires Rosetta; rerun in a terminal for Apple license interaction')
            self.command(['/usr/sbin/softwareupdate', '--install-rosetta'], mutate=True, capture=False)

    def validate_app(self, path, app, signed=False, allow_intel=False):
        info = read_plist(path / 'Contents/Info.plist')
        if info.get('CFBundleIdentifier', '').lower() not in app_ids(app):
            raise RuntimeError('Unexpected bundle identity for ' + app['name'])
        executable = path / 'Contents/MacOS' / info.get('CFBundleExecutable', '')
        if not executable.is_file() or not os.access(executable, os.X_OK):
            raise RuntimeError('Missing executable for ' + app['name'])
        architecture = self.command(['/usr/bin/file', '-b', executable]).stdout
        if 'arm64' not in architecture and 'script' not in architecture.lower():
            if allow_intel and 'x86_64' in architecture:
                self.rosetta()
            else:
                raise Deferred('Native ARM64 executable not verified for ' + app['name'])
        if signed:
            self.command(['/usr/bin/codesign', '--verify', '--deep', '--strict', path])
            self.command(['/usr/sbin/spctl', '--assess', '--type', 'execute', path])
            if app.get('team'):
                details = self.command(['/usr/bin/codesign', '-dv', '--verbose=4', path]).stderr
                if 'TeamIdentifier=' + app['team'] not in details:
                    raise RuntimeError('Unexpected signing team for ' + app['name'])
        return info

    @contextlib.contextmanager
    def mounted(self, image):
        result = self.command(['/usr/bin/hdiutil', 'attach', '-readonly', '-nobrowse', '-plist', image], mutate=True)
        mounts = [Path(e['mount-point']) for e in plistlib.loads(result.stdout.encode())['system-entities'] if 'mount-point' in e]
        if len(mounts) != 1:
            for mount in mounts:
                self.command(['/usr/bin/hdiutil', 'detach', mount], mutate=True, check=False)
            raise RuntimeError('Expected one DMG volume')
        try:
            yield mounts[0]
        finally:
            self.command(['/usr/bin/hdiutil', 'detach', mounts[0]], mutate=True)

    def download_verified(self, url, sha256, target):
        self.fetch(url, target)
        digest = hashlib.sha256(Path(target).read_bytes()).hexdigest()
        if sha256 and digest != sha256:
            raise RuntimeError('Artifact SHA-256 mismatch')
        return digest

    def prerelease_channel(self, app):
        # The newest release, release candidates and previews included: GitHub
        # lists a repository's releases newest first.
        releases = json.loads(self.fetch('https://api.github.com/repos/' + app['repo'] + '/releases?per_page=20'))
        if not isinstance(releases, list):
            raise RuntimeError('Malformed release list for ' + app['repo'])
        data = next((item for item in releases if isinstance(item, dict) and not item.get('draft')), None)
        if data is None:
            raise Deferred('No published release for ' + app['repo'])
        assets = [a for a in data.get('assets', []) if re.fullmatch(app['asset_pattern'], a.get('name', ''))]
        if len(assets) != 1:
            raise Deferred('Ambiguous or missing macOS asset in ' + app['repo'] + ' ' + str(data.get('tag_name')))
        digest = assets[0].get('digest', '') or ''
        if not re.fullmatch('sha256:[0-9a-f]{64}', digest):
            if data.get('tag_name') == app['tag'] and assets[0]['name'] == app['asset']:
                return app['tag'], app['asset'], app['sha256']
            raise Deferred('Newest release has no verifiable digest: ' + app['repo'] + ' ' + str(data.get('tag_name')))
        return data['tag_name'], assets[0]['name'], digest[7:]

    def release(self, app):
        # Reviewed pins for games; GUI application releases can resolve newer stable
        # tags, and channel "prerelease" apps always follow the newest RC/preview.
        if self.args.no_upgrade:
            return app['tag'], app['asset'], app['sha256']
        if app.get('channel') == 'prerelease':
            return self.prerelease_channel(app)
        if app['profile'] == 'full':
            return app['tag'], app['asset'], app['sha256']
        data = json.loads(self.fetch('https://api.github.com/repos/' + app['repo'] + '/releases/latest'))
        if data.get('prerelease') or data.get('draft'):
            raise Deferred('No stable release for ' + app['repo'])
        assets = [a for a in data['assets'] if a['name'].endswith('.dmg') and ('aarch64' in a['name'] or 'arm64' in a['name'])]
        if len(assets) != 1:
            raise Deferred('Ambiguous native release asset for ' + app['repo'])
        asset = assets[0]
        digest = asset.get('digest', '') or ''
        if not digest.startswith('sha256:'):
            if data['tag_name'] == app['tag'] and asset['name'] == app['asset']:
                return app['tag'], app['asset'], app['sha256']
            raise Deferred('New release has no verifiable digest: ' + app['repo'])
        return data['tag_name'], asset['name'], digest[7:]

    def direct_app(self, app, current):
        # Vendor download URLs (Zed, Codex) update themselves: installed when
        # missing, then left to their own updaters.
        if 'repo' not in app:
            if current:
                self.emit('CURRENT', app['name'], 'existing app retained (it updates itself)'); return
            if self.preview:
                self.emit('DRIFT', app['name'], 'install ' + app['url']); return
            self.install_release(app, None, 'vendor-current', None, app['url'])
            return
        # GitHub releases converge: an installed copy that is not the resolved
        # release (the reviewed pin for full-profile games, the newest stable
        # release for core apps, the newest RC/preview for channel apps) is
        # replaced in place, whoever installed it; an identical copy is adopted.
        # Game data and settings live outside the bundles.
        if current and self.args.no_upgrade:
            self.emit('CURRENT', app['name'], 'kept at its current release (--no-upgrade)'); return
        receipt = self.receipts.get('apps', {}).get(app['id'], {})
        if self.preview:
            if app.get('channel') == 'prerelease' or app['profile'] != 'full':
                self.emit('CURRENT' if current else 'DRIFT', app['name'],
                          'newest ' + app['repo'] + ' release checked during apply'); return
            if current and self.receipt_current(app, current, receipt, app['sha256']):
                self.emit('CURRENT', app['name'], 'verified ' + app['repo'] + ' ' + app['tag'] + self.installed_version(current)); return
            self.emit('DRIFT', app['name'], ('replace with ' if current else 'install ') + app['repo'] + ' ' + app['tag']); return
        tag, asset, checksum = self.release(app)
        if current and self.receipt_current(app, current, receipt, checksum):
            self.emit('CURRENT', app['name'], 'verified ' + app['repo'] + ' ' + tag + self.installed_version(current)); return
        url = 'https://github.com/' + app['repo'] + '/releases/download/' + urllib.parse.quote(tag, safe='') + '/' + asset
        self.install_release(app, current, tag, checksum, url)

    def receipt_current(self, app, current, receipt, checksum):
        # Receipts without a bundle stamp only matched the main executable,
        # which a launcher stub keeps identical across releases: recheck those.
        if receipt.get('repo') != app['repo'] or receipt.get('sha256') != checksum or receipt.get('path') != str(current['path']):
            return False
        try:
            return bool(receipt.get('bundle_stamp')) and bundle_stamp(current['path']) == receipt['bundle_stamp']
        except OSError:
            return False

    @staticmethod
    def installed_version(current):
        version = current.get('version') or current.get('info', {}).get('CFBundleShortVersionString')
        return ' (bundle version ' + version + ')' if version else ''

    @contextlib.contextmanager
    def release_root(self, artifact, folder):
        # A DMG's volume holds the app at its top level; a .tar.gz release holds
        # it at the top or in one top-level folder.
        if artifact.name.endswith('.tar.gz'):
            self.extract_checked(artifact, folder)
            yield folder
        else:
            with self.mounted(artifact) as mount:
                yield mount

    def extract_checked(self, archive, folder):
        with tarfile.open(archive) as contents:
            for member in contents.getmembers():
                if member.name.startswith('/') or '..' in Path(member.name).parts or member.issym() or member.islnk() or not (member.isfile() or member.isdir()):
                    raise RuntimeError('Unexpected archive member')
        self.command(['/usr/bin/tar', '-xzf', archive, '-C', folder], mutate=True)

    def install_release(self, app, current, tag, checksum, url):
        archive = '.tar.gz' if urllib.parse.urlparse(url).path.endswith('.tar.gz') else '.dmg'
        with tempfile.TemporaryDirectory(prefix='macos-workstation-') as temporary:
            artifact = Path(temporary) / ('release' + archive)
            digest = self.download_verified(url, checksum, artifact)
            contents = Path(temporary) / 'contents'
            contents.mkdir()
            with self.release_root(artifact, contents) as root:
                ids = app_ids(app)
                found = list(root.glob('*.app')) + (list(root.glob('*/*.app')) if archive == '.tar.gz' else [])
                candidates = [p for p in found if read_plist(p / 'Contents/Info.plist').get('CFBundleIdentifier', '').lower() in ids]
                if len(candidates) != 1:
                    raise RuntimeError('Expected one matching app in ' + app['name'] + ' release')
                source = candidates[0]
                info = self.validate_app(source, app, signed=not checksum)
                executable_digest = hashlib.sha256((source / 'Contents/MacOS' / info['CFBundleExecutable']).read_bytes()).hexdigest()
                if current and same_bundle(source, current['path']):
                    self.record_release(app, tag, digest, current['path'], executable_digest)
                    self.emit('CURRENT', app['name'], 'adopted the identical ' + app.get('repo', 'vendor') + ' ' + tag); return
                destination = current['path'] if current else self.applications / app['app']
                if not current and destination.exists():
                    raise Deferred('Application destination collision: ' + str(destination))
                parent = destination.parent
                staged = parent / ('.lan-ipxe-' + uuid.uuid4().hex + '.app')
                backup = parent / ('.lan-ipxe-' + uuid.uuid4().hex + '.previous.app')
                privileged = not os.access(parent, os.W_OK)
                prefix = ['/usr/bin/sudo'] if privileged else []
                try:
                    self.command(prefix + ['/usr/bin/ditto', source, staged], mutate=True, capture=not privileged)
                    self.validate_app(staged, app, signed=not checksum)
                    if current:
                        self.command(prefix + ['/bin/mv', destination, backup], mutate=True, capture=not privileged)
                    self.command(prefix + ['/bin/mv', '-n', staged, destination], mutate=True, capture=not privileged)
                    if staged.exists():
                        raise RuntimeError('Application destination appeared during install')
                except BaseException:
                    if backup.exists() and not destination.exists():
                        self.command(prefix + ['/bin/mv', backup, destination], mutate=True, capture=not privileged)
                    raise
                finally:
                    for leftover in (staged, backup):
                        if leftover.exists():
                            self.command(prefix + ['/bin/rm', '-rf', leftover], mutate=True, capture=not privileged)
        self.record_release(app, tag, digest, destination, executable_digest)
        self.emit('CHANGED', app['name'], ('updated to ' if current else 'installed ') + app.get('repo', 'vendor release') + ' ' + tag)

    def record_release(self, app, tag, digest, path, executable_digest):
        self.receipts.setdefault('apps', {})[app['id']] = {'repo': app.get('repo'), 'tag': tag, 'sha256': digest,
            'path': str(path), 'executable_sha256': executable_digest, 'bundle_stamp': bundle_stamp(path)}
        self.apps = self.scan_apps()

    def application(self, app):
        current = self.app_for(app)
        if current and current['store']:
            self.emit('EXCLUDED', app['name'], 'App Store copy kept (the App Store updates it; the cask is not installed over it)'); return
        if app.get('cask'):
            owned = (self.prefix / 'Caskroom' / app['cask'] / '.metadata').is_dir()
            if current and not owned:
                self.emit('CURRENT', app['name'], 'existing direct/native owner'); return
            destination = self.applications / app['app']
            if not current and destination.exists():
                raise Deferred('Conflicting app bundle at ' + str(destination))
            if app['cask'] == 'battle-net' and not current:
                raise Deferred('Run the official Battle.net installer interactively: https://www.blizzard.com/apps/battle.net/desktop')
            self.package(app['cask'], 'cask') if current else self.package(app['cask'], 'cask', present=False)
            if not self.preview:
                self.apps = self.scan_apps()
                current = self.app_for(app)
                if not current:
                    raise RuntimeError('Installed cask has unexpected/missing app identity: ' + app['id'])
                self.validate_app(current['path'], app, allow_intel=True)
        elif app.get('archive'):
            self.archive_app(app, current)
        else:
            self.direct_app(app, current)
        if app.get('cli'):
            current = self.app_for(app)
            if not current:
                if self.preview:
                    self.emit('DRIFT', app['name'] + ' CLI', 'link bundled command after app installation'); return
                raise RuntimeError('App missing for bundled CLI: ' + app['name'])
            if not self.preview:
                if app.get('repo'):
                    # Checksum-verified GitHub releases are not always notarized.
                    if self.receipts.get('apps', {}).get(app['id'], {}).get('path') != str(current['path']):
                        raise Deferred('Existing ' + app['name'] + ' is not the verified release; rerun without --no-upgrade to link its commands')
                else:
                    self.validate_app(current['path'], app, signed=True)
            for name, relative in app['cli'].items():
                target = current['path'] / relative
                if not target.is_file() or not os.access(target, os.X_OK):
                    raise RuntimeError('Bundled command is missing or not executable: ' + name)
                public = shutil.which(name, path=self.env['PATH'])
                if public and Path(public).resolve() != target.resolve():
                    raise Deferred('Existing ' + name + ' command has a different owner: ' + public)
                self.link(self.home / '.local/bin' / name, target)

    def archive_app(self, app, current):
        if current:
            self.emit('CURRENT', app['name'], 'existing native engine retained'); return
        if self.preview:
            self.emit('DRIFT', app['name'], 'engine-only archive ' + app['url']); return
        destination = self.applications / app['folder']
        if destination.exists():
            raise Deferred('Existing engine directory has no matching app; preserve and reconcile manually')
        with tempfile.TemporaryDirectory(prefix='macos-engine-') as temporary:
            folder = Path(temporary)
            archive = folder / 'engine.tar.gz'
            self.download_verified(app['url'], app['sha256'], archive)
            self.extract_checked(archive, folder)
            source = folder / app['archive_root']
            self.validate_app(source / app['app'], app)
            privileged = [] if os.access(self.applications, os.W_OK) else ['/usr/bin/sudo']
            staged = self.applications / ('.lan-ipxe-' + uuid.uuid4().hex)
            try:
                self.command(privileged + ['/usr/bin/ditto', source, staged], mutate=True, capture=not privileged)
                self.command(privileged + ['/bin/mv', '-n', staged, destination], mutate=True, capture=not privileged)
                if staged.exists():
                    raise RuntimeError('Engine destination appeared during install')
            finally:
                if staged.exists():
                    self.command(privileged + ['/bin/rm', '-rf', staged], mutate=True, capture=not privileged)
            self.apps = self.scan_apps()
            self.emit('CHANGED', app['name'], 'engine archive; original game assets omitted')

    def native_cli(self, name):
        url, shell, releases = NATIVE_CLIS[name]
        path = self.home / '.local/bin' / name
        existing = path if path.exists() else None
        if not existing:
            for folder in (self.prefix / 'bin', Path('/usr/local/bin')):
                if (folder / name).exists():
                    existing = folder / name; break
        if self.preview:
            self.emit('CURRENT' if existing else 'DRIFT', name, 'native CLI; no execution in preview')
        elif existing and self.args.no_upgrade:
            self.emit('CURRENT', name, 'existing owner retained')
        elif existing and not str(existing.resolve()).startswith(str((self.home / releases).resolve()) + '/'):
            self.emit('CURRENT', name, 'other installer owner retained')
        else:
            self.native_install(name, url, shell, path)

    def native_install(self, name, url, shell, path):
        with tempfile.TemporaryDirectory(prefix='macos-cli-') as temporary:
            installer = Path(temporary) / 'install.sh'
            self.fetch(url, installer)
            self.command([shell, '-n', installer])
            env = dict(self.env, PATH=str(self.home / '.local/bin') + ':' + self.env['PATH'])
            if name == 'codex':
                env.update(CODEX_INSTALL_DIR=str(self.home / '.local/bin'), CODEX_NON_INTERACTIVE='true',
                           CODEX_INSTALLER_USE_RELEASES_OPENAI_COM='true')
            # An installer that downloads into the working directory keeps it temporary.
            self.command([shell, installer], mutate=True, capture=False, env=env, cwd=temporary)
        if not path.exists() or not os.access(path, os.X_OK):
            raise RuntimeError(name + ' native installation did not produce a command')
        self.emit('CHANGED', name, 'official native installer (upstream verifies release checksums)')

    def feed_release(self, cli):
        data = json.loads(self.fetch(cli['feed']))
        # attempt() contains RuntimeError, not the TypeError a wrongly shaped feed would raise.
        if not isinstance(data, dict):
            raise RuntimeError('Malformed release feed for ' + cli['name'])
        url, algorithm, digest = data.get('url'), 'sha512', data.get('sha512')
        version = data.get('version')
        if not isinstance(version, str) or not re.fullmatch(r'[0-9]+\.[0-9]+\.[0-9]+', version):
            raise RuntimeError('Invalid release version for ' + cli['name'])
        stem = cli['url_prefix'] + version
        # The separator check keeps 1.2.1 from matching a 1.2.14 URL.
        if not (isinstance(url, str) and url.startswith(stem) and url[len(stem):len(stem) + 1] in ('-', '/')
                and url.endswith(cli['url_suffix']) and '..' not in url):
            raise RuntimeError('Unexpected download origin for ' + cli['name'])
        length = {'sha256': 64, 'sha512': 128}[algorithm]
        if not isinstance(digest, str) or not re.fullmatch('[0-9a-fA-F]{%d}' % length, digest):
            raise Deferred(cli['name'] + ' release lacks ' + algorithm.upper())
        return version, url, algorithm, digest.lower()

    def self_updated_version(self, path):
        try:
            reported = self.command([path, '--version']).stdout.split()
        except (OSError, RuntimeError, subprocess.SubprocessError):
            return None
        match = re.fullmatch(r'v?([0-9]+)\.([0-9]+)\.([0-9]+)', reported[-1]) if reported else None
        return tuple(int(part) for part in match.groups()) if match else None

    def verify_binary(self, binary, cli, version):
        if 'arm64' not in self.command(['/usr/bin/file', '-b', binary]).stdout:
            raise Deferred('Native ARM64 executable not verified for ' + cli['name'])
        self.command(['/usr/bin/codesign', '--verify', '--strict', binary])
        details = self.command(['/usr/bin/codesign', '-dv', '--verbose=4', binary]).stderr
        if 'TeamIdentifier=' + cli['team'] not in details:
            raise RuntimeError('Unexpected signing team for ' + cli['name'])
        reported = self.command([binary, '--version']).stdout.split()
        if not reported or reported[-1].lstrip('v') != version:
            raise RuntimeError(cli['name'] + ' reported an unexpected version')

    def feed_cli(self, cli):
        path = self.home / cli['path']
        public = self.home / '.local/bin' / cli['command']
        kind, legacy = cli['homebrew']
        superseded = self.formula_installed(legacy) if kind == 'formula' else (self.prefix / 'Caskroom' / legacy / '.metadata').is_dir()
        if path.is_symlink():
            raise Deferred('Install path is a symlink; preserve and reconcile manually: ' + str(path))
        if self.preview:
            self.emit('CURRENT' if path.exists() else 'DRIFT', cli['name'], 'vendor release feed; no network or execution in preview')
        elif path.exists() and self.args.no_upgrade:
            self.emit('CURRENT', cli['name'], 'existing install retained')
        else:
            self.feed_install(cli, path)
        if path != public and path.exists():
            self.link(public, path)
        if superseded:
            # Setup never removes packages; ~/.local/bin already shadows this copy.
            raise Deferred(f'Superseded Homebrew copy remains; run: brew uninstall --{kind} {legacy}')

    def feed_install(self, cli, path):
        receipt = self.receipts.get('clis', {}).get(cli['command'], {})
        owned = receipt.get('path') == str(path)
        version, url, algorithm, digest = self.feed_release(cli)
        if owned and path.is_file() and receipt.get('version') == version and receipt.get('digest') == digest \
                and hashlib.sha256(path.read_bytes()).hexdigest() == receipt.get('executable_sha256'):
            self.emit('CURRENT', cli['name'], version); return
        if owned and path.is_file():
            # These CLIs replace themselves in place; a copy at or past the feed is their own update.
            current = self.self_updated_version(path)
            if current and current >= tuple(int(part) for part in version.split('.')):
                self.emit('CURRENT', cli['name'], '.'.join(map(str, current)) + ' (updated in place; feed ' + version + ')')
                return
        with tempfile.TemporaryDirectory(prefix='macos-feed-cli-') as temporary:
            folder = Path(temporary)
            archive = folder / Path(urllib.parse.urlparse(url).path).name
            self.fetch(url, archive)
            if hashlib.new(algorithm, archive.read_bytes()).hexdigest() != digest:
                raise RuntimeError(cli['name'] + ' archive ' + algorithm.upper() + ' mismatch')
            binary = folder / ('extracted-' + cli['member'])
            extract_member(archive, cli['member'], binary)
            binary.chmod(0o755)
            self.verify_binary(binary, cli, version)
            executable = hashlib.sha256(binary.read_bytes()).hexdigest()
            present = path.is_file() and hashlib.sha256(path.read_bytes()).hexdigest() == executable
            if path.exists() and not owned and not present:
                raise Deferred('Existing ' + str(path) + ' has a different owner; preserve and reconcile manually')
            if not present:
                path.parent.mkdir(parents=True, exist_ok=True)
                staged = path.with_name('.' + path.name + '.' + uuid.uuid4().hex)
                try:
                    shutil.copyfile(binary, staged); staged.chmod(0o755); os.replace(staged, path)
                finally:
                    if staged.exists():
                        staged.unlink()
        self.receipts.setdefault('clis', {})[cli['command']] = {'version': version, 'url': url, 'digest': digest,
            'path': str(path), 'executable_sha256': executable}
        self.emit('CURRENT' if present else 'CHANGED', cli['name'], version + (' (verified existing copy adopted)' if present else ''))

    def powershell(self):
        path = Path('/usr/local/microsoft/powershell/7/pwsh')
        if self.preview:
            self.emit('CURRENT' if path.exists() else 'DRIFT', 'PowerShell', 'official Microsoft package'); return
        if path.exists() and self.args.no_upgrade:
            self.link(self.home / '.local/bin/pwsh', path); return
        data = json.loads(self.fetch('https://api.github.com/repos/PowerShell/PowerShell/releases/latest'))
        version = data['tag_name'].lstrip('v')
        if path.exists():
            installed = self.command([path, '-NoLogo', '-NoProfile', '-Command', '$PSVersionTable.PSVersion.ToString()']).stdout.strip()
            if tuple(map(int, installed.split('.'))) >= tuple(map(int, version.split('.'))):
                self.emit('CURRENT', 'PowerShell', installed)
                self.link(self.home / '.local/bin/pwsh', path); return
        elif (self.prefix / 'bin/pwsh').exists() or Path('/usr/local/bin/pwsh').exists():
            raise Deferred('Existing PowerShell has a different installer owner')
        asset = next(a for a in data['assets'] if a['name'] == 'powershell-' + version + '-osx-arm64.pkg')
        digest = asset.get('digest') or ''
        if not digest.startswith('sha256:'):
            raise Deferred('PowerShell release lacks SHA-256')
        with tempfile.TemporaryDirectory(prefix='macos-pwsh-') as temporary:
            package = Path(temporary) / 'PowerShell.pkg'
            self.download_verified(asset['browser_download_url'], digest[7:], package)
            self.command(['/usr/sbin/pkgutil', '--check-signature', package])
            self.command(['/usr/sbin/spctl', '--assess', '--type', 'install', package])
            self.command(['/usr/bin/sudo', '/usr/sbin/installer', '-pkg', package, '-target', '/'], mutate=True, capture=False)
        if not path.exists():
            raise RuntimeError('Official PowerShell package postcondition missing')
        self.link(self.home / '.local/bin/pwsh', path)
        self.emit('CHANGED', 'PowerShell', version)

    def speedtest(self):
        path = self.home / '.local/bin/speedtest'
        if path.exists() or (self.prefix / 'bin/speedtest').exists():
            # Official binary includes Ookla in --version; don't accidentally accept Python's namesake.
            if self.preview:
                self.emit('CURRENT', 'Speedtest command', 'identity unverified offline'); return
            executable = path if path.exists() else self.prefix / 'bin/speedtest'
            if 'Ookla' not in self.command([executable, '--version']).stdout:
                raise Deferred('speedtest collision with a non-Ookla command')
            self.emit('CURRENT', 'Ookla Speedtest', 'presence-only update policy'); return
        if self.preview:
            self.emit('DRIFT', 'Ookla Speedtest', 'official universal 1.2.0'); return
        with tempfile.TemporaryDirectory(prefix='macos-speedtest-') as temporary:
            folder = Path(temporary)
            archive = folder / 'speedtest.tgz'
            self.download_verified('https://install.speedtest.net/app/cli/ookla-speedtest-1.2.0-macosx-universal.tgz',
                                   'c9f8192149ebc88f8699998cecab1ce144144045907ece6f53cf50877f4de66f', archive)
            self.command(['/usr/bin/tar', '-xzf', archive, '-C', folder, 'speedtest'], mutate=True)
            self.file(path, (folder / 'speedtest').read_bytes(), 0o755)

    def purge_distro_rust(self):
        # rustup is the only Rust source on every platform; Homebrew's rust
        # formula would shadow rustup's keg-only proxies on PATH.
        if not self.formula_installed('rust'):
            return
        if self.preview:
            self.emit('DRIFT', 'formula rust', 'purged in favor of rustup'); return
        self.command([self.brew, 'uninstall', '--formula', 'rust'], mutate=True, capture=False)
        if self.formula_installed('rust'):
            raise RuntimeError('Homebrew rust formula is still installed')
        self.emit('CHANGED', 'formula rust', 'purged in favor of rustup')

    def opencode_rc_files(self):
        # Every startup file OpenCode's installer may append its PATH line to.
        config = Path(self.env.get('XDG_CONFIG_HOME') or self.home / '.config')
        names = ['.zshrc', '.zshenv', '.bashrc', '.bash_profile', '.profile', '.config/fish/config.fish']
        files = [self.home / name for name in names]
        if self.env.get('ZDOTDIR'):
            files += [Path(self.env['ZDOTDIR']) / '.zshrc', Path(self.env['ZDOTDIR']) / '.zshenv']
        files += [config / 'zsh/.zshrc', config / 'zsh/.zshenv', config / 'bash/.bashrc', config / 'bash/.bash_profile']
        unique = []
        for path in files:
            if path.is_file() and path.resolve() not in unique:
                unique.append(path.resolve())
        return unique

    def retired_packages(self, cask, formula):
        """The Homebrew packages of a retired tool that are installed, as (kind, name)."""
        return [(kind, name) for kind, name, present in (
                    ('cask', cask, (self.prefix / 'Caskroom' / cask / '.metadata').is_dir()),
                    ('formula', formula, self.formula_installed(formula))) if present]

    def retired_apps(self, bundle, bundle_id):
        """Copies of a retired app installed outside Homebrew, by bundle ID."""
        return [path for path in (self.applications / bundle, self.home / 'Applications' / bundle)
                if read_plist(path / 'Contents/Info.plist').get('CFBundleIdentifier', '').lower() == bundle_id]

    def remove_retired(self, packages, apps, label, reason):
        for kind, name in packages:
            self.command([self.brew, 'uninstall', '--' + kind, name], mutate=True, capture=False)
            if self.formula_installed(name) if kind == 'formula' else (self.prefix / 'Caskroom' / name / '.metadata').is_dir():
                raise RuntimeError('Homebrew ' + kind + ' ' + name + ' is still installed')
            self.emit('CHANGED', kind + ' ' + name, reason)
        for path in apps:
            try:
                shutil.rmtree(path)
            except OSError as exc:
                raise RuntimeError('Could not remove ' + str(path) + ': ' + str(exc)) from exc
            self.emit('CHANGED', label + ' app ' + str(path), reason)

    def retire_opencode(self):
        # OpenCode is replaced by Crush, and every install of it is purged:
        # the cask, the formula, the DMG-installed app, the official
        # installer's ~/.opencode/bin with the PATH lines it appended to shell
        # startup files, and a ~/.local/bin link into it. OpenCode's config,
        # data and state (~/.config, ~/.local/share, ~/.local/state) stay.
        reason = 'retired; replaced by Crush'
        packages = self.retired_packages('opencode-desktop', 'opencode')
        # The cask's uninstall removes its own app.
        apps = [] if ('cask', 'opencode-desktop') in packages else self.retired_apps('OpenCode.app', 'ai.opencode.desktop')
        native = self.home / '.opencode/bin'
        public = self.home / '.local/bin/opencode'
        # Any link into ~/.opencode counts, dangling or not.
        linked = public.is_symlink() and os.path.normpath(os.path.join(public.parent, os.readlink(public))).startswith(
            str(self.home / '.opencode') + '/')
        rc_files = [(path, stripped) for path in self.opencode_rc_files()
                    for stripped in [strip_opencode_path(path.read_text(), self.home)] if stripped is not None]
        if self.preview:
            for kind, name in packages:
                self.emit('DRIFT', kind + ' ' + name, reason)
            for path in apps:
                self.emit('DRIFT', 'OpenCode app ' + str(path), reason)
            if native.exists() or native.is_symlink() or linked:
                self.emit('DRIFT', 'OpenCode CLI', reason)
            for path, _ in rc_files:
                self.emit('DRIFT', 'OpenCode PATH entry in ' + str(path), reason)
            return
        self.remove_retired(packages, apps, 'OpenCode', reason)
        removed_cli = linked or native.exists() or native.is_symlink()
        if linked:
            public.unlink()
            self.receipts.get('links', {}).pop(str(public), None)
        if native.is_symlink() or native.is_file():
            native.unlink()
        elif native.exists():
            shutil.rmtree(native)
        with contextlib.suppress(OSError):
            native.parent.rmdir()
        self.receipts.get('clis', {}).pop('opencode', None)
        if removed_cli:
            self.emit('CHANGED', 'OpenCode CLI', reason)
        for path, stripped in rc_files:
            # Written in place, so the file keeps its mode, owner and any link to it.
            path.write_text(stripped)
            self.emit('CHANGED', 'OpenCode PATH entry in ' + str(path), reason)

    def retire_goose(self):
        # goose is retired: the block-goose cask (or a Goose.app installed
        # another way), a block-goose-cli formula and the CLI goose's official
        # installer put in ~/.local/bin are removed. goose's config and data
        # (~/.config/goose, ~/.local/share/goose) stay.
        reason = 'retired'
        packages = self.retired_packages('block-goose', 'block-goose-cli')
        apps = [] if ('cask', 'block-goose') in packages else self.retired_apps('Goose.app', 'com.electron.goose')
        cli = self.home / '.local/bin/goose'
        has_cli = cli.exists() or cli.is_symlink()
        if self.preview:
            for kind, name in packages:
                self.emit('DRIFT', kind + ' ' + name, reason)
            for path in apps:
                self.emit('DRIFT', 'Goose app ' + str(path), reason)
            if has_cli:
                self.emit('DRIFT', 'goose CLI ' + str(cli), reason)
            return
        self.remove_retired(packages, apps, 'Goose', reason)
        if has_cli:
            cli.unlink()
            self.receipts.get('clis', {}).pop('goose', None)
            self.emit('CHANGED', 'goose CLI ' + str(cli), reason)

    def brew_cleanup(self):
        # Install-time cleanup is disabled for quiet, predictable package steps;
        # prune downloads and superseded kegs explicitly so small disks don't
        # accumulate the whole run's bottles and cask installers.
        if self.preview or not self.updated:
            return
        self.command([self.brew, 'cleanup', '--prune=all'], mutate=True, capture=False, check=False)

    def rust(self):
        root = self.home / '.rustup'
        toolchain = root / 'toolchains/stable-aarch64-apple-darwin'
        components = ['rustfmt', 'clippy', 'rust-analyzer']
        installed = (toolchain / 'lib/rustlib/components')
        text = installed.read_text() if installed.exists() else ''
        missing = [name for name in components if not any(line.startswith(name) for line in text.splitlines())]
        if self.preview:
            self.emit('DRIFT' if missing or not toolchain.exists() else 'CURRENT', 'Rust stable native toolchain', ', '.join(missing)); return
        rustup = self.prefix / 'opt/rustup/bin/rustup'
        if not rustup.exists():
            raise Deferred('Homebrew rustup is missing')
        if not toolchain.exists() or not self.args.no_upgrade:
            self.command([rustup, 'toolchain', 'install', 'stable', '--profile', 'minimal', '--no-self-update'], mutate=True, capture=False)
        if missing:
            self.command([rustup, 'component', 'add', '--toolchain', 'stable'] + missing, mutate=True, capture=False)
        settings = root / 'settings.toml'
        if not settings.exists() or not re.search(r'^default_toolchain\s*=', settings.read_text(), re.M):
            self.command([rustup, 'default', 'stable'], mutate=True, capture=False)
        self.emit('CURRENT', 'Rust', 'native stable + rustfmt/clippy/rust-analyzer; project overrides preserved')

    def sdk_root(self):
        left, right = os.environ.get('ANDROID_HOME'), os.environ.get('ANDROID_SDK_ROOT')
        if left and right and Path(left).resolve() != Path(right).resolve():
            raise Deferred('ANDROID_HOME and ANDROID_SDK_ROOT disagree')
        root = Path(left or right or self.home / 'Library/Android/sdk').expanduser()
        if not root.is_absolute():
            raise Deferred('Android SDK root must be an absolute path')
        return root

    def platform_tools(self):
        root = self.sdk_root()
        target = root / 'platform-tools'
        existing = (target / 'adb').is_file() and (target / 'fastboot').is_file()
        candidates = [self.prefix / 'bin/adb', self.home / '.local/bin/adb', Path('/usr/local/bin/adb')]
        public = shutil.which('adb', path=self.env['PATH'])
        if public:
            candidates.append(Path(public))
        if any(path.exists() and path.resolve() != (target / 'adb').resolve() for path in candidates):
            raise Deferred('Existing adb outside selected SDK root; reconcile its owner before Android provisioning')
        if self.preview:
            self.emit('CURRENT' if existing else 'DRIFT', 'Android platform-tools', str(target)); return
        managed = self.receipts.get('platform_tools', {}).get('root') == str(root)
        if existing and (not managed or self.args.no_upgrade or self.args.profile == 'full'):
            self.emit('CURRENT', 'Android platform-tools', 'existing Google SDK owner'); return
        data = json.loads(self.fetch('https://formulae.brew.sh/api/cask/android-platform-tools.json'))
        if data.get('disabled') or data.get('deprecated') or not re.fullmatch('[a-f0-9]{64}', data['sha256']):
            raise Deferred('No supported verifiable Google platform-tools archive')
        if existing and self.receipts['platform_tools'].get('sha256') == data['sha256']:
            self.emit('CURRENT', 'Android platform-tools'); return
        if target.exists() and not managed:
            raise Deferred('Unmanaged/incomplete platform-tools directory')
        if not data['url'].startswith('https://dl.google.com/android/repository/platform-tools_'):
            raise RuntimeError('Unexpected platform-tools source')
        with tempfile.TemporaryDirectory(prefix='macos-android-') as temporary:
            archive = Path(temporary) / 'tools.zip'
            self.download_verified(data['url'], data['sha256'], archive)
            self.command(['/usr/bin/ditto', '-xk', archive, temporary], mutate=True)
            source = Path(temporary) / 'platform-tools'
            for name in ['adb', 'fastboot']:
                if 'arm64' not in self.command(['/usr/bin/file', '-b', source / name]).stdout:
                    raise RuntimeError('Platform tools lack ARM64')
            root.mkdir(parents=True, exist_ok=True)
            stage = root / ('.platform-tools-' + uuid.uuid4().hex)
            self.command(['/usr/bin/ditto', source, stage], mutate=True)
            if target.exists():
                backup = root / ('platform-tools.backup-' + self.run_id)
                target.rename(backup)
            try:
                stage.rename(target)
            except OSError:
                if 'backup' in locals():
                    backup.rename(target)
                raise
        self.receipts['platform_tools'] = {'root': str(root), 'version': data['version'], 'sha256': data['sha256']}
        self.emit('CHANGED', 'Android platform-tools', str(target))

    def android_cli(self, tools):
        # Google deprecated sdkmanager for the Android CLI's `android sdk`. The
        # command-line tools now ship its launcher (bin/android, which fetches
        # and runs the CLI), and their cask links it as $HOMEBREW_PREFIX/bin/android;
        # the CLI's own `android update` keeps it current.
        cli = tools / 'bin/android'
        if self.preview:
            return cli
        if not os.access(cli, os.X_OK):
            raise RuntimeError('android-commandlinetools did not provide ' + str(cli))
        if not self.args.no_upgrade:
            self.command([cli, 'update'], mutate=True, capture=False)
        return cli

    def retire_android_cli_cask(self):
        """Remove the separate Android CLI cask, which claims bin/android too; True if removed."""
        if not self.cask_installed('android-cli'):
            return False
        reason = 'android-commandlinetools ships the Android CLI launcher as bin/android'
        if self.preview:
            self.emit('DRIFT', 'cask android-cli', 'remove: ' + reason); return False
        self.command([self.brew, 'uninstall', '--cask', 'android-cli'], mutate=True, capture=False)
        if self.cask_installed('android-cli'):
            raise RuntimeError('Homebrew cask android-cli is still installed')
        self.emit('CHANGED', 'cask android-cli', 'removed: ' + reason)
        return True

    def android(self):
        root = self.sdk_root()
        # Owner of cmdline-tools/latest (avdmanager, apkanalyzer, ...) and the
        # Android CLI launcher. A reinstall after retiring the separate CLI cask
        # links the bin/android that cask held.
        retired = self.retire_android_cli_cask()
        if retired and self.cask_installed('android-commandlinetools'):
            self.package('android-commandlinetools', 'cask', present=False)
        else:
            self.package('android-commandlinetools', 'cask')
        tools = self.prefix / 'share/android-commandlinetools/cmdline-tools/latest'
        cli = self.android_cli(tools)
        if self.preview:
            required = [sdk_package(name) for name in self.receipts.get('android', {}).get('packages', [])]
            present = required and all((root / name / 'source.properties').exists() for name in required)
            self.emit('CURRENT' if present else 'DRIFT', 'Android stable SDK/build-tools/NDK',
                      str(root) + '; upstream stable versions and licenses checked only during apply')
            return
        if not (root / 'platform-tools/adb').exists():
            raise Deferred('Resolve platform-tools before provisioning the full SDK')
        java = self.prefix / 'opt/openjdk/libexec/openjdk.jdk/Contents/Home'
        studio = self.app_for({'id': 'com.google.android.studio'})
        # A freshly downloaded Studio helper can block at macOS first-launch
        # assessment. Full already includes Homebrew's standalone JDK.
        if not (java / 'bin/java').exists() and studio:
            java = studio['path'] / 'Contents/jbr/Contents/Home'
        if not (java / 'bin/java').exists():
            raise Deferred('Android requires the full JDK/Studio runtime')
        env = dict(self.env, JAVA_HOME=str(java), ANDROID_HOME=str(root), ANDROID_SDK_ROOT=str(root))
        args = [cli, '--sdk=' + str(root), 'sdk']
        receipt = self.receipts.get('android', {})
        packages = receipt.get('packages', []) if self.args.no_upgrade and receipt.get('root') == str(root) else []
        packages = [sdk_package(name) for name in packages]
        if not packages:
            retained = installed_sdk_versions(root) if self.args.no_upgrade else {}
            if len(retained) == 3:
                packages = list(retained.values())
            else:
                # Stable channel only (the default without --beta/--canary).
                listing = self.command(args + ['list', '--all'], mutate=True, env=env).stdout
                packages = [retained.get(name.split('/')[0], name) for name in sdk_versions(listing)]
        missing = [name for name in packages if not (root / name / 'source.properties').exists()]
        if missing:
            # `android sdk install` records the package licenses itself (in the
            # format Gradle and older SDK tools read); there is no separate
            # --licenses step any more. The selected SDK is the sole
            # platform-tools owner in both profiles.
            self.command(args + ['install'] + missing, mutate=True, capture=False, env=env)
        if not self.args.no_upgrade:
            self.command(args + ['install', 'platform-tools'], mutate=True, capture=False, env=env)
        if not all((root / name / 'source.properties').exists() for name in packages):
            raise Deferred('Android SDK packages are incomplete')
        self.link(root / 'cmdline-tools/latest', tools)
        ndk = next(name for name in packages if name.startswith('ndk/')).split('/')[1]
        self.link(root / 'ndk/current', root / 'ndk' / ndk)
        self.receipts['android'] = {'root': str(root), 'packages': packages}
        self.receipts['platform_tools'] = {'root': str(root), 'owner': 'Google SDK repository'}
        self.emit('CURRENT', 'Android', ', '.join(packages))

    def shell(self):
        config = self.home / '.config/lan-ipxe'
        for name in ('environment.sh', 'bashrc'):
            self.file(config / name, (PAYLOAD / name).read_bytes())
        fragments = {
            '.bash_profile': ('login', '[ ! -r "$HOME/.config/lan-ipxe/environment.sh" ] || . "$HOME/.config/lan-ipxe/environment.sh"\ncase $- in *i*) [ -n "${_WORKSTATION_BASH_LOADED-}" ] || [ ! -r "$HOME/.bashrc" ] || . "$HOME/.bashrc" ;; esac'),
            '.bashrc': ('interactive', '[ ! -r "$HOME/.config/lan-ipxe/bashrc" ] || . "$HOME/.config/lan-ipxe/bashrc"'),
            '.zprofile': ('environment', '[ ! -r "$HOME/.config/lan-ipxe/environment.sh" ] || . "$HOME/.config/lan-ipxe/environment.sh"'),
            '.vimrc': ('vim', 'source ' + str(config / 'vimrc').replace(' ', '\\ '))}
        self.file(config / 'vimrc', (PAYLOAD.parent / 'vimrc').read_bytes())
        for name, (tag, body) in fragments.items():
            path = self.home / name
            old = path.read_text() if path.exists() else ''
            if name == '.vimrc':
                # Vim uses a double quote for comments, not Bash's hash.
                start, end = '" >>> lan-ipxe vim >>>', '" <<< lan-ipxe vim <<<'
                if old.count(start) != old.count(end) or old.count(start) > 1:
                    raise Deferred('Malformed managed Vim block')
                block = start + '\n' + body + '\n' + end + '\n'
                new = re.sub(re.escape(start) + r'[\s\S]*?' + re.escape(end) + r'\n?', lambda _: block, old) if start in old else old + ('\n' if old and not old.endswith('\n') else '') + block
            else:
                new = managed_block(old, tag, body)
            mode = path.stat().st_mode & 0o777 if path.exists() else 0o644
            self.file(path, new, mode)

    def editor(self):
        desired = read_json(PAYLOAD / 'editor.json')
        settings = self.home / 'Library/Application Support/Code/User/settings.json'
        text = settings.read_text() if settings.exists() else '{}\n'
        self.file(settings, merge_jsonc(text, desired['settings']))
        app = self.app_for({'id': 'com.microsoft.VSCode'})
        installed = read_json(self.home / '.vscode/extensions/extensions.json', [])
        ids = {item.get('identifier', {}).get('id', '').lower() for item in installed}
        missing = [name for name in desired['extensions'] if name.lower() not in ids]
        if self.preview:
            for name in missing:
                self.emit('DRIFT', 'VS Code extension ' + name)
        elif app:
            code = app['path'] / 'Contents/Resources/app/bin/code'
            actual = set(self.command([code, '--list-extensions']).stdout.lower().splitlines())
            for name in desired['extensions']:
                if name.lower() not in actual:
                    self.attempt('VS Code extension ' + name, lambda n=name: self.command(
                        [code, '--install-extension', n], mutate=True, capture=False))
            actual = set(self.command([code, '--list-extensions']).stdout.lower().splitlines())
            if any(name.lower() not in actual for name in desired['extensions']):
                raise RuntimeError('Some required VS Code extensions remain missing')
        else:
            raise Deferred('VS Code is missing; extension installation deferred')
        if app:
            self.link(self.home / '.local/bin/code', app['path'] / 'Contents/Resources/app/bin/code')

    def preferences(self, domain):
        result = self.command(['/usr/bin/defaults', 'export', domain, '-'], check=False)
        if result.returncode:
            # Domain absence is normal; do not confuse malformed existing plists with absence.
            path = self.home / 'Library/Preferences' / (domain + '.plist')
            return read_plist(path)
        return plistlib.loads(result.stdout.encode())

    def preference(self, domain, key, desired, current):
        old = current.get(key)
        value = merge_dict(old or {}, desired) if isinstance(desired, dict) else desired
        if plist_equal(old, value):
            return False
        if self.preview:
            self.emit('DRIFT', domain + ' ' + key, repr(value) if not isinstance(value, (dict, list)) else 'merge structured preference')
            return True
        self.backup(domain + '.plist', plistlib.dumps(current))
        if isinstance(value, bool):
            tail = ['-bool', 'true' if value else 'false']
        elif isinstance(value, int):
            tail = ['-int', str(value)]
        elif isinstance(value, float):
            tail = ['-float', str(value)]
        elif isinstance(value, str):
            tail = ['-string', value]
        else:
            xml = plistlib.dumps(value).decode()
            tail = [xml[xml.index('<plist version="1.0">') + 21:xml.rindex('</plist>')].strip()]
        if old is not None and cf_equal(old, value):
            # cfprefsd drops writes when CFEqual(old, new) is true (such as int 1 vs bool True).
            self.command(['/usr/bin/defaults', 'delete', domain, key], mutate=True, check=False)
        self.command(['/usr/bin/defaults', 'write', domain, key] + tail, mutate=True)
        verified = self.preferences(domain).get(key)
        if not plist_equal(verified, value):
            raise RuntimeError('Preference verification failed: ' + domain + ' ' + key)
        current[key] = value
        if domain in ('com.apple.dock', 'com.apple.finder'):
            self.restart.add('Dock' if domain == 'com.apple.dock' else 'Finder')
        self.emit('CHANGED', domain + ' ' + key)
        return True

    def desktop(self):
        for domain, values in read_json(PAYLOAD / 'preferences.json').items():
            current = self.preferences(domain)
            for key, desired in values.items():
                self.attempt(domain + ' ' + key, self.preference, domain, key, desired, current)
        domain = 'com.apple.Terminal'
        current = self.preferences(domain)
        profile = read_plist(PAYLOAD / 'Clear Dark.terminal')
        self.preference(domain, 'Window Settings', {'Clear Dark': profile}, current)
        for key in ('Default Window Settings', 'Startup Window Settings'):
            self.preference(domain, key, 'Clear Dark', current)
        dock = self.preferences('com.apple.dock')
        self.preference('com.apple.dock', 'persistent-apps',
                        dock_layout(dock.get('persistent-apps', []), *self.dock_plan()), dock)
        self.emit('NOTE', 'Desktop preferences', 'Some global changes take effect in new apps or after logout; no logout/reboot is initiated')

    def xcode(self):
        xcode = self.applications / 'Xcode.app'
        desired = xcode / 'Contents/Developer'
        if not desired.is_dir():
            raise Deferred('Supply Xcode.app yourself; App Store automation is excluded')
        current = self.command(['/usr/bin/xcode-select', '-p'], check=False).stdout.strip()
        if current != str(desired):
            if self.preview:
                self.emit('DRIFT', 'Xcode selection', str(desired)); return
            self.command(['/usr/bin/sudo', '/usr/bin/xcode-select', '--switch', desired], mutate=True, capture=False)
        # This status query does not accept licenses or run first-launch installation.
        env = dict(self.env, DEVELOPER_DIR=str(desired))
        result = self.command([desired / 'usr/bin/xcodebuild', '-checkFirstLaunchStatus'], env=env, check=False)
        if result.returncode:
            raise Deferred('Open Xcode and complete its license/first-launch steps, then rerun')
        self.emit('CURRENT', 'Xcode selection')

    def sharing(self):
        user = self.command(['/usr/bin/id', '-un']).stdout.strip()
        disabled = self.command(['/bin/launchctl', 'print-disabled', 'system'], check=False).stdout
        for service, group in [('com.openssh.sshd', 'com.apple.access_ssh'), ('com.apple.screensharing', 'com.apple.access_screensharing')]:
            membership = self.command(['/usr/sbin/dseditgroup', '-o', 'checkmember', '-m', user, group], check=False)
            enabled = re.search(r'"' + re.escape(service) + r'"\s*=>\s*(?:false|enabled)', disabled) is not None
            if self.preview:
                self.emit('CURRENT' if enabled and membership.returncode == 0 else 'DRIFT', service, 'restricted access group membership and service enablement'); continue
            if membership.returncode:
                exists = self.command(['/usr/bin/dscl', '.', '-read', '/Groups/' + group], check=False).returncode == 0
                if not exists:
                    self.command(['/usr/bin/sudo', '/usr/sbin/dseditgroup', '-o', 'create', group], mutate=True, capture=False)
                self.command(['/usr/bin/sudo', '/usr/sbin/dseditgroup', '-o', 'edit', '-a', user, '-t', 'user', group], mutate=True, capture=False)
            if not enabled:
                if service == 'com.openssh.sshd':
                    result = self.command(['/usr/bin/sudo', '/usr/sbin/systemsetup', '-setremotelogin', 'on'], mutate=True, capture=False, check=False)
                    if result.returncode:
                        raise Deferred('Enable Remote Login in System Settings; systemsetup may require Full Disk Access')
                else:
                    self.command(['/usr/bin/sudo', '/bin/launchctl', 'enable', 'system/' + service], mutate=True, capture=False)
                    registered = self.command(['/bin/launchctl', 'print', 'system/' + service], check=False).returncode == 0
                    if not registered:
                        self.command(['/usr/bin/sudo', '/bin/launchctl', 'bootstrap', 'system', '/System/Library/LaunchDaemons/com.apple.screensharing.plist'], mutate=True, capture=False)
            verified = self.command(['/bin/launchctl', 'print-disabled', 'system']).stdout
            if not re.search(r'"' + re.escape(service) + r'"\s*=>\s*(?:false|enabled)', verified):
                raise Deferred('Confirm Sharing access in System Settings: ' + service)
            self.emit('CURRENT', service, 'enabled; existing access-group members retained')
        self.emit('NOTE', 'SMB', 'No shares or guest access configured; paths/access policy require a separate choice')

    def power(self):
        model = self.command(['/usr/sbin/sysctl', '-n', 'hw.model']).stdout.strip()
        if model != 'MacBookPro18,2':
            raise Deferred('Measured power profile is validated only for MacBookPro18,2 (M1 Max)')
        text = self.command(['/usr/bin/pmset', '-g', 'custom']).stdout
        sections = power_values(text)
        for label, flag, desired in [('AC Power:', '-c', {'sleep': 0, 'displaysleep': 10, 'womp': 1, 'powermode': 2}),
                                     ('Battery Power:', '-b', {'sleep': 1, 'displaysleep': 2, 'womp': 0, 'powermode': 0})]:
            values = sections.get(label)
            if values is None:
                self.emit('MANUAL', label, 'Power source settings unavailable; skipped'); continue
            changes = {k: v for k, v in desired.items() if values.get(k) != v}
            if not changes:
                self.emit('CURRENT', label); continue
            if self.preview:
                self.emit('DRIFT', label, str(changes)); continue
            if any(k not in values for k in changes):
                raise Deferred('A selected pmset setting is unsupported')
            self.backup('pmset.txt', text.encode())
            tail = [str(item) for pair in changes.items() for item in pair]
            self.command(['/usr/bin/sudo', '/usr/bin/pmset', flag] + tail, mutate=True, capture=False)
            verified = power_values(self.command(['/usr/bin/pmset', '-g', 'custom']).stdout).get(label, {})
            if any(verified.get(key) != value for key, value in desired.items()):
                raise RuntimeError('Power settings failed verification: ' + label)
            self.emit('CHANGED', label, str(changes))
        if not self.preview:
            self.emit('NOTE', 'Power', self.command(['/usr/bin/pmset', '-g', 'custom']).stdout.strip())

    def dock_plan(self):
        """The installed apps manifest['dock'] lists, and which Dock tiles it manages."""
        installed = self.apps + self.scan_apps([self.system_applications])
        selected = {app['name'] for app in self.selected_apps()}
        managed_ids = set()
        for spec in self.manifest['apps']:
            managed_ids |= app_ids(spec)
        desired = []
        for entry in self.manifest['dock']['apps']:
            managed_ids.add(entry['id'].lower())
            spec = next((app for app in self.manifest['apps'] if entry['id'].lower() in app_ids(app)), None)
            if spec and spec['name'] not in selected:
                continue
            ids = app_ids(spec) if spec else {entry['id'].lower()}
            found = next((app for app in installed if app['id'].lower() in ids), None)
            if found:
                desired.append({'id': found['id'], 'ids': ids, 'path': found['path']})
        system = self.system_applications.as_uri() + '/'

        def managed(item):
            ident, uri = dock_tile_key(item)
            return ident in managed_ids or (uri or '').startswith(system)
        return desired, managed

    def games_folder(self):
        """Full profile: one Dock folder of links to the installed games, not a tile each."""
        folder = self.home / self.manifest['dock']['games_folder']
        wanted = {}
        for spec in self.selected_apps():
            found = spec.get('game') and self.app_for(spec)
            if found:
                wanted[folder / found['path'].name] = found['path']
        for path, target in wanted.items():
            self.link(path, target)
        for name, target in list(self.receipts.get('links', {}).items()):
            path = Path(name)
            if path.parent != folder or path in wanted:
                continue
            if path.is_symlink() and os.readlink(path) == target:
                if self.preview:
                    self.emit('DRIFT', str(path), 'remove link to a game no longer installed'); continue
                path.unlink()
                self.emit('CHANGED', str(path), 'removed link to a game no longer installed')
            if not self.preview:
                self.receipts['links'].pop(name, None)
        dock = self.preferences('com.apple.dock')
        others = dock.get('persistent-others', [])
        uri = folder.as_uri() + '/'
        if not any(dock_tile_key(item)[1] == uri for item in others):
            self.preference('com.apple.dock', 'persistent-others', [dock_folder_tile(folder)] + list(others), dock)
        else:
            self.emit('CURRENT', 'Dock Games folder', str(folder))

    def root_current(self, path, mode, digest):
        """Whether path is that file, and only root can change it."""
        try:
            status = path.lstat()
        except FileNotFoundError:
            return False
        if stat.S_ISLNK(status.st_mode):
            raise Deferred('Managed file is a symlink; reconcile manually: ' + str(path))
        return (stat.S_ISREG(status.st_mode) and status.st_uid == self.root_uid and stat.S_IMODE(status.st_mode) == mode
                and hashlib.sha256(path.read_bytes()).hexdigest() == digest)

    def root_file(self, path, content, mode):
        """A root-owned file: Munki runs these as root, so no user may change them."""
        digest = hashlib.sha256(content).hexdigest()
        if self.root_current(path, mode, digest):
            self.emit('CURRENT', str(path)); return
        if self.preview:
            self.emit('DRIFT', str(path), 'install, owned by root'); return
        with tempfile.TemporaryDirectory(prefix='macos-root-file-') as temporary:
            staged = Path(temporary) / path.name
            staged.write_bytes(content)
            owner = ['-o', 'root', '-g', 'wheel', '-m']
            self.command(['/usr/bin/sudo', '/usr/bin/install', '-d'] + owner + ['755', path.parent], mutate=True, capture=False)
            self.command(['/usr/bin/sudo', '/usr/bin/install'] + owner + [f'{mode:o}', staged, path], mutate=True, capture=False)
        if not self.root_current(path, mode, digest):
            raise RuntimeError('Installed file is not the one staged: ' + str(path))
        self.emit('CHANGED', str(path))

    def munkitools(self):
        pin = self.manifest['games_repo']['munkitools']
        msu = self.system / 'usr/local/munki/managedsoftwareupdate'
        receipt = read_plist(self.system / 'var/db/receipts/com.googlecode.munki.core.plist')
        installed = str(receipt.get('PackageVersion', '0')) if msu.exists() else ''
        numbers = [[int(part) for part in re.findall(r'\d+', value)] for value in (installed, pin['version'])]
        if installed and (numbers[0] >= numbers[1] or self.args.no_upgrade):
            self.emit('CURRENT', 'munkitools', installed); return True
        if self.preview:
            self.emit('DRIFT', 'munkitools', 'install ' + pin['version']); return True
        with tempfile.TemporaryDirectory(prefix='macos-munki-') as temporary:
            package = Path(temporary) / 'munkitools.pkg'
            self.download_verified(pin['url'], pin['sha256'], package)
            if '(' + pin['team'] + ')' not in self.command(['/usr/sbin/pkgutil', '--check-signature', package]).stdout:
                raise RuntimeError('munkitools is not signed by team ' + pin['team'])
            self.command(['/usr/bin/sudo', '/usr/sbin/installer', '-pkg', package, '-target', '/'], mutate=True, capture=False)
        if not msu.exists():
            raise RuntimeError('munkitools package postcondition missing')
        self.emit('CHANGED', 'munkitools', pin['version'])
        return True

    def catalog_checks(self):
        """What checks enthoo's catalogs before Munki reads them, which Munki doesn't do itself."""
        settings = self.manifest['games_repo']
        preflight = self.system / 'usr/local/munki/preflight'
        source = (PAYLOAD / 'munki-preflight').read_text()
        if preflight.exists() and source.splitlines()[3] not in preflight.read_text(errors='replace'):
            raise Deferred('Munki already has another preflight: ' + str(preflight))
        unpinned, pinned = ('fingerprint=${CROSSDOCK_FINGERPRINT:-%s}\n' % value for value in ('', settings['fingerprint']))
        if source.count(unpinned) != 1:
            raise RuntimeError('munki-preflight has no fingerprint to pin')
        folder, pin = self.system / 'usr/local/crossdock', settings['crossdock']
        if self.root_current(folder / 'crossdock', 0o755, pin['binary_sha256']):
            self.emit('CURRENT', 'crossdock', pin['version'])
        elif self.preview:
            self.emit('DRIFT', 'crossdock', 'install ' + pin['version'])
        else:
            with tempfile.TemporaryDirectory(prefix='macos-crossdock-') as temporary:
                archive = Path(temporary) / 'crossdock.tar.gz'
                self.download_verified(pin['url'], pin['sha256'], archive)
                with tarfile.open(archive) as bundle:
                    binary = bundle.extractfile(pin['member']).read()
            if hashlib.sha256(binary).hexdigest() != pin['binary_sha256']:
                raise RuntimeError('crossdock binary SHA-256 mismatch')
            self.root_file(folder / 'crossdock', binary, 0o755)
        # crossdock verify reads armored keys too, whatever the name.
        self.root_file(folder / 'crossdock.gpg', (PAYLOAD.parent / 'keys/game-packages.asc').read_bytes(), 0o644)
        self.root_file(preflight, source.replace(unpinned, pinned).encode(), 0o755)
        return True

    def munki_preferences(self):
        settings = self.manifest['games_repo']
        domain = self.system / 'Library/Preferences/ManagedInstalls'
        current = read_plist(domain.with_name('ManagedInstalls.plist'))
        checked = 'file:///usr/local/crossdock/munki/'
        wanted = {'SoftwareRepoURL': settings['repo'], 'ClientIdentifier': settings['client_identifier'],
                  # Disk images come over plain HTTP, so each must match its hash in the checked catalog.
                  'PackageVerificationMode': 'hash_strict',
                  'CatalogURL': checked + 'catalogs/', 'ManifestURL': checked + 'manifests/', 'IconURL': checked + 'icons/',
                  # Nothing is there: crossdock publishes none, and Munki would take them from the server unchecked.
                  'ClientResourceURL': checked + 'client_resources/'}
        switching = any(current.get(key) != value for key, value in wanted.items() if value.startswith('file:'))
        pending = self.system / str(current.get('ManagedInstallDir') or '/Library/Managed Installs').lstrip('/') / 'InstallInfo.plist'
        if switching and 'ClientResourceURL' in current and not self.preview:
            self.command(['/usr/bin/sudo', '/usr/bin/defaults', 'delete', domain, 'ClientResourceURL'], mutate=True, capture=False)
        for key, value in wanted.items():
            # Pending updates from before carry scripts from unchecked catalogs, and Munki
            # installs them without reading the catalogs again. ClientResourceURL is missing
            # until they're gone, so a run that stops before this does it next time.
            if key == 'ClientResourceURL' and switching:
                if self.preview:
                    if pending.exists():
                        self.emit('DRIFT', str(pending), 'remove updates pending from unchecked catalogs')
                else:
                    self.command(['/usr/bin/sudo', '/bin/rm', '-f', pending], mutate=True, capture=False)
            elif current.get(key) == value:
                self.emit('CURRENT', 'Munki ' + key); continue
            if self.preview:
                self.emit('DRIFT', 'Munki ' + key, 'set to ' + value); continue
            self.command(['/usr/bin/sudo', '/usr/bin/defaults', 'write', domain, key, '-string', value], mutate=True, capture=False)
            self.emit('CHANGED', 'Munki ' + key, value)
        return True

    def munki_check(self):
        """A first check after a change, so Managed Software Center has the list."""
        catalogs = self.system / 'usr/local/crossdock/munki/catalogs'
        if self.preview or (catalogs.is_dir() and not any(event['status'] == 'CHANGED' for event in self.events)):
            return True
        # Its exit status says whether there are updates too, so go by the result.
        self.command(['/usr/bin/sudo', self.system / 'usr/local/munki/managedsoftwareupdate', '--checkonly'],
                     mutate=True, capture=False, check=False)
        if catalogs.is_dir():
            self.emit('CURRENT', 'Munki catalogs', 'checked against their signature')
        else:
            self.emit('WAIT', 'Munki catalogs', 'none checked yet; Munki tries again every hour')
        return True

    def games_repo(self):
        for label, step in (('munkitools', self.munkitools), ('Catalog checks', self.catalog_checks),
                            ('Munki settings', self.munki_preferences), ('Munki check', self.munki_check)):
            # Munki must not be pointed at copies that nothing puts there.
            if not self.attempt(label, step):
                break

    def selected_apps(self):
        return [app for app in self.manifest['apps'] if app['profile'] == 'core' or self.args.profile == 'full']

    def game_report(self):
        print('\nGame data directories (filename checks only; no data is downloaded or created):')
        for entry in read_json(PAYLOAD / 'game-data.json'):
            paths = [Path(value.replace('~', str(self.home), 1)) for value in entry.get('directories', [])]
            found = next((app for app in self.apps if app['id'] in entry.get('ids', [])), None)
            if found and found['id'] == 'com.etlegacy.etl':
                paths[0] = found['path'].parent / 'etmain'
            if 'com.macsourceports.yquake2' in entry.get('ids', []):
                paths[0] = yamagi_data_root(self.home, os.environ)
            status = 'not required (bundled)' if entry.get('bundled') else 'unverified'
            checks = entry.get('required', [])
            if checks and paths:
                status = 'present' if all((paths[0] / value).exists() for value in checks) else 'missing'
            identity = str(found['path']) + ' ' + found['version'] if found else 'engine not detected'
            print('\n' + entry['name'] + ' | ' + identity + ' | ' + status)
            for path in paths:
                print('  ' + str(path) + (' -> ' + str(path.resolve()) if path.is_symlink() else ''))
            print('  ' + entry['note'])

    def run(self):
        print('macOS workstation: ' + self.args.profile + (' (offline preview)' if self.preview else ' (apply)'))
        if self.args.profile == 'games-repo':
            self.open_log()
            self.games_repo()
            return self.finish()
        result = self.command(['/usr/bin/xcode-select', '-p'], check=False)
        selected = result.stdout if result.returncode == 0 else ''
        problem = developer_tools_problem(selected, self.command_line_tools)
        if problem:
            if not self.preview:
                raise Deferred(problem)
            self.emit('DRIFT', 'Apple developer tools', problem)
        if not self.preview:
            if os.stat('/dev/console').st_uid != os.getuid():
                raise Deferred('Apply requires the active console user')
            free = shutil.disk_usage(self.home).free // (1024 ** 3)
            minimum = 40 if self.args.profile == 'full' else 15
            if free < minimum:
                raise Deferred(f'Need at least {minimum} GiB free for this profile; found {free}')
        self.open_log()
        self.attempt('Homebrew preparation', self.prepare_brew)
        names = self.manifest['formulae']['core'] + (self.manifest['formulae']['full'] if self.args.profile == 'full' else [])
        for name in names:
            self.attempt('formula ' + name, self.package, name)
        self.brew_cleanup()
        self.attempt('Distro Rust', self.purge_distro_rust)
        self.attempt('Rust', self.rust)
        for app in self.selected_apps():
            self.attempt(app['name'], self.application, app)
        self.attempt('OpenCode retirement', self.retire_opencode)
        self.attempt('goose retirement', self.retire_goose)
        self.brew_cleanup()
        for name in NATIVE_CLIS:
            self.attempt(name, self.native_cli, name)
        for cli in self.manifest['feed_clis']:
            self.attempt(cli['name'], self.feed_cli, cli)
        self.attempt('PowerShell', self.powershell)
        self.attempt('Speedtest', self.speedtest)
        self.attempt('Android platform-tools', self.platform_tools)
        if self.args.profile == 'full':
            self.attempt('Android full', self.android)
            self.attempt('SteamCMD', self.package, 'steamcmd', 'cask')
            self.brew_cleanup()
        self.attempt('Shell configuration', self.shell)
        self.attempt('Editor configuration', self.editor)
        self.attempt('Desktop configuration', self.desktop)
        if self.args.profile == 'full':
            self.attempt('Games folder', self.games_folder)
        for selected, label, method in [(self.args.with_xcode, 'Xcode', self.xcode),
                                        (self.args.with_sharing, 'Sharing', self.sharing),
                                        (self.args.with_power_settings, 'Power', self.power)]:
            if selected:
                self.attempt(label, method)
        for exception in self.manifest['exceptions']:
            self.emit('EXCLUDED', exception['name'], exception['reason'])
        return self.finish()

    def open_log(self):
        if self.preview:
            return
        self.state.mkdir(parents=True, exist_ok=True, mode=0o700)
        os.chmod(self.state, 0o700)
        log_dir = self.state / 'logs'
        log_dir.mkdir(exist_ok=True, mode=0o700)
        self.live_log = log_dir / (self.run_id + '.jsonl')
        self.live_log.touch(mode=0o600, exist_ok=False)

    def finish(self):
        if not self.preview:
            if json.dumps(self.receipts, sort_keys=True) != self.original_receipts:
                self.file(self.state / 'receipts.json', json.dumps(self.receipts, indent=2) + '\n', 0o600)
            for process in sorted(self.restart):
                self.command(['/usr/bin/killall', '-u', str(os.getuid()), process], mutate=True, check=False)
            # The log contains action records only, never package-manager/auth output.
            self.file(self.state / 'logs' / (self.run_id + '.json'), json.dumps(self.events, indent=2) + '\n', 0o600)
        if self.args.profile == 'full':
            self.game_report()
        counts = {kind: sum(event['status'] == kind for event in self.events) for kind in ('CURRENT', 'CHANGED', 'DRIFT', 'MANUAL', 'FAILED')}
        print('\nResult: ' + ', '.join(f'{value} {key.lower()}' for key, value in counts.items()))
        if self.args.dry_run:
            return 0
        return 1 if counts['FAILED'] else 2 if counts['DRIFT'] or counts['MANUAL'] else 0


def arguments(argv=None):
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--profile', choices=['core', 'full', 'games-repo'], default='core')
    mode = parser.add_mutually_exclusive_group()
    mode.add_argument('--check', action='store_true')
    mode.add_argument('--dry-run', action='store_true')
    for flag in ('no-upgrade', 'with-xcode', 'with-sharing', 'with-power-settings'):
        parser.add_argument('--' + flag, action='store_true')
    args = parser.parse_args(argv)
    if args.profile == 'games-repo' and (args.with_xcode or args.with_sharing or args.with_power_settings):
        parser.error('games-repo is a profile of its own; the --with options go with core or full')
    return args


def main(argv=None):
    args = arguments(argv)
    if sys.platform != 'darwin' or os.getuid() == 0 or platform.machine() != 'arm64' or platform.mac_ver()[0].split('.')[0] not in ('26', '27'):
        print('Run setup-macos-workstation.sh as a normal user on native macOS.', file=sys.stderr)
        return 1
    if Path('/usr/local/bin/brew').exists():
        print('Resolve the Intel Homebrew prefix before applying this script.', file=sys.stderr)
        return 1
    try:
        return Workstation(args).run()
    except Deferred as exc:
        print('MANUAL: ' + str(exc)); return 2
    except (OSError, ValueError, RuntimeError, subprocess.SubprocessError) as exc:
        print('FAILED: ' + str(exc), file=sys.stderr); return 1


if __name__ == '__main__':
    sys.exit(main())
