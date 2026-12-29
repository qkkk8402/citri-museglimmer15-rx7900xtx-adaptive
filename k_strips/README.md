# K-strips（非 recode K-quant 向け外付け最適化モジュール）

`UD-Q5_K_M` などの非 recode な `Q4_K` / `Q5_K` / `Q6_K` 量子化モデル向けに、可逆な 16 行ストリップ配置と専用 Vulkan シェーダー（1〜8 行 decode/verify、16 行 INT8 WMMA verify、INT8 WMMA prefill）を提供します。`Q4_K_XL`（`:strips` 経路）には干渉しません。

上流 Citri エンジンへのパッチ衝突を避けるため、関連コードはすべてこのディレクトリにまとめています。

## ファイル構成

| ファイル | 役割 |
|---|---|
| [k_strips.c](k_strips.c) | 16 行ストリップ変換の独立 Ruby C 拡張（`build/optimized/k_strips.so`） |
| [muse_k_rows.comp](muse_k_rows.comp) | 1 / 2 / 4 / 8 行 decode・verify シェーダー（通常・SwiGLU） |
| [muse_k_verify_int8.comp](muse_k_verify_int8.comp) | 16 行 INT8 WMMA verify シェーダー（通常・SwiGLU） |
| [muse_k_matrix_int8.comp](muse_k_matrix_int8.comp) | 128×64 INT8 WMMA prefill シェーダー（通常・SwiGLU） |
| [build.sh](build.sh) | `k_strips.so` と `muse_k_*.spv`（12 本）のビルド・`spirv-val` 検証 |
| [k_strips.rb](k_strips.rb) | `Module#prepend` による Ruby 側フック（`Weights`, `MuseGlimmer`, `MuseDrafter`, `MuseVerifier`, `MuseDFlash`, `DFlash2.verify_ms`） |
| [test.rb](test.rb) | パッカ・シェーダー・`verify_ms`・グラフ経路の単体テスト |

## 外部との接続点（4 箇所のみ）

- [build.sh](../build.sh): `bash k_strips/build.sh`
- [server/xtx.rb](../server/xtx.rb): `require_relative '../k_strips/k_strips'`
- [test.sh](../test.sh): `"${args[@]}" k_strips/test.rb`
- [check-upstream.sh](../check-upstream.sh): 上流側ヘルパー（`private_words.glsl`, `relax-shared-memory.rb`）の存在確認

## 無効化・撤去

- 実行時に無効化する場合: `CITRI_K_STRIPS=0` を指定します。
- 撤去する場合: このディレクトリ（`k_strips/`）を削除し、上記 4 箇所の 1 行呼び出しを外します。
