classdef TunnelGui < handle
    %TUNNELGUI Interactive tunnel test panel: model, operator console and gust vanes in one window.
    %
    %   wt.tunnel.TunnelGui()                 % opens maximised
    %   g = wt.tunnel.TunnelGui(Rig=rig);     % use connections you already have (or stand-ins)
    %
    %   Tabs
    %     Connections   connect each of the three pieces on its own (model board, operator console, gust vanes)
    %     Model         enable / disable the three control loops, set their gains and targets, arm / disarm the
    %                   model's own excitation, abort, re-send the saved config
    %     Operator      set tunnel speed, incidence (alpha) and yaw (beta); read them back; take a sample
    %                   (operator console + model together) and save it as a test point
    %     Gust          set up a gust and arm it, then fire: the model capture starts and its TRIG_OUT
    %                   pulse triggers the vanes. The point is saved with the model time history
    %     Run           model state (attachment, wingtips), save folder, run and test numbers, the
    %                   points taken so far
    %
    %   Every test point (a Zero, Steady or Gust sample) gets the run number of this session (a new run
    %   starts the first time you save, or with "New run") and the next test number, and is saved at
    %   once in the run's folder as in the scripts (see wt.tunnel.RunStore).
    %
    %   SAFETY: anything that moves the tunnel, the model or the vanes needs "Area clear" ticked. The
    %   panel only talks to the hardware when you press a button.

    properties (SetAccess = private)
        Rig wt.tunnel.Rig
        Store = []                  % wt.tunnel.RunStore of the current run, [] until the first save
        Runner = []
        LastPoint = []
    end

    properties (Access = private)
        Fig
        UI = struct()
        Busy (1,1) logical = false
    end

    methods
        function obj = TunnelGui(opts)
            arguments
                opts.Rig wt.tunnel.Rig = wt.tunnel.Rig()
                opts.Visible (1,1) string = "on"
            end
            obj.Rig = opts.Rig;
            obj.build(opts.Visible);
            obj.refreshConnections();
        end

        function delete(obj)
            if ~isempty(obj.Fig) && isvalid(obj.Fig), delete(obj.Fig); end
        end

        function close(obj)
            delete(obj);
        end

        function s = statusText(obj)
            s = string(obj.UI.status.Text);
        end

        function fig = figure(obj)
            fig = obj.Fig;
        end
    end

    % ============================================================ building
    methods (Access = private)
        function build(obj, visible)
            f = uifigure(Name="Tunnel test panel", Visible=visible, Position=[50 50 1280 800]);
            if visible == "on", f.WindowState = "maximized"; end
            f.CloseRequestFcn = @(~, ~) delete(obj);
            obj.Fig = f;
            g = uigridlayout(f, [3 1], RowHeight={'fit', '1x', 'fit'});
            obj.buildTop(g);
            tabs = uitabgroup(g);
            tabs.Layout.Row = 2;
            obj.UI.tabs = tabs;
            obj.buildConnections(uitab(tabs, Title="Connections"));
            obj.buildModel(uitab(tabs, Title="Model"));
            obj.buildOperator(uitab(tabs, Title="Operator"));
            obj.buildGust(uitab(tabs, Title="Gust"));
            obj.buildRun(uitab(tabs, Title="Run"));
            obj.UI.status = uilabel(g, Text="Ready.", FontWeight="bold");
            obj.UI.status.Layout.Row = 3;
        end

        function buildTop(obj, g)
            t = uigridlayout(g, [1 6], ColumnWidth={'fit', 'fit', 150, 'fit', '1x', 'fit'}, Padding=[0 0 0 0]);
            t.Layout.Row = 1;
            obj.UI.clear = uicheckbox(t, Text="Area clear: tunnel, model and vanes may move", FontWeight="bold", ...
                FontColor=[0.75 0.1 0.1], ValueChangedFcn=@(~, ~) obj.clearChanged());
            obj.UI.clear.Layout.Column = 1;
            lbl = uilabel(t, Text="  Run:");
            lbl.Layout.Column = 2;
            obj.UI.runLabel = uilabel(t, Text="none yet (starts on the first saved point)");
            obj.UI.runLabel.Layout.Column = 3;
            b = uibutton(t, Text="New run", ButtonPushedFcn=@(~, ~) obj.newRun());
            b.Layout.Column = 4;
            obj.UI.nextLabel = uilabel(t, Text="");
            obj.UI.nextLabel.Layout.Column = 5;
            h = uibutton(t, Text="ABORT everything", BackgroundColor=[0.85 0.2 0.2], FontColor=[1 1 1], ...
                ButtonPushedFcn=@(~, ~) obj.abortAll());
            h.Layout.Column = 6;
        end

        function buildConnections(obj, tab)
            g = uigridlayout(tab, [5 5], RowHeight={'fit', 'fit', 'fit', 'fit', '1x'}, ColumnWidth={140, 280, 120, 120, '1x'});
            uilabel(g, Text="Model board (wt.hasta.DaqClient)", FontWeight="bold");
            obj.UI.modelIP = uieditfield(g, "text", Value="192.168.1.111");
            obj.UI.modelBtn = uibutton(g, Text="Connect", ButtonPushedFcn=@(~, ~) obj.act("Connect model", @() obj.connectModel()));
            obj.UI.modelOff = uibutton(g, Text="Disconnect", ButtonPushedFcn=@(~, ~) obj.act("Disconnect model", @() obj.disconnectModel()));
            obj.UI.modelState = uilabel(g, Text="not connected");
            uilabel(g, Text="Operator console (wt.OHBControl)", FontWeight="bold");
            obj.UI.opIP = uieditfield(g, "text", Value="192.168.1.61");
            obj.UI.opBtn = uibutton(g, Text="Connect", ButtonPushedFcn=@(~, ~) obj.act("Connect operator console", @() obj.connectOperator()));
            obj.UI.opOff = uibutton(g, Text="Disconnect", ButtonPushedFcn=@(~, ~) obj.act("Disconnect operator console", @() obj.disconnectOperator()));
            obj.UI.opState = uilabel(g, Text="not connected");
            uilabel(g, Text="   token (or OHB_TOKEN)");
            obj.UI.opToken = uieditfield(g, "text");
            obj.UI.opToken.Layout.Column = 2;
            uilabel(g, Text="Gust vanes (GustVaneClient)", FontWeight="bold");
            obj.UI.gvURL = uieditfield(g, "text", Value="http://192.168.1.108:8080");
            obj.UI.gvBtn = uibutton(g, Text="Connect", ButtonPushedFcn=@(~, ~) obj.act("Connect gust vanes", @() obj.connectGust()));
            obj.UI.gvOff = uibutton(g, Text="Disconnect", ButtonPushedFcn=@(~, ~) obj.act("Disconnect gust vanes", @() obj.disconnectGust()));
            obj.UI.gvState = uilabel(g, Text="not connected");
            note = uilabel(g, WordWrap="on", Text=["The three connections are independent: connect only what the test needs. " ...
                "The model board accepts ONE TCP client, so close wt.hasta.DaqGui first. The operator console drives the balance " ...
                "PC's mouse and keyboard: leave it alone while commands run. The gust vane URL is the HMI server's REST address."]);
            note.Layout.Row = 5; note.Layout.Column = [1 5]; note.VerticalAlignment = "top";
        end

        function buildModel(obj, tab)
            g = uigridlayout(tab, [8 8], RowHeight={'fit', 'fit', 'fit', 'fit', 'fit', 'fit', 'fit', '1x'}, ...
                ColumnWidth={110, 90, 90, 90, 90, 110, 110, '1x'});
            uilabel(g, Text="Control loops", FontWeight="bold");
            names = ["pitch" "roll" "yaw"];
            for k = 1:3
                obj.UI.loopLamp(k) = uilamp(g, Color=[0.6 0.6 0.6], Tooltip=names(k) + " loop (ENC" + k + ")");
                obj.UI.loopLamp(k).Layout.Row = 2; obj.UI.loopLamp(k).Layout.Column = k;
            end
            for k = 1:3
                e = uibutton(g, Text="Enable " + names(k), ButtonPushedFcn=@(~, ~) obj.act("Enable " + names(k), @() obj.setLoop(names(k), true)));
                e.Layout.Row = 3; e.Layout.Column = k;
            end
            ea = uibutton(g, Text="ENABLE ALL", FontWeight="bold", ButtonPushedFcn=@(~, ~) obj.act("Enable all", @() obj.setLoop("all", true)));
            ea.Layout.Row = 3; ea.Layout.Column = 4;
            for k = 1:3
                d = uibutton(g, Text="Disable " + names(k), ButtonPushedFcn=@(~, ~) obj.act("Disable " + names(k), @() obj.setLoop(names(k), false)));
                d.Layout.Row = 4; d.Layout.Column = k;
            end
            da = uibutton(g, Text="Disable all", ButtonPushedFcn=@(~, ~) obj.act("Disable all", @() obj.setLoop("all", false)));
            da.Layout.Row = 4; da.Layout.Column = 4;
            obj.UI.loopSel = uidropdown(g, Items=cellstr(names), Value="pitch", ValueChangedFcn=@(~, ~) obj.act("Read loop", @() obj.readLoop()));
            obj.UI.loopSel.Layout.Row = 2; obj.UI.loopSel.Layout.Column = 5;
            % simple second block for the gains
            p = uipanel(g, Title="Selected loop settings");
            p.Layout.Row = [2 4]; p.Layout.Column = [6 8];
            pg = uigridlayout(p, [3 4], RowHeight={'fit', 'fit', 'fit'}, ColumnWidth={60, 70, 90, 70});
            obj.UI.kp = obj.numField(pg, "Kp", 1, 1, 0.1);
            obj.UI.ki = obj.numField(pg, "Ki", 1, 3, 0.2);
            obj.UI.kd = obj.numField(pg, "Kd", 2, 1, 0.05);
            obj.UI.target = obj.numField(pg, "Target (deg)", 2, 3, 0);
            obj.UI.outLimit = obj.numField(pg, "Out limit (deg)", 3, 1, 20);
            ab = uibutton(pg, Text="Apply", ButtonPushedFcn=@(~, ~) obj.act("Apply loop settings", @() obj.applyLoop()));
            ab.Layout.Row = 3; ab.Layout.Column = 3;
            rb = uibutton(pg, Text="Read", ButtonPushedFcn=@(~, ~) obj.act("Read loop", @() obj.readLoop()));
            rb.Layout.Row = 3; rb.Layout.Column = 4;
            % excitation
            lbl = uilabel(g, Text="Excitation: type, Hz, amp deg, cycles", FontWeight="bold", WordWrap="on");
            lbl.Layout.Row = 5; lbl.Layout.Column = 1;
            obj.UI.excType = uidropdown(g, Items={'sine', 'cosine', 'chirp', 'step'}, Value="sine");
            obj.UI.excType.Layout.Row = 5; obj.UI.excType.Layout.Column = 2;
            obj.UI.excFreq = obj.cellField(g, 5, 3, 1, "Hz");
            obj.UI.excAmp = obj.cellField(g, 5, 4, 1, "amp deg");
            obj.UI.excCycles = obj.cellField(g, 5, 5, 5, "cycles");
            ar = uibutton(g, Text="Arm excitation", ButtonPushedFcn=@(~, ~) obj.act("Arm excitation", @() obj.armExcitation()));
            ar.Layout.Row = 5; ar.Layout.Column = 6;
            di = uibutton(g, Text="Disarm", ButtonPushedFcn=@(~, ~) obj.act("Disarm excitation", @() obj.Rig.Hd.disarmExcitation()));
            di.Layout.Row = 5; di.Layout.Column = 7;
            % servo positions
            sp = uipanel(g, Title="Servo positions (deg from centre; Set also zeroes that surface's excitation and controller gains)");
            sp.Layout.Row = 7; sp.Layout.Column = [1 8];
            sg = uigridlayout(sp, [2 14], RowHeight={'fit', 'fit'}, ColumnWidth=repmat({'1x'}, 1, 14), Padding=[6 4 6 4]);
            surf = enumeration("wt.hasta.HDCh");
            obj.UI.srvEdit = gobjects(1, numel(surf));
            lim = wt.hasta.DaqClient.MaxAngleDeg;
            for k = 1:numel(surf)
                c0 = 2 * k - 1;
                lb = uilabel(sg, Text=char(surf(k).WireName), HorizontalAlignment="right");
                lb.Layout.Row = 1; lb.Layout.Column = c0;
                obj.UI.srvEdit(k) = uieditfield(sg, "numeric", Value=0, Limits=[-lim lim], ValueDisplayFormat="%.2f");
                obj.UI.srvEdit(k).Layout.Row = 1; obj.UI.srvEdit(k).Layout.Column = c0 + 1;
                sb = uibutton(sg, Text="Set", ButtonPushedFcn=@(~, ~) obj.act("Set " + surf(k).WireName, @() obj.setServos(k)));
                sb.Layout.Row = 2; sb.Layout.Column = [c0 c0 + 1];
            end
            sa = uibutton(sg, Text="Set all", FontWeight="bold", ButtonPushedFcn=@(~, ~) obj.act("Set all servos", @() obj.setServos(1:numel(surf))));
            sa.Layout.Row = 1; sa.Layout.Column = [11 12];
            ce = uibutton(sg, Text="Centre all (0 deg)", ButtonPushedFcn=@(~, ~) obj.act("Centre servos", @() obj.centreServos()));
            ce.Layout.Row = 2; ce.Layout.Column = [11 12];
            rs = uibutton(sg, Text="Read from board", ButtonPushedFcn=@(~, ~) obj.act("Read servo angles", @() obj.readServos()));
            rs.Layout.Row = 1; rs.Layout.Column = [13 14];
            obj.UI.modelText = uitextarea(g, Editable="off", Value="Press Refresh to read the model board.");
            obj.UI.modelText.Layout.Row = 8; obj.UI.modelText.Layout.Column = [1 8];
            rf = uibutton(g, Text="Refresh status", ButtonPushedFcn=@(~, ~) obj.act("Refresh model", @() obj.refreshModel()));
            rf.Layout.Row = 6; rf.Layout.Column = [1 2];
            ac = uibutton(g, Text="Apply saved config", ButtonPushedFcn=@(~, ~) obj.act("Apply saved config", @() obj.applyConfig()));
            ac.Layout.Row = 6; ac.Layout.Column = [3 4];
            ab2 = uibutton(g, Text="ABORT excitation", ButtonPushedFcn=@(~, ~) obj.act("Abort excitation", @() obj.Rig.Hd.abort()));
            ab2.Layout.Row = 6; ab2.Layout.Column = [5 6];
        end

        function buildOperator(obj, tab)
            g = uigridlayout(tab, [6 6], RowHeight={'fit', 'fit', 'fit', 'fit', 'fit', '1x'}, ColumnWidth={150, 100, 100, 280, 260, '1x'});
            uilabel(g, Text="Tunnel condition", FontWeight="bold");
            obj.UI.speed = obj.labelled(g, "Speed (m/s)", 2, 0);
            obj.UI.alpha = obj.labelled(g, "Incidence alpha (deg)", 3, 0);
            obj.UI.beta = obj.labelled(g, "Yaw beta (deg)", 4, 0);
            axes3 = ["speed" "incidence" "yaw"];
            for k = 1:3
                bk = uibutton(g, Text="Set " + axes3(k), ButtonPushedFcn=@(~, ~) obj.act("Set " + axes3(k), @() obj.applyAxis(axes3(k))));
                bk.Layout.Row = k + 1; bk.Layout.Column = 3;
                obj.UI.setBtn(k) = bk;
            end
            for k = 1:2
                nm = ["Incidence" "Yaw"];
                lb = uilabel(g, Text=nm(k) + " set by", HorizontalAlignment="right");
                lb.Layout.Row = k + 2; lb.Layout.Column = 5;
                dd = uidropdown(g, Items={'Auto (from attachment)', 'Operator', 'Model'}, Value="Auto (from attachment)", ...
                    Tooltip="Operator: the console moves it. Model: the model's control loop does (the box is its target in deg; the console's angle is not set or read).", ...
                    ValueChangedFcn=@(~, ~) obj.updateSetBy());
                dd.Layout.Row = k + 2; dd.Layout.Column = 6;
                if k == 1, obj.UI.pitchBy = dd; else, obj.UI.yawBy = dd; end
            end
            ap = uibutton(g, Text="Set all three", FontWeight="bold", ButtonPushedFcn=@(~, ~) obj.act("Apply condition", @() obj.applyCondition()));
            ap.Layout.Row = 2; ap.Layout.Column = 4;
            rd = uibutton(g, Text="Read now", ButtonPushedFcn=@(~, ~) obj.act("Read condition", @() obj.readCondition()));
            rd.Layout.Row = 3; rd.Layout.Column = 4;
            st = uibutton(g, Text="Stop wind (speed 0)", ButtonPushedFcn=@(~, ~) obj.act("Wind off", @() obj.windOff()));
            st.Layout.Row = 4; st.Layout.Column = 4;
            obj.UI.moveFirst = uicheckbox(g, Text="A steady point moves to this condition first (else it samples where the tunnel is)", Value=true);
            obj.UI.moveFirst.Layout.Row = 2; obj.UI.moveFirst.Layout.Column = [5 6];
            lbl = uilabel(g, Text="Sample", FontWeight="bold");
            lbl.Layout.Row = 5; lbl.Layout.Column = 1;
            obj.UI.sampleS = obj.cellField(g, 5, 2, 5, "s");
            obj.UI.pointName = uieditfield(g, "text", Value="", Placeholder="point name");
            obj.UI.pointName.Layout.Row = 5; obj.UI.pointName.Layout.Column = 3;
            sb = uibutton(g, Text="Take steady point (operator + model)", FontWeight="bold", ButtonPushedFcn=@(~, ~) obj.act("Steady point", @() obj.takePoint("Steady")));
            sb.Layout.Row = 5; sb.Layout.Column = 4;
            zb = uibutton(g, Text="Take ZERO point (wind off, 0, 0)", ButtonPushedFcn=@(~, ~) obj.act("Zero point", @() obj.takePoint("Zero")));
            zb.Layout.Row = 5; zb.Layout.Column = 5;
            ob = uibutton(g, Text="Operator sample only (not saved)", ButtonPushedFcn=@(~, ~) obj.act("Operator sample", @() obj.operatorOnly()));
            ob.Layout.Row = 5; ob.Layout.Column = 6;
            obj.UI.opTable = uitable(g, ColumnName={'Quantity', 'Value'}, ColumnWidth={220, 220}, Data=cell(0, 2));
            obj.UI.opTable.Layout.Row = 6; obj.UI.opTable.Layout.Column = [1 6];
        end

        function buildGust(obj, tab)
            g = uigridlayout(tab, [7 8], RowHeight={'fit', 'fit', 'fit', 'fit', 'fit', 'fit', '1x'}, ...
                ColumnWidth={140, 110, 130, 110, 160, 110, 130, '1x'});
            uilabel(g, Text="Gust", FontWeight="bold");
            obj.UI.gType = uidropdown(g, Items={'OneMinusCosine', 'Sine', 'Chirp', 'Turbulence'}, Value="OneMinusCosine");
            obj.UI.gType.Layout.Row = 1; obj.UI.gType.Layout.Column = 2;
            obj.UI.gAmp = obj.pair(g, 2, 1, "Amplitude (deg)", 5);
            obj.UI.gFreq = obj.pair(g, 2, 3, "Frequency (Hz)", 0.5);
            obj.UI.gCycles = obj.pair(g, 2, 5, "Cycles (sine)", 4);
            obj.UI.gDelay = obj.pair(g, 2, 7, "Start delay (s)", 1);
            obj.UI.gF0 = obj.pair(g, 3, 1, "Chirp f0 (Hz)", 0.5);
            obj.UI.gF1 = obj.pair(g, 3, 3, "Chirp f1 (Hz)", 4);
            obj.UI.gDur = obj.pair(g, 3, 5, "Duration (chirp/turb, s)", 15);
            obj.UI.gTail = obj.pair(g, 3, 7, "Capture tail (s)", 3);
            obj.UI.gProfile = obj.pair(g, 4, 1, "Turb profile", 0);
            obj.UI.gOffset = obj.pair(g, 4, 3, "Turb start offset (s)", 0);
            obj.UI.gMode = uidropdown(g, Items={'CONSTANT_AMPLITUDE', 'CONSTANT_ENERGY'}, Value="CONSTANT_AMPLITUDE");
            obj.UI.gMode.Layout.Row = 4; obj.UI.gMode.Layout.Column = [5 6];
            ab = uibutton(g, Text="Arm gust only", ButtonPushedFcn=@(~, ~) obj.act("Arm gust", @() obj.armGustOnly()));
            ab.Layout.Row = 5; ab.Layout.Column = [1 2];
            ss = uibutton(g, Text="Soft stop vanes", ButtonPushedFcn=@(~, ~) obj.act("Soft stop vanes", @() obj.softStopVanes()));
            ss.Layout.Row = 5; ss.Layout.Column = 3;
            rs = uibutton(g, Text="Read vane status", ButtonPushedFcn=@(~, ~) obj.act("Vane status", @() obj.readVanes()));
            rs.Layout.Row = 5; rs.Layout.Column = [4 5];
            sh = uibutton(g, Text="Take steady point here (operator + model)", ...
                ButtonPushedFcn=@(~, ~) obj.act("Steady point", @() obj.takePoint("Steady", true)));
            sh.Layout.Row = 5; sh.Layout.Column = [6 8];
            fb = uibutton(g, Text="RUN GUST: arm vanes + model capture, fire (TRIG_OUT triggers the vanes)", FontWeight="bold", ...
                BackgroundColor=[0.95 0.8 0.5], ButtonPushedFcn=@(~, ~) obj.act("Gust point", @() obj.takeGust()));
            fb.Layout.Row = 6; fb.Layout.Column = [1 6];
            obj.UI.gName = uieditfield(g, "text", Value="", Placeholder="point name");
            obj.UI.gName.Layout.Row = 6; obj.UI.gName.Layout.Column = [7 8];
            obj.UI.gText = uilabel(g, Text="Vanes: not read yet.");
            obj.UI.gText.Layout.Row = 7; obj.UI.gText.Layout.Column = [1 3]; obj.UI.gText.VerticalAlignment = "top";
            obj.UI.gAx = uiaxes(g);
            obj.UI.gAx.Layout.Row = 7; obj.UI.gAx.Layout.Column = [4 8];
            title(obj.UI.gAx, "last gust capture"); xlabel(obj.UI.gAx, "time (s)"); ylabel(obj.UI.gAx, "angle (deg)");
        end

        function buildRun(obj, tab)
            g = uigridlayout(tab, [6 6], RowHeight={'fit', 'fit', 'fit', 'fit', 'fit', '1x'}, ColumnWidth={150, 140, 140, 150, 150, '1x'});
            uilabel(g, Text="Save folder", FontWeight="bold");
            obj.UI.root = uieditfield(g, "text", Value=char(fullfile(pwd, "data")));
            obj.UI.root.Layout.Column = [2 4];
            bb = uibutton(g, Text="Browse...", ButtonPushedFcn=@(~, ~) obj.browse());
            bb.Layout.Row = 1; bb.Layout.Column = 5;
            lbl = uilabel(g, Text="Run name", FontWeight="bold");
            lbl.Layout.Row = 2; lbl.Layout.Column = 1;
            obj.UI.runName = uieditfield(g, "text", Value="Interactive");
            obj.UI.runName.Layout.Row = 2; obj.UI.runName.Layout.Column = [2 3];
            lbl = uilabel(g, Text="Model state", FontWeight="bold");
            lbl.Layout.Row = 3; lbl.Layout.Column = 1;
            obj.UI.attach = uidropdown(g, Items={'Rigid', 'FreePitch', 'FreePitchYaw', 'FreePitchRollYaw'}, Value="Rigid");
            obj.UI.attach.Layout.Row = 3; obj.UI.attach.Layout.Column = 2;
            obj.UI.attach.ValueChangedFcn = @(~, ~) obj.updateSetBy();
            obj.UI.wingtips = uicheckbox(g, Text="Wingtips locked", Value=true);
            obj.UI.wingtips.Layout.Row = 3; obj.UI.wingtips.Layout.Column = 3;
            obj.UI.notes = uieditfield(g, "text", Placeholder="notes for the run");
            obj.UI.notes.Layout.Row = 4; obj.UI.notes.Layout.Column = [1 4];
            nb = uibutton(g, Text="New run (takes next run number)", ButtonPushedFcn=@(~, ~) obj.newRun());
            nb.Layout.Row = 5; nb.Layout.Column = [1 2];
            ob = uibutton(g, Text="Open run folder", ButtonPushedFcn=@(~, ~) obj.openFolder());
            ob.Layout.Row = 5; ob.Layout.Column = 3;
            obj.UI.points = uitable(g, ColumnName={'Test', 'Type', 'Name', 'Speed', 'Alpha', 'Beta', 'Valid', 'Samples', 'Time'}, Data=cell(0, 9));
            obj.UI.points.Layout.Row = 6; obj.UI.points.Layout.Column = [1 6];
        end

        function e = numField(~, g, label, row, col, val)
            lb = uilabel(g, Text=label, HorizontalAlignment="right");
            lb.Layout.Row = row; lb.Layout.Column = col;
            e = uieditfield(g, "numeric", Value=val);
            e.Layout.Row = row; e.Layout.Column = col + 1;
        end

        function e = cellField(~, g, row, col, val, tip)
            e = uieditfield(g, "numeric", Value=val, Tooltip=tip);
            e.Layout.Row = row; e.Layout.Column = col;
        end

        function e = labelled(~, g, label, row, val)
            lb = uilabel(g, Text=label, HorizontalAlignment="right");
            lb.Layout.Row = row; lb.Layout.Column = 1;
            e = uieditfield(g, "numeric", Value=val);
            e.Layout.Row = row; e.Layout.Column = 2;
        end

        function e = pair(~, g, row, col, label, val)
            lb = uilabel(g, Text=label, HorizontalAlignment="right");
            lb.Layout.Row = row; lb.Layout.Column = col;
            e = uieditfield(g, "numeric", Value=val);
            e.Layout.Row = row; e.Layout.Column = col + 1;
        end
    end

    % ============================================================ actions
    methods (Access = private)
        function act(obj, label, fcn)
            %ACT Run one button action: one at a time, errors shown rather than thrown.
            if obj.Busy, return, end
            obj.Busy = true;
            obj.setStatus("Working: " + label + " ...");
            drawnow;
            try
                fcn();
                obj.setStatus(label + ": done (" + string(datetime("now", Format="HH:mm:ss")) + ")");
            catch ME
                obj.setStatus(label + " FAILED: " + string(ME.message));
                if ~isempty(obj.Fig) && isvalid(obj.Fig)
                    uialert(obj.Fig, ME.message, label + " failed");
                end
            end
            obj.Busy = false;
            obj.refreshConnections();
        end

        function setStatus(obj, text)
            if ~isempty(obj.UI) && isfield(obj.UI, "status") && isvalid(obj.UI.status)
                obj.UI.status.Text = char(text);
            end
        end

        function clearChanged(obj)
            if ~isempty(obj.Runner), obj.Runner.AreaClear = obj.UI.clear.Value; end
            obj.UI.clear.FontColor = ternary(obj.UI.clear.Value, [0.1 0.55 0.1], [0.75 0.1 0.1]);
        end

        function refreshConnections(obj)
            r = obj.Rig;
            obj.UI.modelState.Text = obj.connText(r.Hd, "model");
            obj.UI.opState.Text = obj.connText(r.Ohb, "operator");
            obj.UI.gvState.Text = obj.connText(r.Gv, "gust");
        end

        function s = connText(~, piece, ~)
            s = ternary(isempty(piece), "not connected", "connected");
        end

        function connectModel(obj)
            obj.Rig.connectModel(string(obj.UI.modelIP.Value));
            obj.refreshModel();
        end

        function disconnectModel(obj)
            obj.Rig.disconnectModel();
        end

        function connectOperator(obj)
            obj.Rig.connectOperator(string(obj.UI.opIP.Value), Token=string(obj.UI.opToken.Value));
        end

        function disconnectOperator(obj)
            obj.Rig.disconnectOperator();
        end

        function connectGust(obj)
            obj.Rig.connectGust(string(obj.UI.gvURL.Value));
            obj.readVanes();
        end

        function disconnectGust(obj)
            obj.Rig.disconnectGust();
        end

        function abortAll(obj)
            % always available and never blocked by the busy flag: best effort to make everything safe
            try
                if ~isempty(obj.Rig.Gv), obj.Rig.Gv.softStop(); end
            catch
            end
            try
                if ~isempty(obj.Rig.Hd)
                    obj.Rig.Hd.abort();
                    obj.Rig.Hd.disableControl("all");
                end
            catch
            end
            obj.setStatus("ABORT sent to the vanes and the model (excitation stopped, controllers off).");
        end

        % ---- model
        function setServos(obj, idx)
            %SETSERVOS Move the surfaces idx (indices into wt.hasta.HDCh) to the angles in their boxes.
            obj.Rig.require("Hd");
            obj.requireClear("move the servos");
            surf = enumeration("wt.hasta.HDCh");
            angles = arrayfun(@(k) obj.UI.srvEdit(k).Value, idx);
            obj.Rig.Hd.setAngle(surf(idx).', angles);
            obj.setStatus("Servos set: " + strjoin(arrayfun(@(k, a) sprintf("%s %.2f", surf(k).WireName, a), idx, angles), ", "));
        end

        function centreServos(obj)
            obj.Rig.require("Hd");
            obj.requireClear("move the servos");
            surf = enumeration("wt.hasta.HDCh");
            obj.Rig.Hd.setAngle(surf.', 0);
            for k = 1:numel(surf), obj.UI.srvEdit(k).Value = 0; end
        end

        function readServos(obj)
            %READSERVOS Fill the boxes with each surface's trim (the angle the board is holding).
            obj.Rig.require("Hd");
            surf = enumeration("wt.hasta.HDCh");
            for k = 1:numel(surf)
                c = obj.Rig.Hd.getChannel(surf(k));
                if isfield(c, "trimDeg"), obj.UI.srvEdit(k).Value = c.trimDeg; end
            end
        end

        function setLoop(obj, which, on)
            obj.Rig.require("Hd");
            if on
                obj.requireClear("enable a controller");
                if which == "all"
                    for ax = ["pitch" "roll" "yaw"], obj.Rig.Hd.enableControl(ax); end
                else
                    obj.Rig.Hd.enableControl(which);
                end
            else
                obj.Rig.Hd.disableControl(which);
            end
            obj.refreshModel();
        end

        function applyLoop(obj)
            obj.Rig.require("Hd");
            ax = string(obj.UI.loopSel.Value);
            obj.Rig.Hd.setControl(axis=ax, Kp=obj.UI.kp.Value, Ki=obj.UI.ki.Value, Kd=obj.UI.kd.Value, ...
                targetDeg=obj.UI.target.Value, outLimitDeg=obj.UI.outLimit.Value);
        end

        function readLoop(obj)
            obj.Rig.require("Hd");
            c = obj.Rig.Hd.getControl(string(obj.UI.loopSel.Value));
            obj.UI.kp.Value = c.kp; obj.UI.ki.Value = c.ki; obj.UI.kd.Value = c.kd;
            obj.UI.target.Value = c.targetDeg; obj.UI.outLimit.Value = c.outLimitDeg;
        end

        function armExcitation(obj)
            obj.Rig.require("Hd");
            obj.requireClear("arm the excitation");
            obj.Rig.Hd.setExcitation(string(obj.UI.excType.Value), freqHz=obj.UI.excFreq.Value, ...
                amplitudeDeg=obj.UI.excAmp.Value, cycles=obj.UI.excCycles.Value, armed=true);
        end

        function applyConfig(obj)
            obj.Rig.require("Hd");
            rep = obj.Rig.Hd.applyConfig(wt.hasta.BoardConfig.load());
            obj.setStatus(sprintf("Saved config sent: %d applied, %d skipped.", numel(rep.Applied), numel(rep.Skipped)));
        end

        function refreshModel(obj)
            if isempty(obj.Rig.Hd), obj.UI.modelText.Value = "Model not connected."; return, end
            lines = strings(0, 1);
            names = ["pitch" "roll" "yaw"];
            for k = 1:3
                try
                    c = obj.Rig.Hd.getControl(names(k));
                    obj.UI.loopLamp(k).Color = ternary(c.enabled, [0.1 0.7 0.2], [0.6 0.6 0.6]);
                    lines(end + 1) = sprintf("%s loop (ENC%d): %s  Kp %.3g Ki %.3g Kd %.3g target %.2f limit %.1f", names(k), c.port, ...
                        ternary(c.enabled, "ON ", "off"), c.kp, c.ki, c.kd, c.targetDeg, c.outLimitDeg); %#ok<AGROW>
                catch ME
                    lines(end + 1) = names(k) + ": " + string(ME.message); %#ok<AGROW>
                end
            end
            try
                s = obj.Rig.Hd.getSoftStop();
                lines(end + 1) = sprintf("soft stop: %s, stopped=%d, stop count %d, stop switches loops off=%d", ...
                    ternary(s.enabled, "enabled", "ignored"), s.stopped, s.stopCount, s.disableLoops);
                e = obj.Rig.Hd.getExcitation();
                lines(end + 1) = sprintf("excitation: %s armed=%d active=%d", e.type, e.armed, e.active);
            catch
            end
            obj.UI.modelText.Value = cellstr(lines);
        end

        % ---- operator
        function c = uiCondition(obj)
            c = wt.tunnel.Condition(SpeedMs=obj.UI.speed.Value, IncidenceDeg=obj.UI.alpha.Value, YawDeg=obj.UI.beta.Value);
        end

        function applyCondition(obj)
            obj.Rig.require("Ohb");
            obj.ensureRunner();
            obj.Runner.applyCondition(obj.uiCondition(), Force=true);
            obj.readCondition();
        end

        function by = setBy(obj, axis)
            %SETBY "Operator" or "Model": who sets incidence ("pitch") or yaw, from its dropdown (Auto = from the attachment).
            ms = wt.tunnel.ModelState(Attachment=string(obj.UI.attach.Value));
            if axis == "pitch"
                v = string(obj.UI.pitchBy.Value);  by = ms.pitchBy();
            else
                v = string(obj.UI.yawBy.Value);    by = ms.yawBy();
            end
            if v == "Operator" || v == "Model", by = v; end
        end

        function updateSetBy(obj)
            %UPDATESETBY Label the Set buttons for who is in charge, and tell the runner.
            names = ["incidence" "yaw"];
            axes2 = ["pitch" "yaw"];
            for k = 1:2
                txt = "Set " + names(k);
                if obj.setBy(axes2(k)) == "Model", txt = txt + " (model target)"; end
                obj.UI.setBtn(k + 1).Text = char(txt);
            end
            if ~isempty(obj.Runner)
                obj.Runner.PitchBy = obj.setBy("pitch");
                obj.Runner.YawBy = obj.setBy("yaw");
            end
        end

        function applyAxis(obj, which)
            %APPLYAXIS Move just one of speed / incidence / yaw to the value in its box.
            obj.Rig.require("Ohb");
            obj.ensureRunner();
            c = wt.tunnel.Condition();
            switch which
                case "speed", c.SpeedMs = obj.UI.speed.Value;
                case "incidence", c.IncidenceDeg = obj.UI.alpha.Value;
                case "yaw", c.YawDeg = obj.UI.beta.Value;
            end
            obj.Runner.applyCondition(c, Force=true);
            obj.readCondition();
        end

        function readCondition(obj)
            obj.Rig.require("Ohb");
            ohb = obj.Rig.Ohb;
            c = wt.tunnel.Condition(SpeedMs=ohb.readWindSpeed(), IncidenceDeg=ohb.readIncidence(), YawDeg=ohb.readYaw());
            obj.setStatus("Operator console reads " + c.text());
        end

        function windOff(obj)
            obj.Rig.require("Ohb");
            obj.requireClear("change the wind speed");
            obj.Rig.Ohb.SetWindSpeed(0, blocking=true);
            obj.UI.speed.Value = 0;
        end

        function operatorOnly(obj)
            obj.Rig.require("Ohb");
            ohb = obj.Rig.Ohb;
            prev = string(ohb.readLastSample());
            ohb.sample(obj.UI.sampleS.Value);
            pause(obj.UI.sampleS.Value);
            t0 = tic; op = [];
            while toc(t0) < 30 && isempty(op)
                cur = string(ohb.readLastSample());
                if cur ~= prev && cur ~= ""
                    op = wt.OHBData.FromString(cur);
                else
                    pause(0.5);
                end
            end
            if isempty(op), error("wt:tunnel:operatorSample", "The operator console's sample did not arrive."); end
            obj.showOperator(op);
        end

        function takePoint(obj, kind, here)
            if nargin < 3, here = false; end    % here: sample where the tunnel is now, whatever the Operator tab says
            obj.Rig.require("Hd");
            obj.ensureRunner();
            obj.Runner.SampleS = obj.UI.sampleS.Value;
            name = string(obj.UI.pointName.Value);
            if kind == "Zero"
                obj.requireClear("move to the zero condition");
                p = obj.Runner.zeroPoint(ternary(name == "", "zero", name));
            else
                if obj.UI.moveFirst.Value && ~here
                    c = obj.uiCondition();           % move to the condition shown, then sample
                    obj.Runner.applyCondition(c, Force=true);
                elseif ~isempty(obj.Rig.Ohb)
                    c = obj.Runner.readCondition();  % sample where the tunnel is, recording what it reads
                else
                    c = wt.tunnel.Condition();
                end
                p = obj.Runner.steadyPoint(c, name);
            end
            obj.pointSaved(p);
        end

        % ---- gust
        function g = uiGust(obj)
            g = wt.tunnel.GustSpec(string(obj.UI.gType.Value), AmplitudeDeg=obj.UI.gAmp.Value, ...
                FrequencyHz=obj.UI.gFreq.Value, Cycles=obj.UI.gCycles.Value, StartDelayS=obj.UI.gDelay.Value, ...
                ChirpF0Hz=obj.UI.gF0.Value, ChirpF1Hz=obj.UI.gF1.Value, ChirpMode=string(obj.UI.gMode.Value), ...
                DurationS=obj.UI.gDur.Value, ProfileIndex=obj.UI.gProfile.Value, StartOffsetS=obj.UI.gOffset.Value);
        end

        function armGustOnly(obj)
            obj.Rig.require("Gv");
            obj.requireClear("arm the gust vanes");
            g = obj.uiGust();
            g.arm(obj.Rig.Gv);
            obj.readVanes();
            obj.setStatus("Gust armed: " + g.text() + ". Trigger it with the model's TRIG_OUT (RUN GUST) or the hardware trigger.");
        end

        function readVanes(obj)
            obj.Rig.require("Gv");
            s = obj.vaneStatus(3);
            txt = "Vanes: " + string(s.state_name);
            if isfield(s, "both_enabled"), txt = txt + ", drives " + ternary(s.both_enabled, "enabled", "NOT enabled"); end
            if isfield(s, "warning") && s.warning, txt = txt + ". WARNING: " + string(s.warning_text); end
            if isfield(s, "fault") && s.fault, txt = txt + ". FAULT: " + string(s.fault_text); end
            obj.UI.gText.Text = char(txt + newline + obj.steadyNote());
        end

        function s = vaneStatus(obj, attempts)
            %VANESTATUS The vanes' status, retrying a few times: the HMI server has answered 400 right
            %after a soft stop, and then recovered.
            for k = 1:attempts
                try
                    s = obj.Rig.Gv.getStatus();
                    return
                catch ME
                    if k == attempts, rethrow(ME); end
                    pause(0.5);
                end
            end
        end

        function softStopVanes(obj)
            obj.Rig.require("Gv");
            obj.Rig.Gv.softStop();
            t0 = tic;                                      % wait for the vanes to settle back to READY
            state = "";
            while toc(t0) < 20 && state ~= "READY"
                pause(0.5);
                try
                    state = string(obj.Rig.Gv.getStatus().state_name);
                catch
                end
            end
            obj.readVanesQuiet();
            obj.setStatus("Vanes soft-stopped" + ternary(state == "READY", ": READY.", ": not READY yet, press Read vane status."));
        end

        function [isCurrent, c, last] = steadyIsCurrent(obj)
            %STEADYISCURRENT Is the run's latest steady point at the condition the tunnel is at now?
            isCurrent = false; c = wt.tunnel.Condition();
            if ~isempty(obj.Rig.Ohb) && ~isempty(obj.Runner)
                c = obj.Runner.readCondition();
            end
            last = obj.lastSteady();
            if isempty(last), return, end
            sc = last.Meta.Condition;
            isCurrent = abs(sc.SpeedMs - c.SpeedMs) <= 0.5 && abs(sc.IncidenceDeg - c.IncidenceDeg) <= 0.3 ...
                && abs(sc.YawDeg - c.YawDeg) <= 0.3;
        end

        function last = lastSteady(obj)
            last = [];
            if isempty(obj.Store), return, end
            pts = obj.Store.Points;
            for k = numel(pts):-1:1
                if pts(k).Meta.TestType == "Steady", last = pts(k); return, end
            end
        end

        function t = steadyNote(obj)
            last = obj.lastSteady();
            if isempty(last)
                t = "Last steady point: none in this run.";
            else
                t = sprintf("Last steady point: test %d at %s.", last.Meta.TestNumber, last.Meta.Condition.text());
            end
        end

        function takeGust(obj)
            obj.Rig.require("Hd", "Gv");
            obj.requireClear("fire the gust vanes");
            obj.ensureRunner();
            obj.Runner.TailS = obj.UI.gTail.Value;
            g = obj.uiGust();
            name = string(obj.UI.gName.Value);
            try
                c = wt.tunnel.Condition();
                if ~isempty(obj.Rig.Ohb)
                    c = obj.Runner.readCondition();                              % record where the tunnel is
                    if ~obj.steadyIsCurrent()
                        choice = uiconfirm(obj.Fig, "No steady point at the current condition (" + c.text() + "). " + ...
                            "A gust point refers to the latest steady point as the state it started from.", "No steady point here", ...
                            Options=["Take steady point first", "Run gust anyway", "Cancel"], DefaultOption=1, CancelOption=3);
                        if choice == "Cancel", return, end
                        if choice == "Take steady point first"
                            obj.takePoint("Steady", true);
                        end
                    end
                end
                p = obj.Runner.gustPoint(c, g, ternary(name == "", g.text(), name));
            catch ME
                obj.refreshPoints();
                obj.readVanesQuiet();
                rethrow(ME);
            end
            obj.pointSaved(p);
            obj.plotGust(p);
            obj.readVanes();
        end

        function readVanesQuiet(obj)
            try obj.readVanes(); catch, end
        end

        function plotGust(obj, p)
            ax = obj.UI.gAx;
            cla(ax);
            m = p.Model;
            if m.NumSamples < 2, return, end
            hold(ax, "on");
            plot(ax, m.Time, m.EncoderDeg, DisplayName="ENC1 pitch");
            plot(ax, m.Time, m.ELEV_L_Angle, DisplayName="elevator L cmd");
            plot(ax, m.Time, m.RUDDER_Angle, DisplayName="rudder cmd");
            hold(ax, "off");
            legend(ax, Location="best");
            title(ax, sprintf("test %d: %s%s", p.Meta.TestNumber, p.Meta.Name, ternary(p.Meta.Valid, "", "  (INVALID)")));
        end

        % ---- run
        function requireClear(obj, what)
            if ~obj.UI.clear.Value
                error("wt:tunnel:areaNotClear", "Tick 'Area clear' first: this would %s.", what);
            end
        end

        function ms = uiModelState(obj)
            ms = wt.tunnel.ModelState(Attachment=string(obj.UI.attach.Value), WingtipsLocked=obj.UI.wingtips.Value, ...
                PitchSetBy=obj.setBy("pitch"), YawSetBy=obj.setBy("yaw"), Notes=string(obj.UI.notes.Value));
        end

        function newRun(obj)
            if ~isempty(obj.Store)
                obj.Store.close();
            end
            obj.Store = [];
            obj.Runner = [];
            obj.ensureRunner();
        end

        function ensureRunner(obj)
            if isempty(obj.Store)
                board = obj.Rig.modelSnapshot();
                obj.Store = wt.tunnel.RunStore(RootDir=string(obj.UI.root.Value), Name=string(obj.UI.runName.Value), ...
                    RunType="Interactive", ModelState=obj.uiModelState(), Board=board);
                obj.Runner = [];
                obj.setStatus(sprintf("Run %d started in %s", obj.Store.RunNumber, obj.Store.RunDir));
            end
            if isempty(obj.Runner)
                obj.Runner = wt.tunnel.TestRunner(obj.Rig, obj.Store);
                obj.Runner.LogFcn = @(m) obj.setStatus(m);
            end
            obj.Runner.AreaClear = obj.UI.clear.Value;
            obj.Runner.PitchBy = obj.setBy("pitch");
            obj.Runner.YawBy = obj.setBy("yaw");
            obj.UI.runLabel.Text = sprintf("%d", obj.Store.RunNumber);
            obj.UI.nextLabel.Text = sprintf("  next test number %d", wt.testNum.get() + 1);
        end

        function pointSaved(obj, p)
            obj.LastPoint = p;
            obj.refreshPoints();
            obj.UI.nextLabel.Text = sprintf("  last test number %d (%s%s)", p.Meta.TestNumber, p.Meta.TestType, ...
                ternary(p.Meta.Valid, "", ", INVALID"));
            if p.Meta.TestType ~= "Gust"
                obj.showOperator(p.Operator);
            end
        end

        function showOperator(obj, op)
            names = string(properties(op))';
            data = cell(numel(names), 2);
            for k = 1:numel(names)
                v = op.(names(k));
                data{k, 1} = char(names(k));
                if isdatetime(v), data{k, 2} = char(string(v)); else, data{k, 2} = v; end
            end
            obj.UI.opTable.Data = data;
        end

        function refreshPoints(obj)
            if isempty(obj.Store), return, end
            pts = obj.Store.Points;
            data = cell(numel(pts), 9);
            for k = 1:numel(pts)
                m = pts(k).Meta;
                data(k, :) = {m.TestNumber, char(m.TestType), char(m.Name), m.Condition.SpeedMs, m.Condition.IncidenceDeg, ...
                    m.Condition.YawDeg, char(ternary(m.Valid, "yes", "NO")), pts(k).Model.NumSamples, char(string(m.Datetime, "HH:mm:ss"))};
            end
            obj.UI.points.Data = data;
        end

        function browse(obj)
            d = uigetdir(obj.UI.root.Value, "Folder for the run data");
            if ischar(d) || isstring(d)
                if ~isequal(d, 0), obj.UI.root.Value = char(d); end
            end
        end

        function openFolder(obj)
            if isempty(obj.Store), return, end
            winopen(char(obj.Store.RunDir));
        end
    end
end

function out = ternary(cond, a, b)
    if cond, out = a; else, out = b; end
end

function v = zeroToNan(v)
    if v == 0, v = NaN; end
end
