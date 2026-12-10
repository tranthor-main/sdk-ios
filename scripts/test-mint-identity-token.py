#!/usr/bin/env python3
"""Tests mint-identity-token.py: what it signs, and what it refuses."""
import base64
import hashlib
import hmac
import json
import os
from pathlib import Path
import subprocess
import sys
import unittest

SCRIPT = Path(sys.argv.pop(1)) if len(sys.argv) > 1 else Path(__file__).with_name('mint-identity-token.py')
SECRET = 'tr_idsec_fixture'


def mint(*arguments, secret=SECRET):
    environment = dict(os.environ, TRANTHOR_IDENTITY_SECRET=secret)
    return subprocess.run([sys.executable, str(SCRIPT), *arguments], env=environment, capture_output=True, text=True)


def decode(part):
    return json.loads(base64.urlsafe_b64decode(part + '=' * (-len(part) % 4)))


class MintTests(unittest.TestCase):
    def test_signs_the_user_for_an_hour(self):
        result = mint('sam')
        self.assertEqual(result.returncode, 0, result.stderr)
        head, claims, signature = result.stdout.strip().split('.')
        self.assertEqual(decode(head), {'alg': 'HS256', 'typ': 'JWT'})
        payload = decode(claims)
        self.assertEqual(payload['sub'], 'sam')
        self.assertEqual(payload['exp'] - payload['iat'], 3600)
        expected = hmac.new(SECRET.encode(), f'{head}.{claims}'.encode(), hashlib.sha256).digest()
        self.assertEqual(signature, base64.urlsafe_b64encode(expected).rstrip(b'=').decode())

    def test_refuses_a_lifetime_the_server_would(self):
        for seconds in ('59', '604801'):
            result = mint('sam', seconds)
            self.assertEqual(result.returncode, 2, seconds)
            self.assertEqual(result.stdout, '')
        self.assertEqual(mint('sam', '604800').returncode, 0)
        typo = mint('sam', 'soon')
        self.assertEqual(typo.returncode, 2)
        self.assertNotIn('Traceback', typo.stderr)

    def test_needs_the_secret_and_a_user(self):
        self.assertEqual(mint('sam', secret='').returncode, 2)
        self.assertEqual(mint().returncode, 2)


if __name__ == '__main__':
    unittest.main()
