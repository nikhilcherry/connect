import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../config.dart';
import '../l10n.dart';
import '../main.dart';
import '../services/device.dart';
import '../services/plate_reader.dart' show isValidPlate;
import '../services/v2v.dart';
import '../services/v2v_logic.dart';
import '../theme.dart';
import '../widgets/common.dart';
import '../widgets/drive_map.dart';
import '../widgets/google_drive_map.dart';
import '../widgets/plate_camera.dart';
import 'offline_hub_screen.dart';
import 'v2v_screen.dart';

/// The main page of a drive: a map with the cars around me, and the camera,
/// always on, connecting to every car whose number plate it reads.
class DriveScreen extends StatefulWidget {
  const DriveScreen({super.key, this.home = false});

  /// Shown as the app's first page, when there is no account to open on.
  final bool home;

  @override
  State<DriveScreen> createState() => _DriveScreenState();
}

class _DriveScreenState extends State<DriveScreen> with V2vActions {
  final _drawn = GlobalKey(), _google = GlobalKey();
  DriveMapControl? get _map => (v2v.demoMap ? _drawn : _google).currentState as DriveMapControl?;
  final _greeted = <String>{};
  bool _ready = false;

  /// The camera asks for its permission after location has: Android shows one question at a time.
  bool _asked = false;
  Timer? _where;

  @override
  void initState() {
    super.initState();
    ScreenAwake.keep(true);
    v2v.addListener(_greet);
    v2v.load().then((_) {
      if (!mounted) return;
      setState(() => _ready = true);
      if (known) start();
    });
    // The map opens on where I am, drive or not.
    v2v.askForLocation().whenComplete(() {
      if (!mounted) return;
      setState(() => _asked = true);
      unawaited(v2v.locate());
    });
    _where = Timer.periodic(const Duration(seconds: 6), (_) {
      if (!v2v.running) unawaited(v2v.locate());
    });
  }

  @override
  void dispose() {
    _where?.cancel();
    v2v.removeListener(_greet);
    ScreenAwake.keep(false);
    super.dispose();
  }

  /// Says once who has connected, whichever of us saw the other first.
  void _greet() {
    if (!v2v.running) return _greeted.clear();
    for (final c in v2v.cars) {
      if (c.via != null || c.car == null || !_greeted.add(c.id)) continue;
      HapticFeedback.mediumImpact();
      if (mounted) say(tr('Connected to {car}', {'car': [c.car!, ?c.plate].join(' · ')}));
    }
  }

  String? _plateStatus(String plate) => switch (v2v.callTo(plate)) {
        PlateCall.mine => tr('That\'s your own car'),
        PlateCall.connected => tr('Connected'),
        PlateCall.calling => tr('Calling this car…'),
        PlateCall.noAnswer => tr('Not on Connect right now'),
        null => null,
      };

  Widget _round(IconData icon, String label, VoidCallback onTap) => Padding(
        padding: const EdgeInsets.only(bottom: 10),
        child: Material(
          color: DL.card,
          elevation: 2,
          shape: const CircleBorder(),
          clipBehavior: Clip.antiAlias,
          child: IconButton(tooltip: label, onPressed: onTap, icon: Icon(icon, color: DL.ink)),
        ),
      );

  void _openCar(RemoteCar c) => push(context, const V2vScreen());

  Widget _top(BuildContext context) {
    final trouble = v2v.running && (v2v.warning != null || v2v.lost || v2v.silent || v2v.me == null);
    return Column(mainAxisSize: MainAxisSize.min, children: [
      Material(
        color: DL.card,
        elevation: 2,
        borderRadius: BorderRadius.circular(28),
        child: SizedBox(
          height: 52,
          child: Row(children: [
            if (!widget.home)
              const BackButton()
            else
              PopupMenuButton<VoidCallback>(
                icon: const Icon(Icons.menu),
                onSelected: (f) => f(),
                itemBuilder: (_) => [
                  PopupMenuItem(value: () => push(context, const OfflineHubScreen()), child: Text(tr('Use offline tools'))),
                  PopupMenuItem(value: () => AppScope.read(context).bootstrap(), child: Text(tr('Try going online again'))),
                ],
              ),
            Expanded(
              child: Text(
                !v2v.running ? 'DriveLink Connect' : v2v.cars.isEmpty ? tr('Looking for cars around you') : tr('Connected cars: {n}', {'n': v2v.cars.where((c) => c.via == null).length}),
                style: DLText.strong, maxLines: 1, overflow: TextOverflow.ellipsis,
              ),
            ),
            if (v2v.running) ...[
              IconButton(tooltip: tr('Around you'), onPressed: () => push(context, const V2vScreen()), icon: const Icon(Icons.radar)),
              TextButton(onPressed: v2v.stop, child: Text(tr('End drive'))),
            ],
          ]),
        ),
      ),
      if (trouble) ...[const SizedBox(height: 10), V2vBanner(v: v2v)],
    ]);
  }

  Widget _bottom(BuildContext context) => Container(
        width: double.infinity,
        padding: const EdgeInsets.fromLTRB(16, 14, 16, 14),
        decoration: const BoxDecoration(color: DL.card, borderRadius: BorderRadius.vertical(top: Radius.circular(DL.rSheet)), boxShadow: DL.floatShadow),
        child: !v2v.running
            ? DriveSetup(v: v2v, starting: starting, onStart: start)
            : Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
                SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  child: Row(children: [
                    for (final h in Hazard.values)
                      Padding(
                        padding: const EdgeInsets.only(right: 8),
                        child: ChoiceChip(
                          label: Text(h == Hazard.accident ? tr('Accident') : tr(h.label)),
                          selected: v2v.hazard == h,
                          onSelected: (on) => v2v.setHazard(on ? h : null),
                        ),
                      ),
                  ]),
                ),
                const SizedBox(height: 8),
                Text(v2v.hazard == null ? tr('Point the camera at a number plate to connect. Tap above to warn the others.') : tr('Being sent to the cars around you. Tap again to clear.'), style: DLText.small),
                const SizedBox(height: 10),
                connectButtons(),
              ]),
      );

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: v2v,
      builder: (context, _) {
        final safe = MediaQuery.paddingOf(context), keyboard = MediaQuery.viewInsetsOf(context).bottom > 0;
        return Scaffold(
          body: Column(children: [
            Expanded(
              child: Stack(children: [
                Positioned.fill(
                  child: Semantics(
                    label: tr('Map of the cars around you'),
                    child: v2v.demoMap
                        ? DriveMap(key: _drawn, me: v2v.place, cars: v2v.cars, you: tr('You'), padding: EdgeInsets.only(top: safe.top + 66), onCar: _openCar)
                        : _ready
                            ? GoogleDriveMap(key: _google, me: v2v.place, cars: v2v.cars, padding: EdgeInsets.only(top: safe.top + 66), onCar: _openCar)
                            : const SizedBox(),
                  ),
                ),
                if (!keyboard && _asked)
                  Positioned(
                    left: 12, bottom: 12, width: 138, height: 196,
                    child: PlateCamera(
                      status: _plateStatus,
                      connected: (p) => v2v.callTo(p) == PlateCall.connected,
                      onPlate: (p) {
                        if (v2v.callTo(p) == null) HapticFeedback.selectionClick();
                        v2v.sawPlate(p);
                      },
                    ),
                  ),
                Positioned(
                  right: 12, bottom: 2,
                  child: Column(crossAxisAlignment: CrossAxisAlignment.end, children: [
                    if (Config.googleMaps) _round(Icons.layers_outlined, v2v.demoMap ? tr('Google map') : tr('Demo map, no internet'), () => v2v.setDemoMap(!v2v.demoMap)),
                    _round(Icons.add, tr('Zoom in'), () => _map?.zoom(1.5)),
                    _round(Icons.remove, tr('Zoom out'), () => _map?.zoom(1 / 1.5)),
                    _round(Icons.my_location, tr('Show me'), () => _map?.recentre()),
                    if (v2v.demoMap) Padding(
                      padding: const EdgeInsets.only(bottom: 10),
                      child: DecoratedBox(
                        decoration: BoxDecoration(color: DL.card.withValues(alpha: .85), borderRadius: BorderRadius.circular(DL.rChip)),
                        child: Padding(padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3), child: Text(tr('Demo map: streets are made up'), style: DLText.small.copyWith(fontSize: 10.5))),
                      ),
                    ),
                  ]),
                ),
                Positioned(left: 12, right: 12, top: safe.top + 8, child: _top(context)),
              ]),
            ),
            if (_ready) SafeArea(top: false, child: _bottom(context)),
          ]),
        );
      },
    );
  }
}

/// Who I am to the other cars, asked once on a phone where no car was added.
class DriveSetup extends StatefulWidget {
  const DriveSetup({super.key, required this.v, required this.starting, required this.onStart});
  final V2v v;
  final bool starting;
  final Future<bool> Function() onStart;

  @override
  State<DriveSetup> createState() => _DriveSetupState();
}

class _DriveSetupState extends State<DriveSetup> {
  late final _name = TextEditingController(text: widget.v.carName), _plate = TextEditingController(text: widget.v.carPlate);
  bool _tried = false;

  @override
  void dispose() {
    _name.dispose();
    _plate.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final known = AppScope.of(context).vehicle != null;
    return Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
      if (!known) ...[
        FieldLabel(tr('Your number plate')),
        TextField(
          controller: _plate,
          maxLength: 13,
          autocorrect: false,
          textCapitalization: TextCapitalization.characters,
          decoration: InputDecoration(
            hintText: 'KA 01 AB 1234', counterText: '',
            errorText: _tried && !isValidPlate(widget.v.carPlate) ? tr('Type it as it is on the car, like KA 01 AB 1234') : null,
          ),
          onChanged: (s) => setState(() {
            widget.v.setCarPlate(s);
          }),
        ),
        const SizedBox(height: 10),
        FieldLabel(tr('Your car, as the others see it')),
        TextField(
          controller: _name,
          maxLength: 30,
          textCapitalization: TextCapitalization.words,
          decoration: InputDecoration(hintText: tr('e.g. White Swift'), counterText: '', errorText: _tried && widget.v.carName.isEmpty ? tr('Type your car, so the others know who you are') : null),
          onChanged: (s) => setState(() {
            widget.v.setCarName(s);
          }),
        ),
        const SizedBox(height: 10),
      ],
      Text(tr('While this is on, a car near you that reads your number plate connects to you and sees where you are. Ending the drive stops it.'), style: DLText.small),
      const SizedBox(height: 12),
      SizedBox(width: double.infinity, child: FilledButton(onPressed: widget.starting
              ? null
              : () {
                  setState(() => _tried = true);
                  FocusScope.of(context).unfocus();
                  widget.onStart();
                }, child: Text(widget.starting ? tr('Connecting…') : tr('Start driving')))),
    ]);
  }
}
