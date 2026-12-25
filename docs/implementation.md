# 実装と検証

## 動作検証環境

検証環境は Ubuntu 26.04 amd64、Ryzen 7 5700X、RAM 64 GiB、RX 7900 XTX 24 GiB、Mesa RADV です。ほかの GPU、OS、量子化形式は未検証です。

## Adaptive DFlash2 と入力処理

- [adaptive.patch](../adaptive.patch) はドラフトの16行を1回で語彙に射影し、先頭のアンカーを除く最大15候補を扱います。greedy 時のみ8候補目以降に追加の確信度条件 0.65 を使い、8〜9候補しか残らない場合は7候補に戻します。行列演算の順序が変わるため、温度0でも回答が変わることがあります。
- [tails.patch](../tails.patch) は入力末尾に128、256、384、512行の処理幅を使い分けます。[xtx.rb](../xtx.rb) は入力処理用の領域をGPUに保持し、ドラフト用バッファの自己コピーを省きます。
- Q4_K の係数がブロック内で共通であることを読み込み時に検査し、検証シェーダーで重複する計算を削減します。8行版では共有メモリの配置も調整します。通常の任意の Q4_K モデルに適用できる前提ではありません。
- `MODE=fixed` でも上記の入力・メモリ・シェーダー最適化を使います。サーバーは単一ユーザー向けで、RAM キャッシュは 4096 MiB です。

Terminal-Bench 2.1 の6課題では、最大15候補の adaptive と最大7候補の fixed はどちらも全問に合格しました。合計時間はそれぞれ178.9秒と201.0秒でした。各構成を1回ずつ測定しており、解法やコマンドの待ち時間の違いを含みます。掲載したベンチマークの入力はすべてテキストです。[課題別の結果と測定条件](../RESULTS.md)

## 上流の実行スケジュール改善

[上流エンジンの計測記録](https://github.com/kazuho/citri-museglimmer15-rx7900xtx/blob/main/benchmark-muse-glimmer.md) を参考に、固定したエンジン `5120a60` に次の変更を移植しました。[変更前後の比較](../RESULTS.md#実行スケジュールの比較) を掲載しました。更新には `./build.sh` での再ビルドが必要です。

- adaptive は1グループを最大8層に広げます（上流 `e58e4d3`）。通常は52層を13組から7組にまとめ、作業領域とグループ間の処理を減らします。ドラフトが参照する層が同じ組に2つ入る場合は組を分割します。`CITRI_XTX_GROUP_LAYERS=4` で従来の幅に戻せます。fixed は4層のままです。
- [drafter-kv.patch](../drafter-kv.patch) はドラフトの V キャッシュ書き込みと K の回転処理を並行して実行できるようにします（上流 `969a8a9`・`d256fde` の改善の一部）。両方の完了を待ってから K キャッシュを書き込みます。adaptive と fixed の両方に適用します。
- `CITRI_XTX_POLL=1` で短いGPU処理の完了をCPUで繰り返し確認します（上流 `0b79aad`）。割り込みからの復帰待ちを減らす代わりにCPU時間と消費電力が増える可能性があります。既定では無効です。長い入力の一括処理は引き続きブロックして待ちます。

比較時は同じモデルと起動引数で、4層・8層それぞれについてポーリングの有無を切り替えます。条件ごとにサーバーを再起動し、別端末で `python3 bench-agent.py` を実行します。各条件を交互に3回以上測り、回答とツール呼び出しを確認したうえで、所要時間の中央値、生成トークン数、再利用トークン数、VRAM と CPU 使用率を比較してください。4層に戻してもドラフトのKV処理の変更は残ります。変更前の性能を再現する場合は従来版のビルドを使ってください。

## 画像処理と VRAM

GPU で未キャッシュの画像を処理する際は、入力用の一時領域をいったん VRAM から解放し、次の入力処理で再確保します。RX 7900 XTX 24 GiB、adaptive、Q8_0 の GPU エンコードで、反復テキストと PNG（800×520）・JPEG（900×540）の2枚を含む入力130,306トークンを処理し、画像の英数字と図形を正しく読み取れました。約25 ms 間隔で観測したカード全体の VRAM 使用量の最大値は約21.3 GiB でした。解像度や他のプロセスによって変わります。[画像入力の設定](usage.md#画像入力mmproj)

## 制御ベクトルの実装

Citri は有効化の際に指定した層に次の投影を適用します。[制御ベクトルの設定](usage.md#muse-glimmer-15-の制御ベクトル)

`h -= scale * dot(h, v) * v`

投影は `muse_norm_scalar` の融合カーネル内で branch 加算と次の attention norm の量子化の間に実行します。この経路では層ごとの追加ディスパッチが不要です。CLI と環境変数は同じ融合カーネルを使います。適用対象は推論中のターゲットモデルの層出力に限ります。

- [cvec-norm.patch](../cvec-norm.patch) は `muse_norm_scalar` に control vector 用パラメータと
  workgroup 内の dot product・残差更新を追加します。[build-cvec.sh](../build-cvec.sh) が
  `build/optimized/muse_norm_scalar_project.spv` と、融合が無効な場合のフォールバック用
  `project.spv` / `project_prompt.spv` を生成します。`optimize.sh` からも実行されます。
- [cvec.rb](../cvec.rb) は stock の FFN branch 繰り越しと 4 演算融合を維持したまま、層 `L` の
  ベクトルを次の層 `L+1` の attn norm 融合 unit に渡します。group 末尾の層
  （通常の8層構成では 7, 15, …, 47, 51）は `add_normalized` の融合 unit 内で投影します。
- 制御ベクトルの arena 予約は 4 words（16 バイト）単位に切り上げ、後続の weight・
  活性化バッファのアラインメントを崩しません。投影を融合できない場合
  （`CITRI_NORM_ADD=0` など）は従来の standalone `op43` 経路にフォールバックします。
- 3 回反復した性能・合格率の比較は [RESULTS.md](../RESULTS.md) を参照してください。

## エージェント利用時の最適化

更新後にサーバーを再起動してください。
`./serve.sh --cvec-mode project` で以下が有効になります。投影強度、対象層、DFlash の信頼度しきい値は従来どおりです。

- ツール定義を含む先頭のシステムメッセージが 512 トークン以上で最初の保存対象区間内に収まるとき、最初の `<|eot|>` 直後にも状態を保存します。同じセッションキーで先頭トークン列が完全一致した場合に再利用します。RAM の既存予算内で 1 件約 139 MiB を使い、初回は保存コストがかかります。`CITRI_AGENT_PREFIX=0` で無効化できます。
- adaptive の短い入力末尾（63 トークン以下）を一度に最大 16 行処理します。`CITRI_AGENT_TAIL16=0` で 8 行に戻せます。保存位置や処理幅により浮動小数点の丸めが変わり、温度 0 でも生成文が変わる場合があります。
- 履歴に現れる特殊トークン候補を一度の走査で絞り、本文中の記号の扱いは既存のトークナイザーに任せます。`CITRI_INDEX_SPECIALS=0` で無効化できます。
- 融合シェーダーは投影方向の読み取り値を内積と残差更新で共有し、Q8 出力のないグループ末尾では統計計算前に残差を書き出します。
- 全フェーズが温度 0 のとき、DFlash の候補ごとに 16 個の ID と確率表を構築する処理を省きます。`CITRI_FAST_GREEDY=0` で従来の候補選択に戻せます。
- 特殊トークン分割後の通常テキストが完全一致する場合にトークン列を再利用します。ツール定義や履歴の文字列と ID を語彙ごとに RAM に保持します。概算 4 MiB の LRU で、語彙を閉じると破棄します。リクエスト間での保持を避けたい場合は `CITRI_PIECE_CACHE=0` を指定してください。KV キャッシュとは独立しています。

`TEST_CVEC=1 BENCH_GREEDY=1 bash test.sh` で各層の GGUF データ、部分適用とフォールバック、候補列と乱数状態、履歴のトークン列を確認し、CPU 処理を計測できます。

## 参照元とライセンス表示

- Kazuho Oku 氏の [Citri エンジン PR #2](https://github.com/kazuho/citri-museglimmer15-rx7900xtx/pull/2) と [Citri コア](https://github.com/kazuho/citri/tree/1d173e9e1e47577c7782370d8f8edb7be8b0e36a) — [MIT](../licenses/citri.txt)
- [7900-xtx の Muse Glimmer 実装](https://github.com/jarojarojaro-jaro/7900-xtx/tree/a6cbbd9ce230d0bc8e4181f90096a4bde78be1c6/muse-glimmer-1.5-30b/citri) の Unsloth 互換パッチと API アダプタを利用・改変 — [MIT](../licenses/7900-xtx.txt)
- [llama.cpp](https://github.com/kazuho/llama.cpp/tree/385e30ae52aa22bfaa56e6f10773e60801e3027b) — [MIT](../licenses/llama.cpp.txt)
