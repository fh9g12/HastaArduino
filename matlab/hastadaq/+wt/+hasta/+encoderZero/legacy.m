function saved = legacy()
% WT.HASTA.ENCODERZERO.LEGACY The ENC1 zero held only in the old MATLAB preference, or [] if none.
%   Used by wt.hasta.BoardConfig.load to pick up a zero saved before the config file existed.
%   saved.OffsetDeg   the offset, degrees in [0, 360)
%   saved.SavedAt     when it was saved ("yyyy-MM-dd HH:mm:ss")
    [group, name] = zeroPref();
    % NB: getpref(group, name, default) would CREATE the preference when it
    % is missing, so a read-only lookup has to check for it first.
    saved = [];
    if ispref(group, name)
        saved = getpref(group, name);
    end
    if ~isempty(saved) && ~(isstruct(saved) && isfield(saved, "OffsetDeg") && isfield(saved, "SavedAt"))
        error("wt:hasta:encoderZero:badValue", ...
            "The stored encoder zero isn't valid. Save a new one with scripts.ZeroEncoderRun.");
    end
end
