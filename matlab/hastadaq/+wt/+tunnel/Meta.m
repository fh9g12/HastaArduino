classdef Meta
    %META The context of one test point (what, when, where saved, in what condition and model state).
    %
    %   RunNumber     from wt.runNum: one per script run / GUI session
    %   TestNumber    from wt.testNum: unique to this test point (across all runs)
    %   PointIndex    1, 2, 3 ... within the run
    %   TestType      "Zero" | "Steady" | "Gust"
    %   Name          a label (the script's point name, or what you typed in the GUI)
    %   SaveDir       the run's folder (the point is also saved there on its own as Point_<TestNumber>.mat)
    %   Filename      the run file in that folder (all the run's points)
    %   RootDir       the folder all runs are saved under
    %   Condition     wt.tunnel.Condition as REQUESTED
    %   ModelState    wt.tunnel.ModelState
    %   ZeroRef       the zero test point this one is referenced to: struct(RunNumber, TestNumber, File, Datetime)
    %                 ([] if none had been taken), for zeroing the force balance in post-processing
    %   SteadyRef     the steady test point that defines the steady state this point started from (same
    %                 fields); for a Steady point it is the point itself; for a Zero point it is empty
    %   Parameters    free-form struct: the gust set-points, the sample times, the gust vane status, ...
    %   Notes         free text
    %   Valid         false when something went wrong (a gust that did not fire, ...): see Notes
    %   Software      struct of versions (MATLAB release, git commit of this code if known)

    properties
        Datetime = NaT
        RunNumber (1,1) double = NaN
        TestNumber (1,1) double = NaN
        PointIndex (1,1) double = NaN
        TestType (1,1) string {mustBeMember(TestType, ["Zero", "Steady", "Gust"])} = "Steady"
        Name (1,1) string = ""
        SaveDir (1,1) string = ""
        Filename (1,1) string = ""
        RootDir (1,1) string = ""
        Condition (1,1) wt.tunnel.Condition = wt.tunnel.Condition()
        ModelState (1,1) wt.tunnel.ModelState = wt.tunnel.ModelState()
        ZeroRef = []
        SteadyRef = []
        Parameters (1,1) struct = struct()
        Notes (1,1) string = ""
        Valid (1,1) logical = true
        Software (1,1) struct = struct()
    end

    methods
        function obj = Meta(varargin)
            if mod(numel(varargin), 2) ~= 0
                error("wt:tunnel:badArgs", "Give Name=Value pairs.");
            end
            obj.Datetime = datetime("now");
            for k = 1:2:numel(varargin)
                obj.(varargin{k}) = varargin{k + 1};
            end
        end

        function out = ToStruct(obj)
            names = string(properties(obj))';
            out = struct();
            for n = names
                out.(n) = obj.(n);
            end
            out.Condition = obj.Condition.ToStruct();
            out.ModelState = obj.ModelState.ToStruct();
        end
    end
end
