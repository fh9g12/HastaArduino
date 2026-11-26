classdef DaqGui < handle
    %DAQGUI Test panel for the HastaDAQ v2 board: live data over UDP, and every function on buttons.
    %   wt.hasta.DaqGui                       % opens the panel
    %   wt.hasta.DaqGui("192.168.1.107")      % with the board's IP filled in
    %   g = wt.hasta.DaqGui(IP);  delete(g)   % close it from the command line
    %
    %   Typical use: type the board IP, Connect, then Start stream (the board
    %   sends every sample to this PC over UDP, which feeds the Live tab).
    %   Tabs:
    %     Live             rolling plots of all encoders, servo angles, strain, IMU, excitation
    %     Encoders         what is plugged into each port, zero, saved zero offset
    %     Servos           move one surface to an angle, centre all
    %     Control & Excite the pitch controller, the excitation waveform, soft stop, ABORT
    %     Capture          RUN / ARM / FIRE a bounded capture, fetch, plot, save, trigger settings
    %     Log              every command and error
    %
    %   SAFETY: things that can move the surfaces (Servos, enabling the
    %   controller, arming an excitation, a capture with an armed excitation)
    %   are refused until "Area clear, servos may move" is ticked. ABORT is
    %   always available. The panel only talks to the board when you press a
    %   button, apart from reading status twice a second.
    %
    %   Built for the v2 firmware; the plots and most buttons also work on the
    %   original firmware (the encoder, soft-stop and ABORT commands are v2 only).
    %   Checked only against tools/FakeBoard.m, not a live board.

    properties (SetAccess = private)
        Fig
        Hd      % wt.hasta.DaqClient, [] until connected
        Us      % wt.hasta.UdpStream, [] until the stream is started
    end

    properties (Access = private)
        UI = struct()
        Tmr
        Busy (1,1) logical = false
        TickCount (1,1) double = 0
        Plots = struct("ax", {}, "lines", {})
        CapPlots = struct("ax", {}, "lines", {})
        CapturePending (1,1) logical = false
        LastCapture = []
        PollFailures (1,1) double = 0
        Cfg = wt.hasta.BoardConfig.defaults()   % the saved config last loaded / uploaded (wt.hasta.BoardConfig)
        CfgSource (1,1) string = "defaults"
        LogLines string = strings(0, 1)
        Surfaces = enumeration("wt.hasta.HDCh")
    end

    methods
        function obj = DaqGui(boardIP)
            arguments
                boardIP (1,1) string = "192.168.1.107"
            end
            obj.build(boardIP);
            obj.Tmr = timer(ExecutionMode="fixedSpacing", Period=0.1, ...
                TimerFcn=@(~, ~) obj.onTick());
            start(obj.Tmr);
            obj.setConnected(false);
        end

        function delete(obj)
            obj.shutdown();
        end
    end

    % ------------------------------------------------------------------ build
    methods (Access = private)
        function build(obj, boardIP)
            ui = struct();
            fig = uifigure(Name="HastaDAQ test panel", Position=[40 40 1320 820]);
            try fig.WindowState = "maximized"; catch, end   % fill the screen (needs R2021a or later)
            fig.CloseRequestFcn = @(~, ~) obj.shutdown();
            obj.Fig = fig;
            root = uigridlayout(fig, [3 1], RowHeight={'fit', '1x', 'fit'}, Padding=[6 6 6 6], RowSpacing=4);

            % ---- top bar
            top = uigridlayout(root, [2 11], RowHeight={'fit', 'fit'}, Padding=[0 0 0 0], ...
                ColumnWidth={70, 130, 80, 80, 60, 24, '1x', 0, 0, 0, 0});
            top.Layout.Row = 1;
            put(uilabel(top, Text="Board IP"), 1, 1);
            ui.ip = put(uieditfield(top, "text", Value=char(boardIP)), 1, 2);
            ui.connect = put(uibutton(top, Text="Connect", ButtonPushedFcn=@(~, ~) obj.connectBoard()), 1, 3);
            ui.disconnect = put(uibutton(top, Text="Disconnect", ButtonPushedFcn=@(~, ~) obj.disconnectBoard()), 1, 4);
            ui.ping = put(uibutton(top, Text="Ping", ButtonPushedFcn=@(~, ~) obj.doPing()), 1, 5);
            ui.lamp = put(uilamp(top, Color=[0.6 0.6 0.6]), 1, 6);
            ui.status = put(uilabel(top, Text="Not connected"), 1, 7);
            % row 2: stream + safety + abort
            row2 = uigridlayout(top, [1 12], Padding=[0 0 0 0], ColumnSpacing=6, ...
                ColumnWidth={60, 120, 60, 60, 60, 60, 110, 150, '1x', 200, 110, 90});
            row2.Layout.Row = 2; row2.Layout.Column = [1 11];
            put(uilabel(row2, Text="PC IP"), 1, 1);
            ui.pcip = put(uieditfield(row2, "text", Value=''), 1, 2);
            put(uilabel(row2, Text="UDP port"), 1, 3);
            ui.udpPort = put(uieditfield(row2, "numeric", Value=5026, Limits=[1 65535], RoundFractionalValues=true, ValueDisplayFormat='%d'), 1, 4);
            put(uilabel(row2, Text="Rate Hz"), 1, 5);
            ui.udpRate = put(uieditfield(row2, "numeric", Value=50, Limits=[1 500]), 1, 6);
            ui.stream = put(uibutton(row2, Text="Start stream", ButtonPushedFcn=@(~, ~) obj.toggleStream()), 1, 7);
            ui.streamInfo = put(uilabel(row2, Text="stream off"), 1, 8);
            ui.safe = put(uicheckbox(row2, Text="Area clear, servos may move", Value=false, ...
                ValueChangedFcn=@(~, ~) obj.safetyChanged()), 1, 10);
            ui.abort = put(uibutton(row2, Text="ABORT", FontWeight="bold", BackgroundColor=[0.85 0.15 0.15], ...
                FontColor=[1 1 1], ButtonPushedFcn=@(~, ~) obj.act(@() obj.Hd.abort(), "ABORT")), 1, 11);
            ui.pcipAuto = put(uibutton(row2, Text="Auto PC IP", ButtonPushedFcn=@(~, ~) obj.autoPcIp()), 1, 12);

            tabs = uitabgroup(root);
            tabs.Layout.Row = 2;
            ui.tabs = tabs;
            obj.UI = ui;

            obj.buildLive(uitab(tabs, Title="Live"));
            obj.buildEncoders(uitab(tabs, Title="Encoders"));
            obj.buildServos(uitab(tabs, Title="Servos"));
            obj.buildControl(uitab(tabs, Title="Control & Excite"));
            obj.buildStrain(uitab(tabs, Title="Strain gauges"));
            obj.buildCapture(uitab(tabs, Title="Capture"));
            obj.buildLog(uitab(tabs, Title="Log"));

            bottom = uilabel(root, Text="Checked against the fake board only. A button talks to the board only when pressed.", ...
                FontColor=[0.4 0.4 0.4]);
            bottom.Layout.Row = 3;
            obj.autoPcIp();
            [obj.Cfg, obj.CfgSource] = wt.hasta.BoardConfig.load();
            obj.showCfg(); obj.showLoopCfg();
        end

        function buildLive(obj, tab)
            ui = obj.UI;
            g = uigridlayout(tab, [3 3], ColumnWidth={'1x', '1x', 250}, RowHeight={'1x', '1x', '1x'});
            specs = liveSpecs();
            obj.Plots = struct("ax", {}, "lines", {});
            for a = 1:numel(specs)
                ax = uiaxes(g);
                ax.Layout.Row = ceil(a / 2); ax.Layout.Column = mod(a - 1, 2) + 1;
                title(ax, specs(a).title); ylabel(ax, specs(a).ylabel, Interpreter="none"); xlabel(ax, "seconds ago");
                grid(ax, "on"); hold(ax, "on");
                lines = gobjects(1, numel(specs(a).names));
                for k = 1:numel(lines)
                    lines(k) = plot(ax, NaN, NaN, DisplayName=char(specs(a).names(k)));
                end
                legend(ax, "Location", "northwest", "NumColumns", 2, "Interpreter", "none");
                obj.Plots(a).ax = ax; obj.Plots(a).lines = lines;
            end
            side = uigridlayout(g, [6 1], RowHeight={'fit', 'fit', 'fit', 'fit', 'fit', '1x'}, Padding=[0 0 0 0]);
            side.Layout.Row = [1 3]; side.Layout.Column = 3;
            uilabel(side, Text="Window (s)");
            ui.window = uieditfield(side, "numeric", Value=10, Limits=[1 300]);
            ui.pause = uicheckbox(side, Text="Pause plots", Value=false);
            uibutton(side, Text="Clear stream buffer", ButtonPushedFcn=@(~, ~) obj.clearStream());
            uilabel(side, Text="Latest sample");
            ui.readout = uitextarea(side, Editable="off", FontName="Courier New", FontSize=11);
            obj.UI = ui;
        end

        function buildEncoders(obj, tab)
            ui = obj.UI;
            g = uigridlayout(tab, [10 12], RowHeight=[{'fit'}, repmat({'fit'}, 1, 5), {'fit', 'fit', 'fit', '1x'}], ...
                ColumnWidth={130, 90, 70, 85, 45, 55, 75, 95, 50, 55, 80, '1x'}, ColumnSpacing=6);
            heads = ["Port" "Type" "" "Angle (deg)" "Valid" "Invert" "" "Raw zero (deg)" "" "" "" "Saved zero (config file)"];
            for c = 1:numel(heads), put(uilabel(g, Text=char(heads(c)), FontWeight="bold"), 1, c); end
            portNames = ["ENC1 pitch (SPI)" "ENC2 roll (SPI)" "ENC3 yaw (SPI)" "ENC4 (SSI1)" "ENC5 (SSI2)"];
            for p = 1:5
                r = p + 1;
                put(uilabel(g, Text=char(portNames(p))), r, 1);
                if p <= 3, items = {'none', 'mt6835', 'orbis', 'orbis_mt'}; else, items = {'none', 'rm08'}; end
                ui.encType(p) = put(uidropdown(g, Items=items, Value=items{1}), r, 2);
                put(uibutton(g, Text="Set type", ButtonPushedFcn=@(~, ~) obj.setEncType(p)), r, 3);
                ui.encDeg(p) = put(uilabel(g, Text="--", FontName="Courier New"), r, 4);
                ui.encValid(p) = put(uilamp(g, Color=[0.6 0.6 0.6]), r, 5);
                ui.encInvert(p) = put(uicheckbox(g, Text="", Value=false, ...
                    Tooltip="Flip the sign of this encoder's angle. Sent to the board and saved in the config file.", ...
                    ValueChangedFcn=@(s, ~) obj.invertChanged(p, s.Value)), r, 6);
                put(uibutton(g, Text="Zero here", ButtonPushedFcn=@(~, ~) obj.zeroEnc(p)), r, 7);
                ui.encOff(p) = put(uieditfield(g, "numeric", Value=0, ValueDisplayFormat='%.4f'), r, 8);
                put(uibutton(g, Text="Read", ButtonPushedFcn=@(~, ~) obj.readOffset(p)), r, 9);
                put(uibutton(g, Text="Apply", ButtonPushedFcn=@(~, ~) obj.applyOffset(p)), r, 10);
                put(uibutton(g, Text="Save zero", Tooltip="Read this encoder's zero from the board and keep it in the config file", ...
                    ButtonPushedFcn=@(~, ~) obj.saveZero(p)), r, 11);
                ui.encSaved(p) = put(uilabel(g, Text="--", FontName="Courier New"), r, 12);
            end
            btn = uibutton(g, Text="Read all types and status", ButtonPushedFcn=@(~, ~) obj.readEncoders());
            btn.Layout.Row = 7; btn.Layout.Column = [1 3];
            up = uibutton(g, Text="Re-send saved config to board", ButtonPushedFcn=@(~, ~) obj.uploadConfig());
            up.Layout.Row = 7; up.Layout.Column = [4 8];
            ui.cfgInfo = uilabel(g, Text="Config: not loaded", FontName="Courier New");
            ui.cfgInfo.Layout.Row = 8; ui.cfgInfo.Layout.Column = [1 12];
            note = uilabel(g, WordWrap="on", Text=["The board forgets types, zeros and orientation on every reboot (types come back from the firmware defaults). " ...
                "The orientation tick and 'Save zero' keep them in the config file (and a MATLAB preference copy), and everything saved is sent to the board when you Connect. " ...
                "Zeroing, re-orienting or reconfiguring an encoder is refused while its control loop is enabled (ENC1 pitch, ENC2 roll, ENC3 yaw). " ...
                "ENC4/ENC5 are the SSI ports (RM08 only). The angle shown comes from the UDP stream when it is running, else from ENCODERS?."]);
            note.Layout.Row = 9; note.Layout.Column = [1 12]; note.VerticalAlignment = "top";
            obj.UI = ui;
        end

        function buildServos(obj, tab)
            ui = obj.UI;
            g = uigridlayout(tab, [9 7], RowHeight=[{'fit'}, repmat({'fit'}, 1, 5), {'fit', 60, '1x'}], ...
                ColumnWidth={110, '1x', 90, 70, 110, 260, 60}, ColumnSpacing=8);
            heads = ["Surface" "Angle (deg from centre)" "" "" "Commanded now" "Mix: trim / exc / ctrl pitch roll yaw" ""];
            for c = 1:numel(heads), put(uilabel(g, Text=char(heads(c)), FontWeight="bold"), 1, c); end
            lim = wt.hasta.DaqClient.MaxAngleDeg;
            for k = 1:numel(obj.Surfaces)
                r = k + 1;
                put(uilabel(g, Text=char(obj.Surfaces(k).WireName)), r, 1);
                ui.srvSlider(k) = put(uislider(g, Limits=[-lim lim], Value=0, MajorTicks=[-45 -30 -15 0 15 30 45], MinorTicks=[]), r, 2);
                ui.srvEdit(k) = put(uieditfield(g, "numeric", Value=0, Limits=[-lim lim], ValueDisplayFormat='%.2f'), r, 3);
                ui.srvSlider(k).ValueChangedFcn = @(s, ~) obj.syncServo(k, s.Value);
                ui.srvEdit(k).ValueChangedFcn = @(s, ~) obj.syncServo(k, s.Value);
                put(uibutton(g, Text="Set", ButtonPushedFcn=@(~, ~) obj.setServo(k)), r, 4);
                ui.srvNow(k) = put(uilabel(g, Text="--", FontName="Courier New"), r, 5);
                ui.srvMix(k) = put(uilabel(g, Text="--", FontName="Courier New"), r, 6);
            end
            b1 = uibutton(g, Text="Centre all (0 deg)", ButtonPushedFcn=@(~, ~) obj.centreAll());
            b1.Layout.Row = 7; b1.Layout.Column = [1 2];
            b2 = uibutton(g, Text="Read mix from board", ButtonPushedFcn=@(~, ~) obj.readMix());
            b2.Layout.Row = 7; b2.Layout.Column = [3 5];
            note = uilabel(g, WordWrap="on", Text=["Set puts a surface at a fixed angle: it also zeroes that surface's excitation and controller gains, " ...
                "so nothing else is added. Re-enable them on the Control & Excite tab. Needs 'Area clear' ticked. " ...
                "Angles are clamped to +/-48.06 deg on the board."]);
            note.Layout.Row = 8; note.Layout.Column = [1 7]; note.VerticalAlignment = "top";
            obj.UI = ui;
        end

        function buildControl(obj, tab)
            ui = obj.UI;
            g = uigridlayout(tab, [1 3], ColumnWidth={'1x', '1.3x', '1x'}, Scrollable="on");
            % --- controller
            left = uigridlayout(g, [3 1], RowHeight={172, 280, 305}, Padding=[0 0 0 0], RowSpacing=4, Scrollable="on");
            left.Layout.Column = 1;
            % on/off for each loop, and all three
            pk = uipanel(left, Title="Controllers on the board");
            pk.Layout.Row = 1;
            kg = uigridlayout(pk, [5 4], RowHeight=repmat({"fit"}, 1, 5), ColumnWidth={26, "1x", 70, 70}, Padding=[6 4 6 4], RowSpacing=4);
            loopNames = ["Pitch (ENC1)" "Roll (ENC2)" "Yaw (ENC3)"];
            axisKeys = ["pitch" "roll" "yaw"];
            for a = 1:3
                ui.loopLamp(a) = put(uilamp(kg, Color=[0.6 0.6 0.6], Tooltip="grey = off, green = running, amber = on but its encoder is not valid (outputs 0), red = output at its limit"), a, 1);
                ui.loopText(a) = put(uilabel(kg, Text=char(loopNames(a) + "  off")), a, 2);
                put(uibutton(kg, Text="Enable", ButtonPushedFcn=@(~, ~) obj.enableAxis(axisKeys(a))), a, 3);
                put(uibutton(kg, Text="Disable", ButtonPushedFcn=@(~, ~) obj.disableAxis(axisKeys(a))), a, 4);
            end
            ea = uibutton(kg, Text="ENABLE ALL (moves surfaces)", ButtonPushedFcn=@(~, ~) obj.enableAll());
            ea.Layout.Row = 4; ea.Layout.Column = [1 3];
            da = uibutton(kg, Text="Disable all", FontWeight="bold", ButtonPushedFcn=@(~, ~) obj.disableCtrl(true));
            da.Layout.Row = 4; da.Layout.Column = 4;
            kn = uilabel(kg, WordWrap="on", Text="Enable uses the settings last applied or loaded from the config file. State comes from the UDP stream.");
            kn.Layout.Row = 5; kn.Layout.Column = [1 4]; kn.VerticalAlignment = "top";
            pc = uipanel(left, Title="Controller (error = encoder - target)");
            pc.Layout.Row = 2;
            cg = uigridlayout(pc, [9 2], RowHeight=repmat({"fit"}, 1, 9), ColumnWidth={110, "1x"}, Padding=[6 4 6 4], RowSpacing=4);
            put(uilabel(cg, Text="Loop"), 1, 1);
            ui.ctrlAxis = put(uidropdown(cg, Items={'pitch (ENC1)', 'roll (ENC2)', 'yaw (ENC3)'}, ItemsData={'pitch', 'roll', 'yaw'}, ...
                Value='pitch', ValueChangedFcn=@(~, ~) obj.axisChanged()), 1, 2);
            names = ["Kp" "Ki" "Kd" "Target (deg)" "Output limit (deg)"];
            defaults = [0.1 0.2 0.05 0 20];
            ui.ctrl = gobjects(1, 5);
            for i = 1:5
                put(uilabel(cg, Text=char(names(i))), i + 1, 1);
                ui.ctrl(i) = put(uieditfield(cg, "numeric", Value=defaults(i)), i + 1, 2);
            end
            c1 = uibutton(cg, Text="Apply settings (does not enable)", ButtonPushedFcn=@(~, ~) obj.applyCtrl());
            c1.Layout.Row = 7; c1.Layout.Column = [1 2];
            c2 = uibutton(cg, Text="Save this loop's settings (config file)", ButtonPushedFcn=@(~, ~) obj.saveCtrl());
            c2.Layout.Row = 8; c2.Layout.Column = [1 2];
            c4 = uibutton(cg, Text="Read this loop from board", ButtonPushedFcn=@(~, ~) obj.readCtrl());
            c4.Layout.Row = 9; c4.Layout.Column = [1 2];
            % per-surface share of each loop
            pg = uipanel(left, Title="How much of each loop each surface gets (-1 .. 1)");
            pg.Layout.Row = 3;
            gg = uigridlayout(pg, [8 4], RowHeight=repmat({"fit"}, 1, 8), ColumnWidth={90, "1x", "1x", "1x"}, Padding=[6 4 6 4], RowSpacing=4);
            axisHeads = ["Pitch" "Roll" "Yaw"];
            for c = 1:3, put(uilabel(gg, Text=char(axisHeads(c)), FontWeight="bold"), 1, c + 1); end
            for k = 1:numel(obj.Surfaces)
                put(uilabel(gg, Text=char(obj.Surfaces(k).WireName)), k + 1, 1);
                for a = 1:3
                    ui.gain(k, a) = put(uieditfield(gg, "numeric", Value=0, Limits=[-1 1], ValueDisplayFormat='%.2f'), k + 1, a + 1);
                end
            end
            gb = uigridlayout(gg, [1 3], Padding=[0 0 0 0], ColumnSpacing=4);
            gb.Layout.Row = 7; gb.Layout.Column = [1 4];
            uibutton(gb, Text="Apply", ButtonPushedFcn=@(~, ~) obj.applyGains());
            uibutton(gb, Text="Save (config)", ButtonPushedFcn=@(~, ~) obj.saveGains());
            uibutton(gb, Text="Read", ButtonPushedFcn=@(~, ~) obj.readGains());
            gn = uilabel(gg, WordWrap="on", Text=["Surface output = trim + excitation gain x excitation + pitch gain x pitch loop + roll gain x roll loop + yaw gain x yaw loop. " ...
                "The loops: pitch ENC1, roll ENC2, yaw ENC3. Gains of surfaces whose loop is enabled move them; needs 'Area clear'."]);
            gn.Layout.Row = 8; gn.Layout.Column = [1 4]; gn.VerticalAlignment = "top";
            % --- excitation
            pe = uipanel(g, Title="Excitation (shared waveform)");
            eg = uigridlayout(pe, [14 2], RowHeight=repmat({'fit'}, 1, 14), ColumnWidth={110, '1x'});
            put(uilabel(eg, Text="Type"), 1, 1);
            ui.excType = put(uidropdown(eg, Items={'sine', 'cosine', 'chirp', 'step', 'stepseq'}, Value='sine'), 1, 2);
            en = ["freqHz" "f0" "f1" "periodS" "amplitudeDeg" "cycles" "delayS"];
            el = ["Freq (Hz) [sine]" "f0 (Hz) [chirp]" "f1 (Hz) [chirp]" "Period (s) [cosine/chirp]" "Amplitude (deg)" "Cycles (0 = until disarmed)" "Delay after trigger (s)"];
            ed = [1 0.5 5 10 1 5 0];
            ui.excNames = en; ui.exc = gobjects(1, 7);
            for i = 1:7
                put(uilabel(eg, Text=char(el(i))), i + 1, 1);
                ui.exc(i) = put(uieditfield(eg, "numeric", Value=ed(i)), i + 1, 2);
            end
            put(uilabel(eg, Text="Surfaces that follow it", FontWeight="bold"), 9, 1);
            for k = 1:numel(obj.Surfaces)
                ui.excCh(k) = uicheckbox(eg, Text=char(obj.Surfaces(k).WireName), Value=false);
            end
            ui.excCh(1).Layout.Row = 10; ui.excCh(1).Layout.Column = 1;
            ui.excCh(2).Layout.Row = 10; ui.excCh(2).Layout.Column = 2;
            ui.excCh(3).Layout.Row = 11; ui.excCh(3).Layout.Column = 1;
            ui.excCh(4).Layout.Row = 11; ui.excCh(4).Layout.Column = 2;
            ui.excCh(5).Layout.Row = 12; ui.excCh(5).Layout.Column = 1;
            bb = uigridlayout(eg, [2 3], Padding=[0 0 0 0], RowHeight={'fit', 'fit'}, RowSpacing=4, ColumnSpacing=4);
            bb.Layout.Row = 13; bb.Layout.Column = [1 2];
            ui.excArm = uibutton(bb, Text="ARM", Tooltip="Send the settings, then arm the excitation and a capture. Nothing moves until a trigger: FIRE, or an edge on the trigger input.", ...
                ButtonPushedFcn=@(~, ~) obj.armExcite(false));
            uibutton(bb, Text="FIRE", Tooltip="The software trigger: starts the armed excitation and its capture now.", ...
                ButtonPushedFcn=@(~, ~) obj.fireCapture());
            runBtn = uibutton(bb, Text="RUN (arm + fire now)", FontWeight="bold", ...
                Tooltip="Send the settings, arm, and start the excitation and capture straight away. MOVES THE SURFACES.", ...
                ButtonPushedFcn=@(~, ~) obj.armExcite(true));
            runBtn.Layout.Row = 2; runBtn.Layout.Column = [1 3];
            dis = uibutton(bb, Text="Disarm", Tooltip="Stop and disarm the excitation (the soft stop and ABORT do the same).", ...
                ButtonPushedFcn=@(~, ~) obj.act(@() obj.Hd.disarmExcitation(), "Disarm excitation"));
            dis.Layout.Row = 1; dis.Layout.Column = 3;
            en2 = uilabel(eg, WordWrap="on", Text=["ARM sends the settings and arms; the surfaces move when a trigger arrives (FIRE, or the trigger input). " ...
                "RUN does ARM and FIRE in one go. The capture's duration and sample rate come from the Capture tab. " ...
                "The excitation only starts if the soft stop is not STOPPED. 'Area clear' must be ticked for ARM and RUN."]);
            en2.Layout.Row = 14; en2.Layout.Column = [1 2]; en2.VerticalAlignment = "top";
            % --- soft stop
            ps = uipanel(g, Title="Soft stop");
            sg = uigridlayout(ps, [7 2], RowHeight=[repmat({"fit"}, 1, 6), {"1x"}], ColumnWidth={"fit", "1x"});
            ui.stopLamp = put(uilamp(sg, Color=[0.6 0.6 0.6]), 1, 1);
            ui.stopText = put(uilabel(sg, Text="unknown"), 1, 2);
            ui.stopCount = put(uilabel(sg, Text="stops: --"), 2, 1); ui.stopCount.Layout.Column = [1 2];
            ui.stopEnabled = uicheckbox(sg, Text="Soft stop enabled (untick on a bench rig with no loop fitted)", Value=true, ...
                ValueChangedFcn=@(s, ~) obj.act(@() obj.Hd.setSoftStopEnabled(s.Value), "Soft stop enable"));
            ui.stopEnabled.Layout.Row = 3; ui.stopEnabled.Layout.Column = [1 2];
            ui.stopDisable = uicheckbox(sg, Text="A stop also switches the controllers OFF", Value=false, ...
                Tooltip="For a model that is stable without the controllers. Saved in the config file and sent on every Connect. After a stop the controllers stay off until you enable them again.", ...
                ValueChangedFcn=@(s, ~) obj.stopDisableChanged(s.Value));
            ui.stopDisable.Layout.Row = 4; ui.stopDisable.Layout.Column = [1 2];
            note = uilabel(sg, WordWrap="on", Text=["Open loop (or cut cable) = STOP: the excitation is halted and disarmed; " ...
                "trim, the controller, SBUS and captures keep running. After boot the input starts in STOP until the loop has been closed for 50 ms. " ...
                "Not saved across a reboot."]);
            note.Layout.Row = 5; note.Layout.Column = [1 2]; note.VerticalAlignment = "top";
            obj.UI = ui;
        end

        function buildStrain(obj, tab)
            ui = obj.UI;
            g = uigridlayout(tab, [6 8], RowHeight={'fit', 'fit', 'fit', 'fit', 'fit', '1x'}, ...
                ColumnWidth={70, 110, 110, 110, 90, 130, 130, '1x'}, ColumnSpacing=8);
            heads = ["ADC" "Raw (mV)" "Gain (units/mV)" "Offset (units)" "Units" "Calibrated" ""];
            for c = 1:numel(heads), put(uilabel(g, Text=char(heads(c)), FontWeight="bold"), 1, c); end
            for c = 1:2
                put(uilabel(g, Text="ADC" + c), c + 1, 1);
                ui.adcMv(c) = put(uilabel(g, Text="--", FontName="Courier New"), c + 1, 2);
                ui.adcGain(c) = put(uieditfield(g, "numeric", Value=1, ValueDisplayFormat='%.6g'), c + 1, 3);
                ui.adcOffset(c) = put(uieditfield(g, "numeric", Value=0, ValueDisplayFormat='%.6g'), c + 1, 4);
                ui.adcUnits(c) = put(uieditfield(g, "text", Value='Nm'), c + 1, 5);
                ui.adcEng(c) = put(uilabel(g, Text="--", FontName="Courier New"), c + 1, 6);
            end
            b1 = uibutton(g, Text="Apply to board", ButtonPushedFcn=@(~, ~) obj.applyStrain());
            b1.Layout.Row = 4; b1.Layout.Column = [1 2];
            b2 = uibutton(g, Text="Save to config file", ButtonPushedFcn=@(~, ~) obj.saveStrain());
            b2.Layout.Row = 4; b2.Layout.Column = [3 4];
            b3 = uibutton(g, Text="Read from board", ButtonPushedFcn=@(~, ~) obj.readStrain());
            b3.Layout.Row = 4; b3.Layout.Column = [5 6];
            note = uilabel(g, WordWrap="on", Text=["The board reports calibrated = gain x mV + offset next to every raw mV reading, in captures and in the UDP stream, so both are logged. " ...
                "Until a gain and offset are applied they are 1 and 0, so calibrated = mV. The values are held in the board's RAM; " ...
                "the config file keeps them and they are sent when you Connect. The units text is only a label kept on the PC. " ...
                "Shown values come from the UDP stream (Start stream) and are averaged over the last 5 s."]);
            note.Layout.Row = 5; note.Layout.Column = [1 8]; note.VerticalAlignment = "top";
            ui.adcAvgNote = uilabel(g, Text="Values shown are a 5 s average.", FontAngle="italic");
            ui.adcAvgNote.Layout.Row = 6; ui.adcAvgNote.Layout.Column = [1 8]; ui.adcAvgNote.VerticalAlignment = "top";
            obj.UI = ui;
        end

        function buildCapture(obj, tab)
            ui = obj.UI;
            g = uigridlayout(tab, [4 2], RowHeight={'fit', '1x', '1x', '1x'}, ColumnWidth={'1x', 300});
            bar = uigridlayout(g, [1 12], Padding=[0 0 0 0], ColumnWidth={70, 60, 70, 60, 80, 80, 80, 130, 120, '1x', 0, 0});
            bar.Layout.Row = 1; bar.Layout.Column = [1 2];
            put(uilabel(bar, Text="Duration s"), 1, 1);
            ui.capDur = put(uieditfield(bar, "numeric", Value=5, Limits=[0.1 120]), 1, 2);
            put(uilabel(bar, Text="Sample Hz"), 1, 3);
            ui.capHz = put(uieditfield(bar, "numeric", Value=100, Limits=[1 200]), 1, 4);
            put(uibutton(bar, Text="RUN", ButtonPushedFcn=@(~, ~) obj.runCapture(true)), 1, 5);
            put(uibutton(bar, Text="ARM", ButtonPushedFcn=@(~, ~) obj.runCapture(false)), 1, 6);
            put(uibutton(bar, Text="FIRE", ButtonPushedFcn=@(~, ~) obj.fireCapture()), 1, 7);
            put(uibutton(bar, Text="Save capture...", ButtonPushedFcn=@(~, ~) obj.saveCapture()), 1, 8);
            ui.capStatus = put(uilabel(bar, Text="idle"), 1, 9);
            ui.capStatus.Layout.Column = [9 10];
            specs = liveSpecs();
            pick = [1 2 6];
            obj.CapPlots = struct("ax", {}, "lines", {});
            for i = 1:3
                ax = uiaxes(g);
                ax.Layout.Row = 1 + i; ax.Layout.Column = 1;
                title(ax, specs(pick(i)).title); ylabel(ax, specs(pick(i)).ylabel, Interpreter="none"); xlabel(ax, "capture time (s)");
                grid(ax, "on"); hold(ax, "on");
                lines = gobjects(1, numel(specs(pick(i)).names));
                for k = 1:numel(lines)
                    lines(k) = plot(ax, NaN, NaN, DisplayName=char(specs(pick(i)).names(k)));
                end
                legend(ax, "Location", "northwest", "NumColumns", 2, "Interpreter", "none");
                obj.CapPlots(i).ax = ax; obj.CapPlots(i).lines = lines;
            end
            % triggers
            pt = uipanel(g, Title="Triggers");
            pt.Layout.Row = [2 4]; pt.Layout.Column = 2;
            tg = uigridlayout(pt, [6 2], RowHeight=repmat({'fit'}, 1, 6), ColumnWidth={110, '1x'});
            put(uilabel(tg, Text="Out pulse (ms)"), 1, 1);
            ui.trigPulse = put(uieditfield(tg, "numeric", Value=10, Limits=[1 1000]), 1, 2);
            put(uilabel(tg, Text="In edge (on the cable)"), 2, 1);
            ui.trigEdge = put(uidropdown(tg, Items={'rising', 'falling'}, Value='rising'), 2, 2);
            b = uibutton(tg, Text="Apply", ButtonPushedFcn=@(~, ~) obj.applyTrigger()); b.Layout.Row = 3; b.Layout.Column = [1 2];
            b = uibutton(tg, Text="Read from board", ButtonPushedFcn=@(~, ~) obj.readTrigger()); b.Layout.Row = 4; b.Layout.Column = [1 2];
            note = uilabel(tg, WordWrap="on", Text=["Every trigger (RUN, FIRE or an edge on the input) pulses TRIG_OUT, so ARM then FIRE " ...
                "is the way to test the output; ARM then drive the input is the way to test the input. " ...
                "The capture is fetched and plotted by itself when it finishes."]);
            note.Layout.Row = 5; note.Layout.Column = [1 2]; note.VerticalAlignment = "top";
            obj.UI = ui;
        end

        function buildLog(obj, tab)
            g = uigridlayout(tab, [1 1]);
            obj.UI.log = uitextarea(g, Editable="off", FontName="Courier New");
        end
    end

    % --------------------------------------------------------------- connection
    methods (Access = private)
        function connectBoard(obj)
            ip = string(strtrim(obj.UI.ip.Value));
            obj.setStatus("Connecting...", [0.9 0.7 0.1]);
            drawnow;
            obj.Busy = true; c = onCleanup(@() obj.setBusy(false));
            try
                if ~isempty(obj.Hd), delete(obj.Hd); obj.Hd = []; end
                hd = wt.hasta.DaqClient(ip, 5025, 3);
                hd.MaxAttempts = 2;   % a dead board should not freeze the panel for minutes
                obj.Hd = hd;
                obj.PollFailures = 0;
                obj.log("Connected to " + ip + ": " + hd.identify());
                obj.setConnected(true);
                obj.Busy = false;
                obj.autoPcIp();
                obj.uploadConfig();   % saved zeros, orientation and strain calibration (also reads the encoder status)
                obj.refreshStatus(true);
            catch ME
                obj.Hd = [];
                obj.setConnected(false);
                obj.log("Connect failed: " + ME.message);
                obj.alert(ME.message, "Connect failed");
            end
        end

        function disconnectBoard(obj)
            obj.stopStream();
            if ~isempty(obj.Hd), delete(obj.Hd); end
            obj.Hd = [];
            obj.setConnected(false);
            obj.log("Disconnected");
        end

        function doPing(obj)
            if isempty(obj.Hd), return, end
            obj.Busy = true; c = onCleanup(@() obj.setBusy(false));
            try
                t = obj.Hd.ping();
                h = obj.Hd.getHealth();
                obj.PollFailures = 0;   % board answered: resume background polling
                obj.setStatus("Connected", [0.1 0.7 0.2]);
                obj.log(sprintf("Ping %.0f ms. %s", t * 1000, wt.hasta.DaqClient.formatHealth(h)));
                obj.UI.status.Text = sprintf("Connected. Ping %.0f ms. %s", t * 1000, wt.hasta.DaqClient.formatHealth(h));
            catch ME
                obj.log("Ping failed: " + ME.message);
                obj.alert(ME.message, "Ping failed");
            end
        end

        function setConnected(obj, tf)
            ui = obj.UI;
            if tf
                obj.setStatus("Connected", [0.1 0.7 0.2]);
            else
                obj.setStatus("Not connected", [0.6 0.6 0.6]);
            end
            ui.connect.Enable = ~tf;
            ui.disconnect.Enable = tf;
            ui.ping.Enable = tf;
            ui.stream.Enable = tf;
            ui.abort.Enable = tf;
        end

        function setStatus(obj, text, color)
            obj.UI.status.Text = char(text);
            obj.UI.lamp.Color = color;
        end

        function toggleStream(obj)
            if ~isempty(obj.Us)
                obj.stopStream();
            else
                obj.startStream();
            end
        end

        function startStream(obj)
            if isempty(obj.Hd), obj.alert("Connect to the board first."); return, end
            pcip = string(strtrim(obj.UI.pcip.Value));
            if pcip == ""
                obj.alert("Enter this PC's IP address (Auto PC IP, or ipconfig).", "PC IP needed");
                return
            end
            obj.Busy = true; c = onCleanup(@() obj.setBusy(false));
            try
                obj.Us = wt.hasta.UdpStream(obj.UI.udpPort.Value);
                obj.Hd.setUdp(ip=pcip, port=obj.Us.Port, rateHz=obj.UI.udpRate.Value, enabled=true);
                obj.UI.stream.Text = "Stop stream";
                obj.log(sprintf("UDP stream on: board -> %s:%d at %g Hz", pcip, obj.Us.Port, obj.UI.udpRate.Value));
            catch ME
                obj.Us = [];
                obj.log("Start stream failed: " + ME.message);
                obj.alert(ME.message, "Start stream failed");
            end
        end

        function stopStream(obj)
            if ~isempty(obj.Hd) && obj.PollFailures < 3   % don't wait on a board that has stopped answering
                hdq = obj.Hd;
                oldAttempts = hdq.MaxAttempts; oldTimeout = hdq.TimeoutS;
                hdq.MaxAttempts = 1; hdq.TimeoutS = 1;
                try hdq.setUdp(enabled=false); catch, end
                restoreClient(hdq, oldAttempts, oldTimeout);
            end
            if ~isempty(obj.Us), delete(obj.Us); end
            obj.Us = [];
            obj.UI.stream.Text = "Start stream";
            obj.UI.streamInfo.Text = "stream off";
        end

        function clearStream(obj)
            if ~isempty(obj.Us), obj.Us.clear(); end
        end

        function autoPcIp(obj)
            ip = wt.hasta.localIpFor(string(obj.UI.ip.Value));
            if ip ~= "", obj.UI.pcip.Value = char(ip); end
        end

        function safetyChanged(obj)
            obj.log("Servo motion " + ternary(obj.UI.safe.Value, "ALLOWED (area clear ticked)", "locked"));
        end
    end

    % ------------------------------------------------------------------ actions
    methods (Access = private)
        function ok = requireSafe(obj, what)
            ok = obj.UI.safe.Value;
            if ~ok
                obj.alert(what + " can move the control surfaces. Tick 'Area clear, servos may move' first.", "Safety");
            end
        end

        function setEncType(obj, p)
            obj.act(@() obj.Hd.setEncoderType(p, string(obj.UI.encType(p).Value)), sprintf("ENC%d type", p));
            obj.readEncoders();
        end

        function zeroEnc(obj, p)
            if obj.act(@() obj.Hd.zeroEncoder(p), sprintf("Zero ENC%d", p))
                obj.readOffset(p);
            end
        end

        function readOffset(obj, p)
            obj.act(@() obj.assignOffset(p, obj.Hd.getEncoderZeroOffset(p)), sprintf("Read ENC%d zero offset", p));
        end

        function assignOffset(obj, p, v)
            obj.UI.encOff(p).Value = v;
        end

        function applyOffset(obj, p)
            obj.act(@() obj.Hd.setEncoderZeroOffset(obj.UI.encOff(p).Value, p), sprintf("Apply ENC%d zero offset", p));
        end

        % ---- saved config (wt.hasta.BoardConfig): zeros, orientation, strain calibration ----

        function saveZero(obj, p)
            %SAVEZERO Read the board's zero for this encoder and keep it in the config file.
            if isempty(obj.Hd), obj.alert("Connect to the board first."); return, end
            [ok, off] = obj.actValue(@() obj.Hd.getEncoderZeroOffset(p), sprintf("Read ENC%d zero offset", p));
            if ~ok, return, end
            old = obj.Cfg.zeroOffsetDeg(p);
            if ~isnan(old) && abs(mod(old - off + 180, 360) - 180) > 0.01
                sel = uiconfirm(obj.Fig, sprintf("ENC%d already has a saved zero of %.4f deg (%s).\nReplace it with %.4f deg? The old file is kept as a .bak.", ...
                    p, old, obj.Cfg.zeroSavedAt(p), off), "Replace saved zero", ...
                    Options=["Replace" "Cancel"], DefaultOption="Cancel", CancelOption="Cancel");
                if sel ~= "Replace", return, end
            end
            try
                if p == 1
                    wt.hasta.encoderZero.set(off);   % the config file, plus the older ENC1 preference the scripts read
                else
                    wt.hasta.BoardConfig.saveZero(p, off);
                end
                obj.log(sprintf("Saved ENC%d zero %.4f deg to %s", p, off, wt.hasta.BoardConfig.filePath()));
            catch ME
                obj.log("Save zero FAILED: " + ME.message);
                obj.alert(ME.message, "Save zero failed");
            end
            [obj.Cfg, obj.CfgSource] = wt.hasta.BoardConfig.load();
            obj.showCfg();
        end

        function invertChanged(obj, p, v)
            if isempty(obj.Hd)
                obj.alert("Connect to the board first.");
                obj.UI.encInvert(p).Value = ~v;
                return
            end
            if ~obj.act(@() obj.Hd.setEncoderInvert(p, v), sprintf("ENC%d invert = %d", p, v))
                obj.UI.encInvert(p).Value = ~v;   % the board refused (e.g. its loop is enabled)
                return
            end
            obj.Cfg.invert(p) = v;
            obj.saveCfg(sprintf("ENC%d orientation", p));
        end

        function saveCfg(obj, what)
            %SAVECFG Write obj.Cfg to the config file and its preference copy.
            try
                wt.hasta.BoardConfig.save(obj.Cfg);
                obj.log("Saved " + what + " to " + wt.hasta.BoardConfig.filePath());
            catch ME
                obj.log("Saving the config FAILED: " + ME.message);
                obj.alert(ME.message, "Save config failed");
            end
            [obj.Cfg, obj.CfgSource] = wt.hasta.BoardConfig.load();
            obj.showCfg();
        end

        function showCfg(obj)
            %SHOWCFG Put obj.Cfg into the encoder and strain widgets.
            ui = obj.UI;
            for p = 1:5
                ui.encInvert(p).Value = logical(obj.Cfg.invert(p));
                if isnan(obj.Cfg.zeroOffsetDeg(p))
                    ui.encSaved(p).Text = "none saved";
                else
                    ui.encSaved(p).Text = sprintf("%9.4f  %s", obj.Cfg.zeroOffsetDeg(p), obj.Cfg.zeroSavedAt(p));
                end
            end
            for c = 1:2
                ui.adcGain(c).Value = obj.Cfg.adcGain(c);
                ui.adcOffset(c).Value = obj.Cfg.adcOffset(c);
                ui.adcUnits(c).Value = char(obj.Cfg.adcUnits(c));
            end
            ui.stopDisable.Value = logical(obj.Cfg.stopDisablesLoops);
            ui.cfgInfo.Text = "Config from " + obj.CfgSource;
        end

        function showLoopCfg(obj)
            %SHOWLOOPCFG Put the SAVED controller settings (for the selected loop) and surface gains into the
            %Control tab's fields, where something is saved. Only on load/upload and when the loop is changed
            %offline, so a typed-in value is never overwritten by an unrelated save.
            ui = obj.UI;
            ax = find(["pitch" "roll" "yaw"] == obj.ctrlAxisName());
            saved = [obj.Cfg.ctrlKp(ax) obj.Cfg.ctrlKi(ax) obj.Cfg.ctrlKd(ax) obj.Cfg.ctrlTarget(ax) obj.Cfg.ctrlOutLimit(ax)];
            for i = 1:5
                if isfinite(saved(i)), ui.ctrl(i).Value = saved(i); end
            end
            for k = 1:size(obj.Cfg.mixGain, 1)
                for a = 1:3
                    if isfinite(obj.Cfg.mixGain(k, a)), ui.gain(k, a).Value = obj.Cfg.mixGain(k, a); end
                end
            end
        end

        function axisChanged(obj)
            %AXISCHANGED The loop dropdown changed: read that loop from the board, or show what is saved.
            if isempty(obj.Hd), obj.showLoopCfg(); else, obj.readCtrl(); end
        end

        function uploadConfig(obj)
            %UPLOADCONFIG Load the saved config and send it to the board (also done on Connect).
            if isempty(obj.Hd), obj.alert("Connect to the board first."); return, end
            [obj.Cfg, obj.CfgSource] = wt.hasta.BoardConfig.load();
            obj.showCfg(); obj.showLoopCfg();
            obj.act(@() obj.doUpload(), "Send saved config to board");
        end

        function doUpload(obj)
            % A loop left enabled by an earlier session keeps driving the surfaces, and the board refuses to
            % zero or re-orient an encoder a running loop uses. Say so, and offer to switch them off.
            running = strings(1, 0);
            for a = ["pitch", "roll", "yaw"]
                try
                    if obj.Hd.getControl(a).enabled, running(end+1) = a; end %#ok<AGROW>
                catch
                    % a board with fewer loops, or no answer: nothing to report for this one
                end
            end
            if ~isempty(running)
                obj.log("WARNING: control loop(s) already ENABLED on the board: " + strjoin(running, ", "));
                sel = uiconfirm(obj.Fig, "The " + strjoin(running, ", ") + " control loop(s) are enabled on the board (left on by an earlier session) " + ...
                    "and are driving the surfaces. The saved zeros and orientation cannot be sent for the encoders they use.\n\nDisable them now?", ...
                    "Control loops are running", Options=["Disable them" "Leave them on"], DefaultOption="Disable them", CancelOption="Leave them on");
                if sel == "Disable them"
                    obj.Hd.disableControl("all");
                    running = strings(1, 0);
                    obj.log("Disabled all control loops.");
                end
            end
            report = obj.Hd.applyConfig(obj.Cfg, loopsRunning=running);
            for s = report.Applied, obj.log("  sent: " + s); end
            for s = report.Skipped, obj.log("  NOT sent: " + s); end
            if ~isempty(report.Skipped)
                obj.setStatus("Connected (some saved settings were not sent: see Log)", [0.9 0.7 0.1]);
            end
            obj.applyEncoderStatus(obj.Hd.getEncoders(), true);
        end

        function applyStrain(obj)
            ui = obj.UI;
            obj.act(@() obj.sendStrain(), "Apply strain-gauge calibration");
            obj.Cfg.adcGain = [ui.adcGain.Value]; obj.Cfg.adcOffset = [ui.adcOffset.Value];
        end

        function sendStrain(obj)
            for c = 1:2
                obj.Hd.setStrainCal(c, obj.UI.adcGain(c).Value, obj.UI.adcOffset(c).Value);
            end
        end

        function saveStrain(obj)
            ui = obj.UI;
            obj.Cfg.adcGain = [ui.adcGain.Value];
            obj.Cfg.adcOffset = [ui.adcOffset.Value];
            obj.Cfg.adcUnits = string({ui.adcUnits.Value});
            obj.saveCfg("strain-gauge calibration");
        end

        function readStrain(obj)
            obj.act(@() obj.fillStrain(obj.Hd.getStrainCal()), "Read strain-gauge calibration");
        end

        function fillStrain(obj, cal)
            for c = 1:numel(cal)
                obj.UI.adcGain(cal(c).channel).Value = cal(c).gain;
                obj.UI.adcOffset(cal(c).channel).Value = cal(c).offset;
            end
        end

        function updateEncoderLive(obj)
            %UPDATEENCODERLIVE Angles and valid lamps of the Encoders tab, from the newest UDP sample.
            d = obj.Us.latest();
            if d.NumSamples < 1, return, end
            ex = d.EncoderExtraDeg;
            if isempty(ex), ex = nan(1, 4); else, ex = ex(end, :); end
            deg = [d.EncoderDeg(end) ex];
            valid = isfinite(deg);                       % older firmware: the best we can tell is "a number"
            if ~isempty(d.StatusWord), valid = d.EncoderValid(end, :); end
            for p = 1:5
                obj.UI.encDeg(p).Text = sprintf("%9.3f", deg(p));
                if obj.UI.encType(p).Value == "none"
                    obj.UI.encValid(p).Color = [0.6 0.6 0.6];
                else
                    obj.UI.encValid(p).Color = ternary(valid(p), [0.1 0.7 0.2], [0.85 0.2 0.2]);
                end
            end
        end

        function updateControlLive(obj)
            %UPDATECONTROLLIVE Soft-stop and the three loop lamps of the Control tab, from the stream's status word.
            d = obj.Us.latest();
            if d.NumSamples < 1 || isempty(d.StatusWord), return, end
            stopped = d.SoftStopped(end); enabled = d.SoftStopEnabled(end);
            obj.UI.stopLamp.Color = ternary(stopped, [0.85 0.2 0.2], [0.1 0.7 0.2]);
            obj.UI.stopText.Text = ternary(~enabled, "ignored (disabled)", ternary(stopped, "STOP (loop open / settling)", "run (loop closed)"));
            obj.UI.stopEnabled.Value = logical(enabled);
            obj.UI.stopDisable.Value = logical(d.StopDisablesLoops(end));
            if d.LoopsStoppedBySoftStop(end)
                obj.UI.stopText.Text = "STOP: controllers switched OFF (enable them again when clear)";
            end
            loopNames = ["Pitch (ENC1)" "Roll (ENC2)" "Yaw (ENC3)"];
            for a = 1:3
                if ~d.LoopEnabled(end, a)
                    color = [0.6 0.6 0.6]; word = "off";
                elseif ~d.LoopRunning(end, a)
                    color = [0.9 0.7 0.1]; word = "ON, encoder not valid: outputs 0";
                elseif d.LoopSaturated(end, a)
                    color = [0.85 0.2 0.2]; word = "ON, output at its limit";
                else
                    color = [0.1 0.7 0.2]; word = "ON";
                end
                obj.UI.loopLamp(a).Color = color;
                obj.UI.loopText(a).Text = char(loopNames(a) + "  " + word);
            end
        end

        function updateStrainLive(obj)
            % 5 s moving average of the stream, so the readings are steady enough to calibrate against
            d = obj.Us.recent(5);
            if d.NumSamples < 1, return, end
            mv = [mean(d.Adc1Mv, "omitnan") mean(d.Adc2Mv, "omitnan")];
            span = (d.TimeMs(end) - d.TimeMs(1)) / 1000;
            for c = 1:2
                obj.UI.adcMv(c).Text = sprintf("%10.4f", mv(c));
                if isempty(d.Adc1Eng)
                    obj.UI.adcEng(c).Text = "n/a (old firmware)";
                else
                    eng = [mean(d.Adc1Eng, "omitnan") mean(d.Adc2Eng, "omitnan")];
                    obj.UI.adcEng(c).Text = sprintf("%10.4f %s", eng(c), obj.UI.adcUnits(c).Value);
                end
            end
            obj.UI.adcAvgNote.Text = sprintf("Values shown are a 5 s average (%d samples, %.1f s of data so far).", d.NumSamples, span);
        end

        function readEncoders(obj)
            if isempty(obj.Hd), return, end
            obj.act(@() obj.applyEncoderStatus(obj.Hd.getEncoders(), true), "Read encoders");
        end

        function applyEncoderStatus(obj, ports, setTypes)
            for k = 1:numel(ports)
                p = ports(k).port;
                if setTypes && any(strcmp(obj.UI.encType(p).Items, char(ports(k).type)))
                    obj.UI.encType(p).Value = char(ports(k).type);
                end
                if setTypes, obj.UI.encInvert(p).Value = logical(ports(k).invert); end
                obj.UI.encValid(p).Color = ternary(ports(k).valid, [0.1 0.7 0.2], [0.85 0.2 0.2]);
                if ports(k).raw ~= ""
                    obj.UI.encValid(p).Tooltip = sprintf("last SSI frame %s, %d bad frames", ports(k).raw, ports(k).fails);
                    if setTypes && ~ports(k).valid
                        obj.log(sprintf("ENC%d raw frame %s, %d bad frames", p, ports(k).raw, ports(k).fails));
                    end
                end
                if ports(k).type == "none", obj.UI.encValid(p).Color = [0.6 0.6 0.6]; end
                if isempty(obj.Us) || obj.Us.rate() == 0
                    obj.UI.encDeg(p).Text = sprintf("%9.3f", ports(k).deg);
                end
            end
        end

        function syncServo(obj, k, v)
            obj.UI.srvSlider(k).Value = v;
            obj.UI.srvEdit(k).Value = v;
        end

        function setServo(obj, k)
            if ~obj.requireSafe("Setting a servo angle"), return, end
            obj.act(@() obj.Hd.setAngle(obj.Surfaces(k), obj.UI.srvEdit(k).Value), "Set " + obj.Surfaces(k).WireName);
            obj.readMix();
        end

        function centreAll(obj)
            if ~obj.requireSafe("Centring the servos"), return, end
            obj.act(@() obj.Hd.setAngle(obj.Surfaces.', 0), "Centre all");
            for k = 1:numel(obj.Surfaces), obj.syncServo(k, 0); end
            obj.readMix();
        end

        function readMix(obj)
            if isempty(obj.Hd), return, end
            obj.act(@() obj.fillMix(), "Read mix");
        end

        function fillMix(obj)
            for k = 1:numel(obj.Surfaces)
                c = obj.Hd.getChannel(obj.Surfaces(k));
                roll = 0; yaw = 0;   % the original firmware has only the pitch gain
                if isfield(c, "ctrlGainRoll"), roll = c.ctrlGainRoll; end
                if isfield(c, "ctrlGainYaw"), yaw = c.ctrlGainYaw; end
                obj.UI.srvMix(k).Text = sprintf("%6.2f /%5.2f /%5.2f %5.2f %5.2f", c.trimDeg, c.excGain, c.ctrlGain, roll, yaw);
                obj.UI.gain(k, 1).Value = c.ctrlGain;
                obj.UI.gain(k, 2).Value = roll;
                obj.UI.gain(k, 3).Value = yaw;
            end
        end

        function a = ctrlAxisName(obj)
            a = string(obj.UI.ctrlAxis.Value);   % "pitch" | "roll" | "yaw"
        end

        function applyCtrl(obj)
            v = [obj.UI.ctrl.Value]; a = obj.ctrlAxisName();
            obj.act(@() obj.Hd.setControl(axis=a, Kp=v(1), Ki=v(2), Kd=v(3), targetDeg=v(4), outLimitDeg=v(5)), "Apply " + a + " controller settings");
        end

        function enableAxis(obj, a)
            if ~obj.requireSafe("Enabling the " + a + " controller"), return, end
            obj.act(@() obj.Hd.enableControl(a), "Enable " + a + " controller");
        end

        function disableAxis(obj, a)
            obj.act(@() obj.Hd.disableControl(a), "Disable " + a + " controller");
        end

        function enableAll(obj)
            if ~obj.requireSafe("Enabling all three controllers"), return, end
            obj.act(@() obj.enableEach(), "Enable all controllers");
        end

        function enableEach(obj)
            for a = ["pitch" "roll" "yaw"]
                obj.Hd.enableControl(a);
            end
        end

        function disableCtrl(obj, ~)
            % "Disable all" is the only caller; the argument is kept so the button wiring stays simple.
            obj.act(@() obj.Hd.disableControl("all"), "Disable ALL controllers");
        end

        function saveCtrl(obj)
            %SAVECTRL Keep the selected loop's settings in the config file (sent again on every Connect).
            ax = find(["pitch" "roll" "yaw"] == obj.ctrlAxisName());
            v = [obj.UI.ctrl.Value];
            obj.Cfg.ctrlKp(ax) = v(1); obj.Cfg.ctrlKi(ax) = v(2); obj.Cfg.ctrlKd(ax) = v(3);
            obj.Cfg.ctrlTarget(ax) = v(4); obj.Cfg.ctrlOutLimit(ax) = v(5);
            obj.saveCfg(obj.ctrlAxisName() + " controller settings");
        end

        function saveGains(obj)
            %SAVEGAINS Keep the surface-by-loop gain table in the config file.
            obj.Cfg.mixGain = reshape([obj.UI.gain.Value], numel(obj.Surfaces), 3);
            obj.saveCfg("surface controller gains");
        end

        function readCtrl(obj)
            if isempty(obj.Hd), return, end   % also called when the loop dropdown changes
            a = obj.ctrlAxisName();
            obj.act(@() obj.fillCtrl(obj.Hd.getControl(a)), "Read " + a + " controller");
        end

        function stopDisableChanged(obj, v)
            %STOPDISABLECHANGED The "a stop also switches the controllers off" tick box: send it to the board.
            if isempty(obj.Hd)   % offline: it is a configuration setting, so just keep it for the next Connect
                obj.Cfg.stopDisablesLoops = v;
                obj.saveCfg("soft stop setting");
                return
            end
            if ~obj.act(@() obj.Hd.setSoftStop(disableLoops=v), "Soft stop disables controllers = " + string(v))
                obj.UI.stopDisable.Value = ~v;   % the board did not take it (e.g. older firmware)
                return
            end
            obj.Cfg.stopDisablesLoops = v;   % part of the model configuration: kept in the config file, sent on every Connect
            obj.saveCfg("soft stop setting");
        end

        function applyGains(obj)
            if ~obj.requireSafe("Changing the controller gains"), return, end
            g = reshape([obj.UI.gain.Value], numel(obj.Surfaces), 3);   % surfaces x (pitch, roll, yaw)
            obj.act(@() obj.Hd.setMix(obj.Surfaces.', ctrlGain=g(:, 1).', ctrlGainRoll=g(:, 2).', ctrlGainYaw=g(:, 3).'), "Apply controller gains");
            obj.readMix();
        end

        function readGains(obj)
            obj.readMix();
        end

        function fillCtrl(obj, c)
            obj.UI.ctrl(1).Value = c.kp; obj.UI.ctrl(2).Value = c.ki; obj.UI.ctrl(3).Value = c.kd;
            obj.UI.ctrl(4).Value = c.targetDeg; obj.UI.ctrl(5).Value = c.outLimitDeg;
        end

        function armExcite(obj, runNow)
            %ARMEXCITE Send the settings, arm the excitation and a capture; with runNow also fire at once.
            if runNow, what = "RUN (excitation and capture)"; else, what = "ARM"; end
            if ~obj.requireSafe(what), return, end
            dur = obj.UI.capDur.Value; hz = obj.UI.capHz.Value;
            ok = obj.act(@() obj.doArm(runNow, dur, hz), what);
            if ~ok, return, end
            obj.CapturePending = true;
            obj.UI.capStatus.Text = ternary(runNow, "capturing...", "armed, waiting for FIRE or an input edge");
        end

        function doArm(obj, runNow, dur, hz)
            obj.doExcite(true);
            if ~logical(obj.Hd.getExcitation().armed)
                error("Excitation did not arm: the soft stop is STOPPED (loop open or still settling). " + ...
                    "Close the soft-stop loop, or untick 'Soft stop enabled' on a bench rig with none fitted.");
            end
            if runNow
                obj.Hd.run(dur, hz);     % arms the capture and triggers: the excitation starts with it
            else
                obj.Hd.arm(dur, hz);     % the capture waits for FIRE or the trigger input, and so does the excitation
            end
        end

        function doExcite(obj, armed)
            ui = obj.UI;
            args = {};
            for i = 1:numel(ui.excNames)
                args = [args, {char(ui.excNames(i)), ui.exc(i).Value}]; %#ok<AGROW>
            end
            follow = arrayfun(@(c) double(c.Value), ui.excCh);
            obj.Hd.setMix(obj.Surfaces.', excGain=follow);
            obj.Hd.setExcitation(string(ui.excType.Value), args{:}, armed=armed);
        end

        function runCapture(obj, immediate)
            if isempty(obj.Hd), obj.alert("Connect to the board first."); return, end
            if immediate && obj.excitationArmed() && ~obj.requireSafe("RUN with an armed excitation"), return, end
            dur = obj.UI.capDur.Value; hz = obj.UI.capHz.Value;
            if immediate
                ok = obj.act(@() obj.Hd.run(dur, hz), "RUN");
            else
                ok = obj.act(@() obj.Hd.arm(dur, hz), "ARM");
            end
            if ok, obj.CapturePending = true; obj.UI.capStatus.Text = ternary(immediate, "capturing...", "armed, waiting for FIRE or an input edge"); end
        end

        function fireCapture(obj)
            if isempty(obj.Hd), return, end
            if obj.excitationArmed() && ~obj.requireSafe("FIRE with an armed excitation"), return, end
            if obj.act(@() obj.Hd.fire(), "FIRE"), obj.CapturePending = true; end
        end

        function tf = excitationArmed(obj)
            tf = false;
            try tf = logical(obj.Hd.getExcitation().armed); catch, end
        end

        function saveCapture(obj)
            if isempty(obj.LastCapture), obj.alert("No capture fetched yet."); return, end
            [f, p] = uiputfile("*.mat", "Save capture", "capture_" + string(datetime("now", Format="yyyyMMdd_HHmmss")) + ".mat");
            if isequal(f, 0), return, end
            data = obj.LastCapture;
            save(fullfile(p, f), "data");
            obj.log("Saved " + fullfile(p, f));
        end

        function applyTrigger(obj)
            obj.act(@() obj.Hd.setTrigger(outPulseMs=obj.UI.trigPulse.Value, inEdge=string(obj.UI.trigEdge.Value)), "Apply trigger settings");
        end

        function readTrigger(obj)
            obj.act(@() obj.fillTrigger(obj.Hd.getTrigger()), "Read trigger settings");
        end

        function fillTrigger(obj, c)
            obj.UI.trigPulse.Value = c.outPulseMs;
            obj.UI.trigEdge.Value = char(c.inEdge);
        end
    end

    % ---------------------------------------------------------- timer and plots
    methods (Access = private)
        function onTick(obj)
            try
                if isempty(obj.Fig) || ~isvalid(obj.Fig), return, end
                if obj.Busy || isempty(obj.Hd), return, end
                obj.TickCount = obj.TickCount + 1;
                tabTitle = obj.UI.tabs.SelectedTab.Title;
                if ~isempty(obj.Us)
                    obj.Us.poll();   % cheap: only moves datagrams into the buffer
                    if mod(obj.TickCount, 5) == 0
                        obj.UI.streamInfo.Text = sprintf("%.0f samples/s, %d total", obj.Us.rate(), obj.Us.TotalSamples);
                    end
                    % redraw about 3 times a second, and only the tab that is showing
                    if mod(obj.TickCount, 3) == 0
                        if tabTitle == "Live" && ~obj.UI.pause.Value
                            obj.updateLive();
                            drawnow limitrate
                        elseif tabTitle == "Encoders"
                            obj.updateEncoderLive();
                        elseif tabTitle == "Strain gauges"
                            obj.updateStrainLive();
                        end
                    end
                end
                % Background polling over TCP is kept to what the UDP stream cannot tell us: the soft-stop
                % state (only while the Control tab, which shows it, is open) and the progress of a capture.
                % Encoder angles, strain and the rest come from the stream, so a Live tab or a bare Connect
                % sends nothing. After three misses polling stops (a dead board must not make every tick
                % wait for a timeout) and a short ping every 10 s resumes it; Ping or Connect resumes it at once.
                % With a stream running the Control tab shows soft stop and loop state from the stream's status
                % word, so the soft-stop poll is only needed without one.
                streaming = false;
                if tabTitle == "Control & Excite" && ~isempty(obj.Us) && obj.Us.rate() > 0
                    streaming = ~isempty(obj.Us.latest().StatusWord);   % false for firmware without a status word
                    if streaming && mod(obj.TickCount, 3) == 0, obj.updateControlLive(); end
                end
                if mod(obj.TickCount, 20) == 0 && (obj.CapturePending || (tabTitle == "Control & Excite" && ~streaming))
                    if obj.PollFailures < 3
                        obj.refreshStatus(false, true);
                    elseif mod(obj.TickCount, 100) == 0
                        obj.tryResume();
                    end
                end
            catch ME
                obj.log("Tick error: " + ME.message);
            end
        end

        function refreshStatus(obj, setTypes, quick)
            %REFRESHSTATUS Read encoder/soft-stop/capture state. quick = one attempt with a
            %1 s timeout, for the background poll.
            if nargin < 3, quick = false; end
            if isempty(obj.Hd), return, end
            obj.Busy = true; c = onCleanup(@() obj.setBusy(false));
            if quick
                hdq = obj.Hd;
                oldAttempts = hdq.MaxAttempts; oldTimeout = hdq.TimeoutS;
                hdq.MaxAttempts = 1; hdq.TimeoutS = 3;   % WiFi can add a second or two to one reply
                restore = onCleanup(@() restoreClient(hdq, oldAttempts, oldTimeout));
            end
            try
                % ENCODERS? (the longest reply) is asked for only by the buttons and on Connect, never by
                % the background poll: live angles come from the UDP stream (updateEncoderLive).
                try
                    if ~quick
                        obj.applyEncoderStatus(obj.Hd.getEncoders(), setTypes);
                    end
                catch ME
                    if ~contains(ME.message, "ERR"), rethrow(ME), end   % an original-firmware board has no ENCODERS?: no reply
                end
                try
                    s = obj.Hd.getSoftStop();
                    obj.UI.stopLamp.Color = ternary(s.stopped, [0.85 0.2 0.2], [0.1 0.7 0.2]);
                    obj.UI.stopText.Text = ternary(~s.enabled, "ignored (disabled)", ternary(s.stopped, "STOP (loop open / settling)", "run (loop closed)"));
                    obj.UI.stopCount.Text = sprintf("stops since boot: %d", s.stopCount);
                    obj.UI.stopEnabled.Value = logical(s.enabled);
                    if isfield(s, "disableLoops"), obj.UI.stopDisable.Value = logical(s.disableLoops); end
                catch ME
                    if ~contains(ME.message, "ERR"), rethrow(ME), end
                end
                if obj.CapturePending
                    st = obj.Hd.getStatus();
                    switch st.state
                        case "CAPTURING", obj.UI.capStatus.Text = sprintf("capturing %.1f / %.1f s", st.elapsedS, st.durationS);
                        case "ARMED", obj.UI.capStatus.Text = "armed, waiting for FIRE or an input edge";
                        case "DONE"
                            obj.CapturePending = false;
                            d = obj.Hd.readData();
                            obj.LastCapture = d;
                            obj.UI.capStatus.Text = sprintf("done: %d samples", d.NumSamples);
                            obj.plotCapture(d);
                            obj.log(sprintf("Capture fetched: %d samples", d.NumSamples));
                    end
                end
                obj.PollFailures = 0;
                if obj.UI.lamp.Color(1) > 0.8, obj.setStatus("Connected", [0.1 0.7 0.2]); end
            catch ME
                if ME.identifier == "DaqClient:busy", return, end   % a button's command was on the wire: not a failure
                obj.PollFailures = obj.PollFailures + 1;
                obj.log(sprintf("Status poll failed (%d in a row): %s", obj.PollFailures, extractBefore(string(ME.message) + newline, newline)));
                if obj.PollFailures >= 3
                    obj.setStatus("Board not answering - status polling paused, retrying every 10 s (Ping to retry now)", [0.85 0.2 0.2]);
                else
                    obj.setStatus("Board slow to answer...", [0.9 0.7 0.1]);
                end
            end
        end

        function tryResume(obj)
            %TRYRESUME While polling is paused: one short ping; if the board answers, resume.
            if isempty(obj.Hd), return, end
            obj.Busy = true; c = onCleanup(@() obj.setBusy(false));
            hdq = obj.Hd;
            oldAttempts = hdq.MaxAttempts; oldTimeout = hdq.TimeoutS;
            hdq.MaxAttempts = 1; hdq.TimeoutS = 1;
            restore = onCleanup(@() restoreClient(hdq, oldAttempts, oldTimeout));
            try
                hdq.ping();
                obj.PollFailures = 0;
                obj.setStatus("Connected", [0.1 0.7 0.2]);
                obj.log("Board answering again: status polling resumed.");
            catch
                % still gone; try again in 10 s
            end
        end

        function updateLive(obj)
            win = obj.UI.window.Value;
            d = obj.Us.recent(win);
            if d.NumSamples < 2, return, end
            t = d.Time - d.Time(end);
            n = numel(t);
            idx = 1:n;
            if n > 500, idx = round(linspace(1, n, 500)); end
            for a = 1:numel(obj.Plots)
                Y = liveSeries(a, d);
                for k = 1:numel(obj.Plots(a).lines)
                    obj.Plots(a).lines(k).XData = t(idx);
                    obj.Plots(a).lines(k).YData = Y(idx, k);
                end
                obj.Plots(a).ax.XLim = [-win 0];
            end
            ex = d.EncoderExtraDeg; if isempty(ex), ex = nan(d.NumSamples, 4); end
            enc = [d.EncoderDeg(end) ex(end, :)];
            for p = 1:5
                obj.UI.encDeg(p).Text = sprintf("%9.3f", enc(p));
            end
            sv = d.ServoAngles(end, :);
            for k = 1:numel(obj.Surfaces)
                obj.UI.srvNow(k).Text = sprintf("%7.2f deg", sv(k));
            end
            lines = [ ...
                sprintf("ENC1 %9.3f", enc(1)); sprintf("ENC2 %9.3f", enc(2)); sprintf("ENC3 %9.3f", enc(3)); ...
                sprintf("ENC4 %9.3f", enc(4)); sprintf("ENC5 %9.3f", enc(5)); ...
                sprintf("ADC1 %9.4f mV", d.Adc1Mv(end)); sprintf("ADC2 %9.4f mV", d.Adc2Mv(end)); ...
                sprintf("acc  %6.2f %6.2f %6.2f", d.Accel(end, :)); sprintf("gyro %6.2f %6.2f %6.2f", d.Gyro(end, :)); ...
                sprintf("exc  %7.3f deg", d.ExcitationDeg(end)); sprintf("ctrl P %7.3f deg", d.ControlOutputDeg(end))];
            if ~isempty(d.ControlRollDeg)
                lines = [lines; sprintf("ctrl R %7.3f deg", d.ControlRollDeg(end)); sprintf("ctrl Y %7.3f deg", d.ControlYawDeg(end))];
            end
            if ~isempty(d.StatusWord)
                flag = @(tf, a, b) ternary(tf, a, b);
                en = d.LoopEnabled(end, :); run_ = d.LoopRunning(end, :); sat = d.LoopSaturated(end, :);
                loops = strings(1, 3);
                for a = 1:3, loops(a) = flag(~en(a), "-", flag(~run_(a), "!", flag(sat(a), "S", "R"))); end
                lines = [lines; "stop  " + flag(d.SoftStopped(end), "STOPPED", "run"); ...
                    "loops " + strjoin(loops, " ") + " (P R Y)"; ...
                    "encV  " + strjoin(string(double(d.EncoderValid(end, :))), "")];
            end
            obj.UI.readout.Value = cellstr(lines);
        end

        function plotCapture(obj, d)
            specs = liveSpecs();
            pick = [1 2 6];
            t = d.Time;
            for i = 1:numel(obj.CapPlots)
                Y = liveSeries(pick(i), d);
                for k = 1:numel(obj.CapPlots(i).lines)
                    obj.CapPlots(i).lines(k).XData = t;
                    obj.CapPlots(i).lines(k).YData = Y(:, k);
                end
                if ~isempty(t) && t(end) > 0, obj.CapPlots(i).ax.XLim = [0 t(end)]; end
            end
            if isempty(specs), return, end
        end
    end

    % ------------------------------------------------------------------ helpers
    methods (Access = private)
        function ok = act(obj, fcn, label)
            %ACT Run one board action: refuse if not connected, report errors, never throw.
            ok = false;
            if isempty(obj.Hd)
                obj.alert("Connect to the board first.");
                return
            end
            wasBusy = obj.Busy;
            obj.Busy = true;
            c = onCleanup(@() obj.setBusy(wasBusy));
            try
                fcn();
                ok = true;
                if strlength(label) > 0, obj.log(label + ": OK"); end
            catch ME
                obj.log(label + " FAILED: " + ME.message);
                obj.alert(ME.message, label);
            end
        end

        function [ok, value] = actValue(obj, fcn, label)
            %ACTVALUE Like act, but for a function that returns a value.
            ok = false; value = [];
            if isempty(obj.Hd)
                obj.alert("Connect to the board first.");
                return
            end
            wasBusy = obj.Busy;
            obj.Busy = true;
            c = onCleanup(@() obj.setBusy(wasBusy));
            try
                value = fcn();
                ok = true;
            catch ME
                obj.log(label + " FAILED: " + ME.message);
                obj.alert(ME.message, label);
            end
        end

        function setBusy(obj, tf)
            obj.Busy = tf;
        end

        function alert(obj, msg, ttl)
            arguments
                obj
                msg (1,1) string
                ttl (1,1) string = "HastaDAQ"
            end
            if ~isempty(obj.Fig) && isvalid(obj.Fig)
                uialert(obj.Fig, char(msg), char(ttl));
            end
        end

        function log(obj, msg)
            line = string(datetime("now", Format="HH:mm:ss")) + "  " + string(msg);
            obj.LogLines(end+1, 1) = line;
            if numel(obj.LogLines) > 500, obj.LogLines = obj.LogLines(end-499:end); end
            if isfield(obj.UI, "log") && isvalid(obj.UI.log)
                obj.UI.log.Value = cellstr(obj.LogLines);
                scroll(obj.UI.log, "bottom");
            end
        end

        function shutdown(obj)
            if ~isempty(obj.Tmr) && isvalid(obj.Tmr)
                stop(obj.Tmr); delete(obj.Tmr);
            end
            obj.Tmr = [];
            try obj.stopStream(); catch, end
            if ~isempty(obj.Hd), delete(obj.Hd); obj.Hd = []; end
            if ~isempty(obj.Fig) && isvalid(obj.Fig)
                f = obj.Fig; obj.Fig = [];
                delete(f);
            end
        end
    end
end

% ---------------------------------------------------------------- local functions

function h = put(h, row, col)
%PUT Place a component in its grid cell and return it.
    h.Layout.Row = row;
    h.Layout.Column = col;
end

function restoreClient(hd, attempts, timeoutS)
    try
        if isvalid(hd), hd.MaxAttempts = attempts; hd.TimeoutS = timeoutS; end
    catch
    end
end

function v = ternary(cond, a, b)
    if cond, v = a; else, v = b; end
end

function specs = liveSpecs()
%LIVESPECS The six live plots: title, y label, one name per line.
    surf = enumeration("wt.hasta.HDCh");
    specs = struct("title", {"Encoders", "Servo angles (commanded)", "Strain bridges", "Accelerometer", "Gyro", "Excitation and controller"}, ...
        "ylabel", {"deg", "deg", "mV", "m/s^2", "rad/s", "deg"}, ...
        "names", {["ENC1" "ENC2" "ENC3" "ENC4" "ENC5"], [surf.WireName], ["ADC1" "ADC2"], ["x" "y" "z"], ["x" "y" "z"], ["excitation" "ctrl pitch" "ctrl roll" "ctrl yaw"]});
end

function Y = liveSeries(a, d)
%LIVESERIES N-by-k data for live plot a from a wt.hasta.DaqData.
    switch a
        case 1
            ex = d.EncoderExtraDeg;
            if isempty(ex), ex = nan(d.NumSamples, 4); end
            Y = [d.EncoderDeg ex];
        case 2, Y = d.ServoAngles;
        case 3, Y = [d.Adc1Mv d.Adc2Mv];
        case 4, Y = d.Accel;
        case 5, Y = d.Gyro;
        otherwise
            roll = d.ControlRollDeg; yaw = d.ControlYawDeg;
            if isempty(roll), roll = nan(d.NumSamples, 1); yaw = nan(d.NumSamples, 1); end
            Y = [d.ExcitationDeg d.ControlOutputDeg roll yaw];
    end
end
