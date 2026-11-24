function set(offsetDeg)
% WT.HASTA.ENCODERZERO.SET Save the pitch encoder's (ENC1) zero offset.
%   wt.hasta.encoderZero.set(offsetDeg)
%
%   offsetDeg is what hd.getEncoderZeroOffset() returns right after the
%   encoder was zeroed with the model at its zero position (the raw
%   encoder angle that reads as 0). scripts.ZeroEncoderRun does this.
%   Saved in wt.hasta.BoardConfig (the config file and its MATLAB
%   preference copy) and, as before, in the ENC1 preference. For the other
%   encoders use wt.hasta.BoardConfig.saveZero(port, offsetDeg).
    arguments
        offsetDeg (1,1) double {mustBeFinite}
    end
    [group, name] = zeroPref();
    saved = struct("OffsetDeg", mod(offsetDeg, 360), ...
        "SavedAt", char(datetime("now", Format="yyyy-MM-dd HH:mm:ss")));
    setpref(group, name, saved);
    wt.hasta.BoardConfig.saveZero(1, offsetDeg);
end
