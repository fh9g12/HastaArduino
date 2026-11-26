# HastaDAQ_v2 bring-up checklist (REV A boards)

Order matters: each stage assumes the one before passed. Tick items as you go and note the result beside them. Detail for each item is in `docs/FIRMWARE_OUTSTANDING.md` and `docs/PCB_BRIEF.md`. Nothing here has run on the boards yet.

**Safety:** servos unplugged (J7 empty) and the model clear of anything that moves until stage 7. Supply 12 V nominal, **20 V absolute max**, current limit about 3 A. No fuse on the board.

## 0. Before power
- [ ] Visual inspection of both boards; Pico fitted last (the 12 bottom-mounted parts R1-R7, R9-R11, R15, D3 are under it).
- [ ] Ohm-check: `+12V`, `+5V`, `+3V3`, `VSERVO` each not shorted to GND.
- [ ] Jumpers: J9 (TRIG_OUT pull-up) no shunt for now. R14 unfitted. Gauge board ADS #2 ADDR0 jumper bridged.
- [ ] Loom J2 to gauge J1 is 1:1 (GND, +5V, SDA, SCL); keyed or marked correctly. **Pin 2 is 5 V: never plug a Qwiic cable in.**
- [ ] `HastaDrivers/src/secrets.h` has WiFi credentials; RM2 cabled to the Pico SP/CE connector.

## 1. Power, no firmware dependence
- [ ] USB only: Pico enumerates. (`+5V` is not live from USB alone; expected.)
- [ ] 12 V in, current limit about 3 A, watch the idle current.
- [ ] Measure: `+5V` (C3 / D1), `+5V_VSYS` at Pico pin 39 (about 0.3-0.5 V below `+5V`), `+3V3` at pin 36, `VSERVO` = 8.4 V (C2).
- [ ] BabyBuck starts: it needs about 6.2 V in, so check behaviour at the supply you actually use.
- [ ] Gauge board `+3V3` (MCP1700 output) is 3.3 V.

## 2. Flash and boot
- [ ] Build `HastaDAQ_v2` (target `pimoroni_pico_plus_2w` is the one the docs compiled with; record whether `pimoroni_pico_plus_2` also runs) and flash.
- [ ] Serial monitor shows: boot reset reason, `ENC1..ENC5` types, ICM20649 found, ADS #1 and #2 found, `[WiFi] Connected, IP=...`, SCPI listening.
- [ ] If ADS #2 is not found, read the I2C scan output and note the real address (owner says 0x44, so ADS #2 should be found at boot).
- [ ] If the IMU is not found: check J1 order (GND, 3V3, SDA, SCL).
- [ ] Put the IP into the MATLAB scripts.

## 3. Link
- [ ] `hd = wt.hasta.DaqClient(ip)` prints `*IDN?` = `HastaDAQ-v2`.
- [ ] `hd.ping()`, `hd.getHealth()`: reset reason, RSSI, `maxLoopMs` (note the value; it is the baseline for the "no reply" problem).

## 4. Sensors on the bench
- [ ] ADC1/ADC2: with gauges (or a half-bridge stand-in) connected, readings are sensible and respond to a load.
- [ ] IMU: accel about 9.8 m/s^2 total, gyro near 0 when still.
- [ ] `DATA?` via `hd.capture(5,100)` parses (104-byte layout: `EncoderExtraDeg` populated, NaN for empty ports; `Adc1Eng`/`Adc2Eng` equal the mV until `setStrainCal`; `ControlRollDeg`/`ControlYawDeg`; `StatusWord` and its decoded views `SoftStopped`, `EncoderValid`, `LoopEnabled`, `LoopRunning`, `LoopSaturated`).
- [ ] Strain calibration: `hd.setStrainCal(1, gain, offset)`; the `Adc1Eng` column follows. The GUI's Strain gauges tab saves it to the config file and sends it on Connect.

## 5. Encoders, one at a time
Send `ENCCONFIG` per port (it is not persistent) or edit `ENC_DEFAULT_TYPES`, then use `ENCODERS?`.
- [ ] **ENC1 MT6835:** angle follows the shaft; `ZERO`, `ZEROOFFSET?`, `ZEROOFFSET <deg>` round trip.
- [ ] **ENC2 MT6835** (second device on the shared MISO): ENC1 still reads correctly with ENC2 added (scope MISO when idle if either misbehaves).
- [ ] **ENC3 Orbis:** `valid:true`. If garbage, try SPI mode 3 (then 0) in `OrbisEncoder.h`. Check the status/warning bits and `fails` count.
- [ ] **ENC4/ENC5 RM08:** scope `SSI_CLK` (GP17, idles high) and `SSI1_DATA` first; then `valid:true` and the angle follows the shaft. If garbage, try the other clock edge or `SSI_CLOCK_HZ` of 1 MHz or lower. Unplugged line must report `valid:false`.
  - **Wiring (found at bring-up, 2026-11-23):** with the encoder wired through the LDB02 the CLK and DATA lines arrive swapped, so the SSI cable/plug must cross them (the header pins stay J6/J11: 1=3V3, 2=GND, 3=CLK, 4=DATA). A swap cannot be done in firmware: `SSI_CLK` (GP17) is one net shared by both headers and the data lines are separate inputs. Symptom when wrong: `ENCODERS?` shows `raw` = `0xFFFFFFFF` with `fails` rising. Both RM08 ports then read valid once the cable is crossed.
- [ ] Each encoder reads at 100 Hz or better (check the repeat rate in a capture).
- [ ] **Orientation:** ENC1, ENC2 and ENC4 turn the wrong way round. Tick Invert for them on the GUI's Encoders tab (or `hd.setEncoderInvert(p, true)`); it is saved in `matlab/hastadaq/config/hastadaq_config.json` and re-sent on every Connect. A saved zero stays valid when the orientation changes. Inverting ENC1/ENC2/ENC3 flips the sign of the feedback in its control loop, so recheck the loop sign (stage 8) after changing it.
- [ ] **Zeros:** zero each encoder at the model's zero position, then "Save zero" per port on the Encoders tab (all five go in the config file, with a `.bak` of the previous file). Reboot the board and reconnect: the zeros come back by themselves.

## 6. Triggers and soft stop
- [ ] **Power-up glitch on TRIG_OUT:** scope the cable pin while the board powers up; note the pulse width.
- [ ] TRIG_OUT: a `FIRE` pulse is a positive pulse on the cable, width equals `outPulseMs`. Try J9 on 3V3 and then 5V only if the receiver needs it.
- [ ] TRIG_IN: a rising edge on the cable fires an armed capture (`ARM`, then drive the input). Repeat with `inEdge:"falling"`. Check at 3.3 V (weakest case for the FOD817A) and at the highest voltage you will use.
- [ ] **Soft stop (GP16):** `SOFTSTOP?` with the loop closed shows `stopped:false` after about 50 ms; open the loop (or cut the cable): `stopped:true`. With a loop fitted, `EXCITE armed:true` stays disarmed while open. With **no** loop fitted the board stays stopped, so use `SOFTSTOPCONFIG {"enabled":false}` for bench work.
- [ ] `ABORT` disarms an active excitation.
- [ ] **Stop switches the controllers off (optional):** tick "A stop also switches the controllers OFF" on the Control tab (or `hd.setSoftStop(disableLoops=true)`). It is kept in the config file and sent on every Connect. With loops enabled, open the stop loop: all three loops go off, the status shows it, and enabling them is refused until the loop is closed again.

## 7. Servos (SBUS), only when 1-6 pass
- [ ] Fit ONE servo, small command (`hd.setAngle(...)` a few degrees), confirm it moves and the direction.
- [ ] Check the end-points +/-48 deg reach the servo stops (the 0.625 us per count factor is assumed).
- [ ] Add the remaining servos; check `VSERVO` sag and the supply current at the largest move.
- [ ] Confirm `CHANNEL_DEFS` order matches the physical surfaces.

## 8. Control loop and excitation (model clear, soft stop fitted)
- [ ] Controller sign: small target step, confirm the error shrinks (`ctrlGain = -1` if it runs away).
- [ ] **Three loops:** pitch (ENC1), roll (ENC2), yaw (ENC3). Each has its own Kp/Ki/Kd, target and output limit (`hd.setControl(axis="roll", ...)`), and each surface takes a share of each loop through `ctrlGain` (pitch), `ctrlGainRoll`, `ctrlGainYaw` (the GUI's gain table on the Control tab). Check one loop at a time: the roll loop with the ailerons (opposite signs left/right), yaw with the rudder, then a loop with another already running. A loop whose encoder is not reading outputs 0.
- [ ] Excitation sine/chirp/step with `ARM`, `FIRE`, `STATUS?`, `DATA?`; soft stop halts it mid-run while trim and control continue.

## 9. SBUS IN (when the pass-through exists)
- [ ] With no receiver, read the idle level of GP1; if it floats or sticks near 2 V, fit R14 = 4.7 k (not 10 k; RP2350 erratum E9).
- [ ] With the Futaba R3008SB on J10, confirm 100 kbaud 8E2 frames (inverted) arrive.

## 10. Soak
- [ ] 30+ minute run with a capture loop and the UDP stream; record `SYS?` before and after (uptime, `wifiDrops`, `maxLoopMs`, free heap).
- [ ] Lengthened gauge loom: check I2C edges before relying on it.

## Record
Date, firmware commit, board serial/revision, the real ADS #2 address, SPI mode that worked for the Orbis, SSI clock/edge that worked, and any wiring or silkscreen errors found.
