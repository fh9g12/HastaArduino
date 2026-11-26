classdef Condition
    %CONDITION The tunnel condition of a test point: speed, incidence (alpha) and yaw (beta).
    %
    %   c = wt.tunnel.Condition(SpeedMs=30, IncidenceDeg=4, YawDeg=-2);
    %
    %   NaN means "leave that axis where it is" when the condition is applied, and "not
    %   recorded" when it is saved. wt.tunnel.Condition.Zero is wind off, alpha 0, beta 0.

    properties
        SpeedMs (1,1) double = NaN
        IncidenceDeg (1,1) double = NaN     % alpha: the OHB incidence axis
        YawDeg (1,1) double = NaN           % beta: the OHB yaw axis
    end

    methods
        function obj = Condition(varargin)
            if mod(numel(varargin), 2) ~= 0
                error("wt:tunnel:badArgs", "Give Name=Value pairs.");
            end
            for k = 1:2:numel(varargin)
                obj.(varargin{k}) = varargin{k + 1};
            end
        end

        function out = ToStruct(obj)
            out = struct("SpeedMs", obj.SpeedMs, "IncidenceDeg", obj.IncidenceDeg, "YawDeg", obj.YawDeg);
        end

        function tf = isZero(obj, tol)
            %ISZERO True when speed, incidence and yaw are all within tol (default 0.1) of 0.
            arguments
                obj
                tol (1,1) double = 0.1
            end
            v = [obj.SpeedMs obj.IncidenceDeg obj.YawDeg];
            tf = all(abs(v) <= tol);
        end

        function s = text(obj)
            s = sprintf("%.1f m/s, alpha %.2f, beta %.2f", obj.SpeedMs, obj.IncidenceDeg, obj.YawDeg);
        end
    end

    methods (Static)
        function c = Zero()
            c = wt.tunnel.Condition(SpeedMs=0, IncidenceDeg=0, YawDeg=0);
        end

        function c = FromStruct(s)
            c = wt.tunnel.Condition();
            for f = ["SpeedMs" "IncidenceDeg" "YawDeg"]
                if isfield(s, f), c.(f) = s.(f); end
            end
        end
    end
end
