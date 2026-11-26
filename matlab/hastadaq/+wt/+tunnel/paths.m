function paths()
%WT.TUNNEL.PATHS Put the other two repositories' MATLAB code on the path, if it is not already.
%   wt.tunnel.paths()
%   Looks for wt.OHBControl / wt.OHBData (WtControl toolbox, folder tbx) and GustVaneClient
%   (GustVaneHMIServer, folder matlab) and adds their folders when they are
%   found next to this repository. Override the locations with the environment
%   variables WT_TBX_DIR and GUSTVANE_MATLAB_DIR. Safe to call repeatedly.
    here = fileparts(mfilename("fullpath"));                   % .../hastadaq/+wt/+tunnel
    root = fileparts(fileparts(fileparts(fileparts(fileparts(here)))));   % the folder holding the repos
    tbx = getenv("WT_TBX_DIR");
    if tbx == "", tbx = fullfile(root, "WtControl", "tbx"); end
    gust = getenv("GUSTVANE_MATLAB_DIR");
    if gust == "", gust = fullfile(root, "GustVaneHMIServer", "matlab"); end
    if isempty(which("wt.OHBData")) && isfolder(tbx), addpath(tbx); end
    if isempty(which("GustVaneClient")) && isfolder(gust), addpath(gust); end
end
