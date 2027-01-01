import 'package:flutter_test/flutter_test.dart';
import 'package:image_picker/image_picker.dart';
import 'package:image_picker_android/image_picker_android.dart';
// ignore: implementation_imports
import 'package:image_picker_android/src/messages.g.dart' as plugin;
import 'package:image_picker_platform_interface/image_picker_platform_interface.dart';
import 'package:night_owl_ub/core/utils/media_picker_setup.dart';

class _OtherPlatformPicker extends ImagePickerPlatform {}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  test('Android gallery picks use the system photo picker', () {
    ImagePickerPlatform.instance = ImagePickerAndroid();

    useSystemPhotoPicker();

    final used = ImagePickerPlatform.instance;
    expect(used, isA<SharpImagePicker>());
    expect((used as ImagePickerAndroid).useAndroidPhotoPicker, isTrue);
  });

  test('other platforms keep their own picker', () {
    final other = _OtherPlatformPicker();
    ImagePickerPlatform.instance = other;

    expect(useSystemPhotoPicker, returnsNormally);
    expect(ImagePickerPlatform.instance, same(other));
  });

  test('on Android photos are made smaller by the app, not by the plugin',
      () async {
    const api = 'dev.flutter.pigeon.image_picker_android.ImagePickerApi.';
    final asked = <List<Object?>>[], made = <Map<Object?, Object?>>[];
    String? answer = '/cache/pictures/small.jpg';
    for (final method in ['pickImages', 'pickMedia']) {
      messenger.setMockMessageHandler('$api$method', (message) async {
        asked.add(_api.decodeMessage(message)! as List<Object?>);
        return _api.encodeMessage([
          ['/cache/1/a.heic', if (method == 'pickMedia') '/cache/2/b.mp4']
        ]);
      });
      addTearDown(() => messenger.setMockMessageHandler('$api$method', null));
    }
    messenger.setMockMethodCallHandler(SharpImagePicker.channel, (call) async {
      made.add(call.arguments as Map);
      return (call.arguments as Map)['path'] == '/cache/2/b.mp4'
          ? null
          : answer;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(
        SharpImagePicker.channel, null));
    ImagePickerPlatform.instance = ImagePickerAndroid();
    useSystemPhotoPicker();

    final photo = await ImagePicker().pickImage(
        source: ImageSource.gallery, maxWidth: 1440, imageQuality: 85);
    expect(photo!.path, answer);
    expect(made.single, {
      'path': '/cache/1/a.heic',
      'maxWidth': 1440.0,
      'maxHeight': null,
      'quality': 85,
    });
    // The plugin gets no size, and with it none of its scaling.
    final selection = asked.single[1]! as plugin.ImageSelectionOptions;
    expect(selection.maxWidth, isNull);
    expect(selection.maxHeight, isNull);
    expect(selection.quality, 100);

    // A video among them stays as it is.
    final media = await ImagePicker().pickMultipleMedia(maxWidth: 1440);
    expect([for (final file in media) file.path], [answer, '/cache/2/b.mp4']);

    // Not readable for the phone: the app gets what was chosen.
    answer = null;
    final odd = await ImagePicker()
        .pickImage(source: ImageSource.gallery, maxWidth: 1440);
    expect(odd!.path, '/cache/1/a.heic');

    // Nobody asked for a smaller one.
    made.clear();
    await ImagePicker().pickImage(source: ImageSource.gallery);
    expect(made, isEmpty);
  });
}

/// The plugin's own way to write its messages.
const _api = plugin.ImagePickerApi.pigeonChannelCodec;
