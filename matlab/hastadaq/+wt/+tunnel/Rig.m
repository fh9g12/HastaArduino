classdef Rig < handle
    %RIG The three pieces of software of a tunnel test, each connected independently.
    %
    %   Hd    wt.hasta.DaqClient      the model's data-acquisition board (SCPI over TCP)
    %   Ohb   wt.OHBControl           the operator console (tunnel speed, incidence, yaw, load-cell samples)
    %   Gv    GustVaneClient          the gust vanes (REST server in front of the PLC)
    %
    %   rig = wt.tunnel.Rig();
    %   rig.connectModel("192.168.1.111");
    %   rig.connectOperator("192.168.1.61", Token="...");      % token: or the OHB_TOKEN environment variable
    %   rig.connectGust("http://192.168.1.108:8080");
    %   rig.summary()                                            % what is connected
    %
    %   Any one can be connected without the others; a test that needs one that is missing
    %   stops with a clear error (rig.require("Hd")). To use stand-ins (tests, other
    %   hardware) pass them in:  rig = wt.tunnel.Rig(Hd=fakeBoardClient, Ohb=fakeOhb, Gv=fakeGust);
    %
    %   The model board accepts ONE TCP client: close wt.hasta.DaqGui before connecting here.

    properties (SetAccess = private)
        Hd = []
        Ohb = []
        Gv = []
        ModelIP (1,1) string = ""
        OperatorIP (1,1) string = ""
        GustURL (1,1) string = ""
    end

    properties
        TriggerPulseMs (1,1) double = 100   % TRIG_OUT pulse width set on the board at connect (the PLC scans every 10 ms)
    end

    methods
        function obj = Rig(opts)
            arguments
                opts.Hd = []
                opts.Ohb = []
                opts.Gv = []
            end
            wt.tunnel.paths();
            obj.Hd = opts.Hd;
            obj.Ohb = opts.Ohb;
            obj.Gv = opts.Gv;
        end

        function connectModel(obj, ip, port, timeoutS)
            %CONNECTMODEL Open the TCP connection to the model board.
            arguments
                obj
                ip (1,1) string
                port (1,1) double = 5025
                timeoutS (1,1) double = 10
            end
            obj.disconnectModel();
            obj.Hd = wt.hasta.DaqClient(ip, port, timeoutS);
            obj.Hd.setTrigger(outPulseMs=obj.TriggerPulseMs);   % board default (2 ms) is too short for the vane PLC
            obj.ModelIP = ip;
        end

        function disconnectModel(obj)
            if ~isempty(obj.Hd), delete(obj.Hd); end
            obj.Hd = [];
        end

        function ok = connectOperator(obj, ip, opts)
            %CONNECTOPERATOR Connect to the OHBControl server on the balance PC.
            arguments
                obj
                ip (1,1) string
                opts.Token (1,1) string = ""
                opts.Port (1,1) double = 57580
            end
            ohb = wt.OHBControl;
            if opts.Token == ""
                ok = ohb.connect(char(ip), 'Port', opts.Port);
            else
                ok = ohb.connect(char(ip), 'Port', opts.Port, 'Token', char(opts.Token));
            end
            if ~ok
                error("wt:tunnel:operatorConnect", "Could not connect to the operator console at %s.", ip);
            end
            % samples can only be read once a log file is open (the server starts a new one each time)
            ohb.openLogFile();
            obj.Ohb = ohb;
            obj.OperatorIP = ip;
        end

        function disconnectOperator(obj)
            if ~isempty(obj.Ohb), obj.Ohb.disconnect(); end
            obj.Ohb = [];
        end

        function connectGust(obj, url)
            %CONNECTGUST Point the gust vane client at the HMI server (reads its status to check).
            arguments
                obj
                url (1,1) string
            end
            gv = GustVaneClient(url);
            gv.getStatus();      % errors if the server is not reachable
            obj.Gv = gv;
            obj.GustURL = url;
        end

        function disconnectGust(obj)
            obj.Gv = [];
        end

        function require(obj, varargin)
            %REQUIRE Error unless the named pieces ("Hd", "Ohb", "Gv") are connected.
            names = ["Hd" "Ohb" "Gv"];
            label = ["the model (Hd)" "the operator console (Ohb)" "the gust vanes (Gv)"];
            for n = string(varargin)
                if isempty(obj.(n))
                    error("wt:tunnel:notConnected", "%s is not connected.", label(names == n));
                end
            end
        end

        function s = summary(obj)
            %SUMMARY One-line text per piece: connected or not.
            parts = ["model " + obj.stateText(obj.Hd, obj.ModelIP); ...
                     "operator " + obj.stateText(obj.Ohb, obj.OperatorIP); ...
                     "gust vanes " + obj.stateText(obj.Gv, obj.GustURL)];
            s = join(parts, "; ");
            if nargout == 0, disp(s); clear s, end
        end

        function snap = modelSnapshot(obj)
            %MODELSNAPSHOT The model board's settings now (controllers, encoders, strain calibration,
            %soft stop) as a struct, for the test point meta. Never errors: failed parts are left out.
            snap = struct();
            if isempty(obj.Hd), return, end
            hd = obj.Hd;
            try snap.Idn = hd.identify(); catch, end
            for ax = ["pitch" "roll" "yaw"]
                try snap.Control.(ax) = hd.getControl(ax); catch, end
            end
            try snap.Encoders = hd.getEncoders(); catch, end
            try snap.StrainCal = hd.getStrainCal(); catch, end
            try snap.SoftStop = hd.getSoftStop(); catch, end
            try snap.Health = hd.getHealth(); catch, end
        end
    end

    methods (Static, Access = private)
        function s = stateText(piece, where)
            if isempty(piece)
                s = "not connected";
            elseif where ~= ""
                s = "connected (" + where + ")";
            else
                s = "connected";
            end
        end
    end
end
