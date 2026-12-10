{
  description = "Nix build of the alesha-pro/Strata fork (Qwen4-35B-A3B on one RTX 3090, sm_86) and a small OCI image to serve it";

  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/nixos-unstable";
    # The fork, pinned. Update with: nix flake update strata-src
    strata-src = {
      url = "github:alesha-pro/Strata/ead3842d1a8f8020e54ddaa24da26d77bce071ca";
      flake = false;
    };
  };

  nixConfig = {
    extra-substituters = ["https://cache.nixos-cuda.org"];
    extra-trusted-public-keys = ["cache.nixos-cuda.org:74DUi4Ye579gUqzH4ziL9IyiJBlDpMRn9MBN8oNan9M="];
  };

  outputs = {
    self,
    nixpkgs,
    strata-src,
  }: let
    system = "x86_64-linux";
    pkgs = import nixpkgs {
      inherit system;
      config = {
        allowUnfree = true;
        cudaSupport = true;
      };
    };
    version = "0-unstable-${builtins.substring 0 8 (strata-src.lastModifiedDate or "19700101")}-${builtins.substring 0 9 strata-src.rev}";
    strata = pkgs.callPackage ./nix/strata.nix {
      src = strata-src;
      inherit version;
      cudaPackages = pkgs.cudaPackages_12_8;
    };
    image = pkgs.callPackage ./nix/image.nix {inherit strata;};
  in {
    packages.${system} = {
      inherit strata image;
      default = strata;
    };
    nixosModules.default = import ./nix/module.nix {inherit self;};
    formatter.${system} = pkgs.alejandra;
  };
}
