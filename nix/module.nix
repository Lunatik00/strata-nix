# NixOS module: one systemd unit per model instance (strata-<name>.service).
# The instances share a port and conflict with each other, so starting one
# stops the other. Each instance's `settings` is the server's JSON config
# (args, vision, tokenizer, model_name, ...); `exe` and `cwd` are filled in.
{self}: {
  config,
  lib,
  pkgs,
  ...
}: let
  cfg = config.services.strata;
  inherit (lib) mkOption mkEnableOption types mkIf;
  pkg = cfg.package;
  root = "${pkg}/share/strata";
  stateDir = "/var/lib/strata";

  configFile = name: inst:
    pkgs.writeText "strata-${name}.json" (builtins.toJSON (lib.recursiveUpdate
      {
        exe = "${root}/build/strata";
        cwd = stateDir;
        log = "${stateDir}/strata-${name}.log";
      }
      (inst.settings
        // lib.optionalAttrs (inst.settings ? vision) {
          vision = {exe = "${root}/build-vision/bin/strata-vision";} // inst.settings.vision;
        })));

  unitNames = map (n: "strata-${n}.service") (builtins.attrNames cfg.instances);

  mkUnit = name: inst: {
    description = "Strata (alesha-pro fork) serving ${name}";
    after = ["network.target"];
    wantedBy = lib.optional (cfg.autoStart == name) "multi-user.target";
    conflicts = lib.remove "strata-${name}.service" unitNames;
    environment = cfg.environment // {HOME = stateDir;};
    # The server resolves relative paths in stock configs (build/strata,
    # terminal/data/...) against its cwd, so mirror the package layout there.
    preStart = ''
      for d in build build-vision terminal; do ln -sfn ${root}/$d ${stateDir}/$d; done
    '';
    script = ''
      ${lib.optionalString (cfg.apiKeyFile != null) ''
        STRATA_API_KEY="$(cat "$CREDENTIALS_DIRECTORY/api-key")"
        export STRATA_API_KEY
      ''}
      exec ${lib.getExe pkg.python} ${root}/terminal/serve/server.py --engine strata \
        --config ${configFile name inst} --host ${cfg.host} --port ${toString cfg.port}
    '';
    serviceConfig = {
      User = cfg.user;
      Group = cfg.group;
      StateDirectory = "strata";
      WorkingDirectory = stateDir;
      LoadCredential = lib.optional (cfg.apiKeyFile != null) "api-key:${cfg.apiKeyFile}";
      LimitMEMLOCK = "infinity";
      # A runaway load gets this service killed instead of freezing the host.
      MemoryMax = cfg.memoryMax;
      MemorySwapMax = "0";
      TimeoutStartSec = "15min";
      TimeoutStopSec = "2min";
      Restart = "on-failure";
      RestartSec = "30s";
    };
  };
in {
  options.services.strata = {
    enable = mkEnableOption "Strata, the alesha-pro fork, as systemd services";
    package = mkOption {
      type = types.package;
      default = self.packages.${pkgs.stdenv.hostPlatform.system}.strata;
      description = "The Strata build (engine, vision encoder and server).";
    };
    instances = mkOption {
      type = types.attrsOf (types.submodule {
        options.settings = mkOption {
          type = types.attrsOf types.anything;
          description = "Server config (args, vision, tokenizer, model_name, ...). exe, cwd and log are set by the module.";
        };
      });
      default = {};
      description = "One unit strata-<name>.service per instance; they conflict with each other.";
    };
    autoStart = mkOption {
      type = types.nullOr types.str;
      default = null;
      description = "Instance started at boot, or null for none.";
    };
    host = mkOption {
      type = types.str;
      default = "127.0.0.1";
    };
    port = mkOption {
      type = types.port;
      default = 8080;
    };
    apiKeyFile = mkOption {
      type = types.nullOr types.path;
      default = null;
      description = "File with the API key (read through LoadCredential, never copied to the store).";
    };
    user = mkOption {
      type = types.str;
      default = "strata";
      description = "User the server runs as; it must be able to read the model files.";
    };
    group = mkOption {
      type = types.str;
      default = "strata";
    };
    memoryMax = mkOption {
      type = types.str;
      default = "19G";
      description = "cgroup memory cap for the server and engine.";
    };
    environment = mkOption {
      type = types.attrsOf types.str;
      default = {
        CUDA_DEVICE_ORDER = "PCI_BUS_ID";
        STRATA_NO_ARENA_THP = "1";
        STRATA_GDN_SPLIT = "16";
        STRATA_MOE_SH9 = "0";
      };
    };
  };

  config = mkIf cfg.enable {
    assertions = [
      {
        assertion = cfg.autoStart == null || cfg.instances ? ${cfg.autoStart};
        message = "services.strata.autoStart names an instance that does not exist";
      }
    ];
    users.users = mkIf (cfg.user == "strata") {
      strata = {
        isSystemUser = true;
        group = cfg.group;
        extraGroups = ["video"];
      };
    };
    users.groups = mkIf (cfg.group == "strata") {strata = {};};
    systemd.services = lib.mapAttrs' (n: i: lib.nameValuePair "strata-${n}" (mkUnit n i)) cfg.instances;
  };
}
