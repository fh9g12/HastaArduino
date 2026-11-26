function controllers(rig, axes, on)
%WT.TUNNEL.CONTROLLERS Switch the named model control loops on or off ("pitch", "roll", "yaw").
%   wt.tunnel.controllers(rig, ["pitch" "yaw"], true)
%   The loops use whatever gains and targets are on the board (wt.hasta.BoardConfig / the GUI).
%   Switching ON moves surfaces: only call it with the area clear.
    for a = axes
        if on
            rig.Hd.enableControl(a);
        else
            rig.Hd.disableControl(a);
        end
    end
end
