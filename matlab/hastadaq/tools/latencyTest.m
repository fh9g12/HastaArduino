function latencyTest(boardIP, n)
%LATENCYTEST Time how long the board takes to answer each kind of command.
%   latencyTest("192.168.1.111")        % 40 rounds
%   latencyTest("192.168.1.111", 100)
%
%   Close the GUI first: the board serves one client at a time, so this
%   would take the connection over. Read-only: it only sends queries
%   (*IDN?, SOFTSTOP?, ENCODERS?, SYS?). Prints min / median / max in ms
%   and how many replies took longer than 1 s; "no reply" counts as a
%   miss. Use it to tell a slow or lossy WiFi link (a few long replies in
%   any command) from a command the board mishandles (one command always
%   slow or missing).
    arguments
        boardIP (1,1) string
        n (1,1) double = 40
    end
    hd = wt.hasta.DaqClient(boardIP, 5025, 3);
    hd.MaxAttempts = 1;
    cmds = ["IDN" "SOFTSTOP" "ENCODERS" "SYS"];
    calls = {@() hd.identify(), @() hd.getSoftStop(), @() hd.getEncoders(), @() hd.getHealth()};
    t = nan(n, numel(cmds));
    for k = 1:n
        for c = 1:numel(cmds)
            tic;
            try
                calls{c}();
                t(k, c) = toc * 1000;
            catch
                t(k, c) = Inf;   % no reply within the timeout
            end
        end
        pause(1);   % the GUI polls about once a second
    end
    fprintf("%-10s %8s %8s %8s %8s %8s\n", "command", "min", "median", "max", ">1 s", "missed");
    for c = 1:numel(cmds)
        v = t(:, c);
        ok = v(isfinite(v));
        fprintf("%-10s %8.0f %8.0f %8.0f %8d %8d\n", cmds(c), min(ok), median(ok), max(ok), sum(v > 1000 & isfinite(v)), sum(isinf(v)));
    end
    delete(hd);
end
