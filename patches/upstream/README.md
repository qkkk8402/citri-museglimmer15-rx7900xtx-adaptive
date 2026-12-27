# 上流 PR のバックポート

基準はエンジン 0.4.1（`b8746f59b03a056dcdf295fac7c27717a25e3888`）。ビルドでは以下のパッチを表の順に適用します。

| PR | コミット | 変更 |
|---|---|---|
| [#17](https://github.com/kazuho/citri-museglimmer15-rx7900xtx/pull/17) | `d7ec0a5a27c16cccb8740993219cbe5db15f571e` | 未登録のツール名の末尾が登録済みの宛先の末尾と一致するとき、宛先名を採用（PR 全体） |
| [#20](https://github.com/kazuho/citri-museglimmer15-rx7900xtx/pull/20) | `ae53ba7fd64beb80be90b7255ae3d471010995bf` | CU モードで INT8 の入力幅を64トークンに変更 |
| [#21](https://github.com/kazuho/citri-museglimmer15-rx7900xtx/pull/21) | `c689ede3d6031c6cfcf3aaa4f0252e39cd31bac9` | 128・256・384トークンの末尾処理と作業領域の共有 |
| [#22](https://github.com/kazuho/citri-museglimmer15-rx7900xtx/pull/22) | `e003103aa3332773391f4dccc202608b11e16568` | 検証シェーダーの同期削減と16行検証のゲート並列実行 |
| [#13](https://github.com/kazuho/citri-museglimmer15-rx7900xtx/pull/13) | `c49dc232f0261dd82afa98715f2ebbf396950162` | 64行以上の prefill でゲートを並列実行する幅条件 |
| [#23](https://github.com/kazuho/citri-museglimmer15-rx7900xtx/pull/23) | `fcae9c4afe9b3750a403c4c4e506cb2265070b5a` | 64トークン未満の末尾を検証可能な最大幅で処理（#21 との重複を避け実装部分のみ。境界テストは test-tails.rb で実施） |
| [#24](https://github.com/kazuho/citri-museglimmer15-rx7900xtx/pull/24) | `8813141d3743f38d8971e374a460a37140e904b7` | 状態のゼロ初期化用文字列を長さ別に再利用 |
| [#25](https://github.com/kazuho/citri-museglimmer15-rx7900xtx/pull/25) | `d9610275dae79962158c65994437a19f44d2c801` | DFlash2 の8行・16行検証の基準時間を19.77・19.97 msに変更 |

[engine-patches.sh](../../engine-patches.sh) の `upstream_prs` 順に fixed と adaptive の共通ソースへ適用します。ファイル名は PR 番号に `.patch` を付けます。IQ4 の192トークン幅などは [iq4-engine.patch](../local/iq4-engine.patch) に分離しています。

#13 は #22 の後に適用します。#22 で全 attention を対象にしているため、#13 からは幅条件だけを取り込みます。64行以上のゲート並列化は既定で有効で、`CITRI_GATE_BESIDE=0` でこの幅の並列化だけを無効にできます。

[generation-options.patch](../local/generation-options.patch) は各 PR 適用後に起動時の切り替えを追加します。[build-upstream-shaders.sh](../../build-upstream-shaders.sh) は固定版のアーカイブから #20・#22 を無効にした場合のシェーダーを生成します。PR を撤去する際はこの2ファイルと [起動設定](../../docs/usage.md#ud-q4-のバックポートと生成設定) も確認してください。特に #20 のタイル形状とディスパッチ数は一致させる必要があります。

## エンジン更新時

1. [更新手順](../../docs/usage.md#上流エンジンとコアの更新) に従い `./check-upstream.sh` に候補の SHA を渡します。各 PR を未変更の候補に照合した後、通常ビルドと同じ順で適用します。
2. `applicable` は順方向に適用可能、`reverse applies` は収録済みの候補、`review` は差分の確認が必要です。変更を加えてマージされた場合もあるため、判定だけで自動削除しません。適用に失敗すると検査は停止します。
3. 上流でマージされても固定版に未収録なら残します。収録を確認したら、ロック更新と同じ変更で該当番号、パッチ、表の行を削除します。一部収録なら残りの差分を作り直し、基準と変更点を記録します。
4. 検査を再実行し、ビルド後に両量子化で `TARGET_QUANT=Q4_K_XL ./test.sh --cvec` と `TARGET_QUANT=IQ4_XS ./test.sh --cvec` を実行します。実機で出力と速度も確認します。
