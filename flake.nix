{
  description = "Oh My Pi - a coding agent with the IDE wired in";

  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/nixos-unstable";
    # Recent unstable has dropped Intel Darwin. Keep that platform on the
    # last deliberately supported base without pinning modern systems to it.
    nixpkgs-intel.url = "github:NixOS/nixpkgs/d233902339c02a9c334e7e593de68855ad26c4cb";
  };

  outputs = { self, nixpkgs, nixpkgs-intel }:
    let
      supportedSystems =
        [ "x86_64-linux" "aarch64-linux" "x86_64-darwin" "aarch64-darwin" ];

      forAllSystems = nixpkgs.lib.genAttrs supportedSystems;

      pkgsFor = system:
        (if system == "x86_64-darwin" then nixpkgs-intel else nixpkgs).legacyPackages.${system};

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
          pkgs = pkgsFor system;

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

      # The modules are only worth shipping if they still evaluate without
      # home-manager in scope: downstream hosts import them through
      # `homeManagerModules.default` / `nixosModules.default`, and a bare
      # `lib.evalModules` proves they do not secretly reach for HM's extended
      # lib, NixOS's module tree, or any other flake input.
      checks = forAllSystems (
        system:
        let
          pkgs = pkgsFor system;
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

          nixosEvaluated = pkgs.lib.evalModules {
            specialArgs = { inherit pkgs; };
            modules = [
              {
                options.environment.systemPackages = pkgs.lib.mkOption {
                  type = pkgs.lib.types.listOf pkgs.lib.types.package;
                  default = [ ];
                };
              }
              self.nixosModules.default
              { programs.omp.enable = true; }
            ];
          };
        in
        {
          module-evaluates =
            assert builtins.elem self.packages.${system}.default evaluated.config.home.packages;
            assert configPath != null;
            assert pkgs.lib.elem "writeBoundary" activation.after;
            assert builtins.elem self.packages.${system}.default
              nixosEvaluated.config.environment.systemPackages;
            pkgs.runCommand "omp-module-evaluates" { } "touch $out";

          # Exercise the actual activation data in an isolated HOME, not in
          # anyone's real configuration. The native build verifies rendering,
          # YAML typing and file permissions without forcing IFD on evaluation.
          module-config = pkgs.runCommand "omp-module-config" {
            nativeBuildInputs = [ (pkgs.python3.withPackages (ps: [ ps.pyyaml ])) ];
          } ''
            export HOME="$TMPDIR/test-home"
            mkdir -p "$HOME"
            run() { "$@"; }
            ${activation.data}
            python - <<'PYTHON'
            import pathlib, stat, os, yaml
            path = pathlib.Path(os.environ["HOME"]) / ".omp/agent/config.yml"
            assert not path.is_symlink() and path.is_file()
            assert stat.S_IMODE(path.stat().st_mode) == 0o600
            assert yaml.safe_load(path.read_text())["secrets"]["enabled"] == "on"
            path.write_text("updated: true\n")
            PYTHON
            touch "$out"
          '';
        }
      );

      # Same shape as the module upstream's oh-my-pi flake exports, so a host
      # can switch between the two by changing only the input name. `self` is
      # passed rather than imported so the module's package default resolves to
      # this flake's binary instead of a source build.
      homeManagerModules.default = import ./modules/home-manager.nix { inherit self; };
      homeManagerModules.omp = self.homeManagerModules.default;

      # Same shape as upstream's. Never import this and an upstream omp module
      # into one configuration: both define `programs.omp`, and the collision is
      # a hard evaluation error.
      nixosModules.default = import ./modules/nixos.nix { inherit self; };
      nixosModules.omp = self.nixosModules.default;
    };
}