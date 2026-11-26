# wt.hasta.DaqClient: guide for writing test scripts

`wt.hasta.DaqClient` is the MATLAB client for the HastaDAQ v2 board (SCPI over TCP, port 5025). This file is written so that another agent (or person) can write test scripts against it without reading the 1,400 lines of source. The doc comment at the top of each method in [`../+wt/+hasta/DaqClient.m`](../+wt/+hasta/DaqClient.m) is the detailed reference; [`README.md`](README.md) covers the whole package (GUI, test points, saved runs). Read **Safety** below before running anything.

## Safety (read first)

The board drives five real SBUS servos continuously. These calls can move surfaces: `setAngle`, `setSteady`, `setMix`, `setChannel` (trim / gains), `setExcitation(armed=true)` followed by `run` / `capture` / `fire` / a trigger edge, `enableControl`, `holdPitch`, `openLoopAtEquilibrium`. Rules for scripts:

* A script that moves anything starts with a `CONFIRMED_AREA_CLEAR = false` flag that stops it until a person sets it `true`, and says in its header comment that it moves surfaces.
* **Never run a moving script against the real board without being asked.** Test against `tools/FakeBoard.m` (below). Read-only calls (`identify`, `ping`, `getHealth`, every `get*`, `getEncoderDeg`) are safe on the real board.
* Leave the rig in a stated condition at the end: `hd.disarmExcitation()` (a bounded excitation stays ARMED after it ends), `hd.disableControl("all")`, and the surfaces where you say they are.
* **The board accepts one TCP client.** If a person has `wt.hasta.DaqGui` open on the same board, your client will be refused. UDP telemetry goes to whichever port was configured last; the GUI uses 5026, so use another port for your own `UdpStream`.
* **Never write to the user's MATLAB preferences or config file in a test.** `wt/runNumber`, `wt/encoderZero`, `wt/hastaBoardConfig` and `wt/hastaConfigFile` are real user state, and `matlab/hastadaq/config/hastadaq_config.json` is the saved zero/orientation/gain file under version control. In tests point `wt.hasta.BoardConfig.setFilePath(<scratch file>)` somewhere temporary, and restore the preferences afterwards (`getpref` creates a missing preference: check `ispref` first).

## Setup

```matlab
addpath("C:/git/HastaArduino/matlab/hastadaq");           % the +wt and +scripts packages
hd = wt.hasta.DaqClient("192.168.1.111");                  % board IP is printed in the serial monitor at boot
% hd = wt.hasta.DaqClient(ip, 5025, 10);                   % optional port and reply timeout (s)
```

Everything is called by its full package name (`wt.hasta.DaqClient`, `wt.hasta.HDCh.ElevL`). After the class changes in a running MATLAB, `clear classes` (an old `hd` keeps the old definition). `delete(hd)` or `clear hd` closes the connection. R2021a or later (uses `arguments` blocks and `Name=Value`).

## Conventions that apply to every method

* **Angles are degrees from centre.** Servo travel is +/-48.06 deg (`wt.hasta.DaqClient.MaxAngleDeg`); larger values error rather than clip.
* **Options not given are left unchanged** on the board (`NaN` / `[]` means "omitted"). Setters send only what you pass.
* **Booleans** are passed as MATLAB logicals (`enabled=true`); the client turns them into JSON `true`/`false`.
* **Surfaces** are `wt.hasta.HDCh` members: `Rudder, ElevR, ElevL, AilR, AilL` (column order of `ServoAngles`). A string with the member's name (`"ElevL"`) converts automatically. Several surfaces in one call are sent as **one command** so they move in the same SBUS frame.
* **Encoder ports** are numbered 1-5 (`ENC1`..`ENC5`). Defaults in the firmware: ENC1, ENC2 = MT6835; ENC3 = Orbis; ENC4, ENC5 = RM08. `port` defaults to 1 where it is optional.
* **Control loops** are `"pitch"` (ENC1), `"roll"` (ENC2) and `"yaw"` (ENC3). `axis` defaults to `"pitch"`, so older code still works.
* **The board forgets** encoder zeros, orientation, strain calibration, controller settings, surface gains and the soft-stop option on every reboot. `wt.hasta.BoardConfig` keeps them on the PC and `hd.applyConfig(cfg)` sends them (see below).
* **Errors** are normal MATLAB errors with an identifier: `DaqClient:boardError` (the board replied `ERR ...`; never retried), `DaqClient:noReply` (no reply after `MaxAttempts` tries), `DaqClient:busy` (a second call arrived while one was on the wire, i.e. from a timer or callback), `DaqClient:badAngle`, `DaqClient:badMix`, `DaqClient:timeout` (`waitForDone`), `DaqClient:badReply`.

## Method reference

All methods are on the handle `hd`. "Moves" = can move surfaces.

### Link

| Call | Returns / does |
|---|---|
| `hd.identify()` | the `*IDN?` string |
| `hd.ping()` | round-trip time in seconds; also a connection check |
| `hd.getHealth()` | struct: `uptimeS`, `resetReason`, `wifiConnected`, `rssi`, `freeHeap`, `connects`, `disconnects`, `wifiDrops`, `maxLoopMs`. `wt.hasta.DaqClient.formatHealth(h)` makes a one-line string |
| `hd.ReconnectCount`, `hd.LastHealth`, `hd.BoardIP`, `hd.Port` | read-only properties |
| `hd.TimeoutS` (20), `hd.MaxAttempts` (5) | settable; a dead board stalls a call for about `MaxAttempts * TimeoutS`, so set both low in tests |

### Surfaces (moves)

| Call | Notes |
|---|---|
| `hd.setAngle(surface, angleDeg)` | one angle for all, or one per surface. Sets trim and zeroes the excitation and loop gains of those channels |
| `hd.setSteady(surface, angleDeg, settleS=0)` | disarms the excitation, `setAngle`, waits `settleS` |
| `hd.setMix(surface, trimDeg=, excGain=, ctrlGain=, ctrlGainRoll=, ctrlGainYaw=)` | each option one value or one per surface; gains in [-1, 1] |
| `hd.setChannel(channel, excGain=, ctrlGain=, ctrlGainRoll=, ctrlGainYaw=, trimDeg=, chMin=, chMax=)` | one channel; `chMin/chMax` are raw SBUS counts 64..1984 |
| `hd.getChannel(channel)` | struct |

A surface's output is `trimDeg + excGain*excitation + ctrlGain*pitchLoop + ctrlGainRoll*rollLoop + ctrlGainYaw*yawLoop`. `ctrlGain` is the pitch-loop gain.

### Excitation (moves when triggered)

`hd.setExcitation(type, ...)`, `type` = `"sine" | "cosine" | "chirp" | "step" | "random" | "stepseq"`; options `freqHz`, `f0`, `f1`, `periodS`, `amplitudeDeg`, `cycles` (0 = until disarmed), `delayS`, `startOffsetS`, `durationS`, `dwells` (up to 16), `armed`. Arming moves nothing: the waveform starts at the next trigger (`run`, `fire`, `capture` or the trigger input pin), after `delayS`. Only surfaces whose `excGain` is non-zero follow it. `hd.getExcitation()` returns the struct (`active` is read-only). `hd.disarmExcitation()` always at the end.

### Control loops (moves)

| Call | Notes |
|---|---|
| `hd.setControl(axis=, Kp=, Ki=, Kd=, targetDeg=, outLimitDeg=, enabled=)` | error = encoder angle - `targetDeg`. Settings are remembered by the client |
| `hd.enableControl(axis)` | re-sends the remembered settings with the enable; warns (`DaqClient:controlSettingsLost`) if the board's differ. Refused by the board while the soft stop has switched loops off |
| `hd.disableControl(axis)` | `axis` = `"pitch"`, `"roll"`, `"yaw"` or `"all"` |
| `hd.getControl(axis)` | struct: `axis`, `port`, `kp`, `ki`, `kd`, `targetDeg`, `outLimitDeg`, `enabled` |
| `hd.holdPitch(targetDeg, surfaces=, ctrlGain=1, toleranceDeg=0.25, stableS=1, timeoutS=30)` | pitch loop on, waits to settle; returns `settled`, `pitchDeg`, `errorDeg`, `timeS` |
| `hd.openLoopAtEquilibrium(eq, surfaces=, excGain=0)` | freezes the surfaces at the angles averaged in capture `eq`, then disables the controller without a jolt |

A loop can only be enabled when its encoder port has a type set (`setEncoderType`); on a real board the firmware defaults give ENC1-5 a type, but `FakeBoard` starts with ENC2 and ENC3 as `"none"`, so call `hd.setEncoderType(3, "orbis")` first in fake-board tests. A loop whose encoder is not valid outputs 0. If the model runs away from the target the controller's sign is wrong: use `ctrlGain=-1` (and note that inverting an encoder flips the loop's feedback).

### Capture and data

| Call | Notes |
|---|---|
| `data = hd.capture(durationS, sampleHz=100)` | `run` + `waitForDone` + `readData`. Moves if an excitation is armed |
| `hd.run(durationS, sampleHz)` | arm and trigger now; returns immediately |
| `hd.arm(durationS, sampleHz)`, `hd.fire()` | arm, then trigger in software (or the trigger pin) |
| `s = hd.getStatus()` | `s.state` = `"ARMED"`, `"CAPTURING"` or `"DONE"` (DONE is also the idle state), plus `elapsedS`, `durationS`, `nSamples` |
| `s = hd.waitForDone(timeoutS=60)` | polls until DONE; call it after `run`/`fire`, not before |
| `data = hd.readData()` | the last finished capture as a `wt.hasta.DaqData` |

Limits: sample rate 1-200 Hz, duration up to 120 s, at most 3000 samples a capture (15 s at 200 Hz). Captures are held on the board and read back afterwards, so timing inside a capture is exact even if WiFi is slow.

### Encoders

| Call | Notes |
|---|---|
| `hd.getEncoderDeg(port=1)` | current angle; `NaN` for an empty port |
| `hd.getEncoders()` | struct array over ports 1-5: `port`, `type`, `valid`, `invert`, `deg`, `warning`, `fails`, `raw` |
| `hd.setEncoderType(port, type)` | `"none" \| "mt6835" \| "orbis" \| "orbis_mt" \| "rm08"` (ports 1-3 SPI, 4-5 SSI). Not remembered by the board |
| `hd.setEncoderInvert(port, tf)` | flips the sign of the reported angle; the saved zero stays valid. Refused while a loop uses that port |
| `hd.zeroEncoder(port=1)` | makes the current position 0; refused while a loop uses it |
| `hd.getEncoderZeroOffset(port=1)`, `hd.setEncoderZeroOffset(deg, port=1)` | the raw angle (0-360) that reads as 0, to save and re-apply |

### Strain gauges

`hd.setStrainCal(channel, gain, offset)` (channel 1 or 2): the board reports `gain * mV + offset` as the engineering value next to the raw mV (default gain 1, offset 0). `hd.getStrainCal()` returns a 2-element struct array (`channel`, `gain`, `offset`). The units text ("Nm") exists only in the GUI/config.

### Soft stop, trigger, UDP

| Call | Notes |
|---|---|
| `hd.getSoftStop()` | struct: `enabled`, `stopped`, `pinHigh`, `stopCount`, `disableLoops`, `loopsDisabled` |
| `hd.setSoftStop(enabled=, disableLoops=)` | `disableLoops=true`: a stop also switches all loops off and they stay off until enabled again (refused while stopped). Off at every board boot |
| `hd.setSoftStopEnabled(tf)` | older single-option form (bench rig with no loop fitted: `false`) |
| `hd.abort()` | halts and disarms the excitation now (same as a stop); loops and trim keep running |
| `hd.setTrigger(outPulseMs=, inEdge=)`, `hd.getTrigger()` | trigger out pulse length; trigger in edge `"rising"`/`"falling"` |
| `hd.setUdp(ip=, port=, rateHz=, enabled=)`, `hd.getUdp()` | configures the telemetry stream; receive it with `wt.hasta.UdpStream` |

### Saved configuration

```matlab
cfg = wt.hasta.BoardConfig.load();       % zeros, invert, ADC cal, loop gains, surface gains, stop option
report = hd.applyConfig(cfg);            % report.Applied / report.Skipped (string arrays)
```

`applyConfig` sends encoder orientation and zeros, strain calibration, the soft-stop option, then each loop's settings and the surface gains. Nothing moves and no loop is switched on. Loop and surface settings are skipped (listed in `report.Skipped`) when any loop is already enabled. Fields of `cfg` that are `NaN` were never saved and are not sent. To change and save: `cfg.invert([1 2 4]) = true; wt.hasta.BoardConfig.save(cfg);`.

## Data: `wt.hasta.DaqData`

One row per sample. From `capture`/`readData` (a bounded capture) or `UdpStream.recent` (live stream). Value class.

* Signals: `TimeMs`, `Adc1Mv`, `Adc2Mv`, `Adc1Eng`, `Adc2Eng` (calibrated), `EncoderDeg` (ENC1), `EncoderExtraDeg` (N x 4: ENC2..ENC5), `Accel`, `Gyro` (N x 3), `ExcitationDeg`, `ControlOutputDeg` (pitch loop), `ControlRollDeg`, `ControlYawDeg`, servo angles `RUDDER_Angle, ELEV_R_Angle, ELEV_L_Angle, AIL_R_Angle, AIL_L_Angle` (commanded angles).
* `StatusWord` (uint32) and decoded views: `SoftStopped`, `SoftStopEnabled`, `ExcitationArmed`, `ExcitationActive`, `EncoderValid` (N x 5), `LoopEnabled`, `LoopRunning`, `LoopSaturated` (N x 3, pitch/roll/yaw), `Capturing`, `StopDisablesLoops`, `LoopsStoppedBySoftStop`.
* Dependent: `Time` (s from the first sample), `NumSamples`, `ServoAngles` (N x 5, `HDCh` order).
* Methods: `Angle(surface)`, `mean()` (one row of averages), `ToTable()`, `ToStruct()`.
* Older firmware layouts (68, 84, 100 bytes) still parse; the new fields are then empty. Check `isempty(d.Adc1Eng)` before using them. Current layout is 104 bytes.

## Live telemetry: `wt.hasta.UdpStream`

```matlab
us = wt.hasta.UdpStream(5187);                                          % pick a port that is not 5026
hd.setUdp(ip=wt.hasta.localIpFor(hd.BoardIP), port=us.Port, rateHz=50, enabled=true);
pause(2);  us.poll();                                                    % poll() drains the socket into a ring buffer
d = us.recent(5);                                                        % DaqData of the last 5 s
hd.setUdp(enabled=false);  delete(us)
```

Prefer the stream to polling the board over TCP for angles and strain: every TCP query is a WiFi round trip and the board serves one TCP client. `us.latest()` is the newest sample.

## Recipes

**Safe read-only check of a real board**

```matlab
hd = wt.hasta.DaqClient(ip);
disp(wt.hasta.DaqClient.formatHealth(hd.getHealth()));
ports = hd.getEncoders();  disp(table([ports.port]', [ports.type]', [ports.valid]', [ports.deg]', VariableNames=["port" "type" "valid" "deg"]))
disp(hd.getSoftStop());  disp(hd.getControl("roll"));
```

**Start-up (what the GUI does on Connect)**

```matlab
hd.applyConfig(wt.hasta.BoardConfig.load());
```

**Steady point** (moves): `hd.setSteady([wt.hasta.HDCh.ElevL wt.hasta.HDCh.ElevR], 3, settleS=2); d = hd.capture(10, 100); row = d.mean();`

**Sine on the elevators** (moves)

```matlab
elev = [wt.hasta.HDCh.ElevL wt.hasta.HDCh.ElevR];
hd.setMix(elev, trimDeg=0, excGain=1, ctrlGain=0);
hd.setExcitation("sine", freqHz=1, amplitudeDeg=1, cycles=5, delayS=1, armed=true);
d = hd.capture(1 + 5 + 2, 100);
hd.disarmExcitation();
```

**Closed-loop step on one axis** (moves; the yaw encoder ENC3 must be set up, on the fake board `hd.setEncoderType(3, "orbis")`): `hd.setMix(wt.hasta.HDCh.Rudder, ctrlGainYaw=1); hd.setControl(axis="yaw", Kp=0.5, Ki=0.1, outLimitDeg=10, targetDeg=0); hd.enableControl("yaw"); hd.setControl(axis="yaw", targetDeg=3); d = hd.capture(10, 100); hd.disableControl("all");`

## Writing a test script: checklist

1. Header comment: what it does, what must be done first, and `THIS MOVES THE SURFACES` if it does. Parameters at the top with units in the names (`FreqHz`, `AmplitudeDeg`, `DurationS`).
2. `CONFIRMED_AREA_CLEAR = false` flag before any moving call.
3. Connect, then `applyConfig(BoardConfig.load())` unless the test deliberately sets its own values.
4. Do not poll the board in a tight loop. Use `capture`/`waitForDone` (0.2 s polls) or the UDP stream. Do not call `hd` from a timer or callback while the main code is also using it (`DaqClient:busy`).
5. Wrap the moving part so the rig ends in a stated state even on error: `try ... catch ME, hd.disarmExcitation(); hd.disableControl("all"); rethrow(ME); end`. Do not rely on `onCleanup` alone.
6. Save data with `save(file, "data")` into `data/` (not committed). `wt.runNum.increment()` supplies a run number for tunnel scripts.
7. For anything beyond a one-off, use the test-point classes and `wt.hasta.runTests` (README section "Test points") instead of loops of `hd.` calls.

## Testing without hardware: `tools/FakeBoard.m`

`FakeBoard` is a stand-in board (TCP 5025, UDP stream, the 104-byte sample, every command the client uses). Its physics is invented, so it only checks scripts and the client, not the rig. It accepts one client at a time.

```matlab
addpath("C:/git/HastaArduino/matlab/hastadaq", "C:/git/HastaArduino/matlab/hastadaq/tools");
fb = FakeBoard();                                   % TCP port 5025; FakeBoard(Port=5099) to change it
hd = wt.hasta.DaqClient("127.0.0.1", 5025, 3);      % short timeout
d = hd.capture(2, 50);                              % returns synthetic data
fb.LoopClosed = false;                              % simulate the soft-stop loop opening
disp(fb.Log(end-5:end))                             % every command the board received
delete(hd); delete(fb)
```

Run a script headless with `matlab -batch "run('C:/path/to/test.m')"` (Windows-style `C:/` paths; an exit code other than 0 means an error). A batch run that leaves `MATLABWindow.exe` processes behind should be cleaned up: `Get-Process MATLABWindow` and stop only your own. Do not use UDP port 5026 or TCP port 5025 on a machine where the user's GUI is connected to a real board: use another UDP port, and the fake board on 5025 only if no real session needs it (otherwise `FakeBoard(Port=5099)` and the matching client port).

Things worth asserting in a client test: after `setAngle`, `getChannel(...).trimDeg` equals the angle and `excGain == 0`; after `enableControl("roll")`, `getControl("roll").enabled` is true and `LoopEnabled(end, 2)` is true in the stream; `setSoftStop(disableLoops=true)` then `fb.LoopClosed = false` switches enabled loops off and a following `enableControl` errors with `DaqClient:boardError`; `applyConfig` leaves `report.Skipped` empty on a fresh fake board.

## Known limits and pitfalls

* One TCP client at a time on the real board; a second connection is refused.
* WiFi can stall for seconds; the client retries, and after a missed reply it re-synchronises the socket instead of reconnecting. Persistent `noReply` errors with a healthy ping usually mean another client holds the board or the link is poor (`getHealth().rssi`, `maxLoopMs`).
* `run` and `fire` are not blindly re-sent (the client checks `STATUS?` first); `fire` can raise `DaqClient:unverified` when it cannot tell whether the board is capturing.
* `setEncoderType`, orientation, zeros and strain calibration live in board RAM only.
* Hardware-unverified at time of writing: the status word on a live board, the soft-stop disable-loops option, the three loops with inverted encoders, strain calibration. Treat their first real-board run as a bench test, not a regression test.
