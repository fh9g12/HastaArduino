function results = runGustSeries(rig, opts)
%WT.TUNNEL.RUNGUSTSERIES One-minus-cosine gusts at several frequencies and amplitudes, at each alpha / beta.
%   results = wt.tunnel.runGustSeries(rig, SaveDir=dir, WindSpeedMs=25, IncidenceDegs=[0 4], YawDegs=[0], ...
%                 FrequenciesHz=[0.2 0.5 1 2], AmplitudesDeg=[2 5], StartDelayS=1, ModelState=ms, AreaClear=true);
%
%   At each (yaw, incidence):
%     1. the tunnel/model moves there and settles, then a STEADY point is taken (SteadyS seconds of
%        operator console + model data): the steady state and tunnel condition the gusts start from.
%        Each gust point refers to it (Meta.SteadyRef);
%     2. for every frequency x amplitude a GUST point: the gust vanes are armed, the model capture is
%        armed, then fired: the board's TRIG_OUT pulse triggers the vanes in hardware and the capture
%        starts at the same instant. The capture lasts StartDelayS + one period (1/f) + TailS and the
%        full model time history is saved. (The operator console only gives averages, so it is
%        sampled in the steady point, not during gusts.) GapS later the next gust follows.
%   Every point also refers to the latest zero run (Meta.ZeroRef): take one with wt.tunnel.runZero.
%
%   THIS MOVES THE TUNNEL, THE MODEL AND THE GUST VANES. AreaClear must be true. A gust the vanes did
%   not receive (still armed at the end of the capture) is stopped and its point is flagged
%   Meta.Valid=false, then the series continues.
%
%   Options: SaveDir, WindSpeedMs, IncidenceDegs, YawDegs, FrequenciesHz, AmplitudesDeg (all required),
%   Name ("GustSeries"), ModelState, SteadyS (5), SampleHz (100), SettleS (3), StartDelayS (1), TailS (3),
%   GapS (5), ControllersOn (as runSteadySweep), ApplyBoardConfig (true), ReturnToZero (false),
%   AreaClear (false), LogFcn. results.store and results.points.
    arguments
        rig (1,1) wt.tunnel.Rig
        opts.SaveDir (1,1) string = ""
        opts.Name (1,1) string = "GustSeries"
        opts.WindSpeedMs (1,1) double = NaN
        opts.IncidenceDegs (1,:) double = []
        opts.YawDegs (1,:) double = []
        opts.FrequenciesHz (1,:) double = []
        opts.AmplitudesDeg (1,:) double = []
        opts.ModelState (1,1) wt.tunnel.ModelState = wt.tunnel.ModelState()
        opts.SteadyS (1,1) double {mustBePositive} = 5
        opts.SampleHz (1,1) double {mustBePositive} = 100
        opts.SettleS (1,1) double {mustBeNonnegative} = 3
        opts.StartDelayS (1,1) double {mustBeNonnegative} = 1
        opts.TailS (1,1) double {mustBeNonnegative} = 3
        opts.GapS (1,1) double {mustBeNonnegative} = 5
        opts.ControllersOn (1,:) string {mustBeMember(opts.ControllersOn, ["pitch" "roll" "yaw"])} = strings(1, 0)
        opts.ApplyBoardConfig (1,1) logical = true
        opts.ReturnToZero (1,1) logical = false
        opts.AreaClear (1,1) logical = false
        opts.LogFcn = @(m) fprintf("%s\n", m)
    end
    wt.tunnel.mustGive(opts, "SaveDir", "WindSpeedMs", "IncidenceDegs", "YawDegs", "FrequenciesHz", "AmplitudesDeg");
    rig.require("Hd", "Ohb", "Gv");
    if ~opts.AreaClear
        error("wt:tunnel:areaNotClear", "This moves the tunnel, model and gust vanes: pass AreaClear=true once everything is clear.");
    end
    opts.SampleS = opts.SteadyS;
    [store, runner] = wt.tunnel.startRun(rig, opts, "Gust");
    runner.TailS = opts.TailS;
    log = opts.LogFcn;
    if isempty(store.ZeroRef)
        warning("wt:tunnel:noZero", "No zero run found under %s: take one with wt.tunnel.runZero first.", opts.SaveDir);
    end
    nGust = numel(opts.FrequenciesHz) * numel(opts.AmplitudesDeg);
    try
        wt.tunnel.controllers(rig, opts.ControllersOn, true);
        for beta = opts.YawDegs
            for alpha = opts.IncidenceDegs
                c = wt.tunnel.Condition(SpeedMs=opts.WindSpeedMs, IncidenceDeg=alpha, YawDeg=beta);
                log(sprintf("alpha %g, beta %g: steady point, then %d gusts", alpha, beta, nGust));
                runner.steadyPoint(c, sprintf("steady alpha %g beta %g", alpha, beta));
                k = 0;
                for f = opts.FrequenciesHz
                    for amp = opts.AmplitudesDeg
                        k = k + 1;
                        g = wt.tunnel.GustSpec("OneMinusCosine", AmplitudeDeg=amp, FrequencyHz=f, StartDelayS=opts.StartDelayS);
                        log(sprintf("  gust %d/%d: %s", k, nGust, g.text()));
                        runner.gustPoint(c, g, sprintf("1MC %g Hz %g deg alpha %g beta %g", f, amp, alpha, beta));
                        pause(opts.GapS);
                    end
                end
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
