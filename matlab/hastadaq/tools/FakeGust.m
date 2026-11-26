classdef FakeGust < handle
    %FAKEGUST A stand-in for GustVaneClient (the gust vane REST client), for testing with no rig.
    %   gv = FakeGust();                                  % starts READY with drives enabled
    %   fb.OnTrigger = @() gv.hardwareTrigger();          % FakeBoard's capture start stands in for TRIG_OUT
    %
    %   Same methods as GustVaneClient that wt.tunnel uses: getStatus, getState, waitForState, homeAxes,
    %   armGust_1MC / _Sine / _Turbulence / _Chirp, trigger, softStop. Arming goes READY -> GUST_ARMED;
    %   hardwareTrigger() (or trigger()) goes GUST_ARMED -> GUST_RUNNING for start delay + gust
    %   duration, then back to READY. gv.Log lists every call. Set gv.RejectArm to a warning text to
    %   make arming fail, or gv.Wired = false to make the hardware trigger do nothing.

    properties
        State (1,1) string = "READY"
        BothEnabled (1,1) logical = true
        RejectArm (1,1) string = ""
        Wired (1,1) logical = true
        Fault (1,1) logical = false
    end

    properties (SetAccess = private)
        Log string = strings(0, 1)
        LastGust (1,1) struct = struct()
        Triggers (1,1) double = 0
        RunTimer = []
        RunLen (1,1) double = 0
    end

    methods
        function s = getStatus(obj, ~)
            obj.update();
            s = struct("state_name", char(obj.State), "both_enabled", obj.BothEnabled, ...
                "warning", false, "warning_text", "", "fault", obj.Fault, "fault_text", "");
        end

        function s = getState(obj)
            obj.update();
            s = obj.State;
        end

        function [ok, finalState] = waitForState(obj, target, timeoutS)
            arguments
                obj
                target (1,1) string
                timeoutS (1,1) double = 30
            end
            t0 = tic;
            while toc(t0) < timeoutS
                finalState = obj.getState();
                if finalState == target, ok = true; return, end
                pause(0.05);
            end
            ok = false;
            finalState = obj.getState();
        end

        function homeAxes(obj)
            obj.Log(end + 1) = "homeAxes";
            if obj.State == "HOMING_READY", obj.State = "READY"; end
        end

        function armGust_1MC(obj, amp, f, delay)
            arguments
                obj
                amp
                f
                delay = 0
            end
            obj.arm("1MC", struct("amp", amp, "f", f, "delay", delay, "duration", 1 / f));
        end

        function armGust_Sine(obj, amp, f, cycles, delay)
            arguments
                obj
                amp
                f
                cycles
                delay = 0
            end
            obj.arm("Sine", struct("amp", amp, "f", f, "cycles", cycles, "delay", delay, "duration", cycles / f));
        end

        function armGust_Turbulence(obj, amp, profile, dur, offset, delay)
            arguments
                obj
                amp
                profile
                dur
                offset
                delay = 0
            end
            obj.arm("Turbulence", struct("amp", amp, "profile", profile, "offset", offset, "delay", delay, "duration", dur));
        end

        function armGust_Chirp(obj, amp, f0, f1, dur, mode, delay)
            arguments
                obj
                amp
                f0
                f1
                dur
                mode
                delay = 0
            end
            obj.arm("Chirp", struct("amp", amp, "f0", f0, "f1", f1, "mode", mode, "delay", delay, "duration", dur));
        end

        function trigger(obj)
            obj.Log(end + 1) = "trigger (software)";
            obj.start();
        end

        function hardwareTrigger(obj)
            obj.Log(end + 1) = "trigger (hardware)";
            if obj.Wired, obj.start(); end
        end

        function softStop(obj)
            obj.Log(end + 1) = "softStop";
            obj.RunTimer = [];
            if any(obj.State == ["GUST_ARMED" "GUST_RUNNING"]), obj.State = "READY"; end
        end
    end

    methods (Access = private)
        function arm(obj, kind, g)
            obj.update();
            obj.Log(end + 1) = "arm " + kind;
            if obj.State ~= "READY", error("FakeGust:state", "not READY"); end
            if obj.RejectArm ~= "", return, end   % stays READY, like a PLC warning
            g.kind = kind;
            obj.LastGust = g;
            obj.State = "GUST_ARMED";
        end

        function start(obj)
            if obj.State ~= "GUST_ARMED", return, end
            obj.Triggers = obj.Triggers + 1;
            obj.State = "GUST_RUNNING";
            obj.RunLen = obj.LastGust.delay + obj.LastGust.duration;
            obj.RunTimer = tic;
        end

        function update(obj)
            if obj.State == "GUST_RUNNING" && ~isempty(obj.RunTimer) && toc(obj.RunTimer) >= obj.RunLen
                obj.State = "READY";
                obj.RunTimer = [];
            end
        end
    end
end
