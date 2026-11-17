import importlib.util
import io
import json
from contextlib import redirect_stdout
from pathlib import Path
import unittest
from unittest.mock import patch

ROOT = Path(__file__).resolve().parents[3]
spec = importlib.util.spec_from_file_location('asc_status', ROOT / 'scripts/app_store_connect_status.py')
status = importlib.util.module_from_spec(spec)
spec.loader.exec_module(status)

SECRET_LINK = 'https://testflight.apple.com/join/SECRET123'
TESTER_EMAIL = 'tester@example.com'


class FakeClient:
    def __init__(self, pages):
        self.pages, self.calls = pages, []

    def call(self, method, path, body=None):
        self.calls.append((method, path))
        for prefix, payload in self.pages:
            if path.startswith(prefix):
                return payload
        raise AssertionError('unexpected path ' + path)


def fixture_pages():
    builds = {
        'data': [
            {'type': 'builds', 'id': 'b5', 'attributes': {'version': '5', 'processingState': 'VALID', 'expired': False},
             'relationships': {'buildBetaDetail': {'data': {'type': 'buildBetaDetails', 'id': 'd5'}},
                               'betaAppReviewSubmission': {'data': None}}},
            {'type': 'builds', 'id': 'b3', 'attributes': {'version': '3', 'processingState': 'VALID', 'expired': False},
             'relationships': {'buildBetaDetail': {'data': {'type': 'buildBetaDetails', 'id': 'd3'}},
                               'betaAppReviewSubmission': {'data': {'type': 'betaAppReviewSubmissions', 'id': 'r3'}}}},
        ],
        'included': [
            {'type': 'buildBetaDetails', 'id': 'd5', 'attributes': {'internalBuildState': 'IN_BETA_TESTING',
                                                                    'externalBuildState': 'READY_FOR_BETA_SUBMISSION'}},
            {'type': 'buildBetaDetails', 'id': 'd3', 'attributes': {'internalBuildState': 'IN_BETA_TESTING',
                                                                    'externalBuildState': 'WAITING_FOR_BETA_REVIEW'}},
            {'type': 'betaAppReviewSubmissions', 'id': 'r3', 'attributes': {'betaReviewState': 'WAITING_FOR_REVIEW',
                                                                            'submittedDate': '2026-11-07T06:08:00Z'}},
        ],
        'links': {},
    }
    groups = {'data': [{'type': 'betaGroups', 'id': 'g-ext', 'attributes': {
        'name': 'Night Owl Early Access', 'isInternalGroup': False, 'publicLinkEnabled': True,
        'publicLink': SECRET_LINK, 'publicLinkLimitEnabled': True, 'publicLinkLimit': 50}}], 'links': {}}
    group_builds = {'data': [{'type': 'builds', 'id': 'b3'}], 'links': {}}
    testers = {'data': [{'type': 'betaTesters', 'id': 't1', 'attributes': {
        'email': TESTER_EMAIL, 'firstName': 'A', 'inviteType': 'PUBLIC_LINK', 'state': 'INSTALLED'}}],
        'links': {}, 'meta': {'paging': {'total': 1, 'limit': 200}}}
    return [
        ('/v1/builds?', builds),
        ('/v1/betaGroups?', groups),
        ('/v1/betaGroups/g-ext/builds', group_builds),
        ('/v1/betaGroups/g-ext/betaTesters', testers),
    ]


class StatusTests(unittest.TestCase):
    def run_main(self, fake):
        out = io.StringIO()
        with patch.object(status.upload, 'JWTSigner', lambda *a, **k: object()), \
                patch.object(status.upload, 'CurlTransport', lambda: object()), \
                patch.object(status.upload, 'Client', lambda transport, signer: fake), \
                redirect_stdout(out):
            code = status.main(['--key', '/nonexistent.p8', '--key-id', 'KEY', '--issuer', 'ISS'])
        return code, out.getvalue()

    def test_reports_review_state_and_groups_read_only(self):
        fake = FakeClient(fixture_pages())
        code, out = self.run_main(fake)
        self.assertEqual(code, 0, out)
        self.assertTrue(all(method == 'GET' for method, _ in fake.calls))
        report = json.loads(out)
        build3 = next(b for b in report['builds'] if b['build'] == '3')
        self.assertEqual(build3['beta_review_state'], 'WAITING_FOR_REVIEW')
        self.assertEqual(build3['external_state'], 'WAITING_FOR_BETA_REVIEW')
        self.assertEqual([b['build'] for b in report['builds']], ['3', '5'])
        group = report['beta_groups'][0]
        self.assertEqual(group['builds'], ['3'])
        self.assertEqual(group['public_link_limit'], 50)
        self.assertEqual(group['testers_total'], 1)
        self.assertEqual(group['testers_by_invite_type'], {'PUBLIC_LINK': 1})

    def test_never_prints_public_link_or_tester_identity(self):
        code, out = self.run_main(FakeClient(fixture_pages()))
        self.assertEqual(code, 0, out)
        self.assertNotIn(SECRET_LINK, out)
        self.assertNotIn('SECRET123', out)
        self.assertNotIn(TESTER_EMAIL, out)

    def test_pagination_rejects_foreign_next_link(self):
        pages = fixture_pages()
        pages[0][1]['links'] = {'next': 'https://evil.example.com/v1/builds?cursor=x'}
        code, out = self.run_main(FakeClient(pages))
        self.assertEqual(code, 1)
        self.assertIn('Stopped', out)

    def test_group_permission_error_still_reports_builds(self):
        class Forbidden(FakeClient):
            def call(self, method, path, body=None):
                if path.startswith('/v1/betaGroups'):
                    raise status.upload.UploadError('Apple request returned HTTP 403 (FORBIDDEN_ERROR).')
                return super().call(method, path, body)

        code, out = self.run_main(Forbidden(fixture_pages()))
        self.assertEqual(code, 0, out)
        report = json.loads(out)
        self.assertEqual(len(report['builds']), 2)
        self.assertIn('403', report['beta_groups_error'])

    def test_write_invite_puts_link_only_in_ignored_file(self):
        import tempfile
        with tempfile.TemporaryDirectory() as tmp:
            out_path = Path(tmp) / 'invite.txt'
            fake = FakeClient(fixture_pages())
            out = io.StringIO()
            with patch.object(status.upload, 'JWTSigner', lambda *a, **k: object()), \
                    patch.object(status.upload, 'CurlTransport', lambda: object()), \
                    patch.object(status.upload, 'Client', lambda transport, signer: fake), \
                    patch.object(status, 'INVITE_OUT', out_path), redirect_stdout(out):
                code = status.main(['--key', '/x.p8', '--key-id', 'K', '--issuer', 'I', '--write-invite'])
            self.assertEqual(code, 0, out.getvalue())
            self.assertNotIn('SECRET123', out.getvalue())
            text = out_path.read_text()
            self.assertIn(SECRET_LINK, text)
            self.assertNotIn(status.INVITE_PLACEHOLDER, text)
            self.assertTrue(all(m == 'GET' for m, _ in fake.calls))

    def test_write_invite_rejects_non_testflight_link(self):
        import tempfile
        groups = [{'attributes': {'name': 'Night Owl Early Access', 'isInternalGroup': False,
                                  'publicLink': 'https://evil.example.com/join/x'}}]
        with tempfile.TemporaryDirectory() as tmp:
            with self.assertRaises(status.upload.UploadError):
                status.write_invite(groups, status.INVITE_TEMPLATE, Path(tmp) / 'o.txt')
            self.assertFalse((Path(tmp) / 'o.txt').exists())

    def test_ignored_invite_output_path(self):
        rel = status.INVITE_OUT.relative_to(ROOT)
        self.assertEqual(rel.parts[0], 'build')

    def test_read_only_client_has_no_write_path(self):
        api = status.ReadOnlyClient(FakeClient(fixture_pages()))
        self.assertFalse(hasattr(api, 'post') or hasattr(api, 'patch') or hasattr(api, 'delete'))


if __name__ == '__main__':
    unittest.main()
