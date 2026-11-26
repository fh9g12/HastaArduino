function [store, runner] = startRun(rig, opts, runType)
%WT.TUNNEL.STARTRUN Shared set-up of a scripted run: board config, run folder, runner. (Used by runSteadySweep / runGustSeries.)
%   opts needs SaveDir, Name, ModelState, SampleS (steady sample length), SampleHz, SettleS,
%   ApplyBoardConfig, AreaClear, LogFcn.
    if opts.ApplyBoardConfig
        rig.Hd.applyConfig(wt.hasta.BoardConfig.load());
    end
    store = wt.tunnel.RunStore(RootDir=opts.SaveDir, Name=opts.Name, RunType=runType, ...
        ModelState=opts.ModelState, Board=rig.modelSnapshot());
    runner = wt.tunnel.TestRunner(rig, store);
    runner.AreaClear = opts.AreaClear;
    runner.SampleS = opts.SampleS;
    runner.SampleHz = opts.SampleHz;
    runner.SettleS = opts.SettleS;
    runner.LogFcn = opts.LogFcn;
end
