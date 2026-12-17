# This notebook as a sauron station (github.com/ericdallo/sauron), now that its
# screen is broken: a second boot entry, "NixOS - sauron", where it only runs
# sauron, like a sauronix. Its skin shows on an HDMI screen whenever one is
# plugged in. The personal system stays as "NixOS - Default".
#
# - `reboot-into sauron` or `reboot-into personal` boots the other one, once,
#   without having to see GRUB's menu.
# - Booted into sauron, rebuild with `nixos-rebuild boot` (the boot menu) and
#   then `nixos-rebuild test --specialisation sauron` (the running system):
#   `switch` alone would turn it into the personal system until the next boot,
#   so it refuses to.
{ config, lib, pkgs, self, ... }:

let
  name = "sauron";
  # Boot into sauron unless told otherwise (`reboot-into personal`, or GRUB's
  # menu).
  stationByDefault = true;

  # GRUB's entries (install-grub.pl): the system itself, then each
  # specialisation by its configurationName.
  personalEntry = "NixOS - Default";
  stationEntry = "NixOS - ${name}";

  # SSH is the way in with the screen broken: the key greg logs in with on
  # his other machines (github, in gpg-agent).
  sshKeys = [
    "ssh-rsa AAAAB3NzaC1yc2EAAAADAQABAAACAQC/mneUevh8ZhA8gksSw1u6gLayl45pseU1gefmyW2ndd0uvG/nQyhStC+LaIU1fQ5EOYkaPyweU8FTO9JQCLgAfCOieTQrE0pHiujj50dVQuSjbA9OJJowNZO/Iom4CAcG3y0zXEShBBPNePNXYNd/TcVaLXoDQ/a2x/Go9CrOKv8KCdFu0fblZwTzk5gFtODVbsUS9Yr+bBca6mFJ5CjKher3GxeAJ5ZH1nXnzarPBAOS2d+3J/VkGGz+R8zdIBu490DnDM4eZExEftxvCxfVrTt7FtSSMgxSacWZifRV9zs2acc9xHBnNO8J2WYM3dTIdQ2BJCv6m+gn5UwqZkEtRj/B6kH0bCTimLG8UthAucnpwkn8kguzCghpdHEZS5DKdx5Bq6H3jldYn4jJkZbFB9Vt6l21jEPv+tszaM0VYnruyhqdXxo7yCik28e/2KFgoVNDu3nngEC1HGJMCRc2SjMjLCzaNcoOz1c/A38FcK9u7HnHKvM1z/tC6DXURZ55rxYo9nzC3hY9GHsG5aJ37mYh7khY1CABse/1HnoQ5YRc8MRNvk/AOXLyR5YSupi74wLTbPLT3GgtZeEbEqDNy4eekxNUjctsqQTwrOpxJnn79MXUjfz3unMiWw8ZtfCE0z3BtPMW4EyjXyTagH536boFYuRDAQMUJyB8kgOZlQ== ericdallo06@hotmail.com"
  ];

  rebootInto = pkgs.writeShellApplication {
    name = "reboot-into";
    text = ''
      case "''${1:-}" in
        personal) entry="${personalEntry}" ;;
        ${name}) entry="${stationEntry}" ;;
        *)
          echo "usage: reboot-into personal|${name}  (boots it once, then the default again)" >&2
          exit 2
          ;;
      esac
      # What grub-reboot does: GRUB boots next_entry once, then forgets it.
      sudo ${pkgs.grub2}/bin/grub-editenv /boot/grub/grubenv set next_entry="$entry"
      echo "Rebooting into $entry..."
      sudo ${config.systemd.package}/bin/systemctl reboot
    '';
  };
in
{
  assertions = [{
    # Inside the specialisation, config.specialisation is empty.
    assertion = config.isSpecialisation || builtins.attrNames config.specialisation == [ name ];
    message = "sauron-station.nix: GRUB's default entry 1 is the only specialisation, ${name}.";
  }];

  boot.loader.grub.default = if stationByDefault then 1 else 0;

  environment.systemPackages = [ rebootInto ];

  # Reachable as gregnix-personal.local from either boot.
  services.avahi = {
    enable = true;
    publish = {
      enable = true;
      addresses = true;
    };
  };

  # Booted into sauron, `switch` to the personal system would stop sauron until
  # the next boot. (Its PATH has no coreutils: no cat.)
  system.preSwitchChecks.stayOnSauron = ''
    if [ -e /etc/specialisation ] && [ "$(< /etc/specialisation)" = ${name} ] \
      && [ ! -e "$1/etc/specialisation" ] && { [ "$2" = switch ] || [ "$2" = test ]; }; then
      echo "Booted into ${name}, which this would stop. Instead:" >&2
      echo "  sudo nixos-rebuild boot --flake ~/.dotfiles/nix#${config.networking.hostName}" >&2
      echo "  sudo nixos-rebuild test --flake ~/.dotfiles/nix#${config.networking.hostName} --specialisation ${name}" >&2
      exit 1
    fi
  '';

  # sauron's own user, only logged in on its boot.
  users.users.sauron = {
    isNormalUser = true;
    description = "sauron";
    extraGroups = [ "audio" "networkmanager" ];
    linger = false;
    openssh.authorizedKeys.keys = sshKeys;
  };
  services.displayManager.sddm.settings.Users.HideUsers = "sauron";

  users.users.greg.openssh.authorizedKeys.keys = sshKeys;

  specialisation.${name}.configuration = { config, ... }: {
    imports = [ self.inputs.sauron.nixosModules.default ];

    # "NixOS - sauron" in GRUB's menu. Should this system install the boot
    # loader itself (`nixos-rebuild switch --specialisation sauron`), it's the
    # first entry: the default then.
    boot.loader.grub.configurationName = name;
    boot.loader.grub.default = lib.mkForce 0;
    # Which boot this is, for scripts (Makefile, preSwitchChecks).
    environment.etc.specialisation.text = name;

    # The broken built-in screen stays off: sauron shows on HDMI, whenever a
    # screen is plugged in there.
    boot.kernelParams = [ "video=eDP-1:d" ];

    # As on a sauronix (github.com/ericdallo/sauron, body/sauronix). Paid with an
    # API key in /etc/sauron/secrets.env, or a ChatGPT subscription (`sauron
    # login`), kept out of this config.
    services.sauron = {
      enable = true;
      user = "sauron";
      # Tuned for this Core Ultra 7 155H, measured on it (sauron's
      # plans/voice.md): Parakeet in fp32 hears more on its own mics (14 of
      # 15 against 12 of 15), for ~2.6 GB more (two of them, with partials),
      # and with 4 threads it's as fast as int8 with 2. sauron's voice, Pocket
      # TTS's deep-calm on 24 layers, runs on its 6 performance cores: 0.5 s
      # per second of speech, its first sound in 0.1 s (6 were also the
      # fastest for the 6-layer model, of 2, 4 and 6).
      voice = {
        enable = true;
        sttPrecision = "fp32";
        settings = {
          stt.threads = 4;
          tts.threads = 6;
        };
      };
      # The volume, how the machine is doing, and a shell (as sauron, who can
      # use sudo).
      hands.enable = true;
      # Music through its speaker, or a Bluetooth speaker paired with it:
      # sauron-music, its player, in sauron's session (sauron's body/README.md,
      # "Music").
      music.enable = true;
      # Shown by cage, below, rather than by a desktop session.
      skins.station = {
        enable = true;
        user = null;
      };
      settings.skin.captions = true;
      # Once nothing happened for a while, sauron stays on its screen, dimmed,
      # rather than going dark (sauron's skins/station/README.md, "Its screen").
      settings.skin.screenOff = "dim";
      # Updates when asked (by voice, on its screen, or `sauron update`): this
      # flake with sauron's input at the latest push, built as greg, switched
      # to staying in this specialisation.
      update = {
        enable = true;
        flake = "/home/greg/.dotfiles/nix";
      };
    };

    # Home Assistant, for the lights: NovaDigital's, on Tuya's cloud, which
    # its Tuya integration reaches with the Smart Life app's account (a QR
    # code). sauron turns them on and off through its MCP server (sauron's
    # brain/README.md, "Home Assistant"). Its page is on port 8123. Without
    # default_config, whose Bluetooth would scan with the adapter the
    # speaker plays through, nor its cloud, cameras, USB and DHCP: only
    # what's below.
    services.home-assistant = {
      enable = true;
      extraComponents = [
        # What onboarding sets up.
        "analytics"
        "met"
        "tuya"
        "mcp_server"
      ];
      config = {
        assist_pipeline = { };
        conversation = { };
        history = { };
        logbook = { };
        mobile_app = { };
        my = { };
        sun = { };
        # Says where it is on the network, for sauron to find it.
        zeroconf = { };
      };
    };
    networking.firewall.allowedTCPPorts = [ 8123 ];
    # sauron-voice, on the same CPU, comes first, as with sauron-music.
    systemd.services.home-assistant.serviceConfig.CPUWeight = 50;

    users.users.sauron = {
      extraGroups = [ "wheel" ];
      # Its session (PipeWire, sauron-voice, its hands) starts at boot, with or
      # without a screen, and outlives the kiosk's.
      linger = lib.mkForce true;
    };
    security.sudo.extraRules = [{
      users = [ "sauron" ];
      commands = [{
        command = "ALL";
        options = [ "NOPASSWD" ];
      }];
    }];

    # Nothing but sauron's skin on the screen, logged in as sauron: a kiosk.
    services.cage = {
      enable = true;
      user = "sauron";
      # pam_systemd gives the session CAP_WAKE_ALARM (ambient), and WebKit's
      # sandbox (bubblewrap) won't start with it: the skin goes without.
      program = pkgs.writeShellScript "sauron-skin-kiosk" ''
        exec ${pkgs.util-linux}/bin/setpriv --inh-caps=-all --ambient-caps=-all -- \
          ${config.services.sauron.skins.package}/bin/sauron-station ${config.environment.variables.SAURON_URL}
      '';
      # No window decorations; the screen plugged in last shows it; and
      # Ctrl+Alt+F2 still reaches a console.
      extraArguments = [ "-d" "-m" "last" "-s" ];
    };
    # Back after Ctrl+Q, or a crash.
    systemd.services.cage-tty1.serviceConfig = {
      Restart = "always";
      RestartSec = 2;
    };
    # Switching (an update, say) starts getty.target, whose login prompt on
    # tty1 would stop cage.
    systemd.services."getty@tty1".enable = false;
    systemd.services."autovt@tty1".enable = false;
    # No login screen, nor X.
    services.displayManager.sddm.enable = lib.mkForce false;
    services.xserver.enable = lib.mkForce false;

    # sauron speaks and listens through USB audio whenever some is plugged in
    # (the speakerphone), rather than through HDMI or the built-in audio, at
    # 90% to begin with (WirePlumber's default is 40%).
    services.pipewire.wireplumber.extraConfig."50-sauron-audio" = {
      "monitor.alsa.rules" = [{
        matches = [
          { "node.name" = "~alsa_output.usb-.*"; }
          { "node.name" = "~alsa_input.usb-.*"; }
        ];
        actions.update-props."priority.session" = 5000;
      }];
      "wireplumber.settings"."device.routes.default-sink-volume" = 0.729;
    };

    # A server never sleeps, lid closed or not.
    systemd.sleep.settings.Sleep = {
      AllowSuspend = "no";
      AllowHibernation = "no";
      AllowHybridSleep = "no";
      AllowSuspendThenHibernate = "no";
    };
    services.logind.settings.Login.HandleLidSwitch = lib.mkForce "ignore";
    # Power saving makes SSH laggy on Wi-Fi.
    networking.networkmanager.wifi.powersave = false;

    # Plugged in for good: it may always turbo. auto-cpufreq's "auto" turns
    # turbo on only under sustained load, too late for sauron's bursts (a
    # second or so to write down what was said, or synthesize a sentence),
    # which then ran at 1.4 GHz: with turbo, Parakeet takes 0.10 s rather
    # than 0.27 s, and sauron's first sentence 0.16 to 0.36 s rather than up
    # to 0.73 s.
    services.auto-cpufreq.settings.charger.turbo = lib.mkForce "always";
    # But no faster than 2.4 GHz: with its lid closed it gets rid of little
    # heat, and at full turbo it reached 97-106 °C seconds into sauron's
    # answers, throttling down to 0.4 GHz, so long ones were made slower
    # than they play, and crackled. At 2.4 GHz three long answers back to
    # back stayed unthrottled, at 0.55 s per second of speech (sauron's
    # plans/voice.md, "Long answers"). Open, it could run faster.
    services.auto-cpufreq.settings.charger.scaling_max_freq = 2400000;
    # common-pc-laptop turns TLP on, which fights auto-cpufreq (see
    # hosts/asus-zenbook-s14).
    services.tlp.enable = lib.mkForce false;

    # Always plugged in: the battery lasts longer stopping at 80%. ASUS
    # forgets it on each boot, and asus-wmi adds the knob a bit after boot.
    systemd.services.battery-charge-limit = {
      description = "Stop charging the battery at 80%";
      wantedBy = [ "multi-user.target" ];
      serviceConfig = {
        Type = "oneshot";
        RemainAfterExit = true;
      };
      script = ''
        knob=/sys/class/power_supply/BAT0/charge_control_end_threshold
        for _ in $(seq 30); do
          [ -e "$knob" ] && break
          sleep 1
        done
        echo 80 > "$knob"
      '';
    };

    # What only the personal system needs. VirtualBox and printing stay:
    # they're in the initrd (a .link unit, a modprobe blacklist), which then
    # would no longer be the personal system's, and /boot (512 MB, Windows'
    # and Ubuntu's too) has room for few.
    services.flatpak.enable = lib.mkForce false;
    services.samba.enable = lib.mkForce false;
    services.samba-wsdd.enable = lib.mkForce false;
    # It would also run in sauron's session, sharing its screen.
    services.sunshine.enable = lib.mkForce false;
    systemd.user.services.sunshine.enable = lib.mkForce false;
    services.zscaler.enable = lib.mkForce false;
    virtualisation.docker.enable = lib.mkForce false;
  };
}
