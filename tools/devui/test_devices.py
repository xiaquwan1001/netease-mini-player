"""Offline device entry points: real scheduler, fake adb, atouch and Gradle."""
import json
from pathlib import Path
import shutil
import subprocess
import tempfile
import unittest


class Devices(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root = root = Path(tmp.name)
        tools = root / 'tools'
        src = Path(__file__).resolve().parent
        shutil.copytree(src, tools / 'devui')
        for f in ('env.sh', 'ci-gates.sh', 'install-android.sh'):
            shutil.copy(src.parent / f, tools / f)
        cli = shutil.which('dev-lease')
        self.assertIsNotNone(cli, 'dev-lease required')
        (root / 'dev-lease').symlink_to(cli)
        self.trace = root / 'trace'
        config = root / 'devices.json'
        config.write_text(json.dumps({'A': {'aliases': ['one'], 'groups': ['android-test']},
                                      'B': {'aliases': ['two'], 'groups': ['android-test']},
                                      'C': {'aliases': ['other']}}))
        self.env = dict(HOME=tmp.name, PATH=tmp.name + ':/usr/bin:/bin', CI='1',
                        JAVA_HOME=tmp.name, DEV_LEASE_CONFIG=str(config),
                        DEV_LEASE_DIR=str(root / 'state'), ANDROID_SERIAL='two')
        (root / 'ui/android').mkdir(parents=True)
        (root / 'ui/android/local.properties').touch()
        (root / 'bin').mkdir()
        for name in ('bin/javac', 'flutter', 'sleep'):
            (root / name).symlink_to('/bin/true')
        for name in ('adb', 'atouch', 'ui/android/gradlew'):
            f = root / name
            f.write_text('''#!/bin/sh
set -eu
[ "$DEV_LEASE_SERIAL" = "$ANDROID_SERIAL" ] || exit 90
echo "$ANDROID_SERIAL:$DEV_LEASE_MODE:$0:$*" >> "$HOME/trace"
case "$0" in
  */adb)
    [ "$1:$2" = "-s:$ANDROID_SERIAL" ] || exit 91
    case "$3" in
      get-state) echo "$STATE" ;;
      logcat) echo flutter ;;
      shell) if [ "$4" = dumpsys ]; then
        sample="$HOME/tools/devui/notif-slots-samples/a34-pass.txt"
        sed 's/com.minincm.minincm.dev/unrelated/g' "$sample"
        echo
        cat "$sample"
      fi ;;
    esac ;;
esac
''')
            f.chmod(0o700)
        self.env['STATE'] = 'device'

    def call(self, *cmd, rc=0):
        r = subprocess.run(cmd, cwd=self.root, env=self.env, capture_output=True, text=True, timeout=8)
        self.assertEqual(r.returncode, rc, (cmd, r.stdout, r.stderr))
        return r.stdout

    def test_install_and_instrumented(self):
        self.call('dev-lease', 'take', 'other', '-s', 'one')
        self.call('tools/ci-gates.sh', 'android-instrumented', '-Pfoo=bar')
        (self.root / 'app-debug.apk').touch()
        self.call('tools/install-android.sh', 'app-debug.apk')
        trace = self.trace.read_text()
        self.assertIn('connectedDebugAndroidTest -Pfoo=bar', trace)
        self.assertIn('com.minincm.minincm.dev/', trace)
        self.assertTrue(all(x.startswith('B:exclusive:') for x in trace.splitlines()))

    def test_ci_debug_and_default_release_start_the_installed_package(self):
        (self.root / 'MiniNCM-debug-arm64.apk').touch()
        self.call('tools/install-android.sh', 'MiniNCM-debug-arm64.apk')
        apk = self.root / 'ui/build/app/outputs/flutter-apk/app-arm64-v8a-release.apk'
        apk.parent.mkdir(parents=True)
        apk.touch()
        self.call('tools/install-android.sh')
        starts = [line.split()[-1] for line in self.trace.read_text().splitlines()
                  if 'am start -n' in line]
        self.assertEqual(starts, ['com.minincm.minincm.dev/com.minincm.minincm.MainActivity',
                                  'com.minincm.minincm/com.minincm.minincm.MainActivity'])

    def test_unapproved_or_wrong_mode_never_touches_adb(self):
        for target in ('unknown', 'other', 'C'):
            self.env['ANDROID_SERIAL'] = target
            for script in ('androidtest', 'notif-slots', 'uix'):
                self.call('tools/devui/' + script, rc=2)
        self.call('dev-lease', 'run', 'outer', '-s', 'one', '--mode', 'read', '--',
                  'tools/devui/androidtest', rc=2)
        self.assertFalse(self.trace.exists())

    def test_offline_no_fallback(self):
        self.env['STATE'] = 'offline'
        self.assertIn('SKIP', self.call('tools/ci-gates.sh', 'android-instrumented'))
        self.call('tools/devui/androidtest', rc=3)
        self.assertEqual(self.trace.read_text().count('get-state'), 2)
        self.assertNotIn('gradlew', self.trace.read_text())

    def test_notifications_and_ui(self):
        self.call('tools/devui/notif-slots', '--selftest')
        self.call('tools/devui/notif-slots', '--pkg', 'unrelated', rc=2)
        self.call('tools/devui/notif-slots', '--dump', rc=2)
        self.assertFalse(self.trace.exists())
        out = self.call('tools/devui/notif-slots')
        self.assertNotIn('unrelated', out)
        self.assertIn('pkg=com.minincm.minincm.dev', out)
        self.call('tools/devui/uilong', 'example')
        trace = self.trace.read_text()
        self.assertIn('B:read:', trace)
        self.assertIn('B:ui:', trace)
        self.assertIn('tap-on example --hold 900', trace)


if __name__ == '__main__':
    unittest.main()
