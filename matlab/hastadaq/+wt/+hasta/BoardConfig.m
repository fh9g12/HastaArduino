classdef BoardConfig
    %BOARDCONFIG The settings the board forgets on every restart, kept on the PC.
    %   cfg = wt.hasta.BoardConfig.load();      % file first, then preferences, then defaults
    %   cfg.invert(1) = true;                   % ENC1 turns the wrong way round
    %   wt.hasta.BoardConfig.save(cfg);
    %   hd.applyConfig(cfg);                    % send it (the GUI does this on connect)
    %
    %   What it holds (one entry per encoder port 1-5, or per strain-gauge ADC 1-2):
    %     zeroOffsetDeg  the raw encoder angle that reads as 0 (hd.getEncoderZeroOffset); NaN = none saved
    %     zeroSavedAt    when that zero was taken (text)
    %     invert         true = the encoder's angle is sign-flipped
    %     adcGain, adcOffset, adcUnits   engineering value = gain * mV + offset, e.g. units "Nm"
    %
    %   WHERE IT LIVES. Two copies, so one accidental overwrite cannot lose it:
    %     1. A JSON file, by default <package>/config/hastadaq_config.json inside the repository
    %        (so git keeps its history). The previous version is kept beside it as
    %        hastadaq_config.json.bak every time it is saved. Change the location with
    %        wt.hasta.BoardConfig.setFilePath(path) (a MATLAB preference).
    %     2. A MATLAB preference (group "wt", name "hastaBoardConfig") holding the same JSON.
    %   load() reads the file; if there is no file it falls back to the preference. save() writes both.
    %   An ENC1 zero saved by the older wt.hasta.encoderZero preference is picked up when the
    %   config has none.

    methods (Static)
        function cfg = defaults()
            %DEFAULTS Nothing saved: no zeros, nothing inverted, gauges in raw mV.
            cfg = struct( ...
                "version", 1, ...
                "zeroOffsetDeg", nan(1, 5), ...
                "zeroSavedAt", repmat("", 1, 5), ...
                "invert", false(1, 5), ...
                "adcGain", [1 1], ...
                "adcOffset", [0 0], ...
                "adcUnits", ["Nm" "Nm"], ...
                "stopDisablesLoops", false, ...   % a soft stop also switches the control loops off (model setting)
                "ctrlKp", nan(1, 3), "ctrlKi", nan(1, 3), "ctrlKd", nan(1, 3), ...   % per loop: pitch, roll, yaw (NaN = none saved)
                "ctrlTarget", nan(1, 3), "ctrlOutLimit", nan(1, 3), ...
                "mixGain", nan(5, 3), ...   % each surface (HDCh order) x loop (pitch, roll, yaw): the share of each loop it gets
                "savedAt", "");
        end

        function p = filePath()
            %FILEPATH The config file in use.
            if ispref("wt", "hastaConfigFile")
                p = string(getpref("wt", "hastaConfigFile"));
            else
                here = fileparts(mfilename("fullpath"));            % .../+wt/+hasta
                root = fileparts(fileparts(here));                  % the folder holding +wt
                p = string(fullfile(root, "config", "hastadaq_config.json"));
            end
        end

        function setFilePath(path)
            %SETFILEPATH Keep the config file somewhere else (a MATLAB preference).
            %   wt.hasta.BoardConfig.setFilePath("D:\rig\hastadaq_config.json")
            %   wt.hasta.BoardConfig.setFilePath("")   % back to the default place
            arguments
                path (1,1) string
            end
            if strlength(path) == 0
                if ispref("wt", "hastaConfigFile"), rmpref("wt", "hastaConfigFile"); end
            else
                setpref("wt", "hastaConfigFile", char(path));
            end
        end

        function [cfg, source] = load()
            %LOAD The saved config, and where it came from ("file <path>", "preference",
            %"defaults"). Never errors on a missing or unreadable file: it warns and falls
            %back, so connecting to the board is never blocked by a bad config file.
            cfg = wt.hasta.BoardConfig.defaults();
            source = "defaults";
            p = wt.hasta.BoardConfig.filePath();
            loaded = false;
            if isfile(p)
                try
                    cfg = wt.hasta.BoardConfig.parse(fileread(p));
                    source = "file " + p;
                    loaded = true;
                catch ME
                    warning("wt:hasta:badConfigFile", "Could not read %s (%s). Trying the preference copy.", p, ME.message);
                end
            end
            if ~loaded && ispref("wt", "hastaBoardConfig")
                try
                    cfg = wt.hasta.BoardConfig.parse(getpref("wt", "hastaBoardConfig"));
                    source = "preference";
                    loaded = true;
                catch ME
                    warning("wt:hasta:badConfigPref", "The stored config preference is not valid (%s).", ME.message);
                end
            end
            % an ENC1 zero saved before this config existed (wt.hasta.encoderZero)
            legacy = wt.hasta.encoderZero.legacy();
            if ~isempty(legacy) && isnan(cfg.zeroOffsetDeg(1))
                cfg.zeroOffsetDeg(1) = legacy.OffsetDeg;
                cfg.zeroSavedAt(1) = string(legacy.SavedAt);
                if ~loaded, source = "legacy encoder-zero preference"; end
            end
        end

        function save(cfg)
            %SAVE Write the file (keeping the previous one as .bak) and the preference copy.
            arguments
                cfg (1,1) struct
            end
            cfg = wt.hasta.BoardConfig.check(cfg);
            cfg.savedAt = string(datetime("now", Format="yyyy-MM-dd HH:mm:ss"));
            text = string(jsonencode(cfg, PrettyPrint=true));
            p = wt.hasta.BoardConfig.filePath();
            folder = fileparts(p);
            if strlength(folder) > 0 && ~isfolder(folder), mkdir(folder); end
            if isfile(p)
                try copyfile(p, p + ".bak"); catch, end   % a failed backup must not stop the save
            end
            fid = fopen(p, "w");
            if fid < 0
                error("wt:hasta:configWrite", "Cannot write the config file %s.", p);
            end
            cleaner = onCleanup(@() fclose(fid));
            fwrite(fid, char(text), "char");
            clear cleaner
            setpref("wt", "hastaBoardConfig", char(text));
        end

        function saveZero(port, offsetDeg)
            %SAVEZERO Save one encoder's zero offset (raw degrees that read as 0).
            %   wt.hasta.BoardConfig.saveZero(3, hd.getEncoderZeroOffset(3))
            arguments
                port (1,1) double {mustBeInteger, mustBeInRange(port, 1, 5)}
                offsetDeg (1,1) double {mustBeFinite}
            end
            cfg = wt.hasta.BoardConfig.load();
            cfg.zeroOffsetDeg(port) = mod(offsetDeg, 360);
            cfg.zeroSavedAt(port) = string(datetime("now", Format="yyyy-MM-dd HH:mm:ss"));
            wt.hasta.BoardConfig.save(cfg);
        end

        function cfg = parse(text)
            %PARSE JSON text -> config struct (missing fields keep their defaults).
            raw = jsondecode(char(text));
            cfg = wt.hasta.BoardConfig.defaults();
            names = string(fieldnames(cfg))';
            for f = names
                if ~isfield(raw, f), continue, end
                v = raw.(f);
                switch f
                    case {"ctrlKp", "ctrlKi", "ctrlKd", "ctrlTarget", "ctrlOutLimit", "mixGain"}
                        cfg.(f) = wt.hasta.BoardConfig.numeric(v, size(cfg.(f)));
                    case {"zeroOffsetDeg", "adcGain", "adcOffset"}
                        if isempty(v), v = nan(size(cfg.(f))); end
                        cfg.(f) = double(v(:)');
                    case "invert"
                        cfg.invert = logical(v(:)');
                    case {"zeroSavedAt", "adcUnits"}
                        if ischar(v), v = {v}; end
                        cfg.(f) = string(v(:))';
                    case "stopDisablesLoops"
                        cfg.stopDisablesLoops = logical(v(1));
                    case "savedAt"
                        cfg.savedAt = string(v);
                    case "version"
                        cfg.version = v;
                end
            end
            cfg = wt.hasta.BoardConfig.check(cfg);
        end

        function m = numeric(v, sz)
            %NUMERIC JSON value (numbers and nulls, nested or not) -> double array of size sz; NaN where unknown.
            %A wrong-shaped value gives all NaN rather than an error, so one bad entry never blocks a connect.
            if iscell(v)
                v = cellfun(@(x) wt.hasta.BoardConfig.cellNumber(x), v);
            end
            m = nan(sz);
            if isnumeric(v) && numel(v) == prod(sz)
                m = reshape(double(v), sz);
            end
        end

        function x = cellNumber(c)
            if isnumeric(c) && isscalar(c), x = double(c); else, x = NaN; end
        end

        function cfg = check(cfg)
            %CHECK Make sure every field has the right length (5 ports, 2 ADCs).
            d = wt.hasta.BoardConfig.defaults();
            n = struct("zeroOffsetDeg", 5, "zeroSavedAt", 5, "invert", 5, "adcGain", 2, "adcOffset", 2, "adcUnits", 2);
            for f = string(fieldnames(n))'
                if ~isfield(cfg, f) || numel(cfg.(f)) ~= n.(f)
                    error("wt:hasta:badConfig", "Config field %s must have %d entries.", f, n.(f));
                end
            end
            for f = string(fieldnames(d))'
                if ~isfield(cfg, f), cfg.(f) = d.(f); end
            end
            cfg.zeroOffsetDeg = double(cfg.zeroOffsetDeg(:)');
            cfg.invert = logical(cfg.invert(:)');
            cfg.adcGain = double(cfg.adcGain(:)');
            cfg.adcOffset = double(cfg.adcOffset(:)');
            cfg.zeroSavedAt = string(cfg.zeroSavedAt(:))';
            cfg.adcUnits = string(cfg.adcUnits(:))';
            cfg.stopDisablesLoops = logical(cfg.stopDisablesLoops(1));
            for f = ["ctrlKp" "ctrlKi" "ctrlKd" "ctrlTarget" "ctrlOutLimit" "mixGain"]
                cfg.(f) = wt.hasta.BoardConfig.numeric(cfg.(f), size(d.(f)));
            end
        end
    end
end
