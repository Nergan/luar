/// Empty when [raw] is a usable app PIN. The message is what Settings shows.
String? pinRejection(String raw) {
  final pin = raw.trim();
  if (!RegExp(r"^\d{4,8}$").hasMatch(pin)) {
    return "Enter 4 to 8 digits.";
  }
  return null;
}

const _guestAdjectives = [
  'Amber',
  'Brisk',
  'Calm',
  'Cedar',
  'Clear',
  'Dusk',
  'Early',
  'Faint',
  'Gentle',
  'Golden',
  'Hidden',
  'Keen',
  'Kind',
  'Lunar',
  'Quiet',
  'Silver',
  'Still',
  'Swift',
  'Warm',
  'Wild',
];

const _guestNouns = [
  'Badger',
  'Brook',
  'Comet',
  'Falcon',
  'Fern',
  'Finch',
  'Harbor',
  'Heron',
  'Lark',
  'Lantern',
  'Maple',
  'Moth',
  'Otter',
  'Pebble',
  'Robin',
  'Sparrow',
  'Thistle',
  'Willow',
  'Wren',
  'Quartz',
];

/// A stand-in such as `Quiet Heron`. [roll] picks one pair from the two lists.
String guestName(int roll) {
  final count = _guestAdjectives.length * _guestNouns.length;
  final index = roll.abs() % count;
  final adjective = _guestAdjectives[index % _guestAdjectives.length];
  final noun = _guestNouns[index ~/ _guestAdjectives.length];
  return '$adjective $noun';
}

/// True when the stored name is missing or still one of the old `User#123` stand-ins.
bool needsGuestName(String nick) {
  final trimmed = nick.trim();
  return trimmed.isEmpty || RegExp(r'^User#\d{3}$').hasMatch(trimmed);
}

String bytesLabel(int bytes) {
  if (bytes < 1024) return "$bytes B";
  if (bytes < 1024 * 1024) return _amount(bytes / 1024, "KB");
  return _amount(bytes / (1024 * 1024), "MB");
}

String _amount(double value, String unit) {
  final rounded = value >= 10 ? value.roundToDouble() : (value * 10).roundToDouble() / 10;
  final whole = rounded == rounded.roundToDouble();
  final text = whole ? rounded.toInt().toString() : rounded.toStringAsFixed(1);
  return "$text $unit";
}

int unitOf(Map<String, dynamic> balance) {
  final unit = (balance["unit"] as num?)?.toInt() ?? 160;
  return unit > 0 ? unit : 160;
}

/// Whole notes a body costs. A short note is one, and a longer one rounds up.
int noteUnits(int bytes, int unit) {
  if (bytes <= 0 || unit <= 0) return 0;
  return (bytes + unit - 1) ~/ unit;
}

String notesLabel(int count) => count == 1 ? "1 note" : "$count notes";

String stockLabel(Map<String, dynamic> balance) {
  final notes = (balance["notes"] as num?)?.toInt() ?? noteUnits((balance["left"] as num?)?.toInt() ?? 0, unitOf(balance));
  return "${notesLabel(notes < 0 ? 0 : notes)} left";
}

/// How full the bar is. One means this side still has every byte it was given.
double stockFill(Map<String, dynamic> balance) {
  final left = (balance["left"] as num?)?.toInt() ?? 0;
  final cap = (balance["cap"] as num?)?.toInt() ?? 0;
  if (cap <= 0 || left <= 0) return 0;
  if (left >= cap) return 1;
  return left / cap;
}

String paceLabel(Map<String, dynamic> balance) => stockLabel(balance);

String meetingTime(int seconds) {
  if (seconds < 90) return "about a minute";
  final minutes = (seconds / 60).round();
  if (minutes < 60) return "about $minutes minutes";
  final hours = minutes / 60;
  return "about ${hours.toStringAsFixed(hours >= 10 ? 0 : 1)} hours";
}

const meetingPair = 256 * 1024;
const meetingCap = 25 * 1024 * 1024;

/// Source symbols in one 64 KB block, plus repairs. Matches `symbols_per_segment`.
const symbolsPerSegment = 99;

/// How much of the pad the scanner has gathered. Block completions win over a
/// symbol count that finished a block early.
/// Saved blocks only. A symbol that has not been written does not move this.
double savedFraction(int done, int total) {
  if (total <= 0 || done <= 0) return 0;
  if (done >= total) return 1;
  return done / total;
}

double recoveredFraction(int done, int total, int symbols) {
  if (total <= 0) return 0;
  final bySymbols = symbols / (total * symbolsPerSegment);
  final byBlocks = done / total;
  final value = bySymbols > byBlocks ? bySymbols : byBlocks;
  if (value < 0) return 0;
  if (value > 1) return 1;
  return value;
}

/// Matches `estimate_secs` in the core: one symbol stays up for about 320 ms.
int meetingSeconds(int bytes) {
  final segments = 1 + bytes ~/ (64 * 1024);
  return segments * symbolsPerSegment * 320 ~/ 1000 + 15;
}

/// Almost all free space, with a fifth held back (and at most 256 MB), then
/// snapped down to a 256 KB pair and capped at 25 MB.
int meetingCeiling(int free) {
  if (free <= 0) return meetingCap;
  final reserve = free ~/ 5 < 256 * 1024 * 1024 ? free ~/ 5 : 256 * 1024 * 1024;
  final usable = free - reserve;
  if (usable < meetingPair) return 0;
  final snapped = usable ~/ meetingPair * meetingPair;
  if (snapped > meetingCap) return meetingCap;
  return snapped;
}

int snapMeeting(int bytes, int maxBytes) {
  var snapped = bytes ~/ meetingPair * meetingPair;
  if (snapped < meetingPair) snapped = meetingPair;
  final cap = maxBytes ~/ meetingPair * meetingPair;
  if (snapped > cap) snapped = cap;
  return snapped;
}

int defaultMeeting(int ceiling) {
  const mb = 1024 * 1024;
  if (ceiling >= mb) return mb;
  return ceiling;
}

const padTickBytes = <int>[
  256 * 1024,
  512 * 1024,
  1024 * 1024,
  2 * 1024 * 1024,
  4 * 1024 * 1024,
  8 * 1024 * 1024,
  16 * 1024 * 1024,
  25 * 1024 * 1024,
];

List<int> padTicks(int maxBytes) => padTickBytes.where((tick) => tick <= maxBytes).toList();

int? snapSize(String text) {
  final value = double.tryParse(text.trim());
  if (value == null) return null;
  final pair = 128 * 1024;
  final snapped = (value * 1024 * 1024) ~/ pair * pair;
  if (snapped < pair || snapped > 25 * 1024 * 1024) return null;
  return snapped;
}

bool newerVersion(String current, String remote) {
  List<int> parts(String raw) {
    final clean = raw.trim().replaceFirst(RegExp(r'^v'), '');
    final main = clean.split('+').first.split('-').first;
    return main.split('.').map((part) => int.tryParse(part) ?? 0).toList();
  }

  final left = parts(current);
  final right = parts(remote);
  final length = left.length > right.length ? left.length : right.length;
  for (var i = 0; i < length; i++) {
    final a = i < left.length ? left[i] : 0;
    final b = i < right.length ? right[i] : 0;
    if (b > a) return true;
    if (b < a) return false;
  }
  return false;
}
