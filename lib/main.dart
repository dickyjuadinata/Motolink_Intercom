import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_pcm_sound/flutter_pcm_sound.dart';
import 'package:livekit_client/livekit_client.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:record/record.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'license_service.dart';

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

class _LocalPeer {
  String name;
  DateTime lastSeen;
  bool isSpeaking;

  _LocalPeer({
    required this.name,
    required this.lastSeen,
    this.isSpeaking = false,
  });
}

class _RiderBadge {
  final String name;
  final bool isSpeaking;
  final bool isSelf;

  _RiderBadge({
    required this.name,
    required this.isSpeaking,
    this.isSelf = false,
  });
}

class IntercomHomePage extends StatefulWidget {
  const IntercomHomePage({super.key});

  @override
  State<IntercomHomePage> createState() => _IntercomHomePageState();
}

class _IntercomHomePageState extends State<IntercomHomePage> {
  static const int _udpPort = 45454;
  static const int _sampleRate = 16000;
  static const String _riderNamePrefKey = 'motolink_rider_name';
  static const String _lkUrlPrefKey = 'motolink_lk_url';
  static const String _lkTokenPrefKey = 'motolink_lk_token';

  final int _myRiderId = Random().nextInt(0x7FFFFFFF);
  final Map<int, _LocalPeer> _localPeers = {};

  String _riderName = 'Rider';
  String _activeMode = 'Checking connection...';
  Color _statusColor = Colors.amber;
  bool _isOnline = true;

  bool _voxMode = true;
  bool _micActive = false;
  bool _pttPressed = false;
  bool _isTransmitting = false;
  double _currentDb = -60.0;
  final double _voxThresholdDb = -30.0;

  Room? _liveKitRoom;
  EventsListener<RoomEvent>? _roomListener;
  bool _liveKitConnected = false;

  final TextEditingController _nameCtrl = TextEditingController();
  final TextEditingController _urlCtrl = TextEditingController();
  final TextEditingController _tokenCtrl = TextEditingController();

  final AudioRecorder _recorder = AudioRecorder();
  RawDatagramSocket? _udpSocket;
  StreamSubscription<List<ConnectivityResult>>? _connSub;
  StreamSubscription<Amplitude>? _ampSub;
  StreamSubscription<Uint8List>? _audioSub;
  Timer? _heartbeatTimer;
  Timer? _offlineDebounce;
  Timer? _internetProbeTimer;

  @override
  void initState() {
    super.initState();
    _loadSettings();
    _initAudioPlayer();
    _initUdpSocket();
    _checkInitialConnection();
    _connSub = Connectivity().onConnectivityChanged.listen(_updateConnectionMode);
    _internetProbeTimer = Timer.periodic(const Duration(seconds: 8), (_) async {
      final reachable = await _hasRealInternet();
      if (!mounted) return;
      if (reachable && !_isOnline) {
        await _switchToOnline();
      } else if (!reachable && _isOnline && !_liveKitConnected) {
        await _switchToOffline();
      }
    });
  }

  Future<bool> _hasRealInternet() async {
    try {
      final socket = await Socket.connect(
        '1.1.1.1',
        53,
        timeout: const Duration(seconds: 2),
      );
      socket.destroy();
      return true;
    } catch (_) {
      return false;
    }
  }

  Future<void> _loadSettings() async {
    final prefs = await SharedPreferences.getInstance();
    final savedName = prefs.getString(_riderNamePrefKey);
    final savedUrl = prefs.getString(_lkUrlPrefKey) ?? '';
    final savedToken = prefs.getString(_lkTokenPrefKey) ?? '';
    final defaultName = 'Rider-${_myRiderId % 1000}';
    if (!mounted) return;
    setState(() {
      _riderName = (savedName != null && savedName.trim().isNotEmpty) ? savedName.trim() : defaultName;
      _nameCtrl.text = _riderName;
      _urlCtrl.text = savedUrl;
      _tokenCtrl.text = savedToken;
    });
    if (_isOnline && savedUrl.isNotEmpty && savedToken.isNotEmpty) {
      await _connectLiveKitIfConfigured();
    }
  }

  Future<void> _saveSettings(String name, String url, String token) async {
    final cleanName = name.trim().isEmpty ? 'Rider-${_myRiderId % 1000}' : name.trim();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_riderNamePrefKey, cleanName);
    await prefs.setString(_lkUrlPrefKey, url.trim());
    await prefs.setString(_lkTokenPrefKey, token.trim());
    if (!mounted) return;
    setState(() => _riderName = cleanName);
  }

  void _notifyMemberJoined(String memberName) {
    SystemSound.play(SystemSoundType.click);
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text('$memberName joined the group!'),
        duration: const Duration(seconds: 2),
        behavior: SnackBarBehavior.floating,
      ),
    );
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
          if (datagram == null || datagram.data.length < 6) return;

          final bytes = datagram.data;
          final header = ByteData.sublistView(bytes, 0, 6);
          final packetType = header.getUint8(0);
          final senderId = header.getInt32(1);
          final speakingFlag = header.getUint8(5) == 1;

          if (senderId == _myRiderId) return;

          final isNewPeer = !_localPeers.containsKey(senderId);

          if (packetType == 0) {
            final peerName = bytes.length > 6
                ? utf8.decode(bytes.sublist(6), allowMalformed: true).trim()
                : 'Rider-${senderId % 1000}';
            final displayName = peerName.isEmpty ? 'Rider-${senderId % 1000}' : peerName;

            setState(() {
              _localPeers[senderId] = _LocalPeer(
                name: displayName,
                lastSeen: DateTime.now(),
                isSpeaking: speakingFlag,
              );
            });

            if (isNewPeer && !_liveKitConnected) {
              _notifyMemberJoined(displayName);
            }
          } else if (packetType == 1 && bytes.length > 6) {
            setState(() {
              final existing = _localPeers[senderId];
              if (existing != null) {
                existing.lastSeen = DateTime.now();
                existing.isSpeaking = true;
              } else {
                _localPeers[senderId] = _LocalPeer(
                  name: 'Rider-${senderId % 1000}',
                  lastSeen: DateTime.now(),
                  isSpeaking: true,
                );
              }
            });

            if (!_liveKitConnected) {
              final pcmBytes = bytes.sublist(6);
              FlutterPcmSound.feed(PcmArrayInt16(bytes: pcmBytes.buffer.asByteData()));
            }
          }
        }
      });

      _heartbeatTimer = Timer.periodic(const Duration(seconds: 2), (_) {
        _sendUdpPacket(0, Uint8List.fromList(utf8.encode(_riderName)));
        final cutoff = DateTime.now().subtract(const Duration(seconds: 6));
        setState(() {
          _localPeers.removeWhere((_, peer) => peer.lastSeen.isBefore(cutoff));
        });
      });
    } catch (_) {}
  }

  void _sendUdpPacket(int packetType, Uint8List payload) {
    if (_udpSocket == null) return;
    final packet = Uint8List(6 + payload.length);
    final header = ByteData.sublistView(packet, 0, 6);
    header.setUint8(0, packetType);
    header.setInt32(1, _myRiderId);
    header.setUint8(5, _isTransmitting ? 1 : 0);
    if (payload.isNotEmpty) {
      packet.setRange(6, packet.length, payload);
    }
    try {
      _udpSocket!.send(packet, InternetAddress('255.255.255.255'), _udpPort);
    } catch (_) {}
  }

  void _onRoomChanged() {
    if (!mounted) return;
    if (_liveKitConnected && _voxMode && _micActive) {
      setState(() {
        _isTransmitting = _liveKitRoom?.localParticipant?.isSpeaking ?? false;
      });
    } else {
      setState(() {});
    }
  }

  Future<void> _stopLocalRecorder() async {
    await _ampSub?.cancel();
    await _audioSub?.cancel();
    _ampSub = null;
    _audioSub = null;
    if (await _recorder.isRecording()) {
      await _recorder.stop();
    }
  }

  Future<void> _startLocalRecorderIfNeeded() async {
    if (_liveKitConnected || !_micActive) return;
    if (await _recorder.isRecording()) return;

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
      if (!mounted || _liveKitConnected) return;
      setState(() {
        _currentDb = amp.current;
        _isTransmitting = _voxMode ? amp.current > _voxThresholdDb : _pttPressed;
      });
    });

    _audioSub = stream.listen((chunk) {
      if (_isTransmitting && !_liveKitConnected) {
        _sendUdpPacket(1, chunk);
      }
    });
  }

  Future<void> _connectLiveKitIfConfigured() async {
    final url = _urlCtrl.text.trim();
    final token = _tokenCtrl.text.trim();
    if (url.isEmpty || token.isEmpty || _liveKitConnected) return;

    try {
      await _stopLocalRecorder();

      final room = Room();
      room.addListener(_onRoomChanged);
      final listener = room.createListener();
      listener.on<ParticipantConnectedEvent>((event) {
        final name = event.participant.name.isNotEmpty
            ? event.participant.name
            : event.participant.identity;
        _notifyMemberJoined(name);
      });

      await room.connect(
        url,
        token,
        connectOptions: const ConnectOptions(
          timeouts: Timeouts(
            connection: Duration(seconds: 20),
            debounce: Duration(milliseconds: 100),
            publish: Duration(seconds: 15),
            subscribe: Duration(seconds: 15),
            peerConnection: Duration(seconds: 20),
            iceRestart: Duration(seconds: 20),
          ),
        ),
      );
      final shouldEnableLiveKitMic = _micActive && (_voxMode || _pttPressed);
      await room.localParticipant?.setMicrophoneEnabled(shouldEnableLiveKitMic);
      if (!mounted) return;
      setState(() {
        _liveKitRoom = room;
        _roomListener = listener;
        _liveKitConnected = true;
      });
    } catch (e) {
      if (!mounted) return;
      final errText = e.toString();
      if (errText.contains('invalid token')) {
        setState(() => _liveKitConnected = false);
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('LiveKit error: $e'),
            backgroundColor: Colors.redAccent,
            duration: const Duration(seconds: 6),
          ),
        );
      } else {
        // Network unreachable / DNS failed -> automatically fall back to Offline Local UDP
        await _switchToOffline();
      }
    }
  }

  Future<void> _disconnectLiveKit() async {
    await _roomListener?.dispose();
    _roomListener = null;
    if (_liveKitRoom != null) {
      _liveKitRoom!.removeListener(_onRoomChanged);
      await _liveKitRoom!.disconnect();
      await _liveKitRoom!.dispose();
      _liveKitRoom = null;
    }
    if (mounted) {
      setState(() => _liveKitConnected = false);
    }
    await _startLocalRecorderIfNeeded();
  }

  Future<void> _switchToOnline() async {
    _offlineDebounce?.cancel();
    if (!mounted) return;
    setState(() {
      _isOnline = true;
      _activeMode = 'Internet Mode (Online)';
      _statusColor = Colors.greenAccent;
    });
    await _connectLiveKitIfConfigured();
  }

  Future<void> _switchToOffline() async {
    if (!mounted) return;
    setState(() {
      _isOnline = false;
      _activeMode = 'Offline Mode — Local Hotspot UDP Active';
      _statusColor = Colors.lightBlueAccent;
    });
    await _disconnectLiveKit();
  }

  Future<void> _checkInitialConnection() async {
    final results = await Connectivity().checkConnectivity();
    await _updateConnectionMode(results);
  }

  Future<void> _updateConnectionMode(List<ConnectivityResult> results) async {
    final hasLink = results.contains(ConnectivityResult.mobile) ||
        results.contains(ConnectivityResult.wifi);
    final hasInternet = hasLink ? await _hasRealInternet() : false;

    if (hasInternet) {
      await _switchToOnline();
    } else {
      _offlineDebounce?.cancel();
      _offlineDebounce = Timer(const Duration(seconds: 5), () async {
        await _switchToOffline();
      });
    }
  }

  Future<void> _syncLiveKitMic(bool active) async {
    if (_liveKitConnected && _liveKitRoom?.localParticipant != null) {
      await _liveKitRoom!.localParticipant!.setMicrophoneEnabled(active);
    }
  }

  Future<void> _onMicButtonTap() async {
    if (!_voxMode) {
      if (!_micActive) {
        final status = await Permission.microphone.request();
        if (!status.isGranted) return;
        _micActive = true;
      }
      setState(() {
        _pttPressed = !_pttPressed;
        _isTransmitting = _pttPressed;
      });
      await _syncLiveKitMic(_pttPressed);
      await _startLocalRecorderIfNeeded();
      return;
    }

    if (_micActive) {
      await _stopLocalRecorder();
      await _syncLiveKitMic(false);
      setState(() {
        _micActive = false;
        _isTransmitting = false;
      });
      return;
    }

    final status = await Permission.microphone.request();
    if (!status.isGranted) return;

    setState(() {
      _micActive = true;
      _isTransmitting = false;
    });

    if (_liveKitConnected) {
      await _syncLiveKitMic(true);
    } else {
      await _startLocalRecorderIfNeeded();
    }
  }

  void _openRoomSettings() {
    _nameCtrl.text = _riderName;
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
              'Rider Profile & Voice Room',
              style: TextStyle(fontSize: 17, fontWeight: FontWeight.bold),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: _nameCtrl,
              decoration: const InputDecoration(
                labelText: 'Your Rider Name (Shown to Group)',
                border: OutlineInputBorder(),
              ),
            ),
            const SizedBox(height: 14),
            const Text(
              'LiveKit Cloud (Optional for Internet Mode)',
              style: TextStyle(fontSize: 12, color: Colors.white70, fontWeight: FontWeight.w600),
            ),
            const SizedBox(height: 8),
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
                  await _saveSettings(_nameCtrl.text, _urlCtrl.text, _tokenCtrl.text);
                  if (ctx.mounted) Navigator.pop(ctx);
                  if (await _hasRealInternet()) {
                    await _disconnectLiveKit();
                    await _switchToOnline();
                  }
                },
                child: const Text('Save & Connect'),
              ),
            ),
          ],
        ),
      ),
    );
  }

  List<_RiderBadge> _buildRiderList() {
    final list = <_RiderBadge>[
      _RiderBadge(
        name: '$_riderName (You)',
        isSpeaking: _isTransmitting,
        isSelf: true,
      ),
    ];

    if (_liveKitConnected && _liveKitRoom != null) {
      for (final p in _liveKitRoom!.remoteParticipants.values) {
        final name = p.name.isNotEmpty ? p.name : p.identity;
        list.add(_RiderBadge(name: name, isSpeaking: p.isSpeaking));
      }
    } else {
      for (final peer in _localPeers.values) {
        list.add(_RiderBadge(name: peer.name, isSpeaking: peer.isSpeaking));
      }
    }
    return list;
  }

  @override
  void dispose() {
    _internetProbeTimer?.cancel();
    _offlineDebounce?.cancel();
    _heartbeatTimer?.cancel();
    _connSub?.cancel();
    _ampSub?.cancel();
    _audioSub?.cancel();
    _nameCtrl.dispose();
    _urlCtrl.dispose();
    _tokenCtrl.dispose();
    _recorder.dispose();
    _udpSocket?.close();
    _roomListener?.dispose();
    _liveKitRoom?.removeListener(_onRoomChanged);
    _liveKitRoom?.dispose();
    FlutterPcmSound.release();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final hostLabel = Platform.isIOS ? 'iOS (Host)' : 'Android';
    final riders = _buildRiderList();

    String buttonText;
    if (!_voxMode) {
      buttonText = _pttPressed ? 'LIVE AUDIO' : 'TAP TO TALK';
    } else if (!_micActive) {
      buttonText = 'TAP TO START';
    } else {
      buttonText = _isTransmitting ? 'LIVE AUDIO' : 'VOX STANDBY';
    }

    return Scaffold(
      appBar: AppBar(
        title: const Text('MotoLink Intercom'),
        actions: [
          IconButton(
            onPressed: _openRoomSettings,
            icon: const Icon(Icons.settings),
            tooltip: 'Rider Name & Voice Room',
          ),
          Padding(
            padding: const EdgeInsets.only(right: 14),
            child: Chip(
              label: Text('${riders.length} Riders'),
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
              padding: const EdgeInsets.all(16),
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
                      fontSize: 16,
                      fontWeight: FontWeight.bold,
                      color: _statusColor,
                    ),
                  ),
                  const SizedBox(height: 4),
                  Text(
                    _isOnline
                        ? (_liveKitConnected
                            ? 'Connected to LiveKit Voice Room. Auto-switches to Local UDP if signal drops.'
                            : 'Online. Tap ⚙️ top-right to set your name or add LiveKit Room.')
                        : 'Broadcast UDP on port $_udpPort active for nearby iOS & Android riders.',
                    style: const TextStyle(fontSize: 12, color: Colors.white70),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 14),
            Align(
              alignment: Alignment.centerLeft,
              child: Text(
                'Active Riders (${riders.length})',
                style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: Colors.white60),
              ),
            ),
            const SizedBox(height: 8),
            SizedBox(
              width: double.infinity,
              child: Wrap(
                spacing: 8,
                runSpacing: 8,
                children: riders.map((r) {
                  return Container(
                    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                    decoration: BoxDecoration(
                      color: r.isSpeaking
                          ? Colors.greenAccent.withOpacity(0.18)
                          : Colors.white10,
                      borderRadius: BorderRadius.circular(20),
                      border: Border.all(
                        color: r.isSpeaking ? Colors.greenAccent : Colors.white24,
                      ),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(
                          r.isSpeaking ? Icons.graphic_eq : Icons.person,
                          size: 14,
                          color: r.isSpeaking
                              ? Colors.greenAccent
                              : (r.isSelf ? Colors.amber : Colors.white70),
                        ),
                        const SizedBox(width: 6),
                        Text(
                          r.name,
                          style: TextStyle(
                            fontSize: 12,
                            fontWeight: r.isSelf ? FontWeight.bold : FontWeight.w500,
                          ),
                        ),
                      ],
                    ),
                  );
                }).toList(),
              ),
            ),
            const SizedBox(height: 18),
            SegmentedButton<bool>(
              segments: const [
                ButtonSegment(value: true, label: Text('Hands-Free (VOX)')),
                ButtonSegment(value: false, label: Text('Push-to-Talk')),
              ],
              selected: {_voxMode},
              onSelectionChanged: (val) async {
                final newVox = val.first;
                setState(() {
                  _voxMode = newVox;
                  _pttPressed = false;
                  _isTransmitting = false;
                });
                if (_liveKitConnected) {
                  await _syncLiveKitMic(_micActive && newVox);
                }
              },
            ),
            const Spacer(),
            GestureDetector(
              onTap: _onMicButtonTap,
              child: Container(
                width: 144,
                height: 144,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: _isTransmitting
                      ? Colors.greenAccent.withOpacity(0.2)
                      : (_micActive && _voxMode
                          ? Colors.lightBlueAccent.withOpacity(0.18)
                          : Colors.white10),
                  border: Border.all(
                    color: _isTransmitting
                        ? Colors.greenAccent
                        : (_micActive && _voxMode ? Colors.lightBlueAccent : Colors.white24),
                    width: 3,
                  ),
                ),
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    Icon(
                      _isTransmitting ? Icons.graphic_eq : Icons.headset_mic,
                      size: 44,
                      color: _isTransmitting ? Colors.greenAccent : Colors.white,
                    ),
                    const SizedBox(height: 8),
                    Text(
                      buttonText,
                      style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 13),
                    ),
                  ],
                ),
              ),
            ),
            const SizedBox(height: 14),
            Text(
              _liveKitConnected
                  ? 'Voice Room Audio • Nearby UDP: ${_localPeers.length}'
                  : 'Mic Level: ${_currentDb.toStringAsFixed(1)} dB • Nearby UDP: ${_localPeers.length}',
              style: const TextStyle(fontSize: 13, color: Colors.white60),
            ),
            const Spacer(),
          ],
        ),
      ),
    );
  }
}
