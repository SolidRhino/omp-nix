{
  description = "Oh My Pi - a coding agent with the IDE wired in";

  inputs = { nixpkgs.url = "github:NixOS/nixpkgs/nixos-unstable"; };

  outputs = { self, nixpkgs }:
    let
      supportedSystems =
        [ "x86_64-linux" "aarch64-linux" "x86_64-darwin" "aarch64-darwin" ];

      forAllSystems = nixpkgs.lib.genAttrs supportedSystems;

      manifest = builtins.fromJSON (builtins.readFile ./versions.json);

      version = manifest.ompVersions.version;

      urls = manifest.ompVersions.urls;

      platformMap = {
        "x86_64-linux" = urls.linux.x86_64;
        "aarch64-linux" = urls.linux.aarch64;
        "x86_64-darwin" = urls.darwin.x86_64;
        "aarch64-darwin" = urls.darwin.aarch64;
      };
    in {
      packages = forAllSystems (system:
        let
          pkgs = import nixpkgs {
            inherit system;
          };

          info =
            platformMap.${system} or (throw "Unsupported system: ${system}");

          oh-my-pi = pkgs.callPackage ./package.nix {
            inherit version;
            url = info.url;
            nixHash = info.hash;
          };
        in {
          default = oh-my-pi;
          inherit oh-my-pi;
        });

      overlays.default = final: prev:
        let
          sys = final.stdenv.hostPlatform.system;
          platformInfo = platformMap.${sys} or (throw
            "Unsupported system for oh-my-pi overlay: ${sys}");
        in {
          oh-my-pi = final.callPackage ./package.nix {
            inherit version;
            url = platformInfo.url;
            nixHash = platformInfo.hash;
          };
        };

      # The module is only worth shipping if it still evaluates without
      # home-manager in scope: downstream hosts import it through
      # `homeManagerModules.default`, and a bare `lib.evalModules` proves it does
      # not secretly reach for HM's extended lib or any other flake input.
      checks = forAllSystems (
        system:
        let
          pkgs = nixpkgs.legacyPackages.${system};
          evaluated = pkgs.lib.evalModules {
            specialArgs = { inherit pkgs; };
            modules = [
              {
                options.home.packages = pkgs.lib.mkOption {
                  type = pkgs.lib.types.listOf pkgs.lib.types.package;
                  default = [ ];
                };
                options.home.activation = pkgs.lib.mkOption {
                  type = pkgs.lib.types.attrsOf pkgs.lib.types.anything;
                  default = { };
                };
              }
              self.homeManagerModules.default
              {
                programs.omp.enable = true;
                programs.omp.settings.secrets.enabled = "on";
              }
            ];
          };
          # The activation data only names the generated file, so pull the store
          # path out of it to prove the module wires one up at all.
          activation = evaluated.config.home.activation.ompConfig;
          configPath = pkgs.lib.findFirst (token: pkgs.lib.hasSuffix "-omp-config.yml" token) null (
            pkgs.lib.splitString " " activation.data
          );
        in
        {
          module-evaluates =
            assert builtins.elem self.packages.${system}.default evaluated.config.home.packages;
            assert configPath != null;
            assert pkgs.lib.elem "writeBoundary" activation.after;
            # The rendered file is deliberately not read here: that would force
            # `pkgs.formats.yaml` to build for every system, which --all-systems
            # cannot do cross-platform. Quoting of enum-like strings is the
            # generator's contract, asserted by the consuming config's own diff.
            pkgs.runCommand "omp-module-evaluates" { } "touch $out";
        }
      );

      # Same shape as the module upstream's oh-my-pi flake exports, so a host
      # can switch between the two by changing only the input name. `self` is
      # passed rather than imported so the module's package default resolves to
      # this flake's binary instead of a source build.
      homeManagerModules.default = import ./modules/home-manager.nix { inherit self; };
      homeManagerModules.omp = self.homeManagerModules.default;
    };
}