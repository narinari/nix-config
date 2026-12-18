# kindle-export: calibre ライブラリの Kindle (KFX) 本を EPUB / CBZ に変換して
# NAS へ書き出す CLI。使い方は docs/kindle-epub.md。
{
  lib,
  python3Packages,
  calibre,
}:

python3Packages.buildPythonApplication {
  pname = "kindle-export";
  version = "0.1.0";
  pyproject = true;

  src = lib.cleanSource ./.;

  build-system = [ python3Packages.setuptools ];

  nativeCheckInputs = [ python3Packages.pytestCheckHook ];

  # calibre-debug を実行時 PATH に入れる。~/.config/calibre (KFX Input) は
  # ユーザーのものをそのまま使うので HOME 等は触らない
  makeWrapperArgs = [
    "--prefix"
    "PATH"
    ":"
    (lib.makeBinPath [ calibre ])
  ];

  pythonImportsCheck = [ "kindle_export" ];

  meta = {
    description = "Export Kindle KFX books from a calibre library to EPUB/CBZ on a NAS";
    license = lib.licenses.mit;
    platforms = lib.platforms.unix;
    mainProgram = "kindle-export";
  };
}
