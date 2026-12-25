# omp-nix

Nix flake for [Oh My Pi](https://github.com/can1357/oh-my-pi) — a coding agent with the IDE wired in.

Automatically tracks the latest **published stable release**, polling upstream every two hours via CI.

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

Linux and Apple Silicon use the modern locked `nixpkgs` input. Intel macOS uses
an independent, explicitly pinned `nixpkgs-intel` revision because current
unstable no longer evaluates that platform. Downstream flakes can keep
`inputs.omp-nix.inputs.nixpkgs.follows = "nixpkgs";` without changing the Intel
compatibility pin. An Intel host using the overlay still needs its own
Intel-compatible `pkgs`.

## Auto-updates

A GitHub Actions workflow runs every two hours (and on manual trigger) to check for new releases. When a new version is found, it:

1. Selects the latest published stable release (skips incomplete asset sets).
2. Validates all four asset URLs and SHA-256 digests from GitHub; older assets without a digest are prefetched. Nix verifies the pinned digests when fetching the binaries.
3. Atomically updates `versions.json`.
4. Builds and tests both Linux systems before pushing: Nix module checks, exact `omp --version`, and `omp --smoke-test`.
5. Pushes the exact tested tree and creates a GitHub Release; a concurrent change on main rejects the push rather than rebasing an untested tree.
6. Builds and tests both macOS systems afterwards, as a separate non-blocking check of the exact published commit. Hosted macOS runner capacity is not a release gate.

Capacity-only cancellations with positive GitHub runner-acquisition annotations
are retried up to three times (four attempts total). A later successful
release poll without a new version can recover a previously unverified
published release, but skips tests already in progress, successful tests,
actual failures, and manual cancellations. It uses a recorded target SHA,
never a guessed main tip. A scheduled job also recreates a missing GitHub
Release for a version already pushed on main.

Every human push and pull request builds all four supported platforms independently
of the release pipeline. CI builds the Nix module checks, including rendering
and writing the Home Manager YAML to an isolated temporary home, and tests the
release updater and capacity recovery logic. The Apple Silicon PR check is a
canary; existing automatic Dependabot patch/minor merges retain their three
required verification contexts, but veto a completed real Apple Silicon failure.

## Manual update

The updater needs Bash, `curl`, `jq` and Nix (including `nix-prefetch-url` for
older assets). It works with the system Bash on macOS as well.

```bash
bash scripts/update.sh
nix flake check --all-systems --no-build --no-update-lock-file
nix flake check --no-update-lock-file
nix build .#oh-my-pi
./result/bin/omp --version
./result/bin/omp --smoke-test
python3 -B -m unittest discover -s tests -p 'test_*.py'
```