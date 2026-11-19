# Mister Download Manager (MDM) -- open-source download manager written in Rust.
# Multi-connection file splitting, resumes paused downloads, video downloads,
# torrents, and browser integration.
#
# GitHub: https://github.com/anefzaoui/misterdownloadmanager
{
  lib,
  stdenv,
  fetchurl,
  dpkg,
  autoPatchelfHook,
  makeWrapper,
  # Runtime dependencies for egui / winit / Wayland / X11
  libxkbcommon,
  wayland,
  xorg,
  libGL,
  vulkan-loader,
  dbus,
}:

let
  pname = "misterdownloadmanager";
  version = "0.5.2";

  runtimeLibs = [
    libxkbcommon
    wayland
    xorg.libX11
    xorg.libXcursor
    xorg.libXi
    xorg.libXrandr
    libGL
    vulkan-loader
    dbus
  ];
in
stdenv.mkDerivation {
  inherit pname version;

  src = fetchurl {
    url = "https://github.com/anefzaoui/misterdownloadmanager/releases/download/v${version}/MisterDownloadManager-${version}-linux-x86_64.deb";
    hash = "sha256-nTMNloSggZzqmHyudgGxxQePx3Uglepuay8v7wNakuE=";
  };

  nativeBuildInputs = [
    dpkg
    autoPatchelfHook
    makeWrapper
  ];

  buildInputs = [
    stdenv.cc.cc.lib
  ];

  runtimeDependencies = runtimeLibs;

  unpackPhase = ''
    runHook preUnpack
    dpkg-deb -x "$src" .
    runHook postUnpack
  '';

  dontConfigure = true;
  dontBuild = true;

  installPhase = ''
    runHook preInstall

    mkdir -p "$out"
    cp -r usr/* "$out/"

    # Native messaging host manifests
    mkdir -p "$out/lib/mozilla/native-messaging-hosts"
    if [ -d usr/lib/mozilla/native-messaging-hosts ]; then
      cp -r usr/lib/mozilla/native-messaging-hosts/* "$out/lib/mozilla/native-messaging-hosts/"
    fi

    mkdir -p "$out/etc/chromium/native-messaging-hosts"
    mkdir -p "$out/etc/opt/chrome/native-messaging-hosts"
    if [ -d etc/chromium/native-messaging-hosts ]; then
      cp -r etc/chromium/native-messaging-hosts/* "$out/etc/chromium/native-messaging-hosts/"
    fi
    if [ -d etc/opt/chrome/native-messaging-hosts ]; then
      cp -r etc/opt/chrome/native-messaging-hosts/* "$out/etc/opt/chrome/native-messaging-hosts/"
    fi

    # Rewrite paths in native messaging host manifests to point to the store path
    for f in \
      "$out/lib/mozilla/native-messaging-hosts"/*.json \
      "$out/etc/chromium/native-messaging-hosts"/*.json \
      "$out/etc/opt/chrome/native-messaging-hosts"/*.json; do
      if [ -f "$f" ]; then
        substituteInPlace "$f" \
          --replace-fail "/usr/bin/misterdownloadmanager-nmhost" "$out/bin/misterdownloadmanager-nmhost"
      fi
    done

    runHook postInstall
  '';

  postFixup = ''
    wrapProgram "$out/bin/misterdownloadmanager" \
      --prefix LD_LIBRARY_PATH : "${lib.makeLibraryPath runtimeLibs}"
  '';

  meta = {
    description = "Clean-room download manager with multi-connection splitting, video downloading, and torrent support";
    homepage = "https://github.com/anefzaoui/misterdownloadmanager";
    license = lib.licenses.gpl3Plus;
    platforms = [ "x86_64-linux" ];
    mainProgram = "misterdownloadmanager";
    sourceProvenance = [ lib.sourceTypes.binaryNativeCode ];
  };
}
