import 'format.dart';

enum NearMark { sizing, iLocked, theyLocked, generating }

enum NearOut { none, size, lock, unlock, commit }

class NearAgree {
  const NearAgree({required this.size, required this.maxBytes, this.mark = NearMark.sizing, this.floor = 0});
  final int size;
  final int maxBytes;
  final NearMark mark;
  /// Bytes this chat already holds. The slider cannot go under this amount.
  final int floor;

  bool get frozen => mark != NearMark.sizing;

  NearAgree copy({int? size, NearMark? mark}) {
    return NearAgree(size: size ?? this.size, maxBytes: maxBytes, mark: mark ?? this.mark, floor: floor);
  }
}

class NearStep {
  const NearStep(this.agree, this.out);
  final NearAgree agree;
  final NearOut out;
}

int _fit(int size, int maxBytes) {
  if (maxBytes < meetingPair) return 0;
  final snapped = snapMeeting(size, maxBytes);
  if (snapped < meetingPair || snapped > maxBytes) return 0;
  return snapped;
}

NearStep nearSlide(NearAgree agree, int size) {
  if (agree.frozen) return NearStep(agree, NearOut.none);
  final next = _fit(size, agree.maxBytes);
  if (next == 0 || next == agree.size) return NearStep(agree, NearOut.none);
  return NearStep(agree.copy(size: next), NearOut.size);
}

NearStep nearRemoteSize(NearAgree agree, int size) {
  if (agree.frozen) return NearStep(agree, NearOut.none);
  final next = _fit(size, agree.maxBytes);
  if (next == 0) return NearStep(agree, NearOut.none);
  return NearStep(agree.copy(size: next), NearOut.none);
}

NearStep nearLock(NearAgree agree) {
  if (agree.mark != NearMark.sizing) return NearStep(agree, NearOut.none);
  return NearStep(agree.copy(mark: NearMark.iLocked), NearOut.lock);
}

NearStep nearRemoteLock(NearAgree agree, int size) {
  if (agree.mark == NearMark.generating) return NearStep(agree, NearOut.none);
  final next = _fit(size, agree.maxBytes);
  if (next == 0) return NearStep(agree, NearOut.none);
  if (agree.mark == NearMark.iLocked) {
    if (next == agree.size) return NearStep(agree.copy(mark: NearMark.generating), NearOut.none);
    return NearStep(agree.copy(size: next, mark: NearMark.sizing), NearOut.unlock);
  }
  if (agree.mark == NearMark.theyLocked) return NearStep(agree, NearOut.none);
  return NearStep(agree.copy(size: next, mark: NearMark.theyLocked), NearOut.none);
}

NearStep nearReject(NearAgree agree) {
  if (agree.mark != NearMark.theyLocked) return NearStep(agree, NearOut.none);
  return NearStep(agree.copy(mark: NearMark.sizing), NearOut.unlock);
}

NearStep nearRemoteUnlock(NearAgree agree) {
  if (agree.mark == NearMark.generating) return NearStep(agree, NearOut.none);
  return NearStep(agree.copy(mark: NearMark.sizing), NearOut.none);
}

NearStep nearAccept(NearAgree agree) {
  if (agree.mark != NearMark.theyLocked) return NearStep(agree, NearOut.none);
  return NearStep(agree.copy(mark: NearMark.generating), NearOut.commit);
}

NearStep nearRemoteCommit(NearAgree agree) {
  if (agree.mark != NearMark.iLocked) return NearStep(agree, NearOut.none);
  return NearStep(agree.copy(mark: NearMark.generating), NearOut.none);
}
