# Configuration specific to user "efrem"
{
  config,
  lib,
  pkgs,
  #
  ...
}: let
  user = "efrem";
  public-keys = import ./secrets/public-keys.nix;
  avahi-service-type = "_${user}._tcp";

  # Shells in tmux panes use this fixed path as SSH_AUTH_SOCK. Each forwarded
  # agent gets a new socket path, so a pane that outlives its SSH connection
  # would otherwise keep a dead one, and git/ssh can hang on it.
  tmux-agent-sock = "/home/${user}/.ssh/tmux-agent.sock";
  # Run by tmux with SSH_AUTH_SOCK from the client that just connected.
  update-tmux-agent-sock = pkgs.writeShellScript "update-tmux-agent-sock" ''
    if [ -S "$SSH_AUTH_SOCK" ] && [ "$SSH_AUTH_SOCK" != "${tmux-agent-sock}" ]; then
      ${pkgs.coreutils}/bin/ln -sfn "$SSH_AUTH_SOCK" "${tmux-agent-sock}"
    fi
  '';
in {
  imports = [./dev-folders.nix ./micro.nix];

  boot.loader.systemd-boot.configurationLimit = lib.mkDefault 10;

  security.sudo.wheelNeedsPassword = false;
  users.mutableUsers = true;

  users.users.${user} = {
    isNormalUser = true;
    extraGroups = ["docker" "networkmanager" "wheel" "audio" "video" "lp"];
    packages =
      with pkgs;
      let
        dev-scripts = import ./dev-scripts.nix {inherit pkgs;};
      in
        # Filter out packages unavailable on this host's platform (e.g. slack
        # ships no aarch64-linux build), since this list is shared across machines.
        lib.filter (lib.meta.availableOn pkgs.stdenv.hostPlatform) [
          # https://search.nixos.org/packages?channel=unstable&
          micro
          git-absorb
          git-open

          heroku

          visidata
          glow
          nix-btm
          nix-top
          multitail
          wireguard-tools
          wg-friendly-peer-names
          tcpdump
          hwinfo
          powertop
          gitui
          gh
          dev-scripts.tmx
          dev-scripts.yay
          cheese
          claude-monitor

          # Networking
          socat

          nodejs # provides npx for MCP servers, and runs the wakatime claude-code plugin
          wakatime-cli # found on PATH by the wakatime plugin/extension, so neither self-downloads a binary
        ];
    initialPassword = "password";
    openssh.authorizedKeys.keys = with public-keys; [
      personal-ssh-key
      AP-ssh-key
      phone-ssh-key
    ];
  };
  nix.settings.trusted-users = [user];

  # Some files/folders that should exist
  systemd.tmpfiles.rules = let
    HOME = "/home/${user}";
    publicKeyFile = pkgs.writeText "id_ed25519.pub" public-keys.personal-ssh-key;
  in [
    "d  ${HOME}/dev                 775 ${user} users -"
    "L+ ${HOME}/.tigrc              600 ${user} users - /etc/tig/config"
    "L+ ${HOME}/.ssh/id_ed25519.pub 644    -           -   - ${publicKeyFile}"

    # Root SSH key for nix remote builders (copies user's key)
    "d  /root/.ssh                  700 root root -"
    "C+ /root/.ssh/id_ed25519       600 root root - ${HOME}/.ssh/id_ed25519"

    # Copy /etc/hosts nix store source to /etc/hosts, where it will be editable
    "R /etc/hosts"
    "C /etc/hosts 644 efrem users - ${config.environment.etc.hosts.source}"
  ];

  services.eternal-terminal.enable = true;
  services.avahi.extraServiceFiles = {
    guardian-cluster = ''
      <?xml version="1.0" standalone='no'?>
      <!DOCTYPE service-group SYSTEM "avahi-service.dtd">
      <service-group>
        <name replace-wildcards="yes">%h</name>
        <service>
          <type>${avahi-service-type}</type>
        </service>
      </service-group>
    '';
  };

  programs = {
    tmux = {
      clock24 = true;
      terminal = "tmux-256color";
      baseIndex = 1;
      # dotbar must precede cpu so cpu can replace #{cpu_percentage} in the status-right dotbar sets.
      plugins = with pkgs.tmuxPlugins; [
        dotbar
        cpu
        # tmux-powerline
      ];
      # extraConfigBeforePlugins runs before plugin run-shells, so dotbar reads these options.
      # @tmux-dotbar-status-right is the v0.3.0 API (full format string used verbatim as status-right).
      extraConfigBeforePlugins = ''
        set -g @tmux-dotbar-right true
        set -g @tmux-dotbar-status-right "#[bg=#0B0E14,fg=#565B66] #(hostname)  #{cpu_percentage} %H:%M #[bg=#0B0E14,fg=#565B66]"
      '';
      extraConfig = ''
        set -g mouse on
        set -g focus-events on

        # Keep the agent socket in open panes working after a reconnect.
        # client-attached does not fire for a newly created session.
        set-hook -g session-created 'run-shell ${update-tmux-agent-sock}'
        set-hook -g client-attached 'run-shell ${update-tmux-agent-sock}'

        # Enable truecolor support for foot and xterm-256color terminals
        set -ag terminal-overrides ",foot:Tc,foot-direct:Tc,xterm-256color:Tc"

        # Claude Code needs these inside tmux: allow-passthrough lets desktop
        # notifications and the progress bar reach the outer terminal, and the
        # extended-keys pair lets tmux distinguish Shift+Enter from plain Enter
        # so it inserts a newline instead of submitting. terminal-features is
        # matched against the outer TERM, which is foot here (upstream docs
        # only give xterm*).
        # https://code.claude.com/docs/en/terminal-config#configure-tmux
        set -g allow-passthrough on
        set -s extended-keys on
        set -as terminal-features ',foot*:extkeys,xterm*:extkeys'

        # Allow system clipboard access for nested tmux sessions
        # https://github.com/tmux/tmux/wiki/Clipboard#terminal-support---tmux-inside-tmux
        set -g set-clipboard on
        set -as terminal-features ',tmux*:clipboard'
        set -s copy-command '${pkgs.wl-clipboard}/bin/wl-copy'

        set-option -g set-titles on
        set-option -g set-titles-string "#{pane_title}"

        bind c new-window -c "#{pane_current_path}"
        bind '"' split-window -c "#{pane_current_path}"
        bind % split-window -h -c "#{pane_current_path}"

        set-option -g renumber-windows on
        set -g base-index 1
        setw -g pane-base-index 1
      '';
    };

    direnv = {
      enable = true;
      enableBashIntegration = true;
      nix-direnv.enable = true;
      silent = true;
    };
    git.config = {
      init.defaultBranch = "main";
      user = {
        name = "Efrem";
        email = "rensi.efrem@gmail.com";
      };
      push.autosetupremote = true;
    };
    # This would go in /etc/ssh/ssh_config in a traditional linux distro
    ssh.extraConfig = ''
      # Global SSH config for user efrem
      Host *
        IdentityFile /home/efrem/.ssh/AngelProtection
        IdentityFile /home/efrem/.ssh/id_ed25519

        # SSH keepalive settings
        ServerAliveInterval 15
        ServerAliveCountMax 3
        TCPKeepAlive yes

        ControlMaster auto
        ControlPath /tmp/ssh-%C
        ControlPersist 10s

        # Agent forwarding configuration. No `IdentityAgent $SSH_AUTH_SOCK`:
        # ssh already defaults to $SSH_AUTH_SOCK, and Eternal Terminal reads
        # the value literally, which breaks its agent forwarding.
        ForwardAgent yes

      Host vm
        Hostname 127.0.0.1
        Port 2222
    '';
    iftop.enable = true;
  };

  age.secrets = let
    HOME = "/home/${user}";
  in {
    wakatime-cfg = {
      file = ./secrets/wakatime.age;
      path = "${HOME}/.wakatime.cfg";
      mode = "600";
      owner = user;
    };
    aws-credentials = {
      file = ./secrets/aws-credentials.age;
      path = "${HOME}/.aws/credentials";
      mode = "644";
      owner = user;
    };
    guardian-credentials = {
      file = ./secrets/guardian-credentials.age;
      owner = user;
      mode = "0400";
    };
    # WakaTime REST API URL with embedded key, used for hours-worked reports.
    # Decrypted to /run/agenix/wakatime-restAPI.
    wakatime-restAPI = {
      file = ./secrets/wakatime-restAPI.age;
      owner = user;
      mode = "0400";
    };
  };

  environment = {
    etc."tig/config".text = ''
      # tig configuration here
      set mouse = yes
      set mouse-scroll = 3
      set mouse-wheel-cursor = no

      bind status P !git push origin
      bind generic + !git commit --amend
      bind generic 9 @sh -c "echo -n %(commit) | xclip -selection c"
    '';
    # Convenient keyboard aliases
    shellAliases = {
      N = "sudo -E nnn -dH";
      del = "trash-put";
      wg = "sudo wg";
      wgg = "sudo wgg";
      dev = "nix develop";
      code = "codium";
    };

    # Environment Variables (for this user)
    sessionVariables = {
      EDITOR = "micro";
      VISUAL = "micro";
      MICRO_TRUECOLOR = 1;
      NNN_TRASH = 1; # trash (needs trash-cli) instead of delete
      NNN_OPEN = "micro";
      NNN_GUI = 0;
      NNN_OPTS = "EAoaux";
    };

    shellInit = ''
      [ -r ${config.age.secrets.guardian-credentials.path} ] && source ${config.age.secrets.guardian-credentials.path}
    '';

    # This runs when a new shell is started (for this user)
    # This would be like putting stuff in ~/.bashrc
    interactiveShellInit = ''
      # Update flake inputs, then rewrite the auto-generated lock-file commit's
      # subject to list each updated input with the date it was pinned to
      # (instead of the generic "flake.lock: Update"), keeping the detailed
      # per-input diff nix already writes as the commit body.
      flakeUpdate ()
      {
          local flake_path="/home/${user}/dev/PC"
          local before
          before=$(git -C "$flake_path" rev-parse HEAD)
          nix flake update --commit-lock-file --flake "$flake_path" || return
          # Nothing updated means no lock-file commit; don't amend whatever HEAD is.
          [ "$(git -C "$flake_path" rev-parse HEAD)" != "$before" ] || return 0
          local msg names dates summary
          msg=$(git -C "$flake_path" log -1 --pretty=%B)
          names=$(printf '%s\n' "$msg" | grep -oP "(?<=Updated input ')[^']+(?=':)")
          dates=$(printf '%s\n' "$msg" | grep -oP "(?<=→ ')[^']*' \(\K[0-9-]+")
          summary=$(paste -d' ' <(printf '%s\n' "$names") <(printf '%s\n' "$dates") | awk '
              {
                  full = $1; date = $2
                  split(full, a, "/"); top = a[1]
                  if (!(top in seen)) { order[++n] = top }
                  if (!(top in seen) || full == top) { seen[top] = date }
              }
              END {
                  out = ""
                  for (i = 1; i <= n; i++) {
                      if (out != "") out = out ", "
                      out = out order[i] " " seen[order[i]]
                  }
                  print out
              }')
          if [ -n "$summary" ]; then
              git -C "$flake_path" commit --amend -m "flake.lock: Update ($summary)" -m "$(printf '%s\n' "$msg" | tail -n +2)"
          fi
      }

      n ()
      {
          # Block nesting of nnn in subshells
          [ "''${NNNLVL:-0}" -eq 0 ] || {
              echo "nnn is already running"
              return
          }

          # The behaviour is set to cd on quit (nnn checks if NNN_TMPFILE is set)
          # If NNN_TMPFILE is set to a custom path, it must be exported for nnn to
          # see. To cd on quit only on ^G, remove the "export" and make sure not to
          # use a custom path, i.e. set NNN_TMPFILE *exactly* as follows:
          NNN_TMPFILE="''${XDG_CONFIG_HOME:-$HOME/.config}/nnn/.lastd"
          # export NNN_TMPFILE="''${XDG_CONFIG_HOME:-$HOME/.config}/nnn/.lastd"

          # Unmask ^Q (, ^V etc.) (if required, see `stty -a`) to Quit nnn
          # stty start undef
          # stty stop undef
          # stty lwrap undef
          # stty lnext undef

          # The command builtin allows one to alias nnn to n, if desired, without
          # making an infinitely recursive alias
          command nnn "$@"

          [ ! -f "$NNN_TMPFILE" ] || {
              . "$NNN_TMPFILE"
              rm -f -- "$NNN_TMPFILE" > /dev/null
          }
      }

      write-image () {
        # Usage: write-image image.img /dev/sdX
        image=$1
        device=$2
        echo "Writing $image to $device"
        sudo dd if=$image of=$device status=progress bs=4M conv=fsync oflag=direct && sudo eject $device && echo "Device $device ejected. You may now remove it."
      }

      title () {
        # Set terminal title
        echo -ne "\033]0;$1\007"
      }

      # Add SSH keys to the systemd ssh-agent
      ssh-add -q ~/.ssh/id_ed25519 2>/dev/null
      ssh-add -q ~/.ssh/AngelProtection 2>/dev/null

      # In tmux, switch to the fixed path that is repointed on every attach.
      # After ssh-add, which should use the socket this shell was started with.
      if [ -n "$TMUX" ]; then
        [ -L ${tmux-agent-sock} ] || ${update-tmux-agent-sock}
        [ -L ${tmux-agent-sock} ] && export SSH_AUTH_SOCK=${tmux-agent-sock}
      fi

      myMachines () {
        ${pkgs.avahi}/bin/avahi-browse -tpr ${avahi-service-type} | grep -i "^=;.*;IP*" | awk -F';' '{print $4, $8}' | sort -u
      }
    '';
  };

  # Disable NixOS-managed /etc/hosts to allow manual modification
  environment.etc.hosts.enable = false;
  networking.extraHosts = let
    prefix = config.wireguard-peer.prefix;
  in ''
    ${prefix}1 adder-ws
    ${prefix}1 home
    ${prefix}2 thinkpad
    ${prefix}3 phone
    ${prefix}4 m1
    fd39:8ed9:8f8a:1ef2:61de:9fc7:3ad2:9441 tv
  '';

  # Claude Code system-wide managed settings. Highest precedence, so these keys
  # stay put no matter what ~/.claude/settings.json ends up containing.
  # Time tracking: the wakatime plugin hooks every Claude Code session and shells
  # out to wakatime-cli, which reads the API key from ~/.wakatime.cfg (agenix, above).
  environment.etc."claude-code/managed-settings.json".text = builtins.toJSON {
    extraKnownMarketplaces.wakatime.source = {
      source = "git";
      url = "https://github.com/wakatime/claude-code-wakatime.git";
    };
    enabledPlugins."claude-code-wakatime@wakatime" = true;
  };

  environment.etc."claude-code/managed-mcp.json".text = builtins.toJSON {
    mcpServers = {
      filesystem = {
        type = "stdio";
        command = "npx";
        args = ["-y" "@modelcontextprotocol/server-filesystem" "/home/${user}"];
      };
      nixos = {
        type = "stdio";
        command = "${pkgs.mcp-nixos}/bin/mcp-nixos";
        args = [];
      };
    };
  };

  environment.etc."wireguard/peers".text = ''
    wa7WjWFn1SsOLQwOw3EMC1JY29WjU7vLvNlxRtySoTg=:thinkpad
    srov/ElxjM0BPfQHhCFN2sb3UEkwIhFQGSS55P/HIEA=:adder-ws
    Y5PxUuaIJi0emIQMkZW5EZDkSAY6Ed4ABAJdGlzpkTI=:phone
    aZEHKJGXFvCe8eOmMCdhD+okIuOkQUULZzKJZ+MWDRU=:m1
  '';
}
