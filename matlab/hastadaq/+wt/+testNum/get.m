function n = get()
% WT.TESTNUM.GET The last test number used (0 if none yet).
%   n = wt.testNum.get()
%
%   Like the run number (wt.runNum) the test number is a MATLAB preference
%   (group "wt", name "testNumber"): per user and per MATLAB installation. A
%   run (one script or one GUI session) takes the next run number; every TEST
%   POINT in it takes the next test number, so the test number is unique to a
%   point across all runs. See wt.testNum.increment and wt.testNum.set.
    [group, name] = testNumPref();
    % getpref(group, name, default) would CREATE a missing preference; a read must not write.
    n = 0;
    if ispref(group, name)
        n = getpref(group, name);
    end
    if ~isnumeric(n) || ~isscalar(n) || ~isfinite(n) || n < 0 || n ~= round(n)
        error("wt:testNum:badValue", ...
            "The stored test number (%s) is not a whole number >= 0. Fix it with wt.testNum.set(n).", string(n));
    end
    n = double(n);
end
