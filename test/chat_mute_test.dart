import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:night_owl_ub/features/dm/services/chat_mutes.dart';

class _Api extends ChatMuteApi {
  Set<String> server = {};
  bool fail = false;
  Completer<Set<String>>? slowLoad;
  final calls = <(String, bool)>[];

  @override
  Future<Set<String>> load() => slowLoad?.future ?? Future.value({...server});

  @override
  Future<void> setMuted(String partnerId, bool muted) async {
    calls.add((partnerId, muted));
    if (fail) throw Exception('offline');
    muted ? server.add(partnerId) : server.remove(partnerId);
  }
}

void main() {
  test('my_chat_state rows give the muted partners', () {
    expect(
        mutedPartnersOf([
          {'partner_id': 'a', 'muted_at': '2026-12-12T10:00:00Z'},
          {'partner_id': 'b', 'muted_at': null, 'pinned_at': 'x'},
          {'partner_id': 'c'}, // an older server has no muted_at
        ]),
        {'a'});
    expect(mutedPartnersOf(null), isEmpty);
  });

  test('mutes load and change at once; a refusal puts them back', () async {
    final api = _Api()..server = {'a'};
    final mutes = MutedChats(api);
    await Future<void>.delayed(Duration.zero);
    expect(mutes.state, {'a'});

    expect(await mutes.setMuted('b', true), isTrue);
    expect(mutes.state, {'a', 'b'});
    expect(api.calls.last, ('b', true));

    api.fail = true;
    final pending = mutes.setMuted('a', false);
    expect(mutes.state, {'b'}, reason: 'shown at once');
    expect(await pending, isFalse);
    expect(mutes.state, {'a', 'b'}, reason: 'the server said no');
  });

  test('a load that started earlier never undoes a fresh mute', () async {
    final api = _Api()..slowLoad = Completer();
    final mutes = MutedChats(api);
    await mutes.setMuted('b', true);
    api.slowLoad!.complete(<String>{});
    await Future<void>.delayed(Duration.zero);
    expect(mutes.state, {'b'});
  });

  test('signed out: nothing loads and nothing is muted', () {
    final api = _Api()..server = {'a'};
    final mutes = MutedChats(api, load: false);
    expect(mutes.state, isEmpty);
    mutes.absorb([
      {'partner_id': 'z', 'muted_at': 'x'}
    ]);
    expect(mutes.isMuted('z'), isTrue);
  });
}
