function mustGive(opts, varargin)
%WT.TUNNEL.MUSTGIVE Error unless the named options of an arguments block were given (not empty / NaN / "").
    for n = string(varargin)
        v = opts.(n);
        if isempty(v) || (isnumeric(v) && all(isnan(v))) || (isstring(v) && all(strlength(v) == 0))
            error("wt:tunnel:missingOption", "The option %s must be given.", n);
        end
    end
end
