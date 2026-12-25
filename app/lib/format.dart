const _guestAdjectives = [
  'amber',
  'brisk',
  'calm',
  'cedar',
  'clear',
  'dusk',
  'early',
  'faint',
  'gentle',
  'golden',
  'hidden',
  'keen',
  'kind',
  'lunar',
  'quiet',
  'silver',
  'still',
  'swift',
  'warm',
  'wild',
];

const _guestNouns = [
  'badger',
  'brook',
  'comet',
  'falcon',
  'fern',
  'finch',
  'harbor',
  'heron',
  'lark',
  'lantern',
  'maple',
  'moth',
  'otter',
  'pebble',
  'robin',
  'sparrow',
  'thistle',
  'willow',
  'wren',
  'quartz',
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
  if (bytes < 1024) return "$bytes b";
  if (bytes < 1024 * 1024) return _amount(bytes / 1024, "kb");
  return _amount(bytes / (1024 * 1024), "mb");
}

String _amount(double value, String unit) {
  final rounded = value >= 10 ? value.roundToDouble() : (value * 10).roundToDouble() / 10;
  final whole = rounded == rounded.roundToDouble();
  final text = whole ? rounded.toInt().toString() : rounded.toStringAsFixed(1);
  return "$text $unit";
}

int unitOf(Map<String, dynamic> balance) {
  final unit = (balance["unit"] as num?)?.toInt() ?? 1;
  return unit > 0 ? unit : 1;
}

/// Whole luarzinho a body costs. One byte of pad is one luarzinho.
int noteUnits(int bytes, int unit) {
  if (bytes <= 0 || unit <= 0) return 0;
  return (bytes + unit - 1) ~/ unit;
}

String groupedCount(int count) {
  final digits = (count < 0 ? 0 : count).toString();
  final out = StringBuffer();
  for (var i = 0; i < digits.length; i++) {
    if (i > 0 && (digits.length - i) % 3 == 0) out.write(' ');
    out.write(digits[i]);
  }
  return out.toString();
}

String notesLabel(int count) {
  return '❍ ${groupedCount(count)}';
}

String stockLabel(Map<String, dynamic> balance) {
  final notes = (balance["notes"] as num?)?.toInt() ?? noteUnits((balance["left"] as num?)?.toInt() ?? 0, unitOf(balance));
  return notesLabel(notes < 0 ? 0 : notes);
}

/// System copy: lowercase, and a single sentence keeps an inverted mark at the front.
String uiCopy(String text) {
  final trimmed = text.trim();
  if (trimmed.isEmpty) return trimmed;
  final lower = trimmed.toLowerCase();
  if (_sentenceMarks(lower) != 1) return lower;
  if (!RegExp(r'[.!?]$').hasMatch(lower)) return lower;
  final last = lower[lower.length - 1];
  final body = lower.substring(0, lower.length - 1).trim();
  if (body.isEmpty) return lower;
  return switch (last) {
    '?' => '¿ $body ?',
    '!' => '¡ $body !',
    '.' => '· $body ·',
    _ => lower,
  };
}

int _sentenceMarks(String text) {
  return RegExp(r'[.!?]+(?:\s|$)').allMatches(text).length;
}

/// Cost aside on the stock bar. Short enough to stay on screen, with no edge dots.
String costAside(int units) => 'costs ❍ ${groupedCount(units)}';

/// Day, time, status, and spent pad on one note line.
String noteMeta(int secs, String status, int cost) {
  final at = secs <= 0 ? '' : _stamp(secs);
  final mark = statusWord(status);
  final spent = cost > 0 ? '❍ ${groupedCount(cost).replaceAll(' ', '\u00A0')}' : '';
  return [at, mark, spent].where((part) => part.isNotEmpty).join(' · ');
}

String statusWord(String status) {
  return switch (status) {
    'sending' || 'pending' || 'draft' => 'sending',
    'error' => 'not delivered',
    'mailbox' => 'at the mailbox',
    'sent' => 'sent',
    'held' => 'on this phone',
    'read' => 'seen',
    _ => '',
  };
}

String _stamp(int secs) {
  final at = DateTime.fromMillisecondsSinceEpoch(secs * 1000).toLocal();
  final dd = at.day.toString().padLeft(2, '0');
  final mm = at.month.toString().padLeft(2, '0');
  final yy = (at.year % 100).toString().padLeft(2, '0');
  final hh = at.hour.toString().padLeft(2, '0');
  final mi = at.minute.toString().padLeft(2, '0');
  return '$dd.$mm.$yy $hh:$mi';
}

class BundlePartLen {
  const BundlePartLen({required this.kind, required this.nameLen, required this.bytes});
  final String kind;
  final int nameLen;
  final int bytes;
}

/// Matches the v2 bundle body: magic, text, then typed parts.
int bundleLen(int textLen, List<BundlePartLen> parts) {
  var total = 4 + 4 + textLen + 2;
  for (final part in parts) {
    total += 1 + 2 + part.nameLen + 2 + 4 + part.bytes;
  }
  return total;
}

const bundleMaxBytes = 2000000;
const bundleMaxParts = 10;
const photoMaxBytes = 1500000;

String whenLabel(int secs) {
  if (secs <= 0) return '';
  final at = DateTime.fromMillisecondsSinceEpoch(secs * 1000).toLocal();
  const months = ['jan', 'feb', 'mar', 'apr', 'may', 'jun', 'jul', 'aug', 'sep', 'oct', 'nov', 'dec'];
  final hh = at.hour.toString().padLeft(2, '0');
  final mm = at.minute.toString().padLeft(2, '0');
  return '${at.day} ${months[at.month - 1]} $hh:$mm';
}

/// Local receive or send time kept on this phone. Empty when the stamp is missing.
String noteTime(int secs) {
  if (secs <= 0) return '';
  final at = DateTime.fromMillisecondsSinceEpoch(secs * 1000).toLocal();
  final hh = at.hour.toString().padLeft(2, '0');
  final mm = at.minute.toString().padLeft(2, '0');
  return '$hh:$mm';
}

class WhenSpan {
  const WhenSpan(this.from, this.to);
  final int from;
  final int to;
}

/// `dd.mm.yy` or `dd.mm.yy hh:mm`. A day covers that whole local day.
/// Returns null when the text is not a date. Throws nothing; the caller checks the range.
WhenSpan? parseWhen(String raw) {
  final text = raw.trim();
  final match = RegExp(r'^(\d{2})\.(\d{2})\.(\d{2}|\d{4})(?:\s+(\d{2}):(\d{2}))?$').firstMatch(text);
  if (match == null) return null;
  final day = int.parse(match.group(1)!);
  final month = int.parse(match.group(2)!);
  var year = int.parse(match.group(3)!);
  if (year < 100) year += 2000;
  final hour = match.group(4) == null ? 0 : int.parse(match.group(4)!);
  final minute = match.group(5) == null ? 0 : int.parse(match.group(5)!);
  if (month < 1 || month > 12 || day < 1 || day > 31 || hour > 23 || minute > 59) return null;
  final start = DateTime(year, month, day, hour, minute);
  if (start.year != year || start.month != month || start.day != day) return null;
  final from = start.millisecondsSinceEpoch ~/ 1000;
  final to = match.group(4) == null
      ? DateTime(year, month, day, 23, 59, 59).millisecondsSinceEpoch ~/ 1000
      : from + 59;
  return WhenSpan(from, to);
}

String? whenProblem(WhenSpan span, {required int born, required int now}) {
  if (span.from > now) return 'That time has not happened yet.';
  if (born > 0 && span.to < born) return 'That time is older than this chat.';
  return null;
}

const audioExtensions = [
  'mp3', 'm4a', 'aac', 'ogg', 'oga', 'opus', 'wav', 'flac', 'wma', 'aiff', 'aif', 'caf', 'amr', 'mka', 'weba', 'alac',
];

bool looksLikeAudio(String name) {
  final lower = name.toLowerCase();
  final dot = lower.lastIndexOf('.');
  if (dot < 0 || dot == lower.length - 1) return false;
  return audioExtensions.contains(lower.substring(dot + 1));
}

const playSpeeds = [0.25, 0.5, 1.0, 1.25, 2.0];

String speedLabel(double speed) {
  final shown = speed == speed.roundToDouble() ? speed.toInt().toString() : speed.toString();
  return 'x$shown';
}

double nextSpeed(double speed) {
  final index = playSpeeds.indexWhere((item) => (item - speed).abs() < 0.01);
  return playSpeeds[(index < 0 ? 0 : index + 1) % playSpeeds.length];
}

String clockLabel(int secs) {
  final safe = secs < 0 ? 0 : secs;
  final mm = (safe ~/ 60).toString();
  final ss = (safe % 60).toString().padLeft(2, '0');
  return '$mm:$ss';
}

/// How full the bar is. One means this side still has every byte it was given.
double stockFill(Map<String, dynamic> balance) {
  final left = (balance["left"] as num?)?.toInt() ?? 0;
  final base = (balance["bar_base"] as num?)?.toInt() ?? 0;
  final cap = base > 0 ? base : ((balance["cap"] as num?)?.toInt() ?? 0);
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

/// Bytes already on the pad while it is being filled, including the stock kept from before.
int padHaveBytes({required int floor, required int ready, required int size}) {
  final stock = floor < 0 ? 0 : floor;
  final cap = size < 0 ? 0 : size;
  final add = ready < 0 ? 0 : (ready > cap ? cap : ready);
  return stock + add;
}

/// The agreed pad after this meeting, including the stock kept from before.
int padGoalBytes({required int floor, required int size}) {
  return (floor < 0 ? 0 : floor) + (size < 0 ? 0 : size);
}

/// Pad bytes already across the Bluetooth link, without the meeting header.
int padAcrossBytes({required int stream, required int header, required int size}) {
  final cap = size < 0 ? 0 : size;
  final head = header < 0 ? 0 : header;
  final into = stream > head ? stream - head : 0;
  if (into > cap) return cap;
  return into;
}

/// How far the meeting ring has filled toward the agreed pad.
double padFillFraction({required int have, required int goal}) {
  if (goal <= 0) return 0;
  if (have <= 0) return 0;
  if (have >= goal) return 1;
  return have / goal;
}

/// The mailbox dot stays lit through a short gap after a recent answer.
bool linkLooksUp({required bool up, required DateTime? seen, required DateTime now}) {
  if (up) return true;
  final last = seen;
  if (last == null) return false;
  return now.difference(last) < const Duration(seconds: 60);
}

/// True when a quoted send still fits the pad this phone can spend.
bool draftFitsPad({required int cost, required int left, required int mediaLeft, required bool media}) {
  final pool = media ? mediaLeft : left;
  return cost >= 0 && pool >= cost;
}

/// Same pad bucket the core uses: 32, then the next power of two.
int padBucket(int len) {
  var size = 32;
  while (size < len) {
    size *= 2;
    if (size > 8 * 1024 * 1024) return len < 32 ? 32 : len;
  }
  return size;
}

/// Pad bytes a body spends, including the 32-byte tag and plaintext header.
int padCostOf(int bodyLen) {
  const plainHead = 29;
  return 32 + padBucket(plainHead + (bodyLen < 0 ? 0 : bodyLen));
}

/// Shortest circle this phone still keeps after compression, in bytes.
const circleFloorBytes = 435000;

/// True when the media pad can still pay for one more shortest circle.
bool circleFitsPad({required int mediaLeft, required int textLen, required List<BundlePartLen> parts}) {
  final len = bundleLen(textLen, [...parts, const BundlePartLen(kind: 'circle', nameLen: 0, bytes: circleFloorBytes)]);
  return mediaLeft >= padCostOf(len);
}

/// Where a pad amount sits on the meeting ring, including the pad already held.
double dialFraction({required int floor, required int size, required int maxBytes}) {
  final ceiling = floor + maxBytes;
  if (ceiling <= 0) return 1;
  final held = floor + size;
  if (held <= 0) return 0;
  if (held >= ceiling) return 1;
  return held / ceiling;
}

/// The addable pad under a finger on the meeting ring. Below the held floor,
/// the amount snaps to the smallest pair that can still be added.
int dialSize({required double fraction, required int floor, required int maxBytes}) {
  final ceiling = floor + maxBytes;
  if (ceiling <= 0) return snapMeeting(meetingPair, maxBytes);
  final total = (fraction.clamp(0.0, 1.0) * ceiling).round();
  final added = total - floor;
  if (added < meetingPair) return snapMeeting(meetingPair, maxBytes);
  return snapMeeting(added, maxBytes);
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
