<div align="center">

# DriveLink Connect
### Anyone can reach you about your car, without either side sharing a phone number.

![license](https://img.shields.io/badge/license-MIT-lightgrey) ![platform](https://img.shields.io/badge/Android-Flutter-02569B) ![backend](https://img.shields.io/badge/backend-Supabase-3ecf8e) ![cost](https://img.shields.io/badge/running%20cost-%E2%82%B90-3fb950) ![languages](https://img.shields.io/badge/EN%20%C2%B7%20%E0%A4%B9%E0%A4%BF%20%C2%B7%20%E0%B2%95%20%C2%B7%20%E0%AE%A4-4%20languages-5a45c9)

<a href="https://youtube.com/shorts/r2QJgsw-6Nk"><img src="docs/screens/flow.gif" alt="A stranger scans a windshield tag, picks the problem, proves they are at the car, and the owner replies in seconds" width="260"></a>

<sub>Scan, pick the problem, type the plate's last 4 characters, the owner is pinged, the owner replies. Animated walkthrough from the launch reel. ▶ [Watch the full reel on YouTube](https://youtube.com/shorts/r2QJgsw-6Nk).</sub>

</div>

A QR tag on the windshield turns "whose car is this?" into a private two-way chat. A stranger scans it with any phone camera (no app), says what's wrong (blocking a gate, lights on, being towed, an accident), proves they are standing at the car, and the owner and their family get the message instantly. Around that, the app gives owners reasons to open it every week: parking, renewals, fuel and service logs, family safety and live trip sharing.

| 146 | 248 | ₹0 / month | 3 |
|:---:|:---:|:---:|:---:|
| backend end-to-end checks (privacy, RLS, blocking, family, trips) | app tests, three decode real recordings of a phone speaker | running cost on free tiers | models we trained ourselves, all on-device |

<p align="center">
  <img src="docs/screens/home.png" width="18%" alt="Home">
  <img src="docs/screens/tag.png" width="18%" alt="Your tag">
  <img src="docs/screens/plate.png" width="18%" alt="Reach a car by its plate">
  <img src="docs/screens/live-plate.png" width="18%" alt="Live view: our detector boxes the plate">
  <img src="docs/screens/alert-translate.png" width="18%" alt="Alert thread with on-device translation">
</p>
<p align="center"><sub>Home, the tag, plate-as-QR, the live view where our own detector boxes the plate, and an alert translated on the phone. Release build on an Android 15 emulator.</sub></p>

## Car to car

The drive screen is a live map with the phone's camera always on. When the camera reads another car's number plate and that car is running Connect nearby, the two cars connect by themselves; scanning a QR code is the backup. From then on each phone sends its car's position, speed, hard braking and any hazard the driver reports, about once a second, and gets the same back. Each car also passes on the cars *it* is connected to, so you hear about a breakdown from a car you can't see.

- **Near each other:** phone to phone over Bluetooth, with no internet, account or server.
- **Far apart:** the same messages go through a small relay ([`relay/`](relay/)) that stores nothing. Both run at once and the first copy wins.
- **The map:** Google Maps if you build with [your own key](docs/DETAILS.md#map-key), otherwise a simple map the app draws itself.

It uses phone GPS, so it is for awareness, **not a collision warning**. That needs DriveLink's own radio units.

## How it works

![Architecture: a stranger's scan goes through one edge function into Postgres; the owner's app gets an FCM push and reads its own rows through RLS](docs/architecture.svg)

| A stranger can see | A stranger never sees |
| --- | --- |
| Colour, make and model | The owner's name, number or address |
| The owner's replies in their own thread | The number plate (they type 4 characters; we only say yes or no) |
| "Back by", after the plate check | Other people's alerts or messages |
| Medical info, only on an accident and only if shared | Parking spot, documents, fuel log |
| A live trip, only via the owner's link | A trip's position after it ends |

## Decisions worth knowing

- **Strangers never touch a table.** One edge function, `scan`, is their only door. It checks the plate digits, rate-limits (5 alerts per sender per 10 minutes, 10 per tag per hour), hashes IPs with a secret salt and silently drops blocked senders.
- **Owners are anonymous, and still isolated.** No OTP, no sign-up form. Row-level security limits each account to its own rows, default grants are revoked and added back one column at a time.
- **Information is revealed late.** "Back by" only after the plate check, medical info only on an accident, trip positions only with the private link and only while the trip is live.
- **Personal logs never leave the phone**: parking, fuel and documents.
- **It still works with no signal.** Basements have none, so the app opens offline, queues messages, and a "say it with sound" mode sends the plate and the reason as about two seconds of audio (an 18.0 to 19.7 kHz band, then audible chirps) that any Connect phone nearby relays. The modem is our own, in plain Dart.
- **Models are ours, and scored honestly.** The plate reader (CRNN, 3.4 MB) gets 60.7% of 150 held-out real Indian plates exactly right, against 49.3% for ML Kit with the same repair rules. The detector reaches mAP50 0.73 on 47 real Indian photos. The damage model is modest (mAP50 0.40, four reliable classes) and its repair range is labelled an estimate, never a quote.

## Known gaps

- Car to car has been tested on emulators with simulated GPS, over Bluetooth and over the internet, not yet with two phones in moving cars. Connecting by reading a plate through a real phone camera is also untested.
- Messages are encrypted with a key made from the QR code or the plate. A plate isn't secret, so someone who knows it could listen in on that connection; a proper key exchange has to come before a public release.
- Push notifications need a Firebase project, which isn't switched on yet. Until then, alerts notify only while the app is alive.
- Sound link: measured on real phones (12 of 12 frames at full volume, 6 of 8 at 40 dB quieter), but two phones answering each other live has not been run yet. It needs the screen open.
- Crash detection (4 g threshold, 15 s cancel countdown) has not been validated against real crashes.
- Accounts have no password: a recovery code moves the car to a new phone. Lose both the phone and the code and the account is gone.
- Translations have not had a native-speaker review. The plate reader has not been scored on a large Indian set.

## Run it

```bash
git clone https://github.com/nikhilcherry/connect && cd connect
./connect up        # whole backend in Docker: Supabase, scan page, n8n (first run pulls ~2 GB)
./connect status    # services and URLs
node supabase/tests/e2e.mjs        # the 146 backend checks
cd app && flutter test             # the 248 app tests
```

Everything else (local development, a laptop demo behind a tunnel, deploying to your own Supabase, building the APK, every feature in detail) is in **[`docs/DETAILS.md`](docs/DETAILS.md)**.

<details>
<summary>Repository layout</summary>

```
app/        Flutter app (Android first): screens, services, widgets, on-device ML, l10n
web/        Scan page and live-trip viewer, static, 4 languages
supabase/   migrations (schema, RLS, grants, RPCs), edge functions (scan, notify), e2e tests
ml/         plate detector, plate reader and damage model: data, scores, limits
scripts/    demo-up.sh: the stack, functions, scan page and tunnel in one command
docs/       full details, demo runbook, roadmap
```

</details>
