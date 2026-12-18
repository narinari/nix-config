# calibre (電子書籍の管理・変換)
#
# - Kindle 購入本の EPUB 化に使う。運用手順は docs/kindle-epub.md を参照。
# - ライブラリ (metadata.db) は khali のローカルに置き、変換済みのファイルだけを
#   jarvis の Samba 共有 (/mnt/tanabe-media の Books / Comics) へ書き出す。
#   calibre はライブラリをネットワーク共有に置くことを非推奨としているため。
# - プラグイン (DeDRM / KFX Input) は Nix で固定しない。Kindle アプリのビルドに
#   合わせて頻繁に差し替えるため、`calibre-customize -a <zip>` で手動導入する。
{ pkgs, outputs, ... }:
{
  home.packages = [
    pkgs.calibre
    # 一括書き出し CLI (docs/kindle-epub.md の「一括書き出し」)
    outputs.packages."${pkgs.stdenv.hostPlatform.system}".kindle-export
  ];
}
