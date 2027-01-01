import 'package:connect/config.dart';
import 'package:connect/screens/onboarding.dart';
import 'package:connect/screens/recovery_screen.dart';
import 'package:connect/services/recovery.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('codes are shown in groups and read back however they are typed', () {
    expect(Recovery.pretty('ABCDEFGHJKMNPQRS'), 'ABCD-EFGH-JKMN-PQRS');
    expect(Recovery.normalise(' abcd-efgh jkmn-pqrs '), 'ABCDEFGHJKMNPQRS');
    expect(Recovery.looksValid('abcd-efgh-jkmn-pqrs'), isTrue);
    expect(Recovery.looksValid('ABCD-EFGH-JKMN'), isFalse);
    expect(Recovery.looksValid('ABCD-EFGH-JKMN-PQR0'), isFalse, reason: 'codes never use 0, 1, I, L or O');
  });

  test('a damaged backup file is ignored', () {
    expect(Recovery.decode('{"code":"A","user":"u"}'), (code: 'A', user: 'u'));
    expect(Recovery.decode('{"code":1}'), isNull);
    expect(Recovery.decode('[]'), isNull);
  });

  test('experiments are off unless a build asks for them', () => expect(Config.labs, isFalse));

  testWidgets('a code of the wrong shape never reaches the server', (tester) async {
    await tester.pumpWidget(const MaterialApp(home: RestoreScreen()));
    await tester.enterText(find.byType(TextField), 'ABCD');
    await tester.tap(find.widgetWithText(FilledButton, 'Restore my car'));
    await tester.pump();
    expect(find.text('A recovery code has 16 letters and numbers.'), findsOneWidget);
  });

  testWidgets('a code brought back by the phone backup is filled in and offered', (tester) async {
    Recovery.saved.value = (code: 'ABCDEFGHJKMNPQRS', user: 'old');
    addTearDown(() => Recovery.saved.value = null);
    await tester.pumpWidget(const MaterialApp(home: WelcomeScreen()));
    await tester.pump(const Duration(seconds: 1));
    await tester.scrollUntilVisible(find.text('Welcome back'), 200);
    await tester.tap(find.text('Welcome back'));
    await tester.pumpAndSettle();
    expect(tester.widget<TextField>(find.byType(TextField)).controller!.text, 'ABCD-EFGH-JKMN-PQRS');
  });

  testWidgets('adding a car asks for the plate and nothing about an RC', (tester) async {
    await tester.binding.setSurfaceSize(const Size(400, 1800));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(MaterialApp(home: addCarScreen()));
    await tester.pump();
    expect(find.text('Read from a photo'), findsOneWidget);
    expect(find.textContaining('RC'), findsNothing);
    await tester.tap(find.text('Make my tag'));
    await tester.pump();
    expect(find.text('Enter the number as printed, e.g. KA 01 AB 1234'), findsOneWidget);
  });
}
