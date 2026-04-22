# 予算管理ツール

少人数の団体で使うことを想定した、Git と相性のよい簡易予算管理ツールです。

## 注意

通常の運用では `ledger.tsv` や `balance.dat` を直接編集しないでください。
記録の追加や修正は `./update.sh` を使い、台帳・残高・Git 履歴の整合性を保ってください。

## ファイル構成

- `ledger.tsv`: すべての記録を保存する台帳。各行に `entry_id` が付き、正本として扱います。
- `balance.dat`: 現在の残高。`ledger.tsv` から自動で再計算されます。
- `update.sh`: 記録を1件追加または修正し、残高を再計算し、Git リポジトリ内なら commit まで行います。
- `report.sh`: 現在残高や、指定期間内に集金した人の一覧を表示します。

## category

- `collection`: 人から集めたお金。`--person` が必須です。
- `expense`: 通常の支出です。
- `other`: 上のどちらにも当てはめにくい記録です。`--kind income|expense` が必須です。

## 使い方の例

```bash
./update.sh add --category collection --amount 1000 --title "春の集金" --person "佐藤"
./update.sh add -c collection -a 1000 -t "春の集金" -p "佐藤"
./update.sh add --category expense --amount 800 --title "フィルター購入"
./update.sh add --category other --kind income --amount 500 --title "寄付"
./update.sh amend --id 2604.001 --amount 1200
./update.sh amend --id 2604.001 --person "John" --title "4月分集金"
./report.sh balance
./report.sh collected-people --days 180
./report.sh collected-people -d 180
./report.sh collected-people --since 2025-10-01 --until 2026-03-31
./report.sh collected-people -s 2025-10-01 -u 2026-03-31
./report.sh collected-people --days 180 --until 2026-03-31
```

## 補足

- `ledger.tsv` を正本として扱ってください。
- `balance.dat` は `update.sh` の追加・修正時に毎回再計算されます。
- まだ Git リポジトリでない場所では、`update.sh` はファイル更新のみ行い、commit は行いません。
- 既存の `entry_id` なし台帳は、次回 `update.sh` 実行時に自動で移行されます。
- `--days` は単独でも使えますし、`--until` と組み合わせることもできます。
