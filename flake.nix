{
  description = "geb — typed effectful agent kernel (Lean 4) + runtime (Blood)";

  inputs = {
    lean-flakes.url = "github:yuanw/lean-flakes";
    nixpkgs.follows = "lean-flakes/nixpkgs";
    flake-parts.follows = "lean-flakes/flake-parts";
    blood-nix.url = "github:grisetio/blood-nix";
  };

  outputs = inputs @ { flake-parts, ... }:
    flake-parts.lib.mkFlake { inherit inputs; } {
      systems = [ "aarch64-darwin" "aarch64-linux" "x86_64-linux" ];
      imports = [ inputs.lean-flakes.flakeModule ];

      perSystem = { system, pkgs, ... }:
        let
          bloodPkg = inputs.blood-nix.packages.${system}.blood;
          bloodSkill = inputs.blood-nix.packages.${system}.blood-skill-nix;
          bloodLib = inputs.blood-nix.lib.${system};
        in
        {
          lean = {
            src = ./kernel;
            packageName = "GebKernel";
            mathlib = false;
            repl = false;
            buildArgs = {
              isExecutable = true;
              buildTargets = [ "geb-kernel:exe" ];
              meta.mainProgram = "geb-kernel";
            };
            devShellPackages = [
              bloodPkg
              pkgs.git
            ];
          };

          packages = {
            runtime = bloodLib.buildBloodPackage {
              pname = "geb-runtime";
              version = "0.1.0";
              src = ./runtime;
            };
            blood-skill = bloodSkill;
          };

          devShells.blood = bloodLib.mkDevShell {
            src = ./runtime;
          };
        };
    };

  nixConfig = {
    extra-substituters = [ "https://lean4math.cachix.org" ];
    extra-trusted-public-keys = [ "lean4math.cachix.org-1:lo4ur+c1M7f5i9VqM0YzEdZ1KpzXdlVqmFfrqfxmY5g=" ];
  };
}
