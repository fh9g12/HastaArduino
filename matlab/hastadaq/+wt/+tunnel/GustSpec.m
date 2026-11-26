classdef GustSpec
    %GUSTSPEC A gust to arm on the gust vanes: type and set-points.
    %
    %   g = wt.tunnel.GustSpec("OneMinusCosine", AmplitudeDeg=5, FrequencyHz=0.5, StartDelayS=1);
    %   g = wt.tunnel.GustSpec("Sine", AmplitudeDeg=3, FrequencyHz=2, Cycles=4);
    %   g = wt.tunnel.GustSpec("Chirp", AmplitudeDeg=3, ChirpF0Hz=0.5, ChirpF1Hz=4, DurationS=15);
    %   g = wt.tunnel.GustSpec("Turbulence", AmplitudeDeg=3, ProfileIndex=0, DurationS=15, StartOffsetS=0);
    %
    %   g.arm(gv)             sends it to the gust vane client (does NOT trigger it)
    %   g.gustDurationS()     how long the vanes move for (not counting StartDelayS)
    %
    %   StartDelayS is the time the vanes hold at zero after the trigger before the gust begins
    %   (the PLC's fGustStartDelay). The trigger is the model board's TRIG_OUT pulse, which
    %   starts the model capture at the same moment, so the capture records the delay as the
    %   steady "pre-gust" window.
    %
    %   A one-minus-cosine gust of frequency f lasts 1/f seconds (one period).

    properties
        Type (1,1) string {mustBeMember(Type, ["OneMinusCosine", "Sine", "Chirp", "Turbulence"])} = "OneMinusCosine"
        AmplitudeDeg (1,1) double = 1
        FrequencyHz (1,1) double = 1            % OneMinusCosine and Sine
        Cycles (1,1) double = 2                 % Sine (whole number, at least 2)
        StartDelayS (1,1) double = 0
        ChirpF0Hz (1,1) double = 1              % Chirp
        ChirpF1Hz (1,1) double = 5
        ChirpMode (1,1) string {mustBeMember(ChirpMode, ["CONSTANT_AMPLITUDE", "CONSTANT_ENERGY"])} = "CONSTANT_AMPLITUDE"
        DurationS (1,1) double = 15             % Chirp and Turbulence
        ProfileIndex (1,1) double = 0           % Turbulence
        StartOffsetS (1,1) double = 0           % Turbulence
    end

    methods
        function obj = GustSpec(type, varargin)
            if nargin > 0
                obj.Type = type;
            end
            if mod(numel(varargin), 2) ~= 0
                error("wt:tunnel:badArgs", "Give Name=Value pairs.");
            end
            for k = 1:2:numel(varargin)
                obj.(varargin{k}) = varargin{k + 1};
            end
        end

        function s = gustDurationS(obj)
            %GUSTDURATIONS How long the vanes move for, excluding StartDelayS.
            switch obj.Type
                case "OneMinusCosine", s = 1 / obj.FrequencyHz;
                case "Sine", s = obj.Cycles / obj.FrequencyHz;
                otherwise, s = obj.DurationS;
            end
        end

        function arm(obj, gv)
            %ARM Send the gust to the gust vane client: it moves to GUST_ARMED, or errors with the PLC's warning.
            switch obj.Type
                case "OneMinusCosine"
                    gv.armGust_1MC(obj.AmplitudeDeg, obj.FrequencyHz, obj.StartDelayS);
                case "Sine"
                    gv.armGust_Sine(obj.AmplitudeDeg, obj.FrequencyHz, obj.Cycles, obj.StartDelayS);
                case "Chirp"
                    gv.armGust_Chirp(obj.AmplitudeDeg, obj.ChirpF0Hz, obj.ChirpF1Hz, obj.DurationS, obj.ChirpMode, obj.StartDelayS);
                case "Turbulence"
                    gv.armGust_Turbulence(obj.AmplitudeDeg, obj.ProfileIndex, obj.DurationS, obj.StartOffsetS, obj.StartDelayS);
            end
            s = gv.getStatus();
            if string(s.state_name) ~= "GUST_ARMED"
                why = "";
                if isfield(s, "warning_text"), why = string(s.warning_text); end
                error("wt:tunnel:gustNotArmed", "The gust vanes did not arm (state %s). %s", string(s.state_name), why);
            end
        end

        function t = text(obj)
            switch obj.Type
                case "OneMinusCosine", t = sprintf("1-cos %.2f deg, %.3f Hz", obj.AmplitudeDeg, obj.FrequencyHz);
                case "Sine", t = sprintf("sine %.2f deg, %.3f Hz, %d cycles", obj.AmplitudeDeg, obj.FrequencyHz, obj.Cycles);
                case "Chirp", t = sprintf("chirp %.2f deg, %.2f to %.2f Hz, %.1f s", obj.AmplitudeDeg, obj.ChirpF0Hz, obj.ChirpF1Hz, obj.DurationS);
                otherwise, t = sprintf("turbulence %.2f deg, profile %d, %.1f s from %.1f s", obj.AmplitudeDeg, obj.ProfileIndex, obj.DurationS, obj.StartOffsetS);
            end
        end

        function s = ToStruct(obj)
            s = struct();
            for n = string(properties(obj))'
                s.(n) = obj.(n);
            end
            s.GustDurationS = obj.gustDurationS();
        end
    end
end
