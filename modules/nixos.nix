# NixOS module for omp. System-wide install only: the binary is put on the
# system path, but omp's own configuration stays per user in ~/.omp/agent, so
# there is deliberately no `settings` option here -- that belongs in the Home
# Manager module next to it.
#
# Deliberately takes no flake inputs: `lib` and `pkgs` arrive from whatever
# NixOS evaluates this in.
{ self }:
{
  config,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.programs.omp;
in
{
  options.programs.omp = {
    enable = lib.mkEnableOption "omp coding agent";

    package = lib.mkOption {
      type = lib.types.package;
      default = self.packages.${pkgs.stdenv.hostPlatform.system}.default;
      defaultText = lib.literalExpression "omp-nix.packages.${pkgs.stdenv.hostPlatform.system}.default";
      description = "The omp package to install system-wide. Defaults to this flake's prebuilt binary.";
    };
  };

  config = lib.mkIf cfg.enable {
    environment.systemPackages = [ cfg.package ];
  };
}
