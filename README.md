# Robot Remote — Mobile App

Mobile monitoring, manual control and test evaluation app for the two-wheeled home patient-support robot (Flutter, Android/iOS).

The app's own screens are in Turkish; the tab and button names below are given as they appear in the app.

## Install

Download [`RobotIzleme.apk`](RobotIzleme.apk) to an Android phone and open it. Allow installing from that source when Android asks.

## Screens

| Tab | Contents |
|---|---|
| **Panel** | Live robot state (balancing / moving / turning / recovering / fallen), battery, charging, tilt gauge, distance sensor, 38 kHz IR station beacon, IMU heading |
| **Kontrol** | Hold-to-drive (forward, back, turn left, turn right). Releasing the button stops the commands |
| **Testler** | The 4 tests from the specification, judged by the phone camera, automatic pass/fail, tamper-evident records, PDF reports |

Connect to the robot from the status pill at the top right: **Wi-Fi** (WebSocket or TCP), **Bluetooth LE** (Nordic UART / HM-10), or the built-in **Simülatör** to try the app without hardware.

## Robot ↔ app protocol

Every message is a single line of JSON ending with `\n`.

**App → robot**

```
{"t":"ping","seq":17}            every second (1 Hz)
{"t":"cmd","c":"fwd"}            fwd | back | left | right
{"t":"test","ev":"start","task":"charging"}   informational, can be ignored
```

During manual driving, the command is repeated every 200 ms while the button is held. **The robot must stop by itself if it receives no command for 500 ms.** This is a safety rule. There is no separate stop or dock command.

**Robot → app** (in reply to every ping; preferably 5 Hz for motion measurement, and immediately when the charging state changes)

```
{"t":"tel","seq":17,"bat":82,"chg":0,"tilt":-2.4,"dist":143.5,"ir":2,"yaw":12.5,"mot":"fwd"}
```

| Field | Meaning | Required |
|---|---|---|
| `bat` | Battery, % | yes |
| `chg` | Charger CHG/STAT output (0/1) | yes |
| `tilt` | Body tilt, degrees (0 = upright) | yes |
| `dist` | Distance sensor, cm (front-facing; distance to wall/station) | no (shown on Panel) |
| `ir` | 38 kHz receiver: 0 = none, 1 = left, 2 = centre, 4 = right (bitmask) | no (shown on Panel) |
| `yaw` | IMU heading, degrees, left turn positive | no (shown on Panel) |
| `mot`, `v`, `dock`, `seq`, `ms` | Robot motion, voltage, docked, ping number, uptime | no |

For very simple firmware, `bat=82;chg=0;tilt=-2.4;dist=143` is also accepted.

## Camera markers

Tests are judged by the phone camera, using three ArUco markers (dictionary `DICT_5X5_1000`, read with OpenCV). All three lie flat and face up:

| ID | Placed on | Size |
|---|---|---|
| 917 | Top of the robot (printed top edge towards the robot's front) | 5 cm |
| 919 | Top of the medicine box, which sits on the robot | 3.5 cm |
| 918 | Top of the charging station | 5 cm |

Hold the phone 1–1.5 m high, angled 45–60° down, so all markers are in view. The floor plane is taken from the station marker, so there is no setup or calibration step. Markers with other IDs (e.g. other teams') are ignored.

## How tests are evaluated

Motion is measured from the markers:

- **Position and distance travelled:** robot marker position on the floor.
- **Turns:** robot marker heading, followed from start to end.
- **Tilt / fallen:** robot marker lean (robot `tilt` is used only while the marker is not visible).
- **Latched to station:** robot within 20 cm of the station marker (adjustable in settings) and still for 2 s.

| Test | Pass condition |
|---|---|
| Static Balance | Stays balanced for 30 s without falling, ends ≤ 20 cm from start |
| Robot Steering | 0.8–1.2 m in the commanded direction (60–120° for turns) |
| Charging | Camera only: robot latches to the station |
| Integrated Task | Camera only: moves ≥ 30 cm, waits balanced ≥ 5 s, latches to the station |

In every test the robot must not fall and the robot marker must be seen in at least 60 % of frames. Static Balance and Robot Steering also need the wireless link (no gap over 2 s). Charging and Integrated Task use no robot data and send no commands; the station marker must be visible.

The moment **Testi Başlat** (Start test) is pressed is the start timestamp. A test ends by itself (30 s elapsed, robot stopped, robot latched) or with **Testi Bitir** (End test). Cancelled tests are also saved as **KALDI** (failed).

**Record integrity:** each record is sealed with a SHA-256 hash covering the criteria, measurements, timestamped telemetry log and the previous record's hash. If a record is edited or deleted by hand, the app shows it as "modified" / "chain broken".

## Development

```
flutter pub get
bash tool/test.sh     # unit tests (skips the native OpenCV build on the host)
flutter run
```

Code layout: `lib/link` (connection + simulator), `lib/vision` (camera + ArUco), `lib/analysis` (marker pose → motion), `lib/eval` (pass/fail rules), `lib/storage` (sealed records), `lib/report` (PDF), `lib/ui` (screens).
