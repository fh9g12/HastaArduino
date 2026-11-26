classdef TestPoint
    %TESTPOINT One test point: its meta data, the operator-console data and the model data.
    %
    %   Meta        wt.tunnel.Meta
    %   Operator    wt.OHBData: the operator console's AVERAGE over the sample (load cells, tunnel
    %               conditions). All NaN when the operator console was not sampled.
    %   Model       wt.hasta.DaqData: the model's full time history (one row per sample)
    %   ModelMean   wt.hasta.DaqData: the model data averaged over the sample window (one row).
    %               For a Gust point it is the average over the window before the gust starts
    %               (the steady state), or over the whole record if there is no such window.
    %   Gust        struct: the gust set-points and the gust vane status after arming / after the run
    %               ([] for points without a gust)
    %   Board       struct: the model's controller settings when the point was taken ([] if unknown)
    %
    %   tp = wt.tunnel.loadRun("data/Run0042_Sweep_20261126_101500");   % array of TestPoint
    %   tp(3).Meta.Condition.IncidenceDeg
    %   plot(tp(3).Model.Time, tp(3).Model.EncoderDeg)
    %   T = tp.ToTable();         % one row per point: meta, operator averages, model averages

    properties
        Meta (1,1) wt.tunnel.Meta = wt.tunnel.Meta()
        Operator = wt.OHBData()
        Model (1,1) wt.hasta.DaqData = wt.hasta.DaqData()
        ModelMean (1,1) wt.hasta.DaqData = wt.hasta.DaqData()
        Gust = []
        Board = []
    end

    methods
        function obj = TestPoint(varargin)
            if mod(numel(varargin), 2) ~= 0
                error("wt:tunnel:badArgs", "Give Name=Value pairs.");
            end
            for k = 1:2:numel(varargin)
                obj.(varargin{k}) = varargin{k + 1};
            end
        end

        function out = ToStruct(obj)
            out = struct("Meta", obj.Meta.ToStruct(), "Operator", wt.tunnel.TestPoint.opStruct(obj.Operator), ...
                "Model", obj.Model.ToStruct(), "ModelMean", obj.ModelMean.ToStruct(), ...
                "Gust", {obj.Gust}, "Board", {obj.Board});
        end

        function T = ToTable(obj)
            %TOTABLE One row per test point (works on an array): meta, requested condition,
            %the operator averages and the model averages, for comparing points.
            rows = cell(numel(obj), 1);
            for k = 1:numel(obj)
                m = obj(k).Meta;
                r = struct("RunNumber", m.RunNumber, "TestNumber", m.TestNumber, "PointIndex", m.PointIndex, ...
                    "TestType", m.TestType, "Name", m.Name, "Datetime", m.Datetime, "Valid", m.Valid, ...
                    "SpeedMs", m.Condition.SpeedMs, "IncidenceDeg", m.Condition.IncidenceDeg, "YawDeg", m.Condition.YawDeg, ...
                    "Attachment", m.ModelState.Attachment, "WingtipsLocked", m.ModelState.WingtipsLocked);
                o = wt.tunnel.TestPoint.opStruct(obj(k).Operator);
                for f = string(fieldnames(o))'
                    if isnumeric(o.(f)) && isscalar(o.(f)), r.("Op_" + f) = o.(f); end
                end
                mm = obj(k).ModelMean;
                if mm.NumSamples > 0
                    r.EncoderDeg = mm.EncoderDeg(1);
                    r.Adc1Mv = mm.Adc1Mv(1);
                    r.Adc2Mv = mm.Adc2Mv(1);
                    if ~isempty(mm.Adc1Eng), r.Adc1Eng = mm.Adc1Eng(1); r.Adc2Eng = mm.Adc2Eng(1); end
                    for c = 1:size(mm.EncoderExtraDeg, 2)
                        r.("Enc" + (c + 1) + "Deg") = mm.EncoderExtraDeg(1, c);
                    end
                end
                rows{k} = r;
            end
            % points may differ in which optional fields exist: fill the gaps with NaN
            perRow = cellfun(@(r) string(fieldnames(r)), rows, UniformOutput=false);
            names = unique(vertcat(perRow{:}), "stable")';
            for k = 1:numel(rows)
                for n = names
                    if ~isfield(rows{k}, n), rows{k}.(n) = NaN; end
                end
                rows{k} = orderfields(rows{k}, cellstr(names));
            end
            T = struct2table([rows{:}]');
        end
    end

    methods (Static, Access = private)
        function s = opStruct(o)
            %OPSTRUCT Public properties of a wt.OHBData as a struct (its own ToStruct warns).
            s = struct();
            for n = string(properties(o))'
                s.(n) = o.(n);
            end
        end
    end
end
