import 'dart:async';
import 'package:flutter/widgets.dart';
import 'package:flutter_background_service/flutter_background_service.dart';
import 'package:flutter_background_service_android/flutter_background_service_android.dart';
import 'package:flutter_tts/flutter_tts.dart';
import 'package:battery_plus/battery_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:intl/intl.dart';

Future<void> initializeService() async {
  final service = FlutterBackgroundService();

  await service.configure(
    androidConfiguration: AndroidConfiguration(
      onStart: onStart,
      autoStart: false,
      isForegroundMode: true,
      foregroundServiceNotificationId: 4517,
      notificationChannelId: 'announcer_plus_bg',
      initialNotificationTitle: 'Announcer+',
      initialNotificationContent: 'Running in background',
    ),
    iosConfiguration: IosConfiguration(),
  );

  try {
    final running = await service.isRunning();
    if (running != true) {
      await service.startService();
    }
  } catch (_) {}
}

bool _isSilentNow(TimeOfDay start, TimeOfDay end) {
  final now = TimeOfDay.fromDateTime(DateTime.now());
  final spansMidnight =
      start.hour > end.hour ||
      (start.hour == end.hour && start.minute > end.minute);
  final afterStart =
      now.hour > start.hour ||
      (now.hour == start.hour && now.minute >= start.minute);
  final beforeEnd =
      now.hour < end.hour || (now.hour == end.hour && now.minute <= end.minute);
  return spansMidnight ? (afterStart || beforeEnd) : (afterStart && beforeEnd);
}

@pragma('vm:entry-point')
void onStart(ServiceInstance service) async {
  // Ensure plugins are registered in background isolate
  try {
    WidgetsFlutterBinding.ensureInitialized();
  } catch (_) {}
  if (service is AndroidServiceInstance) {
    try {
      service.setAsForegroundService();
    } catch (_) {}
    service.setForegroundNotificationInfo(
      title: 'Announcer+',
      content: 'Listening for time, battery, and calls',
    );
  }

  final tts = FlutterTts();
  final battery = Battery();

  try {
    await tts.awaitSpeakCompletion(true);
    await tts.setLanguage('en-US');
    await tts.setSpeechRate(0.45);
  } catch (_) {}

  final prefs = await SharedPreferences.getInstance();

  Timer? timeTimer;
  StreamSubscription? batterySub;
  bool speaking = false;

  Future<void> safeSpeak(String text) async {
    if (speaking) return;
    speaking = true;
    try {
      await tts.speak(text);
    } catch (_) {
    } finally {
      speaking = false;
    }
  }

  Future<void> setup() async {
    final announceTime = prefs.getBool('announceTime') ?? true;
    final announceBattery = prefs.getBool('announceBattery') ?? true;
    final announceCharger = prefs.getBool('announceCharger') ?? true;
    final timeIntervalMinutes = prefs.getInt('timeIntervalMinutes') ?? 15;
    final batteryStep = prefs.getInt('batteryStep') ?? 10;
    final sHour = prefs.getInt('silenceStartHour') ?? 22;
    final sMin = prefs.getInt('silenceStartMinute') ?? 0;
    final eHour = prefs.getInt('silenceEndHour') ?? 4;
    final eMin = prefs.getInt('silenceEndMinute') ?? 0;

    TimeOfDay silenceStart = TimeOfDay(hour: sHour, minute: sMin);
    TimeOfDay silenceEnd = TimeOfDay(hour: eHour, minute: eMin);

    timeTimer?.cancel();
    if (announceTime) {
      timeTimer = Timer.periodic(Duration(minutes: timeIntervalMinutes), (
        _,
      ) async {
        try {
          if (_isSilentNow(silenceStart, silenceEnd)) return;
          final now = DateTime.now();
          final formatted = DateFormat('h:mm a').format(now);
          await safeSpeak('Time is $formatted');
        } catch (_) {}
      });
    }

    batterySub?.cancel();
    if (announceBattery || announceCharger) {
      int lastBucket = -1;
      batterySub = battery.onBatteryStateChanged.listen((state) async {
        try {
          if (_isSilentNow(silenceStart, silenceEnd)) return;
          final level = await battery.batteryLevel;
          if (announceCharger) {
            if (state == BatteryState.charging) {
              await safeSpeak('Charger connected. Battery $level percent');
            } else if (state == BatteryState.discharging) {
              await safeSpeak('Charger disconnected. Battery $level percent');
            }
          }
          if (announceBattery) {
            final bucket = (level / (batteryStep <= 0 ? 10 : batteryStep))
                .floor();
            if (bucket != lastBucket) {
              lastBucket = bucket;
              await safeSpeak('Battery $level percent');
            }
          }
        } catch (_) {}
      });
    }
  }

  // Small delay to allow engine/plugins to fully initialize
  await Future.delayed(const Duration(seconds: 2));
  await setup();

  service.on('reload_settings').listen((event) async {
    await setup();
  });

  service.on('stop_service').listen((event) {
    timeTimer?.cancel();
    batterySub?.cancel();
    service.stopSelf();
  });
}

class TimeOfDay {
  final int hour;
  final int minute;
  const TimeOfDay({required this.hour, required this.minute});

  String format([dynamic _]) {
    final dt = DateTime(0, 1, 1, hour, minute);
    return DateFormat('h:mm a').format(dt);
  }

  static TimeOfDay fromDateTime(DateTime dt) =>
      TimeOfDay(hour: dt.hour, minute: dt.minute);
}
