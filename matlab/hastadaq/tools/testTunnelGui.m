function testTunnelGui()
%TESTTUNNELGUI Drive wt.tunnel.TunnelGui against the fakes (no hardware) and save a screenshot of each tab.
%   addpath("matlab/hastadaq", "matlab/hastadaq/tools"); testTunnelGui
%   Uses TCP port 5099, a temporary data folder, and restores the run/test number preferences.
    wt.tunnel.paths();
    saved = struct();
    for n = ["runNumber" "testNumber"]
        saved.(n) = [];
        if ispref("wt", n), saved.(n) = getpref("wt", n); end
    end
    root = fullfile(tempname, "gui_test");
    shots = fullfile(root, "shots");
    mkdir(shots);
    fb = []; hd = []; gui = [];
    try
        wt.runNum.set(200); wt.testNum.set(900);
        fb = FakeBoard(Port=5099);
        hd = wt.hasta.DaqClient("127.0.0.1", 5099, 5);
        ohb = FakeOhb(); gv = FakeGust();
        fb.OnTrigger = @() gv.hardwareTrigger();
        hd.setEncoderType(2, "mt6835"); hd.setEncoderType(3, "orbis");
        gui = wt.tunnel.TunnelGui(Rig=wt.tunnel.Rig(Hd=hd, Ohb=ohb, Gv=gv), Visible="on");
        f = gui.figure();
        drawnow;
        ui = findall(f, "Type", "uitabgroup");
        btn = @(txt) findall(f, "Type", "uibutton", "Text", txt);
        press = @(txt) pressBtn(btn(txt), gui);

        % set up the save folder and a quick sample
        setField(f, "Save folder", root);
        press("Refresh status");
        % operator tab
        press("ENABLE ALL"); % refused: area not clear -> alert, no throw
        cbs = findall(f, "Type", "uicheckbox"); clearBox = cbs(startsWith(string({cbs.Text}), "Area clear"));
        clearBox.Value = true; feval(clearBox.ValueChangedFcn, clearBox, []);
        press("ENABLE ALL");
        press("Refresh status");
        for t = ui.Children', ui.SelectedTab = t; drawnow; exportapp(f, fullfile(shots, t.Title + ".png")); end
        disp("tabs exported: " + strjoin(string({ui.Children.Title}), ", "));
        % sample and gust through the buttons
        efs = findall(f, "Type", "uinumericeditfield"); sampleF = efs(strcmp({efs.Tooltip}, "s"));
        sampleF.Value = 1.5;
        press("Take steady point (operator + model)");
        press("Take ZERO point (wind off, 0, 0)");
        press("RUN GUST: arm vanes + model capture, fire (TRIG_OUT triggers the vanes)");
        tbl = findall(f, "Type", "uitable");
        n = 0;
        for t = tbl', if size(t.Data, 2) == 9, n = size(t.Data, 1); end, end
        assert(n == 3, "expected 3 saved points in the Run tab, found %d", n);
        assert(gv.Triggers == 1);
        pts = wt.tunnel.loadRun(gui.Store.RunDir);
        assert(numel(pts) == 3 && all(arrayfun(@(p) p.Meta.RunNumber == 201, pts)));
        assert(isequal(arrayfun(@(p) p.Meta.TestNumber, pts), [901 902 903]));
        for t = ui.Children', ui.SelectedTab = t; drawnow; exportapp(f, fullfile(shots, "after_" + t.Title + ".png")); end
        disp("GUI TEST OK, screenshots in " + shots);
        copyfile(shots, fullfile(tempdir, "tunnel_gui_shots"));
    catch ME
        cleanup(fb, hd, gui, saved, root);
        rethrow(ME);
    end
    cleanup(fb, hd, gui, saved, root);
end

function setField(f, label, value)
    % the edit field to the right of a label in the same grid
    lbl = findall(f, "Type", "uilabel", "Text", label);
    g = lbl(1).Parent;
    kids = g.Children;
    for k = 1:numel(kids)
        if isa(kids(k), "matlab.ui.control.EditField") && kids(k).Layout.Row == lbl(1).Layout.Row && isequal(kids(k).Layout.Column(1), 2)
            kids(k).Value = value; return
        end
    end
    error("field next to '%s' not found", label);
end

function cleanup(fb, hd, gui, saved, root)
    if ~isempty(gui) && isvalid(gui), delete(gui); end
    if ~isempty(hd), delete(hd); end
    if ~isempty(fb), delete(fb); end
    for n = ["runNumber" "testNumber"]
        if isempty(saved.(n))
            if ispref("wt", n), rmpref("wt", n); end
        else
            setpref("wt", n, saved.(n));
        end
    end
    if isfolder(root), rmdir(fileparts(root), "s"); end
end

function pressBtn(b, gui)
    feval(b.ButtonPushedFcn, b, []);
    disp("  [" + b.Text + "] -> " + gui.statusText());
end
