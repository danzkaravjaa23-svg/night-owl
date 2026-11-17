import importlib.util
import io
import json
from contextlib import redirect_stdout
from pathlib import Path
import unittest
from unittest.mock import patch

ROOT = Path(__file__).resolve().parents[3]
spec = importlib.util.spec_from_file_location('asc_beta_submit', ROOT / 'scripts/app_store_connect_beta_submit.py')
bs = importlib.util.module_from_spec(spec)
spec.loader.exec_module(bs)


def build_doc(external='READY_FOR_BETA_SUBMISSION', review=None, version='5', pre='1.0.0',
              app=None, processing='VALID'):
    rel = {
        'app': {'data': {'type': 'apps', 'id': app or bs.APP_ID}},
        'preReleaseVersion': {'data': {'type': 'preReleaseVersions', 'id': 'pre1'}},
        'buildBetaDetail': {'data': {'type': 'buildBetaDetails', 'id': 'd5'}},
        'betaAppReviewSubmission': {'data': {'type': 'betaAppReviewSubmissions', 'id': 'r5'} if review else None},
    }
    included = [
        {'type': 'preReleaseVersions', 'id': 'pre1', 'attributes': {'version': pre, 'platform': 'IOS'}},
        {'type': 'buildBetaDetails', 'id': 'd5', 'attributes': {'externalBuildState': external}},
    ]
    if review:
        included.append({'type': 'betaAppReviewSubmissions', 'id': 'r5',
                         'attributes': {'betaReviewState': review}})
    return {'data': {'type': 'builds', 'id': bs.BUILD_ID, 'relationships': rel,
                     'attributes': {'version': version, 'processingState': processing, 'expired': False}},
            'included': included}


class FakeTransport:
    """Simulates App Store Connect; POSTs flip the build into the group/review."""

    def __init__(self, build=None, in_group=False, whats_new='Test the new splash.',
                 group_name='Night Owl Early Access', internal=False):
        self.build = build or build_doc()
        self.in_group, self.whats_new = in_group, whats_new
        self.group_name, self.internal = group_name, internal
        self.calls = []

    def request(self, method, url, headers=None, body=b'', api=False):
        self.assertions(method, url, headers, api)
        path = url[len(bs.upload.API):]
        self.calls.append((method, path.split('?')[0], json.loads(body) if body else None))
        if method == 'GET' and path.startswith('/v1/builds/' + bs.BUILD_ID + '/betaBuildLocalizations'):
            return json.dumps({'data': [{'attributes': {'locale': 'en-US', 'whatsNew': self.whats_new}}]}).encode()
        if method == 'GET' and path.startswith('/v1/builds/' + bs.BUILD_ID):
            return json.dumps(self.build).encode()
        if method == 'GET' and path.startswith('/v1/betaGroups/' + bs.GROUP_ID + '/builds'):
            data = [{'type': 'builds', 'id': 'b3'}] + ([{'type': 'builds', 'id': bs.BUILD_ID}] if self.in_group else [])
            return json.dumps({'data': data, 'links': {}}).encode()
        if method == 'GET' and path.startswith('/v1/betaGroups/' + bs.GROUP_ID):
            return json.dumps({'data': {'type': 'betaGroups', 'id': bs.GROUP_ID,
                                        'attributes': {'name': self.group_name, 'isInternalGroup': self.internal,
                                                       'publicLink': 'https://testflight.apple.com/join/SECRET'},
                                        'relationships': {'app': {'data': {'type': 'apps', 'id': bs.APP_ID}}}}}).encode()
        if method == 'POST' and path == bs.GROUP_ADD_PATH:
            self.in_group = True
            return b''  # 204 No Content
        if method == 'POST' and path == bs.SUBMIT_PATH:
            self.build = build_doc(external='WAITING_FOR_BETA_REVIEW', review='WAITING_FOR_REVIEW')
            return json.dumps({'data': {'type': 'betaAppReviewSubmissions', 'id': 'r5'}}).encode()
        raise AssertionError('unexpected ' + method + ' ' + path)

    @staticmethod
    def assertions(method, url, headers, api):
        assert api is True and url.startswith(bs.upload.API + '/v1/')
        assert headers['Authorization'].startswith('Bearer ')


class FakeSigner:
    def token(self, method, path):
        return 'jwt'


def writes(transport):
    return [(m, p, b) for m, p, b in transport.calls if m != 'GET']


class BetaSubmitTests(unittest.TestCase):
    def test_dry_run_makes_no_writes(self):
        t = FakeTransport()
        plan = bs.run(bs.ApiClient(t, FakeSigner()), apply=False)
        self.assertEqual(writes(t), [])
        self.assertTrue(plan['add_to_group'] and plan['submit_for_review'])
        self.assertFalse(plan['applied'])

    def test_apply_adds_to_group_then_submits_with_fixed_bodies(self):
        t = FakeTransport()
        plan = bs.run(bs.ApiClient(t, FakeSigner()), apply=True)
        self.assertEqual(writes(t), [
            ('POST', bs.GROUP_ADD_PATH, {'data': [{'type': 'builds', 'id': bs.BUILD_ID}]}),
            ('POST', bs.SUBMIT_PATH, {'data': {'type': 'betaAppReviewSubmissions', 'relationships': {
                'build': {'data': {'type': 'builds', 'id': bs.BUILD_ID}}}}}),
        ])
        self.assertEqual(plan['after']['beta_review_state'], 'WAITING_FOR_REVIEW')

    def test_apply_is_idempotent(self):
        t = FakeTransport(build=build_doc(external='WAITING_FOR_BETA_REVIEW', review='WAITING_FOR_REVIEW'),
                          in_group=True)
        plan = bs.run(bs.ApiClient(t, FakeSigner()), apply=True)
        self.assertEqual(writes(t), [])
        self.assertFalse(plan['add_to_group'] or plan['submit_for_review'])

    def test_preflight_mismatches_stop_before_any_write(self):
        cases = [
            FakeTransport(build=build_doc(version='4')),
            FakeTransport(build=build_doc(pre='1.0.1')),
            FakeTransport(build=build_doc(app='999')),
            FakeTransport(build=build_doc(processing='PROCESSING')),
            FakeTransport(build=build_doc(external='MISSING_EXPORT_COMPLIANCE')),
            FakeTransport(whats_new='  '),
            FakeTransport(group_name='Night Owl Internal'),
            FakeTransport(internal=True),
        ]
        for t in cases:
            with self.subTest(t=t.calls):
                with self.assertRaises(bs.upload.UploadError):
                    bs.run(bs.ApiClient(t, FakeSigner()), apply=True)
                self.assertEqual(writes(t), [])

    def test_main_reports_attempted_writes_on_failure(self):
        t = FakeTransport()
        original = t.request

        def failing(method, url, headers=None, body=b'', api=False):
            if method == 'POST' and url.endswith(bs.SUBMIT_PATH):
                raise bs.upload.UploadError('Apple request returned HTTP 403 (FORBIDDEN_ERROR).')
            return original(method, url, headers, body, api)

        t.request = failing
        out = io.StringIO()
        with patch.object(bs.upload, 'JWTSigner', lambda *a, **k: FakeSigner()), \
                patch.object(bs.upload, 'CurlTransport', lambda: t), redirect_stdout(out):
            code = bs.main(['--key', '/x.p8', '--key-id', 'K', '--issuer', 'I', '--apply'])
        self.assertEqual(code, 1)
        self.assertIn('403', out.getvalue())
        self.assertIn(bs.GROUP_ADD_PATH, out.getvalue())
        self.assertNotIn('SECRET', out.getvalue())

    def test_output_never_contains_public_link(self):
        t = FakeTransport()
        out = io.StringIO()
        with patch.object(bs.upload, 'JWTSigner', lambda *a, **k: FakeSigner()), \
                patch.object(bs.upload, 'CurlTransport', lambda: t), redirect_stdout(out):
            code = bs.main(['--key', '/x.p8', '--key-id', 'K', '--issuer', 'I', '--apply'])
        self.assertEqual(code, 0, out.getvalue())
        self.assertNotIn('SECRET', out.getvalue())
        self.assertIn('WAITING_FOR_REVIEW', out.getvalue())


if __name__ == '__main__':
    unittest.main()
