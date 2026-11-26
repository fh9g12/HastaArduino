classdef TestRunner < handle
    %TESTRUNNER Takes zero, steady and gust test points on a wt.tunnel.Rig and saves them in a RunStore.
    %
    %   rig   = wt.tunnel.Rig();  (connect the model, operator console and gust vanes)
    %   store = wt.tunnel.RunStore(RootDir=..., Name="Sweep", RunType="Steady", ModelState=ms);
    %   tr    = wt.tunnel.TestRunner(rig, store);
    %   tr.AreaClear = true;                 % you confirm the tunnel and model are clear
    %   p = tr.steadyPoint(wt.tunnel.Condition(SpeedMs=30, IncidenceDeg=4, YawDeg=0), "a4 b0");
    %   g = tr.gustPoint(wt.tunnel.Condition(), wt.tunnel.GustSpec("OneMinusCosine", AmplitudeDeg=5, FrequencyHz=0.5), "1MC");
    %
    %   The same methods are used by the interactive GUI (wt.tunnel.TunnelGui) and the scripts, so a
    %   point means the same thing however it was taken.
    %
    %   steadyPoint   apply the condition, wait SettleS, then sample the operator console and the model
    %                 for SampleS seconds AT THE SAME TIME: the operator console gives its average
    %                 (load cells), the model board a time history (and its average)
    %   zeroPoint     as steadyPoint at the zero condition (wind off, alpha 0, beta 0); TestType "Zero"
    %   gustPoint     arm the gust vanes, arm the model capture, then FIRE the capture: the board's
    %                 TRIG_OUT pulse triggers the vanes in hardware and the capture starts at the same
    %                 moment, lasting StartDelayS + the gust + TailS. If the vanes are still armed when
    %                 the capture ends the trigger did not reach them: the vanes are stopped and the
    %                 point is saved with Valid=false.
    %
    %   THESE MOVE THE TUNNEL, THE MODEL AND THE GUST VANES. AreaClear must be true first.

    properties (SetAccess = private)
        Rig wt.tunnel.Rig
        Store wt.tunnel.RunStore
        LastApplied (1,1) wt.tunnel.Condition = wt.tunnel.Condition()   % the condition applyCondition last reached
    end

    properties
        AreaClear (1,1) logical = false       % you confirm everything is clear: required for any motion
        SampleS (1,1) double {mustBePositive} = 5     % steady sample length (operator and model)
        SampleHz (1,1) double {mustBePositive} = 100  % model board sample rate
        SettleS (1,1) double {mustBeNonnegative} = 3  % wait after moving to a condition
        TailS (1,1) double {mustBeNonnegative} = 3    % model capture after a gust ends
        OperatorTimeoutS (1,1) double = 30            % how long to wait for the operator console's sample
        PitchBy (1,1) string {mustBeMember(PitchBy, ["", "Operator", "Model"])} = ""   % who sets incidence: "" = from the run's ModelState
        YawBy (1,1) string {mustBeMember(YawBy, ["", "Operator", "Model"])} = ""        % who sets yaw
        ModelTolDeg (1,1) double = 0.5                % a model-set angle has arrived when within this of its target ...
        ModelHoldS (1,1) double = 2                   % ... for this long
        ModelTimeoutS (1,1) double = 60               % and is an error if it has not arrived by this time
        MoveSpeed (1,1) double = 0.5                 % OHB speed/acceleration/deceleration for incidence and yaw moves (0..2)
        ReadActual (1,1) logical = true               % read the achieved speed/incidence/yaw from the operator console
        LogFcn = @(msg) fprintf("%s\n", msg)          % where progress text goes ([] for none)
    end

    methods
        function obj = TestRunner(rig, store)
            arguments
                rig (1,1) wt.tunnel.Rig
                store (1,1) wt.tunnel.RunStore
            end
            obj.Rig = rig;
            obj.Store = store;
        end

        % ------------------------------------------------------------ the tunnel condition

        function by = pitchBy(obj)
            %PITCHBY Who sets the incidence: "Operator" (the console) or "Model" (the pitch control loop).
            by = obj.PitchBy;
            if by == "", by = obj.Store.ModelState.pitchBy(); end
        end

        function by = yawBy(obj)
            by = obj.YawBy;
            if by == "", by = obj.Store.ModelState.yawBy(); end
        end

        function deg = modelAngle(obj, axis)
            %MODELANGLE The model's measured pitch (ENC1) or yaw (ENC3), degrees.
            obj.Rig.require("Hd");
            port = 1;
            if axis == "yaw", port = 3; end
            ports = obj.Rig.Hd.getEncoders();
            deg = ports(port).deg;
        end

        function c = readCondition(obj)
            %READCONDITION Speed, incidence and yaw now (NaN where a read fails). Speed is the console's;
            %incidence and yaw are the console's unless the model sets that axis, then the model's own
            %encoder angle (the console would read 9999 for a free axis).
            obj.Rig.require("Ohb");
            ohb = obj.Rig.Ohb;
            if obj.pitchBy() == "Model", inc = obj.modelAngle("pitch"); else, inc = ohb.readIncidence(); end
            if obj.yawBy() == "Model", yaw = obj.modelAngle("yaw"); else, yaw = ohb.readYaw(); end
            c = wt.tunnel.Condition(SpeedMs=ohb.readWindSpeed(), IncidenceDeg=inc, YawDeg=yaw);
        end

        function applyCondition(obj, want, opts)
            %APPLYCONDITION Move the tunnel/model to a wt.tunnel.Condition (NaN fields are left alone).
            %   Speed, incidence and yaw are all started together (non-blocking), then polled every second
            %   until they have settled. Blocks until everything has arrived. Incidence (yaw) goes to the
            %   operator console, or to the model's pitch (yaw) control loop target if the model sets it
            %   (pitchBy / yawBy); that loop must already be enabled, and the model's measured angle must
            %   be within ModelTolDeg of the target for ModelHoldS. The console's axis is then left alone.
            %   Asking for the condition the runner applied last does nothing (no console reads), unless
            %   Force=true: use Force if the tunnel may have been moved some other way since.
            arguments
                obj
                want (1,1) wt.tunnel.Condition
                opts.Force (1,1) logical = false
            end
            if all(isnan([want.SpeedMs want.IncidenceDeg want.YawDeg])), return, end
            if ~opts.Force && isequaln(want.ToStruct(), obj.LastApplied.ToStruct()), return, end
            obj.requireClear("move the tunnel / model");
            obj.Rig.require("Ohb");
            ohb = obj.Rig.Ohb;
            incModel = obj.pitchBy() == "Model";
            yawModel = obj.yawBy() == "Model";
            cur = obj.readCondition();
            obj.say("condition: now %s -> %s", cur.text(), want.text());
            % Start every axis that has to move without waiting, then poll once a second until all have settled.
            moveSpeed = ~isnan(want.SpeedMs) && (isnan(cur.SpeedMs) || abs(want.SpeedMs - cur.SpeedMs) > 0.25);
            moveInc = ~isnan(want.IncidenceDeg) && (incModel || isnan(cur.IncidenceDeg) || abs(want.IncidenceDeg - cur.IncidenceDeg) > 0.1);
            moveYaw = ~isnan(want.YawDeg) && (yawModel || isnan(cur.YawDeg) || abs(want.YawDeg - cur.YawDeg) > 0.1);
            if moveSpeed, ohb.SetWindSpeed(want.SpeedMs, blocking=false); end
            if moveInc
                if incModel
                    obj.setModelTarget("pitch", want.IncidenceDeg);
                else
                    ohb.moveIncidence(want.IncidenceDeg, obj.MoveSpeed, obj.MoveSpeed, obj.MoveSpeed, blocking=false);
                end
            end
            if moveYaw
                if yawModel
                    obj.setModelTarget("yaw", want.YawDeg);
                else
                    ohb.moveYaw(want.YawDeg, obj.MoveSpeed, obj.MoveSpeed, obj.MoveSpeed, blocking=false);
                end
            end
            obj.waitSettled(want, moveSpeed, moveInc, moveYaw, incModel, yawModel);
            if obj.SettleS > 0
                obj.say("settling %.1f s", obj.SettleS);
                pause(obj.SettleS);
            end
            keep = obj.LastApplied;                       % a partial condition keeps the axes it did not mention
            for f = ["SpeedMs" "IncidenceDeg" "YawDeg"]
                if ~isnan(want.(f)), keep.(f) = want.(f); end
            end
            obj.LastApplied = keep;
        end

        function setModelTarget(obj, axis, deg)
            %SETMODELTARGET Send a target angle to the model's pitch / yaw loop (which must be enabled).
            obj.Rig.require("Hd");
            hd = obj.Rig.Hd;
            if ~hd.getControl(axis).enabled
                error("wt:tunnel:loopOff", "The model sets %s but its %s control loop is off, so it cannot be moved. " + ...
                    "Enable the loop first (Model tab, or ControllersOn in the script), or hand %s to the operator console.", axis, axis, axis);
            end
            hd.setControl(axis=axis, targetDeg=deg);
        end

        function waitSettled(obj, want, speed, inc, yaw, incModel, yawModel, timeoutS)
            %WAITSETTLED Poll once a second until the axes that were started are at their targets.
            %   Wind: finished ramping and within 0.25 m/s. Console angle: within 0.15 deg, or stopped short
            %   (4 reads in a row within 0.02 deg: accepted with a warning, as wt.OHBControl does). Model
            %   angle: within ModelTolDeg for ModelHoldS, else an error after ModelTimeoutS.
            arguments
                obj
                want (1,1) wt.tunnel.Condition
                speed (1,1) logical
                inc (1,1) logical
                yaw (1,1) logical
                incModel (1,1) logical = false
                yawModel (1,1) logical = false
                timeoutS (1,1) double = 900
            end
            if ~(speed || inc || yaw), return, end
            ohb = obj.Rig.Ohb;
            pause(0.5);
            t0 = tic;
            prev = [NaN NaN];
            still = [0 0];
            held = {[], []};
            while true
                cur = obj.readCondition();
                if speed
                    st = ohb.status();
                    if ~isempty(st.ramp_error)
                        error("wt:tunnel:windRamp", "Wind speed ramp failed: %s", string(st.ramp_error.message));
                    end
                    speedOk = ~st.ramping && ~isnan(cur.SpeedMs) && abs(cur.SpeedMs - want.SpeedMs) <= 0.25;
                else
                    speedOk = true;
                end
                if ~inc
                    incOk = true;
                elseif incModel
                    [incOk, held{1}] = obj.modelSettled(cur.IncidenceDeg, want.IncidenceDeg, held{1});
                else
                    [incOk, still(1)] = obj.angleSettled(true, cur.IncidenceDeg, prev(1), want.IncidenceDeg, still(1), "incidence");
                end
                if ~yaw
                    yawOk = true;
                elseif yawModel
                    [yawOk, held{2}] = obj.modelSettled(cur.YawDeg, want.YawDeg, held{2});
                else
                    [yawOk, still(2)] = obj.angleSettled(true, cur.YawDeg, prev(2), want.YawDeg, still(2), "yaw");
                end
                prev = [cur.IncidenceDeg cur.YawDeg];
                obj.say("waiting: %s", cur.text());
                if speedOk && incOk && yawOk, return, end
                modelLate = (inc && incModel && ~incOk) || (yaw && yawModel && ~yawOk);
                if modelLate && toc(t0) > obj.ModelTimeoutS
                    error("wt:tunnel:moveTimeout", "The model did not reach %s within %.0f s (now %s). Is the control loop enabled and the model free?", ...
                        want.text(), obj.ModelTimeoutS, cur.text());
                end
                if toc(t0) > timeoutS
                    error("wt:tunnel:moveTimeout", "The tunnel did not reach %s within %.0f s (now %s).", want.text(), timeoutS, cur.text());
                end
                pause(1);
            end
        end

        % ------------------------------------------------------------ test points

        function pt = steadyPoint(obj, cond, name, opts)
            %STEADYPOINT Move to cond (if given values), sample operator + model for SampleS, save the point.
            arguments
                obj
                cond (1,1) wt.tunnel.Condition
                name (1,1) string = ""
                opts.TestType (1,1) string {mustBeMember(opts.TestType, ["Steady", "Zero"])} = "Steady"
                opts.Notes (1,1) string = ""
            end
            obj.Rig.require("Hd");
            obj.applyCondition(cond);
            obj.say("%s point '%s': sampling %.1f s", opts.TestType, name, obj.SampleS);
            params = struct("SampleS", obj.SampleS, "SampleHz", obj.SampleHz, "SettleS", obj.SettleS);
            meta = obj.Store.newMeta(opts.TestType, name, Condition=cond, Notes=opts.Notes);
            [op, mdl, note, ok] = obj.sampleBoth(obj.SampleS);
            if ~ok
                meta.Valid = false;
            end
            if note ~= "", meta.Notes = strtrim(meta.Notes + " " + note); end
            params = obj.addActual(params);
            meta.Parameters = params;
            pt = wt.tunnel.TestPoint(Meta=meta, Operator=op, Model=mdl, ModelMean=mdl.mean(), Board=obj.boardNow());
            obj.Store.add(pt);
            pt = obj.Store.Points(end);
        end

        function pt = zeroPoint(obj, name, opts)
            %ZEROPOINT Wind off, alpha 0, beta 0, then a steady sample saved as TestType "Zero".
            %   The zero point is what later points refer to (Meta.ZeroRef) so the force balance can be
            %   zeroed in post-processing; do it in its own run (wt.tunnel.RunStore RunType="Zero").
            arguments
                obj
                name (1,1) string = "zero"
                opts.Notes (1,1) string = ""
            end
            pt = obj.steadyPoint(wt.tunnel.Condition.Zero(), name, TestType="Zero", Notes=opts.Notes);
        end

        function pt = gustPoint(obj, cond, gust, name, opts)
            %GUSTPOINT Arm the vanes and the model capture, fire; the model's TRIG_OUT triggers the vanes.
            %   cond: where the tunnel/model must be first (NaN fields: leave as is). Take a steadyPoint
            %   at the same condition before a series of gusts: this point's Meta.SteadyRef refers to it.
            arguments
                obj
                cond (1,1) wt.tunnel.Condition
                gust (1,1) wt.tunnel.GustSpec
                name (1,1) string = ""
                opts.Notes (1,1) string = ""
            end
            obj.Rig.require("Hd", "Gv");
            obj.requireClear("fire the gust vanes");
            hd = obj.Rig.Hd; gv = obj.Rig.Gv;
            obj.applyCondition(cond);
            obj.prepareVanes();
            captureS = gust.StartDelayS + gust.gustDurationS() + obj.TailS;
            rate = min(obj.SampleHz, floor(2900 / captureS));    % the board stores at most 3000 samples
            if rate < 1
                error("wt:tunnel:tooLong", "A %.0f s capture does not fit the board's 3000-sample buffer even at 1 Hz.", captureS);
            end
            if rate < obj.SampleHz
                obj.say("capture of %.1f s limited to %d Hz by the board's buffer", captureS, rate);
            end
            obj.say("gust point '%s': %s, start delay %.2f s, capture %.1f s at %d Hz", name, gust.text(), gust.StartDelayS, captureS, rate);
            meta = obj.Store.newMeta("Gust", name, Condition=cond, Notes=opts.Notes);
            note = "";
            armedStatus = [];
            finalStatus = [];
            sawRunning = false;
            try
                hd.disarmExcitation();                 % the model's own excitation must not also start
                gust.arm(gv);
                armedStatus = gv.getStatus();
                hd.arm(captureS, rate);
                tRef = tic;
                hd.fire();                             % starts the capture and pulses TRIG_OUT -> the vanes
                done = false;
                while ~done
                    pause(0.2);
                    if string(gv.getStatus().state_name) == "GUST_RUNNING", sawRunning = true; end
                    done = hd.getStatus().state == "DONE";
                    if toc(tRef) > captureS + 30
                        error("wt:tunnel:captureTimeout", "The model capture did not finish within %.0f s.", captureS + 30);
                    end
                end
                mdl = hd.readData();
                [~, finalState] = gv.waitForState("READY", gust.StartDelayS + gust.gustDurationS() + 30);
                finalStatus = gv.getStatus();
            catch ME
                obj.makeSafe();
                meta.Valid = false;
                meta.Notes = strtrim(meta.Notes + " ERROR: " + string(ME.message));
                meta.Parameters = struct("Gust", gust.ToStruct());
                ptFail = wt.tunnel.TestPoint(Meta=meta, Gust=struct("Spec", gust.ToStruct(), "Armed", armedStatus));
                obj.Store.add(ptFail);
                rethrow(ME);
            end
            valid = true;
            if finalState == "GUST_ARMED"
                obj.makeSafe();
                valid = false;
                note = "The gust vanes were still armed at the end: the trigger did not reach them (check the TRIG_OUT wiring).";
                warning("wt:tunnel:gustNotTriggered", "%s", note);
            elseif finalState == "FAULT"
                valid = false;
                note = "The gust vanes faulted: " + string(finalStatus.fault_text);
                warning("wt:tunnel:gustFault", "%s", note);
            elseif finalState ~= "READY"
                valid = false;
                note = "The gust vanes were in state " + finalState + " at the end, not READY.";
                warning("wt:tunnel:gustState", "%s", note);
            end
            meta.Valid = valid;
            if note ~= "", meta.Notes = strtrim(meta.Notes + " " + note); end
            meta.Parameters = struct("CaptureS", captureS, "SampleHz", rate, "TailS", obj.TailS, ...
                "StartDelayS", gust.StartDelayS, "SawRunning", sawRunning, "PitchSetBy", obj.pitchBy(), "YawSetBy", obj.yawBy());
            window = mdl.Time < max(gust.StartDelayS - 0.05, 0);       % steady state before the gust starts
            if nnz(window) >= 5
                mean0 = obj.rows(mdl, window).mean();
            else
                mean0 = mdl.mean();
            end
            gustInfo = struct("Spec", gust.ToStruct(), "Armed", armedStatus, "Final", finalStatus);
            pt = wt.tunnel.TestPoint(Meta=meta, Operator=wt.OHBData(), Model=mdl, ModelMean=mean0, Gust=gustInfo, Board=obj.boardNow());
            obj.Store.add(pt);
            pt = obj.Store.Points(end);
        end

        function makeSafe(obj)
            %MAKESAFE Best effort: stop the gust vanes, disarm the model's excitation.
            try
                if ~isempty(obj.Rig.Gv), obj.Rig.Gv.softStop(); end
            catch
            end
            try
                if ~isempty(obj.Rig.Hd), obj.Rig.Hd.disarmExcitation(); end
            catch
            end
        end
    end

    methods (Access = private)
        function [ok, held] = modelSettled(obj, cur, target, held)
            %MODELSETTLED Within ModelTolDeg of the target continuously for ModelHoldS (held = tic of when it got there).
            if ~isnan(cur) && abs(cur - target) <= obj.ModelTolDeg
                if isempty(held), held = tic; end
                ok = toc(held) >= obj.ModelHoldS;
            else
                held = [];
                ok = false;
            end
        end

        function [ok, still] = angleSettled(obj, moving, cur, prev, target, still, what)
            if ~moving, ok = true; still = 0; return, end
            ok = ~isnan(cur) && abs(cur - target) <= 0.15;
            if ok, still = 0; return, end
            if ~isnan(cur) && ~isnan(prev) && abs(cur - prev) <= 0.02, still = still + 1; else, still = 0; end
            if still >= 4
                warning("wt:tunnel:offTarget", "%s stopped at %g, %g from the target %g.", what, cur, abs(cur - target), target);
                ok = true;
            end
        end

        function say(obj, fmt, varargin)
            if ~isempty(obj.LogFcn)
                obj.LogFcn(sprintf(fmt, varargin{:}));
            end
        end

        function requireClear(obj, what)
            if ~obj.AreaClear
                error("wt:tunnel:areaNotClear", "This would %s: set AreaClear = true once the tunnel and model are clear.", what);
            end
        end

        function prepareVanes(obj)
            %PREPAREVANES The vanes must be READY (home them if they only need homing) with drives enabled.
            gv = obj.Rig.Gv;
            s = gv.getStatus();
            if string(s.state_name) == "HOMING_READY"
                obj.say("homing the gust vanes");
                gv.homeAxes();
                [ok, st] = gv.waitForState("READY", 60);
                if ~ok, error("wt:tunnel:vanesNotReady", "The gust vanes did not reach READY after homing (state %s).", st); end
                s = gv.getStatus();
            end
            if string(s.state_name) ~= "READY"
                error("wt:tunnel:vanesNotReady", "The gust vanes are in state %s, not READY. Sort it out from the web HMI " + ...
                    "(calibration, fault acknowledge, or wait for a gust in progress).", string(s.state_name));
            end
            if isfield(s, "both_enabled") && ~s.both_enabled
                error("wt:tunnel:vanesNotReady", "The gust vane drives are not enabled.");
            end
        end

        function [op, mdl, note, ok] = sampleBoth(obj, durationS)
            %SAMPLEBOTH Operator-console sample and model capture over the same time window.
            hd = obj.Rig.Hd; ohb = obj.Rig.Ohb;
            note = ""; ok = true;
            prev = "";
            op = wt.OHBData();
            if ~isempty(ohb)
                prev = string(ohb.readLastSample());
                ohb.sample(durationS);                      % returns at once; the server samples in the background
            end
            mdl = hd.capture(durationS, obj.SampleHz);
            if ~isempty(ohb)
                t0 = tic; got = false;
                while toc(t0) < obj.OperatorTimeoutS
                    cur = string(ohb.readLastSample());
                    if cur ~= "" && cur ~= prev
                        try
                            op = wt.OHBData.FromString(cur);
                            got = true;
                            break
                        catch
                        end
                    end
                    pause(0.5);
                end
                if ~got
                    ok = false;
                    note = "The operator console's sample did not arrive in " + obj.OperatorTimeoutS + " s.";
                    warning("wt:tunnel:operatorSample", "%s", note);
                end
            end
        end

        function params = addActual(obj, params)
            params.PitchSetBy = obj.pitchBy();             % who set incidence / yaw for this point
            params.YawSetBy = obj.yawBy();
            if obj.ReadActual && ~isempty(obj.Rig.Ohb)
                try
                    params.Actual = obj.readCondition().ToStruct();
                catch
                end
            end
        end

        function b = boardNow(obj)
            b = [];
            if isempty(obj.Rig.Hd), return, end
            b = struct();
            for ax = ["pitch" "roll" "yaw"]
                try b.Control.(ax) = obj.Rig.Hd.getControl(ax); catch, end
            end
            try b.SoftStop = obj.Rig.Hd.getSoftStop(); catch, end
        end
    end

    methods (Static, Access = private)
        function out = rows(d, idx)
            %ROWS The samples of a DaqData selected by a logical/index vector.
            out = d;
            mc = metaclass(d);
            pl = mc.PropertyList;
            pl = pl(~[pl.Dependent] & ~[pl.Constant] & ~[pl.Hidden]);
            for n = string({pl.Name})
                if n == "Datetime", continue, end
                v = d.(n);
                if size(v, 1) == d.NumSamples
                    out.(n) = v(idx, :);
                end
            end
        end
    end
end
