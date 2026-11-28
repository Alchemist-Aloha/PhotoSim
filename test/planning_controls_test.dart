import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:photosim/app/app.dart';
import 'package:photosim/data/app_session.dart';
import 'package:photosim/ui/camera_inspector.dart';
import 'package:photosim/ui/numeric_setting_field.dart';

void main() {
  Future<void> openApp(
    WidgetTester tester, {
    SessionStore? sessionStore,
  }) async {
    tester.view.physicalSize = const Size(1600, 1000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(PhotoSimApp(sessionStore: sessionStore));
    await tester.pumpAndSettle();
  }

  CameraInspector inspector(WidgetTester tester) =>
      tester.widget(find.byType(CameraInspector));

  Finder field(String label) => find.descendant(
    of: find.byWidgetPredicate(
      (widget) => widget is NumericSettingField && widget.label == label,
    ),
    matching: find.byType(TextFormField),
  );

  testWidgets('exact coordinates validate and recenter the map', (
    tester,
  ) async {
    await openApp(tester);
    final original = inspector(tester).state;
    await tester.tap(find.text('Optics'));
    await tester.tap(find.text('Position & orientation'));
    await tester.pumpAndSettle();
    for (final input in [
      ('Latitude', '90'),
      ('Latitude', 'NaN'),
      ('Longitude', '181'),
    ]) {
      await tester.ensureVisible(field(input.$1));
      await tester.enterText(field(input.$1), input.$2);
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await tester.pump();
      expect(inspector(tester).state.location, original.location);
      expect(find.textContaining('Enter a number from'), findsOneWidget);
      await tester.enterText(
        field(input.$1),
        input.$1 == 'Latitude'
            ? '${original.latitude}'
            : '${original.longitude}',
      );
    }
    await tester.enterText(field('Latitude'), ' 35.68 ');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pumpAndSettle();
    expect(inspector(tester).state.latitude, 35.68);
    expect(inspector(tester).state.longitude, original.longitude);
    expect(inspector(tester).state.groundElevation, isNull);
    expect(
      tester
          .widget<FlutterMap>(find.byType(FlutterMap))
          .mapController!
          .camera
          .center
          .latitude,
      35.68,
    );
    await tester.ensureVisible(field('Longitude'));
    await tester.enterText(field('Longitude'), '-180');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pumpAndSettle();
    expect(inspector(tester).state.longitude, -180);
    await tester.pumpWidget(const SizedBox());
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'placing, moving, and aiming the camera are auto-saved without a banner',
    (tester) async {
      final directory = Directory.systemTemp.createTempSync('photosim-camera-');
      addTearDown(() => directory.deleteSync(recursive: true));
      final store = SessionStore(File('${directory.path}/session.json'));
      await openApp(tester, sessionStore: store);

      Future<void> expectCheckpoint() async {
        await tester.pump(const Duration(milliseconds: 500));
        await tester.pumpAndSettle();
        expect(find.byType(MaterialBanner), findsNothing);
        final saved = AppSession.decode(store.file.readAsStringSync()).state;
        final current = inspector(tester).state;
        expect(saved.location, current.location);
        expect(saved.azimuth, current.azimuth);
      }

      final original = inspector(tester).state;
      final mapRect = tester.getRect(find.byType(FlutterMap));
      await tester.tapAt(mapRect.center + const Offset(180, 120));
      await tester.pump(const Duration(milliseconds: 350));
      expect(inspector(tester).state.location, isNot(original.location));
      await expectCheckpoint();
      final marker = find.bySemanticsLabel('Camera location. Drag to move.');
      for (final cancel in [true, false]) {
        final before = inspector(tester).state.location;
        final gesture = await tester.startGesture(tester.getCenter(marker));
        await gesture.moveBy(const Offset(50, 0));
        await tester.pump();
        await gesture.moveBy(const Offset(50, 0));
        await tester.pump();
        if (cancel) {
          await gesture.cancel();
        } else {
          await gesture.up();
        }
        await tester.pumpAndSettle();
        expect(inspector(tester).state.location, isNot(before));
        await expectCheckpoint();
      }
      final direction = find.bySemanticsLabel(
        'Camera direction. Drag to rotate.',
      );
      final beforeAim = inspector(tester).state;
      await tester.drag(direction, const Offset(80, 0));
      await tester.pumpAndSettle();
      expect(inspector(tester).state.azimuth, isNot(beforeAim.azimuth));
      expect(inspector(tester).state.location, beforeAim.location);
      await expectCheckpoint();
      await tester.pumpWidget(const SizedBox());
      expect(tester.takeException(), isNull);
    },
  );
}
