function results = runZero(rig, opts)
%WT.TUNNEL.RUNZERO A zeroing run: one test point at zero speed, zero alpha, zero beta.
%   results = wt.tunnel.runZero(rig, SaveDir="C:\data\tunnel", AreaClear=true, ModelState=ms)
%
%   Makes its own run (its own run number, RunType "Zero") holding ONE test point of TestType "Zero":
%   wind off, incidence 0, yaw 0, then SampleS seconds of operator console + model data. Every later
%   point refers to it (Meta.ZeroRef) so the force balance can be zeroed in post-processing; nothing
%   is subtracted at acquisition. Take a new zero run whenever the model or balance setup changes.
%
%   THIS MOVES THE TUNNEL AND THE MODEL (wind to 0, incidence and yaw to 0). AreaClear must be true.
%
%   Options: SaveDir, Name ("Zero"), ModelState, SampleS (5), SampleHz (100), SettleS (3),
%   ApplyBoardConfig (true: send the saved encoder zeros etc. to the model first), AreaClear (false),
%   Notes, LogFcn.
%   results.store (wt.tunnel.RunStore) and results.points (the saved wt.tunnel.TestPoint).
    arguments
        rig (1,1) wt.tunnel.Rig
        opts.SaveDir (1,1) string = ""
        opts.Name (1,1) string = "Zero"
        opts.ModelState (1,1) wt.tunnel.ModelState = wt.tunnel.ModelState()
        opts.SampleS (1,1) double {mustBePositive} = 5
        opts.SampleHz (1,1) double {mustBePositive} = 100
        opts.SettleS (1,1) double {mustBeNonnegative} = 3
        opts.ApplyBoardConfig (1,1) logical = true
        opts.AreaClear (1,1) logical = false
        opts.Notes (1,1) string = ""
        opts.LogFcn = @(m) fprintf("%s\n", m)
    end
    wt.tunnel.mustGive(opts, "SaveDir");
    rig.require("Hd", "Ohb");
    if ~opts.AreaClear
        error("wt:tunnel:areaNotClear", "This moves the tunnel and model to zero: pass AreaClear=true once everything is clear.");
    end
    if opts.ApplyBoardConfig
        rig.Hd.applyConfig(wt.hasta.BoardConfig.load());
    end
    store = wt.tunnel.RunStore(RootDir=opts.SaveDir, Name=opts.Name, RunType="Zero", ...
        ModelState=opts.ModelState, Board=rig.modelSnapshot());
    runner = wt.tunnel.TestRunner(rig, store);
    runner.AreaClear = true;
    runner.SampleS = opts.SampleS; runner.SampleHz = opts.SampleHz; runner.SettleS = opts.SettleS;
    runner.LogFcn = opts.LogFcn;
    try
        runner.zeroPoint("zero", Notes=opts.Notes);
    catch ME
        store.close("stopped by an error: " + string(ME.message));
        rethrow(ME);
    end
    store.close();
    results = struct("store", store, "points", store.Points);
end
