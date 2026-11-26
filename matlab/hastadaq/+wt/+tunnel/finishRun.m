function finishRun(rig, store, runner, note)
%WT.TUNNEL.FINISHRUN Leave the rig safe and close the run (also after an error). Best effort: never throws.
%   Stops the gust vanes, disarms the model's excitation, switches all its control loops off, and
%   stamps the end of the run (with note, if given) in the run file.
    try runner.makeSafe(); catch, end
    try
        if ~isempty(rig.Hd), rig.Hd.disableControl("all"); end
    catch
    end
    try store.close(note); catch, end
end
