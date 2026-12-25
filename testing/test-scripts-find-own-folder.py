"""Prevent the CDPATH fault (CORCO-2935).

A relative start with CDPATH made SCRIPT_DIR hold two lines naming the other tree.
The tracked listing must find setup.sh and teardown.sh, the two customer entry
points. A fixed count floor does not fit this small repository.
Require CDPATH='' cd -- "$(dirname -- ... to keep each script in its own tree.
"""
import os
import re
import subprocess
import tempfile
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
BARE = 'SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"'
GUARDED = 'SCRIPT_DIR="$(CDPATH=\'\' cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"'


def offender(line):
    return (not line.lstrip().startswith('#')
            and re.search(r'\bcd\b[^;&|]*\$\(dirname\b', line) is not None
            and not ("CDPATH='' cd -- " in line and '$(dirname -- ' in line))


class ScriptsFindOwnFolder(unittest.TestCase):
    def test_matcher(self):
        self.assertTrue(offender(BARE))
        self.assertFalse(offender(GUARDED))

    def test_tracked_scripts(self):
        names = subprocess.check_output(
            ['git', 'ls-files', '-z', '--', '*.sh'], cwd=ROOT).decode().split('\0')
        names = [name for name in names if name]
        self.assertTrue(names)
        self.assertIn('setup.sh', names)
        self.assertIn('teardown.sh', names)
        failures = []
        for name in names:
            path = ROOT / name
            self.assertTrue(path.is_file(), name)
            for number, line in enumerate(path.read_text().splitlines(), 1):
                if offender(line):
                    failures.append(f'{name}:{number}: {line}')
        self.assertFalse(failures, '\n'.join(failures) + '\nUse: ' + GUARDED)

    def test_cdpath_behavior(self):
        with tempfile.TemporaryDirectory() as folder:
            base = Path(folder).resolve()
            own, other = base / 'own', base / 'other'
            for tree in (own, other):
                (tree / 'deployment/taxonomies').mkdir(parents=True)
            for name, assignment in [('guarded', GUARDED), ('unguarded', BARE)]:
                relative = f'deployment/taxonomies/{name}.sh'
                (own / relative).write_text(assignment + '\nprintf \'%s\\n\' "$SCRIPT_DIR"\n')
                result = subprocess.run(['bash', relative], cwd=own,
                                        env={**os.environ, 'CDPATH': str(other)},
                                        capture_output=True, text=True)
                self.assertEqual(result.returncode, 0, result.stderr)
                if name == 'guarded':
                    self.assertEqual(result.stdout, str(own / 'deployment/taxonomies') + '\n')
                else:
                    self.assertIn(str(other / 'deployment/taxonomies'), result.stdout)


if __name__ == '__main__':
    unittest.main()
