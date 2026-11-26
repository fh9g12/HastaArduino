function results = runSteadySweep(rig, opts)
%WT.TUNNEL.RUNSTEADYSWEEP At one wind speed, steady samples over a list of incidence and yaw values.
%   results = wt.tunnel.runSteadySweep(rig, SaveDir=dir, WindSpeedMs=25, ...
%                 IncidenceDegs=[-4 0 4 8], YawDegs=[-5 0 5], ModelState=ms, AreaClear=true);
%
%   At each (yaw, incidence) the tunnel/model moves there, settles, then for SampleS seconds:
%     a) the operator console takes a sample (load cell data: its average and standard deviations),
%     b) the model board records at SampleHz, and the model data is averaged over the same time.
%   Each is saved as one TestType "Steady" test point (wt.tunnel.TestPoint: meta data, operator data,
%   the model's time history and its average) in one run folder (see wt.tunnel.RunStore). Yaw is the
%   outer loop, incidence the inner one, so the slower yaw axis moves least. Every point refers to the
%   latest zero run (Meta.ZeroRef): take one first with wt.tunnel.runZero.
%
%   THIS MOVES THE TUNNEL AND THE MODEL. AreaClear must be true.
%
%   Options: SaveDir (required), Name ("SteadySweep"), WindSpeedMs (required), IncidenceDegs,
%   YawDegs (required lists), ModelState, SampleS (5), SampleHz (100), SettleS (3),
%   ControllersOn (strings of "pitch" "roll" "yaw": enabled before the first point and switched off at
%   the end; their gains and targets are whatever is on the board, e.g. from the saved config),
%   ApplyBoardConfig (true), ReturnToZero (false: leave the tunnel at the last condition; true: wind
%   off and incidence/yaw 0 at the end), AreaClear (false), LogFcn.
%   results.store and results.points.
    arguments
        rig (1,1) wt.tunnel.Rig
        opts.SaveDir (1,1) string = ""
        opts.Name (1,1) string = "SteadySweep"
        opts.WindSpeedMs (1,1) double = NaN
        opts.IncidenceDegs (1,:) double = []
        opts.YawDegs (1,:) double = []
        opts.ModelState (1,1) wt.tunnel.ModelState = wt.tunnel.ModelState()
        opts.SampleS (1,1) double {mustBePositive} = 5
        opts.SampleHz (1,1) double {mustBePositive} = 100
        opts.SettleS (1,1) double {mustBeNonnegative} = 3
        opts.ControllersOn (1,:) string {mustBeMember(opts.ControllersOn, ["pitch" "roll" "yaw"])} = strings(1, 0)
        opts.ApplyBoardConfig (1,1) logical = true
        opts.ReturnToZero (1,1) logical = false
        opts.AreaClear (1,1) logical = false
        opts.LogFcn = @(m) fprintf("%s\n", m)
    end
    wt.tunnel.mustGive(opts, "SaveDir", "WindSpeedMs", "IncidenceDegs", "YawDegs");
    rig.require("Hd", "Ohb");
    if ~opts.AreaClear
        error("wt:tunnel:areaNotClear", "This moves the tunnel and model: pass AreaClear=true once everything is clear.");
    end
    [store, runner] = wt.tunnel.startRun(rig, opts, "Steady");
    log = opts.LogFcn;
    if isempty(store.ZeroRef)
        warning("wt:tunnel:noZero", "No zero run found under %s: take one with wt.tunnel.runZero first.", opts.SaveDir);
    end
    n = numel(opts.YawDegs) * numel(opts.IncidenceDegs);
    k = 0;
    try
        wt.tunnel.controllers(rig, opts.ControllersOn, true);
        for beta = opts.YawDegs
            for alpha = opts.IncidenceDegs
                k = k + 1;
                c = wt.tunnel.Condition(SpeedMs=opts.WindSpeedMs, IncidenceDeg=alpha, YawDeg=beta);
                log(sprintf("[%d/%d] alpha %g, beta %g", k, n, alpha, beta));
                runner.steadyPoint(c, sprintf("alpha %g beta %g", alpha, beta));
            end
        end
        if opts.ReturnToZero
            runner.applyCondition(wt.tunnel.Condition.Zero());
        end
    catch ME
        wt.tunnel.finishRun(rig, store, runner, "stopped by an error: " + string(ME.message));
        rethrow(ME);
    end
    wt.tunnel.finishRun(rig, store, runner, "");
    results = struct("store", store, "points", store.Points);
end
