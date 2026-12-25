import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:luar/format.dart';
import 'package:luar/near_agree.dart';
import 'package:luar/near_wire.dart';

void main() {
  test('only another Luar nearby screen is listed', () {
    final self = Uint8List.fromList([1, 2, 3, 4]);
    final other = luarMark([9, 9, 9, 9]);
    expect(otherLuarMark(luarMark(self), self), isFalse);
    expect(otherLuarMark(other, self), isTrue);
    expect(otherLuarMark(Uint8List.fromList([1, 2, 3, 4, 5, 6, 7, 8]), self), isFalse);
    expect(otherLuarMark(null, self), isFalse);
    expect(listedLuar(service: true, mark: other, self: self), isTrue);
    expect(listedLuar(service: false, mark: other, self: self), isTrue);
    expect(listedLuar(service: true, mark: null, self: self), isTrue);
    expect(listedLuar(service: false, mark: null, self: self), isFalse);
    expect(listedLuar(service: true, mark: luarMark(self), self: self), isFalse);
    expect(listedLuar(service: true, mark: Uint8List.fromList([1, 2, 3, 4, 5, 6]), self: self), isTrue);
    expect(listedLuar(service: false, mark: Uint8List.fromList([1, 2, 3, 4, 5, 6]), self: self), isFalse);
    final advertised = luarAdvertName('Ada', self);
    expect(advertised.startsWith('Lu:01020304 '), isTrue);
    final heard = readLuarName(advertised, Uint8List.fromList([9, 9, 9, 9]));
    expect(heard, isNotNull);
    expect(heard!.self, isFalse);
    expect(heard.nick, 'Ada');
    expect(readLuarName(advertised, self)!.self, isTrue);
    expect(listedLuar(service: false, mark: null, self: self, name: advertised), isFalse);
    expect(listedLuar(service: false, mark: null, self: Uint8List.fromList([9, 9, 9, 9]), name: advertised), isTrue);
    expect(listedLuar(service: false, mark: null, self: self, name: 'Headphones'), isFalse);
  });

  test('a slide moves both ways until someone locks', () {
    var agree = const NearAgree(size: meetingPair, maxBytes: 4 * 1024 * 1024);
    final slid = nearSlide(agree, 2 * 1024 * 1024);
    expect(slid.out, NearOut.size);
    agree = slid.agree;
    expect(agree.size, 2 * 1024 * 1024);
    final remote = nearRemoteSize(agree, 1024 * 1024);
    expect(remote.agree.size, 1024 * 1024);
    final locked = nearLock(remote.agree);
    expect(locked.out, NearOut.lock);
    expect(nearSlide(locked.agree, meetingPair).out, NearOut.none);
    expect(nearRemoteSize(locked.agree, 2 * 1024 * 1024).agree.size, locked.agree.size);
  });

  test('the same locked size starts the pad, and a different size lets go', () {
    final held = nearLock(const NearAgree(size: 1024 * 1024, maxBytes: 4 * 1024 * 1024)).agree;
    final matched = nearRemoteLock(held, 1024 * 1024);
    expect(matched.agree.mark, NearMark.generating);
    expect(matched.out, NearOut.none);
    final differed = nearRemoteLock(held, 2 * 1024 * 1024);
    expect(differed.agree.mark, NearMark.sizing);
    expect(differed.agree.size, 2 * 1024 * 1024);
    expect(differed.out, NearOut.unlock);
  });

  test('only the phone that was asked can accept or reject', () {
    final asked = nearRemoteLock(const NearAgree(size: meetingPair, maxBytes: meetingPair * 4), meetingPair).agree;
    expect(asked.mark, NearMark.theyLocked);
    expect(nearReject(asked).out, NearOut.unlock);
    expect(nearReject(asked).agree.mark, NearMark.sizing);
    expect(nearAccept(asked).out, NearOut.commit);
    expect(nearAccept(asked).agree.mark, NearMark.generating);
    final mine = nearLock(const NearAgree(size: meetingPair, maxBytes: meetingPair * 4)).agree;
    expect(nearAccept(mine).out, NearOut.none);
    expect(nearReject(mine).out, NearOut.none);
    expect(nearRemoteCommit(mine).agree.mark, NearMark.generating);
    expect(nearRemoteCommit(asked).out, NearOut.none);
  });

  test('frames round-trip and a short one is ignored', () {
    final conv = Uint8List.fromList(List.filled(16, 7));
    final node = Uint8List.fromList(List.filled(16, 9));
    final hello = decodeNear(helloFrame('Ada', 262144, conv, node));
    expect(hello, isA<HelloMsg>());
    final parsed = hello! as HelloMsg;
    expect(parsed.nick, 'Ada');
    expect(parsed.ceiling, 262144);
    expect(parsed.conv, conv);
    expect(parsed.node, node);
    expect((decodeNear(sizeFrame(524288))! as SizeMsg).bytes, 524288);
    expect((decodeNear(lockFrame(262144))! as LockMsg).bytes, 262144);
    expect(decodeNear(unlockFrame()), isA<UnlockMsg>());
    expect(decodeNear(commitFrame()), isA<CommitMsg>());
    expect(decodeNear(declineFrame()), isA<DeclineMsg>());
    expect(decodeNear(busyFrame()), isA<BusyMsg>());
    final hash = Uint8List.fromList(List.filled(32, 3));
    expect((decodeNear(hashFrame(hash))! as HashMsg).hash, hash);
    expect((decodeNear(entropyFrame(hash))! as EntropyMsg).bytes, hash);
    final piece = Uint8List.fromList([9, 8, 7]);
    final pad = decodeNear(padFrame(160, piece))! as PadMsg;
    expect(pad.offset, 160);
    expect(pad.bytes, piece);
    expect(pad.epoch, 0);
    final again = decodeNear(padFrame(160, piece, epoch: 2))! as PadMsg;
    expect(again.epoch, 2);
    expect(again.offset, 160);
    expect(again.bytes, piece);
    expect((decodeNear(padAckFrame(320))! as PadAck).got, 320);
    expect((decodeNear(padAckFrame(320))! as PadAck).epoch, 0);
    final fresh = decodeNear(padAckFrame(0, epoch: 2))! as PadAck;
    expect(fresh.got, 0);
    expect(fresh.epoch, 2);
    expect(decodeNear(enoughFrame()), isA<EnoughMsg>());
    expect((decodeNear(keptFrame(262144))! as KeptMsg).bytes, 262144);
    expect(padPieceRoom(23), 14);
    expect(padPieceRoom(247), 238);
    expect(padPieceRoom(517), 506);
    final full = padFrame(0, Uint8List(padPieceRoom(517)), epoch: 1);
    expect(full.length, lessThanOrEqualTo(512));
    expect(full.length, 512);
    final accept = decodeNear(acceptFrame('Bea', 1048576))! as AcceptMsg;
    expect(accept.nick, 'Bea');
    expect(accept.ceiling, 1048576);
    expect(decodeNear(Uint8List.fromList([4, 1])), isNull);
    expect(compareNodes([1, 2], [1, 3]), lessThan(0));
    expect(compareNodes([4], [4]), 0);
  });

  test('a second hello from the same phone is the same request', () {
    expect(classifyHello(busy: false, leading: false, sameGuest: false, nodeOrder: 1), HelloGate.invite);
    expect(classifyHello(busy: true, leading: false, sameGuest: true, nodeOrder: 1), HelloGate.ignore);
    expect(classifyHello(busy: true, leading: false, sameGuest: false, nodeOrder: 1), HelloGate.busy);
    expect(classifyHello(busy: true, leading: true, sameGuest: false, nodeOrder: -1), HelloGate.ignore);
    expect(classifyHello(busy: true, leading: true, sameGuest: false, nodeOrder: 1), HelloGate.yieldToThem);
  });
}
