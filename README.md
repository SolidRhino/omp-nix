# omp-nix

Nix flake for [Oh My Pi](https://github.com/can1357/oh-my-pi) — a coding agent with the IDE wired in.

Automatically tracks the latest release, polling upstream every two hours via CI.

## Usage

### Run directly

```bash
nix run github:SolidRhino/omp-nix
```

### Install into a profile

```bash
nix profile install github:SolidRhino/omp-nix
```

### Add to your own flake

```nix
{
  inputs.omp-nix.url = "github:SolidRhino/omp-nix";

  outputs = { nixpkgs, omp-nix, ... }@inputs: {
    # Use inputs.omp-nix.packages.${system}.default
  };
}
```

### Use as an overlay

```nix
{
  inputs.omp-nix.url = "github:SolidRhino/omp-nix";

  outputs = { nixpkgs, omp-nix, ... }@inputs: let
    pkgs = import nixpkgs {
      system = "x86_64-linux";
      overlays = [ omp-nix.overlays.default ];
    };
  in {
    # pkgs.oh-my-pi is now available
  };
}
```

### NixOS module

```nix
{
  inputs.omp-nix.url = "github:SolidRhino/omp-nix";

  outputs = { nixpkgs, omp-nix, ... }@inputs: {
    nixosConfigurations.host = nixpkgs.lib.nixosSystem {
      modules = [
        omp-nix.nixosModules.default
        { programs.omp.enable = true; }
      ];
    };
  };
}
```

`programs.omp.package` overrides the binary; it defaults to this flake's prebuilt one.

### Home Manager module

```nix
# flake.nix
{
  inputs.omp-nix.url = "github:SolidRhino/omp-nix";

  outputs = { nixpkgs, home-manager, omp-nix, ... }@inputs: {
    homeConfigurations.me = home-manager.lib.homeManagerConfiguration {
      pkgs = nixpkgs.legacyPackages.x86_64-linux;
      extraSpecialArgs = { inherit inputs; };
      modules = [
        omp-nix.homeManagerModules.default
        {
          programs.omp = {
            enable = true;
            # Written to ~/.omp/agent/config.yml on every activation, as a
            # writable copy (omp locks and rewrites that file at runtime).
            settings.startup.quiet = true;
          };
        }
      ];
    };
  };
}
```

Importing the module from a separate file instead requires `inputs` in scope, i.e. the flake
passing `extraSpecialArgs = { inherit inputs; }` (or `specialArgs`) to the module system:

```nix
# home.nix
{ inputs, ... }:
{
  imports = [ inputs.omp-nix.homeManagerModules.default ];
  programs.omp.enable = true;
}
```

Both modules export the same `programs.omp` options as upstream's flake, so you can switch between
`omp-nix` and `can1357/oh-my-pi` by changing only the input. Never import both at once: the
duplicate option definitions are an evaluation error.

## Supported platforms

| Platform | Arch |
|----------|------|
| Linux    | x86_64, aarch64 |
| macOS    | x86_64, aarch64 |

## Auto-updates

A GitHub Actions workflow runs every two hours (and on manual trigger) to check for new releases. When a new version is found, it:

1. Fetches the latest release assets (skipping the run if upstream has not uploaded them yet)
2. Computes Nix hashes for each platform
3. Updates `versions.json`
4. Builds and smoke-tests both Linux platforms before anything is pushed (`omp --version` must report the new version, then `omp --smoke-test`)
5. Commits the update and creates a GitHub Release
6. Builds and smoke-tests both macOS platforms afterwards, as a separate non-blocking check — hosted macOS runners are not a release gate because they intermittently never get acquired

Every push and pull request also builds the pinned version (macOS arm64 excepted while its runners
are unreliable), in a workflow of its own so a slow macOS leg cannot delay a scheduled release. A
scheduled job recreates the GitHub Release if a run pushed `versions.json` but failed before
publishing it, and a macOS capacity shortfall on a release run is retried by re-running only the
jobs that never got a runner.

## Manual update

```bash
./scripts/update.sh
```