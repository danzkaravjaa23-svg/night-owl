import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image_picker_platform_interface/image_picker_platform_interface.dart';
import 'package:night_owl_ub/core/utils/lost_pick.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _Picker extends ImagePickerPlatform {
  LostDataResponse lost = LostDataResponse.empty();
  int asked = 0;
  @override
  Future<LostDataResponse> getLostData() async {
    asked++;
    return lost;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late _Picker picker;
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    picker = _Picker();
    ImagePickerPlatform.instance = picker;
  });
  void taken() {
    final photo = XFile('/cache/1/photo.jpg');
    picker.lost = LostDataResponse(
        file: photo, files: [photo], type: RetrieveType.image);
  }

  test('a photo taken while Android closed the app comes back with its chat',
      () async {
    await LostPick.opens('me', 'chat:7', {'text': 'хараарай'});
    taken();
    final lost = await LostPick.take('me');
    expect(lost!.kind, 'chat:7');
    expect(lost.note, {'text': 'хараарай'});
    expect(lost.files.single.path, '/cache/1/photo.jpg');
    expect(await LostPick.take('me'), isNull, reason: 'only once');
  });

  test('the camera closed without a photo still brings the words back',
      () async {
    await LostPick.opens('me', 'post', {'caption': 'орой'});
    final lost = await LostPick.take('me');
    expect(lost!.files, isEmpty);
    expect(lost.note, {'caption': 'орой'});
  });

  test('nothing turns up in the wrong place', () async {
    // It answered: there is nothing to bring back.
    await LostPick.opens('me', 'post', {});
    await LostPick.answered();
    taken();
    expect(await LostPick.take('me'), isNull);
    expect(picker.asked, 1, reason: 'the plugin forgets it too');
    // Somebody else signed in.
    await LostPick.opens('me', 'chat:7', {'text': 'нууц'});
    expect(await LostPick.take('other'), isNull);
    expect(await LostPick.take('me'), isNull);
  });

  test('an iPhone keeps the app, so nothing is written down', () async {
    debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    await LostPick.opens('me', 'post', {});
    expect((await SharedPreferences.getInstance()).getKeys(), isEmpty);
    expect(await LostPick.take('me'), isNull);
    expect(picker.asked, 0);
    debugDefaultTargetPlatformOverride = null;
  });
}
