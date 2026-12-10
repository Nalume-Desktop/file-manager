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
  sqlite,
  wayland-scanner,
  d-spy,
  systemd,
  dbus,
  curl,
  ddcutil,
  libpulseaudio,
  libinput,
  zon2nix,
  perf,
  glibc,
  makeFontsConf,
  noto-fonts-cjk-sans,
  polkit,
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
      systemd # 提供 libudev
      dbus
      curl
      wayland
      libxkbcommon
      libpulseaudio
      libinput
      libpng
      sqlite
      glibc
      fontconfig
      freetype
      noto-fonts-cjk-sans

      libglvnd
      wayland-scanner
      d-spy
      perf
      zon2nix
    ];
    shellHook = ''
      # Resolve the checkout even when nix develop is entered from a subdirectory.
      zushell_root="$PWD"
      while [ "$zushell_root" != / ]; do
        if [ -f "$zushell_root/packaging/nalume-settings.desktop" ] && [ -f "$zushell_root/build.zig" ]; then
          export PATH="$zushell_root/zig-out/bin:$PATH"
          break
        fi
        zushell_root="$(dirname "$zushell_root")"
      done
      unset zushell_root
      export LD_LIBRARY_PATH="${ddcutil}/lib''${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}"
      export POLKIT_AGENT_HELPER_PATH="$(strings ${polkit.out}/lib/libpolkit-agent-1.so | grep "polkit-agent-helper-1")"
      export FONTCONFIG_FILE="${makeFontsConf {fontDirectories = [noto-fonts-cjk-sans];}}"
      export PKG_CONFIG="${custom-pkg-config}/bin/pkg-config"
    '';
  }
