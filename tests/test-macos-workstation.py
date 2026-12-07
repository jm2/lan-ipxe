#!/usr/bin/env python3
"""Behavior checks use temporary homes and fake commands; no workstation installs."""
import contextlib
import hashlib
import importlib.util
import io
import json
import os
from pathlib import Path
import plistlib
import subprocess
import sys
import tarfile
import tempfile
import time
import unittest
from unittest.mock import patch

ROOT = Path(__file__).resolve().parents[1]
spec = importlib.util.spec_from_file_location('workstation', ROOT / 'files/macos/workstation.py')
w = importlib.util.module_from_spec(spec)
spec.loader.exec_module(w)


class ConfigurationTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory(prefix='macos-test-')
        self.root = Path(self.temp.name)
        self.home = self.root / 'home with spaces'
        self.home.mkdir()
        self.obj = w.Workstation(w.arguments(['--no-upgrade']), home=self.home,
                                 prefix=self.root / 'brew', applications=self.root / 'Applications')
        self.obj.command_line_tools = self.root / 'CommandLineTools'
        self.obj.system_applications = self.root / 'System/Applications'
        self.output = contextlib.redirect_stdout(io.StringIO())
        self.output.__enter__()

    def tearDown(self):
        self.output.__exit__(None, None, None)
        self.temp.cleanup()

    def test_atomic_idempotence_backups_and_symlink_conflict(self):
        path = self.home / 'settings'
        path.write_text('mine')
        self.assertTrue(self.obj.file(path, 'ours', 0o600))
        before = path.stat().st_mtime_ns
        self.assertFalse(self.obj.file(path, 'ours', 0o600))
        self.assertEqual(path.stat().st_mtime_ns, before)
        backups = list((self.obj.state / 'backups').glob('*/*'))
        self.assertEqual(len(backups), 1)
        self.assertEqual(backups[0].read_text(), 'mine')
        link = self.home / 'symlink'; link.symlink_to(path)
        with self.assertRaises(w.Deferred):
            self.obj.file(link, 'replace')
        self.assertEqual(path.read_text(), 'ours')

    def test_managed_blocks_preserve_user_content_and_modes(self):
        profile = self.home / '.bash_profile'
        profile.write_text('export USER_CHOICE=yes\n')
        profile.chmod(0o600)
        self.obj.shell()
        before = {str(p): (p.read_bytes(), p.stat().st_mtime_ns) for p in self.home.rglob('*') if p.is_file()}
        self.obj.shell()
        self.assertIn('export USER_CHOICE=yes', profile.read_text())
        self.assertEqual(profile.stat().st_mode & 0o777, 0o600)
        for path, (data, mtime) in before.items():
            self.assertEqual(Path(path).read_bytes(), data)
            self.assertEqual(Path(path).stat().st_mtime_ns, mtime)
        with self.assertRaises(w.Deferred):
            w.managed_block('# >>> lan-ipxe x >>>\n', 'x', 'body')

    def test_jsonc_preserves_comments_unrelated_keys_and_trailing_commas(self):
        text = '{\n // my comment\n "custom": {"a": [1,2,],},\n "workbench.colorTheme": "old" // keep explanation\n}\n'
        desired = {'workbench.colorTheme': 'Dark Modern', 'workbench.startupEditor': 'none'}
        merged = w.merge_jsonc(text, desired)
        self.assertIn('// my comment', merged)
        self.assertIn('"custom": {"a": [1,2,],}', merged)
        self.assertIn('// keep explanation', merged)
        self.assertEqual(w.merge_jsonc(merged, desired), merged)
        self.assertEqual(w.jsonc_members(merged)[0]['workbench.colorTheme'][2], 'Dark Modern')
        for invalid in ('{"a":1,"a":2}', '{"a":}', '[1]', '{bad}'):
            with self.assertRaises(w.Deferred):
                w.merge_jsonc(invalid, desired)

    def test_dock_layout_orders_listed_drops_managed_and_keeps_unmanaged(self):
        def tile(ident, guid):
            return {'GUID': guid, 'tile-data': {'bundle-identifier': ident, 'bookmark': b'original'}}
        mine, chrome, game, music, mine2 = (tile('com.example.mine', 1), tile('com.google.chrome', 2),
                                            tile('io.jor.bugdom', 3), tile('com.apple.music', 4), tile('com.example.mine2', 5))
        old = [mine, music, game, chrome, mine2, tile('com.google.chrome', 6)]
        desired = [{'id': 'com.google.Chrome', 'ids': {'com.google.chrome'}, 'path': self.home / 'Google Chrome.app'},
                   {'id': 'new.app', 'ids': {'new.app'}, 'path': self.home / 'My App.app'},
                   {'id': 'com.apple.Music', 'ids': {'com.apple.music'}, 'path': self.home / 'Music.app'}]
        managed = lambda item: w.dock_tile_key(item)[0] in {'io.jor.bugdom', 'com.google.chrome', 'com.apple.music', 'new.app'}
        merged = w.dock_layout(old, desired, managed)
        # Listed order; existing tiles reused (bookmarks kept); duplicate and unlisted managed
        # tiles dropped; unmanaged tiles follow the listed tile they followed before.
        self.assertEqual([item['tile-data']['bundle-identifier'] for item in merged],
                         ['com.example.mine', 'com.google.chrome', 'com.example.mine2', 'new.app', 'com.apple.music'])
        self.assertIs(merged[1], chrome)
        self.assertIs(merged[4], music)
        self.assertIn('My%20App.app', merged[3]['tile-data']['file-data']['_CFURLString'])
        self.assertNotIn('bookmark', merged[3]['tile-data'])
        self.assertEqual(w.dock_layout(merged, desired, managed), merged)

    def test_dock_plan_lists_system_and_selected_apps_and_manages_the_rest(self):
        system = self.obj.system_applications
        for name, ident in (('Apps', 'com.apple.apps.launcher'), ('iPhone Mirroring', 'com.apple.ScreenContinuity'),
                            ('Utilities/Terminal', 'com.apple.Terminal')):
            self.write_app(system / (name + '.app'), ident)
        for name, ident in (('Steam', 'com.valvesoftware.steam'), ('Bugdom', 'io.jor.bugdom'),
                            ('Codex', 'com.openai.codex'), ('Tributary', 'io.github.tributary.Tributary'),
                            ('Mine', 'com.example.mine')):
            self.write_app(self.obj.applications / (name + '.app'), ident)
        self.obj.apps = self.obj.scan_apps()
        desired, managed = self.obj.dock_plan()
        # Core: Steam is installed but full-only; Tributary matches by its alternative ID.
        self.assertEqual([app['id'] for app in desired], ['com.apple.apps.launcher', 'io.github.tributary.Tributary', 'com.apple.Terminal'])
        ids = [entry['id'] for entry in self.obj.manifest['dock']['apps']]
        self.assertLess(ids.index('com.microsoft.rdc.macos'), ids.index('io.github.jm2.Transom'))
        self.assertEqual(ids.index('io.github.jm2.Transom'), ids.index('com.microsoft.rdc.macos') + 1)
        casks = {spec['id']: spec.get('cask') for spec in self.obj.manifest['apps'] if spec['profile'] == 'core'}
        self.assertEqual([casks.get(i) for i in ('com.barebones.bbedit', 'net.sourceforge.grandperspectiv', 'com.microsoft.rdc.macos')],
                         ['bbedit', 'grandperspective', 'windows-app'])
        self.assertNotIn('com.tencent.xinWeChat', casks, 'WeChat stays unmanaged')
        self.assertNotIn('com.apple.ScreenContinuity', ids)
        self.assertFalse(any(spec.get('game') and app_id in w.app_ids(spec)
                             for spec in self.obj.manifest['apps'] for app_id in (i.lower() for i in ids)))
        mirroring = {'tile-data': {'bundle-identifier': 'com.apple.ScreenContinuity',
                                   'file-data': {'_CFURLString': (system / 'iPhone Mirroring.app').as_uri() + '/'}}}
        self.assertTrue(managed(mirroring))
        self.assertTrue(managed({'tile-data': {'bundle-identifier': 'com.openai.codex'}}))
        self.assertTrue(managed({'tile-data': {'bundle-identifier': 'io.jor.bugdom'}}))
        self.assertTrue(managed({'tile-data': {'bundle-identifier': 'com.tencent.xinWeChat'.lower()}}))
        self.assertFalse(managed({'tile-data': {'bundle-identifier': 'com.example.mine'}}))
        self.assertFalse(managed({'tile-type': 'spacer-tile', 'tile-data': {}}))
        self.obj.args = w.arguments(['--profile', 'full', '--no-upgrade'])
        desired, _ = self.obj.dock_plan()
        # Steam and Battle.net live in the Games folder; an existing tile is dropped.
        self.assertNotIn('com.valvesoftware.steam', [app['id'] for app in desired])
        self.assertTrue(managed({'tile-data': {'bundle-identifier': 'com.valvesoftware.steam'}}))
        self.assertTrue(managed({'tile-data': {'bundle-identifier': 'net.battle.app'}}))

    def test_games_folder_links_games_and_adds_one_dock_folder(self):
        self.obj.args = w.arguments(['--profile', 'full', '--no-upgrade'])
        bugdom = self.obj.applications / 'Bugdom.app'
        self.write_app(bugdom, 'io.jor.bugdom')
        self.write_app(self.obj.applications / 'Steam.app', 'com.valvesoftware.steam')
        self.obj.apps = self.obj.scan_apps()
        folder = self.home / 'Applications/Games'
        stale = folder / 'Nanosaur.app'
        folder.mkdir(parents=True)
        stale.symlink_to(self.obj.applications / 'Nanosaur.app')
        self.obj.receipts['links'] = {str(stale): str(self.obj.applications / 'Nanosaur.app')}
        dock = {'persistent-others': [{'tile-type': 'directory-tile', 'tile-data': {'file-label': 'Downloads'}}]}
        with patch.object(self.obj, 'preferences', return_value=dock), \
                patch.object(self.obj, 'preference') as mock_pref:
            self.obj.games_folder()
        self.assertEqual(os.readlink(folder / 'Bugdom.app'), str(bugdom))
        self.assertEqual(os.readlink(folder / 'Steam.app'), str(self.obj.applications / 'Steam.app'))
        self.assertFalse((folder / 'Battle.net.app').exists(), 'games not installed are not linked')
        self.assertFalse(stale.is_symlink())
        self.assertNotIn(str(stale), self.obj.receipts['links'])
        others = mock_pref.call_args.args[2]
        self.assertEqual(others[0]['tile-data']['file-label'], 'Games')
        self.assertEqual(others[0]['tile-data']['showas'], 2)
        self.assertEqual(others[1]['tile-data']['file-label'], 'Downloads')
        # The links are not installs, and a second run changes nothing.
        self.assertEqual([app['path'] for app in self.obj.scan_apps() if app['id'] == 'io.jor.bugdom'], [bugdom])
        dock['persistent-others'] = others
        with patch.object(self.obj, 'preferences', return_value=dock), \
                patch.object(self.obj, 'preference') as mock_pref:
            self.obj.games_folder()
        mock_pref.assert_not_called()

    def test_app_store_copies_of_core_casks_are_kept_and_docked(self):
        for name, ident in (('BBEdit', 'com.barebones.bbedit'), ('GrandPerspective', 'net.sourceforge.grandperspectiv'),
                            ('Windows App', 'com.microsoft.rdc.macos')):
            path = self.obj.applications / (name + '.app')
            self.write_app(path, ident)
            (path / 'Contents/_MASReceipt').mkdir()
            (path / 'Contents/_MASReceipt/receipt').write_bytes(b'mas')
        self.obj.apps = self.obj.scan_apps()
        specs = [s for s in self.obj.manifest['apps'] if s['name'] in ('BBEdit', 'GrandPerspective', 'Windows App')]
        self.assertEqual(len(specs), 3)
        with patch.object(self.obj, 'package', side_effect=AssertionError('cask installed over an App Store copy')), \
                patch.object(self.obj, 'command', side_effect=AssertionError('command ran')):
            for spec in specs:
                self.obj.application(spec)
        self.assertEqual({(e['status'], e['item']) for e in self.obj.events},
                         {('EXCLUDED', 'BBEdit'), ('EXCLUDED', 'GrandPerspective'), ('EXCLUDED', 'Windows App')})
        desired, _ = self.obj.dock_plan()
        self.assertEqual([app['id'] for app in desired], ['com.barebones.bbedit', 'com.microsoft.rdc.macos', 'net.sourceforge.grandperspectiv'])

    def test_store_native_collision_and_optional_failure_continuation(self):
        app = {'id': 'expected', 'name': 'Example', 'app': 'Example.app', 'cask': 'example'}
        self.obj.apps = [{'id': 'expected', 'path': self.root / 'Example.app', 'store': True}]
        with patch.object(self.obj, 'package', side_effect=AssertionError('installer called')):
            self.obj.application(app)
            self.obj.apps[0]['store'] = False
            self.obj.application(app)
        self.obj.apps = []
        self.obj.applications.mkdir()
        (self.obj.applications / 'Example.app').mkdir()
        with self.assertRaises(w.Deferred):
            self.obj.application(app)
        self.obj.attempt('broken', lambda: (_ for _ in ()).throw(RuntimeError('broken installer')))
        self.obj.attempt('independent', self.obj.file, self.home / 'independent', 'okay')
        self.assertEqual((self.home / 'independent').read_text(), 'okay')
        self.assertTrue(any(e['status'] == 'FAILED' for e in self.obj.events))

    def test_command_collisions_and_owned_link_retargeting(self):
        target = self.home / 'tool'; target.write_text('tool')
        link = self.home / 'bin/tool'
        self.obj.link(link, target)
        self.obj.link(link, target)
        target2 = self.home / 'tool2'; target2.write_text('tool2')
        self.obj.link(link, target2)
        self.assertEqual(link.resolve(), target2.resolve())
        conflict = self.home / 'bin/mine'; conflict.write_text('mine')
        with self.assertRaises(w.Deferred):
            self.obj.link(conflict, target)
        self.assertEqual(conflict.read_text(), 'mine')

    def test_no_upgrade_does_not_query_or_run_installed_package(self):
        receipt = self.obj.prefix / 'Cellar/wget/1.0/INSTALL_RECEIPT.json'
        receipt.parent.mkdir(parents=True); receipt.write_text('{}')
        self.obj.updated = True
        with patch.object(self.obj, 'command', side_effect=AssertionError('brew ran')):
            self.obj.package('wget')

    def test_captured_command_timeout_kills_descendants_holding_output_open(self):
        marker = self.home / 'orphan finished'
        child = 'import pathlib,time; time.sleep(1); pathlib.Path(' + repr(str(marker)) + ').touch()'
        parent = 'import subprocess,sys; subprocess.Popen([sys.executable,"-c",' + repr(child) + '])'
        with self.assertRaisesRegex(RuntimeError, 'timed out'):
            self.obj.command([sys.executable, '-c', parent], timeout=0.2)
        time.sleep(1)
        self.assertFalse(marker.exists())
        result = self.obj.command([sys.executable, '-c', 'import sys; print(repr(sys.stdin.read()))'])
        self.assertEqual(result.stdout.strip(), "''")

    def test_zed_links_bundled_cli_without_running_it_or_homebrew(self):
        app = next(a for a in self.obj.manifest['apps'] if a['name'] == 'Zed')
        path = self.obj.applications / 'Zed.app'
        target = path / 'Contents/MacOS/cli'
        target.parent.mkdir(parents=True)
        target.write_text('#!/bin/sh\nexit 99\n'); target.chmod(0o755)
        self.obj.apps = [{'id': app['id'], 'path': path, 'store': False}]
        self.obj.env['PATH'] = str(self.obj.prefix / 'bin')
        with patch.object(self.obj, 'command', side_effect=AssertionError('app or brew ran')), \
                patch.object(self.obj, 'validate_app'):
            self.obj.application(app)
            self.obj.application(app)
        self.assertEqual((self.home / '.local/bin/zed').resolve(), target.resolve())
        other = self.obj.prefix / 'bin/zed'
        other.parent.mkdir(parents=True); other.write_text('other'); other.chmod(0o755)
        with patch.object(self.obj, 'validate_app'), self.assertRaises(w.Deferred):
            self.obj.application(app)

    def feed_fixture(self, name, version='2.0.20', body=b'binary'):
        cli = next(c for c in self.obj.manifest['feed_clis'] if c['command'] == name)
        archive = self.root / ('artifact-' + name)
        with w.tarfile.open(archive, 'w:gz') as bundle:
            info = w.tarfile.TarInfo(cli['member']); info.size = len(body)
            bundle.addfile(info, io.BytesIO(body))
        url = cli['url_prefix'] + version + '-123' + cli['url_suffix']
        feed = {'version': version, 'url': url, 'sha512': w.hashlib.sha512(archive.read_bytes()).hexdigest()}
        downloads = []
        def fetch(address, destination=None):
            if address == cli['feed']:
                return json.dumps(feed).encode()
            self.assertEqual(address, url)
            downloads.append(address)
            Path(destination).write_bytes(archive.read_bytes())
        return cli, feed, fetch, downloads

    def test_feed_cli_replaces_homebrew_owner_with_verified_vendor_build(self):
        self.obj.args = w.arguments([])
        cli, _, fetch, downloads = self.feed_fixture('agy')
        self.obj.fetch = fetch
        with patch.object(self.obj, 'verify_binary'):
            self.obj.feed_cli(cli)
            self.obj.feed_cli(cli)
        path = self.home / cli['path']
        self.assertEqual(path.read_bytes(), b'binary')
        self.assertEqual(len(downloads), 1, 'a verified current install must not be downloaded again')
        self.assertEqual((self.home / '.local/bin/agy').resolve(), path.resolve())
        self.assertEqual(self.obj.receipts['clis']['agy']['version'], '2.0.20')
        cli, _, fetch, _ = self.feed_fixture('agy', '2.0.21', b'newer')
        self.obj.fetch = fetch
        with patch.object(self.obj, 'verify_binary'):
            self.obj.feed_cli(cli)
        self.assertEqual(path.read_bytes(), b'newer')
        kind, legacy = cli['homebrew']
        (self.obj.prefix / 'Caskroom' / legacy / '.metadata').mkdir(parents=True)
        with patch.object(self.obj, 'verify_binary'), patch.object(self.obj, 'command', side_effect=AssertionError('brew ran')), \
                self.assertRaisesRegex(w.Deferred, 'brew uninstall --cask antigravity-cli'):
            self.obj.feed_cli(cli)

    def test_opencode_is_purged_for_crush(self):
        manifest = json.dumps(self.obj.manifest).lower()
        self.assertNotIn('opencode', manifest)
        self.assertIn('charmbracelet/tap/crush', self.obj.manifest['formulae']['core'])
        (self.obj.prefix / 'Caskroom/opencode-desktop/.metadata').mkdir(parents=True)
        (self.obj.prefix / 'Cellar/opencode/1.18.30').mkdir(parents=True)
        (self.obj.prefix / 'Cellar/opencode/1.18.30/INSTALL_RECEIPT.json').write_text('{}')
        binary = self.home / '.opencode/bin/opencode'
        binary.parent.mkdir(parents=True); binary.write_text('opencode')
        self.obj.link(self.home / '.local/bin/opencode', binary)
        self.obj.receipts.setdefault('clis', {})['opencode'] = {'path': str(binary)}
        config = self.home / '.config/opencode/opencode.json'
        config.parent.mkdir(parents=True); config.write_text('{}')
        self.obj.preview = True
        with patch.object(self.obj, 'command', side_effect=AssertionError('preview ran')):
            self.obj.retire_opencode()
        self.assertEqual([e['status'] for e in self.obj.events[-3:]], ['DRIFT'] * 3)
        self.assertTrue(binary.exists())
        self.obj.preview = False
        calls = []
        def command(argv, **kwargs):
            calls.append([str(a) for a in argv[1:]])
            w.shutil.rmtree(self.obj.prefix / ('Caskroom/opencode-desktop' if argv[2] == '--cask' else 'Cellar/opencode'))
            return subprocess.CompletedProcess(argv, 0, '', '')
        with patch.object(self.obj, 'command', side_effect=command):
            self.obj.retire_opencode()
            self.obj.retire_opencode()
        self.assertEqual(calls, [['uninstall', '--cask', 'opencode-desktop'], ['uninstall', '--formula', 'opencode']])
        self.assertFalse((self.home / '.local/bin/opencode').is_symlink())
        self.assertFalse((self.home / '.opencode').exists())
        self.assertNotIn('opencode', self.obj.receipts['clis'])
        self.assertNotIn(str(self.home / '.local/bin/opencode'), self.obj.receipts['links'])
        self.assertEqual(config.read_text(), '{}')

    def test_any_native_opencode_cli_is_purged(self):
        # The official installer's copy is removed even without a receipt.
        native = self.home / '.opencode/bin'
        native.mkdir(parents=True)
        for name in ('opencode', 'opencode2', 'opencode2.cmd'):
            (native / name).write_text('mine')
        public = self.home / '.local/bin/opencode'
        public.parent.mkdir(parents=True); public.symlink_to('../../.opencode/bin/opencode')
        self.obj.receipts.setdefault('links', {})[str(public)] = 'unrelated'
        state = self.home / '.local/state/opencode'
        state.mkdir(parents=True)
        other = self.home / '.local/bin/other'
        other.symlink_to(self.home / 'elsewhere')
        self.obj.preview = True
        self.obj.retire_opencode()
        self.assertEqual([(e['status'], e['item']) for e in self.obj.events], [('DRIFT', 'OpenCode CLI')])
        self.assertTrue(public.is_symlink() and (native / 'opencode').exists())
        self.obj.preview = False
        with patch.object(self.obj, 'command', side_effect=AssertionError('brew ran')):
            self.obj.retire_opencode()
            self.obj.retire_opencode()
        self.assertFalse(public.is_symlink() or (self.home / '.opencode').exists())
        self.assertNotIn(str(public), self.obj.receipts['links'])
        self.assertTrue(state.is_dir() and other.is_symlink())
        self.assertEqual([e['status'] for e in self.obj.events].count('CHANGED'), 1)

    def test_dangling_opencode_link_is_removed(self):
        public = self.home / '.local/bin/opencode'
        public.parent.mkdir(parents=True); public.symlink_to(self.home / '.opencode/bin/opencode')
        self.obj.retire_opencode()
        self.assertFalse(public.is_symlink())

    def test_opencode_installer_path_lines_are_stripped(self):
        home = str(self.home)
        bashrc = self.home / '.bashrc'
        original = 'alias ll="ls -l"\nexport PATH=$HOME/bin:$PATH\n'
        bashrc.write_text(original + '\n# opencode\nexport PATH=' + home + '/.opencode/bin:$PATH\n# after\n')
        bashrc.chmod(0o600)
        fish = self.home / '.config/fish/config.fish'
        fish.parent.mkdir(parents=True)
        fish.write_text('set -x EDITOR vim\n\n# opencode\nfish_add_path ' + home + '/.opencode/bin\n')
        # A user's own line naming the directory, without the installer's marker, stays.
        profile = self.home / '.profile'
        profile.write_text('export PATH=' + home + '/.opencode/bin:$PATH\n')
        zdotdir = self.root / 'zdot'
        zdotdir.mkdir()
        zshrc = zdotdir / '.zshrc'
        zshrc.write_text('\n# opencode\nexport PATH=' + home + '/.opencode/bin:$PATH\n')
        (self.home / '.zshrc').symlink_to(zshrc)
        self.obj.env = dict(self.obj.env, ZDOTDIR=str(zdotdir))
        self.obj.preview = True
        self.obj.retire_opencode()
        self.assertEqual(sorted(e['item'] for e in self.obj.events),
                         sorted('OpenCode PATH entry in ' + str(p.resolve()) for p in (bashrc, fish, zshrc)))
        self.assertIn('# opencode', bashrc.read_text())
        self.obj.preview = False
        self.obj.events = []
        self.obj.retire_opencode()
        self.assertEqual(len(self.obj.events), 3)
        self.assertEqual(bashrc.read_text(), original + '# after\n')
        self.assertEqual(bashrc.stat().st_mode & 0o777, 0o600)
        self.assertEqual(fish.read_text(), 'set -x EDITOR vim\n')
        self.assertEqual(zshrc.read_text(), '')
        self.assertTrue((self.home / '.zshrc').is_symlink())
        self.assertEqual(profile.read_text(), 'export PATH=' + home + '/.opencode/bin:$PATH\n')
        self.obj.events = []
        self.obj.retire_opencode()
        self.assertEqual(self.obj.events, [], 'a cleaned workstation must be a no-op')

    def write_app(self, path, bundle_id):
        (path / 'Contents').mkdir(parents=True)
        with (path / 'Contents/Info.plist').open('wb') as stream:
            plistlib.dump({'CFBundleIdentifier': bundle_id}, stream)

    def test_dmg_installed_opencode_app_is_removed(self):
        system = self.obj.applications / 'OpenCode.app'
        user = self.home / 'Applications/OpenCode.app'
        self.write_app(system, 'AI.OpenCode.Desktop')
        self.write_app(user, 'com.example.opencode')
        self.obj.preview = True
        self.obj.retire_opencode()
        self.assertEqual([e['item'] for e in self.obj.events], ['OpenCode app ' + str(system)])
        self.assertTrue(system.exists())
        self.obj.preview = False
        self.obj.retire_opencode()
        self.assertFalse(system.exists())
        self.assertTrue(user.exists(), 'an unrelated bundle named OpenCode.app must stay')
        self.obj.events = []
        self.obj.retire_opencode()
        self.assertEqual(self.obj.events, [])

    def test_cask_owned_opencode_app_is_left_to_the_cask_uninstall(self):
        app = self.obj.applications / 'OpenCode.app'
        self.write_app(app, 'ai.opencode.desktop')
        (self.obj.prefix / 'Caskroom/opencode-desktop/.metadata').mkdir(parents=True)
        def command(argv, **kwargs):
            w.shutil.rmtree(self.obj.prefix / 'Caskroom/opencode-desktop')
            w.shutil.rmtree(app)
            return subprocess.CompletedProcess(argv, 0, '', '')
        with patch.object(self.obj, 'command', side_effect=command) as brew:
            self.obj.retire_opencode()
        self.assertEqual(brew.call_count, 1)
        self.assertEqual([e['item'] for e in self.obj.events], ['cask opencode-desktop'])

    def test_goose_is_retired(self):
        self.assertNotIn('goose', json.dumps(self.obj.manifest).lower())
        self.assertNotIn('goose', w.NATIVE_CLIS)
        (self.obj.prefix / 'Caskroom/block-goose/.metadata').mkdir(parents=True)
        (self.obj.prefix / 'Cellar/block-goose-cli/1.0').mkdir(parents=True)
        (self.obj.prefix / 'Cellar/block-goose-cli/1.0/INSTALL_RECEIPT.json').write_text('{}')
        cli = self.home / '.local/bin/goose'
        cli.parent.mkdir(parents=True, exist_ok=True); cli.write_text('goose'); cli.chmod(0o755)
        self.obj.receipts.setdefault('clis', {})['goose'] = {'path': str(cli)}
        config = self.home / '.config/goose/config.yaml'
        config.parent.mkdir(parents=True); config.write_text('GOOSE_PROVIDER: anthropic')
        self.obj.preview = True
        with patch.object(self.obj, 'command', side_effect=AssertionError('preview ran')):
            self.obj.retire_goose()
        self.assertEqual([(e['status'], e['item']) for e in self.obj.events],
                         [('DRIFT', 'cask block-goose'), ('DRIFT', 'formula block-goose-cli'), ('DRIFT', 'goose CLI ' + str(cli))])
        self.assertTrue(cli.exists())
        self.obj.preview = False
        self.obj.events.clear()
        calls = []
        def command(argv, **kwargs):
            calls.append([str(a) for a in argv[1:]])
            w.shutil.rmtree(self.obj.prefix / ('Caskroom/block-goose' if argv[2] == '--cask' else 'Cellar/block-goose-cli'))
            return subprocess.CompletedProcess(argv, 0, '', '')
        with patch.object(self.obj, 'command', side_effect=command):
            self.obj.retire_goose()
            events = len(self.obj.events)
            self.obj.retire_goose()
        self.assertEqual(calls, [['uninstall', '--cask', 'block-goose'], ['uninstall', '--formula', 'block-goose-cli']])
        self.assertEqual(events, 3)
        self.assertEqual(len(self.obj.events), events, 'a second run changes nothing')
        self.assertFalse(cli.exists())
        self.assertNotIn('goose', self.obj.receipts.get('clis', {}))
        self.assertTrue(config.exists(), "goose's config stays")

    def test_goose_app_installed_outside_homebrew_is_removed(self):
        system = self.obj.applications / 'Goose.app'
        self.write_app(system, 'com.electron.goose')
        other = self.home / 'Applications/Goose.app'
        self.write_app(other, 'com.example.notgoose')
        with patch.object(self.obj, 'command', side_effect=AssertionError('brew ran')):
            self.obj.retire_goose()
        self.assertFalse(system.exists())
        self.assertTrue(other.exists(), 'an unrelated app with the same name stays')
        self.assertEqual([e['item'] for e in self.obj.events], ['Goose app ' + str(system)])

    def test_tapped_formula_is_tapped_and_installed_without_bottle(self):
        self.obj.args = w.arguments([])
        self.obj.updated = True
        calls = []
        trusted = set()
        def command(argv, **kwargs):
            calls.append([str(a) for a in argv[1:]])
            if argv[1] == 'trust':
                trusted.add(argv[-1])
            elif argv[1] == 'info':
                if argv[-1] not in trusted:
                    raise RuntimeError('brew failed with exit 1')
                return subprocess.CompletedProcess(argv, 0, json.dumps({'formulae': [{'bottle': {}}]}), '')
            elif argv[1] == 'install':
                receipt = self.obj.prefix / 'Cellar/crush/0.98.1/INSTALL_RECEIPT.json'
                receipt.parent.mkdir(parents=True); receipt.write_text('{}')
            return subprocess.CompletedProcess(argv, 0, '', '')
        with patch.object(self.obj, 'command', side_effect=command):
            self.obj.package('charmbracelet/tap/crush')
            self.obj.package('charmbracelet/tap/crush')
        self.assertEqual(calls, [['tap', 'charmbracelet/tap'],
                                 ['trust', '--formula', 'charmbracelet/tap/crush'],
                                 ['info', '--json=v2', '--formula', 'charmbracelet/tap/crush'],
                                 ['install', '--no-ask', '--formula', 'charmbracelet/tap/crush']])
        self.assertEqual(self.obj.events[-1]['status'], 'CURRENT')

    def test_feed_cli_adopts_identical_copy_and_preserves_foreign_one(self):
        self.obj.args = w.arguments([])
        cli, _, fetch, _ = self.feed_fixture('agy')
        self.obj.fetch = fetch
        path = self.home / cli['path']
        path.parent.mkdir(parents=True); path.write_bytes(b'binary')
        with patch.object(self.obj, 'verify_binary'):
            self.obj.feed_cli(cli)
        self.assertEqual(self.obj.events[-1]['status'], 'CURRENT')
        self.obj.receipts = {}
        path.write_bytes(b'mine')
        with patch.object(self.obj, 'verify_binary'), self.assertRaises(w.Deferred):
            self.obj.feed_cli(cli)
        self.assertEqual(path.read_bytes(), b'mine')

    def test_feed_cli_preserves_its_own_in_place_update(self):
        self.obj.args = w.arguments([])
        cli, _, fetch, downloads = self.feed_fixture('agy')
        self.obj.fetch = fetch
        with patch.object(self.obj, 'verify_binary'):
            self.obj.feed_cli(cli)
        path = self.home / cli['path']
        path.write_bytes(b'self-updated')
        reported = {'version': '2.0.21'}
        def command(argv, **kwargs):
            self.assertEqual([str(a) for a in argv], [str(path), '--version'])
            return subprocess.CompletedProcess(argv, 0, 'agy ' + reported['version'] + '\n', '')
        with patch.object(self.obj, 'verify_binary'), patch.object(self.obj, 'command', side_effect=command):
            self.obj.feed_cli(cli)
        self.assertEqual(path.read_bytes(), b'self-updated')
        self.assertEqual(len(downloads), 1, 'a self-updated CLI must not be replaced by the feed build')
        self.assertIn('updated in place', self.obj.events[-1]['detail'])
        reported['version'] = '2.0.19'
        with patch.object(self.obj, 'verify_binary'), patch.object(self.obj, 'command', side_effect=command):
            self.obj.feed_cli(cli)
        self.assertEqual(path.read_bytes(), b'binary', 'an older modified copy must be replaced')

    def test_feed_release_rejects_off_origin_prefix_confusion_and_missing_digest(self):
        cli, feed, fetch, _ = self.feed_fixture('agy', '1.2.14')
        self.obj.fetch = fetch
        self.assertEqual(self.obj.feed_release(cli)[0], '1.2.14')
        def check(change, error):
            broken = dict(feed)
            change(broken)
            self.obj.fetch = lambda *a: json.dumps(broken).encode()
            with self.assertRaises(error):
                self.obj.feed_release(cli)
        check(lambda top: top.update(url='https://downloads.example.invalid/1.2.14' + cli['url_suffix']), RuntimeError)
        check(lambda top: top.update(version='1.2.1'), RuntimeError)
        check(lambda top: top.update(sha512=''), w.Deferred)
        self.obj.fetch = lambda *a: json.dumps([]).encode()
        with self.assertRaisesRegex(RuntimeError, 'Malformed release feed'):
            self.obj.feed_release(cli)

    def test_no_upgrade_feed_cli_does_not_query_or_run(self):
        cli = next(c for c in self.obj.manifest['feed_clis'] if c['command'] == 'agy')
        path = self.home / cli['path']; path.parent.mkdir(parents=True); path.write_text('agy')
        self.obj.fetch = lambda *a: self.fail('network')
        with patch.object(self.obj, 'command', side_effect=AssertionError('ran')):
            self.obj.feed_cli(cli)

    def test_live_log_retains_started_and_failed_actions(self):
        self.obj.live_log = self.home / 'actions.jsonl'
        self.obj.attempt('broken', lambda: (_ for _ in ()).throw(RuntimeError('broken installer')))
        events = [json.loads(line) for line in self.obj.live_log.read_text().splitlines()]
        self.assertEqual([event['status'] for event in events], ['START', 'FAILED'])

    def test_typed_preferences_merge_and_only_write_on_change(self):
        domains = {'test': {'nested': {'user': 1}, 'enabled': False}}
        calls = []
        def command(argv, **kwargs):
            calls.append(argv)
            if argv[1] == 'write':
                domain, key = argv[2:4]
                if argv[4] == '-bool':
                    domains[domain][key] = argv[5] == 'true'
                else:
                    xml = '<?xml version="1.0"?><plist version="1.0">' + argv[4] + '</plist>'
                    domains[domain][key] = plistlib.loads(xml.encode())
            return subprocess.CompletedProcess(argv, 0, '', '')
        self.obj.command = command
        self.obj.preferences = lambda domain: domains[domain].copy()
        current = self.obj.preferences('test')
        self.obj.preference('test', 'nested', {'managed': 2}, current)
        self.obj.preference('test', 'enabled', True, current)
        self.obj.preference('test', 'enabled', True, current)
        self.assertEqual(len(calls), 2)
        self.assertEqual(domains['test']['nested'], {'user': 1, 'managed': 2})

    def test_full_preview_never_writes_executes_package_tools_or_network(self):
        self.obj.args = w.arguments(['--profile', 'full', '--check'])
        self.obj.preview = True
        allowed = {'defaults', 'file', 'xcode-select'}
        def command(argv, **kwargs):
            self.assertFalse(kwargs.get('mutate', False))
            self.assertIn(Path(argv[0]).name, allowed)
            return subprocess.CompletedProcess(argv, 1, '', '')
        self.obj.command = command
        self.obj.fetch = lambda *a: self.fail('preview network')
        before = set(self.home.rglob('*'))
        status = self.obj.run()
        self.assertEqual(status, 2)
        self.assertEqual(set(self.home.rglob('*')), before)
        self.assertFalse(self.obj.state.exists())

    def make_clang(self, root, relative):
        clang = root / relative
        clang.parent.mkdir(parents=True, exist_ok=True)
        clang.write_text('do not execute'); clang.chmod(0o755)
        return clang

    def test_developer_tools_accept_clt_and_xcode_layouts(self):
        clt = self.root / 'CommandLineTools'
        xcode = self.root / 'Applications/Xcode.app/Contents/Developer'
        self.assertIsNone(w.developer_clang(''))
        self.assertIsNone(w.developer_clang(xcode))
        self.assertEqual(w.developer_clang(clt), None)
        self.assertEqual(w.developer_tools_problem('', clt), 'Complete Apple Command Line Tools installation, then rerun')
        # Xcode.app has no usr/bin/clang; only its default toolchain counts.
        (xcode / 'usr/bin').mkdir(parents=True)
        xcode_clang = self.make_clang(xcode, 'Toolchains/XcodeDefault.xctoolchain/usr/bin/clang')
        self.assertEqual(w.developer_clang(xcode), xcode_clang)
        self.assertIsNone(w.developer_tools_problem(str(xcode) + '\n', clt))
        clt_clang = self.make_clang(clt, 'usr/bin/clang')
        self.assertEqual(w.developer_clang(clt), clt_clang)
        self.assertIsNone(w.developer_tools_problem(str(clt), clt))
        # Non-executable or directory "clang" entries are not usable compilers.
        xcode_clang.chmod(0o644)
        self.assertIsNone(w.developer_clang(xcode))
        xcode_clang.unlink(); xcode_clang.mkdir()
        self.assertIsNone(w.developer_clang(xcode))

    def test_developer_tools_diagnose_stale_or_missing_selection(self):
        clt = self.root / 'CommandLineTools'
        self.make_clang(clt, 'usr/bin/clang')
        broken = self.root / 'Applications/Xcode.app/Contents/Developer'
        broken.mkdir(parents=True)
        fix = 'run: sudo xcode-select --switch ' + str(clt)
        for selected, reason in (('', 'is not set'), (str(broken), str(broken) + ' has no clang'),
                                 (str(self.root / 'gone'), str(self.root / 'gone') + ' no longer exists')):
            problem = w.developer_tools_problem(selected, clt)
            self.assertIn(reason, problem)
            self.assertIn(fix, problem)

    def test_run_uses_selected_xcode_and_ignores_failed_xcode_select(self):
        xcode = self.root / 'Applications/Xcode.app/Contents/Developer'
        self.make_clang(xcode, 'Toolchains/XcodeDefault.xctoolchain/usr/bin/clang')
        self.obj.args = w.arguments(['--check'])
        self.obj.preview = True
        outputs = {'returncode': 0, 'stdout': str(xcode) + '\n'}
        def command(argv, **kwargs):
            if Path(argv[0]).name == 'xcode-select':
                return subprocess.CompletedProcess(argv, outputs['returncode'], outputs['stdout'], '')
            return subprocess.CompletedProcess(argv, 1, '', '')
        self.obj.command = command
        self.obj.fetch = lambda *a: self.fail('preview network')
        self.obj.run()
        self.assertFalse([e for e in self.obj.events if 'Apple developer tools' in str(e)])
        # Error text from a failing xcode-select must never be treated as a path.
        self.obj.events = []
        outputs.update(returncode=2, stdout=str(xcode))
        self.obj.run()
        self.assertTrue([e for e in self.obj.events if 'Apple developer tools' in str(e)])
        self.obj.preview = False
        self.obj.args = w.arguments([])
        with self.assertRaises(w.Deferred):
            self.obj.run()

    def test_distro_rust_formula_is_purged_and_cache_pruned(self):
        calls = []
        def command(argv, **kwargs):
            calls.append([str(a) for a in argv])
            if argv[1:3] == ['uninstall', '--formula']:
                self.obj.formula_installed = lambda name: False
            return subprocess.CompletedProcess(argv, 0, '', '')
        self.obj.command = command
        self.obj.formula_installed = lambda name: name == 'rust'
        self.obj.preview = True
        self.obj.purge_distro_rust()
        self.obj.brew_cleanup()
        self.assertEqual(calls, [])
        self.assertEqual(self.obj.events[-1]['status'], 'DRIFT')
        self.obj.preview = False
        self.obj.updated = True
        self.obj.purge_distro_rust()
        self.obj.brew_cleanup()
        self.assertEqual([c[1:] for c in calls], [['uninstall', '--formula', 'rust'], ['cleanup', '--prune=all']])
        self.assertEqual(self.obj.events[-1]['status'], 'CHANGED')

    def test_data_report_is_informational_and_uses_no_writes(self):
        before = set(self.home.rglob('*'))
        self.obj.game_report()
        self.assertEqual(set(self.home.rglob('*')), before)
        self.assertEqual(self.obj.events, [])

    def test_yamagi_data_root_respects_legacy_and_xdg(self):
        self.assertEqual(w.yamagi_data_root(self.home, {}), self.home / '.local/share/YamagiQ2')
        custom = self.home / 'custom data'
        self.assertEqual(w.yamagi_data_root(self.home, {'XDG_DATA_HOME': str(custom)}), custom / 'YamagiQ2')
        legacy = self.home / '.yq2'; legacy.mkdir()
        self.assertEqual(w.yamagi_data_root(self.home, {'XDG_DATA_HOME': str(custom)}), legacy)

    def test_profiles_and_fork_source(self):
        self.assertIn('go', self.obj.manifest['formulae']['core'])
        self.assertIn('wget', self.obj.manifest['formulae']['core'])
        self.assertNotIn('openjdk', self.obj.manifest['formulae']['core'])
        core = self.obj.selected_apps()
        self.assertFalse(any(a.get('repo', '').startswith('jorio') for a in core))
        self.obj.args.profile = 'full'
        fork = next(a for a in self.obj.selected_apps() if a['id'] == 'io.jor.cromagrally')
        self.assertEqual(fork['repo'], 'jm2/CroMagRally')
        self.assertEqual(len(fork['sha256']), 64)
        self.assertFalse(any('strict_source' in a for a in self.obj.manifest['apps']))
        # The engines crossdock carries that publish Mac builds are full-profile games.
        games = {a['name']: a for a in self.obj.selected_apps() if a.get('game')}
        for name in ('openQ4', 'openETQW', 'Quake3e', 'RBDOOM-3-BFG', 'dhewm3', 'yquake2', 'Prey2006'):
            self.assertEqual(len(games[name]['sha256']), 64, name)
        self.assertNotIn('ioquake3', games)
        # Switchworks is core on Linux and macOS, with its node CLI on PATH.
        self.obj.args.profile = 'core'
        switchworks = next(a for a in self.obj.selected_apps() if a['name'] == 'Switchworks')
        self.assertEqual(switchworks['cli'], {'swk': 'Contents/MacOS/swk'})
        self.assertFalse(any('mas' == n for values in self.obj.manifest['formulae'].values() for n in values))

    def test_checksum_failure_precedes_install_and_mount_always_detaches(self):
        artifact = self.home / 'artifact'
        self.obj.fetch = lambda url, destination: Path(destination).write_bytes(b'wrong')
        with self.assertRaises(RuntimeError):
            self.obj.download_verified('https://example.invalid/release', '0' * 64, artifact)
        calls = []
        def command(argv, **kwargs):
            calls.append(argv)
            data = {'system-entities': [{'mount-point': str(self.root / 'mount')}]}
            return subprocess.CompletedProcess(argv, 0, plistlib.dumps(data).decode(), '')
        self.obj.command = command
        with self.assertRaises(RuntimeError):
            with self.obj.mounted(artifact):
                raise RuntimeError('validation failed')
        self.assertEqual([args[1] for args in calls], ['attach', 'detach'])

    def test_unverified_cromag_is_never_adopted_by_bundle_id_alone(self):
        app = next(a for a in self.obj.manifest['apps'] if a['id'] == 'io.jor.cromagrally')
        self.obj.args = w.arguments([])
        self.obj.preview = True
        self.obj.direct_app(app, {'path': self.home / 'Cro-Mag Rally.app', 'info': {'CFBundleExecutable': 'CroMagRally'}})
        self.assertEqual(self.obj.events[-1]['status'], 'DRIFT')
        self.assertIn('replace with jm2/CroMagRally ' + app['tag'], self.obj.events[-1]['detail'])
        self.assertNotIn('apps', self.obj.receipts)

    def test_pinned_game_installs_converges_and_replaces_older_copies(self):
        # openETQW ships a .tar.gz holding openETQW.app in one top-level folder.
        app = dict(next(a for a in self.obj.manifest['apps'] if a['name'] == 'openETQW'))
        self.assertTrue(app['asset'].endswith('.tar.gz'))
        build = self.root / 'build'
        def tarball(payload, resources=None):
            bundle = build / 'openetqw-macos-arm64/openETQW.app'
            if build.exists():
                w.shutil.rmtree(build)
            (bundle / 'Contents/MacOS').mkdir(parents=True)
            (bundle / 'Contents/Resources').mkdir()
            (bundle / 'Contents/MacOS/openETQW-client_arm64').write_text(payload)
            (bundle / 'Contents/Resources/engine').write_text(resources or payload)
            with (bundle / 'Contents/Info.plist').open('wb') as stream:
                plistlib.dump({'CFBundleIdentifier': app['id'], 'CFBundleExecutable': 'openETQW-client_arm64'}, stream)
            archive = self.root / (payload + '.tar.gz')
            with w.tarfile.open(archive, 'w:gz') as out:
                out.add(build / 'openetqw-macos-arm64', arcname='openetqw-macos-arm64')
            return archive
        calls = []
        def command(argv, **kwargs):
            name = Path(str(argv[0])).name
            calls.append(name)
            if name == 'tar':
                with w.tarfile.open(argv[2]) as contents:
                    safe = {'filter': 'data'} if hasattr(w.tarfile, 'data_filter') else {}
                    contents.extractall(argv[4], **safe)
            elif name == 'ditto':
                w.shutil.copytree(argv[1], argv[2])
            elif name == 'mv':
                w.shutil.move(str(argv[-2]), str(argv[-1]))
            elif name == 'rm':
                w.shutil.rmtree(argv[-1])
            return subprocess.CompletedProcess(argv, 0, '', '')
        self.obj.applications.mkdir(parents=True, exist_ok=True)
        self.obj.args = w.arguments(['--profile', 'full'])
        installed = self.obj.applications / 'openETQW.app'
        executable = installed / 'Contents/MacOS/openETQW-client_arm64'
        current = {'path': installed, 'info': {'CFBundleExecutable': 'openETQW-client_arm64'}}
        def run(payload, current, resources=None):
            archive = tarball(payload, resources)
            def download(url, checksum, target):
                self.assertTrue(url.endswith('/jm2/openETQW/releases/download/' + app['tag'] + '/' + app['asset']), url)
                w.shutil.copy(archive, target)
                return checksum
            calls.clear()
            with patch.object(self.obj, 'download_verified', side_effect=download), \
                    patch.object(self.obj, 'validate_app', return_value={'CFBundleExecutable': 'openETQW-client_arm64'}), \
                    patch.object(self.obj, 'scan_apps', return_value=[]), \
                    patch.object(self.obj, 'command', side_effect=command):
                self.obj.direct_app(app, current)
        # Missing: installed from the pinned archive.
        run('v0.1.1', None)
        self.assertEqual(executable.read_text(), 'v0.1.1')
        self.assertEqual(self.obj.events[-1]['status'], 'CHANGED')
        receipt = self.obj.receipts['apps'][app['id']]
        self.assertEqual((receipt['tag'], receipt['sha256'], receipt['path']), (app['tag'], app['sha256'], str(installed)))
        # Converged: nothing is downloaded.
        with patch.object(self.obj, 'download_verified', side_effect=AssertionError('no download')):
            self.obj.direct_app(app, current)
        self.assertEqual(self.obj.events[-1]['status'], 'CURRENT')
        # A new reviewed pin replaces the copy this tool installed, in place.
        app.update(tag='v0.1.2', asset='openetqw-0.1.2-macos-arm64-unsigned.tar.gz', sha256='c' * 64)
        run('v0.1.2', current)
        self.assertEqual(executable.read_text(), 'v0.1.2')
        self.assertEqual(self.obj.events[-1]['detail'], 'updated to jm2/openETQW v0.1.2')
        self.assertEqual(sorted(p.name for p in self.obj.applications.iterdir()), ['openETQW.app'])
        # An identical copy installed some other way is adopted without copying.
        del self.obj.receipts['apps'][app['id']]
        run('v0.1.2', current)
        self.assertEqual(self.obj.events[-1]['status'], 'CURRENT')
        self.assertIn('adopted', self.obj.events[-1]['detail'])
        self.assertNotIn('ditto', calls)
        self.assertEqual(self.obj.receipts['apps'][app['id']]['sha256'], 'c' * 64)
        # An older copy installed some other way is replaced.
        del self.obj.receipts['apps'][app['id']]
        executable.write_text('v0.0.9')
        run('v0.1.2', current)
        self.assertEqual(executable.read_text(), 'v0.1.2')
        self.assertEqual(self.obj.events[-1]['status'], 'CHANGED')
        # A launcher stub can be identical across releases (Balun's bash
        # launcher is): an older bundle with the same main executable is still
        # replaced, never adopted.
        del self.obj.receipts['apps'][app['id']]
        engine = installed / 'Contents/Resources/engine'
        engine.write_text('v0.0.9')
        run('v0.1.2', current, resources='v0.1.2')
        self.assertEqual(self.obj.events[-1]['status'], 'CHANGED')
        self.assertEqual(engine.read_text(), 'v0.1.2')
        # A receipt from before bundle stamps (executable only) is rechecked.
        self.obj.receipts['apps'][app['id']].pop('bundle_stamp')
        run('v0.1.2', current)
        self.assertIn('adopted', self.obj.events[-1]['detail'])
        self.assertIn('bundle_stamp', self.obj.receipts['apps'][app['id']])
        # The stamp notices any later change to the bundle.
        os.utime(engine, ns=(1, 1))
        run('v0.1.2', current)
        self.assertIn('adopted', self.obj.events[-1]['detail'])
        # --no-upgrade keeps any installed copy and never downloads.
        executable.write_text('v0.0.9')
        self.obj.args = w.arguments(['--profile', 'full', '--no-upgrade'])
        with patch.object(self.obj, 'download_verified', side_effect=AssertionError('no download')):
            self.obj.direct_app(app, current)
        self.assertEqual(self.obj.events[-1]['detail'], 'kept at its current release (--no-upgrade)')
        # Preview compares receipts offline.
        self.obj.args = w.arguments(['--profile', 'full'])
        self.obj.preview = True
        self.obj.direct_app(app, current)
        self.assertEqual(self.obj.events[-1]['status'], 'DRIFT')

    def test_tar_release_rejects_links_and_escapes(self):
        archive = self.root / 'bad.tar.gz'
        link = self.root / 'link'
        link.symlink_to('/etc')
        with w.tarfile.open(archive, 'w:gz') as out:
            out.add(link, arcname='x/openETQW.app')
        with patch.object(self.obj, 'command', side_effect=AssertionError('never extracted')), \
                self.assertRaises(RuntimeError):
            self.obj.extract_checked(archive, self.root)

    def test_bundled_cli_of_a_github_release_links_only_the_verified_copy(self):
        app = next(a for a in self.obj.manifest['apps'] if a['name'] == 'Switchworks')
        bundle = self.obj.applications / 'Switchworks.app'
        self.write_app(bundle, app['id'])
        (bundle / 'Contents/MacOS').mkdir()
        swk = bundle / 'Contents/MacOS/swk'
        swk.write_text('#!/bin/sh\n'); swk.chmod(0o755)
        self.obj.apps = self.obj.scan_apps()
        # Only this test's directories are searched: a real swk on the
        # runner's PATH must not count as another owner.
        self.obj.env['PATH'] = os.pathsep.join([str(self.obj.prefix / 'bin'), str(self.home / '.local/bin')])
        # --no-upgrade keeps an unverified copy, so its command is not linked.
        self.obj.attempt('Switchworks', self.obj.application, app)
        self.assertEqual(self.obj.events[-1]['status'], 'MANUAL')
        self.assertFalse((self.home / '.local/bin/swk').exists())
        self.obj.receipts['apps'] = {app['id']: {'path': str(bundle)}}
        # Another swk on PATH is left to its owner.
        other = self.obj.prefix / 'bin/swk'
        other.parent.mkdir(parents=True); other.write_text('#!/bin/sh\n'); other.chmod(0o755)
        self.obj.attempt('Switchworks', self.obj.application, app)
        self.assertEqual(self.obj.events[-1]['status'], 'MANUAL')
        self.assertFalse((self.home / '.local/bin/swk').exists())
        other.unlink()
        self.obj.application(app)
        self.assertEqual(os.readlink(self.home / '.local/bin/swk'), str(swk))

    def test_android_stable_selection_and_one_root(self):
        # `android sdk list --all` rows: installed packages (with "->" updates)
        # and the stable repository listing; previews, extensions and system
        # images never count.
        listing = """Installed packages:
  cmdline-tools/latest    19.0                   Android SDK Command-line Tools (latest)
  platforms/android-35    3          ->  4       Android SDK Platform 35

Available packages:
  platforms/android-36    1                      Android SDK Platform 36
  platforms/android-37-ext1 1                    Android SDK Platform 37 Extension 1
  platforms/android-Z     1                      Android SDK Platform Z Preview
  build-tools/36.0.0      36.0.0                 Android SDK Build-Tools 36
  build-tools/36.1.0      36.1.0                 Android SDK Build-Tools 36.1
  build-tools/37.0.0-rc1  37.0.0 rc1             Android SDK Build-Tools 37-rc1
  ndk/29.0.1              29.0.1                 NDK (Side by side) 29.0.1
  ndk/30.0.2              30.0.2                 NDK (Side by side) 30.0.2
  system-images/android-99/google_apis/arm64-v8a 1  ignored
"""
        self.assertEqual(w.sdk_versions(listing), ['platforms/android-36', 'build-tools/36.1.0', 'ndk/30.0.2'])
        # The semicolon form is accepted for compatibility.
        self.assertEqual(w.sdk_versions('platforms;android-36 1\nbuild-tools;36.0.0 1\nndk;29.0.1 1\n'),
                         ['platforms/android-36', 'build-tools/36.0.0', 'ndk/29.0.1'])
        self.assertEqual(w.sdk_package('ndk;29.0.1'), 'ndk/29.0.1')
        with self.assertRaises(w.Deferred):
            w.sdk_versions('  platforms/android-35    1   Android SDK Platform 35')
        with patch.dict(os.environ, {'ANDROID_HOME': str(self.home / 'sdk'), 'ANDROID_SDK_ROOT': str(self.home / 'different')}):
            with self.assertRaises(w.Deferred):
                self.obj.sdk_root()
        root = self.home / 'sdk'
        for name in ['platforms/android-33', 'platforms/android-35', 'build-tools/35.0.0', 'build-tools/36.0.0-rc1', 'ndk/27.0.1']:
            path = root / name / 'source.properties'
            path.parent.mkdir(parents=True); path.write_text('Pkg.Revision=1')
        self.assertEqual(w.installed_sdk_versions(root), {'platforms': 'platforms/android-35', 'build-tools': 'build-tools/35.0.0', 'ndk': 'ndk/27.0.1'})

    def test_android_cli_replaces_deprecated_sdkmanager(self):
        root = self.home / 'sdk'
        packages = ['platforms/android-36', 'build-tools/36.0.0', 'ndk/29.0.1']
        (root / 'platform-tools').mkdir(parents=True)
        (root / 'platform-tools/adb').touch()
        jdk = self.obj.prefix / 'opt/openjdk/libexec/openjdk.jdk/Contents/Home'
        studio = self.obj.applications / 'Android Studio.app'
        for path in [jdk / 'bin/java', studio / 'Contents/jbr/Contents/Home/bin/java']:
            path.parent.mkdir(parents=True); path.touch()
        cli = self.obj.prefix / 'share/android-commandlinetools/cmdline-tools/latest/bin/android'
        cli.parent.mkdir(parents=True, exist_ok=True); cli.touch(); cli.chmod(0o755)
        self.obj.apps = [{'id': 'com.google.android.studio', 'path': studio}]
        self.obj.args.no_upgrade = False
        calls, links = [], []
        def command(argv, **kwargs):
            calls.append(([str(a) for a in argv], kwargs.get('env', {}).get('JAVA_HOME')))
            if argv[-2:] == ['list', '--all']:
                return subprocess.CompletedProcess(argv, 0, '\n'.join('  %s  1  pkg' % name for name in packages), '')
            if 'install' in argv:
                for name in argv[argv.index('install') + 1:]:
                    if name != 'platform-tools':
                        (root / name).mkdir(parents=True, exist_ok=True); (root / name / 'source.properties').touch()
            return subprocess.CompletedProcess(argv, 0, '', '')
        installed = []
        with patch.object(self.obj, 'sdk_root', return_value=root), \
                patch.object(self.obj, 'package', side_effect=lambda name, kind='formula', present=True: installed.append((name, kind, present))), \
                patch.object(self.obj, 'link', side_effect=lambda link, target: links.append((link, target))), \
                patch.object(self.obj, 'command', side_effect=command):
            self.obj.android()
        # The command-line tools' launcher is the CLI; no separate cask claims bin/android.
        self.assertEqual(installed, [('android-commandlinetools', 'cask', True)])
        argvs = [argv for argv, _ in calls]
        self.assertEqual(argvs[0], [str(cli), 'update'])
        sdk = [str(cli), '--sdk=' + str(root), 'sdk']
        self.assertEqual(argvs[1:], [sdk + ['list', '--all'], sdk + ['install'] + packages, sdk + ['install', 'platform-tools']])
        self.assertFalse(any('sdkmanager' in part or '--licenses' in part for argv in argvs for part in argv))
        # The standalone JDK wins over an unlaunched Studio runtime.
        self.assertTrue(all(java == str(jdk) for argv, java in calls[1:]))
        self.assertIn((root / 'ndk/current', root / 'ndk/29.0.1'), links)
        self.assertEqual(self.obj.receipts['android']['packages'], packages)

        # A converged -NoUpgrade run reuses the receipt (old semicolon names
        # too), installs nothing and does not update the CLI.
        calls.clear()
        self.obj.args.no_upgrade = True
        self.obj.receipts['android'] = {'root': str(root), 'packages': [name.replace('/', ';') for name in packages]}
        with patch.object(self.obj, 'sdk_root', return_value=root), patch.object(self.obj, 'package'), \
                patch.object(self.obj, 'link'), patch.object(self.obj, 'command', side_effect=command):
            self.obj.android()
        self.assertEqual(calls, [])

    def test_separate_android_cli_cask_is_retired_and_launcher_relinked(self):
        self.obj.args.no_upgrade = True
        for cask in ('android-cli', 'android-commandlinetools'):
            (self.obj.prefix / 'Caskroom' / cask / '.metadata').mkdir(parents=True)
        cli = self.obj.prefix / 'share/android-commandlinetools/cmdline-tools/latest/bin/android'
        cli.parent.mkdir(parents=True); cli.touch(); cli.chmod(0o755)
        calls, installed = [], []
        def command(argv, **kwargs):
            calls.append([str(a) for a in argv[1:]])
            w.shutil.rmtree(self.obj.prefix / 'Caskroom/android-cli')
            return subprocess.CompletedProcess(argv, 0, '', '')
        with patch.object(self.obj, 'command', side_effect=command), \
                patch.object(self.obj, 'package', side_effect=lambda name, kind='formula', present=True: installed.append((name, present))):
            self.assertTrue(self.obj.retire_android_cli_cask())
            self.assertEqual(self.obj.android_cli(cli.parent.parent), cli)
        self.assertEqual(calls, [['uninstall', '--cask', 'android-cli']])
        self.assertFalse(self.obj.retire_android_cli_cask(), 'a second run has nothing to retire')
        self.obj.preview = True
        (self.obj.prefix / 'Caskroom/android-cli/.metadata').mkdir(parents=True)
        self.assertFalse(self.obj.retire_android_cli_cask())
        self.assertEqual(self.obj.events[-1]['status'], 'DRIFT')

    def test_tapped_cask_is_tapped_and_found_by_short_name(self):
        self.obj.updated = True
        self.obj.outdated = set()
        calls = []
        trusted = set()
        def command(argv, **kwargs):
            calls.append([str(a) for a in argv][1:])
            if argv[1] == 'trust':
                trusted.add(argv[-1])
            elif argv[1] == 'info':
                if argv[-1] not in trusted:
                    raise RuntimeError('brew failed with exit 1')
                return subprocess.CompletedProcess(argv, 0, json.dumps({'casks': [{}]}), '')
            elif argv[1] == 'install':
                (self.obj.prefix / 'Caskroom/android-cli/.metadata').mkdir(parents=True)
            return subprocess.CompletedProcess(argv, 0, '', '')
        with patch.object(self.obj, 'command', side_effect=command):
            self.obj.package('android/tap/android-cli', 'cask')
            self.assertEqual(calls[:2], [['tap', 'android/tap'],
                                         ['trust', '--cask', 'android/tap/android-cli']])
            self.assertEqual(calls[-1], ['install', '--no-ask', '--cask', 'android/tap/android-cli'])
            calls.clear()
            self.obj.package('android/tap/android-cli', 'cask')
        self.assertEqual(calls, [])
        self.assertEqual(self.obj.events[-1]['status'], 'CURRENT')

    def test_sharing_service_detection_formats(self):
        formats = {
            'macos_26': '"com.openssh.sshd" => false\n"com.apple.screensharing" => false',
            'macos_27': '"com.openssh.sshd" => enabled\n"com.apple.screensharing" => enabled',
        }
        for name, disabled_output in formats.items():
            # Preview mode recognizes service as enabled without DRIFT
            self.obj.preview = True
            self.obj.events = []
            def command_preview(argv, **kwargs):
                cmd = ' '.join(str(a) for a in argv)
                if 'id -un' in cmd:
                    return subprocess.CompletedProcess(argv, 0, 'tester\n', '')
                if 'launchctl print-disabled system' in cmd:
                    return subprocess.CompletedProcess(argv, 0, disabled_output, '')
                if 'dseditgroup -o checkmember' in cmd:
                    return subprocess.CompletedProcess(argv, 0, 'yes\n', '')
                raise AssertionError(f'Unexpected command in preview ({name}): {cmd}')
            self.obj.command = command_preview
            self.obj.sharing()
            preview_statuses = {e['item']: e['status'] for e in self.obj.events}
            self.assertEqual(preview_statuses.get('com.openssh.sshd'), 'CURRENT')
            self.assertEqual(preview_statuses.get('com.apple.screensharing'), 'CURRENT')
            self.assertFalse(any(e['status'] == 'DRIFT' for e in self.obj.events), f'False DRIFT emitted in {name}')

            # Apply mode recognizes service as enabled without mutating or raising Deferred
            self.obj.preview = False
            self.obj.events = []
            def command_apply(argv, **kwargs):
                self.assertFalse(kwargs.get('mutate', False), f'Mutating command called when service already enabled ({name}): {argv}')
                cmd = ' '.join(str(a) for a in argv)
                if 'id -un' in cmd:
                    return subprocess.CompletedProcess(argv, 0, 'tester\n', '')
                if 'launchctl print-disabled system' in cmd:
                    return subprocess.CompletedProcess(argv, 0, disabled_output, '')
                if 'dseditgroup -o checkmember' in cmd:
                    return subprocess.CompletedProcess(argv, 0, 'yes\n', '')
                raise AssertionError(f'Unexpected command in apply ({name}): {cmd}')
            self.obj.command = command_apply
            self.obj.sharing()
            apply_statuses = {e['item']: e['status'] for e in self.obj.events}
            self.assertEqual(apply_statuses.get('com.openssh.sshd'), 'CURRENT')
            self.assertEqual(apply_statuses.get('com.apple.screensharing'), 'CURRENT')
            self.assertFalse(any(e['status'] == 'DRIFT' for e in self.obj.events), f'False DRIFT emitted in {name}')

        # Disabled service format emits DRIFT in preview
        self.obj.preview = True
        self.obj.events = []
        def command_disabled(argv, **kwargs):
            cmd = ' '.join(str(a) for a in argv)
            if 'id -un' in cmd:
                return subprocess.CompletedProcess(argv, 0, 'tester\n', '')
            if 'launchctl print-disabled system' in cmd:
                return subprocess.CompletedProcess(argv, 0, '"com.openssh.sshd" => true\n"com.apple.screensharing" => true', '')
            if 'dseditgroup -o checkmember' in cmd:
                return subprocess.CompletedProcess(argv, 0, 'yes\n', '')
            raise AssertionError(f'Unexpected command in preview: {cmd}')
        self.obj.command = command_disabled
        self.obj.sharing()
        disabled_statuses = {e['item']: e['status'] for e in self.obj.events}
        self.assertEqual(disabled_statuses.get('com.openssh.sshd'), 'DRIFT')
        self.assertEqual(disabled_statuses.get('com.apple.screensharing'), 'DRIFT')

    def test_preferences_accept_cfnumber_floats_and_replace_cf_equal_booleans(self):
        domains = {
            '.GlobalPreferences': {'InitialKeyRepeat': 15.0},
            'com.apple.dock': {'tilesize': 64.0},
            'com.apple.finder': {'ShowPathbar': 1},
        }
        calls = []

        def parse_written(tail):
            if tail[0] == '-bool':
                return tail[1] == 'true'
            if tail[0] == '-int':
                return int(tail[1])
            if tail[0] == '-float':
                return float(tail[1])
            if tail[0] == '-string':
                return tail[1]
            xml = '<?xml version="1.0"?><plist version="1.0">' + tail[0] + '</plist>'
            return plistlib.loads(xml.encode())

        def command(argv, **kwargs):
            calls.append(argv)
            action, domain, key = argv[1], argv[2], argv[3]
            if action == 'delete':
                domains[domain].pop(key, None)
            elif action == 'write':
                parsed = parse_written(argv[4:])
                # Simulate cfprefsd dropping writes where CFEqual(old, new) is true.
                if key not in domains[domain] or not w.cf_equal(domains[domain][key], parsed):
                    domains[domain][key] = parsed
            return subprocess.CompletedProcess(argv, 0, '', '')

        self.obj.command = command
        self.obj.preferences = lambda domain: domains[domain].copy()

        # Float 15.0 satisfies desired int 15 without drift or defaults calls.
        self.obj.preview = True
        self.assertFalse(self.obj.preference('.GlobalPreferences', 'InitialKeyRepeat', 15, domains['.GlobalPreferences'].copy()))
        self.assertEqual(self.obj.events, [])
        self.obj.preview = False
        self.assertFalse(self.obj.preference('.GlobalPreferences', 'InitialKeyRepeat', 15, domains['.GlobalPreferences'].copy()))
        self.assertEqual(calls, [])

        # Numeric mismatch (64.0 vs 128) writes -int 128 directly without delete,
        # and accepts 128.0 on readback while rejecting an unchanged 64.0.
        self.assertTrue(self.obj.preference('com.apple.dock', 'tilesize', 128, domains['com.apple.dock'].copy()))
        self.assertEqual(calls, [['/usr/bin/defaults', 'write', 'com.apple.dock', 'tilesize', '-int', '128']])
        self.assertEqual(domains['com.apple.dock']['tilesize'], 128)
        calls.clear()
        domains['com.apple.dock']['tilesize'] = 64.0
        self.obj.preferences = lambda domain: {'tilesize': 128.0} if domain == 'com.apple.dock' else domains[domain].copy()
        self.assertTrue(self.obj.preference('com.apple.dock', 'tilesize', 128, {'tilesize': 64.0}))
        self.obj.preferences = lambda domain: {'tilesize': 64.0} if domain == 'com.apple.dock' else domains[domain].copy()
        with self.assertRaisesRegex(RuntimeError, 'Preference verification failed: com.apple.dock tilesize'):
            self.obj.preference('com.apple.dock', 'tilesize', 128, {'tilesize': 64.0})

        # Int 1 vs bool True: preview detects drift, apply deletes before writing -bool true.
        self.obj.preferences = lambda domain: domains[domain].copy()
        calls.clear()
        self.obj.events = []
        self.obj.preview = True
        self.assertTrue(self.obj.preference('com.apple.finder', 'ShowPathbar', True, domains['com.apple.finder'].copy()))
        self.assertEqual(self.obj.events[-1]['status'], 'DRIFT')
        self.assertEqual(calls, [])
        self.obj.preview = False
        self.assertTrue(self.obj.preference('com.apple.finder', 'ShowPathbar', True, domains['com.apple.finder'].copy()))
        self.assertEqual(calls, [
            ['/usr/bin/defaults', 'delete', 'com.apple.finder', 'ShowPathbar'],
            ['/usr/bin/defaults', 'write', 'com.apple.finder', 'ShowPathbar', '-bool', 'true'],
        ])
        self.assertIs(domains['com.apple.finder']['ShowPathbar'], True)

    def test_read_plist_handles_apple_xml_comments_and_corrupt_xml(self):
        broken = self.obj.applications / 'Broken.app/Contents/Info.plist'
        broken.parent.mkdir(parents=True)
        broken.write_text('<?xml version="1.0"?><plist><broken>')
        commented = self.obj.applications / 'Commented.app/Contents/Info.plist'
        commented.parent.mkdir(parents=True)
        commented.write_text(
            '<?xml version="1.0" encoding="UTF-8"?>\n'
            '<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">\n'
            '<plist version="1.0">\n'
            '<dict>\n'
            '  <!-- flag --swk example -->\n'
            '  <key>CFBundleIdentifier</key><string>io.example.Commented</string>\n'
            '</dict>\n'
            '</plist>\n'
        )
        with self.assertRaises(plistlib.InvalidFileException):
            w.read_plist(broken)
        apps = self.obj.scan_apps()
        ids = {app['id'] for app in apps}
        self.assertNotIn('io.example.Broken', ids)
        if Path('/usr/bin/plutil').is_file():
            self.assertIn('io.example.Commented', ids)

    def test_prepare_brew_trusts_existing_vendor_taps_and_tolerates_pre_v7_brew(self):
        self.obj.args = w.arguments(['--profile', 'full'])
        self.obj.brew.parent.mkdir(parents=True, exist_ok=True)
        self.obj.brew.write_text('#!/bin/sh\n')
        (self.obj.prefix / 'Library/Taps/charmbracelet/homebrew-tap').mkdir(parents=True)
        (self.obj.prefix / 'Library/Taps/android/homebrew-tap').mkdir(parents=True)
        calls = []
        def command(argv, **kwargs):
            args = [str(a) for a in argv[1:]]
            calls.append(args)
            if args[:2] == ['info', '--json=v2']:
                return subprocess.CompletedProcess(argv, 0, '{}', '')
            if args[:2] == ['outdated', '--json=v2']:
                return subprocess.CompletedProcess(argv, 0, json.dumps({'formulae': [], 'casks': []}), '')
            return subprocess.CompletedProcess(argv, 0, '', '')
        with patch.object(self.obj, 'command', side_effect=command):
            self.obj.prepare_brew()
        update_idx = calls.index(['update'])
        crush_idx = calls.index(['trust', '--formula', 'charmbracelet/tap/crush'])
        outdated_idx = calls.index(['outdated', '--json=v2'])
        self.assertLess(update_idx, crush_idx)
        self.assertLess(crush_idx, outdated_idx)
        self.assertNotIn(['trust', '--cask', 'android/tap/android-cli'], calls)

        with patch.object(self.obj, 'command',
                          return_value=subprocess.CompletedProcess(['brew'], 1, '', 'Error: Unknown command: brew trust\n')):
            self.obj.trust_package('charmbracelet/tap/crush', 'formula')
        with patch.object(self.obj, 'command',
                          return_value=subprocess.CompletedProcess(['brew'], 1, '', 'Error: invalid trust target\n')):
            with self.assertRaisesRegex(RuntimeError, 'brew failed with exit 1'):
                self.obj.trust_package('charmbracelet/tap/crush', 'formula')

    def test_cask_with_missing_app_bundle_reports_drift_and_reinstalls(self):
        app = next(a for a in self.obj.manifest['apps'] if a['name'] == 'Wireshark')
        (self.obj.prefix / 'Caskroom/wireshark-app/.metadata').mkdir(parents=True)
        self.obj.apps = []
        self.obj.updated = True
        self.obj.outdated = set()
        self.obj.preview = True
        with patch.object(self.obj, 'command', side_effect=AssertionError('preview ran')):
            self.obj.application(app)
        self.assertEqual([(e['status'], e['item']) for e in self.obj.events], [('DRIFT', 'cask wireshark-app')])

        self.obj.preview = False
        self.obj.events = []
        calls = []
        def command(argv, **kwargs):
            if Path(argv[0]).name == 'file':
                return subprocess.CompletedProcess(argv, 0, 'Mach-O 64-bit executable arm64\n', '')
            args = [str(a) for a in argv[1:]]
            calls.append(args)
            if args[:2] == ['info', '--json=v2']:
                return subprocess.CompletedProcess(argv, 0, json.dumps({'casks': [{'auto_updates': True}]}), '')
            if args[0] == 'reinstall':
                bundle = self.obj.applications / 'Wireshark.app'
                self.write_app(bundle, 'org.wireshark.Wireshark')
                exe = bundle / 'Contents/MacOS/Wireshark'
                exe.parent.mkdir(parents=True)
                exe.write_text('#!/bin/sh\n'); exe.chmod(0o755)
                with (bundle / 'Contents/Info.plist').open('wb') as stream:
                    plistlib.dump({'CFBundleIdentifier': 'org.wireshark.Wireshark',
                                   'CFBundleExecutable': 'Wireshark',
                                   'CFBundleShortVersionString': '4.6.9'}, stream)
            return subprocess.CompletedProcess(argv, 0, '', '')
        with patch.object(self.obj, 'command', side_effect=command):
            self.obj.application(app)
            self.assertEqual(calls, [
                ['info', '--json=v2', '--cask', 'wireshark-app'],
                ['reinstall', '--no-ask', '--cask', 'wireshark-app'],
            ])
            calls.clear()
            self.obj.application(app)
        self.assertEqual(calls, [])
        self.assertEqual(self.obj.events[-1]['status'], 'CURRENT')

    def test_tributary_bundle_id_and_alternative_app_identities(self):
        app = next(a for a in self.obj.manifest['apps'] if a['name'] == 'Tributary')
        self.assertEqual(app['id'], 'io.github.jm2.tributary')
        self.assertIn('io.github.tributary.Tributary', app.get('alternatives', []))

        legacy_path = self.obj.applications / 'Tributary.app'
        exe = legacy_path / 'Contents/MacOS/Tributary'
        exe.parent.mkdir(parents=True)
        exe.write_text('#!/bin/sh\n'); exe.chmod(0o755)
        with (legacy_path / 'Contents/Info.plist').open('wb') as stream:
            plistlib.dump({'CFBundleIdentifier': 'io.github.tributary.Tributary',
                           'CFBundleExecutable': 'Tributary',
                           'CFBundleShortVersionString': '0.6.2'}, stream)
        self.obj.apps = self.obj.scan_apps()
        found = self.obj.app_for(app)
        self.assertIsNotNone(found)
        self.assertEqual(found['id'], 'io.github.tributary.Tributary')
        with patch.object(self.obj, 'command', return_value=subprocess.CompletedProcess(['file'], 0, 'Mach-O 64-bit executable arm64\n', '')):
            self.obj.validate_app(legacy_path, app)

        # Unrelated bundle ID is still rejected.
        with (legacy_path / 'Contents/Info.plist').open('wb') as stream:
            plistlib.dump({'CFBundleIdentifier': 'io.example.Unrelated',
                           'CFBundleExecutable': 'Tributary'}, stream)
        with self.assertRaisesRegex(RuntimeError, 'Unexpected bundle identity for Tributary'):
            self.obj.validate_app(legacy_path, app)

        # direct_app DMG scan and desktop Dock ordering honor both primary id and alternatives.
        self.obj.apps = [{'id': 'io.github.tributary.Tributary', 'path': legacy_path, 'store': False}]
        dock = []
        dmg_mount = self.root / 'mount'
        bundled = dmg_mount / 'Tributary.app'
        (bundled / 'Contents/MacOS').mkdir(parents=True)
        (bundled / 'Contents/MacOS/Tributary').write_text('#!/bin/sh\n')
        (bundled / 'Contents/MacOS/Tributary').chmod(0o755)
        with (bundled / 'Contents/Info.plist').open('wb') as stream:
            plistlib.dump({'CFBundleIdentifier': 'io.github.jm2.tributary',
                           'CFBundleExecutable': 'Tributary'}, stream)
        @contextlib.contextmanager
        def fake_mounted(_):
            yield dmg_mount
        self.obj.args = w.arguments(['--no-upgrade'])
        self.obj.fetch = lambda url, dest: Path(dest).write_bytes(b'dmg')
        self.obj.applications = self.root / 'FreshApps'
        self.obj.applications.mkdir()
        (self.obj.applications / '.lan-ipxe-fake').mkdir(exist_ok=True)
        with patch.object(self.obj, 'download_verified', return_value='sha'), \
                patch.object(self.obj, 'mounted', side_effect=fake_mounted), \
                patch.object(self.obj, 'validate_app', return_value={'CFBundleExecutable': 'Tributary'}), \
                patch.object(self.obj, 'command', side_effect=lambda argv, **kw: (
                    w.shutil.copytree(bundled, Path(argv[2])) if Path(argv[0]).name == 'ditto'
                    else w.shutil.move(str(argv[2]), str(argv[3])) if Path(argv[0]).name == 'mv'
                    else None) or subprocess.CompletedProcess(argv, 0, '', '')):
            self.obj.direct_app(app, None)
        installed_path = self.obj.applications / 'Tributary.app'
        self.assertTrue(installed_path.is_dir())
        with patch.object(self.obj, 'preferences', side_effect=lambda d: {'persistent-apps': dock} if d == 'com.apple.dock' else {}), \
                patch.object(self.obj, 'preference') as mock_pref:
            self.obj.desktop()
        dock_call = next(c for c in mock_pref.call_args_list if c.args[:2] == ('com.apple.dock', 'persistent-apps'))
        self.assertEqual(dock_call.args[2][0]['tile-data']['bundle-identifier'], 'io.github.jm2.tributary')

    def ut_release_list(self, *releases):
        return json.dumps([{'tag_name': tag, 'draft': draft, 'prerelease': pre,
                            'assets': [{'name': name, 'digest': digest} for name, digest in assets]}
                           for tag, draft, pre, assets in releases])

    def test_prerelease_channel_follows_newest_rc_or_preview(self):
        app = next(a for a in self.obj.manifest['apps'] if a['name'] == 'UT2004')
        self.assertEqual(app['channel'], 'prerelease')
        self.assertNotIn('UT2004', [e['name'] for e in self.obj.manifest['exceptions']])
        ut = next(a for a in self.obj.manifest['apps'] if a['name'] == 'Unreal Tournament')
        self.assertEqual(ut['channel'], 'prerelease')
        digest = 'sha256:' + 'a' * 64
        listing = self.ut_release_list(
            ('3374-rc4', True, True, [('OldUnreal-UT2004Patch3374-macOS.dmg', digest)]),   # draft: never
            ('3374-rc3', False, True, [('OldUnreal-UT2004Patch3374-Linux-x.tar.bz2', digest),
                                       ('OldUnreal-UT2004Patch3374-macOS.dmg', digest)]),
            ('3374-preview-23', False, True, [('OldUnreal-UT2004Patch3374-macOS.dmg', digest)]))
        self.obj.args = w.arguments([])
        with patch.object(self.obj, 'fetch', return_value=listing) as fetch:
            self.assertEqual(self.obj.release(app), ('3374-rc3', 'OldUnreal-UT2004Patch3374-macOS.dmg', 'a' * 64))
        self.assertIn('/repos/OldUnreal/UT2004Patches/releases?', fetch.call_args.args[0])
        # A newest release without a GitHub digest is deferred, not trusted.
        unverified = self.ut_release_list(('3374-rc9', False, True, [('OldUnreal-UT2004Patch3374-macOS.dmg', '')]))
        with patch.object(self.obj, 'fetch', return_value=unverified), self.assertRaises(w.Deferred):
            self.obj.release(app)
        # UT99's pattern picks only the macOS disk image.
        ut_listing = self.ut_release_list(('v470-rc1', False, True, [
            ('OldUnreal-UTPatch470-Linux-amd64.tar.bz2', digest), ('OldUnreal-UTPatch470-macOS.dmg', digest)]))
        with patch.object(self.obj, 'fetch', return_value=ut_listing):
            self.assertEqual(self.obj.release(ut)[:2], ('v470-rc1', 'OldUnreal-UTPatch470-macOS.dmg'))
        # --no-upgrade keeps the reviewed pin.
        self.obj.args = w.arguments(['--no-upgrade'])
        self.assertEqual(self.obj.release(app), (app['tag'], app['asset'], app['sha256']))

    def test_prerelease_channel_installs_missing_and_replaces_older_engine(self):
        app = next(a for a in self.obj.manifest['apps'] if a['name'] == 'UT2004')
        mount = self.root / 'mount'
        def bundle(path, payload):
            (path / 'Contents/MacOS').mkdir(parents=True)
            (path / 'Contents/MacOS/UT2004').write_text(payload)
            with (path / 'Contents/Info.plist').open('wb') as stream:
                plistlib.dump({'CFBundleIdentifier': 'com.oldunreal.UT2004', 'CFBundleExecutable': 'UT2004'}, stream)
        bundle(mount / 'UT2004.app', 'rc3')
        @contextlib.contextmanager
        def fake_mounted(_):
            yield mount
        def command(argv, **kwargs):
            name = Path(str(argv[0])).name
            if name == 'ditto':
                w.shutil.copytree(argv[1], argv[2])
            elif name == 'mv':
                w.shutil.move(str(argv[-2]), str(argv[-1]))
            elif name == 'rm':
                w.shutil.rmtree(argv[-1])
            return subprocess.CompletedProcess(argv, 0, '', '')
        self.obj.applications.mkdir(parents=True, exist_ok=True)
        self.obj.args = w.arguments([])
        release = ('3374-rc3', app['asset'], 'b' * 64)
        def run(current):
            with patch.object(self.obj, 'release', return_value=release), \
                    patch.object(self.obj, 'download_verified', return_value='b' * 64), \
                    patch.object(self.obj, 'mounted', side_effect=fake_mounted), \
                    patch.object(self.obj, 'validate_app', return_value={'CFBundleExecutable': 'UT2004'}), \
                    patch.object(self.obj, 'scan_apps', return_value=[]), \
                    patch.object(self.obj, 'command', side_effect=command):
                self.obj.direct_app(app, current)
        # Engine missing while its data exists: installed now.
        run(None)
        installed = self.obj.applications / 'UT2004.app'
        self.assertEqual((installed / 'Contents/MacOS/UT2004').read_text(), 'rc3')
        self.assertEqual(self.obj.events[-1]['status'], 'CHANGED')
        self.assertEqual(self.obj.receipts['apps']['com.oldunreal.UT2004']['tag'], '3374-rc3')
        current = {'path': installed, 'info': {'CFBundleExecutable': 'UT2004'}}
        # Converged: the receipt matches the newest release and the executable.
        run(current)
        self.assertEqual(self.obj.events[-1]['status'], 'CURRENT')
        # An older copy this tool did not install (no receipt) is replaced in place.
        del self.obj.receipts['apps']['com.oldunreal.UT2004']
        w.shutil.rmtree(installed)
        bundle(installed, 'preview-23')
        run(current)
        self.assertEqual((installed / 'Contents/MacOS/UT2004').read_text(), 'rc3')
        self.assertEqual(sorted(p.name for p in self.obj.applications.iterdir()), ['UT2004.app'])
        # --no-upgrade and preview never download.
        self.obj.args = w.arguments(['--no-upgrade'])
        with patch.object(self.obj, 'release', side_effect=AssertionError('no download')):
            self.obj.direct_app(app, current)
            self.obj.args = w.arguments([])
            self.obj.preview = True
            self.obj.direct_app(app, None)
        self.assertEqual(self.obj.events[-1]['status'], 'DRIFT')


class GamesRepoTests(unittest.TestCase):
    """Munki setup against a temporary system root, with sudo's commands played out there."""
    URLS = ('CatalogURL', 'ManifestURL', 'IconURL', 'ClientResourceURL')

    def setUp(self):
        self.temp = tempfile.TemporaryDirectory(prefix='macos-games-repo-')
        self.root = Path(self.temp.name)
        self.system = self.root / 'system'
        self.munki = self.system / 'usr/local/munki'
        self.folder = self.system / 'usr/local/crossdock'
        self.prefs = self.system / 'Library/Preferences/ManagedInstalls.plist'
        self.pending = self.system / 'Library/Managed Installs/InstallInfo.plist'
        self.receipt = self.system / 'var/db/receipts/com.googlecode.munki.core.plist'
        for path in (self.munki, self.prefs.parent, self.pending.parent, self.receipt.parent):
            path.mkdir(parents=True)
        self.binary = b'crossdock binary'
        self.calls, self.failing, self.reachable, self.team, self.runs = [], None, True, 'T4SK8ZXCXG', 0
        self.output = contextlib.redirect_stdout(io.StringIO())
        self.output.__enter__()

    def tearDown(self):
        self.output.__exit__(None, None, None)
        self.temp.cleanup()

    def installed_munki(self, version='7.4.2.5903'):
        (self.munki / 'managedsoftwareupdate').write_text('munki')
        self.receipt.write_bytes(plistlib.dumps({'PackageVersion': version}))

    def command(self, argv, **kwargs):
        argv = [str(arg) for arg in argv]
        self.calls.append(argv)
        if self.failing and self.failing in ' '.join(argv):
            raise RuntimeError('told to fail')
        stdout = 'Developer ID Installer: Someone (' + self.team + ')' if 'pkgutil' in argv[0] else ''
        if argv[0] == '/usr/bin/sudo':
            tool, rest = argv[1], argv[2:]
            if tool == '/usr/bin/install' and rest[0] == '-d':
                Path(rest[-1]).mkdir(parents=True, exist_ok=True)
            elif tool == '/usr/bin/install':
                Path(rest[-1]).write_bytes(Path(rest[-2]).read_bytes())
                Path(rest[-1]).chmod(int(rest[rest.index('-m') + 1], 8))
            elif tool == '/usr/bin/defaults' and rest[0] == 'delete':
                values = self.preferences()
                del values[rest[2]]
                self.prefs.write_bytes(plistlib.dumps(values))
            elif tool == '/usr/bin/defaults':
                domain, key, kind, value = rest[1:]
                self.assertEqual((domain + '.plist', kind), (str(self.prefs), '-string'))
                values = plistlib.loads(self.prefs.read_bytes()) if self.prefs.exists() else {}
                values[key] = value
                self.prefs.write_bytes(plistlib.dumps(values))
            elif tool == '/bin/rm':
                Path(rest[-1]).unlink(missing_ok=True)
            elif tool == '/usr/sbin/installer':
                self.installed_munki()
            elif tool.endswith('/managedsoftwareupdate'):
                # What Munki's preflight leaves when the repo checks out.
                if self.reachable:
                    (self.folder / 'munki/catalogs').mkdir(parents=True, exist_ok=True)
            else:
                raise AssertionError('unexpected command: ' + str(argv))
        return subprocess.CompletedProcess(argv, 0, stdout, '')

    def download(self, url, sha256, target):
        self.assertEqual(len(sha256), 64)
        if url.endswith('.tar.gz'):
            with tarfile.open(target, 'w:gz') as bundle:
                info = tarfile.TarInfo(self.pin['member'])
                info.size = len(self.binary)
                bundle.addfile(info, io.BytesIO(self.binary))
        else:
            Path(target).write_bytes(b'package')

    def run_profile(self, *flags):
        """One run of the profile; its exit status, and the sudo commands it ran in self.sudo."""
        obj = w.Workstation(w.arguments(['--profile', 'games-repo', *flags]), home=self.root / 'home',
                            prefix=self.root / 'brew', applications=self.root / 'Applications')
        obj.system, obj.root_uid, obj.command = self.system, os.getuid(), self.command
        obj.download_verified = self.download
        self.runs += 1
        obj.run_id += f'-{self.runs}'  # runs of one test share a second
        self.pin = obj.manifest['games_repo']['crossdock']
        self.pin['binary_sha256'] = hashlib.sha256(b'crossdock binary').hexdigest()
        self.calls.clear()
        status = obj.run()
        self.obj = obj
        self.sudo = [call[1:] for call in self.calls if call[0] == '/usr/bin/sudo']
        return status

    def events(self, kind):
        # Not the run's own log, which every run writes.
        return [event['item'] for event in self.obj.events if event['status'] == kind and '/logs/' not in event['item']]

    def preferences(self):
        return plistlib.loads(self.prefs.read_bytes()) if self.prefs.exists() else {}

    def test_new_mac_then_a_rerun_that_changes_nothing(self):
        self.assertEqual(self.run_profile(), 0)
        for name, mode in (('crossdock', 0o755), ('crossdock.gpg', 0o644)):
            self.assertEqual((self.folder / name).stat().st_mode & 0o777, mode)
        self.assertEqual((self.folder / 'crossdock').read_bytes(), self.binary)
        self.assertEqual((self.folder / 'crossdock.gpg').read_bytes(), (ROOT / 'files/keys/game-packages.asc').read_bytes())
        # crossdock's own preflight, with only the key's fingerprint filled in.
        installed = (self.munki / 'preflight').read_text().splitlines()
        changed = [pair for pair in zip((ROOT / 'files/macos/munki-preflight').read_text().splitlines(), installed) if pair[0] != pair[1]]
        self.assertEqual(changed, [('fingerprint=${CROSSDOCK_FINGERPRINT:-}',
                                    'fingerprint=${CROSSDOCK_FINGERPRINT:-38C92DEA894BB3E48C50D6F0B48EFCBE62AAFAB2}')])
        self.assertEqual((self.munki / 'preflight').stat().st_mode & 0o777, 0o755)
        # Munki takes only disk images from the server.
        values = self.preferences()
        self.assertEqual(values['SoftwareRepoURL'], 'http://192.168.1.11:8080/munki/game-packages')
        self.assertEqual(values['ClientIdentifier'], 'game-packages')
        self.assertEqual([values[key] for key in self.URLS],
                         ['file:///usr/local/crossdock/munki/' + name for name in ('catalogs/', 'manifests/', 'icons/', 'client_resources/')])
        self.assertEqual(self.sudo[-1], [str(self.munki / 'managedsoftwareupdate'), '--checkonly'])
        # Nothing from core or full.
        self.assertFalse((self.root / 'brew').exists())
        self.assertFalse(any('brew' in call[0] or 'xcode-select' in call[0] for call in self.calls))

        self.assertEqual(self.run_profile(), 0)
        self.assertEqual(self.sudo, [])
        self.assertEqual(self.events('CHANGED'), [])

    def test_pending_updates_from_unchecked_catalogs_are_dropped_once(self):
        self.installed_munki()
        self.prefs.write_bytes(plistlib.dumps({'SoftwareRepoURL': 'http://enthoo:8080/munki/game-packages', 'Other': 'kept'}))
        self.pending.write_bytes(plistlib.dumps({'managed_installs': [{'postinstall_script': 'unchecked'}]}))
        # A run that stops at the removal leaves ClientResourceURL for the next one.
        self.failing = '/bin/rm'
        self.assertEqual(self.run_profile(), 1)
        self.assertTrue(self.pending.exists())
        self.assertNotIn('ClientResourceURL', self.preferences())
        self.assertFalse(any('managedsoftwareupdate' in call[0] for call in self.sudo), 'no check after a failure')
        self.failing = None
        self.assertEqual(self.run_profile(), 0)
        self.assertFalse(self.pending.exists())
        self.assertEqual(self.preferences()['Other'], 'kept')
        order = [' '.join(call) for call in self.sudo]
        removal = next(i for i, call in enumerate(order) if call.startswith('/bin/rm -f'))
        last = next(i for i, call in enumerate(order) if 'ClientResourceURL' in call)
        self.assertLess(removal, last)
        # From then on the list comes from checked catalogs, so it stays.
        self.pending.write_bytes(plistlib.dumps({}))
        self.assertEqual(self.run_profile(), 0)
        self.assertTrue(self.pending.exists())
        # Unless a URL is changed back, even with a run that stops before the removal.
        for failure, status in (('/bin/rm', 1), (None, 0)):
            if failure:
                self.prefs.write_bytes(plistlib.dumps({**self.preferences(), 'CatalogURL': 'http://elsewhere/catalogs/'}))
            self.failing = failure
            self.assertEqual(self.run_profile(), status)
            self.assertEqual(self.pending.exists(), bool(failure))
        self.assertTrue(self.preferences()['CatalogURL'].startswith('file:'))

    def test_munkis_own_folder_and_hash_checks(self):
        self.installed_munki()
        moved = self.system / 'Users/Shared/Munki/InstallInfo.plist'
        moved.parent.mkdir(parents=True)
        for path in (moved, self.pending):
            path.write_bytes(plistlib.dumps({}))
        self.prefs.write_bytes(plistlib.dumps({'ManagedInstallDir': '/Users/Shared/Munki', 'PackageVerificationMode': 'none'}))
        self.assertEqual(self.run_profile('--check'), 2)
        self.assertIn(str(moved), self.events('DRIFT'))
        self.assertEqual(self.run_profile(), 0)
        self.assertFalse(moved.exists())
        self.assertTrue(self.pending.exists(), 'not the folder this Munki uses')
        self.assertEqual(self.preferences()['PackageVerificationMode'], 'hash_strict')

    def test_munki_keeps_its_settings_until_its_checks_are_in_place(self):
        self.installed_munki()
        self.binary = b'another binary'
        self.assertEqual(self.run_profile(), 1)
        self.assertFalse((self.folder / 'crossdock').exists())
        self.assertEqual(self.preferences(), {})
        self.binary = b'crossdock binary'
        for failure in ('usr/local/crossdock/crossdock', 'crossdock.gpg', 'preflight'):
            self.failing = failure
            self.assertEqual(self.run_profile(), 1, failure)
            self.assertEqual(self.preferences(), {}, failure)

    def test_another_preflight_is_left_alone(self):
        self.installed_munki()
        (self.munki / 'preflight').write_text('#!/bin/sh\necho mine\n')
        self.assertEqual(self.run_profile(), 2)
        self.assertEqual((self.munki / 'preflight').read_text(), '#!/bin/sh\necho mine\n')
        self.assertEqual(self.preferences(), {})
        self.assertEqual(self.sudo, [])

    def test_changed_and_linked_files(self):
        self.assertEqual(self.run_profile(), 0)
        (self.folder / 'crossdock').write_bytes(b'tampered')
        (self.munki / 'preflight').chmod(0o777)
        self.assertEqual(self.run_profile('--check'), 2)
        self.assertEqual(self.events('DRIFT'), ['crossdock', str(self.munki / 'preflight')])
        self.assertEqual(self.run_profile(), 0)
        self.assertEqual((self.folder / 'crossdock').read_bytes(), self.binary)
        self.assertEqual((self.munki / 'preflight').stat().st_mode & 0o777, 0o755)
        key = self.folder / 'crossdock.gpg'
        key.rename(self.root / 'key')
        key.symlink_to(self.root / 'key')
        self.assertEqual(self.run_profile(), 2)
        self.assertTrue(key.is_symlink())

    def test_file_owned_by_a_user_is_not_current(self):
        self.assertEqual(self.run_profile(), 0)
        self.obj.root_uid = os.getuid() + 1
        self.assertFalse(self.obj.root_current(self.folder / 'crossdock', 0o755, self.pin['binary_sha256']))

    def test_munkitools_versions_and_signature(self):
        self.installed_munki('7.3.0.5000')
        self.assertEqual(self.run_profile('--no-upgrade'), 0)
        self.assertFalse(any(call[0] == '/usr/sbin/installer' for call in self.sudo))
        self.team = 'SOMEONEELSE'
        self.assertEqual(self.run_profile(), 1)
        self.assertFalse(any(call[0] == '/usr/sbin/installer' for call in self.sudo))
        self.team = 'T4SK8ZXCXG'
        self.assertEqual(self.run_profile(), 0)
        self.assertEqual(sum(call[0] == '/usr/sbin/installer' for call in self.sudo), 1)
        self.installed_munki('7.10.0.6000')
        self.assertEqual(self.run_profile(), 0)
        self.assertFalse(any(call[0] == '/usr/sbin/installer' for call in self.sudo), 'a newer Munki stays')

    def test_unreachable_enthoo_still_succeeds(self):
        self.reachable = False
        self.assertEqual(self.run_profile(), 0)
        self.assertIn('Munki catalogs', self.events('WAIT'))
        # Until a check gets through, every run tries one.
        self.assertEqual(self.run_profile(), 0)
        self.assertEqual(self.sudo, [[str(self.munki / 'managedsoftwareupdate'), '--checkonly']])

    def test_previews_run_nothing(self):
        self.pending.write_bytes(plistlib.dumps({}))
        for flag, status in (('--check', 2), ('--dry-run', 0)):
            self.assertEqual(self.run_profile(flag), status)
            self.assertEqual(self.calls, [])
            self.assertIn(str(self.pending), self.events('DRIFT'))
        self.assertTrue(self.pending.exists())
        self.assertFalse(self.folder.exists() or self.prefs.exists() or (self.root / 'home').exists())

    def test_profile_takes_no_workstation_options(self):
        for flag in ('--with-xcode', '--with-sharing', '--with-power-settings'):
            with self.assertRaises(SystemExit), contextlib.redirect_stderr(io.StringIO()):
                w.arguments(['--profile', 'games-repo', flag])


class BootstrapTests(unittest.TestCase):
    def test_missing_brew_clt_preview_and_python_discovery(self):
        with tempfile.TemporaryDirectory() as temporary:
            missing = Path(temporary) / 'missing'
            script = 'source "$1"; if find_python "$2" ""; then exit 10; fi; preview_without_python "$3" full dry-run'
            result = subprocess.run(['/bin/bash', '-c', script, 'test', str(ROOT / 'setup-macos-workstation.sh'), str(missing), str(ROOT)], capture_output=True, text=True)
            self.assertEqual(result.returncode, 0)
            self.assertIn('MANUAL: finish Command Line Tools', result.stdout)
            self.assertIn('jm2/CroMagRally', result.stdout)
            self.assertEqual(list(Path(temporary).iterdir()), [])
            candidate = Path(temporary) / 'Developer/usr/bin/python3'
            candidate.parent.mkdir(parents=True); candidate.write_text('do not execute'); candidate.chmod(0o755)
            script = 'source "$1"; find_python "$2" "$3"'
            result = subprocess.run(['/bin/bash', '-c', script, 'test', str(ROOT / 'setup-macos-workstation.sh'), str(missing), str(candidate.parents[2])], capture_output=True, text=True)
            self.assertEqual(result.returncode, 0)
            self.assertEqual(result.stdout.strip(), str(candidate))
            # A stale/empty xcode-select result falls through to the CLT directory.
            script = 'source "$1"; find_python "$2" "" "$3/stale" "$3/Developer"'
            result = subprocess.run(['/bin/bash', '-c', script, 'test', str(ROOT / 'setup-macos-workstation.sh'), str(missing), temporary], capture_output=True, text=True)
            self.assertEqual(result.returncode, 0)
            self.assertEqual(result.stdout.strip(), str(candidate))

    def test_help_and_invalid_arguments_before_platform_or_side_effects(self):
        command = ['/bin/bash', str(ROOT / 'setup-macos-workstation.sh')]
        result = subprocess.run(command + ['--help'], capture_output=True, text=True)
        self.assertEqual(result.returncode, 0)
        for args in (['--profile'], ['--profile', 'other'], ['--dry-run', '--check'], ['--unknown']):
            self.assertNotEqual(subprocess.run(command + args, capture_output=True).returncode, 0)

    def test_source_is_inert(self):
        result = subprocess.run(['/bin/bash', '-c', '. "$1"', 'test', str(ROOT / 'setup-macos-workstation.sh')], capture_output=True)
        self.assertEqual(result.returncode, 0)
        self.assertEqual(result.stdout, b'')

    def test_setup_script_macos_version_checks(self):
        with tempfile.TemporaryDirectory() as temporary:
            fake_python = Path(temporary) / 'fake-python'
            fake_python.write_text('#!/bin/sh\necho "python-ran: $@"\n')
            fake_python.chmod(0o755)

            script = (
                'source "$1"; '
                'target_ver="$2"; target_python="$3"; '
                'uname() { case "$1" in -s) echo Darwin;; -m) echo arm64;; esac; }; '
                'sw_vers() { echo "$target_ver"; }; '
                'find_python() { printf "%s\\n" "$target_python"; }; '
                'main --dry-run'
            )

            for version in ('26', '27', '26.0', '27.1.0'):
                result = subprocess.run(
                    ['/bin/bash', '-c', script, 'test', str(ROOT / 'setup-macos-workstation.sh'), version, str(fake_python)],
                    capture_output=True, text=True
                )
                self.assertEqual(result.returncode, 0)
                self.assertIn('python-ran:', result.stdout)
                self.assertNotIn('Supported targets are macOS 26 and 27; other releases are unvalidated.', result.stderr)

            for version in ('25', '28', '25.0', '28.1.0'):
                result = subprocess.run(
                    ['/bin/bash', '-c', script, 'test', str(ROOT / 'setup-macos-workstation.sh'), version, str(fake_python)],
                    capture_output=True, text=True
                )
                self.assertEqual(result.returncode, 1)
                self.assertIn('Supported targets are macOS 26 and 27; other releases are unvalidated.', result.stderr)
                self.assertNotIn('python-ran:', result.stdout)

            bin_dir = Path(temporary) / 'bin'
            bin_dir.mkdir()
            # Fake Apple Silicon too, so Linux CI reaches the version gate.
            uname = bin_dir / 'uname'
            uname.write_text('#!/bin/sh\ncase "$1" in -s) echo Darwin;; -m) echo arm64;; *) exec /usr/bin/uname "$@";; esac\n')
            uname.chmod(0o755)
            sw_vers = bin_dir / 'sw_vers'
            for unsupported in ('25', '28'):
                sw_vers.write_text(f'#!/bin/sh\necho {unsupported}.0\n')
                sw_vers.chmod(0o755)
                env = os.environ.copy()
                env['PATH'] = f'{bin_dir}:{env["PATH"]}'
                result = subprocess.run(['/bin/bash', str(ROOT / 'setup-macos-workstation.sh')], env=env, capture_output=True, text=True)
                self.assertEqual(result.returncode, 1)
                self.assertIn('Supported targets are macOS 26 and 27; other releases are unvalidated.', result.stderr)

    def test_main_platform_version_check(self):
        with patch.object(sys, 'platform', 'darwin'), \
                patch('os.getuid', return_value=501), \
                patch('platform.machine', return_value='arm64'), \
                patch.object(w, 'Workstation') as mock_ws:
            mock_ws.return_value.run.return_value = 0

            for version in ('26', '27', '26.0', '27.1.0'):
                mock_ws.reset_mock()
                with patch('platform.mac_ver', return_value=(version, ('', '', ''), 'arm64')):
                    result = w.main([])
                    self.assertEqual(result, 0)
                    mock_ws.assert_called_once()

            for version in ('25', '28', '25.0', '28.1.0'):
                mock_ws.reset_mock()
                stderr = io.StringIO()
                with patch('platform.mac_ver', return_value=(version, ('', '', ''), 'arm64')), \
                        contextlib.redirect_stderr(stderr):
                    result = w.main([])
                    self.assertEqual(result, 1)
                    mock_ws.assert_not_called()
                    self.assertIn('Run setup-macos-workstation.sh as a normal user on native macOS.', stderr.getvalue())


if __name__ == '__main__':
    unittest.main()
