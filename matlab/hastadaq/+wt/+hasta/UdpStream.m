classdef UdpStream < handle
    %UDPSTREAM Receives the board's continuous UDP telemetry into a ring buffer.
    %   The board (UDPCONFIG) sends one binary HastaDaqSample per datagram
    %   (68 bytes original firmware, 84 bytes v2), the same layout as DATA?,
    %   except that tUs is time since boot.
    %
    %   us = wt.hasta.UdpStream(5026);
    %   hd.setUdp(ip=wt.hasta.localIpFor(hd.BoardIP), port=us.Port, rateHz=50, enabled=true);
    %   us.poll();                        % call from a timer; moves datagrams into the buffer
    %   d = us.recent(10);                % wt.hasta.DaqData of the last 10 s
    %   delete(us)
    %
    %   The stream is lossy by nature (UDP over WiFi): compare rate(), the
    %   measured datagrams per second, with the rate you asked for. This
    %   class only reads, it never moves anything.
    %   tUs is a 32-bit microsecond counter that wraps every 71.6 minutes;
    %   recent() unwraps it.

    properties (SetAccess = private)
        Port (1,1) double
        BytesPerSample (1,1) double = 0     % 0 until the first datagram arrives
        TotalSamples (1,1) double = 0
        LastArrival = NaT                   % wall-clock time of the latest datagram
    end

    properties (Access = private)
        Udp
        Ring uint8 = zeros(84, 0, "uint8")  % bytes x capacity
        Capacity (1,1) double = 20000       % samples kept (400 s at 50 Hz)
        Head (1,1) double = 0               % number stored so far (mod capacity gives the next slot)
        StartTime (1,1) double = 0          % posix time of the first datagram since start / clear()
        ArrivalTimes (1,:) double = []      % posix seconds of each poll batch, for Rate
        ArrivalCounts (1,:) double = []
    end

    methods
        function obj = UdpStream(port, capacity)
            %UDPSTREAM Listen on a local UDP port (0 = any free port; Port then holds it).
            arguments
                port (1,1) double = 5026
                capacity (1,1) double = 20000
            end
            obj.Capacity = capacity;
            obj.Udp = udpport("datagram", "IPV4", LocalPort=port);
            obj.Port = obj.Udp.LocalPort;
        end

        function delete(obj)
            obj.Udp = [];
        end

        function n = poll(obj)
            %POLL Move every waiting datagram into the ring buffer; returns how many.
            n = 0;
            avail = obj.Udp.NumDatagramsAvailable;
            if avail == 0, return, end
            dg = read(obj.Udp, avail, "uint8");
            lens = arrayfun(@(d) numel(d.Data), dg);
            good = (lens == 68 | lens == 84 | lens == 100 | lens == 104);
            dg = dg(good); lens = lens(good);          % drop anything that isn't ours
            for sz = unique(lens(:)')
                grp = dg(lens == sz);
                block = reshape(uint8([grp.Data]), sz, []);   % bytes x datagrams, in arrival order
                if obj.BytesPerSample ~= sz
                    obj.BytesPerSample = sz;   % layout fixed by the firmware; reset on a change
                    obj.Ring = zeros(sz, obj.Capacity, "uint8");
                    obj.Head = 0;
                end
                m = size(block, 2);
                if m > obj.Capacity, block = block(:, end - obj.Capacity + 1:end); m = obj.Capacity; end
                slots = mod(obj.Head:obj.Head + m - 1, obj.Capacity) + 1;
                obj.Ring(:, slots) = block;
                obj.Head = obj.Head + m;
                n = n + m;
            end
            if n > 0
                if isempty(obj.ArrivalTimes), obj.StartTime = posixtime(datetime("now")); end
                obj.TotalSamples = obj.TotalSamples + n;
                obj.LastArrival = datetime("now");
                now_ = posixtime(datetime("now"));
                obj.ArrivalTimes(end+1) = now_;
                obj.ArrivalCounts(end+1) = n;
                keep = obj.ArrivalTimes > now_ - 5;
                obj.ArrivalTimes = obj.ArrivalTimes(keep);
                obj.ArrivalCounts = obj.ArrivalCounts(keep);
            end
        end

        function r = rate(obj)
            %RATE Datagrams per second over the last few seconds (0 if none).
            now_ = posixtime(datetime("now"));
            keep = obj.ArrivalTimes > now_ - 3;
            if ~any(keep)
                r = 0;
            else
                span = max(min(3, now_ - obj.StartTime), 0.2);
                r = sum(obj.ArrivalCounts(keep)) / span;
            end
        end

        function clear(obj)
            %CLEAR Forget everything received so far.
            obj.Head = 0;
            obj.ArrivalTimes = [];
            obj.ArrivalCounts = [];
            flush(obj.Udp);
        end

        function d = recent(obj, seconds)
            %RECENT The last `seconds` of the stream as a wt.hasta.DaqData
            %(empty if nothing has arrived). Time is seconds since boot,
            %made continuous across the 32-bit wrap.
            arguments
                obj
                seconds (1,1) double = 10
            end
            d = wt.hasta.DaqData();
            if obj.Head == 0 || obj.BytesPerSample == 0, return, end
            count = min(obj.Head, obj.Capacity);
            idx = mod((obj.Head - count):(obj.Head - 1), obj.Capacity) + 1;   % oldest first
            % look at the time words only (4 bytes a sample), then copy just the window
            tUs = double(typecast(reshape(obj.Ring(1:4, idx), [], 1), "uint32"));
            tUs = tUs + cumsum([0; diff(tUs) < -2^31]) * 2^32;   % unwrap the 71.6 min rollover
            keep = tUs >= tUs(end) - seconds * 1e6;
            raw = obj.Ring(:, idx(keep));
            d = wt.hasta.DaqData.FromBytes(raw, obj.BytesPerSample);
            d.TimeMs = tUs(keep) / 1000;
        end

        function s = latest(obj)
            %LATEST The newest sample as a one-row wt.hasta.DaqData ([] values if none yet).
            s = obj.recent(0);
        end
    end
end
