import 'dart:math' as math;
import 'dart:typed_data';

import 'package:meta/meta.dart';

/// The name of the ground surface; floating islands have their own names.
const groundSurface = 'ground';

/// {@template cell_ref}
/// A cell of a surface: the ground or a floating island, column [x] and
/// row [y] of the map grid.
/// {@endtemplate}
@immutable
final class CellRef {
  /// {@macro cell_ref}
  const new(this.x, this.y, {this.surface = groundSurface});

  /// The surface: [groundSurface] or a floating island's name.
  final String surface;

  /// The column, from 0 (west).
  final int x;

  /// The row, from 0 (north).
  final int y;

  @override
  bool operator ==(Object other) =>
      other is CellRef &&
      other.surface == surface &&
      other.x == x &&
      other.y == y;

  @override
  int get hashCode => Object.hash(surface, x, y);

  @override
  String toString() =>
      surface == groundSurface ? '($x, $y)' : '$surface($x, $y)';
}

/// {@template nav_cell}
/// One cell: its ground height in metres and its terrain type, a key of
/// `terrain.yaml` given by the map (the package reads no data).
/// {@endtemplate}
final class NavCell {
  /// {@macro nav_cell}
  const new({required this.height, required this.terrain});

  /// Height of its surface, in metres above the map's base.
  final double height;

  /// Its terrain type, for example `grass` or `river`.
  final String terrain;
}

/// What links two cells that are not plain neighbours (MAP-23, MAP-36).
enum LinkKind {
  /// A bridge, over water or from the ground to a floating island.
  bridge,

  /// A reinforced bridge, which relics and HQs can cross (decision 99).
  reinforcedBridge,

  /// A ladder, from the ground to a floating island; no height limit
  /// (MAP-37).
  ladder,
}

/// {@template surface_link}
/// A bridge or a ladder between two cells, used both ways.
/// {@endtemplate}
final class SurfaceLink {
  /// {@macro surface_link}
  const new({required this.kind, required this.from, required this.to});

  /// Bridge, reinforced bridge or ladder.
  final LinkKind kind;

  /// One end.
  final CellRef from;

  /// The other end.
  final CellRef to;
}

/// {@template navigation_map}
/// The navigation model of a battle map (M3 Issue 2, MAP-02): a grid of
/// cells of [cellSizeM] metres, each with a ground height and a terrain
/// type; floating islands as separate surfaces above it, linked to the
/// rest only by bridges and ladders (MAP-36); objects on cells (trees,
/// buildings, walls); constructions on cells (bridges over water, roads);
/// and links between cells (bridges, reinforced bridges, ladders).
///
/// Built from the map format of stack decision 5 by M5's loader; tests
/// build it from `NavigationFixture`.
/// {@endtemplate}
final class NavigationMap {
  /// {@macro navigation_map}
  ///
  /// Throws an [ArgumentError] when [ground] does not hold [width] ×
  /// [depth] cells or a link has an end off the map. The objects,
  /// constructions, links and craters are kept as unmodifiable copies;
  /// [ground] is kept as given and must not change.
  new({
    required double cellSizeM,
    required int width,
    required int depth,
    required List<NavCell> ground,
    required Set<String> waterTerrains,
    Map<String, Map<(int, int), NavCell>> islands = const {},
    Map<CellRef, Set<String>> objects = const {},
    Map<CellRef, Set<String>> constructions = const {},
    List<SurfaceLink> links = const [],
    List<Crater> craters = const [],
  }) : this._(
         cellSizeM: cellSizeM,
         width: width,
         depth: depth,
         ground: ground,
         waterTerrains: waterTerrains,
         islands: islands,
         baseObjects: Map.unmodifiable(objects),
         baseConstructions: Map.unmodifiable(constructions),
         changedObjects: const {},
         changedConstructions: const {},
         links: List.unmodifiable(links),
         craters: List.unmodifiable(craters),
         dug: _dig(null, craters, cellSizeM, width, depth),
       );

  // The authored objects and constructions as a base, with the changed
  // cells on top: a change copies only these (deferred from M3.6). What it
  // is given is frozen already, and shared with the map it comes from: a
  // change of the world costs what it changes, not the size of the map.
  new _({
    required this.cellSizeM,
    required this.width,
    required this.depth,
    required this.ground,
    required this.waterTerrains,
    required this.islands,
    required this._baseObjects,
    required this._baseConstructions,
    required this._changedObjects,
    required this._changedConstructions,
    required this.links,
    required this.craters,
    required this._dug,
  }) : _blocksAcross = _blocks(width) {
    if (ground.length != width * depth) {
      throw ArgumentError.value(
        ground.length,
        'ground',
        'must hold width × depth = ${width * depth} cells',
      );
    }
    for (final link in links) {
      if (cellAt(link.from) == null || cellAt(link.to) == null) {
        throw ArgumentError.value(link, 'links', 'an end is off the map');
      }
    }
  }

  /// This map with other [objects], [constructions] or [links]; the rest,
  /// craters included, is kept.
  NavigationMap copyWith({
    Map<CellRef, Set<String>>? objects,
    Map<CellRef, Set<String>>? constructions,
    List<SurfaceLink>? links,
  }) => _copy(
    baseObjects: objects == null ? null : Map.unmodifiable(objects),
    changedObjects: objects == null ? null : const {},
    baseConstructions: constructions == null
        ? null
        : Map.unmodifiable(constructions),
    changedConstructions: constructions == null ? null : const {},
    links: links == null ? null : List.unmodifiable(links),
  );

  /// This map with the objects on each cell of [cells] replaced by the
  /// names it gives: only the changed cells are copied, once for all of
  /// them.
  NavigationMap withObjects(Map<CellRef, Set<String>> cells) => cells.isEmpty
      ? this
      : _copy(
          changedObjects: {
            ..._changedObjects,
            for (final MapEntry(:key, :value) in cells.entries)
              key: Set.unmodifiable(value),
          },
        );

  /// This map with [names] as the objects on [cell]: only the changed
  /// cells are copied.
  NavigationMap withObjectsAt(CellRef cell, Set<String> names) =>
      withObjects({cell: names});

  /// This map with [names] as the constructions on [cell]: only the
  /// changed cells are copied.
  NavigationMap withConstructionsAt(CellRef cell, Set<String> names) => _copy(
    changedConstructions: {
      ..._changedConstructions,
      cell: Set.unmodifiable(names),
    },
  );

  NavigationMap _copy({
    Map<CellRef, Set<String>>? baseObjects,
    Map<CellRef, Set<String>>? baseConstructions,
    Map<CellRef, Set<String>>? changedObjects,
    Map<CellRef, Set<String>>? changedConstructions,
    List<SurfaceLink>? links,
    List<Crater>? craters,
    List<Float64List?>? dug,
  }) => NavigationMap._(
    cellSizeM: cellSizeM,
    width: width,
    depth: depth,
    ground: ground,
    waterTerrains: waterTerrains,
    islands: islands,
    baseObjects: baseObjects ?? _baseObjects,
    baseConstructions: baseConstructions ?? _baseConstructions,
    changedObjects: changedObjects ?? _changedObjects,
    changedConstructions: changedConstructions ?? _changedConstructions,
    links: links ?? this.links,
    craters: craters ?? this.craters,
    dug: dug ?? _dug,
  );

  /// This map with [crater] dug: only the cells it covers are sampled
  /// again.
  NavigationMap withCrater(Crater crater) => withCraters([crater]);

  /// This map with [craters] dug, in their order: only the cells they
  /// cover are sampled again, once for all of them.
  NavigationMap withCraters(Iterable<Crater> craters) {
    final dug = craters.toList();
    if (dug.isEmpty) return this;
    return _copy(
      craters: List.unmodifiable([...this.craters, ...dug]),
      dug: _dig(_dug, dug, cellSizeM, width, depth),
    );
  }

  // How deep the craters make each ground cell, by blocks of
  // [_blockSide] × [_blockSide] cells, row by row of blocks; null for a
  // block no crater digs. A crater copies this table and the blocks it
  // covers, not the depths of every crater dug before it.
  static const int _blockShift = 4;
  static const int _blockSide = 1 << _blockShift;
  static const int _blockMask = _blockSide - 1;

  static int _blocks(int cells) => (cells + _blockMask) >> _blockShift;

  /// The table of blocks [dug] (an empty one when null) with [craters] dug
  /// into a copy of it: only the blocks they cover are copied. Where
  /// craters overlap, the deepest one counts (MAP-46).
  static List<Float64List?> _dig(
    List<Float64List?>? dug,
    Iterable<Crater> craters,
    double cellSizeM,
    int width,
    int depth,
  ) {
    final across = _blocks(width);
    final table = dug == null
        ? List<Float64List?>.filled(across * _blocks(depth), null)
        : List<Float64List?>.of(dug, growable: false);
    final copied = <int>{};
    for (final crater in craters) {
      for (final (x, y) in crater.cells(cellSizeM, width, depth)) {
        final index = (y >> _blockShift) * across + (x >> _blockShift);
        if (copied.add(index)) {
          final block = table[index];
          table[index] = block == null
              ? Float64List(_blockSide * _blockSide)
              : Float64List.fromList(block);
        }
        final block = table[index]!;
        final cell = ((y & _blockMask) << _blockShift) | (x & _blockMask);
        block[cell] = math.max(block[cell], crater.depthAt(x, y, cellSizeM));
      }
    }
    return table;
  }

  /// The side of a cell, in metres (10 m in stack decision 5).
  final double cellSizeM;

  /// Columns, west to east.
  final int width;

  /// Rows, north to south.
  final int depth;

  /// The ground cells, row by row.
  final List<NavCell> ground;

  /// The terrain types that are water: rivers and lakes (MAP-22).
  final Set<String> waterTerrains;

  /// The floating islands' cells, by island name, then by column and row.
  final Map<String, Map<(int, int), NavCell>> islands;

  final Map<CellRef, Set<String>> _baseObjects;
  final Map<CellRef, Set<String>> _baseConstructions;
  final Map<CellRef, Set<String>> _changedObjects;
  final Map<CellRef, Set<String>> _changedConstructions;

  /// Objects on cells (trees, buildings, walls), by cell, the changes
  /// included. Built on first use; [objectsAt] reads one cell at once.
  late final Map<CellRef, Set<String>> objects = _merged(
    _baseObjects,
    _changedObjects,
  );

  /// Constructions on cells (a bridge over water, a road), by cell, the
  /// changes included. Built on first use; [constructionsAt] reads one cell
  /// at once.
  late final Map<CellRef, Set<String>> constructions = _merged(
    _baseConstructions,
    _changedConstructions,
  );

  static Map<CellRef, Set<String>> _merged(
    Map<CellRef, Set<String>> base,
    Map<CellRef, Set<String>> changed,
  ) => changed.isEmpty
      ? base
      : Map.unmodifiable({
          for (final MapEntry(:key, :value) in base.entries)
            if (!changed.containsKey(key)) key: value,
          for (final MapEntry(:key, :value) in changed.entries)
            if (value.isNotEmpty) key: value,
        });

  /// Bridges and ladders between cells.
  final List<SurfaceLink> links;

  /// Craters dug into the ground during the battle (delta-layer entries,
  /// MAP-06, MAP-07). The base heights in [ground] never change.
  final List<Crater> craters;

  final List<Float64List?> _dug;
  final int _blocksAcross;

  /// The cell [ref]; null when the map has no such cell.
  NavCell? cellAt(CellRef ref) {
    if (ref.surface != groundSurface) {
      return islands[ref.surface]?[(ref.x, ref.y)];
    }
    final x = ref.x;
    final y = ref.y;
    if (x < 0 || y < 0 || x >= width || y >= depth) {
      return null;
    }
    final cell = ground[y * width + x];
    final block = _dug[(y >> _blockShift) * _blocksAcross + (x >> _blockShift)];
    if (block == null) return cell;
    final dug = block[((y & _blockMask) << _blockShift) | (x & _blockMask)];
    return dug == 0
        ? cell
        : NavCell(height: cell.height - dug, terrain: cell.terrain);
  }

  /// Whether [ref] is a water cell: a river or a lake (MAP-22).
  bool isWater(CellRef ref) {
    final cell = cellAt(ref);
    return cell != null && waterTerrains.contains(cell.terrain);
  }

  /// The objects on [ref].
  Set<String> objectsAt(CellRef ref) =>
      _changedObjects[ref] ?? _baseObjects[ref] ?? const {};

  /// The constructions on [ref].
  Set<String> constructionsAt(CellRef ref) =>
      _changedConstructions[ref] ?? _baseConstructions[ref] ?? const {};

  /// The horizontal distance between the centres of two neighbour cells:
  /// one cell side, or its diagonal.
  double stepLengthM(CellRef from, CellRef to) =>
      from.x != to.x && from.y != to.y ? cellSizeM * math.sqrt2 : cellSizeM;

  /// The signed slope from [from] to its neighbour [to], in degrees:
  /// positive uphill, negative downhill (MAP-16, decision 133).
  double slopeDegrees(CellRef from, CellRef to) {
    final rise = cellAt(to)!.height - cellAt(from)!.height;
    return math.atan2(rise, stepLengthM(from, to)) * 180 / math.pi;
  }

  /// The neighbours of [ref] on its own surface, diagonals included.
  Iterable<CellRef> neighbours(CellRef ref) sync* {
    for (var dy = -1; dy <= 1; dy++) {
      for (var dx = -1; dx <= 1; dx++) {
        if (dx == 0 && dy == 0) continue;
        final next = CellRef(ref.x + dx, ref.y + dy, surface: ref.surface);
        if (cellAt(next) != null) {
          yield next;
        }
      }
    }
  }

  /// The links that start or end at [ref], each as seen from [ref].
  Iterable<SurfaceLink> linksFrom(CellRef ref) => _linksByCell[ref] ?? const [];

  late final Map<CellRef, List<SurfaceLink>> _linksByCell = () {
    final byCell = <CellRef, List<SurfaceLink>>{};
    for (final link in links) {
      byCell.putIfAbsent(link.from, () => []).add(link);
      byCell
          .putIfAbsent(link.to, () => [])
          .add(SurfaceLink(kind: link.kind, from: link.to, to: link.from));
    }
    return byCell;
  }();

  /// The floating islands that have a cell at column [x] and row [y].
  List<String> islandsAt(int x, int y) => _islandsAt[(x, y)] ?? const [];

  late final Map<(int, int), List<String>> _islandsAt = () {
    final byPosition = <(int, int), List<String>>{};
    for (final MapEntry(key: name, value: cells) in islands.entries) {
      for (final position in cells.keys) {
        byPosition.putIfAbsent(position, () => []).add(name);
      }
    }
    return byPosition;
  }();
}

/// {@template crater}
/// A crater on the ground (stack decision 5): its centre, in metres from
/// the map's north-west corner, its radius and its depth, in metres. It is
/// sampled on the cells whose centre it covers, as a bowl:
/// `depth × (1 − (distance / radius)²)` (MAP-46).
/// {@endtemplate}
final class Crater {
  /// {@macro crater}
  const new({
    required this.centreXM,
    required this.centreYM,
    required this.radiusM,
    required this.depthM,
  });

  /// East of the map's west edge, in metres.
  final double centreXM;

  /// South of the map's north edge, in metres.
  final double centreYM;

  /// Its radius, in metres.
  final double radiusM;

  /// Its depth at the centre, in metres.
  final double depthM;

  /// How deep it is at the centre of the cell at [x], [y] of [cellSizeM]
  /// metres; 0 outside it.
  double depthAt(int x, int y, double cellSizeM) {
    final dx = (x + 0.5) * cellSizeM - centreXM;
    final dy = (y + 0.5) * cellSizeM - centreYM;
    final share = (dx * dx + dy * dy) / (radiusM * radiusM);
    return share >= 1 ? 0 : depthM * (1 - share);
  }

  /// The ground cells whose centre it covers.
  Iterable<(int, int)> cells(double cellSizeM, int width, int depth) sync* {
    final reach = (radiusM / cellSizeM).ceil();
    final cx = (centreXM / cellSizeM).floor();
    final cy = (centreYM / cellSizeM).floor();
    for (
      var y = math.max(0, cy - reach);
      y <= math.min(depth - 1, cy + reach);
      y++
    ) {
      for (
        var x = math.max(0, cx - reach);
        x <= math.min(width - 1, cx + reach);
        x++
      ) {
        if (depthAt(x, y, cellSizeM) > 0) yield (x, y);
      }
    }
  }
}
