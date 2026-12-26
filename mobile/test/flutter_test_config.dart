import 'dart:async';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';

Future<void> testExecutable(FutureOr<void> Function() testMain) async {
  // Every test gets a fresh vault, including widget tests that sign in.
  setUp(() => FlutterSecureStorage.setMockInitialValues({}));
  await testMain();
}
