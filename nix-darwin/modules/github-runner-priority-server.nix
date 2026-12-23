# GitHub Actions にはランナーの優先順位を決める仕組みが無い。OS を問わない Unity の CI (runs-on: [self-hosted, unity]) を w1 に先に回すため、
# w1 に空きがある間は m1 のランナーから unity の印を外し、w1 が埋まるか止まるかしたら付け直して m1 でも拾う。
{
  config,
  pkgs,
  ...
}:
let
  # トークンの持ち主とログの置き場を、ランナー (github-runner-server.nix) と同じユーザーにそろえる。
  username = config.system.primaryUser;
  homeDir = config.users.users.${username}.home;
  logPath = "${homeDir}/Library/Logs/github-runner-priority.log";

  # 印の付け外しは GitHub 側の登録だけを変えるので、ランナーの起動し直しも実行中のジョブの中断も起きない。
  prioritize = pkgs.writeShellApplication {
    name = "github-runner-priority";
    # launchd の PATH には jq が無いため、使うコマンドをここで固定する。
    runtimeInputs = [
      pkgs.coreutils
      pkgs.curl
      pkgs.jq
    ];
    text = builtins.readFile ../files/github-runner-priority.sh;
  };
in
{
  # w1 が止まっているときに m1 へ切り替える役なので、w1 ではなく m1 で動かす。
  launchd.daemons.github-runner-priority.serviceConfig = {
    ProgramArguments = [ "${prioritize}/bin/github-runner-priority" ];
    # 登録トークンを読めるのは primaryUser だけなので、root ではなくそのユーザーで動かす。
    UserName = username;
    # w1 が埋まってから m1 が拾うまでの待ちを短くする。変化の無い問い合わせは API の上限に数えられないので、gh や Worker の分を減らさない。
    StartInterval = 20;
    RunAtLoad = true;
    # ランナーの登録に使うトークンで、印の付け外しもできる。
    EnvironmentVariables.TOKEN_FILE = config.sops.secrets.github_runner_void2610_org_token.path;
    # 前回の応答の ETag。消えても、次の 1 回が上限に数えられるだけで動きは変わらない。
    EnvironmentVariables.ETAG_FILE = "${homeDir}/Library/Caches/github-runner-priority.etag";
    # 切り替えたときと GitHub に接続できなかったときだけ書く。
    StandardOutPath = logPath;
    StandardErrorPath = logPath;
  };
}
