import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_owl_ub/features/profile/screens/contacts_screen.dart';
import 'package:night_owl_ub/features/profile/services/phone_contacts.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  void answer(Future<Object?> Function() reply) {
    messenger.setMockMethodCallHandler(PhoneContacts.channel, (call) {
      expect(call.method, 'list');
      return reply();
    });
    addTearDown(
        () => messenger.setMockMethodCallHandler(PhoneContacts.channel, null));
  }

  Future<void> show(WidgetTester tester) async {
    await tester.pumpWidget(
        const MaterialApp(home: ContactsScreen(words: 'Нэгдээрэй!\nlink')));
    await tester.pumpAndSettle();
  }

  test('the message is written to one number', () {
    final message = PhoneContacts.message('+976 9911-2233', 'Нэгдээрэй! & код');
    expect(message.scheme, 'sms');
    expect(message.path, startsWith('+97699112233&body='));
    expect(
        Uri.decodeComponent(message.path), endsWith('body=Нэгдээрэй! & код'));
  });

  testWidgets('people are listed and found by name or number', (tester) async {
    answer(() async => [
          {'name': 'Бат', 'phone': '+976 9911-2233'},
          {'name': 'Сараа', 'phone': '8800 1122'},
          {'name': '', 'phone': '7000 0000'},
        ]);
    await show(tester);
    expect(find.text('Урих'), findsNWidgets(3));
    await tester.enterText(find.byType(TextField), 'сар');
    await tester.pumpAndSettle();
    expect(find.text('Сараа'), findsOneWidget);
    expect(find.text('Бат'), findsNothing);
    await tester.enterText(find.byType(TextField), '9911 22');
    await tester.pumpAndSettle();
    expect(find.text('Бат'), findsOneWidget);
    expect(find.text('Сараа'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('without the permission the way to the settings is shown',
      (tester) async {
    answer(() async => throw PlatformException(code: 'denied'));
    await show(tester);
    expect(find.text('Харилцагчдын зөвшөөрөл хаалттай байна'), findsOneWidget);
    expect(find.text('Тохиргоо нээх'), findsOneWidget);
  });
}
