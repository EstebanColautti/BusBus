import os
from pathlib import Path
import subprocess
import unittest

SCRIPT = Path(__file__).resolve().parents[1] / 'scripts' / 'check_catalog_url.sh'


def run(url, configuration='Release', action='build'):
    env = {'PATH': os.environ.get('PATH', '/usr/bin:/bin'), 'CONFIGURATION': configuration, 'ACTION': action}
    if url is not None:
        env['CATALOG_MANIFEST_URL'] = url
    result = subprocess.run(['sh', str(SCRIPT)], env=env, capture_output=True, text=True)
    return result.returncode, result.stdout


class CatalogURLTests(unittest.TestCase):
    def test_valid_release_address_passes(self):
        self.assertEqual(run('https://ejemplo.supabase.co/functions/v1/catalog', action='install'), (0, ''))

    def test_archive_without_address_fails(self):
        for url in [None, '', 'https:', 'http://ejemplo.mx/catalog']:
            with self.subTest(url=url):
                code, output = run(url, action='install')
                self.assertEqual(code, 1)
                self.assertTrue(output.startswith('error: '))

    def test_regular_release_build_only_warns(self):
        code, output = run('')
        self.assertEqual(code, 0)
        self.assertTrue(output.startswith('warning: '))

    def test_truncated_address_warns_in_debug(self):
        code, output = run('https:', configuration='Debug')
        self.assertEqual(code, 0)
        self.assertIn('https:/$()/', output)
        self.assertEqual(run('', configuration='Debug'), (0, ''))


if __name__ == '__main__':
    unittest.main()
