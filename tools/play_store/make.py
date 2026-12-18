"""Makes the pictures of the Google Play listing: docs/play-store/listing.

    python tools/play_store/make.py              everything
    python tools/play_store/make.py map,chat     only these screens
    python tools/play_store/make.py --titles     new titles over the screens taken before

Takes the app's own screens with invented people and places
(capture.dart.txt), puts each under a title in Mongolian and English, and
makes the banner and the icon. Needs Flutter, Google Chrome and Pillow.
"""
import os
import pathlib
import shutil
import subprocess
import sys
import tempfile
import urllib.parse

from PIL import Image

HERE = pathlib.Path(__file__).resolve().parent
PROJECT = HERE.parents[1]
LISTING = PROJECT / 'docs/play-store/listing'
SCREENS = PROJECT / 'build/play-store'
CHROME = next((path for path in (
    os.environ.get('CHROME', ''),
    r'C:\Program Files\Google\Chrome\Application\chrome.exe',
    '/Applications/Google Chrome.app/Contents/MacOS/Google Chrome',
) if path and os.path.exists(path)), 'google-chrome')

LANGUAGES = ('mn-MN', 'en-US')
# In the order of the listing: (title, line under it) for each language.
TITLES = {
    'map': (('Хот хаана сэрж байна вэ?', 'Газар бүрийн хэмнэл нэг харцаар'),
            ('Where is the city awake?', 'The rhythm of every place at a glance')),
    'feed': (('Найзуудынхаа үдшийг үз', 'Зураг, видео, story нэг дор'),
             ('See your friends’ evening', 'Photos, videos and stories in one place')),
    'story': (('Мөчөө хуваалц', 'Хөгжим нэмж, газар, найзаа тэмдэглээрэй'),
              ('Share the moment', 'Add music, tag the place and your friends')),
    'chat': (('Хаана уулзахаа хамт шийд', 'Бүлгийн чат, санал асуулга, дуут мессеж'),
             ('Decide together where to meet', 'Group chats, polls and voice messages')),
    'list': (('Дуртай газраа олж хадгал', 'Бар, лаунж, клуб, караоке, кафе'),
             ('Find and save your places', 'Bars, lounges, clubs, karaoke, cafes')),
    'events': (('Ойрын эвентүүд', 'Хэзээ, хаана болох нь эндээс'),
               ('Events coming up', 'When and where, in one place')),
    'profile': (('Өөрийн өнгөөр', 'Профайлаа чимж, хэн харахыг өөрөө шийд'),
                ('Make it your own', 'Your profile, and who gets to see it')),
}
BANNER = ('Улаанбаатарын үдшийн газар,\nэвент, найзууд тань нэг дор',
          'Places, events and friends\nin Ulaanbaatar after dark')


def take_screens(names):
    test = PROJECT / 'test/_play_store_capture_test.dart'
    shutil.copyfile(HERE / 'capture.dart.txt', test)
    try:
        subprocess.run(
            ['flutter', 'test', '--no-pub', '--concurrency=1',
             f'--dart-define=SCENES={",".join(names)}',
             f'--dart-define=OUT={SCREENS.as_posix()}', str(test)],
            cwd=PROJECT, check=True, shell=os.name == 'nt',
            stdout=subprocess.DEVNULL)
    finally:
        test.unlink()


def shoot(page, size, out, **query):
    """A page of this folder as a picture of exactly [size]."""
    with tempfile.TemporaryDirectory(ignore_cleanup_errors=True) as folder:
        shot = pathlib.Path(folder) / 'shot.png'
        subprocess.run(
            [CHROME, '--headless=new', '--hide-scrollbars', '--allow-file-access-from-files',
             f'--user-data-dir={folder}', f'--window-size={size[0] + 120},{size[1] + 260}',
             '--virtual-time-budget=6000', f'--screenshot={shot}',
             f'{(HERE / page).as_uri()}?{urllib.parse.urlencode(query)}'],
            check=True, capture_output=True, timeout=120)
        picture = Image.open(shot).convert('RGB').crop((0, 0, *size))
    out.parent.mkdir(parents=True, exist_ok=True)
    picture.save(out, quality=91, subsampling=0, optimize=True)
    print(out.relative_to(PROJECT), f'{out.stat().st_size // 1024} KB')


def main():
    chosen = [name for name in sys.argv[1:] if not name.startswith('-')]
    names = chosen[0].split(',') if chosen else list(TITLES)
    if '--titles' not in sys.argv:
        take_screens(names)
    for language, banner, i in zip(LANGUAGES, BANNER, range(2)):
        for number, (name, titles) in enumerate(TITLES.items(), 1):
            if name in names:
                title, line = titles[i]
                shoot('frame.html', (1080, 1920),
                      LISTING / language / f'screenshots/{number}-{name}.jpg',
                      scene=name, title=title, sub=line,
                      screen=(SCREENS / f'{name}.png').as_uri())
        if not chosen:
            shoot('banner.html', (1024, 500), LISTING / language / 'feature-graphic.jpg',
                  line=banner)
    if not chosen:
        icon = Image.open(PROJECT / 'assets/icons/night_owl_icon.png').convert('RGB')
        icon.resize((512, 512), Image.LANCZOS).convert('RGBA').save(
            LISTING / 'icon-512.png', optimize=True)


if __name__ == '__main__':
    main()
