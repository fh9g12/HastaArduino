classdef FakeBoard < handle
    %FAKEBOARD A stand-in for the HastaDAQ v2 board, for testing the MATLAB side with no hardware.
    %   fb = FakeBoard();                       % serves SCPI on TCP 5025 (change with Port=...)
    %   hd = wt.hasta.DaqClient("127.0.0.1");   % or open the GUI: wt.hasta.DaqGui("127.0.0.1")
    %   delete(fb)
    %
    %   Speaks the same protocol as HastaDAQ_v2.ino (every command in its header
    %   comment), including the two-line JSON commands, the 104-byte sample, the
    %   ENCODERS?/ENCCONFIG/SOFTSTOP?/ABORT commands and the UDP stream. The
    %   "physics" is made up: encoders turn slowly, servo outputs follow
    %   trim + excGain*excitation, the soft stop can be flipped with
    %   fb.LoopClosed. It accepts one client at a time and answers only what the
    %   real board answers, so it is only a check of this code, NOT of the rig.
    %   This file lives in tools/; add that folder to the path to use it.

    properties
        LoopClosed (1,1) logical = true       % the soft-stop loop; false = open = STOP
        OnTrigger = []                        % function handle called when a capture starts (stands in for TRIG_OUT)
        LoopsFollowTarget (1,1) logical = false   % an enabled loop holds its encoder at the loop target (for tests)
    end

    properties (SetAccess = private)
        Server
        Tmr
        UdpOut
        T0 = tic
        Log string = strings(0, 1)            % every command line received
    end

    properties (Access = private)
        Types = ["mt6835" "none" "none" "rm08" "rm08"]
        Zero = zeros(1, 5)                    % raw degrees that read as 0
        Chan = struct("excGain", {0 0 0 0 0}, "ctrlGain", {0 0 1 0 0}, "ctrlGainRoll", {0 0 0 0 0}, "ctrlGainYaw", {0 0 0 0 0}, "trimDeg", {0 0 0 0 0}, ...
            "chMin", {64 64 64 64 64}, "chMax", {1984 1984 1984 1984 1984})
        Names = ["RUDDER" "ELEV_R" "ELEV_L" "AIL_R" "AIL_L"]
        Exc = struct("type", "sine", "freqHz", 1, "f0", 0.5, "f1", 5, "periodS", 10, ...
            "amplitudeDeg", 1, "cycles", 0, "delayS", 0, "armed", false)
        Active = false
        ActiveSince = 0
        Ctrl = struct("pitch", struct("axis", "pitch", "port", 1, "kp", 0.1, "ki", 0.2, "kd", 0.05, "targetDeg", 0, "outLimitDeg", 20, "enabled", false), ...
            "roll", struct("axis", "roll", "port", 2, "kp", 0.1, "ki", 0.2, "kd", 0.05, "targetDeg", 0, "outLimitDeg", 20, "enabled", false), ...
            "yaw", struct("axis", "yaw", "port", 3, "kp", 0.1, "ki", 0.2, "kd", 0.05, "targetDeg", 0, "outLimitDeg", 20, "enabled", false))
        Invert = false(1, 5)
        AdcCal = struct("gain", {1 1}, "offset", {0 0})
        Trig = struct("outPulseMs", 10, "inEdge", "rising")
        UdpCfg = struct("ip", "0.0.0.0", "port", 0, "rateHz", 50, "enabled", false)
        SoftEnabled = true
        DisableLoops = false      % SOFTSTOPCONFIG disableLoops: a stop also switches the control loops off
        LoopsDisabled = false     % a stop has switched loops off (until a loop is enabled again)
        StopCount = 0
        WasStopped = true
        ClosedSince = NaN
        CapState = "IDLE"
        CapArmed = struct("durationS", 10, "sampleHz", 100)
        CapStart = 0
        CapBuf = zeros(104, 0, "uint8")
        LastSample = 0
        LastUdp = 0
        Pending = ""
    end

    methods
        function obj = FakeBoard(opts)
            arguments
                opts.Port (1,1) double = 5025
            end
            obj.Server = tcpserver("0.0.0.0", opts.Port, ConnectionChangedFcn=@(~, ~) [] );
            configureTerminator(obj.Server, "LF");
            configureCallback(obj.Server, "terminator", @(s, ~) obj.onLine(s));
            obj.UdpOut = udpport("datagram", "IPV4");
            obj.Tmr = timer(ExecutionMode="fixedSpacing", Period=0.01, TimerFcn=@(~, ~) obj.tick(), BusyMode="drop");
            start(obj.Tmr);
        end

        function delete(obj)
            if ~isempty(obj.Tmr) && isvalid(obj.Tmr), stop(obj.Tmr); delete(obj.Tmr); end
            obj.Server = [];
            obj.UdpOut = [];
        end
    end

    methods (Access = private)
        function t = now_(obj)
            t = toc(obj.T0);
        end

        function stopped = isStopped(obj)
            stopped = obj.SoftEnabled && (~obj.LoopClosed || isnan(obj.ClosedSince) || obj.now_() - obj.ClosedSince < 0.05);
        end

        function tick(obj)
            t = obj.now_();
            if obj.LoopClosed && isnan(obj.ClosedSince), obj.ClosedSince = t; end
            if ~obj.LoopClosed, obj.ClosedSince = NaN; end
            st = obj.isStopped();
            if st && ~obj.WasStopped, obj.StopCount = obj.StopCount + 1; end
            obj.WasStopped = st;
            if st && (obj.Exc.armed || obj.Active)
                obj.Exc.armed = false; obj.Active = false;
            end
            if st && obj.DisableLoops
                for ax = ["pitch" "roll" "yaw"]
                    if obj.Ctrl.(ax).enabled, obj.Ctrl.(ax).enabled = false; obj.LoopsDisabled = true; end
                end
            end
            if obj.CapState == "CAPTURING"
                interval = 1 / obj.CapArmed.sampleHz;
                if t - obj.CapStart >= obj.CapArmed.durationS || size(obj.CapBuf, 2) >= 3000
                    obj.CapState = "IDLE";
                elseif t - obj.LastSample >= interval
                    obj.LastSample = t;
                    obj.CapBuf(:, end+1) = obj.sample(t - obj.CapStart);
                end
            end
            if obj.UdpCfg.enabled && obj.UdpCfg.port > 0 && t - obj.LastUdp >= 1 / obj.UdpCfg.rateHz
                obj.LastUdp = t;
                write(obj.UdpOut, obj.sample(t), "uint8", obj.UdpCfg.ip, obj.UdpCfg.port);
            end
        end

        function e = excValue(obj, t)
            e = 0;
            if obj.Active && ~obj.isStopped()
                e = obj.Exc.amplitudeDeg * sin(2*pi*obj.Exc.freqHz*(t - obj.ActiveSince));
            end
        end

        function a = encRaw(~, port, t)
            a = mod(20*sin(2*pi*0.2*t + port), 360) + 100*port / 5;   % arbitrary slow motion
        end

        function deg = encDeg(obj, port, t)
            axesByPort = ["pitch" "roll" "yaw"];
            if obj.LoopsFollowTarget && port <= 3 && obj.Types(port) ~= "none" && obj.Ctrl.(axesByPort(port)).enabled
                deg = obj.Ctrl.(axesByPort(port)).targetDeg;
            elseif obj.Types(port) == "none"
                deg = NaN;
            else
                d = obj.encRaw(port, t) - obj.Zero(port);
                deg = mod(d + 180, 360) - 180;
                if obj.Invert(port), deg = -deg; end
            end
        end

        function tf = underControl(obj, portIdx)
            %UNDERCONTROL true if an enabled loop uses that port (1-5): pitch ENC1, roll ENC2, yaw ENC3.
            tf = (portIdx == 1 && obj.Ctrl.pitch.enabled) || (portIdx == 2 && obj.Ctrl.roll.enabled) ...
                || (portIdx == 3 && obj.Ctrl.yaw.enabled);
        end

        function bytes = sample(obj, tSec)
            e = obj.excValue(obj.now_());
            servo = zeros(1, 5);
            for k = 1:5
                servo(k) = max(-48.06, min(48.06, obj.Chan(k).trimDeg + obj.Chan(k).excGain * e));
            end
            extra = [obj.encDeg(2, obj.now_()) obj.encDeg(3, obj.now_()) obj.encDeg(4, obj.now_()) obj.encDeg(5, obj.now_())];
            enc1 = obj.encDeg(1, obj.now_());
            if isnan(enc1), enc1 = 0; end
            t = obj.now_();
            mv1 = 1.5 + 0.1*sin(t); mv2 = 2.5 - 0.1*cos(t);
            eng = [obj.AdcCal(1).gain * mv1 + obj.AdcCal(1).offset, obj.AdcCal(2).gain * mv2 + obj.AdcCal(2).offset];
            floats = single([mv1, mv2, enc1, 0.1 0.2 9.8, 0.01 -0.02 0.0, e, 0, servo, extra, eng, 0 0]);
            bytes = [typecast(uint32(mod(round(tSec * 1e6), 2^32)), "uint8"), typecast(floats, "uint8"), ...
                typecast(obj.statusWord(), "uint8")]';
        end

        function w = statusWord(obj)
            %STATUSWORD The same bit layout as buildStatusWord() in HastaDAQ_v2.ino.
            w = uint32(0);
            if obj.isStopped(), w = bitset(w, 0 + 1); end
            if obj.SoftEnabled, w = bitset(w, 1 + 1); end
            if obj.Exc.armed, w = bitset(w, 2 + 1); end
            if obj.Active, w = bitset(w, 3 + 1); end
            for p = 1:5
                if obj.Types(p) ~= "none", w = bitset(w, 3 + p + 1); end   % bits 4..8
            end
            axes_ = ["pitch" "roll" "yaw"];
            for a = 1:3
                c = obj.Ctrl.(axes_(a));
                if c.enabled
                    w = bitset(w, 8 + a + 1);                                       % bits 9..11
                    if obj.Types(c.port) ~= "none", w = bitset(w, 11 + a + 1); end   % bits 12..14
                end
            end
            if obj.CapState == "CAPTURING", w = bitset(w, 18 + 1); end
            if obj.DisableLoops, w = bitset(w, 19 + 1); end
            if obj.LoopsDisabled, w = bitset(w, 20 + 1); end
        end

        function onLine(obj, s)
            while s.NumBytesAvailable > 0
                line = strtrim(string(readline(s)));
                if strlength(line) == 0, continue, end
                obj.Log(end+1, 1) = line;
                word = upper(extractBefore(line + " ", " "));
                args = strtrim(extractAfter(line + " ", " "));
                needsBody = ismember(word, ["CHANCONFIG" "EXCITE" "CTRLCONFIG" "RUN" "ARM" "TRIGCONFIG" "UDPCONFIG" "ENCCONFIG" "SOFTSTOPCONFIG" "ADCCAL"]);
                body = [];
                if needsBody
                    bodyLine = strtrim(string(readline(s)));
                    obj.Log(end+1, 1) = bodyLine;
                    try body = jsondecode(bodyLine); catch, writeline(s, "ERR bad JSON"); continue, end
                end
                try
                    reply = obj.handle(word, args, body, s);
                catch ME
                    reply = "ERR " + ME.message;
                end
                if strlength(reply) > 0, writeline(s, reply); end
            end
        end

        function reply = handle(obj, word, args, body, s)
            reply = "OK";
            t = obj.now_();
            switch word
                case "*IDN?", reply = "Bristol FARG,HastaDAQ-v2,2,0.1 (fake)";
                case "CHANCONFIG"
                    items = num2cell(body);
                    idx = zeros(1, numel(items));
                    for i = 1:numel(items)
                        idx(i) = obj.chanIndex(items{i}.channel);
                        if idx(i) < 1, reply = "ERR unknown channel (index 0-4 or a CHANNEL_DEFS name)"; return, end
                    end
                    for i = 1:numel(items)
                        for f = string(fieldnames(items{i}))'
                            if f ~= "channel", obj.Chan(idx(i)).(f) = items{i}.(f); end
                        end
                    end
                case "CHANCONFIG?"
                    k = obj.chanIndex(args);
                    if k < 1, reply = "ERR unknown channel"; return, end
                    c = obj.Chan(k);
                    reply = string(jsonencode(struct("channel", k-1, "name", obj.Names(k), "excGain", c.excGain, ...
                        "ctrlGain", c.ctrlGain, "ctrlGainRoll", c.ctrlGainRoll, "ctrlGainYaw", c.ctrlGainYaw, ...
                        "trimDeg", c.trimDeg, "chMin", c.chMin, "chMax", c.chMax)));
                case "EXCITE"
                    for f = string(fieldnames(body))'
                        obj.Exc.(f) = body.(f);
                    end
                    if obj.isStopped(), obj.Exc.armed = false; end
                case "EXCITE?"
                    e = obj.Exc; e.active = obj.Active;
                    reply = string(jsonencode(e));
                case "CTRLCONFIG"
                    ax = "pitch";
                    if isfield(body, "axis"), ax = lower(string(body.axis)); end
                    if ~ismember(ax, ["pitch" "roll" "yaw"]), reply = "ERR axis must be pitch|roll|yaw"; return, end
                    c = obj.Ctrl.(ax);
                    if isfield(body, "enabled") && body.enabled && ~c.enabled && obj.DisableLoops && obj.isStopped()
                        reply = "ERR the soft stop is STOPPED and set to switch the control loops off -- close the stop loop, or SOFTSTOPCONFIG disableLoops:false"; return
                    end
                    if isfield(body, "enabled") && body.enabled && obj.Types(c.port) == "none"
                        reply = sprintf("ERR the %s loop uses ENC%d, which has no encoder configured (ENCCONFIG)", ax, c.port);
                        return
                    end
                    for f = string(fieldnames(body))'
                        if f ~= "axis", c.(f) = body.(f); end
                    end
                    obj.Ctrl.(ax) = c;
                    if c.enabled, obj.LoopsDisabled = false; end
                case "CTRLCONFIG?"
                    ax = "pitch";
                    if strlength(args) > 0, ax = lower(args); end
                    if ~ismember(ax, ["pitch" "roll" "yaw"]), reply = "ERR axis must be pitch|roll|yaw"; return, end
                    reply = string(jsonencode(obj.Ctrl.(ax)));
                case "ADCCAL"
                    if ~isfield(body, "channel") || ~ismember(body.channel, [1 2]), reply = "ERR channel must be 1 or 2 (ADC1, ADC2)"; return, end
                    if isfield(body, "gain"), obj.AdcCal(body.channel).gain = body.gain; end
                    if isfield(body, "offset"), obj.AdcCal(body.channel).offset = body.offset; end
                case "ADCCAL?"
                    reply = string(jsonencode(struct("adc", {arrayfun(@(k) struct("channel", k, "gain", obj.AdcCal(k).gain, "offset", obj.AdcCal(k).offset), 1:2)})));
                case {"RUN", "ARM"}
                    d = 10; r = 100;
                    if isfield(body, "durationS"), d = body.durationS; end
                    if isfield(body, "sampleHz"), r = body.sampleHz; end
                    if d <= 0 || d > 120, reply = "ERR durationS/sampleHz out of range"; return, end
                    obj.CapArmed = struct("durationS", d, "sampleHz", max(1, min(200, r)));
                    obj.CapState = "ARMED";
                    if word == "RUN", obj.trigger(); end
                case "FIRE"
                    if ~obj.trigger(), reply = "ERR nothing armed -- send ARM first"; end
                case "STATUS?"
                    switch obj.CapState
                        case "ARMED", reply = "ARMED";
                        case "CAPTURING", reply = sprintf("CAPTURING %.2f/%.2f", t - obj.CapStart, obj.CapArmed.durationS);
                        otherwise, reply = sprintf("DONE %d", size(obj.CapBuf, 2));
                    end
                case "DATA?"
                    n = size(obj.CapBuf, 2);
                    write(s, uint8(char(sprintf("BIN %d 104\r\n", n))), "uint8");
                    if n > 0, write(s, obj.CapBuf(:), "uint8"); end
                    reply = "";
                case "ENCODER?"
                    p = obj.portArg(args);
                    reply = string(sprintf("%.3f", obj.encDeg(p, t)));
                case "ENCODERS?"
                    ports = cell(1, 5);
                    for p = 1:5
                        o = struct("port", p, "type", obj.Types(p), "valid", obj.Types(p) ~= "none", "invert", obj.Invert(p));
                        if obj.Types(p) ~= "none"
                            o.deg = obj.encDeg(p, t); o.warning = false; o.fails = 0;
                        end
                        ports{p} = o;
                    end
                    reply = string(jsonencode(struct("ports", {ports})));
                case "ENCCONFIG"
                    if ~isfield(body, "port") || body.port < 1 || body.port > 5, reply = "ERR port must be 1-5 (ENC1..ENC5)"; return, end
                    haveType = isfield(body, "type"); haveInvert = isfield(body, "invert");
                    if ~haveType && ~haveInvert, reply = "ERR give ""type"" and/or ""invert"""; return, end
                    if haveType
                        if ~ismember(string(body.type), ["none" "mt6835" "orbis" "orbis_mt" "rm08"]), reply = "ERR type must be none|mt6835|orbis|orbis_mt|rm08"; return, end
                        isSsi = body.port >= 4;
                        if (isSsi && ~ismember(string(body.type), ["none" "rm08"])) || (~isSsi && string(body.type) == "rm08")
                            reply = "ERR ports 1-3 (SPI) take none|mt6835|orbis|orbis_mt; ports 4-5 (SSI) take none|rm08"; return
                        end
                    end
                    if obj.underControl(body.port), reply = "ERR a control loop uses that encoder -- CTRLCONFIG enabled:false for it first"; return, end
                    if haveInvert, obj.Invert(body.port) = logical(body.invert); end
                    if haveType, obj.Types(body.port) = string(body.type); end
                case "ZERO"
                    p = obj.portArg(args);
                    if obj.underControl(p), reply = "ERR a control loop uses that encoder -- CTRLCONFIG enabled:false for it first"; return, end
                    if obj.Types(p) == "none", reply = "ERR that port has no encoder configured (ENCCONFIG)"; return, end
                    obj.Zero(p) = obj.encRaw(p, t);
                case "ZEROOFFSET?"
                    p = obj.portArg(args);
                    reply = string(sprintf("%.6f", mod(obj.Zero(p), 360)));
                case "ZEROOFFSET"
                    parts = strtrim(split(args, ","));
                    v = str2double(parts(1));
                    if isnan(v), reply = "ERR offset must be a number (degrees)"; return, end
                    p = 1; if numel(parts) > 1, p = obj.portArg(parts(2)); end
                    if obj.underControl(p), reply = "ERR a control loop uses that encoder -- CTRLCONFIG enabled:false for it first"; return, end
                    if obj.Types(p) == "none", reply = "ERR that port has no encoder configured (ENCCONFIG)"; return, end
                    obj.Zero(p) = v;
                case "SYS?"
                    reply = string(jsonencode(struct("uptimeS", t, "resetReason", "power-on", "wifiConnected", true, "rssi", -55, ...
                        "freeHeap", 300000, "connects", 1, "disconnects", 0, "wifiDrops", 0, "maxLoopMs", 1.2)));
                case "TRIGCONFIG"
                    for f = string(fieldnames(body))'
                        obj.Trig.(f) = body.(f);
                    end
                case "TRIGCONFIG?", reply = string(jsonencode(obj.Trig));
                case "UDPCONFIG"
                    for f = string(fieldnames(body))'
                        obj.UdpCfg.(f) = body.(f);
                    end
                case "UDPCONFIG?", reply = string(jsonencode(obj.UdpCfg));
                case "SOFTSTOP?"
                    reply = string(jsonencode(struct("enabled", obj.SoftEnabled, "stopped", obj.isStopped(), ...
                        "pinHigh", ~obj.LoopClosed, "stopCount", obj.StopCount, ...
                        "disableLoops", obj.DisableLoops, "loopsDisabled", obj.LoopsDisabled)));
                case "SOFTSTOPCONFIG"
                    if isfield(body, "enabled"), obj.SoftEnabled = logical(body.enabled); end
                    if isfield(body, "disableLoops"), obj.DisableLoops = logical(body.disableLoops); end
                    if ~obj.DisableLoops, obj.LoopsDisabled = false; end
                case "ABORT"
                    obj.Exc.armed = false; obj.Active = false;
                otherwise
                    reply = "";   % the real board does not answer an unknown command
            end
        end

        function ok = trigger(obj)
            ok = obj.CapState == "ARMED";
            if ~ok, return, end
            t = obj.now_();
            obj.CapStart = t; obj.LastSample = t - 1; obj.CapBuf = zeros(104, 0, "uint8"); obj.CapState = "CAPTURING";
            if obj.Exc.armed && ~obj.isStopped()
                obj.Active = true; obj.ActiveSince = t + obj.Exc.delayS;
            end
            if ~isempty(obj.OnTrigger), obj.OnTrigger(); end   % the TRIG_OUT pulse
        end

        function k = chanIndex(obj, ch)
            if isnumeric(ch), k = ch + 1;
            else, k = find(strcmpi(obj.Names, string(ch)), 1);
                if isempty(k)
                    k = str2double(ch) + 1;
                    if isnan(k), k = 0; end
                end
            end
            if k < 1 || k > 5, k = 0; end
        end

        function p = portArg(~, a)
            p = 1;
            if strlength(string(a)) > 0, p = str2double(a); end
            if isnan(p) || p < 1 || p > 5, error("port must be 1-5 (ENC1..ENC5)"); end
        end
    end
end
