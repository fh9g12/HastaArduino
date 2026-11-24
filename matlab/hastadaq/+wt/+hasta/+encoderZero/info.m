function saved = info()
% WT.HASTA.ENCODERZERO.INFO The saved ENC1 zero as a struct, or [] if none.
%   saved = wt.hasta.encoderZero.info()
%   saved.OffsetDeg   the offset, degrees in [0, 360)
%   saved.SavedAt     when it was saved ("yyyy-MM-dd HH:mm:ss")
%
%   Reads wt.hasta.BoardConfig (the config file, then its preference copy),
%   and the older ENC1-only preference if the config has no ENC1 zero.
%   The other encoders' zeros are in the same config: wt.hasta.BoardConfig.load().
    cfg = wt.hasta.BoardConfig.load();   % also folds in the legacy preference
    saved = [];
    if ~isnan(cfg.zeroOffsetDeg(1))
        saved = struct("OffsetDeg", cfg.zeroOffsetDeg(1), "SavedAt", char(cfg.zeroSavedAt(1)));
    end
end
