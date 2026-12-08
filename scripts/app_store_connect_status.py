#!/usr/bin/env python3
"""Read-only TestFlight status for Night Owl UB (GET requests only).

Reports, without changing anything in App Store Connect:
  * every 1.0.0 build: processing state, expiry, internal/external TestFlight
    state and the Beta App Review submission state;
  * every beta group: internal/external, public-link on/off and limit, which
    builds it carries, and tester counts by invite type and state;
  * per-build TestFlight usage (installs, sessions, crashes, feedback) and the
    newest tester feedback (screenshot and crash submissions: date, build,
    device, iOS version and the tester's comment);
  * optionally, Apple's errors/warnings/infos for one build upload (the
    ITMS-9xxxx messages shown after an upload): pass --build-upload-id, or
    --upload-state with the uploader's direct-upload-state.json.

Tester names/emails and the public join link are never printed: groups are
reported as counts and booleans, and feedback carries only the tester-written
comment. The App Store Connect key is the same
owner-approved .p8 the uploader uses (outside Git, mode 0600); the transport
and JWT signer are reused from scripts/app_store_connect_upload.py.

Usage:
  python3 scripts/app_store_connect_status.py \
    --key "$HOME/<private folder>/AuthKey_<KEYID>.p8" --key-id <KEYID> --issuer <ISSUER> \
    [--upload-state build/ios-signing/<candidate>/direct-upload-state.json]
"""
import argparse
from collections import Counter
import importlib.util
import json
from pathlib import Path
import sys
from urllib.parse import urlencode

ROOT = Path(__file__).resolve().parents[1]
_spec = importlib.util.spec_from_file_location(
    'asc_upload_for_status', ROOT / 'scripts/app_store_connect_upload.py')
upload = importlib.util.module_from_spec(_spec)
_spec.loader.exec_module(upload)

APP_ID = upload.APP_ID
VERSION = upload.VERSION
MAX_PAGES = 20
INVITE_GROUP = 'Night Owl Early Access'
INVITE_TEMPLATE = ROOT / 'docs/app-store/metadata/testflight/mn/tester-invite.txt'
INVITE_OUT = ROOT / 'build/tester-invite-with-link.txt'  # build/ is git-ignored
INVITE_PLACEHOLDER = '<TESTFLIGHT_LINK>'

# Human-readable meaning of Apple's enum values (Mongolian, for the owner).
EXTERNAL_MEANING = {
    'PROCESSING': 'Apple боловсруулж байна',
    'PROCESSING_EXCEPTION': 'Боловсруулалт амжилтгүй',
    'MISSING_EXPORT_COMPLIANCE': 'Шифрлэлтийн асуулгад хариулаагүй',
    'READY_FOR_BETA_TESTING': 'Гадны тестэд бэлэн (бүлэгт нэмэхэд шууд орно)',
    'IN_BETA_TESTING': 'Гадны тестерүүдэд нээлттэй',
    'EXPIRED': 'Хугацаа дууссан',
    'READY_FOR_BETA_SUBMISSION': 'Review-д илгээгээгүй',
    'IN_EXPORT_COMPLIANCE_REVIEW': 'Шифрлэлтийн review-д',
    'WAITING_FOR_BETA_REVIEW': 'Beta App Review хүлээж байна',
    'IN_BETA_REVIEW': 'Beta App Review явагдаж байна',
    'BETA_REJECTED': 'Beta App Review татгалзсан',
    'BETA_APPROVED': 'Beta App Review зөвшөөрсөн',
}
REVIEW_MEANING = {
    'WAITING_FOR_REVIEW': 'Хүлээгдэж байна',
    'IN_REVIEW': 'Шалгаж байна',
    'REJECTED': 'Татгалзсан',
    'APPROVED': 'Зөвшөөрсөн',
}


class ReadOnlyClient:
    """Wraps the uploader client and refuses anything but GET."""

    def __init__(self, client):
        self._client = client

    def get(self, path, **query):
        upload.require(path.startswith('/v1/'), 'Invalid API path.')
        full = path + ('?' + urlencode(query) if query else '')
        return self._client.call('GET', full)

    def get_all(self, path, **query):
        """Follow `links.next` (same host, /v1/ path) up to MAX_PAGES pages."""
        page = self.get(path, **query)
        data, included = list(page.get('data', [])), list(page.get('included', []))
        pages = 1
        while page.get('links', {}).get('next'):
            upload.require(pages < MAX_PAGES, 'Too many pages; stopped safely.')
            parsed = upload.validate_url(page['links']['next'], api=True)
            nxt = parsed.path + ('?' + parsed.query if parsed.query else '')
            page = self._client.call('GET', nxt)
            data += page.get('data', [])
            included += page.get('included', [])
            pages += 1
        total = page.get('meta', {}).get('paging', {}).get('total')
        return data, included, total


def _rel_id(item, name):
    rel = (item.get('relationships') or {}).get(name) or {}
    data = rel.get('data')
    return data.get('id') if isinstance(data, dict) else None


def build_report(api):
    builds, included, _ = api.get_all('/v1/builds', **{
        'filter[app]': APP_ID,
        'filter[preReleaseVersion.version]': VERSION,
        'include': 'buildBetaDetail,betaAppReviewSubmission',
        'sort': '-uploadedDate',
        'limit': 50,
    })
    by_key = {(i.get('type'), i.get('id')): i.get('attributes') or {} for i in included}
    rows = []
    for build in builds:
        attrs = build.get('attributes') or {}
        detail = by_key.get(('buildBetaDetails', _rel_id(build, 'buildBetaDetail')), {})
        review = by_key.get(('betaAppReviewSubmissions', _rel_id(build, 'betaAppReviewSubmission')), {})
        external = detail.get('externalBuildState')
        review_state = review.get('betaReviewState')
        rows.append({
            'build': attrs.get('version'),
            'build_id': build.get('id'),
            'uploaded': attrs.get('uploadedDate'),
            'processing': attrs.get('processingState'),
            'expired': attrs.get('expired'),
            'expires': attrs.get('expirationDate'),
            'internal_state': detail.get('internalBuildState'),
            'external_state': external,
            'external_meaning': EXTERNAL_MEANING.get(external, external),
            'beta_review_state': review_state,
            'beta_review_meaning': REVIEW_MEANING.get(review_state, review_state),
            'beta_review_submitted': review.get('submittedDate'),
        })
    rows.sort(key=lambda r: int(r['build']) if str(r['build']).isdigit() else -1)
    return rows


FEEDBACK_LATEST = 15
COMMENT_LIMIT = 500


def build_usage(api, build_id):
    """Sum Apple's betaBuildUsages metrics (installs, sessions, crashes, feedback)."""
    doc = api.get('/v1/builds/' + upload.identifier(build_id) + '/metrics/betaBuildUsages')
    totals = Counter()
    for series in doc.get('data', []):
        for point in series.get('dataPoints', []) or []:
            for name, value in (point.get('values') or {}).items():
                if isinstance(value, (int, float)) and not isinstance(value, bool):
                    totals[name] += value
    return dict(totals)


def _feedback_items(api, kind, path, build_numbers):
    try:
        items, _, total = api.get_all(path, limit=50, include='build')
    except upload.UploadError:
        items, _, total = api.get_all(path, limit=50)
    rows = []
    for item in items:
        attrs = item.get('attributes') or {}
        comment = attrs.get('comment')
        rows.append({
            'type': kind,
            'created': attrs.get('createdDate'),
            'build': build_numbers.get(_rel_id(item, 'build'), _rel_id(item, 'build')),
            'device': attrs.get('deviceModel'),
            'os': attrs.get('osVersion'),
            # Tester-written text only; tester e-mail and name are never copied.
            'comment': comment[:COMMENT_LIMIT] if isinstance(comment, str) else None,
        })
    return rows, (total if isinstance(total, int) else len(rows))


def feedback_report(api, build_numbers):
    base = '/v1/apps/' + APP_ID
    screenshots, screenshot_total = _feedback_items(
        api, 'screenshot', base + '/betaFeedbackScreenshotSubmissions', build_numbers)
    crashes, crash_total = _feedback_items(
        api, 'crash', base + '/betaFeedbackCrashSubmissions', build_numbers)
    latest = sorted(screenshots + crashes, key=lambda r: r['created'] or '', reverse=True)
    return {'screenshot_total': screenshot_total, 'crash_total': crash_total,
            'latest': latest[:FEEDBACK_LATEST]}


def upload_id_from_state(path):
    """The build-upload id saved by the uploader in a direct-upload-state.json."""
    upload.require(path.is_file() and not path.is_symlink(),
                   'Upload state must be a regular file.')
    try:
        data = json.loads(path.read_text())
    except (OSError, ValueError):
        raise upload.UploadError('Upload state is not readable JSON.') from None
    upload.require(isinstance(data, dict) and data.get('app_id') == APP_ID,
                   'Upload state belongs to a different app.')
    upload.require(data.get('upload_id'), 'Upload state has no build-upload id yet.')
    return upload.identifier(data['upload_id'])


def _key_names(value):
    return sorted(str(key)[:60] for key in value)[:40] if isinstance(value, dict) else []


def build_upload_report(api, upload_id):
    """Apple's errors/warnings/infos for one build upload (ITMS-9xxxx messages)."""
    doc = api.get('/v1/buildUploads/' + upload.identifier(upload_id))
    data = doc.get('data') if isinstance(doc, dict) else None
    attrs = data.get('attributes') if isinstance(data, dict) else None
    attrs = attrs if isinstance(attrs, dict) else {}
    details = attrs.get('state')
    notes = upload.upload_notes(details)
    row = {
        'id': upload_id,
        'version': attrs.get('cfBundleShortVersionString'),
        'build': attrs.get('cfBundleVersion'),
        'uploaded': attrs.get('uploadedDate'),
        'state': details.get('state') if isinstance(details, dict) else (
            details if isinstance(details, str) else None),
        **{kind: notes.get(kind, []) for kind in upload.NOTE_LISTS},
    }
    if not notes:
        # Nothing recognised (or nothing reported): show only the key names
        # Apple returned, so a different layout can be found without values.
        row['state_keys'] = _key_names(details)
        row['attribute_keys'] = _key_names(attrs)
        for kind in upload.NOTE_LISTS:
            items = details.get(kind) if isinstance(details, dict) else None
            for item in items[:upload.MAX_NOTES] if isinstance(items, list) else []:
                if isinstance(item, dict) and item:
                    row.setdefault('unparsed_item_keys', {}).setdefault(kind, _key_names(item))
    return row


def write_invite(groups, template=INVITE_TEMPLATE, out=INVITE_OUT):
    """Fill the tester invitation with the Early Access public link.

    The link goes only into a git-ignored file for the owner to copy; it is
    never printed. Returns the written path.
    """
    links = [((g.get('attributes') or {}).get('publicLink') or '') for g in groups
             if (g.get('attributes') or {}).get('name') == INVITE_GROUP
             and (g.get('attributes') or {}).get('isInternalGroup') is False]
    upload.require(len(links) == 1, 'Night Owl Early Access group not found.')
    link = links[0]
    upload.require(link.startswith('https://testflight.apple.com/join/') and
                   all(c.isalnum() or c in ':/._-' for c in link),
                   'Night Owl Early Access has no valid public link.')
    text = template.read_text()
    upload.require(INVITE_PLACEHOLDER in text, 'Invitation template has no link placeholder.')
    out.parent.mkdir(parents=True, exist_ok=True)
    out.write_text(text.replace(INVITE_PLACEHOLDER, link))
    return out


def public_link_usage(api, gid, attrs):
    if attrs.get('isInternalGroup') or not attrs.get('publicLinkEnabled'):
        return {}
    try:
        doc = api.get('/v1/betaGroups/' + gid + '/metrics/publicLinkUsages')
    except upload.UploadError as error:
        return {'public_link_usage_error': str(error)}
    totals = Counter()
    for series in doc.get('data', []):
        for point in series.get('dataPoints', []) or []:
            for name, value in (point.get('values') or {}).items():
                if isinstance(value, (int, float)) and not isinstance(value, bool):
                    totals[name] += value
    return {'public_link_usage': dict(totals)}


def group_report(api, build_numbers, groups=None):
    if groups is None:
        groups, _, _ = api.get_all('/v1/betaGroups', **{'filter[app]': APP_ID, 'limit': 50})
    report = []
    for group in groups:
        gid = upload.identifier(group.get('id'))
        attrs = group.get('attributes') or {}
        group_builds, _, _ = api.get_all('/v1/betaGroups/' + gid + '/builds', limit=50)
        testers, _, total = api.get_all('/v1/betaGroups/' + gid + '/betaTesters', limit=200)
        invite = Counter((t.get('attributes') or {}).get('inviteType') or 'UNKNOWN' for t in testers)
        state = Counter((t.get('attributes') or {}).get('state') or 'UNKNOWN' for t in testers)
        report.append({
            'name': attrs.get('name'),
            'internal': attrs.get('isInternalGroup'),
            'public_link_enabled': attrs.get('publicLinkEnabled'),
            'public_link_present': bool(attrs.get('publicLink')),
            'public_link_limit_enabled': attrs.get('publicLinkLimitEnabled'),
            'public_link_limit': attrs.get('publicLinkLimit'),
            'all_builds': attrs.get('hasAccessToAllBuilds'),
            'builds': sorted(
                (build_numbers.get(b.get('id'), b.get('id')) for b in group_builds),
                key=lambda v: int(v) if str(v).isdigit() else -1),
            'testers_total': total if isinstance(total, int) else len(testers),
            'testers_by_invite_type': dict(invite),
            'testers_by_state': dict(state),
            # Public-link testers are anonymous and are not returned as
            # betaTesters; Apple reports them only through these metrics.
            **public_link_usage(api, gid, attrs),
        })
    return report


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__,
                                     formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument('--key', type=Path, required=True,
                        help='Existing owner-approved App Store Connect .p8 outside Git, mode 0600.')
    parser.add_argument('--key-id', required=True)
    group = parser.add_mutually_exclusive_group(required=True)
    group.add_argument('--issuer')
    group.add_argument('--individual', action='store_true')
    parser.add_argument('--write-invite', action='store_true',
                        help='Write the tester invitation with the public link to '
                             'build/tester-invite-with-link.txt (git-ignored; link not printed).')
    notes = parser.add_mutually_exclusive_group()
    notes.add_argument('--build-upload-id',
                       help="Also print Apple's errors/warnings/infos for this build upload.")
    notes.add_argument('--upload-state', type=Path,
                       help='Same, taking the build-upload id from a direct-upload-state.json '
                            'written by the uploader (the file is only read).')
    args = parser.parse_args(argv)
    try:
        # Resolve the requested build upload before the key is read or Apple is contacted.
        upload_id = (upload_id_from_state(args.upload_state) if args.upload_state
                     else upload.identifier(args.build_upload_id) if args.build_upload_id else None)
        signer = upload.JWTSigner(args.key, args.key_id, args.issuer, args.individual)
        api = ReadOnlyClient(upload.Client(upload.CurlTransport(), signer))
        builds = build_report(api)
        numbers = {b['build_id']: b['build'] for b in builds}
        result = {'app_id': APP_ID, 'version': VERSION, 'read_only': True, 'builds': builds}
        for row in builds:
            try:
                row['usage'] = build_usage(api, row['build_id'])
            except upload.UploadError as error:
                row['usage_error'] = str(error)
        try:
            result['feedback'] = feedback_report(api, numbers)
        except upload.UploadError as error:
            # Older keys/roles may not reach the TestFlight feedback endpoints.
            result['feedback_error'] = str(error)
        try:
            groups, _, _ = api.get_all('/v1/betaGroups', **{'filter[app]': APP_ID, 'limit': 50})
            result['beta_groups'] = group_report(api, numbers, groups)
            if args.write_invite:
                written = write_invite(groups, INVITE_TEMPLATE, INVITE_OUT)
                result['invite_file'] = str(written.relative_to(ROOT)) if ROOT in written.parents else str(written)
        except upload.UploadError as error:
            # A key whose role cannot list groups/testers still reports builds.
            result['beta_groups_error'] = str(error)
        if upload_id:
            try:
                result['build_upload'] = build_upload_report(api, upload_id)
            except upload.UploadError as error:
                result['build_upload_error'] = str(error)
        print(json.dumps(result, indent=2, ensure_ascii=False))
        return 0
    except upload.UploadError as error:
        print('Stopped: ' + str(error))
        return 1
    except Exception:
        print('Stopped safely after an unexpected error. No credential or response payload was logged.')
        return 1


if __name__ == '__main__':
    sys.exit(main())
