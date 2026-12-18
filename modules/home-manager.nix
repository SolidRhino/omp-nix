# Home Manager module for omp. It ships here, next to the package it configures,
# because the one behaviour that is not obvious — the config must be a writable
# copy, never a store symlink — is a property of the binary in this flake, not of
# any particular dotfiles repo.
#
# Deliberately takes no flake inputs: `lib` arrives from whatever Home Manager
# evaluates this in, so `lib.hm.dag` is available without importing home-manager.
{ self }:
{
  config,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.programs.omp;
  yaml = pkgs.formats.yaml { };
  configFile = yaml.generate "omp-config.yml" cfg.settings;
in
{
  options.programs.omp = {
    enable = lib.mkEnableOption "omp coding agent";

    package = lib.mkOption {
      type = lib.types.package;
      default = self.packages.${pkgs.stdenv.hostPlatform.system}.default;
      defaultText = lib.literalExpression "omp-nix.packages.${pkgs.stdenv.hostPlatform.system}.default";
      description = "The omp package to install. Defaults to this flake's prebuilt binary.";
    };

    settings = lib.mkOption {
      type = lib.types.nullOr yaml.type;
      default = null;
      description = ''
        Settings written to {file}`~/.omp/agent/config.yml` on every activation.
        Because they overwrite the file wholesale, anything omp persists at
        runtime (`/settings`, onboarding) is reset on the next switch — so a key
        belongs here only if it is meant to be owned declaratively.
      '';
      example = {
        theme.dark = "dark-catppuccin";
        secrets.enabled = "on";
      };
    };
  };

  config = lib.mkIf cfg.enable {
    home.packages = [ cfg.package ];

    # omp acquires an advisory lock on its config before rewriting it, and on
    # macOS that lock backend creates an flock sidecar next to the target. A
    # `home.file` store symlink is read-only and lives in /nix/store, so the lock
    # and the atomic rewrite both fail with EACCES and every launch breaks. Copy
    # a writable regular file instead.
    #
    # The DAG entry is written as a literal attrset rather than through
    # `lib.hm.dag.entryAfter`: `lib.hm` only exists on the lib that Home Manager
    # extends, so the helper version throws under a bare `lib.evalModules`.
    home.activation.ompConfig = lib.mkIf (cfg.settings != null) {
      before = [ ];
      after = [ "writeBoundary" ];
      data = ''
        run mkdir -p "$HOME/.omp/agent"
        run install -m 600 ${configFile} "$HOME/.omp/agent/config.yml"
      '';
    };
  };
}
