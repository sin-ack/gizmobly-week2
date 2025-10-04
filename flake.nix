{
  description = "Week 2 challenge";

  inputs = {
    nixpkgs.url = "github:nixos/nixpkgs/nixos-unstable";

    zig2nix = {
      url = "github:Cloudef/zig2nix";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    alejandra = {
      url = "github:kamadorueda/alejandra/4.0.0";
      inputs.nixpkgs.follows = "nixpkgs";
    };
  };

  outputs = {
    zig2nix,
    nixpkgs,
    alejandra,
    ...
  }: let
    flake-utils = zig2nix.inputs.flake-utils;
  in (flake-utils.lib.eachDefaultSystem (system: let
    pkgs = nixpkgs.legacyPackages.${system};

    env = zig2nix.outputs.zig-env.${system} {
      zig = zig2nix.outputs.packages.${system}.zig-0_15_1;
    };
  in
    with env.pkgs.lib; rec {
      # Produces clean binaries meant to be ship'd outside of nix
      # nix build .#foreign
      packages.foreign = env.package {
        name = "response";
        src = cleanSource ./.;

        zigBuildFlags = ["-Doptimize=ReleaseFast"];
        zigPreferMusl = true;
      };

      # nix build .
      packages.default = packages.foreign.override (attrs: {
        zigWrapperBins = with env.pkgs; [];
        zigWrapperLibs = attrs.buildInputs or [];
      });

      # For bundling with nix bundle for running outside of nix
      # example: https://github.com/ralismark/nix-appimage
      apps.bundle = {
        type = "app";
        program = "${packages.foreign}/bin/response";
      };

      # nix run .
      apps.default = env.app [] "zig build run -Doptimize=ReleaseFast -- \"$@\"";

      # nix run .#build
      apps.build = env.app [] "zig build -Doptimize=ReleaseFast \"$@\"";

      # nix run .#zig2nix
      apps.zig2nix = env.app [] "zig2nix \"$@\"";

      # nix run .#format
      apps.format =
        env.app [
          alejandra.defaultPackage.${system}
        ] ''
          alejandra ./flake.nix
          zig fmt .
        '';

      # nix develop
      devShells.default = env.mkShell {
        # Packages required for compiling, linking and running
        # Libraries added here will be automatically added to the LD_LIBRARY_PATH and PKG_CONFIG_PATH
        nativeBuildInputs =
          []
          ++ packages.default.nativeBuildInputs
          ++ packages.default.buildInputs
          ++ packages.default.zigWrapperBins
          ++ packages.default.zigWrapperLibs;
      };

      checks.nix-format =
        pkgs.runCommand "nix-format" {
          nativeBuildInputs = [
            alejandra.defaultPackage.${system}
          ];
        } ''
          mkdir -p $out
          ${pkgs.lib.getExe alejandra.defaultPackage.${system}} --check ${./flake.nix}
        '';
      checks.zig-format =
        pkgs.runCommand "zig-format" {
          nativeBuildInputs = [
            env.zig
          ];
        } ''
          mkdir -p $out
          ${pkgs.lib.getExe env.zig} fmt --check .
        '';
    }));
}
