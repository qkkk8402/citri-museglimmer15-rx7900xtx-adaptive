# 独自パッチの管理

[上流 PR](../upstream/README.md) の適用後に、[scripts/engine-patches.sh](../../scripts/engine-patches.sh) で共通の変更を加えます。適用順はスクリプトで管理します。

| 対象 | ファイル | 既定状態 | 備考 |
|---|---|---|---|
| 共通 | [profile-extras.patch](profile-extras.patch) | 常時適用 | GPU 計測用の追加コマンド（`CITRI_PROFILE_EXTRAS=1` で記録） |
| 共通 | [portable-shaderc.patch](portable-shaderc.patch) | 常時適用 | ローカルの shaderc を使ったビルド |
| 共通（オプトイン） | [penalty-tree.patch](penalty-tree.patch) | **既定オフ** | ペナルティ有効時も DFlash2 ツリー検証を使用（`./serve.sh --help` 参照） |
| 共通（オプトイン） | [full-attention-k64.patch](full-attention-k64.patch) | **既定オフ** | 既存の分割規則で `KEYS=64` と FP16 Q パックを使用（コンテキスト容量 `32,768` 以上） |
| CVEC シェーダー | [cvec-norm.patch](cvec-norm.patch), [project.glsl](project.glsl) | 常時ビルド | 制御ベクトルの適用（`CITRI_CVEC` 指定時に使用） |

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
- **注意点**:
  - オプトインパッチは既定経路に対して出力トークン列が変化し得ます（`penalty-tree` は幅 8/16 カーネル差・境界差および `T > 0` の直接抽選、`full-attention-k64` は 64 キー単位 softmax の丸め順序差による）。出力再現性を優先する場合は既定オフのまま利用してください。
  - `full-attention-k64` はコンテキスト容量が `32,768` 未満（例：`4,096`）の場合、短容量での VRAM 増加を防ぐため有効指定時でも自動で既存経路へフォールバックします。
  - v0.5.1 の標準経路も長い full-attention prefill に動的3分割を使います。現行構成では Full64 の Q パック分だけ verifier の arena 割り当てが増えます。RX 7900 XTX の検証構成では容量 32,768、70,000、131,072 で各約29 MiBでした。
  - 簡易比較ベンチマークは `bash bench/local_opts.sh --quick`（約 4 分）、事前確認用は `--precommit`、詳細計測は `--full` で実行できます。

## 退避・撤去済みのパッチ

- 64 KiB スパース境界（旧 `sparse-page.patch`）および旧バックポート切替（旧 `generation-options.patch`）は上流取り込みに伴い撤去しました。
- 実験的な IQ4_XS 向けパッチ（`iq4-engine.patch`, `prefill-tile.patch`）は保守負担軽減のため通常ビルドから外し、[patches/archive/iq4/](../archive/iq4/README.md) に退避しています。

[上流更新手順](../../docs/usage.md#上流エンジンとコアの更新) に従い、まず `./check-upstream.sh --latest` で適用を検査します。実験終了後のコードは Git 履歴から参照し、[測定結果](../../docs/results-history.md) と CSV を残します。
