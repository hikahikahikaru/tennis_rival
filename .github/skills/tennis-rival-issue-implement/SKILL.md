---
name: tennis-rival-issue-implement
description: 指定したWBSセルまたはGitHub Issueを読み、対応するIssueを実装・テストし、新規branchから動作確認手順付きPull Requestを作成する。
---

# Tennis Rival Issue実装

## このSkillを使う場面

次のような依頼で使用する。

- `WBSのC70を実装して`
- `このWBSセルから対応Issueを実装してPRを作成して`
- `Issue #85を実装して`
- `このIssueを新しいbranchで実装して、テスト後にPRを作って`

## 入力

次のいずれかを受け取る。

1. Google SheetのセルURLまたはセル範囲。例:
   - `https://docs.google.com/spreadsheets/d/.../edit?gid=1940361088#gid=1940361088&range=C70`
2. GitHub Issue URLまたは番号。例:
   - `https://github.com/hikahikahikaru/tennis_rival/issues/85`
   - `#85`

セルが指定され、Issue番号が直接記載されていない場合は、同じ行のH列を確認する。
セル内容とIssue URL/番号が矛盾する場合は、変更前に停止して確認する。

## 既定値

- リポジトリ: `hikahikahikaru/tennis_rival`
- ベースbranch: `origin/main`
- 作業branch名: `#<Issue番号>`。例: `#85`
- Spreadsheet ID: `1MADV184XrhEJ6X-d15TyFCJZtD9A71Ahd2djrDBkN0o`
- WBSタブ: `WBS`
- 進捗資料: `TENNIS_RIVAL_PROJECT_STATUS.md`

## WBSステータス更新

対象IssueのWBS行を、作業進捗に合わせて更新する。

1. 実装開始前に対象セルから行全体を読み、Issue番号が一致することを確認する。
2. branch作成後、作業を開始した時点で対象行の作業ステータスを`対応中`にする。
3. `flutter analyze`、`flutter test`、その他必要な検証が成功し、PRを作成した時点で
   作業ステータスを`Rv待ち`にする。
4. PR URLが取得できた場合は、Issue番号列に必要に応じてPR番号も追記する。
5. 実装中断、テスト失敗、PR作成失敗のときは`Rv待ち`へ変更せず、状態を`対応中`のまま残す。
6. Merge前にWBSを`完了`へ変更しない。`完了`への更新は
   `tennis-rival-progress-sync` Skillに委ねる。
7. 未指定のWBS行は変更しない。

## TB定義・改訂履歴の更新

IssueでDBのテーブル、列、制約、RLS、権限、またはDB関数のアクセス制御を
変更した場合は、Migrationと同時にGoogle SpreadsheetのTB定義を更新する。

1. `1テーブル1シート`の原則に従い、既存テーブルの定義変更は対応するTBシートへ
   反映し、新規テーブルが必要な場合だけ新しいTBシートを作成する。
2. 新規TB作成や既存TB変更は、Issue本文・Migration・実DB構造に根拠を確認してから
   行う。Issueの指示や実装上の必要性がないDB変更は追加しない。
3. 更新前に、`TB改訂履歴`と各TB定義シートで直前の変更箇所を表す赤文字を確認する。
4. 直前の赤文字は、明示的に黒文字（`#000000`）へ戻す。文字色指定を解除して
   透明表示になる状態を作らない。対象セルに値が書かれている場合は、その値の
   文字色も含めて黒へ戻す。見出しだけでなく備考、選択肢、改定内容などの
   列外・離れた位置のセルも確認して取りこぼさない。
5. 直前に修正対象だったシートの赤いタブ色も、黒へ変えるのではなくタブ色の
   上書きを解除して色なしへ戻す。
6. 今回の変更箇所だけを赤文字にし、今回変更したTBシートと`TB改訂履歴`のタブを
   赤にする。変更していないセルやシートは赤にしない。
7. `TB改訂履歴`へ日付、改定内容、対象シート、改定者を追加し、その新しい行だけを
   赤文字にする。新規TBを作っていない場合も、定義・RLS・権限・関数変更があれば
   改訂履歴へ記録する。
8. `TB一覧`の行やER図に影響がある場合も更新し、今回の変更箇所だけを赤文字とする。
9. WBS `Rv待ち` 更新前に、MigrationとTB定義・改訂履歴・シート色が一致していること
   と、旧赤表示が残っていないことを確認する。

## 開始前の安全確認

1. `README.md` と `TENNIS_RIVAL_PROJECT_STATUS.md` を読む。
2. `git status --short` で既存変更を確認する。
3. 変更とbranch作成を始める前に、共有checkoutを直接変更しない必要がある場合はisolated worktreeへ移す。
4. 未コミットのユーザー変更を上書き、stash、reset、破棄しない。競合する場合は停止して確認する。
5. `origin/main` をfetchし、最新状態を確認する。
6. GitHubのIssue本文、状態、関連Issue、関連PR、Closed by PRを確認する。
7. 同名branch、remote branch、Open/Closed PRが既に存在しないか確認する。
   - 同じIssueのOpen PRがある場合は、新規作成せず停止して確認する。
   - remote branchが存在する場合は、再利用するか新branchにするかを確認する。
8. IssueがClosed、重複、対象外、または仕様が未確定なら、勝手に実装せず確認する。
9. WBS対象行のIssue番号とIssueが一致し、branchを作成した後に作業ステータスを
   `対応中`へ更新する。

## 実装範囲の決定

1. WBSの同じ行から次を読む。
   - Issue名
   - 対象ファイル
   - 実装内容
   - 担当
   - 作業ステータス
   - Issue番号
2. GitHub Issueの次を読む。
   - 概要、目的、背景
   - 対応内容、完了条件
   - 対象外
   - 関連Issue、前提Issue
   - テスト・動作確認要件
3. `TENNIS_RIVAL_PROJECT_STATUS.md` から、現在の実装済み部分、既知の制約、差異、未決事項を確認する。
4. 現在のコードを調査し、Issue本文やWBSの古いファイル名に引きずられず、実際に必要な変更範囲を決める。
5. READMEと実装が異なる場合は、実装前に影響範囲を評価する。仕様が一意に決められない場合はユーザーへ確認する。
6. Issueが大きすぎる場合や独立した前提が未実装の場合は、勝手に全範囲を作り切らず、実装可能な範囲と不足事項を明示して確認する。

## Branch作成

1. 最新の`origin/main`から `#<Issue番号>` branchを作成する。
2. branch名はWBSのIssue番号列とGitHub Issue番号を一致させる。
3. branch作成後、作業対象のIssue番号とベースcommitを記録する。
4. 既存の未追跡ファイルをbranchへ含めない。
5. WBSの対象行が`対応中`になっていることを再確認する。

## 実装ルール

### 参照優先順位

1. ユーザーが今回明示した要件
2. GitHub Issueの完了条件と対象外
3. `README.md` のレイヤー責務、Rule 2、非同期、エラー、テスト、Gitルール
4. `TENNIS_RIVAL_PROJECT_STATUS.md` の現在実装、既知制約、未決事項
5. WBSの対象行
6. 既存コードの実装パターン

### コード方針

- `models / repositories / services / screens / widgets` の責務を混ぜない。
- 文言、色、サイズ、TextStyleは既存のConstantsを利用する。
- 通信失敗を0件や成功として扱わない。
- 非同期処理後は `mounted` とrequest generationを必要に応じて確認する。
- ユーザーIDは表示名ではなく認証済みUUIDを使う。
- Serviceのキャッシュはユーザーごとに分離し、古い通信結果を新しい状態へ混入させない。
- RLS、GRANT、RPC実行権限をクライアント検証の代替ではなくDB側の保護として確認する。
- 新しいDB Migrationは、既存Migrationを書き換えず日時付きファイルを追加する。
- Secret key、`service_role` key、`.env`、個人情報をcommitしない。
- Issueに直接関係しない既存問題は変更しない。

### テスト

ロジック変更ごとに、失敗すると不具合を検出できるテストを追加・更新する。

必要な観点。

- 正常系
- 0件・空データ
- 必須入力・境界値
- 通信エラーと再試行
- 二重送信
- キャッシュと並行呼び出し
- ユーザー切替と古い通信結果
- 未認証・権限なし
- `mounted` 後のState更新
- DB変更がある場合のMigration/RLS確認

最低限、次を実行する。

```powershell
cd mobile
flutter analyze
flutter test
```

必要に応じて、対象testだけを先に実行し、その後に`flutter analyze`と全`flutter test`を実行する。
`flutter test`が成功するまでPRを作らない。

## Commit

- 1つのcommitに関連変更だけを含める。
- 機能変更と設定変更、MigrationとUI変更などは、意味のある単位で分ける。
- commit messageは日本語で、変更箇所と理由が分かるようにする。
- 作成するcommitには次のtrailerを付ける。

```text
Co-authored-by: Copilot <223556219+Copilot@users.noreply.github.com>
```

- push前に`git diff --check`と`git status --short`を確認する。
- commit/push権限がない、認証できない、branch保護に阻まれる場合は、実装結果を残して停止し、理由を報告する。

## Pull Request作成

branchをpushし、`main`をbaseとしてPull Requestを作成する。
タイトルはIssue名に対応した日本語とし、本文に`Closes #<Issue番号>`を含める。
PR作成後、PR URLを対象WBS行へ反映し、作業ステータスを`Rv待ち`へ更新する。

### PR本文テンプレート

```markdown
## 概要

<Issueの目的と実装結果>

Closes #<Issue番号>

## 変更内容

- <変更1>
- <変更2>
- <DB/API/認証上の変更>

## 動作確認

以下を端末またはブラウザで実施してください。各手順を具体的に記載し、
期待結果ごとに必要なスクリーンショットを明示してください。

### 1. <確認シナリオ名>

- 前提:
  - <必要なログイン状態、データ、Supabase起動条件>
- 手順:
  1. <具体的な画面と操作>
  2. <入力値や選択値>
  3. <ボタン、遷移、再起動など>
- 期待結果:
  - <画面表示>
  - <DB/キャッシュ/権限の結果>
- スクリーンショット:
  - [ ] <確認結果が分かる画面名・表示状態1>
  - [ ] <確認結果が分かる画面名・表示状態2>

### 2. <正常系・異常系・権限系の次シナリオ>

- 前提:
- 手順:
- 期待結果:
- スクリーンショット:

### 3. <必要に応じて再起動・ユーザー切替・再試行>

- 前提:
- 手順:
- 期待結果:
- スクリーンショット:

## 自動テスト

- [ ] `flutter analyze`
- [ ] `flutter test`
- [ ] `git diff --check`
- [ ] <DB Migrationや追加検証コマンド>

## 既知の制約・未対応

- <Issue対象外>
- <モバイルDeep Linkやリモート反映など、未確認事項>

## 参考

- <Issue URL>
- <WBSセルURL>
- <進捗文書の対象箇所>
```

## 動作確認項目の作成方法

Issueの完了条件と実際の変更から、次の種類を必要な範囲で作る。

1. 通常の正常系
2. 入力エラー・境界値
3. 通信失敗・再試行
4. 未認証・権限外
5. アプリ再起動・セッション復元
6. ユーザーA/B切替
7. DB登録結果をSupabase Studioで確認
8. 既存機能への回帰確認

手順は「どのアカウントで、どの画面を開き、何を入力し、何を押し、何が見えれば成功か」まで具体化する。
手順だけでは確認結果が伝わりにくい場合は、各シナリオに「必要なスクリーンショット」を記載する。
画面名、操作前後の状態、確認すべき文言やデータを具体的に示し、
ユーザーがそのまま実施・撮影できる粒度にする。
テストコードだけで動作確認を代替しない。取得できなかった確認項目は、
必要な前提と未確認理由をPRへ明記する。

## 完了条件

PR作成前に、次を満たす。

- Issueの完了条件を確認している。
- Issueの対象外を越えていない。
- 実装と関連テストがある。
- `flutter analyze` と `flutter test` が成功している。
- `git diff --check` が成功している。
- DB変更時はMigrationとRLS/権限を確認している。
- DB定義を変更した場合はTB定義と`TB改訂履歴`を更新し、直前の赤文字を黒（`#000000`）へ戻したうえで今回分だけ赤表示にしている。
- branchをpushし、`main`向けPRを作成した。
- 作業中はWBSの対象行を`対応中`へ更新した。
- PR作成後はWBSの対象行を`Rv待ち`へ更新した。
- WBSの未指定行やMerge前の`完了`状態を変更していない。
- PRに、具体的な操作手順、期待結果、必要なスクリーンショットを備えた動作確認手順がある。
- 既存の未追跡ファイルやユーザー変更を含めていない。

## 注意事項

- ユーザーがPR作成まで明示している場合を除き、外部へpush/PR作成する前に確認する。
- Merge、Issue Close、WBSの`完了`更新はこのSkillの既定範囲では行わない。
- WBSは対象Issueの行だけを`対応中`→`Rv待ち`へ更新する。
- PR作成後はPR URLと、実行したテスト結果、未確認の手動項目を報告する。
- 失敗したテストを無視したり、期待結果を推測で成功扱いしたりしない。
