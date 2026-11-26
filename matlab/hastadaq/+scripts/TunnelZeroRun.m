% TunnelZeroRun: a zeroing run: ONE test point at zero wind speed, zero incidence (alpha), zero yaw (beta).
% Saved as its own run (TestType "Zero"); every later test point refers to it so the force balance can be
% zeroed in post-processing. Do this at the start of each session and whenever the model or balance setup changes.
%
% THIS MOVES THE TUNNEL (wind to 0) AND THE MODEL (incidence and yaw to 0). Check the area is clear, then set
% CONFIRMED_AREA_CLEAR = true. Needs the model board and the operator console (not the gust vanes).

CONFIRMED_AREA_CLEAR = false;                  % <-- set true when the tunnel and model are clear

ModelIP    = "192.168.1.111";                   % the model's board (Serial Monitor prints it at boot)
OperatorIP = "192.168.1.61";                    % the balance PC running OHBControl (token: OHB_TOKEN)
SaveDir    = "C:\data\tunnel";                  % all runs are saved in folders under here

% how the model is set up: saved in every point's meta data
modelState = wt.tunnel.ModelState(Attachment="Rigid", WingtipsLocked=true);   % <-- fill in

rig = wt.tunnel.Rig();
rig.connectModel(ModelIP);
rig.connectOperator(OperatorIP);
results = wt.tunnel.runZero(rig, SaveDir=SaveDir, ModelState=modelState, SampleS=5, AreaClear=CONFIRMED_AREA_CLEAR);
fprintf("Zero run %d saved in %s\n", results.store.RunNumber, results.store.RunDir);
