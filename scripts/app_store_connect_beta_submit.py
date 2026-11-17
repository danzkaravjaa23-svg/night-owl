#!/usr/bin/env python3
"""Add Night Owl UB 1.0.0 (5) to "Night Owl Early Access" and submit it for Beta App Review.

The targets are fixed in this file: one build and one external group.
Every request is checked before anything changes (app, version, build
number, processing state, export compliance, saved What to Test text, group
name and type). Without --apply, the script does a dry run: it makes GET
requests only and prints the plan. With --apply, it makes at most these two
writes, and skips each one that is already done:

  POST /v1/betaGroups/<group>/relationships/builds   (add build 5 to the group)
  POST /v1/betaAppReviewSubmissions                  (submit build 5 for review)

Testers are never added, removed or e-mailed by this script, and the public
link is neither printed nor changed. The App Store Connect key is the same
owner-approved .p8 the uploader uses (outside Git, mode 0600).
"""
import argparse
import importlib.util
import json
from pathlib import Path
import sys
from urllib.parse import urlencode

ROOT = Path(__file__).resolve().parents[1]
_spec = importlib.util.spec_from_file_location(
    'asc_upload_for_beta_submit', ROOT / 'scripts/app_store_connect_upload.py')
upload = importlib.util.module_from_spec(_spec)
_spec.loader.exec_module(upload)

APP_ID = upload.APP_ID
VERSION = '1.0.0'
BUILD_NUMBER = '5'
BUILD_ID = '9e6ce637-c2f9-4aa9-b4b0-129363e85c02'
GROUP_ID = '7222927f-9055-4e7d-8bd9-e6f7e380caad'
GROUP_NAME = 'Night Owl Early Access'

# External states that mean export compliance is done and the build is
# eligible for (or already past) Beta App Review.
SUBMITTABLE = {'READY_FOR_BETA_SUBMISSION'}
ALREADY_SUBMITTED = {'WAITING_FOR_BETA_REVIEW', 'IN_BETA_REVIEW', 'BETA_APPROVED',
                     'READY_FOR_BETA_TESTING', 'IN_BETA_TESTING'}
GROUP_ADD_PATH = '/v1/betaGroups/' + GROUP_ID + '/relationships/builds'
SUBMIT_PATH = '/v1/betaAppReviewSubmissions'


def group_add_body():
    return {'data': [{'type': 'builds', 'id': BUILD_ID}]}


def submit_body():
    return {'data': {'type': 'betaAppReviewSubmissions', 'relationships': {
        'build': {'data': {'type': 'builds', 'id': BUILD_ID}}}}}


class ApiClient:
    """GETs anywhere under /v1/; writes only to the two fixed paths above."""

    def __init__(self, transport, signer):
        self.transport, self.signer = transport, signer
        self.writes = []

    def _call(self, method, path, body=None):
        upload.require(path.startswith('/v1/'), 'Invalid API path.')
        headers = {'Authorization': 'Bearer ' + self.signer.token(method, path),
                   'Content-Type': 'application/json'}
        payload = json.dumps(body).encode() if body is not None else b''
        raw = self.transport.request(method, upload.API + path, headers, payload, api=True)
        if not raw or not raw.strip():
            return {}  # 204 No Content
        try:
            return json.loads(raw)
        except (ValueError, UnicodeError):
            raise upload.UploadError('Apple returned invalid JSON.') from None

    def get(self, path, **query):
        return self._call('GET', path + ('?' + urlencode(query) if query else ''))

    def add_build_to_group(self):
        self.writes.append(GROUP_ADD_PATH)
        return self._call('POST', GROUP_ADD_PATH, group_add_body())

    def submit_for_review(self):
        self.writes.append(SUBMIT_PATH)
        return self._call('POST', SUBMIT_PATH, submit_body())


def _rel_id(item, name):
    data = ((item.get('relationships') or {}).get(name) or {}).get('data')
    return data.get('id') if isinstance(data, dict) else None


def build_state(api):
    doc = api.get('/v1/builds/' + BUILD_ID,
                  include='app,preReleaseVersion,buildBetaDetail,betaAppReviewSubmission')
    build = doc.get('data') or {}
    included = {(i.get('type'), i.get('id')): i.get('attributes') or {}
                for i in doc.get('included', [])}
    attrs = build.get('attributes') or {}
    pre = included.get(('preReleaseVersions', _rel_id(build, 'preReleaseVersion')), {})
    detail = included.get(('buildBetaDetails', _rel_id(build, 'buildBetaDetail')), {})
    review_id = _rel_id(build, 'betaAppReviewSubmission')
    review = included.get(('betaAppReviewSubmissions', review_id), {})
    return {
        'id': build.get('id'),
        'app_id': _rel_id(build, 'app'),
        'version': pre.get('version'),
        'platform': pre.get('platform'),
        'build': attrs.get('version'),
        'processing': attrs.get('processingState'),
        'expired': attrs.get('expired'),
        'external_state': detail.get('externalBuildState'),
        'beta_review_state': review.get('betaReviewState') if review_id else None,
        'has_review_submission': bool(review_id),
    }


def preflight(api):
    state = build_state(api)
    upload.require(state['id'] == BUILD_ID and state['app_id'] == APP_ID,
                   'Build does not belong to Night Owl UB; stopped before any change.')
    upload.require(state['version'] == VERSION and state['build'] == BUILD_NUMBER and
                   state['platform'] in (None, 'IOS'),
                   'Build is not iOS 1.0.0 (5); stopped before any change.')
    upload.require(state['processing'] == 'VALID' and state['expired'] is False,
                   'Build 5 is not VALID or has expired; stopped before any change.')
    upload.require(state['external_state'] != 'MISSING_EXPORT_COMPLIANCE',
                   'Build 5 still needs the export-compliance answer in App Store Connect.')
    upload.require(state['external_state'] in SUBMITTABLE | ALREADY_SUBMITTED,
                   'Build 5 external state is ' + str(state['external_state']) +
                   '; stopped before any change.')

    locs = api.get('/v1/builds/' + BUILD_ID + '/betaBuildLocalizations', limit=50)
    upload.require(any(((l.get('attributes') or {}).get('whatsNew') or '').strip()
                       for l in locs.get('data', [])),
                   'Build 5 has no saved What to Test text; stopped before any change.')

    group = api.get('/v1/betaGroups/' + GROUP_ID, include='app').get('data') or {}
    gattrs = group.get('attributes') or {}
    upload.require(group.get('id') == GROUP_ID and gattrs.get('name') == GROUP_NAME and
                   gattrs.get('isInternalGroup') is False and _rel_id(group, 'app') == APP_ID,
                   'Target group is not the external Night Owl Early Access group; stopped.')

    members = api.get('/v1/betaGroups/' + GROUP_ID + '/builds', limit=200)
    upload.require(not members.get('links', {}).get('next'),
                   'Unexpected group build pagination; stopped before any change.')
    in_group = any(b.get('id') == BUILD_ID for b in members.get('data', []))
    return state, in_group


def run(api, apply):
    state, in_group = preflight(api)
    needs_submit = not state['has_review_submission'] and state['external_state'] in SUBMITTABLE
    plan = {
        'build': VERSION + ' (' + BUILD_NUMBER + ')',
        'group': GROUP_NAME,
        'before': {'in_group': in_group, 'external_state': state['external_state'],
                   'beta_review_state': state['beta_review_state']},
        'add_to_group': not in_group,
        'submit_for_review': needs_submit,
        'applied': False,
    }
    if not apply:
        plan['note'] = 'Dry run only. Re-run with --apply to make these changes.'
        return plan
    steps = []
    if not in_group:
        api.add_build_to_group()
        steps.append('Build 5 Night Owl Early Access бүлэгт нэмэгдлээ.')
    if needs_submit:
        api.submit_for_review()
        steps.append('Build 5 Beta App Review-д илгээгдлээ.')
    after = build_state(api)
    plan.update({
        'applied': True,
        'steps': steps or ['Өөрчлөх зүйл байсангүй: бүгд аль хэдийн хийгдсэн.'],
        'after': {'external_state': after['external_state'],
                  'beta_review_state': after['beta_review_state']},
    })
    return plan


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__,
                                     formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument('--key', type=Path, required=True,
                        help='Existing owner-approved App Store Connect .p8 outside Git, mode 0600.')
    parser.add_argument('--key-id', required=True)
    group = parser.add_mutually_exclusive_group(required=True)
    group.add_argument('--issuer')
    group.add_argument('--individual', action='store_true')
    parser.add_argument('--apply', action='store_true',
                        help='Make the two fixed changes (otherwise dry run).')
    args = parser.parse_args(argv)
    api = None
    try:
        signer = upload.JWTSigner(args.key, args.key_id, args.issuer, args.individual)
        api = ApiClient(upload.CurlTransport(), signer)
        print(json.dumps(run(api, args.apply), indent=2, ensure_ascii=False))
        return 0
    except upload.UploadError as error:
        done = ', '.join(api.writes) if api and api.writes else 'none'
        print('Stopped: ' + str(error) + ' Writes attempted: ' + done + '.')
        return 1
    except Exception:
        done = ', '.join(api.writes) if api and api.writes else 'none'
        print('Stopped safely after an unexpected error. No credential was logged. '
              'Writes attempted: ' + done + '.')
        return 1


if __name__ == '__main__':
    sys.exit(main())
