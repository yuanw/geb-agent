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

      perSystem = { config, system, pkgs, ... }:
        let
          bloodPkg = inputs.blood-nix.packages.${system}.blood;
          bloodSkill = inputs.blood-nix.packages.${system}.blood-skill-nix;
          bloodLib = inputs.blood-nix.lib.${system};
          runtimePkg = bloodLib.buildBloodPackage {
            pname = "geb-runtime";
            version = "0.1.0";
            src = ./runtime;
          };
          elispPkg = pkgs.runCommand "geb-org-0.1.0" { } ''
            mkdir -p "$out/share/emacs/site-lisp"
            cp ${./emacs/geb-org.el} "$out/share/emacs/site-lisp/geb-org.el"
          '';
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
            runtime = runtimePkg;
            geb-org = elispPkg;
            geb = pkgs.symlinkJoin {
              name = "geb-0.1.0";
              paths = [
                config.packages.default
                runtimePkg
                elispPkg
              ];
              meta.mainProgram = "geb-runtime";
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
