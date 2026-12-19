import 'dart:async';
import 'dart:math';
import 'dart:typed_data';

import 'package:bluetooth_low_energy/bluetooth_low_energy.dart';

import 'near_wire.dart';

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

/// One Bluetooth Low Energy link. Both phones advertise and scan. A tap makes
/// this phone the requester. The other phone accepts or declines.
class NearLink {
  final _events = StreamController<NearEvent>.broadcast();
  final _central = CentralManager();
  final _peripheral = PeripheralManager();
  final _peers = <String, NearPeer>{};
  final _subs = <StreamSubscription<dynamic>>[];
  final _node = Uint8List.fromList(List.generate(16, (_) => Random.secure().nextInt(256)));

  Stream<NearEvent> get events => _events.stream;

  GATTCharacteristic? _local;
  GATTCharacteristic? _remoteChar;
  Peripheral? _remote;
  Central? _guest;
  bool _leading = false;
  bool _busy = false;
  Uint8List? _leadFrame;
  bool _closing = false;
  bool _started = false;
  bool _arming = false;
  bool _unsupported = false;
  String _nick = 'Luar';
  Timer? _prune;

  Future<void> start(String nick) async {
    _nick = nick.trim().isEmpty ? 'Luar' : nick.trim();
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
      _emit(NearRadio(false, note: 'This phone cannot advertise a Bluetooth meeting.'));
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
      await _publish(_nick);
      await _central.startDiscovery(serviceUUIDs: [luarService]);
      _started = true;
      _prune ??= Timer.periodic(const Duration(seconds: 4), (_) => _dropStale());
      _emit(NearRadio(true));
    } catch (_) {
      _emit(NearRadio(false, note: 'This phone could not start Bluetooth.'));
    } finally {
      _arming = false;
    }
  }

  Future<void> request(NearPeer peer, {required String nick, required int ceiling, required Uint8List conv}) async {
    if (_busy) return;
    _busy = true;
    _leading = true;
    try {
      await _central.stopDiscovery();
      await _central.connect(peer.peripheral);
      final mtu = await _central.requestMTU(peer.peripheral, mtu: 247);
      if (mtu < 64) {
        await _fail('Bluetooth on this phone cannot carry the handshake.');
        return;
      }
      final services = await _central.discoverGATT(peer.peripheral);
      final characteristic = _control(services);
      if (characteristic == null) {
        await _fail('That phone is not running this Luar.');
        return;
      }
      _remote = peer.peripheral;
      _remoteChar = characteristic;
      await _central.setCharacteristicNotifyState(peer.peripheral, characteristic, state: true);
      _leadFrame = helloFrame(nick, ceiling, conv, _node);
      await send(_leadFrame!);
    } catch (_) {
      await _fail('Luar could not open the Bluetooth link.');
    }
  }

  Future<void> accept({required String nick, required int ceiling}) async {
    _busy = true;
    _leading = false;
    await send(acceptFrame(nick, ceiling));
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
    if (_started) {
      try {
        await _central.startDiscovery(serviceUUIDs: [luarService]);
      } catch (_) {}
    }
  }

  Future<void> nudge() async {
    final frame = _leadFrame;
    if (frame != null && _leading) await send(frame);
  }

  Future<void> send(Uint8List bytes) async {
    if (_closing) return;
    try {
      if (_leading && _remote != null && _remoteChar != null) {
        await _central.writeCharacteristic(
          _remote!,
          _remoteChar!,
          value: bytes,
          type: GATTCharacteristicWriteType.withResponse,
        );
        return;
      }
      if (_guest != null && _local != null) {
        await _peripheral.notifyCharacteristic(_guest!, _local!, value: bytes);
      }
    } catch (_) {}
  }

  Future<void> stop() async {
    _closing = true;
    _prune?.cancel();
    _prune = null;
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
    _leadFrame = null;
    _peers.clear();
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
    _subs.add(_central.discovered.listen((event) {
      final id = event.peripheral.uuid.toString();
      final name = event.advertisement.name?.trim();
      final peer = NearPeer(id, name == null || name.isEmpty ? 'Luar' : name, event.peripheral, DateTime.now());
      _peers[id] = peer;
      _dropStale();
    }));
    _subs.add(_central.characteristicNotified.listen((event) {
      if (_remote == null || event.peripheral.uuid != _remote!.uuid) return;
      final message = decodeNear(event.value);
      if (message == null || message is HelloMsg) return;
      _emit(NearPacket(message));
    }));
    _subs.add(_central.connectionStateChanged.listen((event) {
      if (_closing || !_leading || _remote == null) return;
      if (event.peripheral.uuid == _remote!.uuid && event.state == ConnectionState.disconnected) {
        unawaited(_fail('The other phone left.'));
      }
    }));
    _subs.add(_peripheral.characteristicWriteRequested.listen((event) async {
      try {
        await _peripheral.respondWriteRequest(event.request);
      } catch (_) {}
      final message = decodeNear(event.request.value);
      if (message == null || _local == null) return;
      if (message is HelloMsg) {
        if (_busy && _leading) {
          if (compareNodes(_node, message.node) <= 0) return;
          _guest = event.central;
          unawaited(_yield(message));
          return;
        }
        if (_busy) {
          try {
            await _peripheral.notifyCharacteristic(event.central, _local!, value: busyFrame());
          } catch (_) {}
          return;
        }
        _guest = event.central;
        _onHello(message);
        return;
      }
      if (_leading || _guest == null || event.central.uuid != _guest!.uuid) return;
      _emit(NearPacket(message));
    }));
    _subs.add(_peripheral.connectionStateChanged.listen((event) {
      if (_closing || _leading || _guest == null) return;
      if (event.central.uuid == _guest!.uuid && event.state == ConnectionState.disconnected) {
        unawaited(_fail('The other phone left.'));
      }
    }));
  }

  void _onHello(HelloMsg hello) {
    _busy = true;
    _leading = false;
    unawaited(_central.stopDiscovery());
    _emit(NearHelloEvent(hello.nick, hello.ceiling, hello.conv));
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

  Future<void> _publish(String nick) async {
    final shown = nick.trim().isEmpty ? 'Luar' : nick.trim();
    final name = shown.length > 18 ? shown.substring(0, 18) : shown;
    _local = GATTCharacteristic.mutable(
      uuid: luarControl,
      properties: const [GATTCharacteristicProperty.write, GATTCharacteristicProperty.notify],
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
    try {
      await _peripheral.startAdvertising(Advertisement(name: name, serviceUUIDs: [luarService]));
    } catch (_) {
      await _peripheral.startAdvertising(Advertisement(name: 'Luar', serviceUUIDs: [luarService]));
    }
  }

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
