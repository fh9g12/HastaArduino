function n = increment()
% WT.TESTNUM.INCREMENT Take the next test number: saves current+1 and returns it.
%   n = wt.testNum.increment()
%   Every test point calls this once, when it is created.
    n = wt.testNum.get() + 1;
    wt.testNum.set(n);
end
