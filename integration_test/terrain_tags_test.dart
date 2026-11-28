import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:flutter_scene/scene.dart' as scene;
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:latlong2/latlong.dart';
import 'package:photosim/app/app.dart';
import 'package:photosim/core/geo.dart';
import 'package:photosim/core/terrain_coverage.dart';
import 'package:photosim/core/terrain_geo.dart';
import 'package:photosim/data/app_session.dart';
import 'package:photosim/data/imagery/imagery_provider.dart';
import 'package:photosim/data/raster_cache.dart';
import 'package:photosim/data/saved_plans.dart';
import 'package:photosim/data/terrain/terrain_provider.dart';
import 'package:photosim/data/terrain/tile_cache.dart';
import 'package:photosim/models/simulation_state.dart';
import 'package:photosim/ui/camera_gestures.dart';
import 'package:photosim/ui/camera_inspector.dart';
import 'package:photosim/ui/map_workspace.dart';
import 'package:photosim/ui/terrain_tag_pin.dart';
import 'package:vector_math/vector_math.dart' show Vector3;

import '../test/imagery_fixture.dart';
import '../test/terrain_fixture.dart';
import 'workspace_navigation.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('terrain tags align in both directions without moving the camera', (
    tester,
  ) async {
    tester.testTextInput.register();
    addTearDown(tester.testTextInput.unregister);
    final directory = await Directory.systemTemp.createTemp('photosim-tags-');
    addTearDown(() async {
      await tester.pumpWidget(const SizedBox());
      await directory.delete(recursive: true);
    });
    final initial = SimulationState(
      height: 100,
      pitch: -38,
      roll: 16,
      showWater: false,
      useNasaData: false,
      renderQuality: RenderQuality.performance,
      timestamp: DateTime.utc(2026, 6, 21, 19),
    );
    final terrainCache = TileCache(
      Directory('${directory.path}/${TerrainProvider.mapterhorn.cacheKey}'),
    );
    final imageryCache = TileCache(
      Directory('${directory.path}/${imageryProviders.last.cacheKey}-256-v1'),
    );
    final terrain = terrainWebpFixture(), imagery = imageryFixture(256);
    for (final tile in terrainCoverage(initial)) {
      await terrainCache.write(tile, terrain);
      await imageryCache.write(tile, imagery);
    }
    final capture = GlobalKey();
    await tester.pumpWidget(
      RepaintBoundary(
        key: capture,
        child: PhotoSimApp(
          rasterCache: RasterCache(directory),
          initialSession: AppSession(
            state: initial,
            cleanComposition: SavedPlan('Composition', initial).encode(),
            mapGuideDismissed: true,
            mapZoom: 16,
          ),
        ),
      ),
    );

    Finder pin(String name) => find.widgetWithText(TerrainTagPin, name);
    MapCamera mapCamera() =>
        MapCamera.of(tester.element(find.byType(MarkerLayer)));
    SimulationState mapState() =>
        tester.widget<MapWorkspace>(find.byType(MapWorkspace)).state;
    CameraInspector inspector() =>
        tester.widget<CameraInspector>(find.byType(CameraInspector));
    void expectLocation(LatLng actual, LatLng expected) {
      expect(actual.latitude, closeTo(expected.latitude, 0.00001));
      expect(actual.longitude, closeTo(expected.longitude, 0.00001));
    }

    Future<void> nameTag(String name) async {
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.text('Name terrain tag'), findsOneWidget);
      await tester.enterText(
        find.descendant(
          of: find.byType(AlertDialog),
          matching: find.byType(TextFormField),
        ),
        name,
      );
      await tester.tap(find.widgetWithText(FilledButton, 'Add tag'));
      await tester.pumpAndSettle();
    }

    Future<void> screenshot(String name) async {
      const dir = String.fromEnvironment('TAG_SCREENSHOT_DIR');
      if (dir.isEmpty) return;
      final image = await (capture.currentContext!.findRenderObject()!
              as RenderRepaintBoundary)
          .toImage();
      try {
        final data = (await image.toByteData(format: ui.ImageByteFormat.png))!;
        await File('$dir/$name.png').writeAsBytes(data.buffer.asUint8List());
      } finally {
        image.dispose();
      }
    }

    final west = destination(initial.location, 335, 130);
    final east = destination(initial.location, 20, 135);
    await tester.tap(find.byTooltip('Add tag'));
    await tester.pump();
    await tester.tapAt(
      tester.getTopLeft(find.byType(FlutterMap)) +
          mapCamera().latLngToScreenOffset(west),
    );
    await nameTag('West slope');
    expect(pin('West slope'), findsOneWidget);
    expectLocation(mapState().tags.single.location, west);
    expect(mapState().location, initial.location);
    expect(find.text('Unsaved changes'), findsOneWidget);

    await openWorkspace(tester, '3D Preview');
    for (var i = 0; i < 120 && pin('West slope').evaluate().isEmpty; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(pin('West slope'), findsOneWidget);
    final view = find.byType(scene.SceneView);
    final canvas = find.byType(CameraGestures);
    Offset project(LatLng location) {
      final point = LocalFrame(initial.location).project(location, 1234.5);
      final rect = tester.getRect(canvas);
      final projected = tester
          .widget<scene.SceneView>(view)
          .camera!
          .worldToScreen(Vector3(point.x, point.y, point.z), rect.size)!;
      return rect.topLeft + Offset(rect.width - projected.dx, projected.dy);
    }

    Offset pinAnchor(String name) => tester.getRect(pin(name)).bottomCenter;
    expect((pinAnchor('West slope') - project(west)).distance, lessThan(2));
    await tester.tap(find.byTooltip('Add tag'));
    await tester.pump();
    await tester.tapAt(project(east));
    await nameTag('East slope');
    expect((pinAnchor('East slope') - project(east)).distance, lessThan(2));
    await screenshot('terrain-tags-preview');

    final camera = inspector();
    expect(camera.state.location, initial.location);
    expect(camera.state.pitch, initial.pitch);
    camera.onChanged(camera.state.copyWith(pitch: 45));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Add tag'));
    await tester.pump();
    await tester.tapAt(tester.getCenter(canvas));
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.textContaining('No terrain here'), findsOneWidget);
    expect(find.text('Name terrain tag'), findsNothing);
    expect(find.byTooltip('Cancel tag placement'), findsOneWidget);
    await tester.tap(find.descendant(
      of: find.byType(MaterialBanner),
      matching: find.byType(CloseButton),
    ));

    await openWorkspace(tester, 'Map');
    expect(find.byTooltip('Add tag'), findsOneWidget);
    expect(pin('West slope'), findsOneWidget);
    expect(pin('East slope'), findsOneWidget);
    expectLocation(mapCamera().center, east);
    expectLocation(mapState().tags.last.location, east);
    expect(mapState().location, initial.location);
    await screenshot('terrain-tags-map');

    final saved = SavedPlan.decode(
      SavedPlan('Tagged scouting', mapState()).encode(),
    );
    expect(saved.state.tags.toList(), mapState().tags.toList());
    await tester.tap(find.text('East slope'));
    await tester.pumpAndSettle();
    expect(
      find.descendant(
        of: find.byType(AlertDialog),
        matching: find.byType(SelectableText),
      ),
      findsOneWidget,
    );
    await tester.tap(find.text('Remove tag'));
    await tester.pumpAndSettle();
    expect(pin('East slope'), findsNothing);
    expect(mapState().location, initial.location);
  });
}
