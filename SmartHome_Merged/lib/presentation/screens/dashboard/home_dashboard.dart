import 'dart:async';
import 'package:flutter/material.dart';
import '../../../core/theme/app_theme.dart';
import '../../../core/config/app_config.dart';
import '../../../core/services/mqtt_service.dart';
import '../../../core/services/device_config_service.dart';
import '../../../core/services/database_helper.dart';
import '../../../core/services/auth_service.dart';
import '../../../core/services/avatar_service.dart';
import '../../../core/services/app_notification_service.dart';
import '../../widgets/live_mjpeg.dart';
import '../lights/living_room_light_screen.dart';
import '../notifications/notifications_screen.dart';

// ── Màu gradient từ SmartHomePageUI ──────────────────────────
const _kPrimary   = Color(0xFF48c9e2);
const _kSecondary = Color(0xFF5593f8);

class HomeDashboard extends StatefulWidget {
  const HomeDashboard({super.key});

  @override
  State<HomeDashboard> createState() => _HomeDashboardState();
}

class _HomeDashboardState extends State<HomeDashboard> {
  final _notifSvc = AppNotificationService.instance;

  List<Map<String, dynamic>> _lights = [];
  final Map<String, bool>   _lightStates = {};
  final Map<String, double> _lightWatts  = {};

  bool _doorLocked = true;
  Key _streamKey = UniqueKey();
  Timer? _retryTimer;

  Map<String, dynamic>? _faceBbox;
  Timer? _bboxClearTimer;

  StreamSubscription? _deviceSub;
  StreamSubscription? _faceSub;
  StreamSubscription? _bboxSub;
  StreamSubscription? _powerSub;

  @override
  void initState() {
    super.initState();
    _loadDevices();
    _connectMQTT();
    DeviceConfigService.instance.aiServerNotifier.addListener(_onEsp32Changed);
    DatabaseHelper.deviceListNotifier.addListener(_loadDevices);
    DatabaseHelper.deviceStateNotifier.addListener(_loadDevices);
  }

  Future<void> _loadDevices() async {
    final rows = await DatabaseHelper.instance
        .getAllDevices(userId: AuthService.instance.userId);
    if (mounted) {
      setState(() {
        _lights = rows.where((d) => d['device_type'] == 'light').toList();
        for (final d in _lights) {
          final room = d['room'] as String;
          _lightStates[room] = (d['state'] as String?)?.toUpperCase() == 'ON';
          _lightWatts[room]  = (d['watt'] as num?)?.toDouble() ?? 0;
        }
      });
    }
  }

  void _onEsp32Changed() {
    if (mounted) setState(() => _streamKey = UniqueKey());
  }

  @override
  void dispose() {
    DeviceConfigService.instance.aiServerNotifier.removeListener(_onEsp32Changed);
    DatabaseHelper.deviceListNotifier.removeListener(_loadDevices);
    DatabaseHelper.deviceStateNotifier.removeListener(_loadDevices);
    _deviceSub?.cancel();
    _faceSub?.cancel();
    _bboxSub?.cancel();
    _powerSub?.cancel();
    _retryTimer?.cancel();
    _bboxClearTimer?.cancel();
    super.dispose();
  }

  Future<void> _connectMQTT() async {
    await MQTTService().connect();
    if (!mounted) return;
    MQTTService().resubscribeState();

    _deviceSub = MQTTService().deviceStateStream.listen((event) {
      final topic = event['topic'] as String;
      final data  = event['data']  as Map<String, dynamic>;
      final state = (data['state'] as String? ?? '').toUpperCase();
      if (!mounted) return;
      final parts = topic.split('/');
      if (topic.contains('door')) {
        setState(() => _doorLocked = state == 'LOCKED');
      } else if (parts.length >= 4) {
        final room = parts[3];
        setState(() => _lightStates[room] = state == 'ON');
        DatabaseHelper.instance.updateDeviceState(room, state,
            userId: AuthService.instance.userId);
      }
    });

    _faceSub = MQTTService().faceRecognitionStream.listen((event) {
      if (!mounted) return;
      final topic = event['topic'] as String;
      final data  = event['data']  as Map<String, dynamic>;
      if (topic == AppConfig.topicFaceResult &&
          (data['matched'] as bool? ?? false)) {
        final name = data['name'] as String? ?? '';
        _showBanner('Xin chào $name! Chào mừng về nhà', Colors.green);
      } else if (topic == AppConfig.topicFaceAlert) {
        _showBanner('CẢNH BÁO: Phát hiện người lạ!', Colors.red);
      }
    });

    _powerSub = MQTTService().devicePowerStream.listen((event) {
      if (!mounted) return;
      final topic = event['topic'] as String;
      final data  = event['data']  as Map<String, dynamic>;
      final parts = topic.split('/');
      if (parts.length >= 4) {
        final room = parts[3];
        final watt = (data['watt'] as num?)?.toDouble() ?? 0;
        setState(() => _lightWatts[room] = watt);
        DatabaseHelper.instance.updateDeviceWatt(room, watt,
            userId: AuthService.instance.userId);
      }
    });

    _bboxSub = MQTTService().faceBboxStream.listen((bbox) {
      if (!mounted) return;
      if (bbox['clear'] == true) {
        _bboxClearTimer?.cancel();
        setState(() => _faceBbox = null);
        return;
      }
      setState(() => _faceBbox = bbox);
      _bboxClearTimer?.cancel();
      _bboxClearTimer = Timer(const Duration(seconds: 2), () {
        if (mounted) setState(() => _faceBbox = null);
      });
    });
  }

  void _reconnectStream() {
    _retryTimer?.cancel();
    setState(() => _streamKey = UniqueKey());
  }

  void _onStreamError() {
    if (!mounted) return;
    _retryTimer?.cancel();
    _retryTimer = Timer(const Duration(seconds: 3), () {
      if (mounted && DeviceConfigService.instance.hasEsp32Ip) {
        setState(() => _streamKey = UniqueKey());
      }
    });
  }

  void _toggleLight(String room, bool v) {
    setState(() => _lightStates[room] = v);
    MQTTService().controlLight(room, v);
    DatabaseHelper.instance.updateDeviceState(room, v ? 'ON' : 'OFF',
        userId: AuthService.instance.userId);
  }

  void _toggleDoor(bool v) {
    setState(() => _doorLocked = v);
    MQTTService().controlDoor('front_door', v ? 'LOCK' : 'UNLOCK');
  }

  void _showBanner(String msg, Color color) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(
        content: Text(msg,
            style: const TextStyle(fontWeight: FontWeight.w600)),
        backgroundColor: color,
        duration: const Duration(seconds: 5),
        behavior: SnackBarBehavior.floating,
        margin: const EdgeInsets.all(16),
        shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(14)),
      ));
  }

  int get _lightsOn => _lightStates.values.where((v) => v).length;

  double get _totalWatt {
    final validRooms =
        _lights.map((d) => d['room'] as String).toSet();
    return _lightWatts.entries
        .where((e) => validRooms.contains(e.key))
        .fold(0.0, (a, b) => a + b.value);
  }

  String get _greeting {
    final h = DateTime.now().hour;
    if (h < 12) return 'Chào buổi sáng';
    if (h < 17) return 'Chào buổi chiều';
    return 'Chào buổi tối';
  }

  // ── BUILD ────────────────────────────────────────────────────
  @override
  Widget build(BuildContext context) {
    final size = MediaQuery.of(context).size;
    final ac   = AC.of(context);

    return Scaffold(
      backgroundColor: const Color(0xFFF5F7FA),
      body: SingleChildScrollView(
        child: Column(
          children: [
            // ── GRADIENT HEADER (từ SmartHomePageUI) ────────────
            _buildGradientHeader(size, ac),

            const SizedBox(height: 20),

            // ── CAMERA PREVIEW ───────────────────────────────────
            _buildCameraSection(size, ac),

            const SizedBox(height: 20),

            // ── DEVICES GRID ─────────────────────────────────────
            _buildDevicesGrid(size, ac),

            const SizedBox(height: 20),

            // ── SCENES ───────────────────────────────────────────
            _buildScenes(ac),

            const SizedBox(height: 30),
          ],
        ),
      ),
    );
  }

  // ── GRADIENT HEADER ─────────────────────────────────────────
  Widget _buildGradientHeader(Size size, AC ac) {
    final roomKeys = _lights.map((d) => d['room'] as String).toSet().toList();

    return Stack(
      children: [
        // Nền gradient
        Container(
          height: size.height * 0.38,
          width: size.width,
          decoration: const BoxDecoration(
            borderRadius: BorderRadius.only(
              bottomLeft:  Radius.circular(30),
              bottomRight: Radius.circular(30),
            ),
            image: DecorationImage(
              image: AssetImage('assets/bg.jpg'),
              fit: BoxFit.cover,
            ),
          ),
          child: Container(
            decoration: BoxDecoration(
              borderRadius: const BorderRadius.only(
                bottomLeft:  Radius.circular(30),
                bottomRight: Radius.circular(30),
              ),
              gradient: LinearGradient(
                colors: [
                  _kSecondary.withOpacity(0.92),
                  _kPrimary.withOpacity(0.92),
                ],
                begin: Alignment.topLeft,
                end:   Alignment.bottomRight,
              ),
            ),
          ),
        ),

        // Content bên trên gradient
        SafeArea(
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 10),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                // Top bar: avatar + tên + notification
                Row(
                  children: [
                    ValueListenableBuilder<String?>(
                      valueListenable: AvatarService.instance,
                      builder: (_, __, ___) {
                        final img = AvatarService.instance.imageProvider;
                        return GestureDetector(
                          onTap: () => AvatarService.instance.pickFromGallery(),
                          child: Container(
                            width: 44, height: 44,
                            decoration: BoxDecoration(
                              shape: BoxShape.circle,
                              border: Border.all(
                                  color: Colors.white.withOpacity(0.6),
                                  width: 2),
                              color: Colors.white.withOpacity(0.2),
                              image: img != null
                                  ? DecorationImage(
                                      image: img, fit: BoxFit.cover)
                                  : null,
                            ),
                            child: img == null
                                ? Center(
                                    child: Text(
                                      AuthService.instance.userName.isNotEmpty
                                          ? AuthService.instance.userName[0]
                                              .toUpperCase()
                                          : '?',
                                      style: const TextStyle(
                                          color: Colors.white,
                                          fontSize: 18,
                                          fontWeight: FontWeight.bold),
                                    ),
                                  )
                                : null,
                          ),
                        );
                      },
                    ),
                    const SizedBox(width: 14),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(_greeting,
                              style: const TextStyle(
                                  color: Colors.white70, fontSize: 13)),
                          Text(AuthService.instance.userName,
                              style: const TextStyle(
                                  color: Colors.white,
                                  fontSize: 18,
                                  fontWeight: FontWeight.bold)),
                        ],
                      ),
                    ),
                    // MQTT status
                    ValueListenableBuilder<bool>(
                      valueListenable: MQTTService().connectionNotifier,
                      builder: (_, connected, __) => Container(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 10, vertical: 4),
                        decoration: BoxDecoration(
                          color: Colors.white.withOpacity(0.2),
                          borderRadius: BorderRadius.circular(12),
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Container(
                              width: 6, height: 6,
                              decoration: BoxDecoration(
                                color: connected
                                    ? Colors.greenAccent
                                    : Colors.redAccent,
                                shape: BoxShape.circle,
                              ),
                            ),
                            const SizedBox(width: 5),
                            Text(
                              connected ? 'Online' : 'Offline',
                              style: const TextStyle(
                                  color: Colors.white,
                                  fontSize: 11,
                                  fontWeight: FontWeight.w600),
                            ),
                          ],
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    // Notification bell
                    ListenableBuilder(
                      listenable: _notifSvc,
                      builder: (_, __) {
                        final count = _notifSvc.unreadCount;
                        return Stack(
                          clipBehavior: Clip.none,
                          children: [
                            IconButton(
                              onPressed: () => Navigator.push(
                                context,
                                MaterialPageRoute(
                                    builder: (_) =>
                                        const NotificationsScreen()),
                              ),
                              icon: Icon(
                                count > 0
                                    ? Icons.notifications_active_rounded
                                    : Icons.notifications_rounded,
                                color: Colors.white,
                                size: 26,
                              ),
                            ),
                            if (count > 0)
                              Positioned(
                                right: 4, top: 4,
                                child: Container(
                                  padding: const EdgeInsets.symmetric(
                                      horizontal: 5, vertical: 2),
                                  decoration: BoxDecoration(
                                    color: Colors.redAccent,
                                    borderRadius: BorderRadius.circular(10),
                                  ),
                                  child: Text(
                                    count > 9 ? '9+' : '$count',
                                    style: const TextStyle(
                                        color: Colors.white,
                                        fontSize: 10,
                                        fontWeight: FontWeight.bold),
                                  ),
                                ),
                              ),
                          ],
                        );
                      },
                    ),
                  ],
                ),

                const SizedBox(height: 20),

                // Title
                const Text(
                  'My Home',
                  style: TextStyle(
                      color: Colors.white,
                      fontSize: 26,
                      fontWeight: FontWeight.bold),
                ),

                // Stats row
                const SizedBox(height: 8),
                Row(
                  children: [
                    _buildStatChip(
                        Icons.lightbulb_rounded,
                        '$_lightsOn đèn bật',
                        Colors.white),
                    const SizedBox(width: 10),
                    if (_totalWatt > 0)
                      _buildStatChip(
                          Icons.bolt_rounded,
                          '${_totalWatt.round()}W',
                          Colors.white),
                    const SizedBox(width: 10),
                    _buildStatChip(
                        _doorLocked
                            ? Icons.lock_rounded
                            : Icons.lock_open_rounded,
                        _doorLocked ? 'Đã khoá' : 'Đang mở',
                        Colors.white),
                  ],
                ),

                const SizedBox(height: 20),

                // Rooms label
                const Text(
                  'Rooms',
                  style: TextStyle(
                      color: Colors.white,
                      fontSize: 17,
                      fontWeight: FontWeight.w600),
                ),
                const SizedBox(height: 10),

                // Room cards (horizontal scroll)
                if (roomKeys.isEmpty)
                  Container(
                    padding: const EdgeInsets.symmetric(
                        horizontal: 16, vertical: 12),
                    decoration: BoxDecoration(
                      color: Colors.white.withOpacity(0.15),
                      borderRadius: BorderRadius.circular(12),
                    ),
                    child: const Text(
                      'Chưa có phòng — vào Devices → + để thêm',
                      style: TextStyle(color: Colors.white70, fontSize: 12),
                    ),
                  )
                else
                  SizedBox(
                    height: size.height * 0.13,
                    child: ListView.separated(
                      scrollDirection: Axis.horizontal,
                      separatorBuilder: (_, __) =>
                          const SizedBox(width: 12),
                      itemCount: roomKeys.length,
                      itemBuilder: (ctx, i) {
                        final room  = roomKeys[i];
                        final isOn  = _lightStates[room] ?? false;
                        final label = _roomLabel(room);
                        return GestureDetector(
                          onTap: () => Navigator.push(
                            context,
                            MaterialPageRoute(
                                builder: (_) =>
                                    LivingRoomLightScreen(room: room)),
                          ),
                          child: Container(
                            width: size.width * 0.42,
                            decoration: BoxDecoration(
                              color: Colors.black.withOpacity(0.3),
                              borderRadius: BorderRadius.circular(12),
                              border: Border.all(
                                color: isOn
                                    ? Colors.white.withOpacity(0.6)
                                    : Colors.transparent,
                              ),
                            ),
                            child: Stack(
                              children: [
                                // Ảnh nền phòng
                                ClipRRect(
                                  borderRadius: BorderRadius.circular(12),
                                  child: Image.asset(
                                    'assets/bg.jpg',
                                    fit: BoxFit.cover,
                                    width: double.infinity,
                                    height: double.infinity,
                                  ),
                                ),
                                // Overlay
                                Container(
                                  decoration: BoxDecoration(
                                    borderRadius: BorderRadius.circular(12),
                                    color: Colors.black.withOpacity(0.35),
                                  ),
                                ),
                                // Label + status
                                Positioned(
                                  bottom: 10, left: 12,
                                  child: Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: [
                                      Text(label,
                                          style: const TextStyle(
                                              color: Colors.white,
                                              fontSize: 13,
                                              fontWeight: FontWeight.bold)),
                                      Text(
                                        isOn ? '● Bật' : '○ Tắt',
                                        style: TextStyle(
                                            color: isOn
                                                ? Colors.greenAccent
                                                : Colors.white60,
                                            fontSize: 11),
                                      ),
                                    ],
                                  ),
                                ),
                              ],
                            ),
                          ),
                        );
                      },
                    ),
                  ),
              ],
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildStatChip(IconData icon, String label, Color color) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
      decoration: BoxDecoration(
        color: Colors.white.withOpacity(0.18),
        borderRadius: BorderRadius.circular(20),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, color: color, size: 14),
          const SizedBox(width: 4),
          Text(label,
              style: TextStyle(
                  color: color,
                  fontSize: 12,
                  fontWeight: FontWeight.w600)),
        ],
      ),
    );
  }

  // ── CAMERA PREVIEW ───────────────────────────────────────────
  Widget _buildCameraSection(Size size, AC ac) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 20),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              const Text('Cửa trước',
                  style: TextStyle(
                      color: Colors.black87,
                      fontSize: 16,
                      fontWeight: FontWeight.w700)),
              Row(
                children: [
                  GestureDetector(
                    onTap: _reconnectStream,
                    child: Container(
                      padding: const EdgeInsets.all(6),
                      decoration: BoxDecoration(
                        color: Colors.grey.shade200,
                        borderRadius: BorderRadius.circular(8),
                      ),
                      child: const Icon(Icons.refresh_rounded,
                          color: Colors.grey, size: 16),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Container(
                    padding: const EdgeInsets.symmetric(
                        horizontal: 10, vertical: 4),
                    decoration: BoxDecoration(
                      color: Colors.red.withOpacity(0.12),
                      borderRadius: BorderRadius.circular(12),
                      border: Border.all(
                          color: Colors.red.withOpacity(0.4)),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Container(
                            width: 6, height: 6,
                            decoration: const BoxDecoration(
                                color: Colors.red,
                                shape: BoxShape.circle)),
                        const SizedBox(width: 6),
                        const Text('LIVE',
                            style: TextStyle(
                                color: Colors.red,
                                fontSize: 10,
                                fontWeight: FontWeight.bold,
                                letterSpacing: 1)),
                      ],
                    ),
                  ),
                ],
              ),
            ],
          ),
          const SizedBox(height: 12),
          ClipRRect(
            borderRadius: BorderRadius.circular(20),
            child: AspectRatio(
              aspectRatio: 4 / 3,
              child: Stack(
                fit: StackFit.expand,
                children: [
                  if (DeviceConfigService.instance.hasEsp32Ip)
                    LiveMjpeg(
                      key: _streamKey,
                      stream: AppConfig.streamUrl,
                      error: (ctx, err, stack) {
                        WidgetsBinding.instance.addPostFrameCallback(
                            (_) => _onStreamError());
                        return _buildCamOffline();
                      },
                    )
                  else
                    _buildCamOffline(),
                  if (_faceBbox != null)
                    Positioned.fill(
                      child: CustomPaint(
                          painter: _FaceBoxPainter(_faceBbox!)),
                    ),
                  // Gradient bottom overlay
                  Positioned(
                    bottom: 0, left: 0, right: 0,
                    child: Container(
                      height: 60,
                      decoration: BoxDecoration(
                        gradient: LinearGradient(
                          begin: Alignment.bottomCenter,
                          end: Alignment.topCenter,
                          colors: [
                            Colors.black.withOpacity(0.6),
                            Colors.transparent,
                          ],
                        ),
                      ),
                    ),
                  ),
                  // Door control button
                  Positioned(
                    bottom: 10, right: 12,
                    child: GestureDetector(
                      onTap: () => _toggleDoor(!_doorLocked),
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 12, vertical: 6),
                        decoration: BoxDecoration(
                          color: _doorLocked
                              ? Colors.green.withOpacity(0.85)
                              : Colors.orange.withOpacity(0.85),
                          borderRadius: BorderRadius.circular(20),
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(
                              _doorLocked
                                  ? Icons.lock_rounded
                                  : Icons.lock_open_rounded,
                              color: Colors.white,
                              size: 14,
                            ),
                            const SizedBox(width: 5),
                            Text(
                              _doorLocked ? 'Đã khoá' : 'Đang mở',
                              style: const TextStyle(
                                  color: Colors.white,
                                  fontSize: 12,
                                  fontWeight: FontWeight.w600),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildCamOffline() => Container(
    color: Colors.grey.shade300,
    child: const Column(
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
        Icon(Icons.videocam_off_rounded, color: Colors.grey, size: 40),
        SizedBox(height: 8),
        Text('Camera offline',
            style: TextStyle(color: Colors.grey, fontSize: 12)),
      ],
    ),
  );

  // ── DEVICES GRID (từ SmartHomePageUI) ───────────────────────
  Widget _buildDevicesGrid(Size size, AC ac) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 20),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text('Devices',
              style: TextStyle(
                  color: Colors.black87,
                  fontSize: 17,
                  fontWeight: FontWeight.bold)),
          const SizedBox(height: 12),

          // Row 1: Lights + Camera
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              _buildDeviceCard(
                size,
                Colors.amber,
                Icons.lightbulb_outline,
                'Đèn',
                '${_lights.length} thiết bị',
              ),
              _buildDeviceCard(
                size,
                Colors.blue,
                Icons.camera_outlined,
                'Camera',
                DeviceConfigService.instance.hasEsp32Ip
                    ? 'Online'
                    : 'Offline',
              ),
            ],
          ),
          const SizedBox(height: 8),

          // Row 2: Door + Voice
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              _buildDeviceCard(
                size,
                _doorLocked ? Colors.green : Colors.orange,
                _doorLocked
                    ? Icons.lock_rounded
                    : Icons.lock_open_rounded,
                'Khoá cửa',
                _doorLocked ? 'Đã khoá' : 'Đang mở',
              ),
              _buildDeviceCard(
                size,
                Colors.purple,
                Icons.mic_rounded,
                'Giọng nói',
                MQTTService().voiceMicOnlineNotifier.value
                    ? 'Online'
                    : 'Offline',
              ),
            ],
          ),
          const SizedBox(height: 8),

          // Row 3: Active lights count + Total watt
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              _buildDeviceCard(
                size,
                Colors.teal,
                Icons.wb_sunny_outlined,
                'Đang bật',
                '$_lightsOn đèn',
              ),
              _buildDeviceCard(
                size,
                Colors.deepOrange,
                Icons.bolt_rounded,
                'Công suất',
                '${_totalWatt.round()}W',
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildDeviceCard(
      Size size, Color color, IconData icon, String title, String subtitle) {
    return Padding(
      padding: const EdgeInsets.all(2),
      child: Card(
        elevation: 2,
        shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(16)),
        child: SizedBox(
          height: size.height * 0.1,
          width: size.width * 0.42,
          child: Center(
            child: ListTile(
              leading: CircleAvatar(
                backgroundColor: color.withOpacity(0.15),
                child: Icon(icon, color: color, size: 22),
              ),
              title: Text(title,
                  style: const TextStyle(
                      color: Colors.black87,
                      fontWeight: FontWeight.bold,
                      fontSize: 14)),
              subtitle: Text(subtitle,
                  style: const TextStyle(
                      color: Colors.grey,
                      fontSize: 12)),
            ),
          ),
        ),
      ),
    );
  }

  // ── SCENES (từ SmartHomePageUI) ──────────────────────────────
  Widget _buildScenes(AC ac) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 20),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text('Scenes',
              style: TextStyle(
                  color: Colors.black87,
                  fontSize: 17,
                  fontWeight: FontWeight.bold)),
          const SizedBox(height: 12),
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: Row(
              children: [
                _buildSceneCard(
                  Icons.home_work_rounded,
                  'Về nhà',
                  () {
                    // Bật tất cả đèn + mở khoá
                    for (final d in _lights) {
                      _toggleLight(d['room'] as String, true);
                    }
                    _toggleDoor(false);
                  },
                ),
                const SizedBox(width: 12),
                _buildSceneCard(
                  Icons.nightlight_round,
                  'Đi ngủ',
                  () {
                    // Tắt tất cả đèn + khoá cửa
                    for (final d in _lights) {
                      _toggleLight(d['room'] as String, false);
                    }
                    _toggleDoor(true);
                  },
                ),
                const SizedBox(width: 12),
                _buildSceneCard(
                  Icons.home_rounded,
                  'Ở nhà',
                  () {
                    _toggleDoor(true);
                  },
                ),
                const SizedBox(width: 12),
                _buildSceneCard(
                  Icons.wb_sunny_rounded,
                  'Buổi sáng',
                  () {
                    for (final d in _lights) {
                      _toggleLight(d['room'] as String, true);
                    }
                  },
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildSceneCard(
      IconData icon, String title, VoidCallback onTap) {
    return GestureDetector(
      onTap: onTap,
      child: Card(
        elevation: 2,
        shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(14)),
        child: SizedBox(
          height: 56,
          width: 150,
          child: Center(
            child: ListTile(
              leading: Icon(icon, color: _kSecondary, size: 22),
              title: Text(title,
                  style: const TextStyle(
                      color: Colors.black87,
                      fontWeight: FontWeight.bold,
                      fontSize: 13)),
            ),
          ),
        ),
      ),
    );
  }

  // ── HELPERS ──────────────────────────────────────────────────
  String _roomLabel(String key) {
    const map = {
      'living_room': 'Phòng khách',
      'bedroom':     'Phòng ngủ',
      'kitchen':     'Nhà bếp',
      'bathroom':    'Nhà vệ sinh',
      'bedroom2':    'Phòng ngủ 2',
      'garage':      'Nhà xe',
    };
    return map[key] ?? key;
  }
}

// ── FACE BOX PAINTER ─────────────────────────────────────────
class _FaceBoxPainter extends CustomPainter {
  final Map<String, dynamic> bbox;
  _FaceBoxPainter(this.bbox);

  @override
  void paint(Canvas canvas, Size size) {
    final x = (bbox['x'] as num).toDouble() * size.width;
    final y = (bbox['y'] as num).toDouble() * size.height;
    final w = (bbox['w'] as num).toDouble() * size.width;
    final h = (bbox['h'] as num).toDouble() * size.height;

    final paint = Paint()
      ..color = const Color(0xFF00FF88)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2.5;

    final cLen = w * 0.25;
    canvas.drawLine(Offset(x, y), Offset(x + cLen, y), paint);
    canvas.drawLine(Offset(x, y), Offset(x, y + cLen), paint);
    canvas.drawLine(Offset(x + w, y), Offset(x + w - cLen, y), paint);
    canvas.drawLine(Offset(x + w, y), Offset(x + w, y + cLen), paint);
    canvas.drawLine(Offset(x, y + h), Offset(x + cLen, y + h), paint);
    canvas.drawLine(Offset(x, y + h), Offset(x, y + h - cLen), paint);
    canvas.drawLine(Offset(x + w, y + h), Offset(x + w - cLen, y + h), paint);
    canvas.drawLine(Offset(x + w, y + h), Offset(x + w, y + h - cLen), paint);
  }

  @override
  bool shouldRepaint(_FaceBoxPainter old) => old.bbox != bbox;
}
