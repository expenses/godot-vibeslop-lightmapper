{
  inputs.nixpkgs.url = "github:NixOS/nixpkgs/nixos-unstable";
  inputs.flake-utils.url = "github:numtide/flake-utils";

  outputs = {
    self,
    nixpkgs,
    flake-utils,
  }:
    flake-utils.lib.eachDefaultSystem (system: let
      pkgs = import nixpkgs {inherit system;};
      godot-cpp = pkgs.fetchFromGitHub {
        owner = "godotengine";
        repo = "godot-cpp";
        rev = "7d69bf214ce5f4bd2a75ce9047f606bdd536e679";
        hash = "sha256-kVP7PH40b2JgTO21CkLoEijFO8kUjO3HeUiAbaqOf3g=";
      };
      lightmap = pkgs.stdenv.mkDerivation {
        pname = "godot-lightmap";
        version = "0.1.0";
        src = pkgs.lib.fileset.toSource {
          root = ./.;
          fileset = pkgs.lib.fileset.unions [./SConstruct ./profile.json ./src];
        };
        nativeBuildInputs = [pkgs.scons];
        dontConfigure = true;
        preBuild = ''
          mkdir -p build/godot-cpp addons/lightmap/bin
          cp -r --no-preserve=mode ${godot-cpp}/. build/godot-cpp/
        '';
      };
    in {
      packages.default = lightmap;
      packages.lightmap = lightmap;
      devShells.default = pkgs.mkShell {
        packages = with pkgs; [tev godot_4 just uv python312 llvmPackages_19.libllvm.lib lightmap];
        DRJIT_LIBLLVM_PATH = "${pkgs.llvmPackages_19.libllvm.lib}/lib/libLLVM.so";
        shellHook = ''
          if [ -f SConstruct ] && [ -d addons/lightmap ]; then
            mkdir -p addons/lightmap/bin
            ln -sfn ${lightmap}/lib/liblightmap.so addons/lightmap/bin/liblightmap.so
          fi
        '';
      };
    });
}
