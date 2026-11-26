% TunnelGustSeries: one-minus-cosine gusts at N frequencies and M amplitudes, at each incidence (alpha) / yaw (beta).
% At each alpha/beta a STEADY point is taken first (5 s of operator console + model data: the model state and
% tunnel condition the gusts start from), then each gust is run: the gust vanes are armed, the model capture
% is armed and fired, and the model's TRIG_OUT pulse triggers the vanes in hardware. The model's full time
% history is saved for each gust (start delay + one gust period + tail). Each gust point refers to its steady
% point (Meta.SteadyRef) and to the latest zero run (Meta.ZeroRef: take one with scripts.TunnelZeroRun).
%
% THIS MOVES THE TUNNEL, THE MODEL AND THE GUST VANES. Set CONFIRMED_AREA_CLEAR = true once everything is clear.
% Needs all three: the model board, the operator console and the gust vanes (calibrated, drives enabled,
% state READY; sort that out in the vane web HMI first). The model board's TRIG_OUT must be wired to the
% vanes' trigger input; a gust the vanes did not receive is stopped and its point flagged Meta.Valid = false.

CONFIRMED_AREA_CLEAR = false;                  % <-- set true when the tunnel, model and vanes are clear

ModelIP    = "192.168.1.111";
OperatorIP = "192.168.1.61";                    % token: the OHB_TOKEN environment variable
GustURL    = "http://192.168.1.108:8080";       % the gust vane HMI server
SaveDir    = "C:\data\tunnel";

WindSpeedMs   = 25;
IncidenceDegs = [0 4];                           % alpha values
YawDegs       = 0;                               % beta values
FrequenciesHz = [0.2 0.5 1 2];                   % N gust frequencies: a gust lasts 1/f seconds
AmplitudesDeg = [2 5];                           % M gust amplitudes (vane deflection, deg)
StartDelayS   = 1;                               % vanes hold at zero this long after the trigger (steady window in the record)
TailS         = 3;                               % model capture continues this long after the gust ends
SteadyS       = 5;                               % the steady sample before the gusts at each alpha/beta
GapS          = 5;                               % pause between gusts
ControllersOn = strings(1, 0);                   % e.g. ["pitch"] for a free-to-pitch model

modelState = wt.tunnel.ModelState(Attachment="FreePitch", WingtipsLocked=true);   % <-- fill in

rig = wt.tunnel.Rig();
rig.connectModel(ModelIP);
rig.connectOperator(OperatorIP);
rig.connectGust(GustURL);
results = wt.tunnel.runGustSeries(rig, SaveDir=SaveDir, Name="GustSeries", ModelState=modelState, ...
    WindSpeedMs=WindSpeedMs, IncidenceDegs=IncidenceDegs, YawDegs=YawDegs, ...
    FrequenciesHz=FrequenciesHz, AmplitudesDeg=AmplitudesDeg, StartDelayS=StartDelayS, TailS=TailS, ...
    SteadyS=SteadyS, GapS=GapS, ControllersOn=ControllersOn, AreaClear=CONFIRMED_AREA_CLEAR);
fprintf("Run %d: %d points saved in %s\n", results.store.RunNumber, numel(results.points), results.store.RunDir);
bad = ~arrayfun(@(p) p.Meta.Valid, results.points);
if any(bad), fprintf("%d point(s) flagged invalid: see Meta.Notes.\n", nnz(bad)); end
