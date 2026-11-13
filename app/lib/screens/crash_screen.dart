import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:url_launcher/url_launcher.dart';

import '../l10n.dart';
import '../main.dart';
import '../services/witness.dart';
import '../theme.dart';
import '../widgets/common.dart';
import 'safety_tab.dart' show sendSos;
import 'witness_screen.dart' show IncidentScreen;

/// Shown when Witness mode decides a bump was a crash: the phone felt a hard
/// impact, or a firm one while the picture from the camera lurched. Like Drive
/// Mode it gives fifteen seconds to cancel (a dropped phone feels the same).
/// If nobody does, the emergency contacts get the SMS with the location, the
/// owners of the cars the camera saw are told through Connect, and this screen
/// lists the family and contacts with a call button each.
class CrashScreen extends StatefulWidget {
  const CrashScreen(this.incident, {super.key, required this.tellOwners});
  final Incident incident;

  /// Messages the owners of the plates in view; returns when it is done.
  final Future<void> Function() tellOwners;

  @override
  State<CrashScreen> createState() => _CrashScreenState();
}

class _CrashScreenState extends State<CrashScreen> {
  static const _wait = 15;
  Timer? _timer;
  int _left = _wait;
  bool _cancelled = false;
  bool _done = false;
  bool _telling = false;

  @override
  void initState() {
    super.initState();
    HapticFeedback.heavyImpact();
    _timer = Timer.periodic(const Duration(seconds: 1), (t) {
      if (!mounted) return t.cancel();
      HapticFeedback.mediumImpact();
      setState(() => _left--);
      if (_left <= 0) {
        t.cancel();
        _go();
      }
    });
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  Future<void> _go() async {
    final app = AppScope.read(context);
    setState(() {
      _done = true;
      _telling = true;
    });
    if (app.contacts.isNotEmpty) unawaited(sendSos(context, app.contacts, crash: true));
    try {
      await widget.tellOwners();
    } finally {
      if (mounted) setState(() => _telling = false);
    }
  }

  void _cancel() {
    _timer?.cancel();
    setState(() => _cancelled = true);
  }

  Future<void> _call(String phone) => launchUrl(Uri.parse('tel:$phone'));

  @override
  Widget build(BuildContext context) {
    final app = AppScope.of(context);
    final told = widget.incident.told;
    return Scaffold(
      backgroundColor: DL.ink,
      appBar: AppBar(title: Text(tr('Crash detected'))),
      body: SafeArea(
        child: ListView(padding: const EdgeInsets.fromLTRB(20, 8, 20, 32), children: [
          Text(
            tr('The phone felt a hard impact, or felt one while the camera picture lurched.'),
            style: DLText.body.copyWith(color: DL.onDarkMuted),
          ),
          const SizedBox(height: 20),
          if (!_done && !_cancelled) ...[
            Center(child: Text('$_left', style: DLText.title.copyWith(color: DL.onDark, fontSize: 96))),
            Center(
              child: Text(
                app.contacts.isEmpty ? tr('Telling the cars around you in {s} seconds', {'s': _left}) : tr('Alerting your emergency contacts in {s} seconds', {'s': _left}),
                style: DLText.body.copyWith(color: DL.onDark, fontWeight: FontWeight.w700),
              ),
            ),
            const SizedBox(height: 20),
            FilledButton(onPressed: _cancel, child: Text(tr('I\'m OK, cancel'))),
          ] else if (_cancelled) ...[
            Text(tr('Cancelled. Nothing was sent.'), style: DLText.body.copyWith(color: DL.onDark, fontWeight: FontWeight.w700)),
          ] else ...[
            _line(Icons.sms_outlined, app.contacts.isEmpty ? tr('No emergency contacts yet. Add some in the Safety tab.') : tr('Emergency message opened for your contacts.')),
            _line(
              Icons.directions_car_outlined,
              _telling
                  ? tr('Telling the owners of the cars in view…')
                  : told.isEmpty
                      ? tr('No car in view is on Connect, so nobody else was told.')
                      : tr('Owners told through Connect: {plates}', {'plates': told.join(', ')}),
            ),
          ],
          if (_done || _cancelled) ...[
            const SizedBox(height: 24),
            Text(tr('Emergency contacts'), style: DLText.strong.copyWith(color: DL.onDark)),
            const SizedBox(height: 8),
            if (app.contacts.isEmpty) Text(tr('None added.'), style: DLText.small.copyWith(color: DL.onDarkMuted)),
            for (final c in app.contacts)
              ListTile(
                contentPadding: EdgeInsets.zero,
                title: Text(c.name, style: DLText.body.copyWith(color: DL.onDark)),
                subtitle: Text(c.phone, style: DLText.small.copyWith(color: DL.onDarkMuted)),
                trailing: IconButton(tooltip: tr('Call'), icon: const Icon(Icons.call, color: DL.onDark), onPressed: () => _call(c.phone)),
              ),
            const SizedBox(height: 16),
            Text(tr('Your family'), style: DLText.strong.copyWith(color: DL.onDark)),
            const SizedBox(height: 8),
            if (app.family.isEmpty)
              Text(tr('Nobody has joined this car\'s family yet.'), style: DLText.small.copyWith(color: DL.onDarkMuted))
            else
              for (final f in app.family) ListTile(contentPadding: EdgeInsets.zero, leading: const Icon(Icons.person_outline, color: DL.onDark), title: Text(f.name, style: DLText.body.copyWith(color: DL.onDark))),
            const SizedBox(height: 20),
            OutlinedButton(
              style: OutlinedButton.styleFrom(foregroundColor: DL.onDark, side: const BorderSide(color: DL.onDarkMuted)),
              onPressed: () => push(context, IncidentScreen(widget.incident)),
              child: Text(tr('See the incident record')),
            ),
          ],
          const SizedBox(height: 20),
          FootNote(tr('Family and contacts shown here are your own. The owners of other cars are told through Connect and never see who is on your list, nor you theirs.')),
        ]),
      ),
    );
  }

  Widget _line(IconData icon, String text) => Padding(
        padding: const EdgeInsets.only(bottom: 12),
        child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Icon(icon, color: DL.onDark),
          const SizedBox(width: 12),
          Expanded(child: Text(text, style: DLText.body.copyWith(color: DL.onDark))),
        ]),
      );
}
