---
name: tennis-rival-progress-sync
description: 指定したGitHub Issueがmainへ取り込まれた後、TENNIS_RIVAL_PROJECT_STATUS.mdとGoogle DriveのWBSを現在の実装・GitHub状態に同期する。
---

# Tennis Rival 進捗同期

## このSkillを使う場面

次のような依頼で使用する。

- `Issue #107の完了内容を進捗資料に反映して`
- `mainへ取り込まれたIssueの内容でプロジェクト仕様MDとWBSを更新して`
- `Tennis Rivalの進捗を同期して`

## 入力

Issue番号を必ず受け取る。Issue番号が省略され、候補も一意でない場合は確認する。

既定の参照先:

- リポジトリ: `hikahikahikaru/tennis_rival`
- 進捗資料: `TENNIS_RIVAL_PROJECT_STATUS.md`
- Spreadsheet ID: `1MADV184XrhEJ6X-d15TyFCJZtD9A71Ahd2djrDBkN0o`
- WBSタブ: `WBS`

## 実行手順

1. `README.md` と、変更対象のMarkdownを読む。
2. `origin/main` をfetchし、最新HEADと対象Issueを取り込んだPR/commitを確認する。
3. GitHubの対象Issue本文、状態、関連PR、Merge状態、レビュー結果を確認する。
4. `origin/main` と取り込み前のbaseを比較し、変更ファイルと実装内容を確認する。
5. `TENNIS_RIVAL_PROJECT_STATUS.md` で次を更新する。
   - 基準日、`origin/main` HEAD、最新取り込み
   - 対象機能の実装状態
   - Open Issue/PRの状態
   - 残タスクと推奨着手順
   - 実装、GitHub、WBSの差異
   - READMEとの差異
6. Google Spreadsheetの`WBS`で対象Issue名または番号を検索する。
7. 対象行だけを更新する。
   - Issue名
   - 実際の対象ファイル
   - 実装内容
   - 作業ステータス
   - Issue/PR番号
8. `Merge済み・IssueがOpen` のような状態差は、勝手に完了扱いへ統一せず、両方を記録する。
9. 参考資料は読み取り専用とし、更新するのは次の2か所だけにする。
   - `TENNIS_RIVAL_PROJECT_STATUS.md`
   - WBSの対象行
10. 実行後にMarkdownの`git diff --check`、GitHub状態、WBS対象行を再確認する。

## 状態の判定基準

- 実装済み: `origin/main` に実装と必要なテストが存在する。
- Merge済み: 関連PRがGitHub上でMergedになっている。
- Issue完了候補: Issueの完了条件を実装・検証で満たし、Closeだけが残っている。
- Issue完了: GitHub IssueがClosedになっている。
- 部分実装: UI、DB、認証などの一部だけが`main`に存在する、またはレビュー未対応が残る。

## 注意事項

- 既存の未追跡ファイルやユーザー変更を上書きしない。
- 未指定のSheet行、README、コード、DB、Migrationを更新しない。
- READMEと実装が異なる場合は、推測せず差異として記録する。
- Issue本文が不正確な場合は、本文を正とせず実装・PR・Sheetを突合する。
- WBSの更新前に必ず対象セルを検索して行番号を確認する。
- 作業ステータスは単にPR Merge済みだけで決めず、Issueの完了条件を確認する。
