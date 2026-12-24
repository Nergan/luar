import 'dart:async';
import 'dart:math';
import 'dart:typed_data';

import 'package:bluetooth_low_energy/bluetooth_low_energy.dart';
import 'package:permission_handler/permission_handler.dart';

import 'near_wire.dart';
import 'update.dart';

final luarService = UUID.fromString('6c756172-0000-4000-8000-000000000001');
final luarControl = UUID.fromString('6c756172-0000-4000-8000-000000000002');

class NearPeer {
  NearPeer(this.id, this.name, this.peripheral, this.seen);
  final String id;
  final String name;
  final Peripheral peripheral;
  DateTime seen;
}

sealed class NearEvent {}

class NearRadio extends NearEvent {
  NearRadio(this.on, {this.denied = false, this.note = ''});
  final bool on;
  final bool denied;
  final String note;
}

class NearPeers extends NearEvent {
  NearPeers(this.peers);
  final List<NearPeer> peers;
}

class NearHelloEvent extends NearEvent {
  NearHelloEvent(this.nick, this.ceiling, this.conv);
  final String nick;
  final int ceiling;
  final Uint8List conv;
}

class NearPacket extends NearEvent {
  NearPacket(this.message);
  final NearMsg message;
}

class NearDown extends NearEvent {
  NearDown(this.reason);
  final String reason;
}

class NearHint extends NearEvent {
  NearHint(this.text);
  final String text;
}

/// One Bluetooth Low Energy link. Both phones advertise and scan. A tap makes
/// this phone the requester. The other phone accepts or declines.
class NearLink {
  static final Uint8List sessionNode = Uint8List.fromList(List.generate(16, (_) => Random.secure().nextInt(256)));
  static const _markId = 0xFFFF;

  final _events = StreamController<NearEvent>.broadcast();
  final _central = CentralManager();
  final _peripheral = PeripheralManager();
  final _peers = <String, NearPeer>{};
  final _subs = <StreamSubscription<dynamic>>[];
  final _node = sessionNode;
  final _mark = Uint8List.sublistView(sessionNode, 0, 4);

  Stream<NearEvent> get events => _events.stream;

  GATTCharacteristic? _local;
  GATTCharacteristic? _remoteChar;
  Peripheral? _remote;
  Central? _guest;
  bool _leading = false;
  bool _busy = false;
  Uint8List? _leadFrame;
  bool _closing = false;
  int _mtu = 23;
  bool _holdingRadio = false;
  bool _started = false;
  bool _arming = false;
  bool _unsupported = false;
  String _nick = 'luar';
  Timer? _prune;
  Timer? _locationWatch;
  Timer? _gone;
  bool _heard = false;
  String? _radioName;
  Future<void> _queue = Future<void>.value();
  Uint8List? _latestSize;
  bool _drainingSize = false;
  Uint8List? _urgent;

  Future<void> start(String nick) async {
    _nick = nick.trim().isEmpty ? 'luar' : nick.trim();
    await stop();
    _closing = false;
    _unsupported = false;
    _listen();
    final centralOk = await _central.authorize();
    final peripheralOk = await _peripheral.authorize();
    if (!centralOk || !peripheralOk) {
      _emit(NearRadio(false, denied: true));
      return;
    }
    if (_central.state == BluetoothLowEnergyState.unsupported || _peripheral.state == BluetoothLowEnergyState.unsupported) {
      _unsupported = true;
      _emit(NearRadio(false, note: 'this phone cannot advertise a bluetooth meeting.'));
      return;
    }
    await _arm();
  }

  Future<void> _arm() async {
    if (_started || _arming || _closing || _unsupported) return;
    if (_central.state != BluetoothLowEnergyState.poweredOn || _peripheral.state != BluetoothLowEnergyState.poweredOn) {
      _emit(NearRadio(false));
      return;
    }
    _arming = true;
    try {
      await _prepareLocation();
      await _publish(_nick);
      await _scan();
      _started = true;
      _prune ??= Timer.periodic(const Duration(seconds: 4), (_) => _dropStale());
      _armLocationHint();
      _emit(NearRadio(true));
    } catch (_) {
      _emit(NearRadio(false, note: 'this phone could not start bluetooth.'));
    } finally {
      _arming = false;
    }
  }

  Future<void> request(NearPeer peer, {required String nick, required int ceiling, required Uint8List conv}) async {
    if (_busy) return;
    _busy = true;
    _leading = true;
    Object? missed;
    for (var attempt = 0; attempt < 2; attempt++) {
      try {
        if (attempt > 0) {
          await _dropRemote();
          await Future<void>.delayed(const Duration(milliseconds: 400));
        }
        await _open(peer);
        await _holdRadio();
        _leadFrame = helloFrame(nick, ceiling, conv, _node);
        await send(_leadFrame!);
        return;
      } on _NotLuar {
        await _fail('that phone is not running this luar.');
        return;
      } catch (error) {
        missed = error;
      }
    }
    if (missed != null) await _fail('luar could not open the bluetooth link.');
  }

  Future<void> _open(NearPeer peer) async {
    await _central.stopDiscovery();
    await _central.connect(peer.peripheral);
    await Future<void>.delayed(const Duration(milliseconds: 200));
    try {
      final mtu = await _central.requestMTU(peer.peripheral, mtu: 517);
      if (mtu > _mtu) _mtu = mtu;
      if (mtu < 64) {
        await Future<void>.delayed(const Duration(milliseconds: 200));
        final again = await _central.requestMTU(peer.peripheral, mtu: 517);
        if (again > _mtu) _mtu = again;
      }
    } catch (_) {
      await Future<void>.delayed(const Duration(milliseconds: 300));
      try {
        final again = await _central.requestMTU(peer.peripheral, mtu: 517);
        if (again > _mtu) _mtu = again;
      } catch (_) {}
    }
    var services = await _central.discoverGATT(peer.peripheral);
    var characteristic = _control(services);
    if (characteristic == null) {
      await Future<void>.delayed(const Duration(milliseconds: 300));
      services = await _central.discoverGATT(peer.peripheral);
      characteristic = _control(services);
    }
    if (characteristic == null) throw const _NotLuar();
    _remote = peer.peripheral;
    _remoteChar = characteristic;
    await _central.setCharacteristicNotifyState(peer.peripheral, characteristic, state: true);
  }

  Future<void> accept({required String nick, required int ceiling}) async {
    _busy = true;
    _leading = false;
    await _holdRadio();
    await send(acceptFrame(nick, ceiling));
  }

  Future<void> resumeBrowse() async {
    _stay();
    _busy = false;
    _leading = false;
    _leadFrame = null;
    _latestSize = null;
    await _dropRemote();
    await _releaseRadio();
  }

  Future<void> decline() async {
    await send(declineFrame());
    final guest = _guest;
    _guest = null;
    _busy = false;
    if (guest != null) {
      try {
        await _peripheral.disconnect(guest);
      } catch (_) {}
    }
    await _releaseRadio();
  }

  Future<void> nudge() async {
    final frame = _leadFrame;
    if (frame != null && _leading) await send(frame);
  }

  /// Pad bytes that fit in one write after the five-byte frame header.
  int get pieceRoom => padPieceRoom(_mtu);

  Future<void> send(Uint8List bytes) => _enqueue(bytes, fast: false);

  Future<void> sendPad(Uint8List bytes) => _enqueue(bytes, fast: true);

  /// Enough and kept frames go out before the next pad piece already in the queue.
  Future<void> sendUrgent(Uint8List bytes) {
    if (_closing || bytes.isEmpty) return Future<void>.value();
    _urgent = Uint8List.fromList(bytes);
    final pending = _queue.catchError((Object _) {}).then((_) => _flushUrgent());
    _queue = pending;
    return pending;
  }

  Future<void> _flushUrgent() async {
    final urgent = _urgent;
    if (urgent == null || _closing) return;
    _urgent = null;
    await _writeRaw(urgent);
  }

  Future<void> _enqueue(Uint8List bytes, {required bool fast}) {
    if (_closing) return Future<void>.value();
    if (bytes.isNotEmpty && bytes[0] == 4) {
      _latestSize = Uint8List.fromList(bytes);
      if (_drainingSize) return Future<void>.value();
      _drainingSize = true;
      final pending = _queue.catchError((Object _) {}).then((_) => _drainSizes());
      _queue = pending;
      return pending;
    }
    final pending = _queue.catchError((Object _) {}).then((_) => _write(bytes, fast: fast));
    _queue = pending;
    return pending;
  }

  Future<void> _drainSizes() async {
    try {
      while (_latestSize != null && !_closing) {
        final next = _latestSize!;
        _latestSize = null;
        await _write(next);
      }
    } finally {
      _drainingSize = false;
      final pending = _latestSize;
      if (pending != null && !_closing) {
        unawaited(send(pending));
      }
    }
  }

  Future<void> _write(Uint8List bytes, {bool fast = false}) async {
    if (_closing) return;
    await _flushUrgent();
    if (bytes.isEmpty) return;
    await _writeRaw(bytes, fast: fast);
  }

  Future<void> _writeRaw(Uint8List bytes, {bool fast = false}) async {
    if (_closing) return;
    Object? last;
    for (var attempt = 0; attempt < 4; attempt++) {
      try {
        if (_leading && _remote != null && _remoteChar != null) {
          final type = fast && attempt == 0
              ? GATTCharacteristicWriteType.withoutResponse
              : GATTCharacteristicWriteType.withResponse;
          await _central.writeCharacteristic(
            _remote!,
            _remoteChar!,
            value: bytes,
            type: type,
          );
          return;
        }
        if (_guest != null && _local != null) {
          await _peripheral.notifyCharacteristic(_guest!, _local!, value: bytes);
          return;
        }
        return;
      } catch (error) {
        last = error;
        await Future<void>.delayed(Duration(milliseconds: 15 * (attempt + 1)));
      }
    }
    if (fast && last != null) throw last;
  }

  Future<void> stop() async {
    _closing = true;
    _prune?.cancel();
    _prune = null;
    _locationWatch?.cancel();
    _locationWatch = null;
    _gone?.cancel();
    _gone = null;
    for (final sub in _subs) {
      await sub.cancel();
    }
    _subs.clear();
    try {
      await _central.stopDiscovery();
    } catch (_) {}
    try {
      await _peripheral.stopAdvertising();
    } catch (_) {}
    final previous = _radioName;
    _radioName = null;
    if (previous != null) await restoreBluetoothName(previous);
    final remote = _remote;
    _remote = null;
    _remoteChar = null;
    if (remote != null) {
      try {
        await _central.disconnect(remote);
      } catch (_) {}
    }
    final guest = _guest;
    _guest = null;
    if (guest != null) {
      try {
        await _peripheral.disconnect(guest);
      } catch (_) {}
    }
    _leading = false;
    _busy = false;
    _started = false;
    _arming = false;
    _holdingRadio = false;
    _mtu = 23;
    _leadFrame = null;
    _peers.clear();
    _heard = false;
    _queue = Future<void>.value();
    _latestSize = null;
    _drainingSize = false;
    _closing = false;
  }

  void _listen() {
    _subs.add(_central.stateChanged.listen((event) {
      if (_unsupported || _closing) return;
      if (event.state == BluetoothLowEnergyState.poweredOn) {
        if (!_started) unawaited(_arm());
      } else if (_started) {
        _started = false;
        unawaited(_central.stopDiscovery());
        _emit(NearRadio(false));
      }
    }));
    _subs.add(_central.discovered.listen(_remember));
    _subs.add(_central.mtuChanged.listen((event) {
      if (_remote == null || event.peripheral.uuid != _remote!.uuid) return;
      if (event.mtu > _mtu) _mtu = event.mtu;
    }));
    _subs.add(_peripheral.mtuChanged.listen((event) {
      if (_guest != null && event.central.uuid != _guest!.uuid) return;
      if (event.mtu > _mtu) _mtu = event.mtu;
    }));
    _subs.add(_central.characteristicNotified.listen((event) {
      if (_remote == null || event.peripheral.uuid != _remote!.uuid) return;
      final message = decodeNear(event.value);
      if (message == null || message is HelloMsg) return;
      _stay();
      _emit(NearPacket(message));
    }));
    _subs.add(_central.connectionStateChanged.listen((event) {
      if (_closing || !_leading || _remote == null) return;
      if (event.peripheral.uuid == _remote!.uuid && event.state == ConnectionState.disconnected) _leaveSoon();
    }));
    _subs.add(_peripheral.characteristicWriteRequested.listen((event) async {
      final message = decodeNear(event.request.value);
      final gate = message is HelloMsg
          ? classifyHello(
              busy: _busy,
              leading: _leading,
              sameGuest: _guest != null && event.central.uuid == _guest!.uuid,
              nodeOrder: compareNodes(_node, message.node),
            )
          : null;
      if (gate == HelloGate.invite || gate == HelloGate.yieldToThem) {
        _busy = true;
        _leading = false;
        _leadFrame = null;
        _guest = event.central;
        _stay();
        unawaited(_holdRadio());
      }
      try {
        await _peripheral.respondWriteRequest(event.request);
      } catch (_) {}
      if (message == null || _local == null || gate == HelloGate.ignore) return;
      if (message is HelloMsg) {
        if (gate == HelloGate.busy) {
          try {
            await _peripheral.notifyCharacteristic(event.central, _local!, value: busyFrame());
          } catch (_) {}
          return;
        }
        if (gate == HelloGate.yieldToThem) {
          unawaited(_yield(message));
          return;
        }
        unawaited(_central.stopDiscovery());
        _emit(NearHelloEvent(message.nick, message.ceiling, message.conv));
        return;
      }
      if (_leading || _guest == null || event.central.uuid != _guest!.uuid) return;
      _stay();
      _emit(NearPacket(message));
    }));
    _subs.add(_peripheral.connectionStateChanged.listen((event) {
      if (_closing) return;
      if (event.state == ConnectionState.connected && _busy && _guest != null && event.central.uuid != _guest!.uuid) {
        unawaited(_peripheral.disconnect(event.central));
        return;
      }
      if (_leading || _guest == null) return;
      if (event.central.uuid == _guest!.uuid && event.state == ConnectionState.disconnected) _leaveSoon();
    }));
  }

  void _remember(DiscoveredEventArgs event) {
    _heard = true;
    try {
      _keep(event);
    } catch (_) {}
  }

  void _keep(DiscoveredEventArgs event) {
    final mark = _markOf(event.advertisement);
    final service = event.advertisement.serviceUUIDs.contains(luarService);
    final raw = event.advertisement.name;
    if (!listedLuar(service: service, mark: mark, self: _mark, name: raw)) return;
    final heard = readLuarName(raw, _mark);
    final id = heard != null ? heard.token : (mark != null && mark.length >= 6 ? _hex(mark) : event.peripheral.uuid.toString());
    final name = heard?.nick ?? raw?.trim();
    _peers[id] = NearPeer(id, name == null || name.isEmpty ? 'luar' : name, event.peripheral, DateTime.now());
    _dropStale();
  }

  Future<void> _yield(HelloMsg hello) async {
    final remote = _remote;
    _leading = false;
    _leadFrame = null;
    _remote = null;
    _remoteChar = null;
    unawaited(_central.stopDiscovery());
    if (remote != null) {
      try {
        await _central.disconnect(remote);
      } catch (_) {}
    }
    _emit(NearHelloEvent(hello.nick, hello.ceiling, hello.conv));
  }

  Future<void> _holdRadio() async {
    if (_holdingRadio) return;
    _holdingRadio = true;
    try {
      await _central.stopDiscovery();
    } catch (_) {}
    try {
      await _peripheral.stopAdvertising();
    } catch (_) {}
  }

  Future<void> _releaseRadio() async {
    _holdingRadio = false;
    _mtu = 23;
    if (!_started || _closing) return;
    try {
      await _publish(_nick);
    } catch (_) {}
    try {
      await _scan();
    } catch (_) {}
  }

  Future<void> _publish(String nick) async {
    _local = GATTCharacteristic.mutable(
      uuid: luarControl,
      properties: const [
        GATTCharacteristicProperty.write,
        GATTCharacteristicProperty.writeWithoutResponse,
        GATTCharacteristicProperty.notify,
      ],
      permissions: const [GATTCharacteristicPermission.read, GATTCharacteristicPermission.write],
      descriptors: const [],
    );
    await _peripheral.removeAllServices();
    await _peripheral.addService(GATTService(
      uuid: luarService,
      isPrimary: true,
      includedServices: const [],
      characteristics: [_local!],
    ));
    // This Samsung hands the app the scan response and not the advertising
    // packet. The response carries the name, so the Luar token lives there.
    // The service UUID stays in the advertising packet for phones that do return it.
    final current = await currentBluetoothName();
    if (_radioName == null && (current == null || !current.startsWith('Lu:'))) _radioName = current;
    final name = luarAdvertName(nick, _mark);
    final mark = ManufacturerSpecificData(id: _markId, data: luarMark(_mark));
    try {
      await _peripheral.startAdvertising(Advertisement(name: name, serviceUUIDs: [luarService], manufacturerSpecificData: [mark]));
    } catch (_) {
      try {
        await _peripheral.startAdvertising(Advertisement(name: name, serviceUUIDs: [luarService]));
      } catch (_) {
        await _peripheral.startAdvertising(Advertisement(serviceUUIDs: [luarService]));
      }
    }
  }

  Future<void> _scan() => _central.startDiscovery();

  void _armLocationHint() {
    if (_locationWatch != null) return;
    _locationWatch = Timer(const Duration(seconds: 4), () {
      unawaited(_locationHint());
    });
  }

  Future<void> _prepareLocation() async {
    if (!await _needsLocation()) return;
    final asked = await Permission.locationWhenInUse.request();
    await _sayLocation(asked);
  }

  Future<bool> _needsLocation() async {
    final sdk = await androidSdk();
    return sdk > 0 && sdk <= 30;
  }

  Future<void> _sayLocation(PermissionStatus asked) async {
    final service = await Permission.locationWhenInUse.serviceStatus;
    if (asked.isGranted && service != ServiceStatus.disabled) return;
    _emit(NearHint(
      'bluetooth finds the other phone. on this android version that search also needs location permission, because the system hides nearby devices until location is allowed. luar does not read where you are. allow location, and leave it on.',
    ));
  }

  Future<void> _locationHint() async {
    if (_closing || _heard || _peers.isNotEmpty) return;
    try {
      if (!await _needsLocation()) return;
      if (_closing || _heard || _peers.isNotEmpty) return;
      await _sayLocation(await Permission.locationWhenInUse.status);
    } catch (_) {}
  }

  Uint8List? _markOf(Advertisement advertisement) {
    try {
      for (final item in advertisement.manufacturerSpecificData) {
        if (item.id == _markId && item.data.length >= 6) return Uint8List.sublistView(item.data, 0, 6);
      }
    } catch (_) {}
    return null;
  }

  Future<void> _dropRemote() async {
    final remote = _remote;
    _remote = null;
    _remoteChar = null;
    if (remote == null) return;
    try {
      await _central.disconnect(remote);
    } catch (_) {}
  }

  void _leaveSoon() {
    if (_gone != null) return;
    _gone = Timer(const Duration(milliseconds: 800), () {
      _gone = null;
      unawaited(_fail('the other phone left.'));
    });
  }

  void _stay() {
    _gone?.cancel();
    _gone = null;
  }

  String _hex(List<int> bytes) => bytes.map((byte) => byte.toRadixString(16).padLeft(2, '0')).join();

  GATTCharacteristic? _control(List<GATTService> services) {
    for (final service in services) {
      if (service.uuid != luarService) continue;
      for (final characteristic in service.characteristics) {
        if (characteristic.uuid == luarControl) return characteristic;
      }
    }
    return null;
  }

  void _dropStale() {
    final cutoff = DateTime.now().subtract(const Duration(seconds: 12));
    _peers.removeWhere((_, peer) => peer.seen.isBefore(cutoff));
    if (_peers.length > 24) {
      final ranked = _peers.values.toList()..sort((a, b) => b.seen.compareTo(a.seen));
      _peers
        ..clear()
        ..addEntries(ranked.take(24).map((peer) => MapEntry(peer.id, peer)));
    }
    final visible = _peers.values.toList()..sort((a, b) => a.name.compareTo(b.name));
    _emit(NearPeers(visible));
  }

  Future<void> _fail(String reason) async {
    if (_closing) return;
    _emit(NearDown(reason));
  }

  void _emit(NearEvent event) {
    if (!_events.isClosed) _events.add(event);
  }
}

class _NotLuar implements Exception {
  const _NotLuar();
}
