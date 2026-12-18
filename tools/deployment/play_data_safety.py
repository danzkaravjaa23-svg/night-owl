"""Writes docs/play-store/data_safety.csv, the answers for Google Play's form
"Data safety" (Play Console > App content > Data safety > Import from CSV).

    python tools/deployment/play_data_safety.py                 from the list of questions below
    python tools/deployment/play_data_safety.py exported.csv    into a file that the form exported

Better the second way: "Export to CSV" in the form first, fill that file in
here, import it. Then the questions are today's, and a question that is not
answered here is printed. The list below was put together from public sources on
2026-12-18 and has not been tried in the Play Console yet. What each answer
rests on is in docs/play-store/APP_CONTENT.md.
"""
import csv
import pathlib
import sys

PAGE = 'https://nightowl-ub.netlify.app/delete-account.html'
HEADER = ['Question ID (machine readable)', 'Response ID (machine readable)',
          'Response value', 'Answer requirement', 'Human-friendly question label']

# Every kind of data that the form knows, in its order.
TYPES = {
    'PERSONAL': 'NAME EMAIL USER_ACCOUNT ADDRESS PHONE RACE_ETHNICITY POLITICAL_RELIGIOUS '
                'SEXUAL_ORIENTATION_GENDER_IDENTITY OTHER_PERSONAL',
    'FINANCIAL': 'CREDIT_DEBIT_BANK_ACCOUNT_NUMBER PURCHASE_HISTORY CREDIT_SCORE OTHER',
    'LOCATION': 'APPROX_LOCATION PRECISE_LOCATION',
    'SEARCH_AND_BROWSING': 'WEB_BROWSING_HISTORY',
    'EMAIL_AND_TEXT': 'EMAILS SMS_CALL_LOG OTHER_MESSAGES',
    'PHOTOS_AND_VIDEOS': 'PHOTOS VIDEOS',
    'AUDIO': 'AUDIO MUSIC OTHER_AUDIO',
    'HEALTH_AND_FITNESS': 'HEALTH FITNESS',
    'CONTACTS': 'CONTACTS',
    'CALENDAR': 'CALENDAR',
    'APP_PERFORMANCE': 'CRASH_LOGS PERFORMANCE_DIAGNOSTICS OTHER_PERFORMANCE',
    'FILES_AND_DOCS': 'FILES_AND_DOCS',
    'APP_ACTIVITY': 'USER_INTERACTION IN_APP_SEARCH_HISTORY APPS_ON_DEVICE '
                    'USER_GENERATED_CONTENT OTHER_APP_ACTIVITY',
    'IDENTIFIERS': 'DEVICE_ID',
}
PURPOSES = ['APP_FUNCTIONALITY', 'ANALYTICS', 'DEVELOPER_COMMUNICATIONS',
            'FRAUD_PREVENTION_SECURITY', 'ADVERTISING', 'PERSONALIZATION', 'ACCOUNT_MANAGEMENT']

# What leaves the phone: (does everybody have to give it, what it is used for).
# Nothing is "shared": Supabase and LiveKit work for the app, and what people
# show to each other they send themselves.
APP, ACCOUNT, SAFE, ANALYTICS, PERSONAL = (
    'APP_FUNCTIONALITY', 'ACCOUNT_MANAGEMENT', 'FRAUD_PREVENTION_SECURITY',
    'ANALYTICS', 'PERSONALIZATION')
COLLECTED = {
    'NAME': (False, [APP, ACCOUNT]),
    'EMAIL': (True, [APP, ACCOUNT]),
    'USER_ACCOUNT': (True, [APP, ANALYTICS, PERSONAL, ACCOUNT]),
    'PHONE': (False, [APP]),
    'OTHER_PERSONAL': (True, [APP, SAFE]),
    'APPROX_LOCATION': (True, [SAFE]),
    'PRECISE_LOCATION': (False, [APP]),
    'OTHER_MESSAGES': (False, [APP]),
    'PHOTOS': (False, [APP]),
    'VIDEOS': (False, [APP]),
    'AUDIO': (False, [APP]),
    'CONTACTS': (False, [APP, PERSONAL]),
    'PERFORMANCE_DIAGNOSTICS': (True, [APP, SAFE]),
    'FILES_AND_DOCS': (False, [APP]),
    'USER_INTERACTION': (True, [APP, ANALYTICS, PERSONAL]),
    'IN_APP_SEARCH_HISTORY': (True, [APP, SAFE]),
    'USER_GENERATED_CONTENT': (False, [APP, PERSONAL]),
    'OTHER_APP_ACTIVITY': (False, [APP, PERSONAL]),
}
TRUE, FALSE = 'TRUE', 'FALSE'  # as Google's help page writes them


def answers():
    """{(question, response): (value, requirement)} in the order of the form."""
    out = {}

    def put(question, response, value, need='MULTIPLE_CHOICE'):
        out[question, response] = (value, need)

    put('PSL_DATA_COLLECTION_COLLECTS_PERSONAL_DATA', '', TRUE, 'REQUIRED')
    put('PSL_DATA_COLLECTION_ENCRYPTED_IN_TRANSIT', '', TRUE, 'MAYBE_REQUIRED')
    ways = {'USER_ID_PASSWORD', 'OAUTH'}  # email and password; Google and Apple
    for way in ('USER_ID_PASSWORD', 'USER_ID_OTHER_AUTH', 'USER_ID_PASSWORD_OTHER_AUTH',
                'OAUTH', 'OTHER', 'NONE'):
        put('PSL_SUPPORTED_ACCOUNT_CREATION_METHODS', f'PSL_ACM_{way}',
            TRUE if way in ways else '')
    put('PSL_ACM_SPECIFY', '', '', 'MAYBE_REQUIRED')
    put('PSL_ACCOUNT_DELETION_URL', '', PAGE, 'MAYBE_REQUIRED')
    for choice in ('YES', 'NO', 'NO_AUTO_DELETED'):
        put('PSL_SUPPORT_DATA_DELETION_BY_USER', f'DATA_DELETION_{choice}',
            TRUE if choice == 'YES' else '', 'SINGLE_CHOICE')
    put('PSL_DATA_DELETION_URL', '', PAGE, 'MAYBE_REQUIRED')
    for question in ('PSL_DATA_COLLECTION_COMPLIES_FAMILY_POLICY', 'PSL_INDEPENDENTLY_VALIDATED',
                     'PSL_UPI_BADGE_OPT_IN', 'PSL_HAS_OUTSIDE_APP_ACCOUNTS'):
        put(question, '', '', 'OPTIONAL')
    for kind in ('PSL_LOGIN_WITH_OUTSIDE_APP_ID',
                 'PSL_LOGIN_THROUGH_EMPLOYMENT_OR_ENTERPRISE_ACCOUNT',
                 'PSL_OUTSIDE_APP_ACCOUNT_TYPE_OTHER'):
        put('PSL_OUTSIDE_APP_ACCOUNT_TYPES', kind, '')
    put('PSL_OUTSIDE_APP_ACCOUNT_TYPE_SPECIFY', '', '', 'MAYBE_REQUIRED')

    names = [(group, name) for group, kinds in TYPES.items() for name in kinds.split()]
    for group, name in names:
        put(f'PSL_DATA_TYPES_{group}', f'PSL_{name}', TRUE if name in COLLECTED else '')
    for _, name in names:
        collected = name in COLLECTED
        needed, purposes = COLLECTED.get(name, (None, []))
        usage = f'PSL_DATA_USAGE_RESPONSES:PSL_{name}:'
        both = usage + 'PSL_DATA_USAGE_COLLECTION_AND_SHARING'
        put(both, 'PSL_DATA_USAGE_ONLY_COLLECTED', TRUE if collected else '')
        put(both, 'PSL_DATA_USAGE_ONLY_SHARED', '')
        put(usage + 'PSL_DATA_USAGE_EPHEMERAL', '', FALSE if collected else '', 'MAYBE_REQUIRED')
        control = usage + 'DATA_USAGE_USER_CONTROL'
        put(control, 'PSL_DATA_USAGE_USER_CONTROL_OPTIONAL',
            TRUE if needed is False else '', 'SINGLE_CHOICE')
        put(control, 'PSL_DATA_USAGE_USER_CONTROL_REQUIRED',
            TRUE if needed is True else '', 'SINGLE_CHOICE')
        for reason in PURPOSES:
            put(usage + 'DATA_USAGE_COLLECTION_PURPOSE', f'PSL_{reason}',
                TRUE if reason in purposes else '')
        for reason in PURPOSES:
            put(usage + 'DATA_USAGE_SHARING_PURPOSE', f'PSL_{reason}', '')
    return out


def main():
    known = answers()
    target = pathlib.Path(__file__).parents[2] / 'docs/play-store/data_safety.csv'
    if len(sys.argv) > 1:
        source = pathlib.Path(sys.argv[1])
        with open(source, encoding='utf-8-sig', newline='') as file:
            header, *rows = csv.reader(file)
        seen = set()
        for row in rows:
            key = (row[0], row[1])
            seen.add(key)
            if key in known:
                row[2] = known[key][0]
            else:
                print('not answered here:', ', '.join(row))
        for key in known.keys() - seen:
            if known[key][0]:
                print('no longer asked:', *key)
        target = source.with_name(source.stem + '-filled.csv')
    else:
        header = HEADER
        rows = [[question, response, value, need, '']
                for (question, response), (value, need) in known.items()]
    with open(target, 'w', encoding='utf-8', newline='') as file:
        csv.writer(file, lineterminator='\n').writerows([header, *rows])
    print(f'{target}: {len(rows)} rows, {sum(1 for row in rows if row[2])} answered')


if __name__ == '__main__':
    main()
