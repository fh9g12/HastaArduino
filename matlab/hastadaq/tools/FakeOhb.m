classdef FakeOhb < handle
    %FAKEOHB A stand-in for wt.OHBControl (the operator console), for testing with no tunnel.
    %   ohb = FakeOhb();
    %   Same method names and argument shapes as wt.OHBControl for what wt.tunnel uses: moveYaw,
    %   moveIncidence, SetWindSpeed, read*, sample, readLastSample, status, disconnect. Moves are
    %   instant. sample(t) takes a fake load-cell average (a made-up function of speed and
    %   incidence) and readLastSample returns it in the 20-field format wt.OHBData.FromString reads.
    %   ohb.Log lists every call (a string array). ohb.SampleDelayS delays when a sample appears.

    properties
        Speed (1,1) double = 0
        Incidence (1,1) double = 0
        Yaw (1,1) double = 0
        SampleDelayS (1,1) double = 0     % the new sample only shows up after this long
        Fail (1,1) logical = false        % true: sample() runs but readLastSample never changes
    end

    properties (SetAccess = private)
        Log string = strings(0, 1)
        Last (1,1) string = ""
        SampleCount (1,1) double = 0
        ReadyAt = []
    end

    methods
        function ok = connect(~, varargin), ok = 1; end
        function disconnect(~), end

        function moveYaw(obj, yaw, ~, ~, ~, varargin)
            obj.Log(end + 1) = sprintf("moveYaw %g", yaw);
            obj.Yaw = yaw;
        end

        function moveIncidence(obj, inc, ~, ~, ~, varargin)
            obj.Log(end + 1) = sprintf("moveIncidence %g", inc);
            obj.Incidence = inc;
        end

        function SetWindSpeed(obj, v, varargin)
            obj.Log(end + 1) = sprintf("SetWindSpeed %g", v);
            obj.Speed = v;
        end

        function v = readWindSpeed(obj), v = obj.Speed; end
        function v = readIncidence(obj), v = obj.Incidence; end
        function v = readYaw(obj), v = obj.Yaw; end

        function sample(obj, t)
            obj.Log(end + 1) = sprintf("sample %g", t);
            obj.SampleCount = obj.SampleCount + 1;
            if obj.Fail, return, end
            q = 0.5 * 1.2 * obj.Speed^2;
            lift = q * 0.1 * obj.Incidence;
            drag = q * (0.02 + 0.001 * obj.Incidence^2);
            vals = [drag 0.01 0 0.01 lift 0.01 0 0.01 0.1 0.01 0 0.01 obj.Speed q 20 1000 obj.Incidence obj.Yaw];
            s = join(["""x"""; string(vals(:)); """" + string(datetime("now", Format="yyyy-MM-dd_HH:mm:ss")) + """"], ";");
            obj.Last = s;
            obj.ReadyAt = [];
            if obj.SampleDelayS > 0
                obj.ReadyAt = tic;
            end
        end

        function s = readLastSample(obj)
            obj.Log(end + 1) = "readLastSample";
            if obj.SampleCount == 0 || (~isempty(obj.ReadyAt) && toc(obj.ReadyAt) < obj.SampleDelayS)
                s = "x;" + join(string(zeros(1, 17)), ";") + ";2000-01-01_00:00:00";   % a stale sample from before
                return
            end
            s = obj.Last;
        end

        function st = status(~)
            st = struct("ramping", false, "ramp_error", []);
        end
    end
end
