function ip = localIpFor(boardIP)
% WT.HASTA.LOCALIPFOR This PC's IPv4 address on the same network as the board.
%   ip = wt.hasta.localIpFor("192.168.1.107")
%
%   The board has to be told where to send its UDP stream. This picks the
%   local address that shares the board's first three octets (a /24, which
%   is what a home or lab WiFi router uses); with no match it returns the
%   first non-loopback address. Returns "" if the PC's addresses cannot be
%   read - then type it in by hand (ipconfig).
    arguments
        boardIP (1,1) string
    end
    ip = "";
    addrs = strings(0, 1);
    try
        ifaces = java.net.NetworkInterface.getNetworkInterfaces();
        while ifaces.hasMoreElements()
            iface = ifaces.nextElement();
            if ~iface.isUp() || iface.isLoopback()
                continue
            end
            list = iface.getInetAddresses();
            while list.hasMoreElements()
                a = list.nextElement();
                if isa(a, "java.net.Inet4Address")
                    addrs(end+1, 1) = string(a.getHostAddress()); %#ok<AGROW>
                end
            end
        end
    catch
        return
    end
    if isempty(addrs)
        return
    end
    prefix = extractBefore(boardIP, regexpPattern("\.\d+$"));
    match = addrs(startsWith(addrs, prefix + "."));
    if ~isempty(match)
        ip = match(1);
    else
        ip = addrs(1);
    end
end
