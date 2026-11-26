# Tunnel tests: model + operator console + gust vanes (`wt.tunnel`)

The `wt.tunnel` package runs tests that use three separate pieces of software together:

| Piece | Class | Provides |
|---|---|---|
| the model (this repo) | `wt.hasta.DaqClient` | model data, control loops, excitation, capture, `TRIG_OUT` |
| the operator console | `wt.OHBControl` (WtControl toolbox, `tbx`) | tunnel speed, incidence (alpha), yaw (beta), load-cell samples |
| the gust vanes | `GustVaneClient` (GustVaneHMIServer, `matlab`) | arm / soft stop a gust through the HMI server's REST API |

`wt.tunnel.paths()` (called automatically) puts the WtControl `tbx` and GustVaneHMIServer `matlab` folders on the path when they sit next to this repository (`C:\git\WtControl`, `C:\git\GustVaneHMIServer`); override with the environment variables `WT_TBX_DIR` and `GUSTVANE_MATLAB_DIR`. The older single-tunnel framework (`wt.hasta.runTests`, `testtype.*`) is untouched; `wt.tunnel` is the common layer for these three-way tests.

## Quick start

```matlab
wt.tunnel.TunnelGui()                          % interactive panel
scripts.TunnelZeroRun                          % 1. zero run (wind off, alpha 0, beta 0)
scripts.TunnelSteadySweep                      % 2. one wind speed, list of alpha / beta
scripts.TunnelGustSeries                       % 3. 1-cos gusts, N frequencies x M amplitudes, at each alpha / beta
```

Each script has its parameters at the top and a `CONFIRMED_AREA_CLEAR = false` flag: **they move the tunnel, the model and the gust vanes**, so nothing runs until you set it true. The scripts are thin: the work is in `wt.tunnel.runZero`, `runSteadySweep` and `runGustSeries`, which take a `wt.tunnel.Rig` so they can be run (and tested) against stand-ins.

## The interactive panel (`wt.tunnel.TunnelGui`)

Opens maximised. **Area clear** (top left) must be ticked before anything that moves the tunnel, model or vanes; **ABORT everything** (top right) soft-stops the vanes, aborts the model's excitation and switches its controllers off, and is never blocked.

* **Connections**: model IP, operator IP + token (or `OHB_TOKEN`), gust vane URL. Each connects independently; the others can stay off.
* **Model**: lamps and Enable / Disable per loop (pitch ENC1, roll ENC2, yaw ENC3) and ENABLE ALL / Disable all; Kp, Ki, Kd, target and output limit of the selected loop; arm / disarm the model's own excitation; abort; re-send the saved board config; Refresh status.
* **Operator**: speed, incidence, yaw: a **Set** button for each, **Set all three** (all started together, polled every second until settled), Read now, wind off. The Model tab also has servo angle boxes (Set / Set all / Centre all / Read from board). **Take steady point** (operator console and model sampled together for the Sample time, saved), **Take ZERO point** (wind off, alpha 0, beta 0), or an operator-only sample that is not saved. The sample table shows the console's values.
* **Gust**: type (one-minus-cosine, sine, chirp, turbulence), amplitude, frequency, start delay, ...; **Arm gust only**, **Soft stop vanes**, vane status; **RUN GUST** arms the vanes, arms the model capture and fires it. The last capture is plotted.
* **Run**: save folder, run name, model state (attachment, wingtips), the points taken so far.

Points are saved the moment they are taken. A run (and its run number) starts the first time you save, or with **New run**.

## Numbers, runs and references

* **Run number**: `wt.runNum.increment()`, one per script run / GUI session (a `wt.tunnel.RunStore` takes it when created).
* **Test number**: `wt.testNum` (`get`, `set`, `increment`), a MATLAB preference like the run number (`wt` / `testNumber`). Each test point takes the next one, so it is unique across all runs. `Meta.PointIndex` is the 1, 2, 3 ... position inside the run. Set it back with `wt.testNum.set(0)` if you want to restart.
* **Zero reference** (`Meta.ZeroRef`): the zero run is a run of its own with one `Zero` point (`scripts.TunnelZeroRun`). The newest one is recorded in `<SaveDir>/LatestZero.json` and every later point's `Meta.ZeroRef` (run number, test number, file, time) refers to it. Nothing is subtracted at acquisition.
* **Steady reference** (`Meta.SteadyRef`): a `Steady` point refers to itself; each `Gust` point refers to the latest `Steady` point of its run, the steady state and tunnel condition it started from. `Zero` points have none.

## What is saved

`<SaveDir>/Run0042_<Name>_<yyyyMMdd_HHmmss>/` holds:

* `Run0042.mat`: variables `info` (run number, name, type, folder, start/finish times, model state, the board's settings at the start, code versions) and `points` (array of `wt.tunnel.TestPoint`), rewritten after every point;
* `Point_000123.mat`: one file per point (variable `point`), written as it is taken, so a crash loses nothing.

Load with `[points, info] = wt.tunnel.loadRun(folder)` (falls back to the point files if the run file is damaged) and `points.ToTable()` for one row per point (meta, condition, operator averages, model averages).

A `wt.tunnel.TestPoint` holds:

| Property | Contents |
|---|---|
| `Meta` (`wt.tunnel.Meta`) | `RunNumber`, `TestNumber`, `PointIndex`, `TestType` (`Zero`/`Steady`/`Gust`), `Name`, `Datetime`, **`SaveDir`** (the run folder), `Filename`, `RootDir`, `Condition` (requested speed / incidence / yaw), `ModelState`, `ZeroRef`, `SteadyRef`, `Parameters` (sample times, achieved condition read from the console, gust capture settings), `Notes`, `Valid`, `Software` |
| `Meta.ModelState` (`wt.tunnel.ModelState`) | `Attachment` (`Rigid` / `FreePitch` / `FreePitchYaw` / `FreePitchRollYaw`), `WingtipsLocked`, `Extra` (free struct), `Notes` |
| `Operator` (`wt.OHBData`) | the operator console's average over the sample: loads and standard deviations, speed, pressure, temperature, model AoA / yaw, time (all NaN for gust points: the console only returns averages) |
| `Model` (`wt.hasta.DaqData`) | the model's full time history (all encoders, strain, IMU, servo angles, status word, ...) |
| `ModelMean` | the model data averaged over the sample window (for a gust, over the pre-gust window) |
| `Gust` | the gust set-points and the vane status after arming and at the end (`[]` otherwise) |
| `Board` | the model's controller settings and soft-stop state when the point was taken |

## How a gust point runs

1. Apply the condition (if given), then check the vanes are `READY` (homing them if they are `HOMING_READY`) with drives enabled.
2. Disarm the model's own excitation; arm the gust on the vanes (`GUST_ARMED` is checked, else the PLC's warning is raised).
3. Arm the model capture (`StartDelayS + gust duration + TailS`, at up to `SampleHz`, limited so it fits the board's 3000-sample buffer) and **fire** it. The firing starts the capture and pulses `TRIG_OUT`, which triggers the vanes in hardware, so both start together: no software trigger reaches the PLC.
4. Wait for the capture to finish and for the vanes to return to `READY`.
5. If the vanes are still `GUST_ARMED`, the trigger did not reach them: they are soft-stopped and the point is saved with `Meta.Valid = false` and an explanation in `Meta.Notes`. A vane fault or an unexpected state is flagged the same way.

A one-minus-cosine gust of frequency *f* is taken to last 1/*f* s (`GustSpec.gustDurationS`). The vanes hold at zero for `StartDelayS` after the trigger, so the start of the record is the steady state.

## Testing without hardware

`tools/FakeBoard.m` (model), `tools/FakeOhb.m` (operator console) and `tools/FakeGust.m` (vanes) stand in for the three pieces; `FakeBoard.OnTrigger = @() gv.hardwareTrigger()` plays the part of the `TRIG_OUT` wire.

```matlab
addpath("matlab/hastadaq", "matlab/hastadaq/tools");
testTunnel          % classes, store, references, gust sync, the three run functions
testTunnelGui       % drives the panel and saves a screenshot of each tab in %TEMP%\tunnel_gui_shots
```

Both use TCP 5099 and a temporary folder, and put the run / test number preferences back. The checks are of this code only: they say nothing about the real rig.

## Notes and assumptions

* Connecting to the model through the Rig sets the board's `TRIG_OUT` pulse width to `Rig.TriggerPulseMs` (default 100 ms; the board's own default is 2 ms, too short for the vane PLC's 10 ms scan). It is not saved on the board: it applies for as long as the board stays powered.
* Connecting to the operator console also calls `ohb.openLogFile()` (the server rotates to a new log file), because the console only returns a sample once a log file is open.
* The operator sample is started with `ohb.sample(t)` (returns at once) while the model records; the point then waits (up to `OperatorTimeoutS`, 30 s) for `readLastSample` to change. If it never does, the point is saved with `Valid = false`.
* **Who sets incidence and yaw.** Each is set either by the operator console (the sting moves) or by the model's own control loop. `ModelState.PitchSetBy` / `YawSetBy` (`"Operator"` / `"Model"`; default from the attachment: `Rigid` is Operator for both, any free pitch is Model for incidence, `FreePitchYaw` and `FreePitchRollYaw` are Model for yaw) choose; the Operator tab has an "Incidence set by" / "Yaw set by" dropdown for each. For a model-set axis the requested value is the loop target in degrees: the console's incidence/yaw is never set or read (a free axis reads 9999) and operator yaw is left alone. The loop must already be enabled (Model tab, or `ControllersOn`), else `wt:tunnel:loopOff`; the axis has arrived when the model's own encoder (ENC1 pitch, ENC3 yaw) is within 0.5 deg of the target for 2 s (`ModelTolDeg`, `ModelHoldS`), and times out with an error after 60 s (`ModelTimeoutS`). `Meta.Condition` holds the requested values, `Meta.Parameters.PitchSetBy` / `YawSetBy` say who set them, and `Meta.Parameters.Actual` the achieved angles (the model's for a model-set axis).
* Moving to a condition starts speed, incidence and yaw together without waiting, then polls the console once a second until all have settled (the wind must have finished ramping; an angle axis that stops short is accepted with a warning). Nothing orders the axes, so the model can move while the wind is still changing. `TestRunner` remembers the last condition it applied and skips the console reads when the same one is asked for again (`applyCondition(..., Force=true)` re-applies). The Operator tab can also set speed, incidence or yaw on their own.
* The gust vane URL defaults to `http://192.168.1.108:8080` (the HMI server on site); the vane client is taken from the GustVaneHMIServer repository. The vane client's REST calls have not been run against the real rig.
* Hardware-unverified: everything here has only been run against the three fakes. First use on the rig should be supervised, starting with the Connections tab, read-only buttons, then a zero run.
