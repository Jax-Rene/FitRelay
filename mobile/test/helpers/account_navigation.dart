import 'package:flutter_test/flutter_test.dart';

Future<void> openHealthAndWeather(WidgetTester tester) async {
  final row = find.text('健康与天气');
  await tester.ensureVisible(row);
  await tester.pumpAndSettle();
  await tester.tap(row);
  await tester.pumpAndSettle();
  expect(find.text('Android Health Connect'), findsOneWidget);
  expect(find.text('本地天气参考'), findsOneWidget);
}
