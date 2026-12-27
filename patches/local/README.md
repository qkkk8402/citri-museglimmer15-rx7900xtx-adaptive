# 独自パッチの管理

[上流 PR](../upstream/README.md) の適用後に、[engine-patches.sh](../../engine-patches.sh) で共通の変更を加えます。適用順はスクリプトで管理します。

| 対象 | ファイル | 更新時の確認点 |
|---|---|---|
| 共通 | [generation-options.patch](generation-options.patch) | バックポートごとの切り替え。PR の撤去時は該当箇所も見直す |
| 共通 | [sparse-page.patch](sparse-page.patch) | 64 KiB 境界。上流の確保処理と見積もりの両方を確認する |
| 共通 | [profile-extras.patch](profile-extras.patch) | GPU 計測用の追加コマンド |
| 共通 | [portable-shaderc.patch](portable-shaderc.patch) | ローカルの shaderc を使ったビルド |
| adaptive | [iq4-engine.patch](iq4-engine.patch) | IQ4_XS 用の入力処理と検証カーネル |
| IQ4 シェーダー | [prefill-tile.patch](prefill-tile.patch) | 入力処理のタイル形状 |
| CVEC シェーダー | [cvec-norm.patch](cvec-norm.patch) | 制御ベクトルの適用 |

[上流更新手順](../../docs/usage.md#上流エンジンとコアの更新) に従い、まず `./check-upstream.sh` で適用を検査します。実験終了後のコードは Git 履歴から参照し、[測定結果](../../RESULTS-history.md) と CSV を残します。
