# terraform-aws

Terraform の state を置く AWS の土台を管理する。

- state のバケット（S3、SSE-KMS、バージョニング）と、暗号化の KMS の鍵
- GitHub Actions から入るための OIDC プロバイダと IAM ロール
- 監査（CloudTrail）と、設定の変更・state へのアクセスを Discord に知らせる通知（EventBridge）

`../terraform`（本体）とは別の root にしている。使う権限が違う（こちらは IAM や KMS を変更する）ため。

## state の置き場所

| キー | 中身 | 読み書きできるロール |
|---|---|---|
| `seichi_infra/terraform.tfstate` | seichi_infra の本体（`../terraform`） | `seichi-infra-tfstate-seichi-infra-plan`（読み取り）、`seichi-infra-tfstate-seichi-infra-apply`（読み書き） |
| `teams/terraform.tfstate` | GiganticMinecraft/teams | `seichi-infra-tfstate-teams-plan`、`seichi-infra-tfstate-teams-apply` |
| `bootstrap/terraform.tfstate` | このディレクトリ | `seichi-infra-bootstrap-plan`、`seichi-infra-bootstrap-apply` |

バケットと KMS の鍵のポリシーで、上のロールと緊急用の管理者（IAM Identity Center の許可セット `AdministratorAccess` のロールと root）以外のアクセスを拒否している。

## IAM ロール

すべて GitHub Actions の OIDC で引き受ける。長期のアクセスキーは使わない。
信頼の条件は `token.actions.githubusercontent.com:sub` と `:aud` の完全一致（`StringEquals`）。

| ロール | 引き受けられる条件（`sub`） | できること |
|---|---|---|
| `seichi-infra-tfstate-seichi-infra-plan` | `repo:GiganticMinecraft/seichi_infra:pull_request` | 本体の state の読み取り、ロックファイル |
| `seichi-infra-tfstate-seichi-infra-apply` | `repo:GiganticMinecraft/seichi_infra:ref:refs/heads/main` | 本体の state の読み書き |
| `seichi-infra-tfstate-teams-plan` | `repo:GiganticMinecraft/teams:pull_request` | teams の state の読み取り、ロックファイル |
| `seichi-infra-tfstate-teams-apply` | `repo:GiganticMinecraft/teams:ref:refs/heads/main` | teams の state の読み書き |
| `seichi-infra-bootstrap-plan` | `repo:GiganticMinecraft/seichi_infra:pull_request` | このディレクトリの state の読み取り、AWS の設定の読み取り |
| `seichi-infra-bootstrap-apply` | `repo:GiganticMinecraft/seichi_infra:ref:refs/heads/main` | このディレクトリのリソースの変更（下の制限付き） |
| `seichi-infra-alert-invoke` | EventBridge | Discord への通知の呼び出しだけ |

fork からの PR には OIDC のトークンが渡らないので、外部の人の PR からはどのロールも引き受けられない。
同じリポジトリのブランチからの PR は plan 用のロールを引き受けられ、state（秘匿値を含む）を読める。これは Terraform Cloud に state を置いていたときと同じ。

`seichi-infra-bootstrap-apply` 以外のロールには、権限の境界 `seichi-infra-ci-boundary` を付けている（state の読み書き、AWS の設定の読み取り、Discord への通知の呼び出しまで）。

### `seichi-infra-bootstrap-apply` の制限

main へのマージで自動で apply するので、このロールが破られても被害が広がらないよう、明示的な Deny で次を禁止している。

1. IAM のユーザー・アクセスキー・ログインプロファイルを作る（ジョブが終わった後も残る認証情報を作らせない）
2. このロール自身の信頼の条件・権限、権限の境界のポリシー、OIDC プロバイダを変える
3. 権限の境界 `seichi-infra-ci-boundary` を付けずにロールを作る・ロールに権限を足す、権限の境界を外す、EventBridge 以外にロールを渡す
4. バケット・KMS の鍵・CloudTrail・通知のルールを消す・止める、バージョニング・ライフサイクル・暗号化・公開ブロックの設定を変える、古い版のオブジェクトを消す、KMS の鍵を新しく作る

作成・変更できる IAM のロールとポリシーは、名前が `seichi-infra-` で始まるものだけ。

**これらに当たる変更は CI の apply が AccessDenied で失敗する。** その変更は、管理者が一時的な認証情報で手で apply する（下の「手で apply する」）。

### 残るリスクと通知

`seichi-infra-bootstrap-apply` は、バケットのポリシー・KMS の鍵のポリシー・他のロールの信頼の条件を書き換えられる（このディレクトリでそれらを管理するため）。
そこで、次の操作を EventBridge で拾って Discord（infra-alert チャンネルの AWS 専用の webhook）に送る。

- state のバケット・KMS の鍵・CloudTrail・通知のルールの設定の変更（ap-northeast-1）
- IAM のユーザー・キー・ロール・ポリシー・OIDC プロバイダの変更（us-east-1 に届く）
- root ユーザーのサインイン（us-east-1）
- CI のロール以外（人のロール、root、IAM ユーザー）による state の読み書き

**`terraform-aws/` を変える PR は、plan の中身を必ず人が確認すること。**
CI の apply が通知を出すのは正常（マージした変更が反映されたもの）。マージしていないのに通知が来たら調べる。

## 秘匿値と設定

| 種類 | 名前 | 中身 |
|---|---|---|
| Actions の secret | `TF_VAR_AWS_ALERT_DISCORD_WEBHOOK_URL` | Discord の webhook の URL。変数は `sensitive` なので plan の出力には出ない（state には入る） |
| Actions の secret | `AWS_ACCOUNT_ID` | ロールの ARN を組み立てるため。秘匿値ではないが、secret にしてログでは伏せる（`mask-aws-account-id` も有効） |

## 初回の apply（バケットがまだないとき）

バケットができる前は state を置けないので、初回だけローカルの state で apply し、あとでバケットに移す。

1. 管理者（IAM Identity Center の `AdministratorAccess`）でログインする。

   ```bash
   aws sso login
   aws sts get-caller-identity   # Arn が .../AWSReservedSSO_AdministratorAccess_... であることを確かめる
   ```

   許可セットの名前が違う場合は、`-var admin_permission_set_name=...` で渡す。
   **ここが違うと、バケットと KMS の鍵から自分を締め出してしまう**（そのときは root でポリシーを直す）。

2. Discord の webhook の URL を渡す。

   ```bash
   read -rs TF_VAR_aws_alert_discord_webhook_url && export TF_VAR_aws_alert_discord_webhook_url
   ```

3. backend をローカルに差し替えて apply する。`backend_override.tf` は `.gitignore` に入っている。

   ```bash
   cd terraform-aws
   printf 'terraform {\n  backend "local" {}\n}\n' > backend_override.tf
   terraform init
   terraform apply
   ```

4. 差し替えを消して、state をバケットに移す。

   ```bash
   rm backend_override.tf
   terraform init -migrate-state
   for f in terraform.tfstate terraform.tfstate.backup; do [ -f "$f" ] && shred -u "$f"; done
   ```

5. GitHub の設定を入れる: Actions の secret `AWS_ACCOUNT_ID` と `TF_VAR_AWS_ALERT_DISCORD_WEBHOOK_URL`。

6. PR の `tf plan (terraform-aws)` が差分なしで通ることを確かめる。

## 手で apply する（CI では拒否される変更）

上の「制限」に当たる変更（このロール自身や権限の境界の変更など）は、PR をマージする前か後に、管理者が手元で apply する。

```bash
aws sso login
read -rs TF_VAR_aws_alert_discord_webhook_url && export TF_VAR_aws_alert_discord_webhook_url
cd terraform-aws
terraform init
terraform apply
```

手で apply すると、state への人のアクセスとして Discord に通知が来る（正常）。
