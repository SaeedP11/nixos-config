# Packages that belong to this user rather than the whole system.
#
# Moved out of modules/nixos/users.nix. The wallpaper scripts that used to
# be defined inline there are now pkgs.wallpaper-tools, installed
# system-wide by modules/nixos/desktop/theme.nix next to swww and wallust.
{
  lib,
  osConfig,
  pkgs,
  ...
}:

{
  home.packages =
    with pkgs;
    [
      # vscode itself is installed by ./vscode.nix, which also owns its
      # settings, keybindings and the extensions that exist in nixpkgs.

      # The docker CLI and daemon, and with them the `docker compose` plugin,
      # come from modules/nixos/services/docker.nix.
      telegram-desktop
      aria2
      loupe

      # CDN redirector for console and game-store downloads; defined in
      # ../../../pkgs/xboxdownload.nix. An Avalonia app with no Wayland backend,
      # so it needs the xwayland-satellite that ../../nixos/desktop/niri.nix
      # installs, and sudo for the parts that bind :53/:80/:443.
      xboxdownload

      # Required by wallpaper-picker's terminal path (fzf list + chafa preview).
      fzf
      chafa
    ]
    # Switched per host in ../../nixos/apps.nix.
    ++ lib.optionals osConfig.apps.aiTools.enable [
      # Token-filtering shell proxy for Claude Code; defined in
      # ../../../pkgs/rtk.nix. User rather than system scope because it is
      # driven by ~/.claude/RTK.md and the Claude Code hook that reads it,
      # both of which belong to this account, not to the machine.
      rtk

      # Claude Code CLI, the upstream release defined in
      # ../../../pkgs/claude-code.nix rather than nixpkgs' lagging one.
      claude-code

      # GitHub Spec Kit's `specify` CLI for spec-driven development, from
      # ../../../overlays/spec-kit.nix (25.05 has none).
      spec-kit

      # Google's Antigravity CLI (`agy`), upstream release defined in
      # ../../../pkgs/antigravity-cli.nix rather than nixpkgs' lagging one.
      antigravity-cli

      # OpenAI Codex CLI (`codex`), modern Rust release from
      # ../../../overlays/codex.nix (25.05 only carries an obsolete 0.1.x pre-release).
      codex
    ]
    ++ [
      # Niri window style switcher (modern-glass, frosted-aero, minimal-clean, etc.)
      niri-style
    ];
}
