# sauron on this laptop: a sauron of its own (the station's is another, with
# its own memory), its eye on waybar after the drive module (sauron's
# skins/desktop/README.md), listening only when asked: a click on the eye,
# or Super+Shift+S (hypr/hyprland.conf). No wake word: the station, in the
# same room, would answer too. Signed in with `sauron login` (a ChatGPT
# subscription), its tokens in its state directory.
{ self, ... }:

{
  imports = [ self.inputs.sauron.nixosModules.default ];

  services.sauron = {
    enable = true;
    # greg's session has the mic, the speaker and the bar.
    user = "greg";
    # Listening when asked (the desktop sets `listen = "asked"`), in fp32:
    # this laptop has the memory, and it hears better.
    voice = {
      enable = true;
      sttPrecision = "fp32";
    };
    # A shell and how the machine is doing, as greg (who has sudo without a
    # password): "why is my memory high?".
    hands.enable = true;
    skins.desktop = {
      enable = true;
      keys = "Super+S to type · Super+Shift+S to talk";
    };
  };
}
