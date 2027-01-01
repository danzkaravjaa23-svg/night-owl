"""Checks a built Android app (.aab or .apk) before it is given to anyone.

    python tools/deployment/android_verify.py <file> [--certificate upload_certificate.pem]

Fails when the app asks for a permission that is not on the list below (a
plugin can add one by itself, and Google Play wants some of them declared),
when a native library cannot be loaded on phones with 16 KB memory pages
(Google Play refuses those), when one of them still carries its debugging data,
when code for a kind of phone is missing, or when the file is not signed with
the given certificate.
"""
import argparse
import hashlib
import re
import ssl
import struct
import subprocess
import sys
import zipfile

# What the app uses, and what its plugins bring along.
ALLOWED = {
    'INTERNET', 'CAMERA', 'RECORD_AUDIO', 'VIBRATE',
    'ACCESS_FINE_LOCATION', 'ACCESS_COARSE_LOCATION',
    'ACCESS_NETWORK_STATE', 'WAKE_LOCK', 'MODIFY_AUDIO_SETTINGS',
    'BLUETOOTH',  # calls with a headset, up to Android 11
    'FOREGROUND_SERVICE', 'FOREGROUND_SERVICE_MICROPHONE',  # a call's microphone with the screen off
    'USE_BIOMETRIC', 'USE_FINGERPRINT',  # flutter_secure_storage
    'POST_NOTIFICATIONS',  # the notice of a call that goes on outside the app
    'DUMP',  # not asked for: what others need to start profileinstaller
}
PAGE = 16 * 1024


def permissions(manifest):
    """Names in a compiled manifest: UTF-8 in a bundle, often UTF-16 in an APK."""
    text = manifest.decode('utf-8', 'ignore') + manifest.decode('utf-16-le', 'ignore')
    text += manifest[1:].decode('utf-16-le', 'ignore')
    names = set(re.findall(r'android\.permission\.([A-Z_]+)', text))
    if 'com.google.android.gms.permission.AD_ID' in text:
        names.add('AD_ID')
    return names


def load_alignment(library):
    """The smallest alignment of the parts of a 64-bit library that are loaded."""
    if library[:4] != b'\x7fELF' or library[4] != 2:
        return None
    offset = struct.unpack_from('<Q', library, 32)[0]
    size, count = struct.unpack_from('<HH', library, 54)
    aligned = [
        struct.unpack_from('<Q', library, offset + i * size + 48)[0]
        for i in range(count)
        if struct.unpack_from('<I', library, offset + i * size)[0] == 1
    ]
    return min(aligned) if aligned else None


def debugging_data(library):
    """Whether a library still holds what belongs in the symbols file."""
    if library[:4] != b'\x7fELF':
        return False
    if library[4] == 2:
        offset = struct.unpack_from('<Q', library, 40)[0]
        size, count, names = struct.unpack_from('<HHH', library, 58)
        at, layout = 24, '<QQ'
    else:
        offset = struct.unpack_from('<I', library, 32)[0]
        size, count, names = struct.unpack_from('<HHH', library, 46)
        at, layout = 16, '<II'
    if not offset or names >= count:
        return False
    start, length = struct.unpack_from(layout, library, offset + names * size + at)
    sections = library[start:start + length].split(b'\0')
    return b'.debug_info' in sections or b'.symtab' in sections


def signer(path):
    """SHA-256 of the certificate that signed a bundle, or None."""
    done = subprocess.run(['keytool', '-printcert', '-jarfile', path],
                          capture_output=True, text=True, errors='replace')
    found = re.search(r'SHA256:\s*([0-9A-F:]{95})', done.stdout)
    return found[1].replace(':', '').lower() if found else None


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument('file')
    parser.add_argument('--certificate')
    options = parser.parse_args()
    bundle = options.file.endswith('.aab')
    problems = []
    with zipfile.ZipFile(options.file) as archive:
        names = archive.namelist()
        manifest = archive.read(
            'base/manifest/AndroidManifest.xml' if bundle else 'AndroidManifest.xml')
        asked = permissions(manifest)
        print('permissions:', ', '.join(sorted(asked)))
        for name in sorted(asked - ALLOWED):
            problems.append(f'asks for {name}: read the rules of Google Play first')

        kinds = {}
        for name in names:
            match = re.fullmatch(r'(?:base/)?lib/([^/]+)/([^/]+\.so)', name)
            if not match:
                continue
            kinds.setdefault(match[1], set()).add(match[2])
            library = archive.read(name)
            if debugging_data(library):
                problems.append(f'{name} still has its debugging data')
            if match[1] in ('arm64-v8a', 'x86_64'):
                alignment = load_alignment(library)
                if alignment is None or alignment < PAGE:
                    problems.append(f'{name} is aligned to {alignment}, not to {PAGE}')
        for kind, libraries in sorted(kinds.items()):
            complete = {'libapp.so', 'libflutter.so'} <= libraries
            print(f'{kind}: {len(libraries)} libraries{"" if complete else ", not complete"}')
        needed = ['arm64-v8a', 'armeabi-v7a', 'x86_64'] if bundle else ['arm64-v8a']
        for kind in needed:
            if not {'libapp.so', 'libflutter.so'} <= kinds.get(kind, set()):
                problems.append(f'the app itself is missing for {kind}')
            if bundle and not any(f'/{kind}/libflutter.so.' in name for name in names
                                  if 'debugsymbols' in name):
                problems.append(f'the symbols for crash reports are missing for {kind}')

        code = sum(archive.getinfo(name).file_size for name in names if name.endswith('.dex'))
        print(f'Java and Kotlin code: {code / 1e6:.1f} MB')

    if options.certificate:
        with open(options.certificate, encoding='ascii') as pem:
            wanted = hashlib.sha256(ssl.PEM_cert_to_DER_cert(pem.read())).hexdigest()
        got = signer(options.file)
        print('signed with the upload key:', got == wanted)
        if got != wanted:
            problems.append('it is not signed with the upload key')

    for problem in problems:
        print('PROBLEM:', problem)
    print('OK' if not problems else 'NOT OK')
    return 1 if problems else 0


if __name__ == '__main__':
    sys.exit(main())
