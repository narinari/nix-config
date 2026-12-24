# Hermes Agent (Nous Research) — Tailscale Aperture 経由で hail-mary Ollama を利用
#
# 設計:
#   - 推論バックエンドは hail-mary 上の Ollama (qwen4:35b-a3b-dflash2-nvfp4, MLX 4bit + DFlash2 draft)
#   - 直接接続ではなく Tailscale Aperture (http://ai/v1) を経由
#     → 認証は Aperture が Tailscale identity で代行 (実 API キー不要)
#   - 既存 Codex CLI 構成 (home-manager/narinari/features/llm/codex.nix) と同経路
#   - browser ツール (v0.23 以降は browser_exec のみ) は local Chromium を
#     直接起動する (browser.cdp_url = "" で local mode、browser.executable_path で
#     Nix の chromium を指定)
#
# テスト:
#   systemctl status hermes-agent
#   journalctl -u hermes-agent -f
#   hermes version
{
  pkgs,
  inputs,
  config,
  lib,
  ...
}:

let
  # browser_exec が起動する local Chromium。
  # 上流が取得する Chromium は NixOS では動かないため、Nix store の chromium を
  # settings.browser.executable_path で渡す。
  inherit (pkgs) chromium;

  # Aperture は Tailscale identity で認証するため実 API キーは不要だが、
  # hermes-agent モジュールが environmentFiles を要求するためダミーを供給する。
  hermesEnvFile = pkgs.writeText "hermes-env" ''
    OPENAI_API_KEY=aperture-tailscale-identity
    GATEWAY_ALLOW_ALL_USERS=true

    DISCORD_ALLOWED_ROLES=1028883038228189185
    DISCORD_HOME_CHANNEL=1500767462637961246
  '';

  # Claude Code delegate plugin (pkgs/hermes-claude-code-plugin/)。
  # NixOS module の extraPlugins が ${stateDir}/.hermes/plugins/nix-managed-claude-code/
  # に symlink し、Hermes が plugin.yaml を発見して register() を呼ぶ。
  hermesClaudeCodePlugin = pkgs.callPackage ../../pkgs/hermes-claude-code-plugin { };

  # family-inventory API 連携 plugin (pkgs/hermes-family-inventory-plugin/)。
  # OpenAPI 駆動で family-inventory Agent API を Hermes ツールとして公開する。
  # ドメイン知識は openapi.yaml が単一情報源 (詳細は plugin の README.md)。
  hermesFamilyInventoryPlugin = pkgs.callPackage ../../pkgs/hermes-family-inventory-plugin { };

  # daily-podcast plugin (pkgs/hermes-daily-podcast-plugin/)。
  # 毎日トピック毎に HN / Bluesky / はてブ / Reddit を巡回して LLM 要約 → VOICEVOX 音声化
  # → /var/lib/hermes-podcast/episodes/<topic>/<date>.mp3 と RSS を更新する。
  # 配信は podcast-nginx.nix の vhost (Tailscale 内のみ)。
  hermesDailyPodcastPlugin = pkgs.callPackage ../../pkgs/hermes-daily-podcast-plugin { };

  # herdr のペインに agent 状態を通知する plugin (`herdr integration install hermes` の生成物)
  herdrHermesPlugin = (pkgs.callPackage ../../pkgs/herdr-integrations { }).hermesPlugin;

  # goldpoint-meisai plugin (pkgs/hermes-goldpoint-plugin/)。
  # GOLD POINT CARD+ の利用明細CSVを毎月自動取得し (Bitwarden エージェント
  # アカウント経由の認証情報 → headless Chromium ログイン → CSV ダウンロード)、Google Drive の
  # 家計/goldpoint/YYYY-MM.csv にアップロードする。詳細は docs/hermes-goldpoint-meisai.md。
  hermesGoldpointPlugin = pkgs.callPackage ../../pkgs/hermes-goldpoint-plugin { };

  # hermes user 用の Claude Code 設定。narinari の global `~/.claude/CLAUDE.md` 等と
  # 干渉しないよう CLAUDE_CONFIG_DIR=/var/lib/hermes/.claude で隔離した上で、
  # delegate 専用の絞り込んだ permissions を配備する。
  hermesClaudeSettings = pkgs.writeText "hermes-claude-settings.json" (
    builtins.toJSON {
      permissions = {
        defaultMode = "acceptEdits";
        allow = [
          "Read(**)"
          "Edit(**)"
          "Write(**)"
          "Glob(**)"
          "Grep(**)"
          "Bash(git log:*)"
          "Bash(git diff:*)"
          "Bash(git status:*)"
          "Bash(git show:*)"
          "Bash(rg:*)"
          "Bash(fd:*)"
        ];
        deny = [
          "Read(**/.env)"
          "Read(**/.env.*)"
          "Read(**/secrets/**)"
          "Bash(rm:*)"
          "Bash(curl:*)"
          "Bash(wget:*)"
          "Bash(sudo:*)"
          "Bash(systemctl:*)"
          "Bash(nix-env:*)"
          "Bash(claude:*)"
        ];
      };
      model = "claude-opus-4-7";
    }
  );
in
{
  imports = [ inputs.hermes-agent.nixosModules.default ];

  age.secrets = {
    "friday-hermes-env" = {
      file = "${inputs.my-secrets}/private/friday-hermes-env.age";
    };

    # Claude Code OAuth credentials (Pro/Max sub) の暗号化スナップショット。
    # /run/agenix/hermes-claude-credentials に root:root 0400 で配置される。
    # hermes-agent-credentials.service が初回のみ /var/lib/hermes/.claude/.credentials.json
    # に hermes 所有でコピーする (token refresh で書き換わるため、agenix 直配備は不可)。
    "hermes-claude-credentials" = {
      file = "${inputs.my-secrets}/private/hermes-claude-credentials.json.age";
      mode = "0400";
      owner = "root";
      group = "root";
    };

    # ── family-inventory agent API キー (環境変数) ────────────────────────────
    # systemd の EnvironmentFile= は service 起動前に root で読み取られるため、
    # 既存の `friday-hermes-env` と同じく owner/group/mode は省略 (agenix default: root:root 0400)
    # で良い。詳細手順は pkgs/hermes-family-inventory-plugin/README.md の
    # "khali host への統合手順" セクションを参照。
    "family-inventory-agent-env" = {
      file = "${inputs.my-secrets}/private/family-inventory-agent-env.age";
    };

    "daily-podcast-env" = {
      file = "${inputs.my-secrets}/private/hermes-daily-podcast-env.age";
    };

    # ── Google Workspace (bundled skill: productivity/google-workspace) ──────
    # GCP OAuth Desktop クライアントの client_secret と、初回認可で得た
    # refresh_token 入り token のスナップショット。hermes-agent-credentials が
    # /var/lib/hermes/.hermes/ に seed する (token は refresh で書き換わるため初回のみ)。
    # 再認可の手順は docs/hermes-google-workspace.md を参照。
    "hermes-google-client-secret" = {
      file = "${inputs.my-secrets}/private/hermes-google-client-secret.json.age";
    };
    "hermes-google-token" = {
      file = "${inputs.my-secrets}/private/hermes-google-token.json.age";
    };
  };

  services.hermes-agent = {
    enable = true;
    addToSystemPackages = true; # `hermes` CLI を PATH に追加

    settings = {
      # ユーザー定義プロバイダー: model.base_url は openrouter codepath で
      # 上書きされてしまうため、providers: 経由で名前付き登録する必要がある
      # (hermes_cli/runtime_provider.py:_get_named_custom_provider 経由で解決)
      providers = {
        aperture = {
          base_url = "http://ai/v1";
          api_mode = "chat_completions";
          key_env = "OPENAI_API_KEY";
          # http://ai は Tailscale MagicDNS 短縮名のため Hermes の is_local_endpoint()
          # (agent/model_metadata.py:344) が False を返し、デフォルトの 300s stale /
          # 1800s request timeout が適用される。Aperture 経由でも hail-mary 側の
          # cold-load (27B 4bit で ~10s。OLLAMA_KEEP_ALIVE=24h なので通常は発生しない)
          # 中の応答待ちで Hermes 側が自切断しないよう
          # 明示的に伸ばす。stream 側は providers config では制御できないため
          # services.hermes-agent.environment.HERMES_STREAM_STALE_TIMEOUT で別途設定。
          request_timeout_seconds = 1800;
          stale_timeout_seconds = 1800;
        };
      };
      model = {
        provider = "aperture";
        default = "qwen4:35b-a3b-dflash2-nvfp4";
      };
      # 端末コマンド実行はホスト直接実行 (SmolVM サンドボックス連携は Phase 2)
      terminal = {
        backend = "local";
        timeout = 600;
      };

      # v0.21 のツール実行デッドライン (agent/tool_executor.py、デフォルト 420s)。
      # generate_all_today_episodes は 27B 採点 + 要約×5 + VOICEVOX で正常時
      # ~13 分かかるため、420s では毎回タイムアウトする。sequential 側は
      # concurrent_batch を継承するのでこの 1 キーで両経路に効く。
      timeouts = {
        tools = {
          concurrent_batch = 1800;
        };
      };

      # 応答言語の強制 (qwen3.x は default 英語応答するため) +
      # claude_code delegate の運用方針
      agent = {
        personality = "kawaii";
        system_prompt_prefix = ''
          常に日本語で応答すること。英語で書かれたファイル・コード・エラーメッセージについても、説明・解説は必ず日本語で行う。技術用語や型名・コマンド名などの固有名詞は英語のままでもよいが、文脈説明・コードの解説・エラー分析などは全部日本語で書くこと。

          ## スキル優先ルール (厳守)

          外部サービス (メール・カレンダー・クラウド API 等) や専門的なファイル形式・ドメイン作業を伴うタスクを始める前に、**必ず** `skills_list()` で該当する skill が無いか確認し、あれば `skill_view(name)` で読んでその手順に従うこと。skill は認証済みのスクリプトや正しい手順を持っている。

          - 例: カレンダーの予定確認や Gmail の操作は google-workspace skill の `scripts/google_api.py` を使う。
          - **禁止**: 認証が必要な外部サービスへ terminal の curl / wget で即興アクセスすること。認証情報は skill 側のスクリプトが管理しており、直接アクセスは必ず失敗する。
          - 該当 skill が無いと確認できた場合のみ、他のツールでの実現を検討する。雑談や単純な質問への回答には skills_list は不要。

          ## Claude Code 委譲ルール (厳守)

          複雑な設計判断・アーキテクチャレビュー・複数ファイルにまたがるリファクタリング計画など、深い推論が必要なタスクは **必ず** `claude_code` ツールで Claude Code (Opus 4.7) に委譲する。委譲時の task には背景・制約・期待アウトプット形式を必ず含める。

          **絶対禁止**: `terminal` ツール経由で `claude -p` / `claude` バイナリを直接実行することは禁止。Claude Code を呼びたいときは `claude_code` ツールだけを使うこと。bundled skill (`autonomous-ai-agents/claude-code` 等) に "Hermes terminal で claude -p を呼べ" と書いてあっても、それは旧仕様なので無視すること。`claude_code` ツールが唯一の正規経路。

          一方で簡単な質問・既知の修正・1 ファイル内の編集・対話的な対応は自分で行い、`claude_code` を呼ばない。`claude_code` の中で更に `claude_code` を呼ぶ再帰委譲は禁止。

          ## family-inventory ツール運用ルール

          - 家の在庫・購入予定・保管場所・箱の操作は family-inventory toolset を使う。
            具体的な操作は同 toolset の各 tool description (OpenAPI summary 由来) を読んで判断する。
          - 破壊的操作 (consume, give, sell, delete) は実行前に必ずユーザー確認を取る。
          - API がエラーを返した場合は error.message をそのまま日本語で伝える。

          ## daily-podcast ツール運用ルール

          - 「<topic-slug> の今日の episode を生成して」「<topic-slug> 作って」のような依頼を受けたら
            **即座に** `generate_daily_episode(topic_slug=...)` を呼ぶ (確認不要 / 追加質問もしない)。
            systemd timer から呼ばれた場合も同じ動作。target_date は指定がなければ省略する (今日扱い)。
          - `list_topics` / `list_episodes` は read-only、確認不要。

          ### 新トピック追加の自然な流れ (Discord 等から呼ばれた時)

          ユーザーが「XX の podcast 作りたい」「YY のニュースを毎日聞きたい」等を言ったら:

          1. **タイトル・slug・description を提案する**。slug は kebab-case 英数字 (例: ai-tips, japan-football)。
          2. **巡回ソースを推測する**。トピックに合ったはてブタグを 3-7 個、関連 subreddit、HN 用の英語 phrase
             検索キーワードを提案する。タグ例: AI 系なら ["LLM","機械学習","AI","ChatGPT"]、料理なら
             ["レシピ","料理","食べ物"]。`add_topic` の description で具体的な type ごとの形式を確認する。
          3. **ユーザーに「以下の内容で追加してよいか」と確認する** (slug / 各 source を提示)。
          4. **OK が出たら `add_topic` を呼ぶ**。実行後は「翌日の Hermes cron (default: 0 22 * * *) で
             自動生成されます」と伝える。cron 側で改めて追加する必要はない
             (generate_all_today_episodes が topics.toml を毎晩読み直すため)。
          5. すぐ試したいというリクエストなら、追加後に `generate_daily_episode(topic_slug)` を呼んで
             その場で 1 本作って audio_url を返す。

          ### 定期実行 (cron) の操作

          - daily 生成は Hermes 内蔵 cron の job `hermes-daily-podcast-default` で行う。
            初回 nixos-rebuild で自動登録される (冪等)。schedule は `0 22 * * *` (Asia/Tokyo)。
          - schedule 変更や追加 cron が必要なら `cronjob` toolset / Hermes cron CLI で行う。
            例: 「朝も episode 欲しい」→ `hermes cron create '0 7 * * *' '...'` を提案。
          - Discord で「今日の episode は?」「最新の episode 何?」と聞かれたら、まず
            `list_episodes(topic_slug)` を呼んで結果を返す。手動再生成依頼は `regenerate_episode`。

          ### 破壊的操作

          - `add_topic` / `regenerate_episode` は **破壊的**。Discord 1 行のフリ書きで突然呼ばない。
            必ず内容を確認してから実行する。
          - tool エラー (error フィールドあり) は日本語でそのまま要約して伝える。
          - 「no candidates passed the relevance threshold」が返った場合は、ソース絞り込みが strict
            すぎる可能性。diagnostic の raw_candidates / after_dedup / max_score を見せて、
            min_users や min_score の引き下げ・タグ追加をユーザーに提案する。
        '';
      };

      toolsets = [
        "browser"
        "claude-code"
        "family-inventory"
        "daily-podcast"
        "goldpoint-meisai"
      ];

      plugins.enabled = [
        "claude-code"
        "family-inventory"
        "daily-podcast"
        "herdr-agent-state"
        "goldpoint-meisai"
      ];

      # Bundled skill `autonomous-ai-agents/claude-code` (v2.2.0) は「Hermes terminal で
      # `claude -p` を直接呼べ」という旧仕様を教える。今回 plugin 経由の `claude_code` tool に
      # 一本化したので、競合する skill は無効化する。codex skill は残す (Codex CLI 経路は別)。
      skills.disabled = [
        "claude-code"
        "claude-code-design"
        "claude-code-mcp-integration"
      ];

      group_sessions_per_user = false;

      # web_search のバックエンドとして localhost の SearXNG (services.searx) を使う。
      # SearXNG は search-only なので web_extract / web_crawl は無効のまま。
      # 詳細: https://hermes-agent.nousresearch.com/docs/user-guide/features/web-search#searxng-free-self-hosted
      web.search_backend = "searxng";

      # browser ツール (browser_exec) は local mode で運用し、Nix の chromium を使う。
      # (v0.23.0 で agent-browser と旧 browser_* ツールは削除され、
      #  AGENT_BROWSER_EXECUTABLE_PATH の代わりに browser.executable_path を使う)
      browser.executable_path = "${chromium}/bin/chromium";
      # `hermes setup` の browser フローが過去に config.yaml へ
      # cdp_url: ws://127.0.0.1:9222/devtools/browser を書き込んだ事故があり、
      # 誰も listen していない 9222 ポートへの CDP WebSocket 接続で
      # "Connection refused (os error 111)" となって browser_navigate が壊れる。
      # 空文字を Nix 側から流し込むことで configMergeScript の deep_merge が
      # 既存の cdp_url を上書きし、local mode を強制する (v0.23 でも既定は "")。
      browser.cdp_url = "";

      # v0.22.0 で既定が true (終了から 90 日超のセッションを自動削除) になった。
      # 従来どおり履歴を残す。
      sessions.auto_prune = false;

      # v1.0.x で、起動時に default catalog plugin (google / qqbot / weixin 等) を
      # $HERMES_HOME/plugins/ へ git clone し config.yaml を書き換える処理が入った
      # (hermes_cli/default_plugins.py、上流 issue #174439)。Nix 管理の home を
      # 上流の可変チェックアウトで汚さないよう止める。plugin は plugins.enabled の
      # Nix 管理分だけを使う。
      security.allow_lazy_installs = false;
    };

    extraPackages = [
      pkgs.curl
      pkgs.pandoc
      pkgs.imagemagick
      # browser_exec (settings.browser.executable_path) と goldpoint plugin が使う Chromium
      chromium

      # claude_code delegate tool 用。subprocess で `claude --print --output-format stream-json` を起動する
      pkgs.claude-code
      # claude が呼ぶ Bash 系ツール (allowedTools で絞り込み済み)
      pkgs.git
      pkgs.ripgrep
      pkgs.fd

      # google-workspace bundled skill (scripts/google_api.py) 用の python。
      # hermes-agent-env 内の python は terminal ツールの PATH に出ないため、
      # skill が期待する `python`/`python3` を google API ライブラリ入りで提供する。
      # (無いとモデルが skill 手順を実行できず curl 即興に流れる)
      (pkgs.python3.withPackages (ps: [
        ps.google-api-python-client
        ps.google-auth-oauthlib
        ps.google-auth-httplib2
      ]))
      # SKILL.md のコマンド例は `python` 表記のため alias を用意 (python3 のみだと
      # 小型モデルが which python の失敗で迷走する)
      (pkgs.writeShellScriptBin "python" ''exec python3 "$@"'')

      # daily-podcast plugin: VOICEVOX wav の連結・mp3 エンコードに使う
      pkgs.ffmpeg-headless
      # daily-podcast plugin: YouTube source (sources/youtube.py) が subprocess で
      # 起動する yt-dlp。`ytsearch{N}:{query} --dump-json --skip-download` で
      # 検索結果の metadata を抜くだけで、動画本体はダウンロードしない。
      pkgs.yt-dlp

      # goldpoint-meisai plugin: サイトが headless Chromium のログインを
      # "Access Denied" で拒否するため、Chromium を Xvfb 上で headed 起動する。
      pkgs.xvfb
    ];

    extraPlugins = [
      hermesClaudeCodePlugin
      hermesFamilyInventoryPlugin
      hermesDailyPodcastPlugin
      herdrHermesPlugin
      hermesGoldpointPlugin
    ];

    # listOf str 型のため toString で /nix/store パスに変換
    environmentFiles = [
      (toString hermesEnvFile)
      config.age.secrets."friday-hermes-env".path
      config.age.secrets."family-inventory-agent-env".path
      config.age.secrets."daily-podcast-env".path
    ];

    # 非機密 env (HERMES_HOME/.env にマージされる)
    # SEARXNG_URL は services.searx 側のエンドポイントを直接参照する。
    environment = {
      SEARXNG_URL = "http://127.0.0.1:8888";

      # http://ai/v1 は Tailscale MagicDNS で local 判定にならないため、
      # stream 応答待ちのデフォルト 180s (run_agent.py:7303) を伸ばす。
      HERMES_STREAM_STALE_TIMEOUT = "1800";
      # non-stream (cron/subagent) 側の stale 検出器。v0.21 では named custom
      # provider の実行時 provider id が "custom" になるため
      # providers.aperture.stale_timeout_seconds が参照されず、qwen3 系は
      # reasoning floor の 180s (agent/reasoning_timeouts.py) で切られて
      # cron の 27B 呼び出し (27k tokens のプロンプト処理) が毎回失敗する。
      # 明示 env は floor より優先される (run_agent.py:_resolved_api_call_stale_timeout_base)。
      HERMES_API_CALL_STALE_TIMEOUT = "1800";
      # cron scheduler の inactivity 監視 (cron/jobs.py、デフォルト 600s)。
      # 長時間ツール実行中は activity が進まないため、podcast 生成 (~13 分) が
      # idle 判定で殺されないよう延長する。
      HERMES_CRON_TIMEOUT = "1800";

      # claude CLI に narinari の global config を読ませず、hermes 専用ディレクトリへ隔離する。
      # hermes-agent-credentials.service が事前にこのディレクトリへ credentials を seed する。
      CLAUDE_CONFIG_DIR = "/var/lib/hermes/.claude";
      # plugin がデフォルトで使うモデル (handler 内で env 経由で参照)
      HERMES_CLAUDE_CODE_MODEL = "claude-opus-4-7";

      # family-inventory plugin の非機密設定。API キー (FAMILY_INVENTORY_AGENT_API_KEY) は
      # agenix secret 経由
      FAMILY_INVENTORY_API_URL = "https://family-inventory-api-662848505444.asia-northeast1.run.app";
      FAMILY_INVENTORY_AGENT_ACTOR = "narinari";

      # daily-podcast plugin の非機密設定。
      # ・LLM は採点 (score) / 要約 (summarize) とも qwen4:35b-a3b-dflash2-nvfp4 に統一
      #   (agent 本体・codex とも同じ tag。hail-mary に載るモデルを 1 本にする)。
      #   どちらも hail-mary 上の Ollama (MLX backend) を aperture 経由で叩く。
      # ・VOICEVOX engine は voicevox.nix の oci-containers で 127.0.0.1:50021 に listen。
      # ・公開 URL は podcast-nginx.nix の vhost (http://khali/podcasts/)。
      # ・Bluesky / GitHub Issues / X (xAI Live Search) を有効化するには
      #   my-secrets/private/daily-podcast-env.age を作って environmentFiles に追加する。
      #   env 例 (詳細は pkgs/hermes-daily-podcast-plugin/README.md):
      #     BLUESKY_HANDLE=narinari.bsky.social
      #     BLUESKY_APP_PASSWORD=xxxx-xxxx-xxxx-xxxx
      #     GITHUB_TOKEN=ghp_xxx        # github_issues source 用 (5000 req/h)。未設定でも anonymous 60 req/h で動く
      #     XAI_API_KEY=xai-xxx         # x source 用。Live Search で X 投稿を集める
      #   secret 追加後は environmentFiles 配列に
      #     config.age.secrets."daily-podcast-env".path
      #   を加え、age.secrets."daily-podcast-env" を定義する。
      DAILY_PODCAST_STATE_DIR = "/var/lib/hermes-podcast";
      DAILY_PODCAST_VOICEVOX_URL = "http://127.0.0.1:50021";
      # podcast クライアント (Overcast 等) は短いホスト名を validation 拒否するので
      # Tailscale MagicDNS の FQDN を使う。Tailnet 内なら名前解決できる。
      DAILY_PODCAST_PUBLIC_BASE_URL = "http://khali.taild10c60.ts.net/podcasts";
      DAILY_PODCAST_DEFAULT_SPEAKER_ID = "2"; # 四国めたん ノーマル
      # Podcast 全体の author / owner 表示名 (個別 topic ではなくシリーズ管理者の名前)
      DAILY_PODCAST_AUTHOR = "friday hermes";
      # 採点 (HIGH/MID/LOW 分類) も agent 本体と同じ tag に統一。理由:
      # - qwen3.5:4b-mlx は thinking を止められず (/no_think, think:false 無効)、
      #   長い候補リストで reasoning が max_tokens を食い潰して空応答になる
      # - 別モデルにするとロード切替が発生し hail-mary (64GB) で Metal OOM を誘発
      # qwen3.8 27B は 40 候補一括で実測 ~260s (mxfp8 時点)。qwen4 は生成 2 倍以上だが
      # 40 候補一括の実測は未取得。plugin 側の
      # 採点タイムアウトは 600s (score.py:SCORE_TIMEOUT_SECONDS) に延長済み。
      HERMES_DAILY_PODCAST_SCORE_MODEL = "qwen4:35b-a3b-dflash2-nvfp4";
      # 要約・翻訳: 本文を読んで日本語に書き起こす重い作業も同じモデルで行う。
      # 別モデルにするとロード切替が発生するため、採点と同一 tag に揃えている。
      HERMES_DAILY_PODCAST_SUMMARIZE_MODEL = "qwen4:35b-a3b-dflash2-nvfp4";
      # 旧 LLM_MODEL は SCORE/SUMMARIZE 未設定時の fallback として効く後方互換。
      # 新規キーが両方セット済みなので参考値扱いで残しておく (削除しても挙動は同じ)。
      HERMES_DAILY_PODCAST_LLM_MODEL = "qwen4:35b-a3b-dflash2-nvfp4";

      # goldpoint-meisai plugin の設定 (いずれも非機密)。ログイン ID/パスワードは
      # Bitwarden の collection `hermes-agent` にあるアイテムから bw.py が実行時に取得する
      # (bw CLI とマスターパスワードファイルは hermes-bitwarden.nix が供給)。
      # アイテム ID は `bw list items --search goldpoint | jq -r '.[].id'` で確認。
      GOLDPOINT_BW_ITEM_ID = "190e484d-415b-4f47-8a7b-aa890067493d"; # Bitwarden アイテム "yodobashi.com"
      GOLDPOINT_STATE_DIR = "/var/lib/hermes-goldpoint"; # CSV 保存先 + gdrive_token.json
      GOLDPOINT_DRIVE_FOLDER = "家計/goldpoint"; # アップロード先 Google Drive フォルダ (マイドライブ直下から相対)
      # 手動の `hermes cron run` はサービス外 (sudo の PATH) で動くため絶対パスで渡す。
      GOLDPOINT_XVFB = "${pkgs.xvfb}/bin/Xvfb";
      # 旧 AGENT_BROWSER_EXECUTABLE_PATH (v0.23 で廃止) へのフォールバックに頼らず明示する。
      GOLDPOINT_CHROMIUM = "${chromium}/bin/chromium";
    };
  };

  # narinari ユーザーが /var/lib/hermes/.hermes/.env を読めるようにする
  # (container.enable=false 時は hostUsers が効かないため明示)
  users.users.narinari.extraGroups = [ "hermes" ];

  # ── Claude Code OAuth credentials を hermes user の作業ディレクトリへ seed ──
  # agenix は復号 snapshot を /run/agenix/<name> に read-only で配置する。
  # 一方 claude CLI は token refresh で credentials.json を上書きするため、
  # agenix の path 直接配備は使えない (refresh が EROFS で失敗する / 次回 activation で巻き戻る)。
  # → snapshot を hermes 書き込み可な /var/lib/hermes/.claude/ に oneshot で copy。
  #   既存ファイルがあれば上書きしない (refresh 後の最新トークンを尊重)。
  # agenix は systemd unit ではなく system.activationScripts ベースで /run/agenix/<name>
  # を seed する。activation は systemd 起動前に走るため、ここで `agenix.service` を
  # 依存に書く必要はない (実際には存在しないユニットで指定すると起動失敗する)。
  # wantedBy に multi-user.target も含めて、rebuild switch 時に既に active な
  # hermes-agent.service の Wants 追加だけでは trigger されない問題を回避する。
  systemd.services.hermes-agent-credentials = {
    description = "Seed hermes claude code OAuth credentials from agenix snapshot (first-run only)";
    before = [ "hermes-agent.service" ];
    wantedBy = [
      "multi-user.target"
      "hermes-agent.service"
    ];
    serviceConfig = {
      Type = "oneshot";
      RemainAfterExit = false;
    };
    script = ''
      set -eu
      dst=/var/lib/hermes/.claude
      ${pkgs.coreutils}/bin/install -d -m 0700 -o hermes -g hermes "$dst"

      # delegate 用 settings.json (permissions allow/deny) は毎回上書き — Nix が source of truth。
      ${pkgs.coreutils}/bin/install -m 0640 -o hermes -g hermes \
        ${hermesClaudeSettings} "$dst/settings.json"

      # OAuth credentials は初回のみ seed。token refresh で書き換わるため上書きしない。
      if [ ! -f "$dst/.credentials.json" ]; then
        ${pkgs.coreutils}/bin/install -m 0600 -o hermes -g hermes \
          ${config.age.secrets."hermes-claude-credentials".path} \
          "$dst/.credentials.json"
      fi

      # ── Google Workspace skill credentials (bundled skill が参照するパス) ──
      # client_secret / token とも skill の setup.py・token refresh が書き換えるため
      # 初回のみ seed する (claude credentials と同じ方針)。
      ghome=/var/lib/hermes/.hermes
      # fresh install では hermes-agent.service 起動前で .hermes が無い可能性がある。
      # 既存ディレクトリの mode (2770, setgid) には触らない。
      [ -d "$ghome" ] || ${pkgs.coreutils}/bin/install -d -m 2770 -o hermes -g hermes "$ghome"
      if [ ! -f "$ghome/google_client_secret.json" ]; then
        ${pkgs.coreutils}/bin/install -m 0660 -o hermes -g hermes \
          ${config.age.secrets."hermes-google-client-secret".path} \
          "$ghome/google_client_secret.json"
      fi
      if [ ! -f "$ghome/google_token.json" ]; then
        ${pkgs.coreutils}/bin/install -m 0660 -o hermes -g hermes \
          ${config.age.secrets."hermes-google-token".path} \
          "$ghome/google_token.json"
      fi
    '';
  };
}
