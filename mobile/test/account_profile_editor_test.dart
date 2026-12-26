import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:suilian_ai/features/account/account_screen.dart';
import 'package:suilian_ai/models/user_profile.dart';
import 'package:suilian_ai/services/local_store.dart';
import 'package:suilian_ai/theme/app_theme.dart';

void main() {
  Widget host(
    ThemeData theme,
    Widget child, {
    double scale = 1.0,
    double inset = 0,
  }) => MaterialApp(
    theme: theme,
    builder: (context, nav) => MediaQuery(
      data: MediaQuery.of(context).copyWith(
        textScaler: TextScaler.linear(scale),
        viewInsets: EdgeInsets.only(bottom: inset),
      ),
      child: nav!,
    ),
    home: child,
  );

  void setPhoneSize(WidgetTester tester, Size size) {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
  }

  testWidgets(
    'dismissing profile editor sheet via back does not save or dispose controllers early',
    (tester) async {
      SharedPreferences.setMockInitialValues({});
      final store = FitRelayStore();
      await store.saveProfile(
        UserProfile(
          sex: '男',
          heightCm: 175,
          weightKg: 70,
          experience: '练过一阵',
          limitation: '暂无',
          defaultEnvironment: '商业健身房',
          spokenIntroduction: '原始备注',
        ),
      );
      setPhoneSize(tester, const Size(390, 844));

      Widget buildApp({required double inset}) => host(
        AppTheme.dark,
        AccountScreen(onLogout: () async {}, store: store),
        inset: inset,
      );

      await tester.pumpWidget(buildApp(inset: 0));
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));

      await tester.tap(find.widgetWithText(TextButton, '编辑'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      expect(find.text('编辑基础资料'), findsOneWidget);

      await tester.pumpWidget(buildApp(inset: 310));
      await tester.pump();

      final fields = find.byType(TextField);
      expect(fields, findsNWidgets(3));

      await tester.ensureVisible(fields.at(0));
      await tester.pump();
      await tester.enterText(fields.at(0), '182');
      await tester.pump();

      await tester.ensureVisible(fields.at(1));
      await tester.pump();
      await tester.enterText(fields.at(1), '78');
      await tester.pump();

      final kneeChip = find.widgetWithText(ChoiceChip, '膝盖');
      await tester.ensureVisible(kneeChip);
      await tester.pump();
      await tester.tap(kneeChip);
      await tester.pump();

      await tester.ensureVisible(fields.at(2));
      await tester.pump();
      await tester.enterText(fields.at(2), '未保存备注');
      await tester.pump();

      // Pop the modal route while the soft keyboard is still open to verify
      // controllers stay alive through the sheet exit animation.
      final sheetNavigator = Navigator.of(tester.element(find.text('编辑基础资料')));
      final popped = await sheetNavigator.maybePop();
      expect(popped, isTrue);

      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      await tester.pumpWidget(buildApp(inset: 0));
      await tester.pump(const Duration(milliseconds: 500));
      await tester.pump();

      expect(tester.takeException(), isNull);
      expect(find.text('编辑基础资料'), findsNothing);

      final persisted = await store.loadProfile();
      expect(persisted.sex, '男');
      expect(persisted.heightCm, 175);
      expect(persisted.weightKg, 70);
      expect(persisted.limitation, '暂无');
      expect(persisted.spokenIntroduction, '原始备注');
    },
  );

  testWidgets(
    'dismissing profile editor sheet via barrier tap does not save or throw',
    (tester) async {
      SharedPreferences.setMockInitialValues({});
      final store = FitRelayStore();
      await store.saveProfile(
        UserProfile(
          heightCm: 170,
          weightKg: 65,
          limitation: '暂无',
          spokenIntroduction: '保持不变',
        ),
      );
      setPhoneSize(tester, const Size(400, 1000));

      await tester.pumpWidget(
        host(
          AppTheme.light,
          AccountScreen(onLogout: () async {}, store: store),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));

      await tester.tap(find.widgetWithText(TextButton, '编辑'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      expect(find.text('编辑基础资料'), findsOneWidget);

      final noteField = find.byType(TextField).last;
      await tester.ensureVisible(noteField);
      await tester.pump();
      await tester.enterText(noteField, '取消后的输入');
      await tester.pump();

      final sheetTop = tester.getTopLeft(find.byType(BottomSheet)).dy;
      expect(sheetTop, greaterThan(40));
      await tester.tapAt(const Offset(10, 10));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      await tester.pump();

      expect(tester.takeException(), isNull);
      expect(find.text('编辑基础资料'), findsNothing);

      final persisted = await store.loadProfile();
      expect(persisted.heightCm, 170);
      expect(persisted.weightKg, 65);
      expect(persisted.limitation, '暂无');
      expect(persisted.spokenIntroduction, '保持不变');
    },
  );
}
