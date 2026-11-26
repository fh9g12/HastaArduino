function set(n)
% WT.TESTNUM.SET Set the last-used test number.
%   wt.testNum.set(0)
    arguments
        n (1,1) double {mustBeInteger, mustBeNonnegative}
    end
    [group, name] = testNumPref();
    setpref(group, name, n);
end
