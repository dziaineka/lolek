{
  pkgs,
  module,
  package,
  telegym,
  telegymModule,
}:

let
  api = "http://127.0.0.1:5678";
  video = "http://127.0.0.1:8081/video.mp4";
  media = pkgs.runCommand "lolek-local-upload-media" { nativeBuildInputs = [ pkgs.ffmpeg ]; } ''
    mkdir -p "$out"
    ffmpeg -v error -f lavfi -i color=c=blue:s=160x90:r=10 -t 1 \
      -c:v libx264 -pix_fmt yuv420p "$out/video.mp4"
  '';
in
pkgs.testers.nixosTest {
  name = "lolek-local-upload";

  containers.machine = {
    imports = [
      module
      telegymModule
    ];
    environment.systemPackages = [
      pkgs.curl
      pkgs.jq
    ];
    services.telegym-mock = {
      enable = true;
      package = telegym;
    };
    services.lolek = {
      enable = true;
      inherit package;
      botTokenFile = pkgs.writeText "bot-token" "dummy-token";
      telegramBaseUrl = api;
      telegramLocalFileUploads = true;
      # Local files can exceed the default 50 MB request limit.
      maxFileSizeToSendToTelegram = 100000000;
      allowedUrlPatterns = [ "127.0.0.1" ];
      galleryDownloadEnabled = false;
      maxDownloadTries = 1;
    };
    systemd.services.media-origin = {
      wantedBy = [ "multi-user.target" ];
      serviceConfig.ExecStart = "${pkgs.python3}/bin/python3 -m http.server 8081 --bind 127.0.0.1 --directory ${media}";
    };
  };

  testScript = ''
    import json
    import shlex

    machine.wait_for_unit("lolek.service")
    machine.wait_until_succeeds(
        "curl -fsS ${api}/debug/bots | "
        "jq -e '.bots | any(.token_full == \"dummy-token\")' >/dev/null",
        timeout=60,
    )
    machine.wait_until_succeeds("curl -fsS ${video} >/dev/null")

    update = json.dumps({"token": "dummy-token", "chat_id": 1001, "text": "${video}"})
    machine.succeed(f"curl -fsS --json {shlex.quote(update)} ${api}/debug/inject/update")

    # Telegym returns non-multipart media references verbatim as file IDs.
    machine.wait_until_succeeds(
        "curl -fsS ${api}/debug/messages/dummy-token | "
        "jq -e 'any(.messages[].rich_message.blocks[]?; "
        ".type == \"video\" and (.video.file_id | startswith(\"file:///\")))'",
        timeout=60,
    )
  '';
}
