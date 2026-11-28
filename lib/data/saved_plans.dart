import 'dart:convert';
import 'dart:io';

import 'package:latlong2/latlong.dart';

import '../core/atmosphere.dart';
import '../models/simulation_state.dart';
import '../models/terrain_tags.dart';

class SavedPlan {
  SavedPlan(this.name, this.state, {this.file}) {
    if (name.trim().isEmpty || name.length > 80) {
      throw const FormatException('Plan name must contain 1–80 characters');
    }
  }
  final String name;
  final SimulationState state;

  /// The file a loaded plan came from; not serialized.
  final File? file;

  /// Shared by [encode] and [AppSession], which nests this map directly instead of
  /// pretty-printing to a string and parsing it back on every session save.
  Map<String, Object?> toJson() => {
    'version': 2,
    'name': name,
    'timestamp': state.timestamp.toIso8601String(),
    'latitude': state.latitude,
    'longitude': state.longitude,
    'azimuth': state.azimuth,
    'pitch': state.pitch,
    'roll': state.roll,
    'portrait': state.portrait,
    'showCrosshair': state.showCrosshair,
    'showGrid': state.showGrid,
    'showLevel': state.showLevel,
    'exposureMode': state.exposureMode.name,
    'iso': state.iso,
    'shutterSeconds': state.shutterSeconds,
    'exposureCompensation': state.exposureCompensation,
    'whiteBalance': state.whiteBalance,
    'height': state.height,
    'fixedElevation': state.fixedElevation,
    'sensor': state.sensor.name,
    'focalLength': state.focalLength,
    'target': state.target.name,
    'relitImagery': state.relitImagery,
    'useNasaData': state.useNasaData,
    'showWater': state.showWater,
    'cameraLightStrength': state.cameraLightStrength,
    'showConstellations': state.showConstellations,
    'terrainRings': state.terrainRings,
    'terrainForwardKm': state.terrainForwardKm,
    'terrainRenderKm': state.terrainRenderKm,
    'renderQuality': state.renderQuality.name,
    'antialiasing': state.antialiasing.name,
    'weather': state.weather.name,
    'weatherVisibilityKm': state.weatherVisibilityKm,
    'weatherLightTransmission': state.weatherLightTransmission,
    'rainIntensity': state.rainIntensity,
    'cloudType': state.cloudType.name,
    'cloudAmount': state.cloudAmount,
    'cloudSeed': state.cloudSeed,
    'aerosolType': state.aerosolType.name,
    'aerosolOpticalDepth': state.aerosolOpticalDepth,
    'humidity': state.humidity,
    'ozoneColumnDu': state.ozoneColumnDu,
    'depthOfField': state.depthOfField,
    'aperture': state.aperture,
    'focusDistance': state.focusDistance,
    if (state.tags.isNotEmpty)
      'tags': [
        for (final tag in state.tags)
          {
            'name': tag.name,
            'latitude': tag.location.latitude,
            'longitude': tag.location.longitude,
          },
      ],
  };

  String encode() => const JsonEncoder.withIndent('  ').convert(toJson());

  static SavedPlan decode(String source) {
    if (utf8.encode(source).length > 32768) {
      throw const FormatException('Plan exceeds 32 KiB');
    }
    final Object? json = jsonDecode(source);
    if (json is! Map<String, Object?> ||
        json['version'] is! int ||
        ![1, 2].contains(json['version'])) {
      throw const FormatException('Unsupported plan format/version');
    }
    try {
      final timestamp = DateTime.parse(json['timestamp'] as String);
      if (!timestamp.isUtc ||
          timestamp.toIso8601String() != json['timestamp']) {
        throw const FormatException('Plan timestamp must be canonical UTC');
      }
      double number(String key) => (json[key] as num).toDouble();
      final tags = json['tags'] as List<Object?>?;
      return SavedPlan(
        json['name'] as String,
        SimulationState(
          timestamp: timestamp,
          latitude: number('latitude'),
          longitude: number('longitude'),
          azimuth: number('azimuth'),
          pitch: number('pitch'),
          roll: (json['roll'] as num?)?.toDouble() ?? 0,
          portrait: json['portrait'] as bool? ?? false,
          showCrosshair: json['showCrosshair'] as bool? ?? true,
          showGrid: json['showGrid'] as bool? ?? false,
          showLevel: json['showLevel'] as bool? ?? false,
          exposureMode: ExposureMode.values.byName(
            json['exposureMode'] as String? ?? 'enhanced',
          ),
          iso: (json['iso'] as num?)?.toDouble() ?? 100,
          shutterSeconds:
              (json['shutterSeconds'] as num?)?.toDouble() ?? 1 / 125,
          exposureCompensation:
              (json['exposureCompensation'] as num?)?.toDouble() ?? 0,
          whiteBalance: (json['whiteBalance'] as num?)?.toDouble() ?? 6500,
          height: number('height'),
          fixedElevation: (json['fixedElevation'] as num?)?.toDouble(),
          sensor: Sensor.values.byName(json['sensor'] as String),
          focalLength: number('focalLength'),
          target: CelestialTarget.values.byName(json['target'] as String),
          relitImagery: json['relitImagery'] as bool,
          useNasaData: json['useNasaData'] as bool? ?? true,
          showWater: json['showWater'] as bool? ?? true,
          cameraLightStrength:
              (json['cameraLightStrength'] as num?)?.toDouble() ?? 0,
          showConstellations: json['showConstellations'] as bool? ?? false,
          terrainRings: json['terrainRings'] as int? ?? 1,
          terrainForwardKm: (json['terrainForwardKm'] as num?)?.toDouble() ?? 0,
          terrainRenderKm: (json['terrainRenderKm'] as num?)?.toDouble() ?? 40,
          renderQuality: RenderQuality.values.byName(
            json['renderQuality'] as String? ?? 'balanced',
          ),
          antialiasing: Antialiasing.values.byName(
            json['antialiasing'] as String? ?? 'fxaa',
          ),
          weather: Weather.values.byName(json['weather'] as String? ?? 'clear'),
          weatherVisibilityKm: (json['weatherVisibilityKm'] as num?)
              ?.toDouble(),
          weatherLightTransmission: (json['weatherLightTransmission'] as num?)
              ?.toDouble(),
          rainIntensity: (json['rainIntensity'] as num?)?.toDouble(),
          cloudType: json.containsKey('cloudType')
              ? CloudType.values.byName(json['cloudType'] as String)
              : null,
          cloudAmount: json.containsKey('cloudAmount')
              ? number('cloudAmount')
              : null,
          cloudSeed: json.containsKey('cloudSeed')
              ? json['cloudSeed'] as int
              : 0,
          aerosolType: json.containsKey('aerosolType')
              ? AerosolType.values.byName(json['aerosolType'] as String)
              : AerosolType.continental,
          aerosolOpticalDepth:
              (json['aerosolOpticalDepth'] as num?)?.toDouble() ?? 0.005,
          humidity: (json['humidity'] as num?)?.toDouble() ?? 40,
          ozoneColumnDu: (json['ozoneColumnDu'] as num?)?.toDouble() ?? 300,
          depthOfField: json['depthOfField'] as bool? ?? false,
          aperture: (json['aperture'] as num?)?.toDouble() ?? 8,
          focusDistance: (json['focusDistance'] as num?)?.toDouble() ?? 1000,
          tags: tags == null
              ? const TerrainTags.empty()
              : TerrainTags(
                  tags.map((value) {
                    final tag = value as Map<String, Object?>;
                    return (
                      name: tag['name'] as String,
                      location: LatLng(
                        (tag['latitude'] as num).toDouble(),
                        (tag['longitude'] as num).toDouble(),
                      ),
                    );
                  }),
                ),
        ),
      );
    } on Object {
      throw const FormatException('Invalid photography plan');
    }
  }
}

/// Native local snapshots. Every save creates a new file, never replaces a plan.
class PlanRepository {
  PlanRepository(this.directory);
  final Directory directory;

  Future<File> save(SavedPlan plan) async {
    final source = plan.encode();
    await directory.create(recursive: true);
    final staging = await directory.createTemp('.pending-');
    final file = File(
      '${directory.path}/plan-${staging.uri.pathSegments.where((s) => s.isNotEmpty).last.substring(9)}.json',
    );
    var reserved = false;
    try {
      final temporary = File('${staging.path}/plan.json');
      await temporary.writeAsString(source, flush: true);
      await file.create(exclusive: true);
      reserved = true;
      await temporary.rename(file.path);
      return file;
    } catch (_) {
      if (reserved && await file.exists()) await file.delete();
      rethrow;
    } finally {
      await staging.delete(recursive: true);
    }
  }

  /// Removes a plan returned by [loadAll]; other snapshots are untouched.
  Future<void> delete(SavedPlan plan) async {
    final file = plan.file;
    if (file == null || file.parent.absolute.path != directory.absolute.path) {
      throw ArgumentError('Plan is not stored in this repository');
    }
    await file.delete();
  }

  Future<({List<SavedPlan> plans, int unreadable})> loadAll() async {
    if (!await directory.exists()) return (plans: <SavedPlan>[], unreadable: 0);
    final plans = <SavedPlan>[];
    var unreadable = 0;
    final files = await directory.list(followLinks: false).toList();
    files.sort((a, b) => a.path.compareTo(b.path));
    for (final file in files) {
      if (file is! File || !file.path.endsWith('.json')) continue;
      try {
        if (await file.length() > 32768) {
          throw const FormatException('Plan exceeds 32 KiB');
        }
        final plan = SavedPlan.decode(await file.readAsString());
        plans.add(SavedPlan(plan.name, plan.state, file: file));
      } on Object {
        unreadable++;
      }
    }
    return (plans: plans, unreadable: unreadable);
  }
}
