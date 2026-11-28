import 'package:latlong2/latlong.dart';

typedef TerrainTag = ({String name, LatLng location});

/// An immutable list shared by successive camera states until the tags change.
class TerrainTags extends Iterable<TerrainTag> {
  static const maxCount = 64;
  static const maxNameLength = 48;

  const TerrainTags.empty() : _items = const [];

  TerrainTags(Iterable<TerrainTag> items) : _items = List.unmodifiable(items) {
    if (length > maxCount ||
        _items.any((tag) {
          final (:name, :location) = tag;
          return name.trim().isEmpty ||
              name.length > maxNameLength ||
              !location.latitude.isFinite ||
              location.latitude.abs() > 85.05112878 ||
              !location.longitude.isFinite ||
              location.longitude.abs() > 180;
        })) {
      throw const FormatException('Invalid terrain tags');
    }
  }

  final List<TerrainTag> _items;

  @override
  Iterator<TerrainTag> get iterator => _items.iterator;
  @override
  int get length => _items.length;
  @override
  bool get isEmpty => _items.isEmpty;
}
