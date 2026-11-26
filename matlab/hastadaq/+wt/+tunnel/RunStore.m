classdef RunStore < handle
    %RUNSTORE One run's data folder: run and test numbers, zero/steady references, saving.
    %
    %   store = wt.tunnel.RunStore(RootDir="C:\data\tunnel", Name="AlphaBetaSweep", ...
    %                              RunType="Steady", ModelState=ms);
    %   meta  = store.newMeta("Steady", "a=4 b=0", Condition=c);   % takes the next test number
    %   store.add(testPoint);                                       % saves it at once
    %   points = wt.tunnel.loadRun(store.RunDir);
    %
    %   Creating the store takes the next RUN number (wt.runNum.increment; pass RunNumber= to
    %   use a given one) and makes the folder  <RootDir>/Run0042_<Name>_<yyyyMMdd_HHmmss>/ . In it:
    %     Run0042.mat      everything so far: RunInfo and the array of wt.tunnel.TestPoint, rewritten
    %                      after every point
    %     Point_000123.mat one file per test point (variable "point"), written as soon as it is taken,
    %                      so a crash loses nothing
    %   <RootDir>/LatestZero.json   points at the most recent Zero test point, which every later point
    %                      references (Meta.ZeroRef), so the force balance can be zeroed in post-processing.
    %
    %   Every test point takes the next TEST number (wt.testNum.increment) when its meta is created.
    %   References: store.ZeroRef is the latest zero point (set when a Zero point is added, otherwise
    %   read from LatestZero.json); store.SteadyRef is the latest Steady point of THIS run, which later
    %   points (gusts) reference as their steady state.

    properties (SetAccess = private)
        RootDir (1,1) string
        RunDir (1,1) string
        RunFile (1,1) string
        Name (1,1) string
        RunType (1,1) string
        RunNumber (1,1) double
        ModelState (1,1) wt.tunnel.ModelState
        Points = wt.tunnel.TestPoint.empty
        ZeroRef = []
        SteadyRef = []
        Info (1,1) struct = struct()
    end

    properties
        Notes (1,1) string = ""
    end

    methods
        function obj = RunStore(opts)
            arguments
                opts.RootDir (1,1) string = fullfile(pwd, "data")
                opts.Name (1,1) string = "Run"
                opts.RunType (1,1) string {mustBeMember(opts.RunType, ["Zero", "Steady", "Gust", "Mixed", "Interactive"])} = "Mixed"
                opts.ModelState (1,1) wt.tunnel.ModelState = wt.tunnel.ModelState()
                opts.RunNumber (1,1) double = NaN
                opts.Board = []
            end
            wt.tunnel.paths();
            obj.RootDir = opts.RootDir;
            obj.Name = regexprep(opts.Name, "[^\w\-]+", "_");
            obj.RunType = opts.RunType;
            obj.ModelState = opts.ModelState;
            if isnan(opts.RunNumber)
                obj.RunNumber = wt.runNum.increment();
            else
                obj.RunNumber = opts.RunNumber;
            end
            stamp = char(datetime("now", Format="yyyyMMdd_HHmmss"));
            obj.RunDir = string(fullfile(obj.RootDir, sprintf("Run%04d_%s_%s", obj.RunNumber, obj.Name, stamp)));
            if ~isfolder(obj.RunDir), mkdir(obj.RunDir); end
            obj.RunFile = string(fullfile(obj.RunDir, sprintf("Run%04d.mat", obj.RunNumber)));
            obj.ZeroRef = wt.tunnel.RunStore.readLatestZero(obj.RootDir);
            obj.Info = struct("RunNumber", obj.RunNumber, "Name", obj.Name, "RunType", obj.RunType, ...
                "RootDir", obj.RootDir, "RunDir", obj.RunDir, "Filename", obj.RunFile, ...
                "Started", datetime("now"), "Finished", NaT, "ModelState", obj.ModelState.ToStruct(), ...
                "Board", {opts.Board}, "ZeroRef", {obj.ZeroRef}, "Software", wt.tunnel.RunStore.software(), ...
                "Notes", "");
            obj.save();
        end

        function meta = newMeta(obj, testType, name, opts)
            %NEWMETA A wt.tunnel.Meta for the next test point: takes the next test number.
            arguments
                obj
                testType (1,1) string
                name (1,1) string = ""
                opts.Condition (1,1) wt.tunnel.Condition = wt.tunnel.Condition()
                opts.Parameters (1,1) struct = struct()
                opts.Notes (1,1) string = ""
            end
            meta = wt.tunnel.Meta(RunNumber=obj.RunNumber, TestNumber=wt.testNum.increment(), ...
                PointIndex=numel(obj.Points) + 1, TestType=testType, Name=name, SaveDir=obj.RunDir, ...
                Filename=obj.RunFile, RootDir=obj.RootDir, Condition=opts.Condition, ModelState=obj.ModelState, ...
                Parameters=opts.Parameters, Notes=opts.Notes, Software=obj.Info.Software);
            if testType ~= "Zero"
                meta.ZeroRef = obj.ZeroRef;
            end
            if testType == "Gust"
                meta.SteadyRef = obj.SteadyRef;
            end
        end

        function add(obj, point)
            %ADD Save a finished test point (on its own and in the run file) and update the references.
            arguments
                obj
                point (1,1) wt.tunnel.TestPoint
            end
            m = point.Meta;
            file = string(fullfile(obj.RunDir, sprintf("Point_%06d.mat", m.TestNumber)));
            ref = struct("RunNumber", m.RunNumber, "TestNumber", m.TestNumber, "File", file, "Datetime", m.Datetime);
            if m.TestType == "Steady"
                point.Meta.SteadyRef = ref;     % a steady point is its own steady reference
                obj.SteadyRef = ref;
            end
            if m.TestType == "Zero"
                point.Meta.ZeroRef = ref;       % a zero point refers to itself
            end
            obj.Points(end + 1) = point;
            save(file, "point");
            if m.TestType == "Zero" && m.Valid
                obj.ZeroRef = ref;
                obj.writeLatestZero(ref);
            end
            obj.Info.Finished = datetime("now");
            obj.save();
        end

        function close(obj, notes)
            %CLOSE Stamp the end of the run and save once more.
            arguments
                obj
                notes (1,1) string = ""
            end
            obj.Info.Finished = datetime("now");
            if notes ~= "", obj.Notes = notes; end
            obj.Info.Notes = obj.Notes;
            obj.save();
        end
    end

    methods (Access = private)
        function save(obj)
            info = obj.Info; %#ok<NASGU>
            points = obj.Points; %#ok<NASGU>
            save(obj.RunFile, "info", "points");
        end

        function writeLatestZero(obj, ref)
            s = struct("RunNumber", ref.RunNumber, "TestNumber", ref.TestNumber, "File", ref.File, ...
                "Datetime", char(ref.Datetime));
            fid = fopen(fullfile(obj.RootDir, "LatestZero.json"), "w");
            fprintf(fid, "%s", jsonencode(s, PrettyPrint=true));
            fclose(fid);
        end
    end

    methods (Static)
        function ref = readLatestZero(rootDir)
            %READLATESTZERO The reference to the latest zero test point under rootDir ([] if none).
            ref = [];
            f = fullfile(rootDir, "LatestZero.json");
            if ~isfile(f), return, end
            try
                s = jsondecode(fileread(f));
                ref = struct("RunNumber", s.RunNumber, "TestNumber", s.TestNumber, "File", string(s.File), ...
                    "Datetime", datetime(s.Datetime));
            catch
                ref = [];
            end
        end

        function s = software()
            s = struct("Matlab", string(version("-release")), "Commit", "");
            try
                here = fileparts(mfilename("fullpath"));
                [st, out] = system(sprintf('git -C "%s" rev-parse --short HEAD', here));
                if st == 0, s.Commit = string(strtrim(out)); end
            catch
            end
        end
    end
end
