{
  description = "Workstations - desktop and Darwin machines (nixpkgs master)";

  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/nixpkgs-unstable";

    home-manager = {
      url = "github:nix-community/home-manager";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    darwin = {
      url = "github:nix-darwin/nix-darwin";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    sops-nix = {
      url = "github:Mic92/sops-nix";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    agenix = {
      # 現行 agenix の input は nixpkgs のみ (darwin / home-manager / systems は上流で削除済み)。
      # 存在しない input に follows を書くと "override for a non-existent input" 警告になる。
      url = "github:ryantm/agenix";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    emacs-overlay = {
      url = "github:nix-community/emacs-overlay";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    my-secrets = {
      url = "git+ssh://git@github.com/narinari/nix-secrets?ref=main";
      inputs = {
        nixpkgs.follows = "nixpkgs";
        agenix.follows = "agenix";
      };
    };

    nixpkgs-firefox-darwin = {
      url = "github:bandithedoge/nixpkgs-firefox-darwin";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    firefox-addons = {
      url = "gitlab:rycee/nur-expressions?dir=pkgs/firefox-addons";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    codex-cli-nix = {
      url = "github:sadjow/codex-cli-nix";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    # tarball download (github: type) は repo サイズ (~173MB) で truncate するため
    # git+https を使用して shallow clone を許可する
    hermes-agent = {
      url = "git+https://github.com/NousResearch/hermes-agent?ref=refs/tags/v1.0.8&submodules=1";
      inputs = {
        # nixpkgs は follows しない (上流が lock した nixpkgs でビルドする)。
        # 上流の nix/pm-packages.nix は `patchelf` に 0.19.2 用のパッチを当てるが、
        # こちらの nixpkgs (2026-12 以降) では `patchelf` が 0.15.2 に戻っておりパッチが
        # 当たらずビルドできない。上流が検証した組み合わせに任せる。hermes 用に
        # nixpkgs 由来の依存が store に二重に入る点は許容する。
        # 上流 v2026.8.31 が nix/checks.nix 専用に home-manager input を追加したため、
        # follows を付けて二重の home-manager / nixpkgs が lock に入るのを防ぐ。
        home-manager.follows = "home-manager";
      };
    };
  };

  outputs =
    {
      self,
      nixpkgs,
      darwin,
      home-manager,
      ...
    }@inputs:

    let
      inherit (self) outputs;
      lib = nixpkgs.lib // home-manager.lib;
      pkgsFor =
        system:
        import nixpkgs {
          inherit system;
          config.allowUnfree = true;
        };
      systems = [
        "x86_64-linux"
        "aarch64-darwin"
      ];
      forEachSystem = f: nixpkgs.lib.genAttrs systems (sys: f (pkgsFor sys));
    in
    {
      overlays = import ../overlays { inherit inputs outputs; };

      packages = forEachSystem (pkgs: import ../pkgs { inherit pkgs; });

      nixosConfigurations = {
        khali = nixpkgs.lib.nixosSystem {
          specialArgs = {
            inherit inputs outputs;
            baseHostname = "khali";
          };
          system = "x86_64-linux";
          modules = [
            ../hosts/khali
            inputs.agenix.nixosModules.default
          ];
        };
      };

      darwinConfigurations = {
        hail-mary = darwin.lib.darwinSystem {
          system = "aarch64-darwin";
          modules = [ ../hosts/hail-mary ];
          specialArgs = {
            inherit inputs outputs;
            baseHostname = "hail-mary";
          };
        };
      };

      homeConfigurations = {
        "narinari@khali" = lib.homeManagerConfiguration {
          modules = [
            ../home-manager/narinari/khali.nix
            inputs.sops-nix.homeManagerModule
            inputs.agenix.homeManagerModules.default
          ];
          pkgs = pkgsFor "x86_64-linux";
          extraSpecialArgs = { inherit inputs outputs; };
        };
      };
    };
}
