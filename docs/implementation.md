# 実装と検証

## 動作検証環境

検証環境は Ubuntu 26.04 amd64、Ryzen 7 5700X、RAM 64 GiB、RX 7900 XTX 24 GiB、Mesa RADV です。ほかの GPU、OS、量子化形式は未検証です。

この環境の Vulkan ドライバーはスパースメモリの割り当てに64 KiB境界を要求します。上流エンジン（`841a1d5` 以降）でセッション領域と共有領域の境界が64 KiBに揃えられたため、ローカルの `sparse-page.patch` は撤去しました。

## DFlash2 と入力処理

上流エンジン（[engine.lock](../engine.lock)）と Citri コア（[core.lock](../core.lock)）を使用します。層を最大8層ずつまとめる処理、ドラフトのKV書き込みとRoPEの並行処理、短いGPU処理のポーリング、GPU上での状態初期化、スナップショットのバックグラウンドコピー、64トークンINT8 prefill、再符号化時の64刻みの末尾バッチ（ほかは128刻み）、16行検証最適化、短い末尾の16行化、DFlash2検証コスト再調整はすべて上流に含まれています。`CITRI_XTX_POLL=0` は短い処理もブロッキング待機に切り替えます。

- 上流の best-first は深さに応じて候補確率を補正し、推定検証コストから幅を選びます。枝ごとのRoPE位置と祖先マスクを設定し、採択経路のKVと特徴量を詰めます。`MODE=fixed` はこの検証の幅を8行に制限します。[上流の候補選択](https://github.com/kazuho/citri-museglimmer15-rx7900xtx/blob/main/lib/citri/engine/museglimmer15/rx7900xtx/dflash2.rb)
- 実験的な IQ4_XS 向け独自シェーダー経路は通常ビルドから切り離し、[patches/archive/iq4/](../patches/archive/iq4/README.md) に退避しています。`--quant IQ4_XS` は上流の非 recode 経路で動作します。

Terminal-Bench の合計時間にはモデルが選んだ解法の生成時間とツールの実行時間が含まれます。0.4.1（各構成 3 周）と旧版の測定値を掲載しています。[測定結果](../RESULTS.md)

## モデル読み込み

GGUF の文字列配列は長さを64 KiB単位のバッファから読み取ります。Q4_K を上流の16行形式に再符号化する際は、読み取り専用のメモリマップから直接変換し、テンソルごとにマッピングを解除します。マップ作成が失敗したときは既存の分割読み込みに戻ります。変換済みの重みはディスクに保存しません。

## セッションとVRAM

セッション保存時は、次回の会話継続判定に使う入力末尾を `prompt_end` として保持します。最終チェックポイントの位置が現在位置と同じで、状態とメタデータも一致する場合、`live_checkpoint` を記録し、ファイルには状態を1回だけ書きます。復元時にはこの状態をチェックポイントとしても登録します。旧ファイルでは従来と同じく最終チェックポイント位置から入力末尾を推定します。

[バックポート](../patches/upstream/README.md) #51 では、各セッションのKVキャッシュを先頭16,384トークン以降も16,384トークン単位で必要に応じて確保します。セッション数の自動選択は各セッションが最大長まで伸びたときの必要量を使います。#52 はメインモデルとDFlash2の出力ヘッドを共有し、順に実行される層グループで一時領域を再利用します。空いたメモリを追加セッションに使うため、固定セッションでの節約量と通常起動時の使用量の差は異なります。

## 画像処理と VRAM

#53 はGPU画像エンコーダーが120秒間使われないとGPUロックを取得して解放します。次の画像で再ロードが発生します。

GPUで画像を処理する際、空き容量が足りなければドラフター用の領域を一時的に解放し、テキスト処理の再開時に再確保します。旧構成の測定では、RX 7900 XTX 24 GiB、adaptive、Q8_0 の GPU エンコードで、反復テキストと PNG（800×520）・JPEG（900×540）の2枚を含む入力130,306トークンを処理し、画像の英数字と図形を正しく読み取れました。約25 ms 間隔で観測したカード全体の VRAM 使用量の最大値は約21.3 GiB でした。解像度や他のプロセスによって変わります。[画像入力の設定](usage.md#画像入力mmproj)

## 制御ベクトルの実装

Citri は有効化の際に指定した層に次の投影を適用します。[制御ベクトルの設定](usage.md#muse-glimmer-15-の制御ベクトル)

`h -= scale * dot(h, v) * v`

投影は `muse_norm_scalar` の融合カーネル内で branch 加算と次の attention norm の量子化の間に実行します。この経路では層ごとの追加ディスパッチが不要です。CLI と環境変数は同じ融合カーネルを使います。適用対象は推論中のターゲットモデルの層出力に限ります。

- [cvec-norm.patch](../patches/local/cvec-norm.patch) は `muse_norm_scalar` に control vector 用パラメータと
  workgroup 内の dot product・残差更新を追加します。[scripts/build-cvec.sh](../scripts/build-cvec.sh) が
  `build/optimized/muse_norm_scalar_project.spv` と、融合が無効な場合のフォールバック用
  `project.spv` / `project_prompt.spv` を生成します。`build.sh` から自動的に実行されます。
- [server/cvec.rb](../server/cvec.rb) は stock の FFN branch 繰り越しと 4 演算融合を維持したまま、層 `L` の
  ベクトルを次の層 `L+1` の attn norm 融合 unit に渡します。group 末尾の層
  （通常の8層構成では 7, 15, …, 47, 51）は `add_normalized` の融合 unit 内で投影します。
- 制御ベクトルの arena 予約は 4 words（16 バイト）単位に切り上げ、後続の weight・
  活性化バッファのアラインメントを崩しません。融合投影があるグループだけで専用の正規化シェーダーを読み込みます。
- グループ末尾の加算に投影を融合できない場合は独立命令 `op43` を記録し、そのグループだけで
  `project.spv` と `project_prompt.spv` を読み込みます。`CITRI_NORM_ADD=0` はこの経路を
  グループ末尾で強制する検証用設定です。途中の層は融合したままで、計算順の違いにより出力が変わる場合があります。
- 3 回反復した性能・合格率の比較は [RESULTS.md](../RESULTS.md) を参照してください。

## キャッシュと入力末尾

先頭のシステムメッセージの再利用、既知の会話先頭のトークン再利用、特殊トークン索引は上流の実装を使用します。

16行対応時の短い入力末尾の最大16行処理（PR #23）は上流へ取り込まれました。廃止した実験機能の測定値は [過去の評価](opt-in-evaluation.md#廃止した実験機能) に記録しています。

## 参照元とライセンス表示

- Kazuho Oku 氏の [Citri エンジン](https://github.com/kazuho/citri-museglimmer15-rx7900xtx)（固定 SHA は [engine.lock](../engine.lock)）と [Citri コア](https://github.com/kazuho/citri)（固定 SHA は [core.lock](../core.lock)） — [MIT](../licenses/citri.txt)
- [7900-xtx の Muse Glimmer 実装](https://github.com/jarojarojaro-jaro/7900-xtx/tree/a6cbbd9ce230d0bc8e4181f90096a4bde78be1c6/muse-glimmer-1.5-30b/citri) の Unsloth 互換パッチと API アダプタを利用・改変 — [MIT](../licenses/7900-xtx.txt)
- [llama.cpp](https://github.com/kazuho/llama.cpp/tree/385e30ae52aa22bfaa56e6f10773e60801e3027b) — [MIT](../licenses/llama.cpp.txt)
