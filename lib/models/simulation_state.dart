import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:latlong2/latlong.dart';

import '../core/astronomy.dart';
import '../core/atmosphere.dart';
import '../core/geo.dart' show radians;
import '../core/night_sky.dart';
import '../core/planets.dart';
import 'terrain_tags.dart';

import 'package:vector_math/vector_math_64.dart' show Vector3;

enum CelestialTarget {
  none('No target'),
  sun('Sun'),
  moon('Moon'),
  mercury('Mercury'),
  venus('Venus'),
  mars('Mars'),
  jupiter('Jupiter'),
  saturn('Saturn'),
  uranus('Uranus'),
  neptune('Neptune'),
  galacticCenter('Galactic center');

  const CelestialTarget(this.label);
  final String label;

  Planet? get planet => switch (this) {
    CelestialTarget.mercury => Planet.mercury,
    CelestialTarget.venus => Planet.venus,
    CelestialTarget.mars => Planet.mars,
    CelestialTarget.jupiter => Planet.jupiter,
    CelestialTarget.saturn => Planet.saturn,
    CelestialTarget.uranus => Planet.uranus,
    CelestialTarget.neptune => Planet.neptune,
    _ => null,
  };
}

enum Sensor {
  fullFrame('Full-frame', 36, 24),
  apsC('APS-C', 23.5, 15.6);

  const Sensor(this.label, this.width, this.height);
  final String label;
  final double width;
  final double height;
}

enum RenderQuality {
  performance('Performance'),
  balanced('Balanced'),
  high('High');

  const RenderQuality(this.label);
  final String label;
}

enum Antialiasing {
  automatic('Auto (quality preset)'),
  off('Off'),
  fxaa('FXAA'),
  msaa('MSAA 4×');

  const Antialiasing(this.label);
  final String label;
}

enum ExposureMode {
  enhanced('Enhanced visibility'),
  automatic('Auto exposure'),
  manual('Manual exposure');

  const ExposureMode(this.label);
  final String label;
}

enum CloudType {
  cumulus('Cumulus', 'Puffy fair-weather clouds with flat bases.'),
  stratocumulus(
    'Stratocumulus',
    'Low, rounded banks with breaks between them.',
  ),
  stratus('Stratus', 'A low, layered overcast sky.'),
  cirrus('Cirrus', 'High, thin streaks of ice cloud.'),
  cumulonimbus('Cumulonimbus', 'Tall storm towers with spreading anvil tops.');

  const CloudType(this.label, this.description);
  final String label, description;
}

enum Weather {
  clear('Clear', 500, 1, 0, CloudType.cumulus, 0),
  cloudy('Cloudy', 18, 0.35, 0, CloudType.stratocumulus, 0.7),
  fog('Fog', 0.7, 0.2, 0, CloudType.stratus, 0.95),
  rain('Rain', 3.5, 0.15, 0.6, CloudType.stratus, 1);

  const Weather(
    this.label,
    this.visibilityKm,
    this.lightTransmission,
    this.rainIntensity,
    this.cloudType,
    this.cloudAmount,
  );
  final String label;
  final double visibilityKm, lightTransmission, rainIntensity, cloudAmount;
  final CloudType cloudType;
}

@immutable
class SimulationState {
  static const minFocalLength = 8.0, maxFocalLength = 600.0;

  SimulationState({
    this.latitude = 37.744,
    this.longitude = -119.59,
    this.azimuth = 0,
    this.pitch = 8,
    this.roll = 0,
    this.portrait = false,
    this.showCrosshair = true,
    this.showGrid = false,
    this.showLevel = false,
    this.exposureMode = ExposureMode.enhanced,
    this.iso = 100,
    this.shutterSeconds = 1 / 125,
    this.exposureCompensation = 0,
    this.whiteBalance = 6500,
    this.height = 1.7,
    this.sensor = Sensor.fullFrame,
    this.focalLength = 24,
    this.groundElevation,
    this.fixedElevation,
    this.relitImagery = true,
    this.useNasaData = true,
    this.showWater = true,
    this.cameraLightStrength = 0,
    this.showConstellations = false,
    this.terrainRings = 1,
    this.terrainForwardKm = 0,
    this.terrainRenderKm = 40,
    this.target = CelestialTarget.none,
    this.renderQuality = RenderQuality.balanced,
    this.antialiasing = Antialiasing.fxaa,
    this.weather = Weather.clear,
    double? weatherVisibilityKm,
    double? weatherLightTransmission,
    double? rainIntensity,
    CloudType? cloudType,
    double? cloudAmount,
    this.cloudSeed = 0,
    this.aerosolType = AerosolType.continental,
    this.aerosolOpticalDepth = 0.005,
    this.humidity = 40,
    this.ozoneColumnDu = 300,
    this.depthOfField = false,
    this.aperture = 8,
    this.focusDistance = 1000,
    this.tags = const TerrainTags.empty(),
    DateTime? timestamp,
  }) : weatherVisibilityKm = weatherVisibilityKm ?? weather.visibilityKm,
       weatherLightTransmission =
           weatherLightTransmission ?? weather.lightTransmission,
       rainIntensity = rainIntensity ?? weather.rainIntensity,
       cloudType = cloudType ?? weather.cloudType,
       cloudAmount = cloudAmount ?? weather.cloudAmount,
       timestamp = (timestamp ?? DateTime.now()).toUtc() {
    if (this.timestamp.year < 1900 ||
        this.timestamp.year > 2100 ||
        !latitude.isFinite ||
        latitude.abs() > 85.05112878 ||
        !longitude.isFinite ||
        longitude.abs() > 180 ||
        !azimuth.isFinite ||
        azimuth < 0 ||
        azimuth >= 360 ||
        !pitch.isFinite ||
        pitch.abs() > 85 ||
        !roll.isFinite ||
        roll.abs() > 180 ||
        !iso.isFinite ||
        iso < 50 ||
        iso > 25600 ||
        !shutterSeconds.isFinite ||
        shutterSeconds < 1 / 8000 ||
        shutterSeconds > 30 ||
        !exposureCompensation.isFinite ||
        exposureCompensation.abs() > 5 ||
        !whiteBalance.isFinite ||
        whiteBalance < 2000 ||
        whiteBalance > 12000 ||
        !cameraLightStrength.isFinite ||
        cameraLightStrength < 0 ||
        cameraLightStrength > 100 ||
        !height.isFinite ||
        height < 0.1 ||
        height > 100 ||
        !focalLength.isFinite ||
        focalLength < minFocalLength ||
        focalLength > maxFocalLength ||
        !this.weatherVisibilityKm.isFinite ||
        this.weatherVisibilityKm < 0.1 ||
        this.weatherVisibilityKm > Weather.clear.visibilityKm ||
        !this.weatherLightTransmission.isFinite ||
        this.weatherLightTransmission < 0 ||
        this.weatherLightTransmission > 1 ||
        !this.rainIntensity.isFinite ||
        this.rainIntensity < 0 ||
        this.rainIntensity > 1 ||
        !this.cloudAmount.isFinite ||
        this.cloudAmount < 0 ||
        this.cloudAmount > 1 ||
        cloudSeed < 0 ||
        cloudSeed > 0x7fffffff ||
        !aerosolOpticalDepth.isFinite ||
        aerosolOpticalDepth < 0.001 ||
        aerosolOpticalDepth > 2 ||
        !humidity.isFinite ||
        humidity < 0 ||
        humidity > 100 ||
        !ozoneColumnDu.isFinite ||
        ozoneColumnDu < 100 ||
        ozoneColumnDu > 500 ||
        !aperture.isFinite ||
        aperture < 1.4 ||
        aperture > 22 ||
        !focusDistance.isFinite ||
        focusDistance < 1 ||
        focusDistance > 1000000 ||
        terrainRings < 1 ||
        terrainRings > 3 ||
        !terrainForwardKm.isFinite ||
        terrainForwardKm < 0 ||
        terrainForwardKm > 100 ||
        !terrainRenderKm.isFinite ||
        terrainRenderKm < 2 ||
        terrainRenderKm > 100 ||
        (fixedElevation != null &&
            (!fixedElevation!.isFinite ||
                fixedElevation! < -12000 ||
                fixedElevation! > 10100)) ||
        (groundElevation != null &&
            (!groundElevation!.isFinite ||
                groundElevation! < -12000 ||
                groundElevation! > 10000))) {
      throw ArgumentError('Invalid camera parameters');
    }
  }

  final double latitude, longitude, azimuth, pitch, height, focalLength;
  final double roll, iso, shutterSeconds, exposureCompensation, whiteBalance;
  final bool portrait, showCrosshair, showGrid, showLevel;
  final ExposureMode exposureMode;
  bool get exposureProcessing =>
      exposureMode != ExposureMode.enhanced ||
      exposureCompensation != 0 ||
      whiteBalance != 6500;
  double get sensorWidth => portrait ? sensor.height : sensor.width;
  double get sensorHeight => portrait ? sensor.width : sensor.height;
  String get shutterLabel => shutterSeconds < 1
      ? '1/${(1 / shutterSeconds).round()} s'
      : '${shutterSeconds.toStringAsFixed(1)} s';
  final double? groundElevation;

  /// Legacy absolute-elevation override; WASD clears it to follow the terrain.
  final double? fixedElevation;
  double? get cameraElevation =>
      fixedElevation ??
      (groundElevation == null ? null : groundElevation! + height);
  final bool relitImagery, showConstellations, useNasaData, showWater;
  final double cameraLightStrength;
  final int terrainRings;
  final double terrainForwardKm, terrainRenderKm;
  final Sensor sensor;
  final DateTime timestamp;
  final CelestialTarget target;
  final RenderQuality renderQuality;
  final Antialiasing antialiasing;
  final Weather weather;
  final double weatherVisibilityKm, weatherLightTransmission, rainIntensity;
  final CloudType cloudType;
  final double cloudAmount;
  final int cloudSeed;
  final AerosolType aerosolType;
  final double aerosolOpticalDepth, humidity, ozoneColumnDu;
  AtmosphereOptics get atmosphereOptics => AtmosphereOptics.compute(
    aerosolType: aerosolType,
    aerosolOpticalDepth: aerosolOpticalDepth,
    humidity: humidity,
    ozoneColumnDu: ozoneColumnDu,
  );
  bool get atmosphericEffects =>
      cloudAmount > 0 ||
      weather != Weather.clear ||
      weatherVisibilityKm < Weather.clear.visibilityKm ||
      weatherLightTransmission != 1;
  final bool depthOfField;
  final double aperture, focusDistance;
  final TerrainTags tags;

  /// Immutable per-state cache: reconstruction is expensive (nutation/precession).
  late final ObserverSkyFrame observerFrame = ObserverSkyFrame(
    timestamp: timestamp,
    latitude: latitude,
    longitude: longitude,
  );
  late final CelestialPosition galacticCenter = observerFrame.galacticCenter;

  /// Geocentric planet positions; slow enough to reuse until the timestamp moves.
  late final List<PlanetPosition> planets = planetPositions(timestamp);

  /// Planet as seen from this observer, using the same frame as stars.
  CelestialPosition planetPosition(Planet planet) {
    final body = planetEphemeris(timestamp).of(planet);
    final sky = observerFrame.position(body.ra, body.dec);
    return CelestialPosition(
      sky.azimuth,
      sky.altitude,
      body.distanceKm,
      body.angularRadius,
      sky.direction,
    );
  }

  CelestialPosition? get targetPosition => _targetPosition;

  /// Resolved once per state: timeline readouts and the app bar each ask, and a
  /// planet lookup is expensive enough to matter per frame.
  late final CelestialPosition? _targetPosition = switch (target) {
    CelestialTarget.none => null,
    CelestialTarget.sun => sky.sun,
    CelestialTarget.moon => sky.moon,
    CelestialTarget.galacticCenter => galacticCenter,
    _ => switch (target.planet) {
      final planet? => planetPosition(planet),
      null => null,
    },
  };

  double? get targetAngularOffset {
    final position = targetPosition;
    return position == null
        ? null
        : math.acos(
                position.direction.dot(cameraFrame.forward).clamp(-1.0, 1.0),
              ) /
              radians;
  }

  /// ENU camera basis; positive roll rotates the camera clockwise looking forward.
  /// Cached: several widgets read this per build and each access built 7 Vector3s.
  late final ({Vector3 forward, Vector3 right, Vector3 up}) cameraFrame =
      _cameraFrame();
  ({Vector3 forward, Vector3 right, Vector3 up}) _cameraFrame() {
    final yaw = azimuth * radians, tilt = pitch * radians;
    final forward = Vector3(
      math.sin(yaw) * math.cos(tilt),
      math.sin(tilt),
      -math.cos(yaw) * math.cos(tilt),
    );
    final right = Vector3(math.cos(yaw), 0, math.sin(yaw));
    final up = right.cross(forward);
    final angle = roll * radians;
    return (
      forward: forward,
      right: right * math.cos(angle) - up * math.sin(angle),
      up: up * math.cos(angle) + right * math.sin(angle),
    );
  }

  bool containsDirection(Vector3 direction) {
    final frame = cameraFrame;
    final forward = frame.forward, right = frame.right, up = frame.up;
    final depth = direction.dot(forward);
    return depth > 0 &&
        direction.dot(right).abs() <=
            depth * math.tan(horizontalFov / 2) + 1e-12 &&
        direction.dot(up).abs() <= depth * math.tan(verticalFov / 2) + 1e-12;
  }

  late final SkyState sky = calculateSky(
    timestamp: timestamp,
    latitude: latitude,
    longitude: longitude,
    elevation: cameraElevation ?? height,
  );

  LatLng get location => LatLng(latitude, longitude);
  double get horizontalFov => 2 * math.atan(sensorWidth / (2 * focalLength));
  double get verticalFov => 2 * math.atan(sensorHeight / (2 * focalLength));
  double get horizontalFrustumExtent =>
      math.cos(roll * radians).abs() * math.tan(horizontalFov / 2) +
      math.sin(roll * radians).abs() * math.tan(verticalFov / 2);
  double get verticalFrustumExtent =>
      math.sin(roll * radians).abs() * math.tan(horizontalFov / 2) +
      math.cos(roll * radians).abs() * math.tan(verticalFov / 2);
  double get mapFov => 2 * math.atan(horizontalFrustumExtent);

  SimulationState copyWith({
    double? latitude,
    double? longitude,
    double? azimuth,
    double? pitch,
    double? roll,
    bool? portrait,
    bool? showCrosshair,
    bool? showGrid,
    bool? showLevel,
    ExposureMode? exposureMode,
    double? iso,
    double? shutterSeconds,
    double? exposureCompensation,
    double? whiteBalance,
    double? height,
    Sensor? sensor,
    double? focalLength,
    double? groundElevation,
    double? fixedElevation,
    bool clearFixedElevation = false,
    bool? relitImagery,
    bool? useNasaData,
    bool? showWater,
    double? cameraLightStrength,
    bool? showConstellations,
    int? terrainRings,
    double? terrainForwardKm,
    double? terrainRenderKm,
    CelestialTarget? target,
    RenderQuality? renderQuality,
    Antialiasing? antialiasing,
    Weather? weather,
    double? weatherVisibilityKm,
    double? weatherLightTransmission,
    double? rainIntensity,
    CloudType? cloudType,
    double? cloudAmount,
    int? cloudSeed,
    AerosolType? aerosolType,
    double? aerosolOpticalDepth,
    double? humidity,
    double? ozoneColumnDu,
    bool? depthOfField,
    double? aperture,
    double? focusDistance,
    TerrainTags? tags,
    DateTime? timestamp,
  }) {
    if ((pitch != null && !pitch.isFinite) ||
        (focalLength != null && !focalLength.isFinite)) {
      throw ArgumentError('Invalid camera parameters');
    }
    return SimulationState(
      latitude: latitude ?? this.latitude,
      longitude: longitude ?? this.longitude,
      azimuth: (azimuth ?? this.azimuth) % 360,
      pitch: (pitch ?? this.pitch).clamp(-85, 85),
      roll: roll ?? this.roll,
      portrait: portrait ?? this.portrait,
      showCrosshair: showCrosshair ?? this.showCrosshair,
      showGrid: showGrid ?? this.showGrid,
      showLevel: showLevel ?? this.showLevel,
      exposureMode: exposureMode ?? this.exposureMode,
      iso: iso ?? this.iso,
      shutterSeconds: shutterSeconds ?? this.shutterSeconds,
      exposureCompensation: exposureCompensation ?? this.exposureCompensation,
      whiteBalance: whiteBalance ?? this.whiteBalance,
      height: height ?? this.height,
      fixedElevation: clearFixedElevation || height != null
          ? null
          : fixedElevation ??
                ((latitude != null && latitude != this.latitude) ||
                        (longitude != null && longitude != this.longitude)
                    ? null
                    : this.fixedElevation),
      sensor: sensor ?? this.sensor,
      focalLength: (focalLength ?? this.focalLength).clamp(
        minFocalLength,
        maxFocalLength,
      ),
      groundElevation:
          (latitude != null && latitude != this.latitude) ||
              (longitude != null && longitude != this.longitude)
          ? null
          : groundElevation ?? this.groundElevation,
      relitImagery: relitImagery ?? this.relitImagery,
      useNasaData: useNasaData ?? this.useNasaData,
      showWater: showWater ?? this.showWater,
      cameraLightStrength: cameraLightStrength ?? this.cameraLightStrength,
      showConstellations: showConstellations ?? this.showConstellations,
      terrainRings: terrainRings ?? this.terrainRings,
      terrainForwardKm: terrainForwardKm ?? this.terrainForwardKm,
      terrainRenderKm: terrainRenderKm ?? this.terrainRenderKm,
      target: target ?? this.target,
      renderQuality: renderQuality ?? this.renderQuality,
      antialiasing: antialiasing ?? this.antialiasing,
      weather: weather ?? this.weather,
      weatherVisibilityKm:
          weatherVisibilityKm ??
          (weather != null && weather != this.weather
              ? weather.visibilityKm
              : this.weatherVisibilityKm),
      weatherLightTransmission:
          weatherLightTransmission ??
          (weather != null && weather != this.weather
              ? weather.lightTransmission
              : this.weatherLightTransmission),
      rainIntensity:
          rainIntensity ??
          (weather != null && weather != this.weather
              ? weather.rainIntensity
              : this.rainIntensity),
      cloudType:
          cloudType ??
          (weather != null && weather != this.weather
              ? weather.cloudType
              : this.cloudType),
      cloudAmount:
          cloudAmount ??
          (weather != null && weather != this.weather
              ? weather.cloudAmount
              : this.cloudAmount),
      cloudSeed: cloudSeed ?? this.cloudSeed,
      aerosolType: aerosolType ?? this.aerosolType,
      aerosolOpticalDepth: aerosolOpticalDepth ?? this.aerosolOpticalDepth,
      humidity: humidity ?? this.humidity,
      ozoneColumnDu: ozoneColumnDu ?? this.ozoneColumnDu,
      depthOfField: depthOfField ?? this.depthOfField,
      aperture: aperture ?? this.aperture,
      focusDistance: focusDistance ?? this.focusDistance,
      tags: tags ?? this.tags,
      timestamp: timestamp ?? this.timestamp,
    );
  }
}
