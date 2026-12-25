/// A device clock at UTC+14 (Kiritimati), whatever zone the suite runs in:
/// its own fields are the local wall time, Wednesday 1 January 2031, 02:30,
/// while the instant is Tuesday 31 December 2030, 12:30 UTC, so the local
/// weekday, hour, day, month and year all differ from UTC's. Only what a
/// prompt may read is answered; anything else throws, so a new read shows
/// up in the test.
class ClockAtPlus14 implements DateTime {
  /// The instant, as UTC words it.
  static final utc = DateTime.utc(2030, 12, 31, 12, 30);

  @override
  bool get isUtc => false;
  @override
  int get year => 2031;
  @override
  int get month => 1;
  @override
  int get day => 1;
  @override
  int get weekday => DateTime.wednesday;
  @override
  int get hour => 2;
  @override
  int get minute => 30;
  @override
  Duration get timeZoneOffset => const Duration(hours: 14);
  @override
  String get timeZoneName => '+14';
  @override
  DateTime toUtc() => utc;
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// What [ClockAtPlus14]'s local wall time and zone look like in a prompt:
/// none of it may be sent.
const plus14LocalWords = [
  'Wednesday',
  '2031',
  '01-01',
  '02:30',
  '+14',
  '14:00',
  'Kiritimati',
];
