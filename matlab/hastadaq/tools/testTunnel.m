function testTunnel()
%TESTTUNNEL Check the wt.tunnel package against FakeBoard, FakeOhb and FakeGust (no hardware).
%   addpath("matlab/hastadaq", "matlab/hastadaq/tools"); testTunnel
%   Uses TCP port 5099 for the fake board, a temporary data folder, and puts the run and test
%   number preferences back as it found them.
    wt.tunnel.paths();
    saved = savePrefs();
    root = fullfile(tempname, "tunnel_test");
    fb = []; hd = [];
    try
        wt.runNum.set(100); wt.testNum.set(500);
        fb = FakeBoard(Port=5099);
        hd = wt.hasta.DaqClient("127.0.0.1", 5099, 5);
        ohb = FakeOhb();
        gv = FakeGust();
        fb.OnTrigger = @() gv.hardwareTrigger();
        rig = wt.tunnel.Rig(Hd=hd, Ohb=ohb, Gv=gv);
        quiet = @(~) [];
        ms = wt.tunnel.ModelState(Attachment="FreePitch", PitchSetBy="Operator", WingtipsLocked=false);

        % ---- 1. zero run
        zs = wt.tunnel.RunStore(RootDir=root, Name="Zero", RunType="Zero", ModelState=ms);
        assert(zs.RunNumber == 101, "run number should have incremented");
        tr = wt.tunnel.TestRunner(rig, zs);
        tr.LogFcn = quiet; tr.SampleS = 1.5; tr.SettleS = 0; tr.SampleHz = 50;
        ohb.Speed = 12; ohb.Incidence = 3; ohb.Yaw = 2;
        assertError(@() tr.zeroPoint("z"), "wt:tunnel:areaNotClear");
        tr.AreaClear = true;
        z = tr.zeroPoint("zero");
        assert(z.Meta.TestType == "Zero" && z.Meta.TestNumber == 501 && z.Meta.PointIndex == 1);
        assert(ohb.Speed == 0 && ohb.Incidence == 0 && ohb.Yaw == 0, "zero point must move to the zero condition");
        assert(z.Meta.ZeroRef.TestNumber == 501, "a zero point refers to itself");
        assert(isfile(fullfile(root, "LatestZero.json")));
        assert(z.Model.NumSamples > 20 && z.ModelMean.NumSamples == 1);
        assert(z.Operator.Velocity == 0);
        assert(z.Meta.ModelState.Attachment == "FreePitch" && ~z.Meta.ModelState.WingtipsLocked);
        zs.close();

        % ---- 2. steady sweep
        ss = wt.tunnel.RunStore(RootDir=root, Name="Sweep", RunType="Steady", ModelState=ms);
        assert(ss.RunNumber == 102 && ss.ZeroRef.TestNumber == 501, "the sweep must find the zero point");
        tr = wt.tunnel.TestRunner(rig, ss);
        tr.LogFcn = quiet; tr.SampleS = 1.5; tr.SettleS = 0; tr.SampleHz = 50; tr.AreaClear = true;
        for a = [0 4]
            for b = [0 -2]
                p = tr.steadyPoint(wt.tunnel.Condition(SpeedMs=20, IncidenceDeg=a, YawDeg=b), sprintf("a%g b%g", a, b));
                assert(p.Operator.Velocity == 20 && p.Operator.ModelAoA == a && p.Operator.ModelYaw == b);
                assert(p.Meta.ZeroRef.TestNumber == 501 && p.Meta.SteadyRef.TestNumber == p.Meta.TestNumber);
            end
        end
        ss.close();
        pts = wt.tunnel.loadRun(ss.RunDir);
        assert(numel(pts) == 4);
        tn = arrayfun(@(p) p.Meta.TestNumber, pts);
        assert(isequal(tn, 502:505), "test numbers must increase by one per point: %s", mat2str(tn));
        T = pts.ToTable();
        assert(height(T) == 4 && ismember("Op_Lift", T.Properties.VariableNames) && ismember("EncoderDeg", T.Properties.VariableNames));
        assert(all(T.IncidenceDeg' == [0 0 4 4]));
        assert(isfile(fullfile(ss.RunDir, "Point_000502.mat")));

        % ---- 3. gust series
        gs = wt.tunnel.RunStore(RootDir=root, Name="Gusts", RunType="Gust", ModelState=ms);
        tr = wt.tunnel.TestRunner(rig, gs);
        tr.LogFcn = quiet; tr.SampleS = 1.5; tr.SettleS = 0; tr.SampleHz = 50; tr.TailS = 1; tr.AreaClear = true;
        c = wt.tunnel.Condition(SpeedMs=20, IncidenceDeg=4, YawDeg=0);
        st = tr.steadyPoint(c, "steady");
        g = wt.tunnel.GustSpec("OneMinusCosine", AmplitudeDeg=5, FrequencyHz=2, StartDelayS=1);
        gp = tr.gustPoint(c, g, "1MC 2Hz");
        assert(gp.Meta.Valid, "gust point should be valid: %s", gp.Meta.Notes);
        assert(gv.Triggers == 1 && gp.Gust.Final.state_name == "READY");
        assert(gp.Meta.SteadyRef.TestNumber == st.Meta.TestNumber, "gust must reference the steady point");
        assert(gp.Meta.ZeroRef.TestNumber == 501);
        assert(gp.Model.NumSamples > 50, "gust capture should cover delay + gust + tail");
        assert(gp.ModelMean.NumSamples == 1);
        assert(gp.Gust.Spec.GustDurationS == 0.5);
        % vanes not wired to TRIG_OUT: the point is saved but flagged invalid
        gv.Wired = false;
        warnState = warning("off", "wt:tunnel:gustNotTriggered");
        gp2 = tr.gustPoint(c, g, "unwired");
        warning(warnState);
        assert(~gp2.Meta.Valid && gv.State == "READY", "an untriggered gust must be flagged and stopped");
        gv.Wired = true;
        % the PLC refusing to arm
        gv.RejectArm = "amplitude too large";
        assertError(@() tr.gustPoint(c, g, "refused"), "wt:tunnel:gustNotArmed");
        assert(~gs.Points(end).Meta.Valid, "a failed gust is still recorded, flagged invalid");
        gv.RejectArm = "";
        gs.close();
        all3 = wt.tunnel.loadRun(gs.RunDir);
        assert(numel(all3) == 4, "run file should hold steady + 3 gust points, has %d", numel(all3));
        assert(strlength(all3(1).Meta.SaveDir) > 0 && all3(1).Meta.Filename == gs.RunFile);

        % ---- 4. the scripted run functions (what scripts.Tunnel* call)
        q = struct("SaveDir", root, "ModelState", ms, "ApplyBoardConfig", false, "AreaClear", true, "LogFcn", quiet, ...
            "SampleHz", 50, "SettleS", 0);
        o = namedargs2cell(q);
        zr = wt.tunnel.runZero(rig, o{:}, SampleS=1);
        assert(numel(zr.points) == 1 && zr.points.Meta.TestType == "Zero");
        sw = wt.tunnel.runSteadySweep(rig, o{:}, SampleS=1, WindSpeedMs=15, IncidenceDegs=[0 3], YawDegs=[0 2]);
        assert(numel(sw.points) == 4 && all(arrayfun(@(p) p.Meta.ZeroRef.TestNumber == zr.points.Meta.TestNumber, sw.points)));
        assert(isequal(arrayfun(@(p) p.Meta.Condition.YawDeg, sw.points), [0 0 2 2]));
        gr = wt.tunnel.runGustSeries(rig, o{:}, SteadyS=1, WindSpeedMs=15, IncidenceDegs=3, YawDegs=0, ...
            FrequenciesHz=[2 4], AmplitudesDeg=3, StartDelayS=0.5, TailS=0.5, GapS=0);
        types = arrayfun(@(p) p.Meta.TestType, gr.points);
        assert(isequal(types, ["Steady" "Gust" "Gust"]), "gust series should be steady + 2 gusts");
        assert(all(arrayfun(@(p) p.Meta.Valid, gr.points)));
        assert(gr.points(2).Meta.SteadyRef.TestNumber == gr.points(1).Meta.TestNumber);
        assert(gr.points(3).Gust.Spec.FrequencyHz == 4);
        assert(all(~arrayfun(@(l) l.enabled, struct("enabled", {hd.getControl("pitch").enabled}))), "loops must be left off");
        assertError(@() wt.tunnel.runSteadySweep(rig, o{:}, WindSpeedMs=15), "wt:tunnel:missingOption");
        q.AreaClear = false; o2 = namedargs2cell(q);
        assertError(@() wt.tunnel.runSteadySweep(rig, o2{:}, WindSpeedMs=15, IncidenceDegs=0, YawDegs=0), "wt:tunnel:areaNotClear");

        % ---- 4b. incidence / yaw set by the model's control loops instead of the console
        assert(wt.tunnel.ModelState(Attachment="Rigid").pitchBy() == "Operator");
        assert(wt.tunnel.ModelState(Attachment="FreePitch").pitchBy() == "Model" && wt.tunnel.ModelState(Attachment="FreePitch").yawBy() == "Operator");
        assert(wt.tunnel.ModelState(Attachment="FreePitchYaw").yawBy() == "Model");
        assert(wt.tunnel.ModelState(Attachment="Rigid", PitchSetBy="Model").pitchBy() == "Model");
        fb.LoopsFollowTarget = true;
        hd.setEncoderType(3, "mt6835");
        ms2 = wt.tunnel.ModelState(Attachment="FreePitchYaw");
        st2 = wt.tunnel.RunStore(RootDir=root, Name="ModelSet", RunType="Steady", ModelState=ms2);
        tr3 = wt.tunnel.TestRunner(rig, st2);
        tr3.LogFcn = quiet; tr3.SampleS = 1; tr3.SettleS = 0; tr3.SampleHz = 50; tr3.AreaClear = true;
        tr3.ModelHoldS = 1; tr3.ModelTimeoutS = 5;
        ohb.Incidence = 9999; ohb.Yaw = 7;                        % a free axis reads 9999 on the console; yaw must stay at 7
        nOps = numel(ohb.Log);
        assertError(@() tr3.applyCondition(wt.tunnel.Condition(SpeedMs=10, IncidenceDeg=3, YawDeg=-2)), "wt:tunnel:loopOff");
        hd.enableControl("pitch"); hd.enableControl("yaw");
        p3 = tr3.steadyPoint(wt.tunnel.Condition(SpeedMs=10, IncidenceDeg=3, YawDeg=-2), "model set");
        assert(abs(tr3.modelAngle("pitch") - 3) < 0.01 && abs(tr3.modelAngle("yaw") + 2) < 0.01, "model loops should hold the targets");
        assert(ohb.Incidence == 9999 && ohb.Yaw == 7, "the console's incidence and yaw must not be touched");
        assert(~any(contains(ohb.Log(nOps + 1:end), ["moveIncidence" "moveYaw"])));
        assert(p3.Meta.Parameters.PitchSetBy == "Model" && p3.Meta.Parameters.YawSetBy == "Model");
        assert(p3.Meta.Condition.IncidenceDeg == 3 && p3.Meta.Condition.YawDeg == -2);
        assert(p3.Meta.ModelState.pitchBy() == "Model" && p3.Meta.ModelState.yawBy() == "Model");
        c3 = tr3.readCondition();
        assert(abs(c3.IncidenceDeg - 3) < 0.01 && abs(c3.YawDeg + 2) < 0.01, "readCondition should use the model's angles");
        fb.LoopsFollowTarget = false;                              % the model never gets there: a timeout
        assertError(@() tr3.applyCondition(wt.tunnel.Condition(IncidenceDeg=8), Force=true), "wt:tunnel:moveTimeout");
        hd.disableControl("pitch"); hd.disableControl("yaw");
        tr3.PitchBy = "Operator"; tr3.YawBy = "Operator";          % hand both back to the console
        ohb.Incidence = 1; ohb.Yaw = 1;
        tr3.applyCondition(wt.tunnel.Condition(IncidenceDeg=4, YawDeg=5), Force=true);
        assert(ohb.Incidence == 4 && ohb.Yaw == 5);
        st2.close();

        % ---- 5. missing pieces
        rig2 = wt.tunnel.Rig(Hd=hd);
        tr2 = wt.tunnel.TestRunner(rig2, gs);
        tr2.LogFcn = quiet; tr2.AreaClear = true;
        assertError(@() tr2.gustPoint(c, g, "x"), "wt:tunnel:notConnected");
        disp("TUNNEL TEST OK");
    catch ME
        cleanup(fb, hd, saved, root);
        rethrow(ME);
    end
    cleanup(fb, hd, saved, root);
end

function assertError(fcn, id)
    try
        fcn();
    catch ME
        assert(strcmp(ME.identifier, id), "expected %s, got %s: %s", id, ME.identifier, ME.message);
        return
    end
    error("expected error %s", id);
end

function s = savePrefs()
    s = struct();
    for n = ["runNumber" "testNumber"]
        s.(n) = [];
        if ispref("wt", n), s.(n) = getpref("wt", n); end
    end
end

function cleanup(fb, hd, saved, root)
    if ~isempty(hd), delete(hd); end
    if ~isempty(fb), delete(fb); end
    for n = ["runNumber" "testNumber"]
        if isempty(saved.(n))
            if ispref("wt", n), rmpref("wt", n); end
        else
            setpref("wt", n, saved.(n));
        end
    end
    if isfolder(root), rmdir(fileparts(root), "s"); end
end
