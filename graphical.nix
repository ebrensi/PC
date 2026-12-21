{
  config,
  lib,
  pkgs,
  ...
}: let
  user = "efrem";

  # Failure tracking for rcloneMount. ExecStopPost runs after every stop; on
  #  failure it bumps a per-unit counter and, once a streak reaches the
  #  threshold, posts one persistent desktop notification (e.g. an expired
  #  OAuth token, which otherwise fails silently forever). A successful start
  #  clears the counter, so each new failure streak notifies once.
  rcloneMountFailed = remote: label:
    pkgs.writeShellScript "rclone-mount-failed" ''
      [ "$SERVICE_RESULT" = success ] && exit 0
      state="$XDG_RUNTIME_DIR/rclone-mount-failures-${remote}"
      n=$(( $(${pkgs.coreutils}/bin/cat "$state" 2>/dev/null || echo 0) + 1 ))
      echo "$n" > "$state"
      [ "$n" -eq 5 ] || exit 0
      err=$(${pkgs.systemd}/bin/journalctl --user -u "${remote}-mount.service" \
        -n 50 -o cat 2>/dev/null | ${pkgs.gnugrep}/bin/grep -E 'ERROR|CRITICAL' | ${pkgs.coreutils}/bin/tail -1 | ${pkgs.coreutils}/bin/cut -c1-300)
      ${pkgs.libnotify}/bin/notify-send --app-name=rclone --urgency=critical \
        "${label} mount is failing" \
        "''${err:-rclone mount keeps exiting.}

      If the token expired: rclone config reconnect ${remote}:
      Then: systemctl --user restart ${remote}-mount"
      exit 0
    '';

  # User service that mounts rclone remote `remote:` at ~/`dir`.
  rcloneMount = remote: dir: label: {
    description = "Mount ${label} via rclone";
    wantedBy = ["default.target"];
    after = ["network-online.target"];
    unitConfig.ConditionPathExists = "%h/.config/rclone/rclone.conf";
    serviceConfig = {
      Type = "notify";
      ExecStartPre = "${pkgs.coreutils}/bin/mkdir -p %h/Mounts/${dir}";
      ExecStart = ''
        ${pkgs.rclone}/bin/rclone mount ${remote}: %h/Mounts/${dir} \
          --vfs-cache-mode full --vfs-cache-max-size 10G \
          --dir-cache-time 1h --poll-interval 1m
      '';
      ExecStartPost = "${pkgs.coreutils}/bin/rm -f %t/rclone-mount-failures-${remote}";
      ExecStop = "/run/wrappers/bin/fusermount3 -u %h/Mounts/${dir}";
      ExecStopPost = rcloneMountFailed remote label;
      # Exponential backoff 10s -> 15min, so a permanent failure (expired
      #  token) doesn't restart ~8000 times/day, but a network blip still
      #  recovers on its own.
      Restart = "on-failure";
      RestartSec = "10s";
      RestartSteps = 10;
      RestartMaxDelaySec = "15min";
      Environment = "PATH=/run/wrappers/bin"; # rclone needs the setuid fusermount3
    };
  };
in {
  # Let Chrome discover DIAL cast targets (e.g. the tv box, Rokus). It
  #  multicasts an SSDP M-SEARCH and devices answer by unicast from their own
  #  address, which conntrack can't relate to the multicast query, so the
  #  firewall would drop every reply.
  networking.firewall.extraCommands = ''
    iptables -A nixos-fw -p udp --sport 1900 --dport 32768:60999 \
      -s 10.0.0.0/8,172.16.0.0/12,192.168.0.0/16 -j nixos-fw-accept
  '';

  environment.systemPackages = with pkgs; [
    (google-chrome.override {
      commandLineArgs = lib.concatStringsSep " " [
        "--enable-features=VaapiVideoDecoder,VaapiVideoEncoder,VaapiVideoDecodeLinuxGL"
        "--disable-features=UseChromeOSDirectVideoDecoder"
        "--enable-gpu-rasterization"
        "--enable-zero-copy"
      ];
    })
    satty
    alacritty
    rclone # cloud storage mounts, see rcloneMount
    libnotify # notify-send; foot uses it for bell notifications

    # AI coding tools
    claude-code
    claude-monitor
    opencode

    # Media
    v4l-utils
    mpvpaper # video wallpaper
    yt-dlp # Youtube downloader
    waytrogen # wallpaper manager
    mpv-unwrapped
    wlr-randr
    # libreoffice-stable

    # Photo/image editing
    imagemagick
    photoflare
    image-roll
    pinta

    # Video
    ffmpeg
    pwneye

    wl-clipboard
    gst_all_1.gstreamer
    gst_all_1.gst-plugins-base
  ];

  programs = {
    fuse.userAllowOther = true; # optional; only needed for --allow-other

    foot = {
      enable = true;
      settings = {
        # Claude Code rings BEL when it finishes or needs permission (see
        # preferredNotifChannel in ~/.claude/settings.json). foot is not one of
        # the terminals Claude Code sends a native desktop notification to, so
        # turn the bell into one here. foot only does this while the window is
        # unfocused, which is exactly when it is wanted.
        bell = {
          notify = "yes";
          urgent = "yes";
        };
        # foot-server runs as a systemd user unit with a minimal PATH, so refer
        # to notify-send by store path instead of relying on a PATH lookup.
        desktop-notifications = {
          command = "${pkgs.libnotify}/bin/notify-send --app-name=foot --urgency=\${urgency} -- \${title} \${body}";
        };
        main = {
          initial-color-theme = "dark";
          font = "Noto Sans Mono:size=12";
        };
        colors-dark = {
          alpha = 0.7;
        };
        csd = {
          preferred = "none";
        };
      };
    };

    firefox = {
      enable = true;
      preferences = {
        # Hardware video acceleration via VA-API
        "media.ffmpeg.vaapi.enabled" = true;
        "media.hardware-video-decoding.force-enabled" = true;
        "gfx.webrender.all" = true;
      };
    };

    xwayland.enable = true;

    vscode = {
      enable = true;
      # No gnome-keyring on COSMIC; use plaintext storage to suppress the popup
      package = pkgs.vscodium.override {
        commandLineArgs = lib.concatStringsSep " " [
          "--password-store=basic"
          "--enable-features=VaapiVideoDecoder,VaapiVideoEncoder,VaapiVideoDecodeLinuxGL"
          "--enable-gpu-rasterization"
          "--enable-zero-copy"
          "--ozone-platform=wayland"
        ];
      };
      extensions = with pkgs.vscode-extensions; let
        custom = pkgs.callPackage ./vscode-custom-extensions.nix {};
      in [
        # git
        eamodio.gitlens

        # Nix
        jnoortheen.nix-ide
        bbenoist.nix
        jeff-hykin.better-nix-syntax

        # Python
        ms-toolsai.jupyter
        ms-python.python
        ms-python.vscode-pylance
        ms-python.pylint
        ms-python.mypy-type-checker
        ms-python.isort
        ms-python.debugpy
        ms-python.black-formatter
        charliermarsh.ruff

        # Go
        golang.go

        tamasfe.even-better-toml
        ms-azuretools.vscode-containers
        ms-vscode.makefile-tools

        # Color Themes
        teabyii.ayu
        nonylene.dark-molokai-theme
        dracula-theme.theme-dracula
        hiukky.flate
        emroussel.atomize-atom-one-dark-theme
        nur.just-black
        johnpapa.winteriscoming
        silofy.hackthebox
        naumovs.theme-oceanicnext
        dhedgecock.radical-vscode
        custom.ahmadawais.shades-of-purple
        custom.liviuschera.noctis
        custom.wesbos.theme-cobalt2

        # Utilities
        redhat.vscode-yaml
        yzane.markdown-pdf
        wakatime.vscode-wakatime
        waderyan.gitblame
        timonwong.shellcheck
        mechatroner.rainbow-csv
        kamadorueda.alejandra
        jgclark.vscode-todo-highlight
        irongeek.vscode-env
        esbenp.prettier-vscode
        davidanson.vscode-markdownlint
        codezombiech.gitignore
        wmaurer.change-case
        custom.ktnrg45.vscode-cython
        oderwat.indent-rainbow
      ];
    };
  };

  systemd = {
    # Cloud storage mounts. Each remote must first be created per-machine with
    #  `rclone config` (the OAuth token lives in ~/.config/rclone/rclone.conf).
    user.services.gdrive-mount = rcloneMount "gdrive" "GoogleDrive" "Google Drive";
    user.services.dropbox-mount = rcloneMount "dropbox" "Dropbox" "Dropbox";

    tmpfiles.rules = let
      HOME = "/home/${user}";
      mpvConfig = pkgs.writeText "mpv.conf" ''
        hwdec=auto-safe
      '';
      alacrittyConfig = (pkgs.formats.toml {}).generate "alacritty.toml" {
        general.live_config_reload = true;
        env.term = "xterm-256";
        window.decorations = "None";
        window.dynamic_padding = true;
      };
    in [
      "d  ${HOME}/.config/mpv          755 ${user} users -"
      "L+ ${HOME}/.config/mpv/mpv.conf 644 ${user} users - ${mpvConfig}"
      "d  ${HOME}/.config/alacritty               755 ${user} users -"
      "L+ ${HOME}/.config/alacritty/alacritty.toml 644 ${user} users - ${alacrittyConfig}"
    ];

    # Network printers are added by this retrying service rather than by
    # hardware.printers.ensurePrinters: nixpkgs now runs ensurePrinters as
    # cups.service's postStart under `set -e`, and lpadmin with model=everywhere
    # must contact the printer, so an unreachable printer (off, suspended, away
    # from the office, or wifi not up yet at boot) stops CUPS itself from
    # starting. This script leaves existing queues alone, skips printers it
    # can't reach, and treats failures as warnings; a timer retries until the
    # printer is online.
    services.ensure-printers.script = ''
      configure_printer() {
        local name="$1" uri="$2" model="$3" desc="$4" loc="$5"
        if ${pkgs.cups}/bin/lpstat -v "$name" 2>/dev/null | ${pkgs.gnugrep}/bin/grep -qF "$uri"; then
          return 0
        fi
        local hostport="''${uri#ipp://}"
        hostport="''${hostport%%/*}"
        if ! ${pkgs.coreutils}/bin/timeout 5 ${pkgs.bash}/bin/bash -c "</dev/tcp/''${hostport%:*}/''${hostport##*:}" 2>/dev/null; then
          echo "ensure-printers: $name unreachable, will retry via timer"
          return 0
        fi
        ${pkgs.cups}/bin/lpadmin -p "$name" -E -v "$uri" -m "$model" -D "$desc" -L "$loc" \
          || echo "ensure-printers: $name setup failed, will retry via timer"
      }
      configure_printer Brother_DCP_Direct ipp://192.168.1.24:631/ipp/print everywhere \
        "Brother DCP-L2550DW (direct)" Office
      configure_printer Canon_MF750C_Direct ipp://192.168.1.59:631/ipp/print everywhere \
        "Canon MF750C (direct)" Office
    '';

    services.ensure-printers = {
      description = "Add network printer queues to CUPS";
      wants = ["network-online.target"];
      after = ["network-online.target" "cups.service"];
      requires = ["cups.service"];
      # Not RemainAfterExit, so the timer below can start it again.
      serviceConfig.Type = "oneshot";
    };

    # Retry every 5 minutes so queues get configured when printers come back online.
    timers.ensure-printers = {
      wantedBy = ["timers.target"];
      timerConfig = {
        OnBootSec = "2min";
        OnUnitActiveSec = "5min";
      };
    };

    # Enable foot-server for user session with correct target
    user.services.foot-server = {
      description = "Foot terminal server";
      wantedBy = ["cosmic-session.target"];
      after = ["cosmic-session.target"];
      partOf = ["cosmic-session.target"];
      serviceConfig = {
        Type = "simple";
        ExecStart = "${pkgs.foot}/bin/foot --server";
        Restart = "always";
        RestartSec = "1s";
      };
    };

    # The AppImage's launcher shim unsets all GST_PLUGIN_* vars, and nixpkgs'
    # gstreamer only searches its own store dir, so WebKit finds no plugins
    # (blank window). GStreamer also scans ~/.local/share/gstreamer-1.0/plugins
    # by default, so point that at a merged plugin dir.
    user.tmpfiles.users.${user}.rules = let
      gstPlugins = pkgs.symlinkJoin {
        name = "gst-plugins-merged";
        paths = with pkgs.gst_all_1; [gst-plugins-base gst-plugins-good];
      };
    in [
      "d %h/.local/share/gstreamer-1.0 0755 - - -"
      "L+ %h/.local/share/gstreamer-1.0/plugins - - - - ${gstPlugins}/lib/gstreamer-1.0"
    ];
  };

  services.printing = {
    # see https://wiki.nixos.org/wiki/Printing
    enable = true;
    cups-pdf.enable = true;
    browsing = true;
    drivers = [
      pkgs.cups-filters
      pkgs.cups-browsed
      pkgs.hplip # PPD for the USB HP Color LaserJet 4700
    ];
  };

  services.kmscon = {
    # This gives us a nicer tty with mouse control
    enable = true;
    useXkbConfig = true; # reuse services.xserver.xkb layout
    config = {
      hwaccel = true; # optional; drop it if rendering glitches
    };
    extraOptions = "--term xterm-256color";
  };

  # cups-browsed's auto-discovered "implicitclass" queues for the office
  # printers fail to resolve a destination ("No suitable destination host
  # found by cups-browsed") even though the printers are reachable directly,
  # so jobs never print. They get direct driverless IPP queues from
  # systemd.services.ensure-printers instead. See https://wiki.nixos.org/wiki/Printing
  #
  # Only printers whose lpadmin needn't reach the device (an explicit PPD, not
  # model=everywhere) belong here; see the ensure-printers comment for why.
  hardware.printers.ensurePrinters = [
    {
      # Plugged into thinkpad over USB. PostScript PPD from hplip.
      name = "HP_Color_LaserJet_4700";
      description = "HP Color LaserJet 4700 (USB)";
      deviceUri = "usb://HP/Color%20LaserJet%204700?serial=4A00500034004C0042003200300031003500320000000000";
      model = "HP/hp-color_laserjet_4700-ps.ppd.gz";
    }
  ];

  # Enable sound with pipewire (not Pulse Audio).
  # https://wiki.nixos.org/wiki/PipeWire
  services.pulseaudio.enable = false;
  security.rtkit.enable = true;
  services.pipewire = {
    enable = true;
    alsa.enable = true;
    alsa.support32Bit = true;
    pulse.enable = true;
    # No jack.enable: deprecated (sets LD_LIBRARY_PATH globally). Nothing here
    # uses JACK; run a JACK app under `pw-jack` (pipewire.jack) if one appears.
  };

  hardware.bluetooth = {
    # https://nixos.wiki/wiki/Bluetooth
    enable = true;
    powerOnBoot = true;
    settings = {
      General = {
        # Shows battery charge of connected devices on supported Bluetooth adapters.
        Experimental = true;
        # When enabled other devices can connect faster to us, however
        # the tradeoff is increased power consumption.
        FastConnectable = true;
      };
      Policy = {
        # Enable all controllers when they are found. This includes
        # adapters present on start as well as adapters that are plugged
        # in later on.
        AutoEnable = true;
      };
    };
  };

  # Security
  security.polkit.enable = true;

  # Virtualization (useful for development/testing)
  virtualisation = {
    docker.enable = true;
    libvirtd.enable = true;
  };

  # Lightweight screen-recorder.
  programs.gpu-screen-recorder = {
    enable = true;
    ui.enable = true; # For overlay
  };

  # Config for thousandfold app
  programs.appimage = {
    enable = true;
    binfmt = true;
    package = pkgs.appimage-run.override {
      extraPkgs = p: [
        p.elfutils
        p.zstd
        p.zlib
        p.openssl
        p.libffi
        p.expat
        p.libdrm
        p.mesa
        p.libgbm
        p.libepoxy
        p.cups
        p.libxkbcommon
        p.at-spi2-atk
        p.gnutls
        p.libproxy
        p.icu74
        p.webkitgtk_4_1
        p.libsoup_3
        p.librsvg
        p.gst_all_1.gstreamer
        p.gst_all_1.gst-plugins-base
        p.gst_all_1.gst-plugins-good
        p.libayatana-appindicator
      ];
    };
  };

  programs.nix-ld.enable = true;
  xdg.portal.enable = true;
}
