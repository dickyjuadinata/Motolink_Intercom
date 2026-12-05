import 'package:flutter/services.dart';
import 'license_service.dart';
import 'dart:async';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:flutter/material.dart';
import 'package:flutter_pcm_sound/flutter_pcm_sound.dart';
import 'package:livekit_client/livekit_client.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:record/record.dart';

void main() => runApp(const MotoLinkApp());

void main() => runApp(const MotoLinkApp());

class MotoLinkApp extends StatelessWidget {
  const MotoLinkApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'MotoLink Intercom',
      debugShowCheckedModeBanner: false,
      theme: ThemeData.dark(useMaterial3: true).copyWith(
        scaffoldBackgroundColor: const Color(0xFF090D16),
      ),
      home: const LicenseGatePage(),
    );
  }
}

class LicenseGatePage extends StatefulWidget {
  const LicenseGatePage({super.key});

  @override
  State<LicenseGatePage> createState() => _LicenseGatePageState();
}

class _LicenseGatePageState extends State<LicenseGatePage> {
  bool _loading = true;
  bool _unlocked = false;
  String _deviceId = '';
  String _error = '';
  final TextEditingController _keyCtrl = TextEditingController();

  @override
  void initState() {
    super.initState();
    _initLicense();
  }

  Future<void> _initLicense() async {
    final id = await LicenseService.getOrCreateDeviceId();
    final res = await LicenseService.checkSavedLicense();
    if (!mounted) return;
    setState(() {
      _deviceId = id;
      _unlocked = res.valid;
      _loading = false;
    });
  }

  Future<void> _activate() async {
    final res = await LicenseService.activateLicense(_keyCtrl.text);
    if (!mounted) return;
    if (res.valid) {
      setState(() {
        _unlocked = true;
        _error = '';
      });
    } else {
      setState(() => _error = res.message);
    }
  }

  @override
  void dispose() {
    _keyCtrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (_loading) {
      return const Scaffold(body: Center(child: CircularProgressIndicator()));
    }
    if (_unlocked) {
      return const IntercomHomePage();
    }
    return Scaffold(
      body: SafeArea(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const Icon(Icons.lock_outline, size: 52, color: Colors.amber),
              const SizedBox(height: 16),
              const Text(
                'MotoLink Activation Required',
                textAlign: TextAlign.center,
                style: TextStyle(fontSize: 20, fontWeight: FontWeight.bold),
              ),
              const SizedBox(height: 8),
              const Text(
                'Send your Device ID to the app owner to receive your offline license key.',
                textAlign: TextAlign.center,
                style: TextStyle(fontSize: 13, color: Colors.white70),
              ),
              const SizedBox(height: 20),
              Container(
                padding: const EdgeInsets.all(14),
                decoration: BoxDecoration(
                  color: Colors.white10,
                  borderRadius: BorderRadius.circular(14),
                ),
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        const Text('Your Device ID', style: TextStyle(fontSize: 11, color: Colors.white54)),
                        const SizedBox(height: 2),
                        Text(_deviceId, style: const TextStyle(fontSize: 16, fontWeight: FontWeight.bold)),
                      ],
                    ),
                    IconButton(
                      onPressed: () {
                        Clipboard.setData(ClipboardData(text: _deviceId));
                        ScaffoldMessenger.of(context).showSnackBar(
                          const SnackBar(content: Text('Device ID copied!')),
                        );
                      },
                      icon: const Icon(Icons.copy, color: Colors.amber),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 16),
              TextField(
                controller: _keyCtrl,
                maxLines: 3,
                decoration: const InputDecoration(
                  labelText: 'Paste License Key (ML1....)',
                  border: OutlineInputBorder(),
                ),
              ),
              if (_error.isNotEmpty) ...[
                const SizedBox(height: 10),
                Text(_error, style: const TextStyle(color: Colors.redAccent, fontSize: 13)),
              ],
              const SizedBox(height: 16),
              FilledButton(
                onPressed: _activate,
                child: const Text('Activate MotoLink'),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class IntercomHomePage extends StatefulWidget {
  const IntercomHomePage({super.key});

  @override
  State<IntercomHomePage> createState() => _IntercomHomePageState();
}

class _IntercomHomePageState extends State<IntercomHomePage> {
  static const int _udpPort = 45454;
  static const int _sampleRate = 16000;

  final int _myRiderId = Random().nextInt(0x7FFFFFFF);
  final Map<int, DateTime> _localPeers = {};

  String _activeMode = 'Checking connection...';
  Color _statusColor = Colors.amber;
  bool _isOnline = true;

  bool _voxMode = true; // Default: Hands-Free VOX
  bool _micActive = false;
  bool _isTransmitting = false;
  double _currentDb = -60.0;
  final double _voxThresholdDb = -30.0;

  // LiveKit Internet Voice Room
  Room? _liveKitRoom;
  bool _liveKitConnected = false;
  final TextEditingController _urlCtrl = TextEditingController();
  final TextEditingController _tokenCtrl = TextEditingController();

  final AudioRecorder _recorder = AudioRecorder();
  RawDatagramSocket? _udpSocket;
  StreamSubscription<List<ConnectivityResult>>? _connSub;
  StreamSubscription<Amplitude>? _ampSub;
  StreamSubscription<Uint8List>? _audioSub;
  Timer? _heartbeatTimer;

  @override
  void initState() {
    super.initState();
    _initAudioPlayer();
    _initUdpSocket();
    _checkInitialConnection();
    _connSub = Connectivity().onConnectivityChanged.listen(_updateConnectionMode);
  }

  Future<void> _initAudioPlayer() async {
    await FlutterPcmSound.setup(sampleRate: _sampleRate, channelCount: 1);
    await FlutterPcmSound.setFeedThreshold(_sampleRate ~/ 10);
  }

  Future<void> _initUdpSocket() async {
    try {
      _udpSocket = await RawDatagramSocket.bind(InternetAddress.anyIPv4, _udpPort);
      _udpSocket!.broadcastEnabled = true;

      _udpSocket!.listen((RawSocketEvent event) {
        if (event == RawSocketEvent.read) {
          final datagram = _udpSocket?.receive();
          if (datagram == null || datagram.data.length < 5) return;

          final bytes = datagram.data;
          final header = ByteData.sublistView(bytes, 0, 5);
          final packetType = header.getUint8(0);
          final senderId = header.getInt32(1);

          if (senderId == _myRiderId) return;

          setState(() {
            _localPeers[senderId] = DateTime.now();
          });

          // Play local UDP audio only when offline (avoid double audio with LiveKit)
          if (!_liveKitConnected && packetType == 1 && bytes.length > 5) {
            final pcmBytes = bytes.sublist(5);
            FlutterPcmSound.feed(PcmArrayInt16(bytes: pcmBytes.buffer.asByteData()));
          }
        }
      });

      _heartbeatTimer = Timer.periodic(const Duration(seconds: 2), (_) {
        _sendUdpPacket(0, Uint8List(0));
        final cutoff = DateTime.now().subtract(const Duration(seconds: 6));
        setState(() {
          _localPeers.removeWhere((_, lastSeen) => lastSeen.isBefore(cutoff));
        });
      });
    } catch (_) {}
  }

  void _sendUdpPacket(int packetType, Uint8List payload) {
    if (_udpSocket == null) return;
    final packet = Uint8List(5 + payload.length);
    final header = ByteData.sublistView(packet, 0, 5);
    header.setUint8(0, packetType);
    header.setInt32(1, _myRiderId);
    if (payload.isNotEmpty) {
      packet.setRange(5, packet.length, payload);
    }
    try {
      _udpSocket!.send(packet, InternetAddress('255.255.255.255'), _udpPort);
    } catch (_) {}
  }

  Future<void> _connectLiveKitIfConfigured() async {
    final url = _urlCtrl.text.trim();
    final token = _tokenCtrl.text.trim();
    if (url.isEmpty || token.isEmpty || _liveKitConnected) return;

    try {
      final room = Room();
      await room.connect(url, token);
      await room.localParticipant?.setMicrophoneEnabled(_isTransmitting);
      setState(() {
        _liveKitRoom = room;
        _liveKitConnected = true;
      });
    } catch (_) {
      setState(() => _liveKitConnected = false);
    }
  }

  Future<void> _disconnectLiveKit() async {
    if (_liveKitRoom != null) {
      await _liveKitRoom!.disconnect();
      await _liveKitRoom!.dispose();
      _liveKitRoom = null;
    }
    if (mounted) {
      setState(() => _liveKitConnected = false);
    }
  }

  Future<void> _checkInitialConnection() async {
    final results = await Connectivity().checkConnectivity();
    _updateConnectionMode(results);
  }

  Future<void> _updateConnectionMode(List<ConnectivityResult> results) async {
    final hasInternet = results.contains(ConnectivityResult.mobile) ||
        results.contains(ConnectivityResult.wifi);

    setState(() {
      _isOnline = hasInternet;
      if (hasInternet) {
        _activeMode = 'Internet Mode (Online)';
        _statusColor = Colors.greenAccent;
      } else {
        _activeMode = 'Offline Mode — Local Hotspot UDP Active';
        _statusColor = Colors.lightBlueAccent;
      }
    });

    if (hasInternet) {
      await _connectLiveKitIfConfigured();
    } else {
      await _disconnectLiveKit();
    }
  }

  Future<void> _syncLiveKitMic(bool active) async {
    if (_liveKitConnected && _liveKitRoom?.localParticipant != null) {
      await _liveKitRoom!.localParticipant!.setMicrophoneEnabled(active);
    }
  }

  Future<void> _toggleMic() async {
    if (_micActive) {
      await _ampSub?.cancel();
      await _audioSub?.cancel();
      await _recorder.stop();
      await _syncLiveKitMic(false);
      setState(() {
        _micActive = false;
        _isTransmitting = false;
      });
      return;
    }

    final status = await Permission.microphone.request();
    if (!status.isGranted) return;

    final stream = await _recorder.startStream(
      const RecordConfig(
        encoder: AudioEncoder.pcm16bits,
        numChannels: 1,
        sampleRate: _sampleRate,
      ),
    );

    _ampSub = _recorder
        .onAmplitudeChanged(const Duration(milliseconds: 120))
        .listen((amp) {
      final wasTransmitting = _isTransmitting;
      final shouldTransmit = _voxMode ? amp.current > _voxThresholdDb : _isTransmitting;
      setState(() {
        _currentDb = amp.current;
        _isTransmitting = shouldTransmit;
      });
      if (wasTransmitting != shouldTransmit) {
        _syncLiveKitMic(shouldTransmit);
      }
    });

    _audioSub = stream.listen((chunk) {
      // Send over local UDP whenever offline or LiveKit is not joined
      if (_isTransmitting && !_liveKitConnected) {
        _sendUdpPacket(1, chunk);
      }
    });

    final initialTransmit = !_voxMode;
    await _syncLiveKitMic(initialTransmit);
    setState(() {
      _micActive = true;
      _isTransmitting = initialTransmit;
    });
  }

  void _openRoomSettings() {
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: const Color(0xFF111827),
      builder: (ctx) => Padding(
        padding: EdgeInsets.only(
          left: 20,
          right: 20,
          top: 20,
          bottom: MediaQuery.of(ctx).viewInsets.bottom + 24,
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text(
              'Internet Voice Room (LiveKit)',
              style: TextStyle(fontSize: 17, fontWeight: FontWeight.bold),
            ),
            const SizedBox(height: 6),
            const Text(
              'Optional: Enter your LiveKit Cloud URL and Room Token for unlimited-range internet audio. Leave blank to use Local Hotspot UDP only.',
              style: TextStyle(fontSize: 12, color: Colors.white60),
            ),
            const SizedBox(height: 14),
            TextField(
              controller: _urlCtrl,
              decoration: const InputDecoration(
                labelText: 'LiveKit Server URL (wss://...)',
                border: OutlineInputBorder(),
              ),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: _tokenCtrl,
              decoration: const InputDecoration(
                labelText: 'Room Token',
                border: OutlineInputBorder(),
              ),
            ),
            const SizedBox(height: 16),
            SizedBox(
              width: double.infinity,
              child: FilledButton(
                onPressed: () async {
                  Navigator.pop(ctx);
                  if (_isOnline) {
                    await _disconnectLiveKit();
                    await _connectLiveKitIfConfigured();
                  }
                },
                child: const Text('Save & Connect Room'),
              ),
            ),
          ],
        ),
      ),
    );
  }

  @override
  void dispose() {
    _heartbeatTimer?.cancel();
    _connSub?.cancel();
    _ampSub?.cancel();
    _audioSub?.cancel();
    _urlCtrl.dispose();
    _tokenCtrl.dispose();
    _recorder.dispose();
    _udpSocket?.close();
    _liveKitRoom?.dispose();
    FlutterPcmSound.release();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final hostLabel = Platform.isIOS ? 'iOS (Host)' : 'Android';
    final totalRiders = _liveKitConnected
        ? (_liveKitRoom?.remoteParticipants.length ?? 0) + 1
        : _localPeers.length + 1;

    return Scaffold(
      appBar: AppBar(
        title: const Text('MotoLink Intercom'),
        actions: [
          IconButton(
            onPressed: _openRoomSettings,
            icon: const Icon(Icons.settings),
            tooltip: 'Voice Room Settings',
          ),
          Padding(
            padding: const EdgeInsets.only(right: 14),
            child: Chip(
              label: Text('$totalRiders Riders'),
              backgroundColor: Colors.white10,
            ),
          )
        ],
      ),
      body: Padding(
        padding: const EdgeInsets.all(20),
        child: Column(
          children: [
            Container(
              width: double.infinity,
              padding: const EdgeInsets.all(18),
              decoration: BoxDecoration(
                color: _statusColor.withOpacity(0.12),
                border: Border.all(color: _statusColor, width: 1.5),
                borderRadius: BorderRadius.circular(18),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'Device: $hostLabel • ${_liveKitConnected ? "Voice Room Active" : "Local UDP Ready"}',
                    style: const TextStyle(fontSize: 12, color: Colors.white70),
                  ),
                  const SizedBox(height: 6),
                  Text(
                    _activeMode,
                    style: TextStyle(
                      fontSize: 17,
                      fontWeight: FontWeight.bold,
                      color: _statusColor,
                    ),
                  ),
                  const SizedBox(height: 4),
                  Text(
                    _isOnline
                        ? (_liveKitConnected
                            ? 'Connected to Internet Voice Room. Auto-switches to Local UDP if signal drops.'
                            : 'Online. Tap ⚙️ top-right to add a LiveKit Room, or use Local Hotspot UDP.')
                        : 'Broadcast UDP on port $_udpPort active for nearby iOS & Android riders.',
                    style: const TextStyle(fontSize: 12, color: Colors.white70),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 20),
            SegmentedButton<bool>(
              segments: const [
                ButtonSegment(value: true, label: Text('Hands-Free (VOX)')),
                ButtonSegment(value: false, label: Text('Push-to-Talk')),
              ],
              selected: {_voxMode},
              onSelectionChanged: (val) {
                setState(() {
                  _voxMode = val.first;
                  if (_micActive) {
                    _isTransmitting = !_voxMode;
                    _syncLiveKitMic(_isTransmitting);
                  }
                });
              },
            ),
            const Spacer(),
            GestureDetector(
              onTap: _toggleMic,
              child: Container(
                width: 150,
                height: 150,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: _isTransmitting
                      ? Colors.greenAccent.withOpacity(0.2)
                      : (_micActive ? Colors.lightBlueAccent.withOpacity(0.18) : Colors.white10),
                  border: Border.all(
                    color: _isTransmitting
                        ? Colors.greenAccent
                        : (_micActive ? Colors.lightBlueAccent : Colors.white24),
                    width: 3,
                  ),
                ),
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    Icon(
                      _isTransmitting ? Icons.graphic_eq : Icons.headset_mic,
                      size: 46,
                      color: _isTransmitting ? Colors.greenAccent : Colors.white,
                    ),
                    const SizedBox(height: 8),
                    Text(
                      !_micActive
                          ? 'TAP TO START'
                          : (_isTransmitting ? 'LIVE AUDIO' : 'VOX STANDBY'),
                      style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 13),
                    ),
                  ],
                ),
              ),
            ),
            const SizedBox(height: 16),
            Text(
              'Mic Level: ${_currentDb.toStringAsFixed(1)} dB • Local Peers: ${_localPeers.length}',
              style: const TextStyle(fontSize: 13, color: Colors.white60),
            ),
            const Spacer(),
          ],
        ),
      ),
    );
  }
}
