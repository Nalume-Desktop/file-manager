{
  pkg-config,
  zig,
  zls,
  mkShell,
  lldb,
  libglvnd,
  libxkbcommon,
  wayland,
  fontconfig,
  freetype,
  libpng,
  wayland-scanner,
  systemd,
  dbus,
  zon2nix,
  perf,
  glibc,
  makeFontsConf,
  noto-fonts-cjk-sans,
  writeShellScriptBin,
  ...
}: let
  # zig 不支持 -mfpmath=sse 选项
  custom-pkg-config = writeShellScriptBin "pkg-config" ''
    set -o pipefail
    if [ -z "''${PKG_CONFIG:-}" ]; then
      unset PKG_CONFIG
    fi
    exec ${pkg-config}/bin/pkg-config "$@" | sed 's/-mfpmath=sse//g'
  '';
  wrap-zig = writeShellScriptBin "zig" ''
    if [ "$#" -eq 0 ]; then
      exec ${zig}/bin/zig
    fi

    cmd="$1"
    shift

    case "$cmd" in
      build|build-exe|build-lib|build-obj|test|run|translate-c)
        exec ${zig}/bin/zig "$cmd" --color on "$@" \
          2> >(sed '/failed command:/d' >&2)
        ;;
      *)
        exec ${zig}/bin/zig "$cmd" "$@" \
          2> >(sed '/failed command:/d' >&2)
        ;;
    esac
  '';
in
  mkShell {
    buildInputs = [
      custom-pkg-config
      pkg-config
      wrap-zig
      zig
      zls
      lldb
      systemd
      dbus
      wayland
      libxkbcommon
      libpng
      glibc
      fontconfig
      freetype
      noto-fonts-cjk-sans
      libglvnd
      wayland-scanner
      perf
      zon2nix
    ];
    shellHook = ''
      export FONTCONFIG_FILE="${makeFontsConf {fontDirectories = [noto-fonts-cjk-sans];}}"
      export PKG_CONFIG="${custom-pkg-config}/bin/pkg-config"
    '';
  }
