import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../config.dart';
import '../l10n.dart';
import '../main.dart';
import '../screens/recovery_screen.dart';
import '../screens/tag_screen.dart';
import '../services/notifications.dart';
import '../services/recovery.dart';
import '../theme.dart';
import 'common.dart';

/// What still has to happen before the tag is any use: it is on the car, the
/// phone may ring, and the account survives a lost phone. Gone once all done.
class SetupCard extends StatefulWidget {
  const SetupCard({super.key});

  @override
  State<SetupCard> createState() => _SetupCardState();
}

class _SetupCardState extends State<SetupCard> {
  static const _tagKey = 'setup_tag_on_car';
  bool _ready = false;
  bool _tagOn = false;
  bool _notify = true;
  late final AppLifecycleListener _life;

  @override
  void initState() {
    super.initState();
    // Notifications can be switched in the phone's settings while we're away.
    _life = AppLifecycleListener(onResume: _check);
    _check();
  }

  @override
  void dispose() {
    _life.dispose();
    super.dispose();
  }

  Future<void> _check() async {
    final prefs = await SharedPreferences.getInstance();
    final on = await Notifications.enabled();
    if (!mounted) return;
    setState(() {
      _tagOn = prefs.getBool(_tagKey) ?? false;
      _notify = on;
      _ready = true;
    });
  }

  Future<void> _markTag() async {
    await (await SharedPreferences.getInstance()).setBool(_tagKey, true);
    if (mounted) setState(() => _tagOn = true);
  }

  Future<void> _allow() async {
    await Notifications.requestPermission();
    await _check();
    if (!_notify && mounted) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(tr('Turn on notifications for Connect in your phone\'s settings.'))));
    }
  }

  @override
  Widget build(BuildContext context) {
    final owner = AppScope.of(context).isOwner;
    return ValueListenableBuilder<bool>(
      valueListenable: Recovery.confirmed,
      builder: (context, codeSaved, _) {
        final steps = [
          if (owner)
            (
              done: _tagOn,
              icon: Icons.qr_code_2_outlined,
              title: tr('Put the tag on your windshield'),
              body: tr('Print it, stick it, then scan it with another phone.'),
              open: () => push(context, const TagScreen()),
              mark: _markTag as VoidCallback?,
            ),
          (
            done: _notify,
            icon: Icons.notifications_active_outlined,
            title: tr('Allow notifications'),
            body: Config.pushConfigured
                ? tr('So you hear when someone needs you at your car.')
                : tr('This version can only alert you while the app is open.'),
            open: _allow,
            mark: null,
          ),
          if (owner)
            (
              done: codeSaved,
              icon: Icons.key_outlined,
              title: tr('Save your recovery code'),
              body: tr('Without it, losing this phone means losing your car here.'),
              open: () => push(context, const RecoveryCodeScreen()),
              mark: null,
            ),
        ];
        final left = steps.where((s) => !s.done).toList();
        if (!_ready || left.isEmpty) return const SizedBox(width: double.infinity);
        return Padding(
          padding: const EdgeInsets.only(bottom: 24),
          child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            Label(tr('Finish setting up · {n} left', {'n': left.length})),
            const SizedBox(height: 12),
            Card(
              clipBehavior: Clip.antiAlias,
              child: Column(children: [
                for (final (i, s) in left.indexed) ...[
                  if (i > 0) const Divider(),
                  InkWell(
                    onTap: s.open,
                    child: Padding(
                      padding: const EdgeInsets.fromLTRB(16, 14, 8, 14),
                      child: Row(children: [
                        IconBadge(s.icon, size: 40, tone: Tone.warning),
                        const SizedBox(width: 14),
                        Expanded(
                          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                            Text(s.title, style: DLText.strong),
                            const SizedBox(height: 2),
                            Text(s.body, style: DLText.small),
                          ]),
                        ),
                        if (s.mark != null)
                          TextButton(onPressed: s.mark, child: Text(tr('Done')))
                        else
                          const Icon(Icons.chevron_right, color: DL.muted),
                      ]),
                    ),
                  ),
                ],
              ]),
            ),
          ]),
        );
      },
    );
  }
}
