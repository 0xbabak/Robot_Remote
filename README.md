# Robot Remote — Mobile App

Mobile monitoring, manual control and test evaluation app for the two-wheeled home patient-support robot (Flutter, Android/iOS).

The app's own screens are in Turkish; the tab and button names below are given as they appear in the app.

## Install

Download [`RobotIzleme.apk`](RobotIzleme.apk) to an Android phone and open it. Allow installing from that source when Android asks.

## Screens

| Tab | Contents |
|---|---|
| **Panel** | Live robot state (balancing / moving / turning / recovering / fallen), battery, charging, tilt gauge, distance sensor, 38 kHz IR station beacon, IMU heading, medicine box |
| **Kontrol** | Hold-to-drive (forward, back, turn left, turn right), large **DUR** (stop) button, **İstasyona git** (autonomous docking) |
| **Testler** | The 4 tests from the specification, automatic pass/fail, tamper-evident records, PDF reports |

Connect to the robot from the status pill at the top right: **Wi-Fi** (WebSocket or TCP), **Bluetooth LE** (Nordic UART / HM-10), or the built-in **Simülatör** to try the app without hardware.

## Robot ↔ app protocol

Every message is a single line of JSON ending with `\n`.

**App → robot**

```
{"t":"ping","seq":17}            every second (1 Hz)
{"t":"cmd","c":"fwd"}            fwd | back | left | right | stop | dock
{"t":"test","ev":"start","task":"charging"}   informational, can be ignored
```

During manual driving, the command is repeated every 200 ms while the button is held. **The robot must stop by itself if it receives no command for 500 ms.** This is a safety rule. On `dock`, the robot finds the station with IR and docks by itself.

**Robot → app** (in reply to every ping; preferably 5 Hz for motion measurement, and immediately when the charging state changes)

```
{"t":"tel","seq":17,"bat":82,"chg":0,"tilt":-2.4,"dist":143.5,"ir":2,"yaw":12.5,"mot":"fwd","box":1}
```

| Field | Meaning | Required |
|---|---|---|
| `bat` | Battery, % | yes |
| `chg` | Charger CHG/STAT output (0/1) | yes |
| `tilt` | Body tilt, degrees (0 = upright) | yes |
| `dist` | Distance sensor, cm (front-facing; distance to wall/station) | for direction, distance and charging tests |
| `ir` | 38 kHz receiver: 0 = none, 1 = left, 2 = centre, 4 = right (bitmask) | for the charging test |
| `yaw` | IMU heading, degrees, left turn positive | for turn tests |
| `box` | Box load sensor (0/1) | for the integrated task |
| `mot`, `v`, `dock`, `seq`, `ms` | Robot motion, voltage, docked, ping number, uptime | no |

For very simple firmware, `bat=82;chg=0;tilt=-2.4;dist=143` is also accepted.

## How tests are evaluated

Motion is measured from the robot's sensor data:

- **Forward/backward motion and distance travelled:** change in the distance sensor reading (changes during turns and sudden jumps are ignored).
- **Turns:** change in IMU yaw.
- **Recovering / fallen:** tilt angle.
- **Station:** IR beacon and distance sensor (≤ the station distance in settings).

| Test | Pass condition |
|---|---|
| Static Balance | Stays balanced for 30 s without falling |
| Robot Steering | 0.8–1.2 m in the commanded direction (60–120° for turns) |
| Charging | Starts not charging, finds the station by IR, CHG within 5 s of docking |
| Integrated Task | Box not dropped, waits ≥ 5 s, ≥ 0.8 m travelled, charging within 5 s at the station |

In every test the robot must also not fall, and the wireless link must not drop for more than 2 s.

The moment **Testi Başlat** (Start test) is pressed is the start timestamp. A test ends by itself (30 s elapsed, robot stopped, charging started, box dropped) or with **Testi Bitir** (End test). Cancelled tests are also saved as **KALDI** (failed).

**Record integrity:** each record is sealed with a SHA-256 hash covering the criteria, measurements, timestamped telemetry log and the previous record's hash. If a record is edited or deleted by hand, the app shows it as "modified" / "chain broken".

## Development

```
flutter pub get
flutter test          # unit tests for the evaluation logic
flutter run
```

Code layout: `lib/link` (connection + simulator), `lib/analysis` (motion detection from sensors), `lib/eval` (pass/fail rules), `lib/storage` (sealed records), `lib/report` (PDF), `lib/ui` (screens).
