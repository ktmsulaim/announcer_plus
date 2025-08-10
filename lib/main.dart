import 'dart:async';
import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:intl/intl.dart';
import 'package:flutter_tts/flutter_tts.dart';
import 'package:battery_plus/battery_plus.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:phone_state/phone_state.dart';
import 'service.dart' as bg;
import 'package:flutter_background_service/flutter_background_service.dart';

void main() {
  runApp(const MyApp());
}

class MyApp extends StatelessWidget {
  const MyApp({super.key});

  // This widget is the root of your application.
  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      debugShowCheckedModeBanner: false,
      debugShowMaterialGrid: false,
      title: 'Announcer+',
      theme: ThemeData(
        colorScheme: ColorScheme.fromSeed(seedColor: const Color(0xFF6C63FF)),
        useMaterial3: true,
        cardTheme: CardThemeData(
          elevation: 0,
          color: Colors.white,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(16),
            side: BorderSide(color: Colors.black.withOpacity(0.05)),
          ),
        ),
      ),
      home: const HomeShell(),
    );
  }
}

class HomeShell extends StatefulWidget {
  const HomeShell({super.key});
  @override
  State<HomeShell> createState() => _HomeShellState();
}

class _HomeShellState extends State<HomeShell> {
  int _index = 0;
  final _pages = const [DashboardPage(), AboutPage()];

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: IndexedStack(index: _index, children: _pages),
      bottomNavigationBar: NavigationBar(
        selectedIndex: _index,
        onDestinationSelected: (i) => setState(() => _index = i),
        destinations: const [
          NavigationDestination(
            icon: Icon(Icons.dashboard_outlined),
            selectedIcon: Icon(Icons.dashboard),
            label: 'Dashboard',
          ),
          NavigationDestination(
            icon: Icon(Icons.info_outline),
            selectedIcon: Icon(Icons.info),
            label: 'About',
          ),
        ],
      ),
    );
  }
}

class DashboardPage extends StatefulWidget {
  const DashboardPage({super.key});

  @override
  State<DashboardPage> createState() => _DashboardPageState();
}

class _DashboardPageState extends State<DashboardPage> {
  final FlutterTts _tts = FlutterTts();
  final Battery _battery = Battery();
  StreamSubscription? _callSub;
  Timer? _timeTimer;
  Timer? _batteryTimer;

  bool _announceTime = true;
  bool _announceBattery = true;
  bool _announceCharger = true;
  bool _announceCaller = false;

  int _timeIntervalMinutes = 15;
  int _batteryStep = 10;
  TimeOfDay _silenceStart = const TimeOfDay(hour: 22, minute: 0);
  TimeOfDay _silenceEnd = const TimeOfDay(hour: 4, minute: 0);

  int _lastAnnouncedBatteryBucket = -1;

  @override
  void initState() {
    super.initState();
    _init();
  }

  Future<void> _init() async {
    await _loadPrefs();
    await _requestPermissions();
    try {
      await bg.initializeService();
    } catch (_) {}
    await _configureTts();
    _startOrStopTimers();
    _listenBattery();
    _listenCalls();
  }

  Future<void> _loadPrefs() async {
    final prefs = await SharedPreferences.getInstance();
    setState(() {
      _announceTime = prefs.getBool('announceTime') ?? true;
      _announceBattery = prefs.getBool('announceBattery') ?? true;
      _announceCharger = prefs.getBool('announceCharger') ?? true;
      _announceCaller = prefs.getBool('announceCaller') ?? false;
      _timeIntervalMinutes = prefs.getInt('timeIntervalMinutes') ?? 15;
      _batteryStep = prefs.getInt('batteryStep') ?? 10;
      final sHour = prefs.getInt('silenceStartHour') ?? 22;
      final sMin = prefs.getInt('silenceStartMinute') ?? 0;
      final eHour = prefs.getInt('silenceEndHour') ?? 4;
      final eMin = prefs.getInt('silenceEndMinute') ?? 0;
      _silenceStart = TimeOfDay(hour: sHour, minute: sMin);
      _silenceEnd = TimeOfDay(hour: eHour, minute: eMin);
    });
  }

  Future<void> _savePrefs() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool('announceTime', _announceTime);
    await prefs.setBool('announceBattery', _announceBattery);
    await prefs.setBool('announceCharger', _announceCharger);
    await prefs.setBool('announceCaller', _announceCaller);
    await prefs.setInt('timeIntervalMinutes', _timeIntervalMinutes);
    await prefs.setInt('batteryStep', _batteryStep);
    await prefs.setInt('silenceStartHour', _silenceStart.hour);
    await prefs.setInt('silenceStartMinute', _silenceStart.minute);
    await prefs.setInt('silenceEndHour', _silenceEnd.hour);
    await prefs.setInt('silenceEndMinute', _silenceEnd.minute);
    // Notify background service safely
    try {
      FlutterBackgroundService().invoke('reload_settings');
    } catch (_) {}
  }

  Future<void> _requestPermissions() async {
    try {
      await [
        Permission.notification,
        Permission.phone,
        Permission.contacts,
      ].request();
    } catch (_) {}
  }

  Future<void> _configureTts() async {
    _tts.awaitSpeakCompletion(true);
    try {
      await _tts.setEngine('com.google.android.tts');
    } catch (_) {}
    await _tts.setLanguage('en-US');
    await _tts.setSpeechRate(0.45);
    await _tts.setVolume(1.0);
    await _tts.setPitch(1.0);

    // Try to select a male voice if available
    try {
      final voices = await _tts.getVoices;
      if (voices is List) {
        final maps = voices.whereType<Map>();
        Iterable<Map> en = maps.where(
          (v) => (v['locale']?.toString().toLowerCase() ?? '').startsWith('en'),
        );
        Map? male = en.firstWhere(
          (v) => (v['name']?.toString().toLowerCase() ?? '').contains('male'),
          orElse: () =>
              en.isNotEmpty ? en.first : (maps.isNotEmpty ? maps.first : {}),
        );
        if (male.isNotEmpty) {
          await _tts.setVoice({
            'name': male['name'].toString(),
            'locale': male['locale'].toString(),
          });
        }
      }
    } catch (_) {}
  }

  Future<void> _speak(String message) async {
    try {
      await _tts.speak(message);
    } catch (_) {}
  }

  bool _isSilentNow() {
    final now = TimeOfDay.fromDateTime(DateTime.now());
    bool spansMidnight =
        _silenceStart.hour > _silenceEnd.hour ||
        (_silenceStart.hour == _silenceEnd.hour &&
            _silenceStart.minute > _silenceEnd.minute);
    bool afterStart =
        now.hour > _silenceStart.hour ||
        (now.hour == _silenceStart.hour && now.minute >= _silenceStart.minute);
    bool beforeEnd =
        now.hour < _silenceEnd.hour ||
        (now.hour == _silenceEnd.hour && now.minute <= _silenceEnd.minute);
    if (spansMidnight) {
      return afterStart || beforeEnd;
    } else {
      return afterStart && beforeEnd;
    }
  }

  void _startOrStopTimers() {
    _timeTimer?.cancel();
    if (_announceTime) {
      _timeTimer = Timer.periodic(Duration(minutes: _timeIntervalMinutes), (
        _,
      ) async {
        if (!mounted || _isSilentNow()) return;
        final now = DateTime.now();
        final formatted = DateFormat('h:mm a').format(now);
        await _speak('Time is $formatted');
      });
    }
    // Poll battery level periodically to announce thresholds reliably
    _batteryTimer?.cancel();
    if (_announceBattery) {
      _batteryTimer = Timer.periodic(const Duration(minutes: 2), (_) async {
        if (!mounted || _isSilentNow() || !_announceBattery) return;
        final level = await _battery.batteryLevel;
        final bucket = (level / _batteryStep).floor();
        if (bucket != _lastAnnouncedBatteryBucket) {
          _lastAnnouncedBatteryBucket = bucket;
          await _speak('Battery $level percent');
        }
      });
    }
  }

  void _listenBattery() {
    // Charger connect/disconnect announcements
    try {
      _battery.onBatteryStateChanged.listen((BatteryState state) async {
        if (!mounted || _isSilentNow() || !_announceCharger) return;
        try {
          final level = await _battery.batteryLevel;
          if (state == BatteryState.charging) {
            await _speak('Charger connected. Battery $level percent');
          } else if (state == BatteryState.discharging) {
            await _speak('Charger disconnected. Battery $level percent');
          }
        } catch (_) {}
      });
    } catch (_) {}
  }

  void _listenCalls() async {
    if (!_announceCaller) return;
    _callSub?.cancel();
    try {
      final status = await Permission.phone.status;
      if (!status.isGranted) return;
      _callSub = PhoneState.stream.listen((event) async {
        if (!mounted || _isSilentNow() || !_announceCaller) return;
        final s = event.status;
        if (s == PhoneStateStatus.CALL_INCOMING ||
            s == PhoneStateStatus.CALL_STARTED) {
          await _speak('Incoming call');
        }
      });
    } catch (_) {}
  }

  @override
  void dispose() {
    _timeTimer?.cancel();
    _batteryTimer?.cancel();
    _callSub?.cancel();
    super.dispose();
  }

  Future<void> _pickTimeInterval() async {
    final controller = TextEditingController(
      text: _timeIntervalMinutes.toString(),
    );
    final value = await showDialog<int>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Time announce interval (minutes)'),
        content: TextField(
          controller: controller,
          keyboardType: TextInputType.number,
          decoration: const InputDecoration(suffixText: 'min'),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(
              ctx,
              int.tryParse(controller.text) ?? _timeIntervalMinutes,
            ),
            child: const Text('Save'),
          ),
        ],
      ),
    );
    if (value != null && value > 0) {
      setState(() {
        _timeIntervalMinutes = value;
      });
      await _savePrefs();
      _startOrStopTimers();
    }
  }

  Future<void> _pickBatteryStep() async {
    final controller = TextEditingController(text: _batteryStep.toString());
    final value = await showDialog<int>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Announce every N%'),
        content: TextField(
          controller: controller,
          keyboardType: TextInputType.number,
          decoration: const InputDecoration(suffixText: '%'),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(
              ctx,
              int.tryParse(controller.text) ?? _batteryStep,
            ),
            child: const Text('Save'),
          ),
        ],
      ),
    );
    if (value != null && value > 0) {
      setState(() {
        _batteryStep = value;
      });
      await _savePrefs();
      _startOrStopTimers();
    }
  }

  Future<void> _pickSilence(bool start) async {
    final initial = start ? _silenceStart : _silenceEnd;
    final picked = await showTimePicker(context: context, initialTime: initial);
    if (picked != null) {
      if (!mounted) return;
      setState(() {
        if (start) {
          _silenceStart = picked;
        } else {
          _silenceEnd = picked;
        }
      });
      await _savePrefs();
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Announcer+')),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          _HeroHeader(tts: _tts),
          const SizedBox(height: 16),
          _FeatureGrid(
            announceTime: _announceTime,
            onToggleTime: (v) async {
              setState(() => _announceTime = v);
              await _savePrefs();
              _startOrStopTimers();
            },
            timeSubtitle: 'Every $_timeIntervalMinutes minutes',
            onEditTime: _pickTimeInterval,

            announceBattery: _announceBattery,
            onToggleBattery: (v) async {
              setState(() => _announceBattery = v);
              await _savePrefs();
              _startOrStopTimers();
            },
            batterySubtitle: 'Every $_batteryStep%',
            onEditBattery: _pickBatteryStep,

            announceCharger: _announceCharger,
            onToggleCharger: (v) async {
              setState(() => _announceCharger = v);
              await _savePrefs();
            },

            announceCaller: _announceCaller,
            onToggleCaller: (v) async {
              setState(() => _announceCaller = v);
              await _savePrefs();
              _listenCalls();
            },
          ),
          const SizedBox(height: 8),
          Card(
            child: ListTile(
              title: const Text('Silence Time'),
              subtitle: Text(
                'From ${_silenceStart.format(context)} to ${_silenceEnd.format(context)}',
              ),
              trailing: Wrap(
                spacing: 8,
                children: [
                  FilledButton.tonal(
                    onPressed: () => _pickSilence(true),
                    child: const Text('Start'),
                  ),
                  FilledButton.tonal(
                    onPressed: () => _pickSilence(false),
                    child: const Text('End'),
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 16),
          Text('Tips', style: Theme.of(context).textTheme.titleMedium),
          const SizedBox(height: 8),
          const Text(
            'Ensure Announcer+ is excluded from battery optimizations to keep announcements running in background.',
          ),
        ],
      ),
    );
  }
}

class AboutPage extends StatelessWidget {
  const AboutPage({super.key});

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('About')),
      body: SingleChildScrollView(
        padding: const EdgeInsets.all(16.0),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text(
              'Announcer+',
              style: TextStyle(fontSize: 28, fontWeight: FontWeight.bold),
            ),
            const SizedBox(height: 24),

            // About App Card
            Card(
              child: Padding(
                padding: const EdgeInsets.all(20.0),
                child: Row(
                  children: [
                    CircleAvatar(
                      radius: 24,
                      backgroundColor: Theme.of(context).colorScheme.primary,
                      child: const Icon(
                        Icons.info_outline,
                        color: Colors.white,
                        size: 28,
                      ),
                    ),
                    const SizedBox(width: 16),
                    const Expanded(
                      child: Text(
                        'This application is exclusively designed and developed for visually impaired users as requested by honorable Muhammed Musliyar Elampara.',
                        style: TextStyle(fontSize: 16, height: 1.4),
                      ),
                    ),
                  ],
                ),
              ),
            ),

            const SizedBox(height: 20),

            // Developer Card
            Card(
              child: Padding(
                padding: const EdgeInsets.all(20.0),
                child: Row(
                  children: [
                    CircleAvatar(
                      radius: 24,
                      backgroundColor: Theme.of(context).colorScheme.secondary,
                      child: const Icon(
                        Icons.person,
                        color: Colors.white,
                        size: 28,
                      ),
                    ),
                    const SizedBox(width: 16),
                    const Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            'Developed by',
                            style: TextStyle(fontSize: 14, color: Colors.grey),
                          ),
                          SizedBox(height: 4),
                          Text(
                            'K T MOHAMMED SULAIM',
                            style: TextStyle(
                              fontSize: 18,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ),

            const SizedBox(height: 20),

            // Special Thanks Card
            Card(
              child: Padding(
                padding: const EdgeInsets.all(20.0),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        CircleAvatar(
                          radius: 24,
                          backgroundColor: Theme.of(
                            context,
                          ).colorScheme.tertiary,
                          child: const Icon(
                            Icons.favorite,
                            color: Colors.white,
                            size: 28,
                          ),
                        ),
                        const SizedBox(width: 16),
                        const Text(
                          'Special Thanks',
                          style: TextStyle(
                            fontSize: 20,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 16),
                    const Padding(
                      padding: EdgeInsets.only(left: 64.0),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            'Abdul Razak K P',
                            style: TextStyle(
                              fontSize: 16,
                              fontWeight: FontWeight.w500,
                            ),
                          ),
                          SizedBox(height: 8),
                          Text(
                            'Fathima Naja N P',
                            style: TextStyle(
                              fontSize: 16,
                              fontWeight: FontWeight.w500,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _HeroHeader extends StatelessWidget {
  final FlutterTts tts;
  const _HeroHeader({required this.tts});

  @override
  Widget build(BuildContext context) {
    return Container(
      decoration: BoxDecoration(
        gradient: LinearGradient(
          colors: [
            Theme.of(context).colorScheme.primaryContainer,
            Theme.of(context).colorScheme.secondaryContainer,
          ],
        ),
        borderRadius: BorderRadius.circular(16),
      ),
      padding: const EdgeInsets.all(20),
      child: Row(
        children: [
          CircleAvatar(
            radius: 28,
            backgroundColor: Theme.of(context).colorScheme.primary,
            child: const Icon(Icons.volume_up, color: Colors.white),
          ),
          const SizedBox(width: 16),
          const Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Welcome to Announcer+',
                  style: TextStyle(fontSize: 18, fontWeight: FontWeight.w600),
                ),
                SizedBox(height: 4),
                Text('Voice announcements for time, battery, calls'),
              ],
            ),
          ),
          FilledButton.tonal(
            onPressed: () => tts.speak('Hello from Announcer Plus'),
            child: const Text('Test Voice'),
          ),
        ],
      ),
    );
  }
}

class _FeatureGrid extends StatelessWidget {
  final bool announceTime;
  final ValueChanged<bool> onToggleTime;
  final String timeSubtitle;
  final VoidCallback onEditTime;

  final bool announceBattery;
  final ValueChanged<bool> onToggleBattery;
  final String batterySubtitle;
  final VoidCallback onEditBattery;

  final bool announceCharger;
  final ValueChanged<bool> onToggleCharger;

  final bool announceCaller;
  final ValueChanged<bool> onToggleCaller;

  const _FeatureGrid({
    required this.announceTime,
    required this.onToggleTime,
    required this.timeSubtitle,
    required this.onEditTime,
    required this.announceBattery,
    required this.onToggleBattery,
    required this.batterySubtitle,
    required this.onEditBattery,
    required this.announceCharger,
    required this.onToggleCharger,
    required this.announceCaller,
    required this.onToggleCaller,
  });

  @override
  Widget build(BuildContext context) {
    final tiles = <Widget>[
      _Tile(
        color: const Color(0xFFFF6B6B),
        icon: Icons.schedule,
        title: 'Announce Time',
        subtitle: timeSubtitle,
        value: announceTime,
        onChanged: onToggleTime,
        trailing: IconButton(
          icon: const Icon(Icons.tune),
          onPressed: onEditTime,
        ),
      ),
      _Tile(
        color: const Color(0xFF4ECDC4),
        icon: Icons.battery_full,
        title: 'Announce Battery',
        subtitle: batterySubtitle,
        value: announceBattery,
        onChanged: onToggleBattery,
        trailing: IconButton(
          icon: const Icon(Icons.tune),
          onPressed: onEditBattery,
        ),
      ),
      _Tile(
        color: const Color(0xFF7B68EE),
        icon: Icons.power,
        title: 'Charge Announcer',
        subtitle: 'Charger connect/disconnect',
        value: announceCharger,
        onChanged: onToggleCharger,
      ),
      _Tile(
        color: const Color(0xFFFFA07A),
        icon: Icons.call,
        title: 'Caller Announcer',
        subtitle: 'Speak caller name/number',
        value: announceCaller,
        onChanged: onToggleCaller,
      ),
    ];
    return GridView.count(
      crossAxisCount: 2,
      shrinkWrap: true,
      physics: const NeverScrollableScrollPhysics(),
      mainAxisSpacing: 14,
      crossAxisSpacing: 14,
      childAspectRatio: 0.9,
      children: tiles,
    );
  }
}

class _Tile extends StatelessWidget {
  final Color color;
  final IconData icon;
  final String title;
  final String subtitle;
  final bool value;
  final ValueChanged<bool> onChanged;
  final Widget? trailing;

  const _Tile({
    required this.color,
    required this.icon,
    required this.title,
    required this.subtitle,
    required this.value,
    required this.onChanged,
    this.trailing,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      decoration: BoxDecoration(
        color: color.withOpacity(0.15),
        borderRadius: BorderRadius.circular(20),
      ),
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                decoration: BoxDecoration(color: color, shape: BoxShape.circle),
                padding: const EdgeInsets.all(10),
                child: Icon(icon, color: Colors.white),
              ),
              const Spacer(),
              Switch(value: value, onChanged: onChanged),
            ],
          ),
          const SizedBox(height: 12),
          Text(title, style: const TextStyle(fontWeight: FontWeight.w700)),
          const SizedBox(height: 6),
          Text(
            subtitle,
            style: TextStyle(color: Colors.black.withOpacity(0.6)),
          ),
          if (trailing != null)
            Align(alignment: Alignment.bottomRight, child: trailing!),
        ],
      ),
    );
  }
}
