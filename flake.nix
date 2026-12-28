{
  description = "My personal NixOS configuration for host, VMs, and WSL2";

  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/nixos-unstable";
    nixos-wsl.url = "github:nix-community/NixOS-WSL/main";
    flake-utils.url = "github:numtide/flake-utils";
    tanka-maze = {
      url = "github:0x42697262/tanka-maze/main";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    boxhead2play = {
      url = "github:0x42697262/boxhead2play-multiplayer/main";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    akon-money = {
      url = "github:0x42697262/akon-money";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    nix-cachyos-kernel.url = "github:xddxdd/nix-cachyos-kernel/release";
    lanzaboote = {
      url = "github:nix-community/lanzaboote/v1.2.0";
      inputs.nixpkgs.follows = "nixpkgs";
    };
  };

  outputs =
    {
      self,
      nixpkgs,
      nixos-wsl,
      flake-utils,
      ...
    }@inputs:
    let
      mkHost =
        {
          system,
          modules ? [ ],
        }:
        nixpkgs.lib.nixosSystem {
          inherit system;
          specialArgs = { inherit self inputs; };
          modules = [
            ./modules/common
            ./modules/profiles
          ]
          ++ modules;
        };
    in
    flake-utils.lib.eachDefaultSystem (
      system:
      let
        pkgs = import nixpkgs {
          inherit system;
          config.allowUnfree = true;
        };
      in
      {
        formatter = pkgs.nixpkgs-fmt;
      }
    )
    // {
      nixosConfigurations = {
        wsl2-tgt = mkHost {
          system = "x86_64-linux";
          modules = [
            nixos-wsl.nixosModules.default
            ./hosts/wsl2-tgt
          ];
        };

        wsl-work-ct = mkHost {
          system = "x86_64-linux";
          modules = [
            nixos-wsl.nixosModules.default
            ./hosts/wsl-work-ct
          ];
        };

        # AWS EC2

        ct-home = mkHost {
          system = "aarch64-linux";
          modules = [ ./hosts/ct-home ];
        };

        ec2-game-server = mkHost {
          system = "aarch64-linux";
          modules = [ ./hosts/ec2-game-server ];
        };

        ec2-vpn = mkHost {
          system = "aarch64-linux";
          modules = [ ./hosts/ec2-vpn ];
        };

        hostpc = mkHost {
          system = "x86_64-linux";
          modules = [ ./hosts/hostpc ];
        };

        vm1 = mkHost {
          system = "x86_64-linux";
          modules = [ ./hosts/vm1 ];
        };

        # Incus

        gitlab-runner = mkHost {
          system = "x86_64-linux";
          modules = [ ./hosts/gitlab-runner ];
        };

        owasp = mkHost {
          system = "x86_64-linux";
          modules = [ ./hosts/owasp ];
        };

        work-ct-laptop = mkHost {
          system = "x86_64-linux";
          modules = [ ./hosts/work-ct-laptop ];
        };

        work-ct-e14-gen6 = mkHost {
          system = "x86_64-linux";
          modules = [ ./hosts/work-ct-e14-gen6 ];
        };

        redmi = mkHost {
          system = "aarch64-linux";
          modules = [ ./hosts/redmi ];
        };

        # work-ct = mkHost {
        #   system = "x86_64-linux";
        #   modules = [ ./hosts/work-ct ];
        # };
      };
    };
}
