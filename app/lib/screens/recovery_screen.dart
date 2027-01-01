import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:share_plus/share_plus.dart';

import '../l10n.dart';
import '../main.dart';
import '../services/recovery.dart';
import '../theme.dart';
import '../widgets/common.dart';

/// Shows the account's recovery code, making one the first time.
class RecoveryCodeScreen extends StatefulWidget {
  const RecoveryCodeScreen({super.key});

  @override
  State<RecoveryCodeScreen> createState() => _RecoveryCodeScreenState();
}

class _RecoveryCodeScreenState extends State<RecoveryCodeScreen> {
  bool _busy = false;
  bool _failed = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _load());
  }

  Future<void> _load({bool fresh = false}) async {
    setState(() {
      _busy = true;
      _failed = false;
    });
    try {
      await AppScope.read(context).ensureRecoveryCode(fresh: fresh);
    } catch (e) {
      debugPrint('recovery code: $e');
      _failed = true;
    }
    if (mounted) setState(() => _busy = false);
  }

  Future<void> _replace() async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: Text(tr('Make a new code?')),
        content: Text(tr('The code you have now will stop working.')),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c, false), child: Text(tr('Cancel'))),
          FilledButton(onPressed: () => Navigator.pop(c, true), child: Text(tr('Make a new code'))),
        ],
      ),
    );
    if (ok == true && mounted) await _load(fresh: true);
  }

  @override
  Widget build(BuildContext context) {
    final userId = AppScope.of(context).userId;
    return Scaffold(
      appBar: AppBar(title: Text(tr('Recovery code'))),
      body: SafeArea(
        child: ValueListenableBuilder(
          valueListenable: Recovery.saved,
          builder: (context, saved, _) {
            final code = saved != null && saved.user == userId ? Recovery.pretty(saved.code) : null;
            return ListView(padding: const EdgeInsets.fromLTRB(20, 8, 20, 32), children: [
              ScreenTitle(tr('Keep your car if you lose this phone')),
              const SizedBox(height: 8),
              Text(tr('You have no password here, so this code is the only way to move your car, tag and alerts to a new phone. Your printed sticker keeps working.'),
                  style: DLText.body.copyWith(color: DL.muted)),
              const SizedBox(height: 24),
              if (code != null) ...[
                SectionCard(
                  child: FittedBox(
                    fit: BoxFit.scaleDown,
                    child: SelectableText(code, style: DLText.numeral.copyWith(fontSize: 24, letterSpacing: 1.5)),
                  ),
                ),
                const SizedBox(height: 12),
                Row(children: [
                  Expanded(
                    child: OutlinedButton.icon(
                      icon: const Icon(Icons.copy_outlined),
                      label: Text(tr('Copy')),
                      onPressed: () async {
                        await Clipboard.setData(ClipboardData(text: code));
                        if (context.mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(tr('Code copied.'))));
                      },
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: OutlinedButton.icon(
                      icon: const Icon(Icons.ios_share_outlined),
                      label: Text(tr('Save elsewhere')),
                      onPressed: () => SharePlus.instance.share(ShareParams(text: tr('My DriveLink Connect recovery code: {code}', {'code': code}))),
                    ),
                  ),
                ]),
                const SizedBox(height: 16),
                FootNote(tr('Anyone with this code can take over your car on Connect. Send it only to yourself.'), icon: Icons.lock_outline),
                const SizedBox(height: 24),
                FilledButton(
                  onPressed: () async {
                    await Recovery.setConfirmed(true);
                    if (context.mounted) Navigator.of(context).pop();
                  },
                  child: Text(tr('I\'ve saved it')),
                ),
                const SizedBox(height: 8),
                TextButton(onPressed: _busy ? null : _replace, child: Text(tr('Make a new code'))),
              ] else if (_failed) ...[
                Text(tr('Couldn\'t get your code. Check your internet and try again.'), style: DLText.body),
                const SizedBox(height: 16),
                FilledButton(onPressed: _busy ? null : _load, child: Text(tr('Try again'))),
              ] else
                const Padding(padding: EdgeInsets.all(40), child: Center(child: CircularProgressIndicator(strokeWidth: 2.5))),
            ]);
          },
        ),
      ),
    );
  }
}

/// Brings an account back with its code, on a phone that has no car yet.
class RestoreScreen extends StatefulWidget {
  const RestoreScreen({super.key});

  @override
  State<RestoreScreen> createState() => _RestoreScreenState();
}

class _RestoreScreenState extends State<RestoreScreen> {
  // Filled in when Android's backup brought the code back after a reinstall.
  late final _code = TextEditingController(text: Recovery.saved.value == null ? '' : Recovery.pretty(Recovery.saved.value!.code));
  bool _busy = false;
  String? _error;

  @override
  void dispose() {
    _code.dispose();
    super.dispose();
  }

  Future<void> _restore() async {
    if (!Recovery.looksValid(_code.text)) {
      setState(() => _error = tr('A recovery code has 16 letters and numbers.'));
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    String? error;
    try {
      if (await AppScope.read(context).recoverAccount(_code.text)) {
        if (mounted) Navigator.of(context).pushAndRemoveUntil(MaterialPageRoute(builder: (_) => const AppRoot()), (r) => false);
        return;
      }
      error = tr('That code doesn\'t match an account. Check it and try again.');
    } catch (e) {
      debugPrint('recover: $e');
      error = e.toString().contains('too_many_attempts')
          ? tr('Too many tries. Please wait an hour.')
          : tr('Something went wrong. Check your internet and try again.');
    }
    if (mounted) {
      setState(() {
        _busy = false;
        _error = error;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: Text(tr('Restore my car'))),
      body: SafeArea(
        child: ListView(padding: const EdgeInsets.fromLTRB(20, 8, 20, 32), children: [
          ScreenTitle(tr('Enter your recovery code')),
          const SizedBox(height: 8),
          Text(tr('Your car, tag, alerts and family move to this phone. The old phone stops getting alerts.'), style: DLText.body.copyWith(color: DL.muted)),
          const SizedBox(height: 24),
          FieldLabel(tr('Recovery code')),
          TextField(
            controller: _code,
            autocorrect: false,
            enableSuggestions: false,
            textCapitalization: TextCapitalization.characters,
            maxLength: 24,
            decoration: InputDecoration(hintText: 'ABCD-EFGH-JKMN-PQRS', counterText: '', errorText: _error, errorMaxLines: 3),
            onChanged: (_) {
              if (_error != null) setState(() => _error = null);
            },
            onSubmitted: (_) => _restore(),
          ),
          const SizedBox(height: 24),
          FilledButton(onPressed: _busy ? null : _restore, child: Text(_busy ? tr('Restoring…') : tr('Restore my car'))),
        ]),
      ),
    );
  }
}
