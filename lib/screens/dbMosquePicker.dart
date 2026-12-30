import 'package:flutter/material.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:ihsan_app_final/sharedWidgets.dart';
import 'package:ihsan_app_final/screens/moreoptionsScreen.dart';
import 'package:ihsan_app_final/screens/prayerTimesClass.dart';
import 'package:ihsan_app_final/screens/photoupload.dart';
import 'package:ihsan_app_final/screens/userphotosubmit.dart';

const Color _navy = Color.fromARGB(255, 10, 25, 60);
const Color _navyMid = Color.fromARGB(255, 18, 42, 95);
const Color _gold = Color.fromARGB(255, 212, 175, 95);

int _alphabetical(String a, String b) =>
    a.toLowerCase().compareTo(b.toLowerCase());

Widget _listButton(IconData icon, String label, VoidCallback? onTap) {
  return Padding(
    padding: const EdgeInsets.symmetric(vertical: 5, horizontal: 10),
    child: ElevatedButton(
      onPressed: onTap,
      style: ElevatedButton.styleFrom(
        backgroundColor: _navyMid,
        foregroundColor: Colors.white,
        padding: const EdgeInsets.symmetric(vertical: 14, horizontal: 16),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
      ),
      child: Row(
        children: [
          Icon(icon, size: 18, color: _gold),
          const SizedBox(width: 10),
          Expanded(
            child: Text(label,
                style: const TextStyle(
                    fontSize: 15, fontWeight: FontWeight.w600)),
          ),
        ],
      ),
    ),
  );
}

// ─────────────────────────────────────────────────────────────────────────────
// Step 1 — City picker (cities come from the mosques collection)
// ─────────────────────────────────────────────────────────────────────────────
class DbCityPickerPage extends StatefulWidget {
  /// true  = admin: scan timetable and write to the database
  /// false = user: submit a timetable photo for review
  final bool isAdmin;

  const DbCityPickerPage({super.key, required this.isAdmin});

  @override
  State<DbCityPickerPage> createState() => _DbCityPickerPageState();
}

class _DbCityPickerPageState extends State<DbCityPickerPage> {
  bool _isLoading = true;
  String? _error;

  // city -> mosques in that city, each {'id': String, 'name': String}
  final Map<String, List<Map<String, String>>> _byCity = {};

  @override
  void initState() {
    super.initState();
    _loadMosques();
  }

  Future<void> _loadMosques() async {
    try {
      final snapshot =
          await FirebaseFirestore.instance.collection('mosques').get();

      for (final doc in snapshot.docs) {
        final data = doc.data();
        final city = (data['city'] as String? ?? '').trim();
        final name = (data['name'] as String? ?? '').trim();
        if (city.isEmpty || name.isEmpty) continue;
        _byCity.putIfAbsent(city, () => []).add({'id': doc.id, 'name': name});
      }
    } catch (e) {
      _error = 'Failed to load mosques: $e';
    }
    if (mounted) setState(() => _isLoading = false);
  }

  @override
  Widget build(BuildContext context) {
    final cities = _byCity.keys.toList()..sort(_alphabetical);

    return Scaffold(
      backgroundColor: _navy,
      appBar: buildAppBar(
          context, 'Select City', const MoreOptionsScreen(), screenFrom),
      floatingActionButton: FloatingActionButton.extended(
        backgroundColor: _gold,
        foregroundColor: _navy,
        icon: const Icon(Icons.add_rounded),
        label: const Text('New Mosque',
            style: TextStyle(fontWeight: FontWeight.w700, fontSize: 13)),
        onPressed: () {
          // TODO: once the Maps API key works, open the Google flow here:
          // widget.isAdmin ? const UploadMosque() : const UserMosquePickerPage()
        },
      ),
      body: _isLoading
          ? const Center(child: CircularProgressIndicator(color: _gold))
          : _error != null || cities.isEmpty
              ? Center(
                  child: Text(_error ?? 'No mosques in the database',
                      textAlign: TextAlign.center,
                      style: const TextStyle(color: Colors.white70)))
              : ListView.builder(
                  padding: const EdgeInsets.only(top: 5, bottom: 90),
                  itemCount: cities.length,
                  itemBuilder: (context, index) {
                    final city = cities[index];
                    return _listButton(
                      Icons.location_city_rounded,
                      city,
                      () => Navigator.push(
                        context,
                        MaterialPageRoute(
                          builder: (_) => _DbMosqueListPage(
                            city: city,
                            mosques: _byCity[city]!,
                            isAdmin: widget.isAdmin,
                          ),
                        ),
                      ),
                    );
                  },
                ),
    );
  }
}

// ─────────────────────────────────────────────────────────────────────────────
// Step 2 — Mosque list for one city, then upload
// ─────────────────────────────────────────────────────────────────────────────
class _DbMosqueListPage extends StatefulWidget {
  final String city;
  final List<Map<String, String>> mosques;
  final bool isAdmin;

  const _DbMosqueListPage({
    required this.city,
    required this.mosques,
    required this.isAdmin,
  });

  @override
  State<_DbMosqueListPage> createState() => _DbMosqueListPageState();
}

class _DbMosqueListPageState extends State<_DbMosqueListPage> {
  bool _isUploading = false;

  Future<void> _onMosqueTapped(Map<String, String> mosque) async {
    final mosqueId = mosque['id']!;
    final mosqueName = mosque['name']!;

    // Normal user: the submit page handles its own upload and comes back here
    if (!widget.isAdmin) {
      Navigator.push(
        context,
        MaterialPageRoute(
          builder: (_) => UserPhotoSubmitPage(
            mosqueName: mosqueName,
            mosqueId: mosqueId,
            city: widget.city,
          ),
        ),
      );
      return;
    }

    // Admin: scan, confirm, write
    final List<List<String>>? rows = await Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => PhotoUploadPage(
          mosqueName: mosqueName,
          mosqueId: mosqueId,
          city: widget.city,
        ),
      ),
    );
    if (rows == null || rows.isEmpty || !mounted) return;

    final bool? confirmed = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => AlertDialog(
        title: const Text('Confirm Upload'),
        content: Text(
          'Mosque: $mosqueName\n'
          'City: ${widget.city}\n'
          '${rows.length} days scanned\n\n'
          'New days will be added and existing days updated. Previous months will not be affected. Continue?',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Cancel'),
          ),
          ElevatedButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Upload'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;

    setState(() => _isUploading = true);

    try {
      await _uploadRows(mosqueId, rows);
      if (!mounted) return;
      setState(() => _isUploading = false);
      showDialog(
        context: context,
        barrierDismissible: false,
        builder: (ctx) => AlertDialog(
          title: const Text('Upload Successful'),
          content: Text(
              'Timetable for $mosqueName in ${widget.city} uploaded successfully.\n'
              '${rows.length} days written to database.'),
          actions: [
            ElevatedButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('OK'),
            ),
          ],
        ),
      );
    } catch (e) {
      if (!mounted) return;
      setState(() => _isUploading = false);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('Upload failed: $e'),
          backgroundColor: Colors.red.shade800,
        ),
      );
    }
  }

  /// Converts DD/MM/YYYY (from PhotoUpload rows) to yyyy-MM-dd for Firestore.
  String _normaliseDate(String raw) {
    raw = raw.trim();

    // Already ISO
    if (RegExp(r'^\d{4}-\d{2}-\d{2}').hasMatch(raw)) {
      return raw.substring(0, 10);
    }

    // DD/MM/YYYY
    final ukMatch = RegExp(r'^(\d{1,2})/(\d{1,2})/(\d{4})$').firstMatch(raw);
    if (ukMatch != null) {
      final day = int.parse(ukMatch.group(1)!);
      final month = int.parse(ukMatch.group(2)!);
      final year = int.parse(ukMatch.group(3)!);
      return DateTime(year, month, day).toIso8601String().substring(0, 10);
    }

    throw Exception('Invalid date format: $raw');
  }

  /// Writes to the existing mosque document. Name, city and location are
  /// left exactly as they are in the database.
  Future<void> _uploadRows(String mosqueId, List<List<String>> rows) async {
    final mosqueRef =
        FirebaseFirestore.instance.collection('mosques').doc(mosqueId);

    // A month of rows fits comfortably in one batch (limit 500)
    final batch = FirebaseFirestore.instance.batch();

    for (final row in rows) {
      if (row.length < 12) continue;

      // Jummah times are at [12]..[15] on Friday rows only
      final jummahTimes =
          row.skip(12).take(4).where((t) => t.isNotEmpty).toList();

      batch.set(mosqueRef.collection('prayerTimes').doc(_normaliseDate(row[0])), {
        'fajrB': row[2],
        'fajrJ': row[3],
        'sunrise': row[4],
        'dhuhrB': row[5],
        'dhuhrJ': row[6],
        'asrB': row[7],
        'asrJ': row[8],
        'maghrib': row[9],
        'ishaB': row[10],
        'ishaJ': row[11],
        if (jummahTimes.isNotEmpty) 'jummahTimes': jummahTimes,
      });
    }

    batch.update(mosqueRef, {'updatedAt': FieldValue.serverTimestamp()});
    await batch.commit();
  }

  @override
  Widget build(BuildContext context) {
    final mosques = [...widget.mosques]
      ..sort((a, b) => _alphabetical(a['name']!, b['name']!));

    return Scaffold(
      backgroundColor: _navy,
      appBar: buildAppBar(
          context, widget.city, const MoreOptionsScreen(), screenFrom),
      body: Column(
        children: [
          if (_isUploading)
            const LinearProgressIndicator(
              backgroundColor: _navyMid,
              valueColor: AlwaysStoppedAnimation<Color>(_gold),
            ),
          Expanded(
            child: ListView.builder(
              padding: const EdgeInsets.symmetric(vertical: 5),
              itemCount: mosques.length,
              itemBuilder: (context, index) => _listButton(
                Icons.mosque_outlined,
                mosques[index]['name']!,
                _isUploading ? null : () => _onMosqueTapped(mosques[index]),
              ),
            ),
          ),
        ],
      ),
    );
  }
}
