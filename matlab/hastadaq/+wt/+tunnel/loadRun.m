function [points, info] = loadRun(runDir)
%WT.TUNNEL.LOADRUN Load a saved run: the array of wt.tunnel.TestPoint and the run info.
%   [points, info] = wt.tunnel.loadRun("C:\data\tunnel\Run0042_Sweep_20261126_101500")
%
%   Reads Run<NN>.mat from the run folder (or the file itself). If the run file is missing or
%   damaged, falls back to the individual Point_*.mat files, sorted by test number.
    wt.tunnel.paths();
    runDir = string(runDir);
    info = struct();
    if isfile(runDir)
        s = load(runDir);
        points = s.points; info = s.info;
        return
    end
    files = dir(fullfile(runDir, "Run*.mat"));
    try
        s = load(fullfile(files(1).folder, files(1).name));
        points = s.points; info = s.info;
        return
    catch
    end
    pts = dir(fullfile(runDir, "Point_*.mat"));
    points = wt.tunnel.TestPoint.empty;
    for k = 1:numel(pts)
        s = load(fullfile(pts(k).folder, pts(k).name));
        points(end + 1) = s.point; %#ok<AGROW>
    end
    if ~isempty(points)
        [~, order] = sort(arrayfun(@(p) p.Meta.TestNumber, points));
        points = points(order);
    end
end
