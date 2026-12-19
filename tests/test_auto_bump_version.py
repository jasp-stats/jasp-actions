"""Exercise the reusable workflow's calculation step in a disposable module."""
import os
from pathlib import Path
import shutil
import subprocess
import tempfile
import textwrap
import unittest


workflow = Path(__file__).resolve().parents[1] / '.github/workflows/auto-bump-version.yml'
script = textwrap.dedent(workflow.read_text(encoding='utf-8').split('run: |\n', 1)[1]
                         .split('      - name: Commit and Push', 1)[0])


class VersionBump(unittest.TestCase):
    def check_version(self, old, current, expected, translations=False):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)

            def git(*args):
                subprocess.run(['git', '-c', 'user.name=Test', '-c', 'user.email=test@example.invalid',
                                *args], cwd=root, check=True)

            git('init', '-q')
            for i, version in enumerate((old, current)):
                (root / 'DESCRIPTION').write_text(f'Package: demo\nVersion: {version}\n')
                (root / ('demo.po' if translations else 'demo.R')).write_text(f'# {i}\n')
                git('add', '.')
                git('commit', '-qm', str(i))

            result = subprocess.run([shutil.which('bash'), '-e', '-c', script], cwd=root,
                                    env=dict(os.environ, GITHUB_ENV='env'), capture_output=True, encoding="utf-8")
            self.assertTrue((root / 'env').exists(), result.stderr)
            env = dict(line.split('=', 1) for line in (root / 'env').read_text().splitlines())
            self.assertEqual(result.returncode, 1 if expected is None else 0, result.stderr)
            self.assertEqual((root / 'DESCRIPTION').read_text(), f'Package: demo\nVersion: {expected or current}\n')
            if expected:
                self.assertEqual(env['SKIP_BUMP'], 'true' if current == expected else 'false')

    def test_patch(self):
        self.check_version('0.99.1', '0.99.1', '0.99.1.1')
        self.check_version('0.99.1.9', '0.99.1.9', '0.99.1.10')
        self.check_version('0.100.0.0', '0.100.0.0', '0.100.0.1')

    def test_manual_versions(self):
        self.check_version('0.99.1', '0.99.1.1', '0.99.1.1')
        self.check_version('0.99.1.9', '0.99.2.0', '0.99.2.0')
        self.check_version('0.99.2.3', '0.100.0.0', '0.100.0.0')

    def test_translations(self):
        self.check_version('0.99.1.1', '0.99.1.1', '0.99.1.1', translations=True)

    def test_invalid(self):
        for version in ('0.99', '0.99.1.x', '0.99.1.2.3'):
            self.check_version('0.99.1', version, None)
