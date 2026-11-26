% TunnelSteadySweep: at ONE wind speed, cycle through a list of incidence (alpha) and yaw (beta) values.
% At each point, for 5 s: (a) the operator console samples the load cells, (b) the model board records and its
% data is averaged over the same time. Each point is saved as a wt.tunnel.TestPoint (meta data, operator
% data, model time history and averages) in one run folder under SaveDir; load them with
%   [points, info] = wt.tunnel.loadRun(runDir);  T = points.ToTable();
% Take a zero run first (scripts.TunnelZeroRun): every point refers to the latest one.
%
% THIS MOVES THE TUNNEL AND THE MODEL (wind speed, incidence, yaw, and the model's control loops if you list
% any in ControllersOn). Set CONFIRMED_AREA_CLEAR = true once everything is clear.

CONFIRMED_AREA_CLEAR = false;                  % <-- set true when the tunnel and model are clear

ModelIP    = "192.168.1.111";
OperatorIP = "192.168.1.61";                    % token: the OHB_TOKEN environment variable
SaveDir    = "C:\data\tunnel";

WindSpeedMs   = 25;                              % held for the whole sweep
IncidenceDegs = [-4 0 4 8];                      % alpha values (inner loop)
YawDegs       = [-5 0 5];                        % beta values (outer loop)
SampleS       = 5;                               % operator and model sample time at each point
SettleS       = 3;                               % wait after each move before sampling
ControllersOn = strings(1, 0);                   % e.g. ["pitch" "yaw"] for a free-to-pitch/yaw model (gains from the board)

modelState = wt.tunnel.ModelState(Attachment="Rigid", WingtipsLocked=true);   % <-- fill in

rig = wt.tunnel.Rig();
rig.connectModel(ModelIP);
rig.connectOperator(OperatorIP);
results = wt.tunnel.runSteadySweep(rig, SaveDir=SaveDir, Name="SteadySweep", ModelState=modelState, ...
    WindSpeedMs=WindSpeedMs, IncidenceDegs=IncidenceDegs, YawDegs=YawDegs, SampleS=SampleS, SettleS=SettleS, ...
    ControllersOn=ControllersOn, ReturnToZero=false, AreaClear=CONFIRMED_AREA_CLEAR);
fprintf("Run %d: %d points saved in %s\n", results.store.RunNumber, numel(results.points), results.store.RunDir);
% wind down here (after the data is saved) if you want:  rig.Ohb.SetWindSpeed(0, blocking=true);
