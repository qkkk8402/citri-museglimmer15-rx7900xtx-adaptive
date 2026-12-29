# 独自パッチの管理

[上流 PR](../upstream/README.md) の適用後に、[scripts/engine-patches.sh](../../scripts/engine-patches.sh) で共通の変更を加えます。適用順はスクリプトで管理します。

| 対象 | ファイル | 既定状態 | 備考 |
|---|---|---|---|
| 共通 | [profile-extras.patch](profile-extras.patch) | 常時適用 | GPU 計測用の追加コマンド（`CITRI_PROFILE_EXTRAS=1` で記録） |
| 共通 | [portable-shaderc.patch](portable-shaderc.patch) | 常時適用 | ローカルの shaderc を使ったビルド |
| CVEC シェーダー | [cvec-norm.patch](cvec-norm.patch), [project.glsl](project.glsl) | 常時ビルド | 制御ベクトルの適用（`CITRI_CVEC` 指定時に使用） |

なお、非 recode K-quant（`UD-Q5_K_M` 等）向けの 16 行ストリップ配置・専用シェーダーおよび Ruby 拡張は、上流エンジンへのパッチ衝突を避けるため独立ディレクトリ [k_strips/](../../k_strips/) にまとめて外出ししています（`CITRI_K_STRIPS=0` で無効化可）。

## オプトイン高速化パッチの使い方と管理

オプトインの独自パッチは、出力再現性を維持するため**いずれも既定ではオフ**です。`scripts/engine-patches.sh` の `local_opt_patches` から、ビルド時に適用するパッチ、`./serve.sh --help` の一覧、API応答の `engine_options.opt_in` を生成します。追加・削除時はパッチファイルとこの一覧を更新します。

- **利用可能な名前を確認する**:
  ```sh
  ./serve.sh --help
  ```
- **個別に有効にする（カンマ区切り・複数指定可）**:
  ```sh
  ./serve.sh --opt <name> --quant Q4_K_XL
  ./serve.sh --opt <name1>,<name2> --quant Q4_K_XL
  ```
- **すべて有効／すべて無効にする**:
  ```sh
  ./serve.sh --opt all --quant Q4_K_XL
  ./serve.sh --opt none --quant Q4_K_XL
  ```
- **撤去・整理の手順**:
  - 上流へ取り込まれた、または不要になったオプトインパッチを撤去する際は、**`patches/local/` からパッチファイルを削除し、`scripts/engine-patches.sh` の `local_opt_patches` から該当 1 行を削除するだけ**で完結します（`serve.sh`・`test/router.sh`・`docs/usage.md` の変更は不要です）。
- **現状**:
  - 現在 `local_opt_patches` に登録されているオプトイン独自パッチはありません（`local_opt_patches=()`）。将来の実験パッチを追加する場合は `patches/local/` にパッチを置き、`scripts/engine-patches.sh` の `local_opt_patches` に 1 行追加します。

## 退避・撤去済みのパッチ

- 旧 `full-attention-k64.patch`（`--opt full64` / `CITRI_FULL64`）は、32-key×2 の厳密 softmax で出力一致を保つ上流提出版 [PR #38](../upstream/README.md)（`patches/upstream/38.patch`）へ置き換えて廃止しました。
- 旧 `penalty-tree.patch` は上流 v0.5.3（`e1df316`）への取り込みに伴い廃止しました。ペナルティ使用時のツリー検証は標準動作です。
- 64 KiB スパース境界（旧 `sparse-page.patch`）および旧バックポート切替（旧 `generation-options.patch`）は上流取り込みに伴い撤去しました。
- 実験的な IQ4_XS 向けパッチ（`iq4-engine.patch`, `prefill-tile.patch`）は保守負担軽減のため通常ビルドから外し、[patches/archive/iq4/](../archive/iq4/README.md) に退避しています。

[上流更新手順](../../docs/usage.md#上流エンジンとコアの更新) に従い、まず `./check-upstream.sh --latest` で適用を検査します。実験終了後のコードは Git 履歴から参照し、[測定結果](../../docs/results-history.md) と CSV を残します。
