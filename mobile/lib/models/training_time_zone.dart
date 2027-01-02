import 'package:clock/clock.dart';
import 'package:timezone/data/latest_all.dart' as data;
import 'package:timezone/timezone.dart' as tz;

/// A training day is a calendar date in the user's chosen region. Store
/// instants unchanged, and only convert them at calendar/display boundaries.
class TrainingTimeZone {
  const TrainingTimeZone.system() : _location = null;
  const TrainingTimeZone._(this._location);

  factory TrainingTimeZone.fromId(String? id) {
    if (id == null || id.isEmpty) return const TrainingTimeZone.system();
    return TrainingTimeZone._(_locations[id]);
  }

  // The compact database drops cities with shared rules (e.g. Kuala Lumpur).
  // Load the full data only on first use of a fixed zone or the city picker.
  static final Map<String, tz.Location> _locations = () {
    data.initializeTimeZones();
    return tz.timeZoneDatabase.locations;
  }();

  static const _regions = {
    'Africa',
    'America',
    'Antarctica',
    'Arctic',
    'Asia',
    'Atlantic',
    'Australia',
    'Europe',
    'Indian',
    'Pacific',
  };

  static Iterable<String> get identifiers => _locations.keys.where(
    (name) => name == 'UTC' || _regions.contains(name.split('/').first),
  );

  final tz.Location? _location;

  /// Null means to keep following the device, even after a trip.
  String? get id => _location?.name;
  bool get followsSystem => _location == null;

  DateTime at(DateTime instant) {
    final location = _location;
    if (location != null) return tz.TZDateTime.from(instant, location);
    if (instant is tz.TZDateTime) {
      return DateTime.fromMicrosecondsSinceEpoch(
        instant.microsecondsSinceEpoch,
      );
    }
    return instant.toLocal();
  }

  DateTime now() => at(clock.now());

  /// A date-only key. UTC arithmetic here avoids 23 and 25 hour days.
  DateTime day(DateTime instant) {
    final d = at(instant);
    return DateTime.utc(d.year, d.month, d.day);
  }

  int daysSince(DateTime earlier, DateTime later) =>
      day(later).difference(day(earlier)).inDays;

  String stamp(DateTime instant) =>
      day(instant).toIso8601String().split('T').first;

  DateTime midnight(DateTime instant, {int addDays = 0}) {
    final d = at(instant);
    final location = _location;
    return location == null
        ? DateTime(d.year, d.month, d.day + addDays)
        : tz.TZDateTime(location, d.year, d.month, d.day + addDays);
  }

  int get todayStartMs => midnight(clock.now()).millisecondsSinceEpoch;

  static String offsetLabel(Duration offset) {
    final minutes = offset.inMinutes.abs();
    final hours = (minutes ~/ 60).toString().padLeft(2, '0');
    final remainder = (minutes % 60).toString().padLeft(2, '0');
    return 'UTC${offset.isNegative ? '-' : '+'}$hours:$remainder';
  }

  @override
  bool operator ==(Object other) => other is TrainingTimeZone && id == other.id;

  @override
  int get hashCode => id.hashCode;
}
