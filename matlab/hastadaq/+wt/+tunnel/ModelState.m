classdef ModelState
    %MODELSTATE How the wind-tunnel model is set up for a run (saved in every test point's meta).
    %
    %   ms = wt.tunnel.ModelState(Attachment="FreePitch", WingtipsLocked=true);
    %
    %   Attachment     how the model is held on the balance:
    %                    Rigid            fixed to the sting
    %                    FreePitch        free to pitch
    %                    FreePitchYaw     free to pitch and yaw
    %                    FreePitchRollYaw free to pitch, roll and yaw
    %   WingtipsLocked true when the wingtips are locked
    %   PitchSetBy     who sets the incidence: "Operator" (the operator console moves the sting) or "Model"
    %                  (the model's pitch control loop, target in degrees; the console's incidence is then
    %                  never set or read). "" (default) = from the attachment: Rigid -> Operator, any free
    %                  attachment -> Model.
    %   YawSetBy       the same for yaw: Operator for Rigid / FreePitch, Model for FreePitchYaw and
    %                  FreePitchRollYaw. When the model sets yaw the console's yaw is left at zero.
    %   Extra          free-form struct for anything else (CG position, configuration name, ...)
    %   Notes          free text
    %   pitchBy() / yawBy() return the resolved "Operator" / "Model".

    properties
        Attachment (1,1) string {mustBeMember(Attachment, ["Rigid", "FreePitch", "FreePitchYaw", "FreePitchRollYaw"])} = "Rigid"
        WingtipsLocked (1,1) logical = true
        PitchSetBy (1,1) string {mustBeMember(PitchSetBy, ["", "Operator", "Model"])} = ""
        YawSetBy (1,1) string {mustBeMember(YawSetBy, ["", "Operator", "Model"])} = ""
        Extra (1,1) struct = struct()
        Notes (1,1) string = ""
    end

    methods
        function obj = ModelState(varargin)
            %MODELSTATE Construct, optionally with Name=Value property settings.
            if mod(numel(varargin), 2) ~= 0
                error("wt:tunnel:badArgs", "Give Name=Value pairs.");
            end
            for k = 1:2:numel(varargin)
                obj.(varargin{k}) = varargin{k + 1};
            end
        end

        function s = pitchBy(obj)
            s = obj.PitchSetBy;
            if s == ""
                s = "Operator";
                if obj.Attachment ~= "Rigid", s = "Model"; end
            end
        end

        function s = yawBy(obj)
            s = obj.YawSetBy;
            if s == ""
                s = "Operator";
                if ismember(obj.Attachment, ["FreePitchYaw" "FreePitchRollYaw"]), s = "Model"; end
            end
        end

        function out = ToStruct(obj)
            out = struct("Attachment", obj.Attachment, "WingtipsLocked", obj.WingtipsLocked, ...
                "PitchSetBy", obj.pitchBy(), "YawSetBy", obj.yawBy(), "Extra", obj.Extra, "Notes", obj.Notes);
        end
    end
end
