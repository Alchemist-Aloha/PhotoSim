import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;
import 'dart:io';
import 'dart:typed_data';

import 'package:file_selector/file_selector.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_scene/scene.dart' as scene;
import 'package:flutter_scene/gpu.dart' as gpu;
import 'package:http/http.dart' as http;
import 'package:latlong2/latlong.dart';
import 'package:path_provider/path_provider.dart';
import 'package:vector_math/vector_math.dart' as vm;
import 'package:vector_math/vector_math_64.dart' as vm64;

import '../core/constellations.dart';
import '../render/constellations.dart';
import '../core/night_sky.dart';
import '../core/terrain_geo.dart';
import '../core/terrain_coverage.dart';
import '../data/imagery/imagery_provider.dart';
import '../data/imagery/imagery_sources.dart';
import '../data/terrain/terrain_provider.dart';
import '../data/terrain/terrain_sources.dart';
import '../data/water/water_repository.dart';
import '../models/simulation_state.dart';
import '../render/moon.dart';
import '../render/atmosphere_sky.dart';
import '../render/clouds.dart';
import '../render/scene_assets.dart';
import '../render/photography.dart';
import '../render/photo_framing.dart';
import '../core/sunlight.dart';
import '../data/image_export.dart';
import '../data/enhancement_prompt.dart';
import 'export_panel.dart';
import 'workspace_feedback.dart';
import '../data/raster_cache.dart';
import 'rain_overlay.dart';
import 'photography_overlays.dart';
import 'wasd_navigation.dart';
import 'camera_gestures.dart';
import 'preview_tools.dart';
import '../core/camera_movement.dart';
import '../data/terrain/terrain_patch.dart';
import '../render/night_sky.dart';
import 'terrain_tag_pin.dart';

/// User-facing text for a failed PNG save; details go to the debug log.
String saveFailureMessage(Object failure) {
  debugPrint('PhotoSim PNG save: $failure');
  return switch (failure) {
    FormatException(:final message) => message,
    // EEXIST on Linux/Android, ERROR_FILE_EXISTS on Windows.
    FileSystemException(osError: OSError(errorCode: 17 || 80)) =>
      'A file already exists at that path. Choose another name.',
    FileSystemException() => 'Could not write the PNG there. Choose another folder or check its permissions.',
    _ => 'Could not save the PNG. Choose another path or retry.',
  };
}

class SimulationWorkspace extends StatefulWidget {
  const SimulationWorkspace({
    super.key,
    required this.state,
    required this.onChanged,
    required this.onGroundElevationChanged,
    this.onTagPlaced,
    this.onPausePlayback,
    this.cleanPreview = false,
    this.exportMode = false,
    this.httpClient,
    this.cacheDirectory,
    this.rasterCache,
  });
  final RasterCache? rasterCache;
  final http.Client? httpClient;
  final Directory? cacheDirectory;
  final bool cleanPreview;
  final bool exportMode;
  final VoidCallback? onPausePlayback;
  final SimulationState state;
  final ValueChanged<SimulationState> onChanged;
  final ValueChanged<LatLng>? onTagPlaced;
  final void Function(LatLng location, double elevation)
  onGroundElevationChanged;

  @override
  State<SimulationWorkspace> createState() => _SimulationWorkspaceState();
}

class _SimulationWorkspaceState extends State<SimulationWorkspace> {
  final photoKey = GlobalKey();
  bool exporting = false;
  bool saving = false;
  Uint8List? exportBytes;
  SimulationState? exportState;
  int? exportWidth, exportHeight;
  String? exportError;
  final prompt = TextEditingController();
  Timer? renderActivity;
  final renderActive = ValueNotifier(true);
  final animationClock = Stopwatch()..start();

  void animateScene() {
    // The engine's GetTime wraps every 100 seconds; use one continuous clock.
    final seconds = animationClock.elapsedMicroseconds / 1e6;
    cloudRenderer?.material.parameters.setFloat('animation_time', seconds);
    waterMaterial?.parameters.setFloat('animation_time', seconds);
    updateCameraLight();
  }

  void wakeRenderer() {
    renderActive.value = true;
    renderActivity?.cancel();
    renderActivity = Timer(const Duration(seconds: 1), () {
      renderActive.value = false;
    });
  }

  @override
  void setState(VoidCallback fn) {
    wakeRenderer();
    super.setState(fn);
  }

  /// The saved photograph is rendered again at this multiple of the device pixel
  /// ratio, so it carries real geometry and shading at every output pixel
  /// instead of an upscaled screen copy.
  static const exportOversample = 2.0;
  static const maxExportPixels = 20000000;
  static const maxExportSide = 6144;
  scene.Scene? world;
  CloudRenderer? cloudRenderer;
  RasterCache? sourceBudget;
  TerrainSources? repository;
  final terrainProviders = <String, TerrainProvider>{};
  String terrainCredits = '';
  ImagerySources? imagery;
  WaterRepository? water;
  final waterNodes = <String, List<scene.Node>>{};
  scene.PreprocessedMaterial? waterMaterial;
  String? waterFailure;
  final patches =
      <
        String,
        ({TileId id, scene.Node node, int resolution, TerrainPatch terrain})
      >{};
  final tagGroundPoints = <LatLng, (TerrainPatch, vm.Vector3?)>{};
  final textures = <scene.Node, scene.Texture2D>{};
  final partialImagery = <String>{};
  final detailedImagery = <String>{};
  Set<String> wantedTiles = {};
  LatLng? terrainOrigin;
  Timer? coverageDebounce;
  final imageProviders = <String, List<ImageryProvider>>{};
  bool imageryLoading = false;
  final imageryInFlight = <(int, String)>{};
  int imageryFailures = 0;
  late final http.Client client;
  late final bool ownsClient;
  final terrainNodes = <scene.Node>[];
  Completer<void>? cancellation;
  int generation = 0;
  int loaded = 0, failed = 0, total = 0;
  double? ground;
  TerrainPatch? cameraGroundField;
  TileId? cameraGroundTile;
  LatLng? navigationLocation;
  Object? error;
  bool loading = true;
  AtmosphereSky? skySource;
  MoonRenderer? moonRenderer;
  scene.PointLight? cameraLight;
  scene.Node? cameraLightNode;
  int? autoExposureStartFrame;
  NightSkyRenderer? nightRenderer;
  bool constellationsLoading = false;
  bool statusCollapsed = false;

  @override
  void initState() {
    super.initState();
    wakeRenderer();
    ownsClient = widget.httpClient == null;
    client = widget.httpClient ?? http.Client();
    unawaited(initialize());
  }

  Future<void> initialize() async {
    try {
      final budget =
          widget.rasterCache ??
          RasterCache(
            Directory(
              '${(widget.cacheDirectory ?? await getApplicationCacheDirectory()).path}/photosim',
            ),
          );
      // Publish the scene independently; only geographic data needs the disk index.
      await (initializeScene(), initializeSources(budget)).wait;
      if (!mounted) return;
      await loadTerrain();
    } catch (failure, stack) {
      debugPrint('PhotoSim 3D initialization failed: $failure\n$stack');
      if (mounted) {
        setState(() {
          error = failure;
          loading = false;
        });
      }
    }
  }

  Future<void> initializeSources(RasterCache budget) async {
    final (_, attribution) = await (
      budget.initialize(),
      rootBundle.loadString('assets/terrain/mapterhorn-attribution.json'),
    ).wait;
    if (!mounted) return;
    terrainCredits = (jsonDecode(attribution) as List<Object?>)
        .cast<Map<String, Object?>>()
        .map(
          (source) =>
              '${source['name']}\n${source['producer']}\n${source['license']}\n'
              '${source['website']}\n${source['license_pdf']}',
        )
        .toSet()
        .join('\n\n');
    sourceBudget = budget;
    configureSources(budget);
  }

  void configureSources(RasterCache budget) {
    repository = TerrainSources(
      client: client,
      directory: budget.directory,
      budget: budget,
      useNasa: widget.state.useNasaData,
    );
    water = WaterRepository(
      client: client,
      terrain: repository!,
      directory: budget.directory,
      budget: budget,
    );
    imagery = ImagerySources(
      client: client,
      directory: budget.directory,
      budget: budget,
      useNasa: widget.state.useNasaData,
    );
  }

  Future<void> loadWater(int token, Completer<void> stop, LatLng origin) async {
    final source = water;
    if (source == null || !widget.state.showWater) return;
    final pending = patches.keys
        .where((key) => !waterNodes.containsKey(key))
        .toList();
    // Show camera-tile water before spending shared query slots on neighbors.
    final cameraKey = cameraGroundTile?.key;
    if (cameraKey != null && pending.remove(cameraKey)) {
      pending.insert(0, cameraKey);
    }
    for (var start = 0; start < pending.length; start += start == 0 ? 1 : 3) {
      if (!mounted || token != generation) return;
      await Future.wait(
        pending.skip(start).take(start == 0 ? 1 : 3).map((key) async {
          final resident = patches[key];
          if (resident == null) return;
          try {
            final result = await source.load(
              resident.id,
              resident.terrain,
              origin,
              abort: stop.future,
            );
            if (!mounted ||
                token != generation ||
                patches[key]?.node != resident.node) {
              return;
            }
            final nodes = <scene.Node>[];
            if (result.surface.indices.isNotEmpty || result.adjustedTerrain) {
              final terrain = result.terrain;
              if (cameraGroundTile?.key == key) {
                cameraGroundField = terrain;
                final sampled = terrain.groundElevationAt(
                  widget.state.location,
                );
                if (sampled != null) {
                  ground = sampled;
                  widget.onGroundElevationChanged(
                    widget.state.location,
                    sampled,
                  );
                }
              }
              resident.node.mesh = scene.Mesh(
                scene.MeshGeometry.fromArrays(
                  positions: terrain.positions,
                  normals: terrain.normals,
                  texCoords: terrain.uvs,
                  indices: terrain.indices,
                  retainCpuData: false,
                ),
                resident.node.mesh!.primitives.single.material,
              );
              for (final (mesh, isOutline) in [
                (result.surface, false),
                (result.outline, true),
              ]) {
                if (mesh.indices.isEmpty) continue;
                final material = isOutline || waterMaterial == null
                    ? (scene.PhysicallyBasedMaterial()
                        ..baseColorFactor = isOutline
                            ? vm.Vector4(0.025, 0.07, 0.065, 1)
                            : vm.Vector4(0.035, 0.15, 0.19, 1)
                        ..roughnessFactor = isOutline ? 0.6 : 0.2
                        ..metallicFactor = 0
                        ..ior = 1.333)
                    : waterMaterial!;
                final node = scene.Node(
                  name: '${isOutline ? 'shore' : 'water'}-$key',
                  mesh: scene.Mesh(
                    scene.MeshGeometry.fromArrays(
                      positions: Float32List.fromList(mesh.positions),
                      normals: Float32List.fromList(mesh.normals),
                      texCoords: Float32List.fromList(mesh.uvs),
                      indices: mesh.indices,
                      retainCpuData: false,
                    ),
                    material,
                  ),
                )..visible = resident.node.visible;
                world!.add(node);
                terrainNodes.add(node);
                nodes.add(node);
              }
            }
            setState(() {
              waterNodes[key] = nodes;
              if (result.riversUnavailable) {
                waterFailure ??= 'River water unavailable; other water is unchanged. Retry terrain to try again.';
              }
            });
          } catch (failure) {
            if (!mounted || token != generation) return;
            debugPrint('PhotoSim water $key: $failure');
            setState(
              () => waterFailure = 'Water unavailable; terrain unchanged. Retry terrain to try again.',
            );
          }
        }),
      );
    }
  }

  Future<void> initializeScene() async {
    await scene.Scene.initializeStaticResources();
    final (assets, starCatalog) = await (
      SceneAssets.load(),
      rootBundle.loadString('assets/sky/stars.json'),
    ).wait;
    final atmosphere = assets.atmosphere,
        lunarAlbedo = assets.lunarAlbedo,
        band = assets.milkyWay,
        clouds = CloudRenderer(assets.cloudMaterial);
    skySource = atmosphere;
    if (!mounted) return;
    cloudRenderer = clouds;
    waterMaterial = assets.waterMaterial;
    world = scene.Scene()..skybox = scene.Skybox(skySource!);
    world!.add(clouds.node);
    world!.directionalLight = scene.DirectionalLight(
      castsShadow: true,
      cacheStaticShadows: false,
      shadowMaxDistance: 16000,
      shadowMapResolution: 2048,
      // Kilometer-scale patches need meter-scale bias to avoid self-shadow acne.
      shadowDepthBias: 0.8,
      shadowNormalBias: 2,
      intensity: 3,
    );
    cameraLight = scene.PointLight(
      intensity: 0,
      range: 40000,
      radius: 2,
      castsShadow: false,
    );
    cameraLightNode = scene.Node(name: 'Camera light')
      ..addComponent(scene.PointLightComponent(cameraLight!));
    world!.add(cameraLightNode!);
    moonRenderer = MoonRenderer(lunarAlbedo);
    world!.add(moonRenderer!.node);
    nightRenderer = NightSkyRenderer(parseStarCatalog(starCatalog), band);
    world!.add(nightRenderer!.root);
    // The label atlas rasterizes and reads back a texture; build it after the
    // first frame so it does not delay the preview's first render.
    setState(() {});
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      unawaited(loadPlanetLabels());
      unawaited(loadConstellations());
    });
  }

  Future<void> loadPlanetLabels() async {
    final renderer = nightRenderer;
    if (renderer == null || renderer.planetLabelNode != null) return;
    await renderer.loadPlanetLabels();
    if (mounted) setState(() {});
  }

  Future<void> loadConstellations() async {
    final renderer = nightRenderer;
    if (renderer == null ||
        renderer.constellations != null ||
        constellationsLoading ||
        !widget.state.showConstellations ||
        widget.cleanPreview) {
      return;
    }
    constellationsLoading = true;
    try {
      final figures = parseConstellations(
        await rootBundle.loadString('assets/sky/constellations.json'),
      );
      if (!mounted) return;
      final constellations = await ConstellationRenderer.create(figures);
      if (!mounted) return;
      setState(() => renderer.addConstellations(constellations));
    } catch (failure, stack) {
      debugPrint('PhotoSim constellation load failed: $failure\n$stack');
      if (mounted) {
        ScaffoldMessenger.of(context).showWorkspaceFeedback(
          const SnackBar(
            content: Text(
              'Constellation guides unavailable. Toggle guides to retry.',
            ),
          ),
        );
      }
    } finally {
      constellationsLoading = false;
    }
  }

  @override
  void didUpdateWidget(covariant SimulationWorkspace oldWidget) {
    super.didUpdateWidget(oldWidget);
    final old = oldWidget.state, next = widget.state;
    if (!identical(old.tags, next.tags)) tagGroundPoints.clear();
    if (!identical(old, next) ||
        oldWidget.cleanPreview != widget.cleanPreview ||
        oldWidget.exportMode != widget.exportMode) {
      wakeRenderer();
    }
    if ((!old.showConstellations && next.showConstellations) ||
        (oldWidget.cleanPreview && !widget.cleanPreview)) {
      unawaited(loadConstellations());
    }
    if (old.timestamp != next.timestamp ||
        old.weather != next.weather ||
        old.weatherLightTransmission != next.weatherLightTransmission ||
        old.cloudType != next.cloudType ||
        old.cloudAmount != next.cloudAmount ||
        old.cloudSeed != next.cloudSeed ||
        old.aerosolType != next.aerosolType ||
        old.aerosolOpticalDepth != next.aerosolOpticalDepth ||
        old.humidity != next.humidity ||
        old.ozoneColumnDu != next.ozoneColumnDu) {
      autoExposureStartFrame = null;
    }
    if (old.timestamp != next.timestamp ||
        old.location != next.location ||
        old.weather != next.weather ||
        old.weatherLightTransmission != next.weatherLightTransmission ||
        old.renderQuality != next.renderQuality ||
        old.cameraElevation != next.cameraElevation ||
        old.aerosolType != next.aerosolType ||
        old.aerosolOpticalDepth != next.aerosolOpticalDepth ||
        old.humidity != next.humidity ||
        old.ozoneColumnDu != next.ozoneColumnDu) {
      world?.skyEnvironment?.invalidate();
    }
    if ((old.useNasaData != next.useNasaData ||
            old.showWater != next.showWater) &&
        sourceBudget != null) {
      coverageDebounce?.cancel();
      configureSources(sourceBudget!);
      unawaited(loadTerrain(resetSources: true));
    } else if (old.latitude != next.latitude ||
        old.longitude != next.longitude ||
        old.terrainRings != next.terrainRings ||
        old.terrainForwardKm != next.terrainForwardKm ||
        (old.renderQuality != next.renderQuality &&
            (old.renderQuality == RenderQuality.high ||
                next.renderQuality == RenderQuality.high))) {
      final nearbyNavigation =
          next.location == navigationLocation &&
          terrainOrigin != null &&
          TileId.at(next.location).key == TileId.at(terrainOrigin!).key &&
          old.terrainRings == next.terrainRings &&
          old.terrainForwardKm == next.terrainForwardKm;
      if (nearbyNavigation) {
        if (coverageDebounce?.isActive != true) {
          coverageDebounce = Timer(const Duration(milliseconds: 400), () {
            if (mounted && nightRenderer != null) unawaited(loadTerrain());
          });
        }
      } else {
        coverageDebounce?.cancel();
        if (old.location == next.location) {
          coverageDebounce = Timer(const Duration(milliseconds: 400), () {
            if (mounted && nightRenderer != null) unawaited(loadTerrain());
          });
        } else if (nightRenderer != null) {
          unawaited(loadTerrain());
        }
      }
    } else if (next.terrainForwardKm > 0 &&
        (old.azimuth != next.azimuth ||
            old.pitch != next.pitch ||
            old.roll != next.roll ||
            old.portrait != next.portrait ||
            old.sensor != next.sensor ||
            old.focalLength != next.focalLength)) {
      coverageDebounce?.cancel();
      coverageDebounce = Timer(const Duration(milliseconds: 400), () {
        if (mounted && nightRenderer != null) unawaited(loadTerrain());
      });
    } else if (old.focalLength != next.focalLength ||
        old.sensor != next.sensor ||
        old.portrait != next.portrait) {
      // Lens changes move the focal-length detail band, so resident patches need
      // a new mesh resolution even with forward fetching off.
      coverageDebounce?.cancel();
      coverageDebounce = Timer(const Duration(milliseconds: 400), () {
        if (mounted && nightRenderer != null) unawaited(loadTerrain());
      });
    }
    if (old.terrainRenderKm != next.terrainRenderKm ||
        old.location != next.location) {
      updateTerrainVisibility();
    }
    if (old.relitImagery != next.relitImagery ||
        old.weather != next.weather ||
        old.atmosphericEffects != next.atmosphericEffects ||
        old.weatherLightTransmission != next.weatherLightTransmission ||
        old.depthOfField != next.depthOfField ||
        old.exposureProcessing != next.exposureProcessing) {
      for (final entry in textures.entries) {
        applyTexture(entry.key, entry.value);
      }
    }
  }

  void updateCameraLight() {
    final active = world, light = cameraLight;
    if (active == null || light == null) return;
    final state = widget.state;
    if (state.exposureMode != ExposureMode.manual) {
      autoExposureStartFrame ??= active.renderStats.frameCount;
    } else {
      autoExposureStartFrame = null;
    }
    // Meter two unfilled frames after a lighting change, then hold exposure again.
    final ready =
        autoExposureStartFrame == null ||
        active.renderStats.frameCount - autoExposureStartFrame! >= 2;
    if (!ready) active.autoExposure.reset();
    final strength = state.relitImagery && ready
        ? state.cameraLightStrength / 100
        : 0.0;
    light
      ..intensity = strength * strength * 100000
      ..range = state.terrainRenderKm * 1000;
    cameraLightNode?.visible = light.intensity > 0;
  }

  void navigate(double forward, double right) {
    final next = moveCamera(widget.state, forward, right);
    if (identical(next, widget.state)) return;
    final field = cameraGroundField;
    if (field != null &&
        TileId.at(next.location).key == cameraGroundTile?.key) {
      final sampled = field.groundElevationAt(next.location);
      if (sampled == null) return;
      ground = sampled;
      navigationLocation = next.location;
      widget.onChanged(next.copyWith(groundElevation: ground));
    } else {
      navigationLocation = next.location;
      widget.onChanged(next);
    }
  }

  void updateTerrainVisibility() {
    for (final patch in patches.values) {
      patch.node.visible =
          terrainDistance(patch.id, widget.state.location) <=
          widget.state.terrainRenderKm * 1000;
      for (final node in waterNodes[patch.id.key] ?? <scene.Node>[]) {
        node.visible = patch.node.visible;
      }
    }
  }

  Future<void> loadTerrain({
    bool retry = false,
    bool resetSources = false,
  }) async {
    if (repository == null || imagery == null || nightRenderer == null) return;
    final location = widget.state.location;
    // shortcut: rebase on camera-tile exit; retain more height fields for uninterrupted long-range flight.
    final retainFrame =
        location == navigationLocation &&
        terrainOrigin != null &&
        TileId.at(location).key == TileId.at(terrainOrigin!).key;
    final origin = retainFrame ? terrainOrigin! : location;
    final rebase = terrainOrigin != origin;
    final tiles = terrainCoverage(widget.state);
    final wanted = tiles.map((tile) => tile.key).toSet();
    final center = TileId.at(origin);
    int resolution(TileId tile) => terrainMeshResolution(tile, widget.state);
    if (!rebase &&
        !resetSources &&
        !retry &&
        wanted.length == wantedTiles.length &&
        wanted.containsAll(wantedTiles) &&
        tiles.every(
          (tile) => patches[tile.key]?.resolution == resolution(tile),
        )) {
      return;
    }
    wantedTiles = wanted;
    tagGroundPoints.clear();
    terrainOrigin = origin;
    if (cancellation != null && !cancellation!.isCompleted) {
      cancellation!.complete();
    }
    final token = ++generation;
    final stop = cancellation = Completer<void>();
    for (final key in patches.keys.toList()) {
      if (!rebase && !resetSources && wanted.contains(key)) continue;
      for (final waterNode in waterNodes.remove(key) ?? <scene.Node>[]) {
        world!.remove(waterNode);
        terrainNodes.remove(waterNode);
      }
      final node = patches.remove(key)!.node;
      world!.remove(node);
      terrainNodes.remove(node);
      textures.remove(node);
      terrainProviders.remove(key);
      partialImagery.remove(key);
      imageProviders.remove(key);
      detailedImagery.remove(key);
    }
    setState(() {
      waterFailure = null;
      imageryLoading = false;
      imageryFailures = 0;
      loaded = patches.length;
      failed = 0;
      total = tiles.length;
      if (rebase || resetSources) {
        ground = null;
        cameraGroundField = null;
        cameraGroundTile = null;
      }
      loading = true;
    });
    final missing = tiles
        .where((tile) => patches[tile.key]?.resolution != resolution(tile))
        .toList();
    Future<void>? centerImagery, nearbyImagery;
    // Near-first jobs, bounded concurrency; overlapping resident patches keep their buffers/textures.
    for (var start = 0; start < missing.length; start += 3) {
      if (!mounted || token != generation) return;
      await Future.wait(
        missing.skip(start).take(3).map((id) async {
          try {
            final result = await repository!.load(
              id,
              origin,
              resolution(id),
              abort: stop.future,
            );
            if (!mounted || token != generation) return;
            final patch = result.patch;
            terrainProviders[id.key] = result.provider;
            final geometry = scene.MeshGeometry.fromArrays(
              positions: patch.positions,
              normals: patch.normals,
              texCoords: patch.uvs,
              indices: patch.indices,
              retainCpuData: false,
            );
            for (final waterNode
                in waterNodes.remove(id.key) ?? <scene.Node>[]) {
              world!.remove(waterNode);
              terrainNodes.remove(waterNode);
            }
            final previous = patches[id.key]?.node;
            final material =
                previous?.mesh!.primitives.single.material ??
                (scene.PhysicallyBasedMaterial()
                  ..baseColorFactor = vm.Vector4(0.32, 0.40, 0.25, 1)
                  ..roughnessFactor = 1
                  ..metallicFactor = 0);
            final node =
                previous ??
                      scene.Node(
                        name: id.key,
                        mesh: scene.Mesh(geometry, material),
                      )
                  ..visible =
                      terrainDistance(id, widget.state.location) <=
                      widget.state.terrainRenderKm * 1000;
            if (previous == null) {
              world!.add(node);
              terrainNodes.add(node);
            } else {
              node.mesh = scene.Mesh(geometry, material);
            }
            patches[id.key] = (
              id: id,
              node: node,
              resolution: patch.resolution,
              terrain: patch,
            );
            if (id.key == center.key) {
              final sampled = patch.groundElevationAt(widget.state.location);
              if (sampled == null) {
                throw const FormatException('Camera ground mesh unavailable');
              }
              cameraGroundField = patch;
              cameraGroundTile = id;
              ground = sampled;
              widget.onGroundElevationChanged(widget.state.location, sampled);
            }
            setState(() => loaded = patches.length);
            if (id.key == center.key) {
              centerImagery = loadImagery(
                token,
                stop,
                detail: false,
                centerOnly: true,
              );
            }
          } catch (failure) {
            if (!mounted || token != generation) return;
            debugPrint('PhotoSim terrain ${id.key}: $failure');
            setState(() => failed++);
          }
        }),
      );
      // Preview nearby surfaces in parallel; slow imagery must not block distant terrain.
      if (start == 0 && missing.length > 3 && mounted && token == generation) {
        nearbyImagery = loadImagery(token, stop, detail: false);
      }
    }
    if (mounted && token == generation) {
      setState(() => loading = false);
      // Masks/level estimation never hold up terrain or imagery jobs.
      unawaited(loadWater(token, stop, origin));
      await Future.wait([
        if (centerImagery != null) centerImagery!,
        ?nearbyImagery,
      ]);
      await loadImagery(token, stop, retry: retry);
    }
  }

  void applyTexture(scene.Node node, scene.Texture2D texture) {
    final primitive = node.mesh!.primitives.single;
    final geometry = primitive.geometry;
    final state = widget.state;
    // Display-referred surfaces bypass the backend's fog and depth-of-field passes.
    final displayReferred =
        !state.atmosphericEffects &&
        !state.depthOfField &&
        !state.exposureProcessing;
    final tint = vm.Vector4.all(state.weatherLightTransmission)..a = 1;
    final current = primitive.material;
    // The tint is a per-draw uniform: retint in place while dragging Light
    // transmission instead of allocating a material per tile per frame.
    if (!state.relitImagery &&
        current is scene.UnlitMaterial &&
        identical(current.baseColorTexture, texture) &&
        current.displayReferred == displayReferred) {
      current.baseColorFactor = tint;
      return;
    }
    final material = state.relitImagery
        ? (scene.PhysicallyBasedMaterial(baseColorTexture: texture)
            ..roughnessFactor = 1
            ..metallicFactor = 0)
        : (scene.UnlitMaterial(colorTexture: texture)
            ..displayReferred = displayReferred
            ..baseColorFactor = tint);
    // Reassign the mesh to notify Scene of the material change; geometry stays resident.
    node.mesh = scene.Mesh(geometry, material);
  }

  Future<void> loadImagery(
    int token,
    Completer<void> stop, {
    bool retry = false,
    bool detail = true,
    bool centerOnly = false,
  }) async {
    if (!mounted || token != generation) return;
    setState(() {
      imageryLoading = true;
      imageryFailures = 0;
    });
    final centerKey = TileId.at(widget.state.location).key;
    final entries =
        patches.values
            .where(
              (patch) =>
                  !imageryInFlight.contains((token, patch.id.key)) &&
                  (!centerOnly || patch.id.key == centerKey) &&
                  (!textures.containsKey(patch.node) ||
                      (retry &&
                          partialImagery.contains(patch.id.key) &&
                          !detailedImagery.contains(patch.id.key))),
            )
            .toList()
          ..sort(
            (a, b) => (b.id.key == centerKey ? 1 : 0).compareTo(
              a.id.key == centerKey ? 1 : 0,
            ),
          );
    Future<void> update(
      ({TileId id, scene.Node node, int resolution, TerrainPatch terrain})
      patch,
      int size,
    ) async {
      final key = (token, patch.id.key);
      if (!imageryInFlight.add(key)) return;
      try {
        final result = await imagery!.load(patch.id, size, abort: stop.future);
        final raster = result.raster;
        if (!mounted || token != generation) return;
        final texture = scene.Texture2D.fromPixels(
          raster.rgba,
          raster.size,
          raster.size,
          sampling: const scene.TextureSampling(
            addressMode: gpu.SamplerAddressMode.clampToEdge,
          ),
        );
        textures[patch.node] = texture;
        applyTexture(patch.node, texture);
        setState(() {
          imageProviders[patch.id.key] = result.providers;
          if (size == 1024) detailedImagery.add(patch.id.key);
          if (raster.partial) {
            partialImagery.add(patch.id.key);
          } else {
            partialImagery.remove(patch.id.key);
          }
        });
      } catch (failure) {
        if (!mounted || token != generation) return;
        // Retain an existing preview when higher resolution cannot be fetched.
        debugPrint('PhotoSim imagery ${patch.id.key}: $failure');
        setState(() => imageryFailures++);
      } finally {
        imageryInFlight.remove(key);
      }
    }

    for (var start = 0; start < entries.length; start += 3) {
      if (!mounted || token != generation) return;
      await Future.wait(
        entries.skip(start).take(3).map((entry) => update(entry, 256)),
      );
    }
    if (detail && mounted && token == generation) {
      final detailed =
          terrainImageryDetailTiles(
                patches.values.map((patch) => patch.id),
                widget.state,
              )
              .map((id) => patches[id.key]!)
              .where(
                (patch) =>
                    textures.containsKey(patch.node) &&
                    (retry || !detailedImagery.contains(patch.id.key)),
              )
              .toList();
      for (var start = 0; start < detailed.length; start += 3) {
        if (!mounted || token != generation) return;
        await Future.wait(
          detailed.skip(start).take(3).map((patch) => update(patch, 1024)),
        );
      }
    }
    if (mounted && token == generation) {
      setState(
        () => imageryLoading = imageryInFlight.any((key) => key.$1 == token),
      );
    }
  }

  Future<void> exportImage({bool previewOnly = false}) async {
    if (exporting || saving) return;
    widget.onPausePlayback?.call();
    // Captures may happen before the deferred label atlas finishes.
    await loadPlanetLabels();
    if (!mounted) return;
    setState(() {
      exporting = true;
      exportError = null;
    });
    try {
      // First frame applies the export render scale, second renders the scene
      // into the larger target; capturing before that would upscale the screen copy.
      await WidgetsBinding.instance.endOfFrame;
      await WidgetsBinding.instance.endOfFrame;
      if (!mounted) return;
      final snapshot = widget.state;
      final boundary =
          photoKey.currentContext!.findRenderObject()! as RenderRepaintBoundary;
      final region = photoRegion(
        boundary.size,
        snapshot.sensorWidth / snapshot.sensorHeight,
      );
      if (region.shortestSide < 32) {
        throw StateError('Photo region is too small to export');
      }
      final limit = math.min(
        maxExportSide / boundary.size.longestSide,
        math.sqrt(
          maxExportPixels / (boundary.size.width * boundary.size.height),
        ),
      );
      final ratio = math.min(
        MediaQuery.devicePixelRatioOf(context) * exportOversample,
        limit,
      );
      debugPrint(
        'PhotoSim export: ${(boundary.size.width * ratio).round()}x'
        '${(boundary.size.height * ratio).round()} '
        '@${ratio.toStringAsFixed(2)}x (render scale $exportOversample)',
      );
      final image = await boundary.toImage(pixelRatio: ratio);
      late final Uint8List bytes;
      try {
        final credits = {
          ...terrainProviders.values.map((provider) => provider.attribution),
          ...imageProviders.values
              .expand((providers) => providers)
              .map((provider) => provider.attribution),
          if (waterNodes.values.any((nodes) => nodes.isNotEmpty))
            waterAttribution,
          'Sky catalog: D3-Celestial / XHIP · BSD-3-Clause',
          'Milky Way: NASA/GSFC SVS · Gaia DR2: ESA/Gaia/DPAC',
        }.join(' · ');
        final width = (region.width * ratio).round();
        final height = (region.height * ratio).round();
        final description = enhancementPrompt(
          snapshot,
          credits: credits,
          width: width,
          height: height,
        );
        bytes = await encodePreview(
          image,
          '$credits\n'
          '${snapshot.timestamp.toIso8601String()} · ${snapshot.sensor.label} · ${snapshot.focalLength.toStringAsFixed(0)} mm · '
          'f/${snapshot.aperture.toStringAsFixed(1)} · ISO ${snapshot.iso.round()} · ${snapshot.shutterLabel} · ${snapshot.exposureMode.label} · ${snapshot.weather.label} (illustrative) · visibility ${snapshot.weatherVisibilityKm.toStringAsFixed(1)} km · light ${(snapshot.weatherLightTransmission * 100).round()}% · rain ${(snapshot.rainIntensity * 100).round()}% · ${snapshot.cloudType.label} ${(snapshot.cloudAmount * 100).round()}% · cloud seed ${snapshot.cloudSeed}',
          crop: Rect.fromLTRB(
            region.left * ratio,
            region.top * ratio,
            region.right * ratio,
            region.bottom * ratio,
          ),
        );
        if (!mounted) return;
        setState(() {
          exporting = false;
          exportBytes = bytes;
          exportState = snapshot;
          exportWidth = width;
          exportHeight = height;
          prompt.text = description;
        });
      } finally {
        image.dispose();
      }
      if (!previewOnly && mounted) await saveImage(bytes);
    } catch (failure) {
      if (mounted) {
        setState(
          () => exportError = failure is StateError
              ? '${failure.message}. Enlarge the window and try again.'
              : 'Could not render the PNG. Try again.',
        );
        ScaffoldMessenger.of(context)
          ..removeWorkspaceFeedback()
          ..showWorkspaceFeedback(SnackBar(content: Text(exportError!)));
      }
    } finally {
      if (mounted && exporting) setState(() => exporting = false);
    }
  }

  Future<void> saveImage(Uint8List bytes) async {
    if (saving) return;
    setState(() {
      saving = true;
      exportError = null;
    });
    try {
      if (Platform.isAndroid) {
        await const MethodChannel('photosim/export').invokeMethod<String>(
          'savePng',
          {
            'bytes': bytes,
            'name':
                'photosim-${DateTime.now().toUtc().microsecondsSinceEpoch}.png',
          },
        );
        if (!mounted) return;
        ScaffoldMessenger.of(context)
          ..removeWorkspaceFeedback()
          ..showWorkspaceFeedback(
            const SnackBar(content: Text('Saved PNG to Pictures/PhotoSim.')),
          );
        return;
      }
      final directory =
          await getDownloadsDirectory() ??
          await getApplicationDocumentsDirectory();
      if (!mounted) return;
      var path =
          '${directory.path}/photosim-${DateTime.now().toUtc().microsecondsSinceEpoch}.png';
      var picks = 0;
      final destination = await showDialog<String>(
        context: context,
        builder: (context) => AlertDialog(
          title: const Text('Export PNG'),
          content: SizedBox(
            width: 560,
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const Text(
                    'Exports the framed photo region with weather, depth of field and source credits; no frame, lens label, crosshair or controls. Rendered again at twice the screen pixel density for the saved file. Maximum 6144 px / 20 MP. Existing files are never overwritten.',
                  ),
                  const SizedBox(height: 16),
                  StatefulBuilder(
                    builder: (context, setPath) => TextFormField(
                      // A new key re-seeds the field after browsing.
                      key: ValueKey(picks),
                      initialValue: path,
                      onChanged: (value) => path = value,
                      onFieldSubmitted: (value) =>
                          Navigator.pop(context, value.trim()),
                      decoration: InputDecoration(
                        labelText: 'Absolute PNG path',
                        suffixIcon: IconButton(
                          tooltip: 'Browse for save location',
                          icon: const Icon(Icons.folder_open),
                          onPressed: () async {
                            final file = File(path.trim());
                            final picked = await getSaveLocation(
                              initialDirectory: file.parent.path,
                              suggestedName: file.uri.pathSegments.last,
                              acceptedTypeGroups: const [
                                XTypeGroup(label: 'PNG', extensions: ['png']),
                              ],
                            );
                            if (picked == null || !context.mounted) return;
                            path = picked.path.toLowerCase().endsWith('.png')
                                ? picked.path
                                : '${picked.path}.png';
                            setPath(() => picks++);
                          },
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('Cancel'),
            ),
            TextButton(
              onPressed: () => Navigator.pop(context, path.trim()),
              child: const Text('Save PNG'),
            ),
          ],
        ),
      );
      if (destination == null) return;
      final file = await savePreview(destination, bytes);
      if (!mounted) return;
      ScaffoldMessenger.of(context)
        ..removeWorkspaceFeedback()
        ..showWorkspaceFeedback(
          SnackBar(content: SelectableText('Exported PNG · ${file.path}')),
        );
    } catch (failure) {
      if (mounted) {
        setState(() => exportError = saveFailureMessage(failure));
        ScaffoldMessenger.of(context)
          ..removeWorkspaceFeedback()
          ..showWorkspaceFeedback(SnackBar(content: Text(exportError!)));
      }
    } finally {
      if (mounted) setState(() => saving = false);
    }
  }

  @override
  void dispose() {
    prompt.dispose();
    renderActivity?.cancel();
    renderActive.dispose();
    animationClock.stop();
    coverageDebounce?.cancel();
    generation++;
    if (cancellation != null && !cancellation!.isCompleted) {
      cancellation!.complete();
    }
    if (ownsClient) client.close();
    world?.dispose();
    terrainNodes.clear();
    patches.clear();
    waterNodes.clear();
    textures.clear();
    world = null;
    super.dispose();
  }

  void showSources() => showDialog<void>(
    context: context,
    builder: (context) => AlertDialog(
      title: const Text('Terrain & imagery sources and limitations'),
      content: SizedBox(
        width: 620,
        child: SingleChildScrollView(
          child: SelectableText(
            'Preferred terrain: © Mapterhorn · https://mapterhorn.com/attribution\n'
            'Account-free tiles combine Copernicus GLO-30 with open regional terrain. '
            'Nominal source grids can be 1–10 m where available, but this preview still uses '
            'a coarse mesh and does not display native lidar detail. '
            'Global zoom-12 tiles are cropped where higher zooms are absent. '
            'Mapzen remains the independent fallback.\n\n'
            'Static water surfaces: $waterAttribution. HydroLAKES v1.0 polygons preserve islands and share one dataset elevation per identified lake, including across atlas boundaries. Heights are pour-point estimates, not surveyed or live levels. MODIS/DEM lake masks remain an outage fallback. Coastline-classified ocean uses approximate mean sea level (0 m in the uncorrected terrain reference), with coarse historical mask coverage. OpenFreeMap / OpenMapTiles river polygons from OpenStreetMap follow the loaded terrain slope with animated water; river heights are approximate, not surveyed. No tides, hydraulic flow or live levels. Water is clipped to source coverage. Toggle in Settings → Data sources.\n\n'
            'Optional NASA sources (Settings → Data sources; no API key): '
            'NASA WorldWind USGS NED 10 m (contiguous US) and NASA/METI ASTER GDEM v2 30 m '
            'are tried after Mapterhorn, before Mapzen. ASTER GDEM is a product of METI and NASA. '
            'NASA EOSDIS GIBS / USGS-NASA Landsat WELD true-color annual mosaic 2000 '
            'is tried after regional aerial imagery, before EOX. '
            'NASA data is not necessarily higher resolution; source dates and height datums remain uncorrected.\n\n'
            'Mapzen Terrain Tiles · AWS Open Data\n'
            'Source credits: tilezen/joerd docs/attribution.md on GitHub.\n\n'
            'ArcticDEM: DEM(s) created from DigitalGlobe, Inc., imagery; funded under NSF awards 1043681, 1559691, 1542736.\n'
            'Australia: © Commonwealth of Australia (Geoscience Australia) 2017.\n'
            'Austria: © offene Daten Österreichs – Digitales Geländemodell (DGM) Österreich.\n'
            'Canada: Contains information licensed under the Open Government Licence – Canada.\n'
            'Europe: Produced using Copernicus data and information funded by the European Union – EU-DEM layers.\n'
            'Global ETOPO1: DOC/NOAA/NESDIS/NCEI, US Department of Commerce; US Government material.\n'
            'Mexico: INEGI, Continental relief, 2016.\n'
            'New Zealand: Copyright 2011 Crown copyright (c) Land Information New Zealand and the New Zealand Government (All rights reserved).\n'
            'Norway: © Kartverket.\n'
            'United Kingdom: © Environment Agency copyright and/or database right 2015. All rights reserved.\n'
            'US 3DEP and global GMTED2010/SRTM: courtesy of the US Geological Survey.\n\n'
            'Elevation source datum is uncorrected. Ground height follows the downloaded raster, not a surveyed site. '
            'Bounded distance/FOV coverage and coarse meshes are not suitable for precise distant-horizon predictions. '
            'Imagery automatically prefers regional aerial sources over the global mosaic.\n'
            'USGS, USDA, The National Map: Orthoimagery (NAIP, public domain).\n'
            'France: © IGN · BD ORTHO · Licence Ouverte 2.0.\n'
            'Switzerland: ©swisstopo · SWISSIMAGE (open government data).\n'
            'Global: EOxCloudless https://cloudless.eox.at by EOX IT Services GmbH '
            '(Contains modified Copernicus Sentinel data 2016) · CC BY 4.0 '
            '(https://creativecommons.org/licenses/by/4.0/). '
            'Only the freely reusable 2016 mosaic is used, not newer non-commercial layers. '
            'Source orthophotos can reach 20 cm in France and 10–25 cm in Switzerland; '
            'the global mosaic is about 10 m. Service limits and the current terrain textures '
            'downsample these sources; native aerial detail is not displayed. '
            'The mosaic acquisition dates vary and are not yet queried; they do not follow simulation time. '
            'Natural imagery preserves original colors and baked-in lighting. Relighting is approximate and can double existing shadows. '
            'Missing regional pixels fall back to the global mosaic. If all sources fail, '
            'the green surface remains a labeled fallback material. '
            'Solar direction is calculated locally with Astronomia (Meeus, MIT); brightness and sky appearance are approximate. '
            'Sun/Moon readouts omit atmospheric refraction. The Moon uses NASA SVS/LRO surface color with approximate pole orientation, no libration or crater relief; '
            'moonlight brightness is an artistic approximation, not calibrated exposure. '
            'Stars: XHIP (Anderson & Francis, 2012), via D3-Celestial (Olaf Frohn, BSD-3-Clause). '
            'Milky Way: NASA/Goddard SVS Deep Star Maps 2020 (Gaia DR2: ESA/Gaia/DPAC). Constellation names and illustrative connecting figures '
            'also come from D3-Celestial; figures are not official IAU boundaries. Night-sky brightness and star sizes are artistic.\n\n'
            'Mapterhorn upstream source credits and license references:\n\n$terrainCredits',
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () =>
              showLicensePage(context: context, applicationName: 'PhotoSim'),
          child: const Text('Software & sky-data licenses'),
        ),
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Close'),
        ),
      ],
    ),
  );

  @override
  Widget build(BuildContext context) {
    return Stack(
      fit: StackFit.expand,
      children: [
        ExcludeFocus(
          excluding: widget.exportMode,
          child: ExcludeSemantics(
            excluding: widget.exportMode,
            child: IgnorePointer(
              ignoring: widget.exportMode,
              child: TickerMode(
                enabled: !widget.exportMode || exporting || exportBytes == null,
                child: buildPreview(context),
              ),
            ),
          ),
        ),
        if (widget.exportMode)
          ExportPanel(
            bytes: exportBytes,
            prompt: prompt,
            busy: exporting || saving,
            ready:
                world != null &&
                ground != null &&
                !loading &&
                !imageryLoading &&
                error == null,
            stale: exportState != null && !identical(exportState, widget.state),
            error:
                exportError ??
                (error == null ? null : '3D rendering unavailable: $error'),
            width: exportWidth,
            height: exportHeight,
            onRender: () => exportImage(previewOnly: true),
            onSave: () => saveImage(exportBytes!),
          ),
      ],
    );
  }

  void pickTag(
    Offset position,
    Size viewport,
    scene.PerspectiveCamera camera,
    LocalFrame terrainFrame,
    ValueChanged<LatLng> onPlaced,
  ) {
    // The GPU canvas is mirrored horizontally, but the input layer is not.
    final viewRay = camera.screenPointToRay(
      Offset(viewport.width - position.dx, position.dy),
      viewport,
    );
    final ray = vm64.Ray();
    ray.origin.setValues(viewRay.origin.x, viewRay.origin.y, viewRay.origin.z);
    ray.direction.setValues(
      viewRay.direction.x,
      viewRay.direction.y,
      viewRay.direction.z,
    );
    if (terrainFrame.origin != widget.state.location) {
      final toTerrain = terrainFrame.transformFrom(
        LocalFrame(widget.state.location),
      );
      toTerrain.transform3(ray.origin);
      toTerrain.rotate3(ray.direction);
    }
    // The ray runs from the near plane (0) to the far plane (1).
    var limit = 1.0;
    double? nearest;
    for (final patch in patches.values) {
      if (!patch.node.visible) continue;
      final hit = patch.terrain.intersectSurface(ray, limit);
      if (hit != null) nearest = limit = hit;
    }
    if (nearest != null) {
      ScaffoldMessenger.maybeOf(context)?.removeWorkspaceFeedback();
      onPlaced(terrainFrame.locationOf(ray.at(nearest)));
    } else {
      ScaffoldMessenger.maybeOf(context)
        ?..removeWorkspaceFeedback()
        ..showWorkspaceFeedback(
          const SnackBar(
            content: Text(
              'No terrain here. Tap loaded ground to place the tag.',
            ),
          ),
        );
    }
  }

  Iterable<Widget> tagPins(
    Size viewport,
    vm.Matrix4 projection,
    LocalFrame terrainFrame,
  ) sync* {
    final clip = vm.Vector4.zero();
    for (final tag in widget.state.tags) {
      final location = tag.location;
      final patch = patches[TileId.at(location).key];
      if (patch == null || !patch.node.visible) continue;
      var cached = tagGroundPoints[location];
      if (cached == null || cached.$1 != patch.terrain) {
        final elevation = patch.terrain.surfaceElevationAt(location);
        final point = elevation == null
            ? null
            : terrainFrame.project(location, elevation);
        cached = tagGroundPoints[location] = (
          patch.terrain,
          point == null ? null : vm.Vector3(point.x, point.y, point.z),
        );
      }
      final point = cached.$2;
      if (point == null) continue;
      clip.setValues(point.x, point.y, point.z, 1);
      projection.transform(clip);
      final w = clip.w;
      if (w <= 0 ||
          clip.z < 0 ||
          clip.z > w ||
          clip.x.abs() > w ||
          clip.y.abs() > w) {
        continue;
      }
      yield Positioned(
        left: (1 - clip.x / w) * viewport.width / 2 - TerrainTagPin.width / 2,
        top: (1 - clip.y / w) * viewport.height / 2 - TerrainTagPin.height,
        width: TerrainTagPin.width,
        height: TerrainTagPin.height,
        child: TerrainTagPin(tag.name),
      );
    }
  }

  Widget buildPreview(BuildContext context) {
    if (error != null) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(32),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Icon(Icons.warning_amber, size: 40),
              const SizedBox(height: 16),
              const Text('3D rendering is unavailable. The map still works.'),
              const SizedBox(height: 8),
              SelectableText('$error'),
              const Text(
                'Requires Flutter GPU / Impeller and a compatible graphics driver.',
              ),
            ],
          ),
        ),
      );
    }
    final credits = {
      if (waterNodes.values.any((nodes) => nodes.isNotEmpty)) waterAttribution,
      ...terrainProviders.values.map((provider) => provider.attribution),
      ...imageProviders.values
          .expand((providers) => providers)
          .map((provider) => provider.attribution),
    }.join(' · ');
    final active = world;
    if (active == null || moonRenderer == null || nightRenderer == null) {
      return const Center(child: CircularProgressIndicator());
    }
    final state = widget.state;
    final frame = state.cameraFrame;
    // Drifting clouds and rippling water need frames even when the camera is idle.
    final animating =
        state.cloudAmount > 0 ||
        waterNodes.values.any((nodes) => nodes.isNotEmpty);
    final eye = vm.Vector3(
      0,
      state.cameraElevation ?? (ground ?? 0) + state.height,
      0,
    );
    cameraLightNode?.position = eye;
    updateCameraLight();
    final anchor = terrainOrigin;
    final transform = anchor == null || anchor == state.location
        ? vm.Matrix4.identity()
        : vm.Matrix4.fromList(
            LocalFrame(state.location)
                .transformFrom(LocalFrame(anchor))
                .storage,
          );
    for (final node in terrainNodes) {
      node.localTransform = transform;
    }
    final direction = vm.Vector3(
      frame.forward.x,
      frame.forward.y,
      frame.forward.z,
    );
    final cameraUp = vm.Vector3(frame.up.x, frame.up.y, frame.up.z);
    final skyLayerState = widget.cleanPreview
        ? state.copyWith(
            showConstellations: false,
            target: CelestialTarget.none,
          )
        : state;
    final sky = state.sky;
    // shortcut: Auto meters the whole context canvas; add backend ROI metering for photo-only Auto.
    configurePhotography(active, state, sky: sky);
    // An export re-renders the frame above the device pixel ratio before it is
    // captured; configurePhotography has just reset renderScale to the on-screen
    // tier, so raise it again for the exported frame only.
    if (exporting) {
      active.renderScale = math.max(active.renderScale, exportOversample);
    }
    final sun = sky.sun;
    // Mean J2000 lunar pole; the texture's near side stays Earth-facing without libration.
    final lunarPole = state.observerFrame.direction(
      269.9949 * math.pi / 180,
      66.5392 * math.pi / 180,
    );
    moonRenderer!.update(sky, eye, lunarPole);
    nightRenderer?.update(
      skyLayerState,
      eye,
      frame: state.observerFrame,
      sky: sky,
    );
    final sunDirection = vm.Vector3(
      sun.direction.x,
      sun.direction.y,
      sun.direction.z,
    );
    final solarLight = sunlight(sun.altitude, optics: state.atmosphereOptics);
    // Do not retain baked daylight after jumping across the solar horizon.
    if ((skySource!.sunDirection.y > 0) != (sunDirection.y > 0)) {
      active.skyEnvironment = null;
    }
    skySource!
      ..sunDirection = sunDirection
      ..sunAngularRadius = sun.angularRadius
      ..optics = state.atmosphereOptics
      ..sunFlatten = 0.24 * (1 - (sun.altitude / 5).clamp(0.0, 1.0))
      ..energy = state.weatherLightTransmission
      ..moonDirection = vm.Vector3(
        sky.moon.direction.x,
        sky.moon.direction.y,
        sky.moon.direction.z,
      )
      // shortcut: preview-relative lunar radiance, calibrate together with direct moonlight for photometry.
      ..lunarRadiance =
          0.2 * moonlightScale * sky.moonIllumination * sky.moonIllumination
      ..observerHeight = eye.y
      ..viewSamples = switch (state.renderQuality) {
        RenderQuality.performance => 4,
        RenderQuality.balanced => 8,
        RenderQuality.high => 12,
      }
      ..lightSamples = state.renderQuality == RenderQuality.high ? 12 : 8;
    cloudRenderer!.update(state, eye, reflectionMaterial: waterMaterial);
    final cloudTransmission = cloudLightTransmission(state);
    active.environmentIntensity = cloudTransmission;
    final transmission = state.weatherLightTransmission * cloudTransmission;
    moonRenderer!.node.visible = true;
    final lightingSky = active.skybox!.source as scene.ShaderSkySource;
    if (!identical(active.skyEnvironment?.source, lightingSky)) {
      active.skyEnvironment = scene.SkyEnvironment(lightingSky);
    }
    final faceResolution = switch (state.renderQuality) {
      RenderQuality.performance => 32,
      RenderQuality.balanced => 64,
      RenderQuality.high => 128,
    };
    active.skyEnvironment!
      ..faceResolution = faceResolution
      ..equirectWidth = faceResolution * 4;
    final moon = sky.moon.direction;
    // The one shadow-casting light follows the Moon once the Sun is below horizontal;
    // after moonset it carries only the skyglow, from overhead like the whole sky.
    active.directionalLight!
      ..direction = sun.altitude > 0
          ? -sunDirection
          : moon.y > 0
          ? -vm.Vector3(moon.x, moon.y, moon.z)
          : vm.Vector3(0, -1, 0)
      ..intensity =
          (sun.altitude > 0
              ? solarLight.intensity
              : moonlightIntensity(sky) + skyglowIntensity(sky)) *
          transmission
      ..color = sun.altitude > 0
          ? vm.Vector3(solarLight.red, solarLight.green, solarLight.blue)
          : vm.Vector3(0.85, 0.90, 1);
    final exportBlocked = exporting
        ? 'Export in progress'
        : ground == null || loading
        ? 'Available once terrain has loaded'
        : imageryLoading
        ? 'Available once imagery has finished loading'
        : null;
    return LayoutBuilder(
      builder: (context, bounds) => Stack(
        fit: StackFit.expand,
        children: [
          ground == null && !loading
              ? const Center(
                  child: Text(
                    'Camera ground tile unavailable. Retry terrain or select another location.',
                  ),
                )
              : WasdNavigation(
                  enabled:
                      !exporting &&
                      cameraGroundField != null &&
                      cameraGroundTile?.key == TileId.at(state.location).key,
                  onMove: navigate,
                  child: CameraGestures(
                    state: state,
                    onChanged: widget.onChanged,
                    child: LayoutBuilder(
                      builder: (context, constraints) {
                        // shortcut: stream for the photo frustum; add viewport-aware prefetch for outer context if needed.
                        final region = photoRegion(
                          constraints.biggest,
                          state.sensorWidth / state.sensorHeight,
                        );
                        nightRenderer?.updateLabels(skyLayerState, region.size);
                        // Keep physical CoC calibrated to photo pixels, not the larger context canvas.
                        active.depthOfField.blurScale =
                            constraints.maxHeight > 0
                            ? region.height / constraints.maxHeight
                            : 1;
                        final viewport = constraints.biggest;
                        final camera = scene.PerspectiveCamera(
                          position: eye,
                          target: eye + direction,
                          up: cameraUp,
                          fovRadiansY: previewVerticalFov(state, viewport),
                          fovNear: 0.5,
                          fovFar: previewFarDistanceMeters,
                        );
                        final onPlaced = widget.onTagPlaced;
                        final showTags =
                            !widget.cleanPreview && !widget.exportMode;
                        final pickEnabled =
                            showTags && !exporting && onPlaced != null;
                        final terrainFrame =
                            anchor != null &&
                                showTags &&
                                !viewport.isEmpty &&
                                (pickEnabled || state.tags.isNotEmpty)
                            ? LocalFrame(anchor)
                            : null;
                        final preview = Stack(
                          fit: StackFit.expand,
                          children: [
                            RepaintBoundary(
                              key: photoKey,
                              child: Stack(
                                fit: StackFit.expand,
                                children: [
                                  Semantics(
                                    label: state.showConstellations
                                        ? 'Constellation guides. Labels in the photo field of view: ${nightRenderer!.constellations?.activeNames.join(', ') ?? ''}. Terrain may occlude labels.'
                                        : '3D photography preview',
                                    // Scene's +Z-forward camera reverses east/west in our ENU axes.
                                    child: Transform.flip(
                                      flipX: true,
                                      child: RepaintBoundary(
                                        child: ValueListenableBuilder<bool>(
                                          valueListenable: renderActive,
                                          builder:
                                              (context, activeRefresh, _) =>
                                                  TickerMode(
                                                    // A draw-rate cap leaves the vsync ticker running even when nothing changes.
                                                    enabled:
                                                        exporting ||
                                                        activeRefresh ||
                                                        animating,
                                                    child: scene.SceneView(
                                                      active,
                                                      maxFrameRate:
                                                          activeRefresh ||
                                                              exporting
                                                          ? null
                                                          : 24,
                                                      onTick: (_, _) =>
                                                          animateScene(),
                                                      camera: camera,
                                                    ),
                                                  ),
                                        ),
                                      ),
                                    ),
                                  ),
                                  if (state.weather == Weather.rain &&
                                      state.rainIntensity > 0)
                                    RainOverlay(intensity: state.rainIntensity),
                                ],
                              ),
                            ),
                            PhotographyOverlays(
                              state: state,
                              showGuides: !widget.cleanPreview,
                            ),
                            if (terrainFrame != null && state.tags.isNotEmpty)
                              ...tagPins(
                                viewport,
                                camera.getViewTransform(viewport)
                                  ..multiply(transform),
                                terrainFrame,
                              ),
                          ],
                        );
                        final canPick = pickEnabled && terrainFrame != null;
                        return MouseRegion(
                          cursor: canPick
                              ? SystemMouseCursors.precise
                              : MouseCursor.defer,
                          child: GestureDetector(
                            behavior: HitTestBehavior.opaque,
                            onTapUp: canPick
                                ? (details) => pickTag(
                                    details.localPosition,
                                    viewport,
                                    camera,
                                    terrainFrame,
                                    onPlaced,
                                  )
                                : null,
                            child: preview,
                          ),
                        );
                      },
                    ),
                  ),
                ),
          if (!widget.cleanPreview)
            Align(
              alignment: Alignment.topRight,
              child: bounds.maxHeight < 400 || statusCollapsed
                  ? Card(
                      key: const ValueKey('preview-actions'),
                      margin: const EdgeInsets.all(12),
                      child: PreviewTools(
                        constellations: state.showConstellations,
                        onConstellations: () => widget.onChanged(
                          state.copyWith(
                            showConstellations: !state.showConstellations,
                          ),
                        ),
                        onExport: exportBlocked == null ? exportImage : null,
                        exportBlocked: exportBlocked,
                        warning:
                            failed > 0 ||
                            waterFailure != null ||
                            imageryFailures > 0,
                        onShowStatus: statusCollapsed
                            ? () => setState(() => statusCollapsed = false)
                            : null,
                      ),
                    )
                  : ConstrainedBox(
                      constraints: BoxConstraints(
                        maxWidth: 540,
                        maxHeight: bounds.maxHeight * 0.4,
                      ),
                      child: Card(
                        key: const ValueKey('preview-actions'),
                        elevation: 4,
                        color: Theme.of(context).colorScheme.surfaceContainer
                            .withValues(alpha: 0.9),
                        margin: const EdgeInsets.all(12),
                        clipBehavior: Clip.antiAlias,
                        child: SingleChildScrollView(
                          child: Padding(
                            padding: const EdgeInsets.all(8),
                            child: Column(
                              mainAxisSize: MainAxisSize.min,
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                DefaultTextStyle.merge(
                                  style: Theme.of(context).textTheme.bodySmall,
                                  child: Wrap(
                                    spacing: 16,
                                    runSpacing: 4,
                                    crossAxisAlignment:
                                        WrapCrossAlignment.center,
                                    children: [
                                      Tooltip(
                                        key: const ValueKey(
                                          'terrain-cache-count',
                                        ),
                                        message:
                                            '${repository?.cacheHits ?? 0} cached · ${repository?.downloads ?? 0} downloaded',
                                        child: Text(
                                          'Terrain $loaded/$total${loading ? ' · loading' : ''}',
                                          key: const ValueKey('terrain-status'),
                                        ),
                                      ),
                                      Tooltip(
                                        key: const ValueKey(
                                          'imagery-cache-count',
                                        ),
                                        message:
                                            '${imagery?.cacheHits ?? 0} cached · ${imagery?.downloads ?? 0} downloaded',
                                        child: Text(
                                          'Imagery ${textures.length}/$loaded${imageryLoading ? ' · loading' : ''}',
                                          key: const ValueKey('imagery-status'),
                                        ),
                                      ),
                                      if (textures.length < loaded ||
                                          partialImagery.isNotEmpty)
                                        const Tooltip(
                                          message: 'Fallback surface where imagery is missing',
                                          child: Text('Partial imagery'),
                                        ),
                                      IconButton(
                                        key: const ValueKey('collapse-status'),
                                        tooltip: 'Collapse status panel',
                                        visualDensity: VisualDensity.compact,
                                        iconSize: 18,
                                        onPressed: () => setState(
                                          () => statusCollapsed = true,
                                        ),
                                        icon: const Icon(Icons.unfold_less),
                                      ),
                                      Tooltip(
                                        message: Platform.isAndroid
                                            ? 'Drag to aim · Pinch to zoom · Place the camera on the map to move'
                                            : 'Click preview · Drag to aim · Scroll to zoom · WASD: 100 m/s, follows terrain',
                                        child: const Icon(
                                          Icons.help_outline,
                                          size: 16,
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                                const SizedBox(height: 4),
                                Wrap(
                                  spacing: 12,
                                  runSpacing: 8,
                                  crossAxisAlignment: WrapCrossAlignment.center,
                                  children: [
                                    FilterChip(
                                      label: const Text('Constellations'),
                                      showCheckmark: false,
                                      avatar: const Icon(
                                        Icons.auto_awesome,
                                        size: 18,
                                      ),
                                      tooltip: 'Show constellation names and connecting figures (planning guides, not IAU boundaries)',
                                      selected: state.showConstellations,
                                      onSelected: (value) => widget.onChanged(
                                        state.copyWith(
                                          showConstellations: value,
                                        ),
                                      ),
                                    ),
                                    Tooltip(
                                      message: exportBlocked ?? 'Render and save the framed photo as a PNG',
                                      child: OutlinedButton.icon(
                                        onPressed: exportBlocked == null
                                            ? exportImage
                                            : null,
                                        icon: const Icon(Icons.image_outlined),
                                        label: Text(
                                          exporting
                                              ? 'Exporting…'
                                              : 'Export PNG',
                                        ),
                                      ),
                                    ),
                                  ],
                                ),
                                if (!widget.cleanPreview &&
                                    (failed > 0 ||
                                        repository?.cacheWarning != null))
                                  Padding(
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 16,
                                    ),
                                    child: Row(
                                      children: [
                                        Expanded(
                                          child: Text(
                                            failed > 0
                                                ? '$failed terrain tiles unavailable. Check your connection, then retry.'
                                                : repository!.cacheWarning!,
                                          ),
                                        ),
                                        TextButton(
                                          onPressed: loading || imageryLoading
                                              ? null
                                              : () => loadTerrain(retry: true),
                                          child: const Text('Retry terrain'),
                                        ),
                                      ],
                                    ),
                                  ),
                                if (!widget.cleanPreview &&
                                    waterFailure != null)
                                  Padding(
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 16,
                                    ),
                                    child: Row(
                                      children: [
                                        Expanded(child: Text(waterFailure!)),
                                        TextButton(
                                          onPressed: loading
                                              ? null
                                              : () => loadTerrain(retry: true),
                                          child: const Text('Retry water'),
                                        ),
                                      ],
                                    ),
                                  ),
                                if (!widget.cleanPreview &&
                                    (imageryFailures > 0 ||
                                        imagery?.cacheWarning != null))
                                  Padding(
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 16,
                                    ),
                                    child: Row(
                                      children: [
                                        Expanded(
                                          child: Text(
                                            imageryFailures > 0
                                                ? 'Imagery unavailable or incomplete: check your connection, then retry. Terrain remains usable.'
                                                : imagery!.cacheWarning!,
                                          ),
                                        ),
                                        TextButton(
                                          onPressed: loading || imageryLoading
                                              ? null
                                              : () => loadImagery(
                                                  generation,
                                                  cancellation!,
                                                  retry: true,
                                                ),
                                          child: const Text('Retry imagery'),
                                        ),
                                      ],
                                    ),
                                  ),
                              ],
                            ),
                          ),
                        ),
                      ),
                    ),
            ),
          if (!widget.cleanPreview)
            Positioned(
              left: 0,
              right: 0,
              bottom: 0,
              child: Material(
                key: const ValueKey('preview-info'),
                color: Theme.of(context).colorScheme.surfaceContainer
                    .withValues(alpha: 0.9),
                child: Tooltip(
                  message:
                      '${credits.isEmpty ? 'Terrain & imagery sources' : credits}\nClick for sources and licenses',
                  child: InkWell(
                    key: const ValueKey('preview-sources'),
                    onTap: showSources,
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 8,
                        vertical: 3,
                      ),
                      child: Text(
                        credits.isEmpty
                            ? '© Terrain & imagery sources'
                            : credits,
                        key: const ValueKey('preview-credit'),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        textAlign: TextAlign.right,
                        style: Theme.of(context).textTheme.bodySmall,
                      ),
                    ),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}
