import 'package:flutter/material.dart';
import 'dart:convert';
import 'package:http/http.dart' as http;
import 'package:intl/intl.dart';
import 'package:ihsan_app_final/screens/moreoptionsScreen.dart';
import 'package:ihsan_app_final/screens/dailyActivities.dart';
import 'package:table_calendar/table_calendar.dart';
import 'package:ihsan_app_final/sharedWidgets.dart';
import 'package:shared_preferences/shared_preferences.dart';

class CalendarScreen extends StatefulWidget {
  const CalendarScreen({super.key});

  @override
  _CalendarScreenState createState() => _CalendarScreenState();
}

class DailyActivity {
  final DateTime date;
  final Map<String, bool> prayers;
  bool isFasting;
  int quranPagesRead;
  bool zikrCount;

  DailyActivity({
    required this.date,
    required this.prayers,
    this.isFasting = false,
    this.quranPagesRead = 0,
    this.zikrCount = false,
  });

  Map<String, dynamic> toMap() {
    return {
      'date': date.toIso8601String(),
      'prayers': prayers,
      'isFasting': isFasting,
      'quranPagesRead': quranPagesRead,
      'zikrCount': zikrCount,
    };
  }

  static DailyActivity fromMap(Map<String, dynamic> map) {
    return DailyActivity(
      date: DateTime.parse(map['date']),
      prayers: Map<String, bool>.from(map['prayers']),
      isFasting: map['isFasting'],
      quranPagesRead: map['quranPagesRead'],
      zikrCount: map['zikrCount'],
    );
  }
}

Map<DateTime, DailyActivity> dailyActivities = {};

Future<void> saveDailyActivitiesToSharedPreferences(
    SharedPreferences prefs) async {
  String serializedActivities = jsonEncode(dailyActivities.map((key, activity) {
    return MapEntry(key.toIso8601String(), jsonEncode(activity.toMap()));
  }));

  await prefs.setString('daily_activities', serializedActivities);
}

class _HijriDay {
  final String date; // dd-MM-yyyy, as Aladhan returns it
  final List<String> holidays;
  const _HijriDay(this.date, this.holidays);
}

class _CalendarScreenState extends State<CalendarScreen> {
  // Aladhan's default Hijri tables cover 1937 to 2077.
  static final DateTime _firstDay = DateTime(1938, 1, 1);
  static final DateTime _lastDay = DateTime(2076, 12, 31);
  static const List<String> _hijriMonths = [
    'Muh', 'Safar', 'Rabi I', 'Rabi II', 'Jum I', 'Jum II',
    'Rajab', 'Shaban', 'Ramadan', 'Shawwal', 'Qadah', 'Hijjah',
  ];

  // Unadjusted data, one entry per Gregorian month: "2027-3" -> day -> data.
  // Static, so reopening the screen is instant.
  static final Map<String, Map<int, _HijriDay>> _months = {};
  final Map<String, Future<void>> _inFlight = {};
  final Set<String> _failed = {};
  SharedPreferences? _prefs; // null until saved activities have loaded
  DateTime _focusedDay = DateTime.now();

  // ── Hijri calendar adjustment ────────────────────────────────────────────
  // -2 to +2 days, applied on the device, so changing it is instant.
  int _hijriAdjustment = 0;
  static const String _kAdjustmentKey = 'hijri_adjustment';

  @override
  void initState() {
    super.initState();
    _initializeData();
  }

  Future<void> _initializeData() async {
    final prefs = await SharedPreferences.getInstance();
    _hijriAdjustment = prefs.getInt(_kAdjustmentKey) ?? 0;
    await loadDailyActivitiesFromSharedPreferences(prefs);
    if (!mounted) return;
    setState(() => _prefs = prefs);
    await _loadAround(_focusedDay);
    // Quietly save the next 12 months for offline use.
    final now = DateTime.now();
    for (int i = 2; i <= 12 && mounted; i++) {
      await _loadMonth(DateTime(now.year, now.month + i));
    }
  }

  Future<void> loadDailyActivitiesFromSharedPreferences(
      SharedPreferences prefs) async {
    final String? serialized = prefs.getString('daily_activities');
    if (serialized == null) return;
    final Map<String, dynamic> activities = jsonDecode(serialized);
    activities.forEach((key, value) {
      dailyActivities[DateTime.parse(key)] =
          DailyActivity.fromMap(jsonDecode(value));
    });
  }

  String _key(DateTime d) => '${d.year}-${d.month}';

  Future<void> _loadAround(DateTime month) async {
    await _loadMonth(month); // visible month first
    await Future.wait([
      _loadMonth(DateTime(month.year, month.month - 1)),
      _loadMonth(DateTime(month.year, month.month + 1)),
    ]);
  }

  Future<void> _loadMonth(DateTime month) {
    final key = _key(month);
    if (_prefs == null || _months.containsKey(key)) return Future.value();
    return _inFlight[key] ??=
        _fetchMonth(month).whenComplete(() => _inFlight.remove(key));
  }

  Future<void> _fetchMonth(DateTime month) async {
    final key = _key(month);
    final cacheKey = 'hijri_v2_$key';
    if (mounted) setState(() => _failed.remove(key));

    try {
      final cached = _prefs!.getString(cacheKey);
      if (cached != null) {
        final Map<String, dynamic> map = jsonDecode(cached);
        _months[key] = map.map((day, v) => MapEntry(int.parse(day),
            _HijriDay(v[0] as String, List<String>.from(v[1]))));
      } else {
        final response = await http
            .get(Uri.parse('https://api.aladhan.com/v1/gToHCalendar/'
                '${month.month}/${month.year}'))
            .timeout(const Duration(seconds: 10));
        if (response.statusCode != 200) {
          throw Exception('HTTP ${response.statusCode}');
        }
        final Map<int, _HijriDay> days = {};
        for (final item in jsonDecode(response.body)['data']) {
          final int day =
              int.parse(item['gregorian']['date'].substring(0, 2));
          final holidays =
              List<String>.from(item['hijri']['holidays'] ?? const [])
                  .where((h) =>
                      !h.toLowerCase().contains('urs') &&
                      !h.toLowerCase().contains('birth'))
                  .toList();
          days[day] = _HijriDay(item['hijri']['date'], holidays);
        }
        _months[key] = days;
        await _prefs!.setString(
            cacheKey,
            jsonEncode(days.map(
                (d, v) => MapEntry('$d', [v.date, v.holidays]))));
      }
    } catch (e) {
      debugPrint('Hijri load failed for $key: $e');
      _failed.add(key);
    }
    if (mounted) setState(() {});
  }

  // +1 means this day shows what would normally be tomorrow's Hijri date.
  _HijriDay? _dataFor(DateTime day) {
    final src = DateTime(day.year, day.month, day.day + _hijriAdjustment);
    return _months[_key(src)]?[src.day];
  }

  String _hijriLabel(DateTime day) {
    final data = _dataFor(day);
    if (data == null) return '';
    final parts = data.date.split('-');
    return '${int.parse(parts[0])} ${_hijriMonths[int.parse(parts[1]) - 1]}';
  }

  // The months whose data is needed to draw this one.
  List<DateTime> _neededFor(DateTime m) => [
        DateTime(m.year, m.month, 1 + _hijriAdjustment),
        DateTime(m.year, m.month, 15),
        DateTime(m.year, m.month + 1, _hijriAdjustment),
      ];

  void _goTo(DateTime day) {
    setState(() => _focusedDay = day);
    _loadAround(day);
  }

  // ── Jump to any month and year ───────────────────────────────────────────
  Future<void> _pickMonth() async {
    int year = _focusedDay.year;
    final picked = await showDialog<DateTime>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setS) => AlertDialog(
          title: DropdownButton<int>(
            value: year,
            isExpanded: true,
            menuMaxHeight: 300,
            items: [
              for (int y = _firstDay.year; y <= _lastDay.year; y++)
                DropdownMenuItem(value: y, child: Text('$y'))
            ],
            onChanged: (y) => setS(() => year = y!),
          ),
          content: Wrap(
            spacing: 8,
            runSpacing: 4,
            children: [
              for (int m = 1; m <= 12; m++)
                ActionChip(
                  label: Text(DateFormat.MMM().format(DateTime(year, m))),
                  onPressed: () => Navigator.pop(ctx, DateTime(year, m)),
                )
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, DateTime.now()),
              child: const Text('Go to today'),
            ),
          ],
        ),
      ),
    );
    if (picked != null && mounted) _goTo(picked);
  }

  // ── Calendar settings bottom sheet ───────────────────────────────────────
  Future<void> _openCalendarSettings() async {
    int tempAdj = _hijriAdjustment;

    const Color navy = Color.fromARGB(255, 10, 25, 60);
    const Color navyMid = Color.fromARGB(255, 18, 42, 95);
    const Color gold = Color.fromARGB(255, 212, 175, 95);
    const Color goldLight = Color.fromARGB(255, 252, 243, 210);
    const Color offWhite = Color.fromARGB(255, 247, 249, 255);
    const Color textDark = Color.fromARGB(255, 15, 30, 65);
    const Color textMid = Color.fromARGB(255, 90, 115, 160);
    const Color border = Color.fromARGB(255, 210, 220, 240);

    await showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setS) => Container(
          decoration: const BoxDecoration(
            color: offWhite,
            borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
          ),
          padding: EdgeInsets.only(
            bottom: MediaQuery.of(ctx).viewInsets.bottom + 24,
            left: 20,
            right: 20,
            top: 0,
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              // Handle
              Center(
                child: Container(
                  margin: const EdgeInsets.only(top: 10, bottom: 16),
                  width: 36,
                  height: 4,
                  decoration: BoxDecoration(
                    color: textMid.withOpacity(0.25),
                    borderRadius: BorderRadius.circular(2),
                  ),
                ),
              ),
              // Header
              Container(
                width: double.infinity,
                padding: const EdgeInsets.fromLTRB(16, 14, 16, 14),
                decoration: BoxDecoration(
                  color: navy,
                  borderRadius: BorderRadius.circular(14),
                  border: Border.all(color: gold.withOpacity(0.35), width: 1.5),
                ),
                child: Row(
                  children: [
                    Container(
                      padding: const EdgeInsets.all(8),
                      decoration: BoxDecoration(
                        color: gold.withOpacity(0.15),
                        borderRadius: BorderRadius.circular(9),
                      ),
                      child:
                          const Icon(Icons.tune_rounded, color: gold, size: 25),
                    ),
                    const SizedBox(width: 12),
                    const Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text('Calendar Settings',
                              style: TextStyle(
                                  color: gold,
                                  fontSize: 15,
                                  fontWeight: FontWeight.w700)),
                          SizedBox(height: 2),
                          Text('Adjust Hijri date display',
                              style: TextStyle(
                                  color: Colors.white54, fontSize: 11)),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 20),

              // ── Hijri Adjustment ──────────────────────────────────────
              Container(
                padding: const EdgeInsets.all(16),
                decoration: BoxDecoration(
                  color: Colors.white,
                  borderRadius: BorderRadius.circular(14),
                  border: Border.all(color: border, width: 1),
                  boxShadow: [
                    BoxShadow(
                      color: navy.withOpacity(0.06),
                      blurRadius: 8,
                      offset: const Offset(0, 2),
                    ),
                  ],
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Container(
                          padding: const EdgeInsets.all(7),
                          decoration: BoxDecoration(
                            color: goldLight,
                            borderRadius: BorderRadius.circular(8),
                          ),
                          child: const Icon(Icons.calendar_today_outlined,
                              size: 14, color: navy),
                        ),
                        const SizedBox(width: 10),
                        const Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text('Hijri Date Adjustment',
                                  style: TextStyle(
                                      fontSize: 13,
                                      fontWeight: FontWeight.w700,
                                      color: textDark)),
                              Text('Shift the displayed Hijri date by ±2 days',
                                  style:
                                      TextStyle(fontSize: 11, color: textMid)),
                            ],
                          ),
                        ),
                        // Current value badge
                        Container(
                          padding: const EdgeInsets.symmetric(
                              horizontal: 10, vertical: 5),
                          decoration: BoxDecoration(
                            color: tempAdj == 0
                                ? const Color.fromARGB(255, 220, 235, 255)
                                : goldLight,
                            borderRadius: BorderRadius.circular(8),
                            border: Border.all(
                              color: tempAdj == 0
                                  ? const Color.fromARGB(255, 80, 120, 200)
                                      .withOpacity(0.4)
                                  : gold.withOpacity(0.5),
                              width: 1,
                            ),
                          ),
                          child: Text(
                            tempAdj == 0
                                ? 'Default'
                                : tempAdj > 0
                                    ? '+$tempAdj day${tempAdj == 1 ? '' : 's'}'
                                    : '$tempAdj day${tempAdj == -1 ? '' : 's'}',
                            style: TextStyle(
                              fontSize: 11,
                              fontWeight: FontWeight.w700,
                              color: tempAdj == 0
                                  ? const Color.fromARGB(255, 40, 80, 180)
                                  : const Color.fromARGB(255, 140, 105, 30),
                            ),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 14),
                    // Slider
                    SliderTheme(
                      data: SliderTheme.of(ctx).copyWith(
                        activeTrackColor:
                            const Color.fromARGB(255, 212, 175, 95),
                        inactiveTrackColor:
                            const Color.fromARGB(255, 212, 175, 95)
                                .withOpacity(0.2),
                        thumbColor: navy,
                        overlayColor: gold.withOpacity(0.15),
                        valueIndicatorColor: navy,
                        valueIndicatorTextStyle:
                            const TextStyle(color: gold, fontSize: 13),
                        trackHeight: 3,
                        thumbShape:
                            const RoundSliderThumbShape(enabledThumbRadius: 10),
                      ),
                      child: Slider(
                        value: tempAdj.toDouble(),
                        min: -2,
                        max: 2,
                        divisions: 4,
                        label: tempAdj == 0
                            ? 'Default'
                            : tempAdj > 0
                                ? '+$tempAdj'
                                : '$tempAdj',
                        onChanged: (v) => setS(() => tempAdj = v.round()),
                      ),
                    ),
                    // Tick labels
                    Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 8),
                      child: Row(
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        children: ['-2', '-1', '0', '+1', '+2']
                            .map((l) => Text(l,
                                style: const TextStyle(
                                    fontSize: 10, color: textMid)))
                            .toList(),
                      ),
                    ),
                    const SizedBox(height: 10),
                    // Info box
                    Container(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 10, vertical: 8),
                      decoration: BoxDecoration(
                        color: const Color.fromARGB(255, 220, 240, 255),
                        borderRadius: BorderRadius.circular(9),
                        border: Border.all(
                            color: const Color.fromARGB(255, 100, 180, 240)
                                .withOpacity(0.4)),
                      ),
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          const Icon(Icons.info_outline_rounded,
                              size: 13,
                              color: Color.fromARGB(255, 30, 90, 160)),
                          const SizedBox(width: 7),
                          const Expanded(
                            child: Text(
                              'Hijri dates can differ by ±1–2 days depending on '
                              'moon sighting convention. Use this to match your '
                              'local Islamic authority.',
                              style: TextStyle(
                                  fontSize: 11,
                                  color: Color.fromARGB(255, 30, 90, 160),
                                  height: 1.4),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 20),

              // ── Action buttons ────────────────────────────────────────
              Row(
                children: [
                  Expanded(
                    child: OutlinedButton(
                      onPressed: () => Navigator.pop(ctx),
                      style: OutlinedButton.styleFrom(
                        side: BorderSide(color: border, width: 1.5),
                        shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(12)),
                        padding: const EdgeInsets.symmetric(vertical: 13),
                      ),
                      child: const Text('Cancel',
                          style: TextStyle(color: textMid, fontSize: 13)),
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    flex: 2,
                    child: ElevatedButton(
                      onPressed: () async {
                        Navigator.pop(ctx);
                        if (tempAdj == _hijriAdjustment) return;
                        final prefs = await SharedPreferences.getInstance();
                        await prefs.setInt(_kAdjustmentKey, tempAdj);
                        if (!mounted) return;
                        setState(() => _hijriAdjustment = tempAdj);
                        await _loadAround(_focusedDay);
                      },
                      style: ElevatedButton.styleFrom(
                        backgroundColor: navy,
                        foregroundColor: gold,
                        elevation: 0,
                        shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(12)),
                        padding: const EdgeInsets.symmetric(vertical: 13),
                      ),
                      child: const Text('Apply',
                          style: TextStyle(
                              fontSize: 13, fontWeight: FontWeight.w700)),
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    // ── Palette ────────────────────────────────────────────────────────
    const Color navy = Color.fromARGB(255, 10, 25, 60);
    const Color navyMid = Color.fromARGB(255, 18, 42, 95);
    const Color navyLight = Color.fromARGB(255, 28, 58, 120);
    const Color gold = Color.fromARGB(255, 212, 175, 95);
    const Color goldLight = Color.fromARGB(255, 252, 243, 210);
    const Color skyBlue = Color.fromARGB(255, 100, 180, 240);
    const Color skyLight = Color.fromARGB(255, 220, 240, 255);
    const Color mintGreen = Color.fromARGB(255, 72, 200, 155);
    const Color white = Color.fromARGB(255, 255, 255, 255);
    const Color offWhite = Color.fromARGB(255, 247, 249, 255);
    const Color textDark = Color.fromARGB(255, 15, 30, 65);
    const Color textMid = Color.fromARGB(255, 90, 115, 160);
    const Color border = Color.fromARGB(255, 210, 220, 240);

    final needed = _neededFor(_focusedDay);
    final bool failed = needed.any((m) => _failed.contains(_key(m)));
    final bool loading =
        !failed && needed.any((m) => !_months.containsKey(_key(m)));

    final int dayCount =
        DateTime(_focusedDay.year, _focusedDay.month + 1, 0).day;
    final filteredImportantDates = <Map<String, dynamic>>[
      for (int d = 1; d <= dayCount; d++)
        for (final name in _dataFor(
                    DateTime(_focusedDay.year, _focusedDay.month, d))
                ?.holidays ??
            const <String>[])
          {
            'date': DateTime(_focusedDay.year, _focusedDay.month, d),
            'event': name,
          }
    ];

    return Scaffold(
      backgroundColor: navy,
      appBar: buildAppBar(
          context, 'Calendar', const MoreOptionsScreen(), screenFrom),
      body: Column(
              children: [
                // ── HERO — calendar lives here ──────────────────────────
                Container(
                  decoration: BoxDecoration(
                    color: navy,
                    borderRadius: const BorderRadius.only(
                      bottomLeft: Radius.circular(26),
                      bottomRight: Radius.circular(26),
                    ),
                    border: Border(
                      bottom:
                          BorderSide(color: gold.withOpacity(0.45), width: 1.5),
                    ),
                  ),
                  padding: const EdgeInsets.fromLTRB(12, 8, 12, 18),
                  child: Column(
                    children: [
                      // Hint bar
                      Container(
                        width: double.infinity,
                        padding: const EdgeInsets.symmetric(
                            vertical: 7, horizontal: 14),
                        margin: const EdgeInsets.only(bottom: 10),
                        decoration: BoxDecoration(
                          color: navyMid,
                          borderRadius: BorderRadius.circular(10),
                          border: Border.all(
                              color: gold.withOpacity(0.28), width: 1),
                        ),
                        child: Row(
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: [
                            Icon(Icons.touch_app_outlined,
                                size: 16, color: gold.withOpacity(0.75)),
                            const SizedBox(width: 7),
                            const Expanded(
                              child: Text(
                                'Select a date to set or view your daily activities',
                                style: TextStyle(fontSize: 13, color: white),
                              ),
                            ),
                            const SizedBox(width: 8),
                            GestureDetector(
                              onTap: _openCalendarSettings,
                              child: Container(
                                padding: const EdgeInsets.all(6),
                                decoration: BoxDecoration(
                                  color: gold.withOpacity(0.15),
                                  borderRadius: BorderRadius.circular(8),
                                  border: Border.all(
                                      color: gold.withOpacity(0.3), width: 1),
                                ),
                                child: Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    Icon(Icons.tune_rounded,
                                        size: 13, color: gold.withOpacity(0.9)),
                                    if (_hijriAdjustment != 0) ...[
                                      const SizedBox(width: 4),
                                      Text(
                                        _hijriAdjustment > 0
                                            ? '+$_hijriAdjustment'
                                            : '$_hijriAdjustment',
                                        style: TextStyle(
                                            fontSize: 10,
                                            fontWeight: FontWeight.w700,
                                            color: gold.withOpacity(0.9)),
                                      ),
                                    ],
                                  ],
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),

                      // TableCalendar
                      TableCalendar(
                        focusedDay: _focusedDay,
                        firstDay: _firstDay,
                        lastDay: _lastDay,
                        onHeaderTapped: (_) => _pickMonth(),
                        calendarFormat: CalendarFormat.month,
                        availableCalendarFormats: const {
                          CalendarFormat.month: 'Month',
                        },
                        onPageChanged: _goTo,

                        onDaySelected: (selectedDay, focusedDay) async {
                          // Don't overwrite saved data before it has loaded.
                          if (_prefs == null) return;
                          DateTime normalizedDay = DateTime(selectedDay.year,
                              selectedDay.month, selectedDay.day);
                          DailyActivity? selectedActivity =
                              dailyActivities[normalizedDay];
                          if (selectedActivity == null) {
                            selectedActivity = DailyActivity(
                              date: normalizedDay,
                              prayers: {
                                'Fajr': false,
                                'Dhuhr': false,
                                'Asr': false,
                                'Maghrib': false,
                                'Isha': false,
                              },
                              isFasting: false,
                              quranPagesRead: 0,
                              zikrCount: false,
                            );
                            dailyActivities[normalizedDay] = selectedActivity;
                          }
                          await Navigator.push(
                            context,
                            MaterialPageRoute(
                              builder: (_) => dailyActivitiesScreen(
                                selectedDate: normalizedDay,
                                dailyActivity: selectedActivity,
                              ),
                            ),
                          );
                          if (mounted) setState(() {});
                        },

                        // ── Header ──────────────────────────────────────
                        headerStyle: HeaderStyle(
                          formatButtonVisible: false,
                          titleCentered: true,
                          titleTextStyle: const TextStyle(
                            color: gold,
                            fontSize: 16,
                            fontWeight: FontWeight.w700,
                            letterSpacing: 0.3,
                          ),
                          leftChevronIcon: Icon(
                            Icons.arrow_back_ios_rounded,
                            color: gold.withOpacity(0.85),
                            size: 15,
                          ),
                          rightChevronIcon: Icon(
                            Icons.arrow_forward_ios_rounded,
                            color: gold.withOpacity(0.85),
                            size: 15,
                          ),
                          headerPadding:
                              const EdgeInsets.symmetric(vertical: 8),
                          decoration: BoxDecoration(
                            color: navyMid,
                            borderRadius: BorderRadius.circular(12),
                            border: Border.all(
                                color: gold.withOpacity(0.3), width: 1),
                          ),
                        ),

                        // ── Days of week row ─────────────────────────────
                        daysOfWeekStyle: DaysOfWeekStyle(
                          weekdayStyle: TextStyle(
                            color: skyBlue.withOpacity(0.8),
                            fontSize: 12,
                            fontWeight: FontWeight.w600,
                          ),
                          weekendStyle: TextStyle(
                            color: gold.withOpacity(0.65),
                            fontSize: 12,
                            fontWeight: FontWeight.w600,
                          ),
                        ),

                        calendarStyle: const CalendarStyle(
                          outsideDaysVisible: false,
                          cellMargin: EdgeInsets.all(2),
                          // Defaults hidden behind calendarBuilders
                          todayDecoration:
                              BoxDecoration(color: Colors.transparent),
                          selectedDecoration:
                              BoxDecoration(color: Colors.transparent),
                        ),

                        // ── Day cells ────────────────────────────────────
                        calendarBuilders: CalendarBuilders(
                          defaultBuilder: (context, day, focusedDay) {
                            final norm = DateTime(day.year, day.month, day.day);
                            final String hijri = _hijriLabel(norm);
                            final DailyActivity? activity =
                                dailyActivities[norm];
                            final int done = activity != null
                                ? activity.prayers.values
                                    .where((v) => v == true)
                                    .length
                                : 0;

                            return _dayCell(
                              day: day.day,
                              hijri: hijri,
                              prayersDone: done,
                              hasFasted: activity?.isFasting ?? false,
                              bg: navyMid.withOpacity(0.75),
                              dayColor: white,
                              hijriColor: gold.withOpacity(0.6),
                              borderColor: done > 0
                                  ? mintGreen.withOpacity(0.3)
                                  : white.withOpacity(0.07),
                            );
                          },

                          // Today
                          todayBuilder: (context, day, focusedDay) {
                            final norm = DateTime(day.year, day.month, day.day);
                            final String hijri = _hijriLabel(norm);
                            final DailyActivity? activity =
                                dailyActivities[norm];
                            final int done = activity != null
                                ? activity.prayers.values
                                    .where((v) => v == true)
                                    .length
                                : 0;
                            return _dayCell(
                              day: day.day,
                              hijri: hijri,
                              prayersDone: done,
                              hasFasted: activity?.isFasting ?? false,
                              bg: navyLight,
                              dayColor: gold,
                              hijriColor: gold.withOpacity(0.7),
                              borderColor: gold,
                              borderWidth: 1.5,
                            );
                          },

                          // Selected
                          selectedBuilder: (context, day, focusedDay) {
                            final norm = DateTime(day.year, day.month, day.day);
                            final String hijri = _hijriLabel(norm);
                            final DailyActivity? activity =
                                dailyActivities[norm];
                            final int done = activity != null
                                ? activity.prayers.values
                                    .where((v) => v == true)
                                    .length
                                : 0;
                            return _dayCell(
                              day: day.day,
                              hijri: hijri,
                              prayersDone: done,
                              hasFasted: activity?.isFasting ?? false,
                              bg: gold,
                              dayColor: navy,
                              hijriColor: navy.withOpacity(0.6),
                              borderColor: Colors.transparent,
                            );
                          },
                        ),
                      ),
                      SizedBox(
                        height: 2,
                        child: loading
                            ? const LinearProgressIndicator(
                                color: gold,
                                backgroundColor: Colors.transparent)
                            : null,
                      ),
                      if (failed)
                        TextButton.icon(
                          onPressed: () => _loadAround(_focusedDay),
                          icon: const Icon(Icons.refresh, color: gold),
                          label: const Text(
                              "Couldn't load Hijri dates. Tap to retry",
                              style: TextStyle(color: gold)),
                        ),
                    ],
                  ),
                ),

                // ── ISLAMIC DATES LIST ──────────────────────────────────
                Expanded(
                  child: Container(
                    color: offWhite,
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        // Section header
                        Padding(
                          padding: const EdgeInsets.fromLTRB(16, 14, 16, 8),
                          child: Row(
                            children: [
                              const Icon(Icons.star_outline_rounded,
                                  size: 15, color: navy),
                              const SizedBox(width: 7),
                              Text(
                                'ISLAMIC DATES  ·  ${DateFormat('MMMM yyyy').format(_focusedDay).toUpperCase()}',
                                style: const TextStyle(
                                  fontSize: 10,
                                  letterSpacing: 1.3,
                                  fontWeight: FontWeight.w700,
                                  color: navy,
                                ),
                              ),
                              const Spacer(),
                              if (filteredImportantDates.isNotEmpty)
                                Container(
                                  padding: const EdgeInsets.symmetric(
                                      horizontal: 8, vertical: 3),
                                  decoration: BoxDecoration(
                                    color: goldLight,
                                    borderRadius: BorderRadius.circular(10),
                                    border: Border.all(
                                        color: gold.withOpacity(0.4), width: 1),
                                  ),
                                  child: Text(
                                    '${filteredImportantDates.length} event${filteredImportantDates.length == 1 ? '' : 's'}',
                                    style: const TextStyle(
                                      fontSize: 10,
                                      fontWeight: FontWeight.w600,
                                      color: Color.fromARGB(255, 140, 105, 30),
                                    ),
                                  ),
                                ),
                            ],
                          ),
                        ),

                        // List or empty state
                        Expanded(
                          child: loading
                              ? _skeletonList(border)
                              : failed && filteredImportantDates.isEmpty
                              ? const Center(
                                  child: Text('Events unavailable right now',
                                      style: TextStyle(color: textMid)))
                              : filteredImportantDates.isEmpty
                              ? Center(
                                  child: Column(
                                    mainAxisAlignment: MainAxisAlignment.center,
                                    children: [
                                      Icon(Icons.event_available_outlined,
                                          size: 44,
                                          color: textMid.withOpacity(0.35)),
                                      const SizedBox(height: 12),
                                      const Text(
                                        'No Islamic events this month',
                                        style: TextStyle(
                                          color: textMid,
                                          fontSize: 14,
                                          fontWeight: FontWeight.w500,
                                        ),
                                      ),
                                    ],
                                  ),
                                )
                              : ListView.separated(
                                  padding:
                                      const EdgeInsets.fromLTRB(14, 0, 14, 14),
                                  itemCount: filteredImportantDates.length,
                                  separatorBuilder: (_, __) =>
                                      const Divider(height: 1, color: border),
                                  itemBuilder: (context, index) {
                                    final event = filteredImportantDates[index];
                                    final DateTime eventDate = event['date'];
                                    final String eventName = event['event'];

                                    final bool isToday =
                                        eventDate.year == DateTime.now().year &&
                                            eventDate.month ==
                                                DateTime.now().month &&
                                            eventDate.day == DateTime.now().day;
                                    final bool isPast = eventDate.isBefore(
                                        DateTime(
                                            DateTime.now().year,
                                            DateTime.now().month,
                                            DateTime.now().day));
                                    // UTC avoids 23-hour days at clock changes.
                                    final now = DateTime.now();
                                    final int daysUntil = DateTime.utc(
                                            eventDate.year,
                                            eventDate.month,
                                            eventDate.day)
                                        .difference(DateTime.utc(
                                            now.year, now.month, now.day))
                                        .inDays;

                                    return Padding(
                                      padding: const EdgeInsets.symmetric(
                                          vertical: 10),
                                      child: Row(
                                        children: [
                                          // Date badge
                                          Container(
                                            width: 46,
                                            padding: const EdgeInsets.symmetric(
                                                vertical: 7),
                                            decoration: BoxDecoration(
                                              color: isToday
                                                  ? navy
                                                  : isPast
                                                      ? offWhite
                                                      : skyLight,
                                              borderRadius:
                                                  BorderRadius.circular(10),
                                              border: Border.all(
                                                color: isToday
                                                    ? gold.withOpacity(0.6)
                                                    : isPast
                                                        ? border
                                                        : skyBlue
                                                            .withOpacity(0.4),
                                                width: isToday ? 1.5 : 1,
                                              ),
                                            ),
                                            child: Column(
                                              children: [
                                                Text(
                                                  '${eventDate.day}',
                                                  style: TextStyle(
                                                    fontSize: 17,
                                                    fontWeight: FontWeight.bold,
                                                    color: isToday
                                                        ? gold
                                                        : isPast
                                                            ? textMid
                                                            : const Color
                                                                .fromARGB(255,
                                                                30, 90, 160),
                                                  ),
                                                  textAlign: TextAlign.center,
                                                ),
                                                Text(
                                                  DateFormat('MMM')
                                                      .format(eventDate)
                                                      .toUpperCase(),
                                                  style: TextStyle(
                                                    fontSize: 9,
                                                    fontWeight: FontWeight.w700,
                                                    letterSpacing: 0.5,
                                                    color: isToday
                                                        ? gold.withOpacity(0.75)
                                                        : isPast
                                                            ? textMid
                                                                .withOpacity(
                                                                    0.6)
                                                            : const Color
                                                                .fromARGB(255,
                                                                30, 90, 160),
                                                  ),
                                                  textAlign: TextAlign.center,
                                                ),
                                              ],
                                            ),
                                          ),

                                          const SizedBox(width: 12),

                                          // Event name + date
                                          Expanded(
                                            child: Column(
                                              crossAxisAlignment:
                                                  CrossAxisAlignment.start,
                                              children: [
                                                Text(
                                                  eventName,
                                                  style: TextStyle(
                                                    fontSize: 14,
                                                    fontWeight: FontWeight.w600,
                                                    color: isPast
                                                        ? textMid
                                                        : textDark,
                                                  ),
                                                ),
                                                const SizedBox(height: 2),
                                                Text(
                                                  DateFormat.yMMMMd()
                                                      .format(eventDate),
                                                  style: const TextStyle(
                                                      fontSize: 11,
                                                      color: textMid),
                                                ),
                                              ],
                                            ),
                                          ),

                                          // Status pill
                                          if (isToday)
                                            Container(
                                              padding:
                                                  const EdgeInsets.symmetric(
                                                      horizontal: 9,
                                                      vertical: 4),
                                              decoration: BoxDecoration(
                                                color: navy,
                                                borderRadius:
                                                    BorderRadius.circular(10),
                                                border: Border.all(
                                                    color:
                                                        gold.withOpacity(0.5),
                                                    width: 1),
                                              ),
                                              child: const Text('Today',
                                                  style: TextStyle(
                                                      fontSize: 10,
                                                      fontWeight:
                                                          FontWeight.w700,
                                                      color: gold)),
                                            )
                                          else if (!isPast)
                                            Container(
                                              padding:
                                                  const EdgeInsets.symmetric(
                                                      horizontal: 9,
                                                      vertical: 4),
                                              decoration: BoxDecoration(
                                                color: skyLight,
                                                borderRadius:
                                                    BorderRadius.circular(10),
                                                border: Border.all(
                                                    color: skyBlue
                                                        .withOpacity(0.4),
                                                    width: 1),
                                              ),
                                              child: Text(
                                                daysUntil == 1
                                                    ? 'Tomorrow'
                                                    : 'In ${daysUntil}d',
                                                style: const TextStyle(
                                                  fontSize: 10,
                                                  fontWeight: FontWeight.w700,
                                                  color: Color.fromARGB(
                                                      255, 30, 90, 160),
                                                ),
                                              ),
                                            ),
                                        ],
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
            ),
    );
  }

  // ── Placeholder rows while events load ────────────────────────────────
  Widget _skeletonList(Color tone) {
    Widget box(double w, double h) => Container(
        width: w,
        height: h,
        decoration: BoxDecoration(
            color: tone.withOpacity(0.7),
            borderRadius: BorderRadius.circular(8)));
    return ListView(
      padding: const EdgeInsets.symmetric(horizontal: 14),
      children: [
        for (int i = 0; i < 3; i++)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 10),
            child: Row(children: [
              box(46, 46),
              const SizedBox(width: 12),
              Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [box(160, 13), const SizedBox(height: 8), box(100, 10)],
              ),
            ]),
          ),
      ],
    );
  }

  // ── Day cell builder helper ───────────────────────────────────────────
  Widget _dayCell({
    required int day,
    required String hijri,
    required int prayersDone,
    required bool hasFasted,
    required Color bg,
    required Color dayColor,
    required Color hijriColor,
    required Color borderColor,
    double borderWidth = 1.0,
  }) {
    return Container(
      margin: const EdgeInsets.all(2),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: borderColor, width: borderWidth),
      ),
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Text(
            '$day',
            style: TextStyle(
              fontWeight: FontWeight.w600,
              fontSize: 14,
              color: dayColor,
            ),
          ),
          if (hijri.isNotEmpty)
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 2),
              child: Text(
                hijri,
                style: TextStyle(fontSize: 8, color: hijriColor),
                textAlign: TextAlign.center,
                overflow: TextOverflow.ellipsis,
              ),
            ),
          // Prayer dots — one per prayer completed, up to 5
          if (prayersDone > 0)
            Padding(
              padding: const EdgeInsets.only(top: 2),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: List.generate(
                  prayersDone.clamp(0, 5),
                  (_) => Container(
                    width: 3,
                    height: 3,
                    margin: const EdgeInsets.symmetric(horizontal: 0.7),
                    decoration: const BoxDecoration(
                      color: Color.fromARGB(255, 72, 200, 155),
                      shape: BoxShape.circle,
                    ),
                  ),
                ),
              ),
            ),
          // Small gold dot if fasted
          if (hasFasted)
            Container(
              width: 4,
              height: 4,
              margin: const EdgeInsets.only(top: 1),
              decoration: const BoxDecoration(
                color: Color.fromARGB(255, 212, 175, 95),
                shape: BoxShape.circle,
              ),
            ),
        ],
      ),
    );
  }
}