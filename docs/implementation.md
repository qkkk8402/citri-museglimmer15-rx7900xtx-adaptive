# 実装と検証

## 動作検証環境

検証環境は Ubuntu 26.04 amd64、Ryzen 7 5700X、RAM 64 GiB、RX 7900 XTX 24 GiB、Mesa RADV です。ほかの GPU、OS、量子化形式は未検証です。

この環境の Vulkan ドライバーはスパースメモリの割り当てに64 KiB境界を要求します。上流エンジン（`841a1d5` 以降）でセッション領域と共有領域の境界が64 KiBに揃えられたため、ローカルの `sparse-page.patch` は撤去しました。

## DFlash2 と入力処理

エンジン `314a07e`（0.4.2 以降の `main`）と Citri コア 0.2.2（`6e5afc5`）を使用します。層を最大8層ずつまとめる処理、ドラフトのKV書き込みとRoPEの並行処理、短いGPU処理のポーリング、GPU上での状態初期化、スナップショットのバックグラウンドコピー、64トークンINT8 prefill、128/256/384末尾バッチ、16行検証最適化、短い末尾の16行化、DFlash2検証コスト再調整はすべて上流に含まれています。`CITRI_XTX_POLL=0` は短い処理もブロッキング待機に切り替えます。

- 上流の best-first は深さに応じて候補確率を補正し、推定検証コストから幅を選びます。枝ごとのRoPE位置と祖先マスクを設定し、採択経路のKVと特徴量を詰めます。`MODE=fixed` はこの検証の幅を8行に制限します。[上流の候補選択](https://github.com/kazuho/citri-museglimmer15-rx7900xtx/blob/314a07ebea9fa66d2c4372803d4183c6b6919f95/lib/citri/engine/museglimmer15/rx7900xtx/dflash2.rb)
- IQ4_XSにはブロックごとに係数が異なるQ4_Kも含まれます。ローカルの16行シェーダーは全係数を読み、SwiGLUと量子化用最大値計算にも対応します。`CITRI_IQ4_TREE=1` 単独では上流の候補探索を既定で8行幅に制限します。
- IQ4_XSの入力処理オプションでは、FP16行列積のタイルを64行×128トークンにし、共有メモリの行間隔を136バイトにします。入力末尾の129〜192トークンには192トークン用スケジュールを使います。[prefill-tile.patch](../patches/local/prefill-tile.patch)

Terminal-Bench の合計時間にはモデルが選んだ解法の生成時間とツールの実行時間が含まれます。0.4.1（各構成 3 周）と旧版の測定値を掲載しています。[測定結果](../RESULTS.md)

## 画像処理と VRAM

GPU で未キャッシュの画像を処理する際は、入力用の一時領域をいったん VRAM から解放し、次の入力処理で再確保します。RX 7900 XTX 24 GiB、adaptive、Q8_0 の GPU エンコードで、反復テキストと PNG（800×520）・JPEG（900×540）の2枚を含む入力130,306トークンを処理し、画像の英数字と図形を正しく読み取れました。約25 ms 間隔で観測したカード全体の VRAM 使用量の最大値は約21.3 GiB でした。解像度や他のプロセスによって変わります。[画像入力の設定](usage.md#画像入力mmproj)

## 制御ベクトルの実装

Citri は有効化の際に指定した層に次の投影を適用します。[制御ベクトルの設定](usage.md#muse-glimmer-15-の制御ベクトル)

`h -= scale * dot(h, v) * v`

投影は `muse_norm_scalar` の融合カーネル内で branch 加算と次の attention norm の量子化の間に実行します。この経路では層ごとの追加ディスパッチが不要です。CLI と環境変数は同じ融合カーネルを使います。適用対象は推論中のターゲットモデルの層出力に限ります。

- [cvec-norm.patch](../patches/local/cvec-norm.patch) は `muse_norm_scalar` に control vector 用パラメータと
  workgroup 内の dot product・残差更新を追加します。[scripts/build-cvec.sh](../scripts/build-cvec.sh) が
  `build/optimized/muse_norm_scalar_project.spv` と、融合が無効な場合のフォールバック用
  `project.spv` / `project_prompt.spv` を生成します。`scripts/optimize.sh` からも実行されます。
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

- Kazuho Oku 氏の [Citri エンジン (`314a07e`)](https://github.com/kazuho/citri-museglimmer15-rx7900xtx/tree/314a07ebea9fa66d2c4372803d4183c6b6919f95) と [Citri コア 0.2.2 (`6e5afc5`)](https://github.com/kazuho/citri/tree/6e5afc54845951091411486ba79324d03f19ed85) — [MIT](../licenses/citri.txt)
- [7900-xtx の Muse Glimmer 実装](https://github.com/jarojarojaro-jaro/7900-xtx/tree/a6cbbd9ce230d0bc8e4181f90096a4bde78be1c6/muse-glimmer-1.5-30b/citri) の Unsloth 互換パッチと API アダプタを利用・改変 — [MIT](../licenses/7900-xtx.txt)
- [llama.cpp](https://github.com/kazuho/llama.cpp/tree/385e30ae52aa22bfaa56e6f10773e60801e3027b) — [MIT](../licenses/llama.cpp.txt)
