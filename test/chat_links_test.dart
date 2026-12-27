import 'package:flutter_test/flutter_test.dart';
import 'package:night_owl_ub/core/utils/chat_links.dart';

void main() {
  List<String> texts(String s) => [for (final l in findLinks(s)) l.text];
  List<String> uris(String s) =>
      [for (final l in findLinks(s)) l.uri.toString()];

  test('full links, www and bare sites are found', () {
    expect(texts('Үзээрэй https://instagram.com/p/abc.'),
        ['https://instagram.com/p/abc']);
    expect(uris('www.youtube.com/watch?v=1 энэ'),
        ['https://www.youtube.com/watch?v=1']);
    expect(uris('facebook.com дээр байна'), ['https://facebook.com']);
    expect(uris('Манай сайт: shop.mn/sale!'), ['https://shop.mn/sale']);
    expect(texts('a http://a.mn b https://b.com/x'),
        ['http://a.mn', 'https://b.com/x']);
  });

  test('positions point at the link inside the message', () {
    const message = 'go to news.mn now';
    final link = findLinks(message).single;
    expect(message.substring(link.start, link.end), 'news.mn');
  });

  test('brackets and sentence marks around a link stay outside', () {
    expect(texts('(see shop.mn)'), ['shop.mn']);
    expect(texts('"https://a.com/x".'), ['https://a.com/x']);
    expect(texts('https://en.wikipedia.org/wiki/Owl_(bird)'),
        ['https://en.wikipedia.org/wiki/Owl_(bird)']);
  });

  test('e-mail addresses, numbers and file names are not links', () {
    expect(findLinks('bat@gmail.com руу бичээрэй'), isEmpty);
    expect(findLinks('1.5 цаг, 3.14'), isEmpty);
    expect(findLinks('photo.jpg, notes.txt, hello.world'), isEmpty);
    expect(findLinks('example.company'), isEmpty);
    expect(findLinks(''), isEmpty);
  });

  test("Night Owl's own profile, post and place links open in the app", () {
    const home = 'https://nightowl-ub.netlify.app';
    String? route(String link) =>
        appRouteForLink(Uri.parse(link), publicAppUrl: home);
    expect(route('$home/#/creator/abc'), '/creator/abc');
    expect(route('$home/#/post/123'), '/post/123');
    expect(route('$home/#/place/osm%3Anode%3A1'), '/place/osm%3Anode%3A1');
    expect(route('$home/#/settings'), isNull);
    expect(route('$home/'), isNull);
    expect(route('https://evil.example/#/creator/abc'), isNull);
    // Cannot be read as text: a chat with it stood as a grey block.
    expect(route('$home/#/post/%FF'), isNull);
  });
}
