# `seichi_infra` / `terraform`

Terraform で管理しているインフラの設定をまとめているディレクトリです。

## 管理しているリソース

2026/07/08現在、Terraform 管理下にある設定および定義は以下の通りです。ドキュメントは古くなっている可能性があるため、詳細はこのディレクトリ内にある各 `.tf` ファイルを参照してください。

 - GitHub
   - Teamsの定義
   - Repositoryの設定
 - Cloudflare
   - Zero Trust Access Applicationのアクセス制御設定（GitHub OAuthをIdPとする管理系エンドポイント群）
   - Edge証明書の設定
   - Page ruleの設定
   - DNS設定
   - Pagesプロジェクト（seichi-portal）
 - オンプレ環境の k8s クラスタ上の一部リソースの管理
   - `Secret` リソースと `Namespace` リソース
   - ArgoCD 本体のブートストラップ（`helm_release`。ArgoCD 以外のアプリケーションは ArgoCD が Pull 型で同期するため Terraform 管理外）

## GitHub Actions + S3 backend での実行

当リポジトリでは、
 - Terraform の実行(`plan` / `apply`)は GitHub Actions ワークフローにて
 - Terraform の実インフラに関する知識が集約されている `.tfstate` の保存及び同期は AWS の S3 にて

行っています。

state は S3 のバケット（KMS で暗号化、バージョニングあり）に置き、GitHub Actions は OIDC で IAM ロールを引き受けて読み書きします。
PR の plan は読み取り用のロール（`seichi-infra-tfstate-seichi-infra-plan`）、main への push の apply は読み書き用のロール（`seichi-infra-tfstate-seichi-infra-apply`）を使います。
バケット・KMS の鍵・IAM ロールは [`../terraform-aws`](../terraform-aws/) で管理しています。
以前（2022-05〜2026-12）は state を Terraform Cloud に置いていました。

次の二つのサブセクションでは、何故 Terraform を GitHub Actions 上で実行しているか、についての理由を述べます。

### 背景にある問題

整地鯖では、万が一Kubernetesクラスタが破損状態に陥って再構築する必要があっても
問題なく各種シークレット等をクラスタに再度流し込めるよう、Terraformが走る環境にシークレット値を登録しておいて、
[Kubernetes providerの `kubernetes_secret` リソース](https://registry.terraform.io/providers/hashicorp/kubernetes/latest/docs/resources/secret)でシークレット値をクラスタに注入しています。

ところで、クラスタがオンプレ環境に設置してあるため、以下のような要件が存在します：
 - TerraformがAPIサーバーに HTTPS で到達できなければならない
 - しかしながら、ルーターにポート解放の設定をしてルーターのグローバルIPアドレスでアクセスする、という構造にはしたくない
   - ルーターの設定変更は現状 unchama しかできないので、そもそもその設定にあまり依存したくない
   - 整地鯖への接続経路は極力プロキシを通して、グローバルIPアドレスを秘匿できるようにしておきたい
     - DDoS攻撃などで帯域が食いつぶされて、管理画面に unchama 以外到達できない、という状況を避けたいため

この一見矛盾するように思える要件は、実は
 - Cloudflare Tunnel等のingress設定をどこにも行う必要が無いプロキシを利用し、
 - CloudflareがIPを公開しないことを信頼する
 
ことで解決できます。
 
しかしながら、kubectl はクライアント証明書によってAPIサーバーに対して認証/接続を行うことになっています。
よって、Terraform の Kubernetes provider を HTTPS で API サーバーに繋げるためには、サーバーが、
  1. 「クラスタのCA証明書によって署名された」、「APIサーバーのアドレスに対する証明書」を、
  1. 「クラスタのCA証明書によって署名された」、「クライアントの同一性を証明する証明書」と
  1. 「トランスポート層のプロトコル(TLS handshake)で」

クライアントと交換する必要があります(このうち、「クラスタのCA証明書」と、「それで署名されたクライアント証明書の鍵ペア」はクラスタセットアップ時に `.kubeconfig` に書き出すことができます。これら二つの値を Terraform variable(後述) に入力して Terraform を実行することで、Terraform が Kubernetes provider にこれらの接続情報を入力できるようになっています)。

Cloudflare Tunnel を利用する場合、Cloudflare のサーバーに接続しに行くクライアントは、(Cloudflare Enterprise Planを利用していない限りは) Cloudflare によって署名された edge certificate であり、上記のような鍵交換が実現することはありません。

### 上記問題の解決アプローチについて

上記の問題を解決するために、まず

 - クラスタの証明局が発行する API サーバーの証明書の SAN (Subject Alternative Names) に
   `k8s-api.onp-k8s.admin.local-tunnels.seichi.click` を入れるようにする
 - Cloudflare の DNS 設定により、`k8s-api.onp-k8s.admin.local-tunnels.seichi.click` が
   `127.0.0.1` (ループバックアドレス) を向くようにする

の二つの設定を行っています。

これらの設定を行ったうえで、Terraform を実行するマシン上で `cloudflared access` によりトンネルへの入口を用意し、
Kubernetes API サーバーまで TCP 通信ができるようにすると、`k8s-api.onp-k8s.admin.local-tunnels.seichi.click:<PORT>` を kubectl のホストに指定するだけで、クライアント証明で認証された HTTPS 通信を API サーバーと行えるようになります。

このセットアップの概要は以下の図にまとめられています。

![クラスタAPIを外部公開する仕組みの構成図](../seichi-onp-k8s/cluster-boot-up/docs/diagrams/cluster-api-exposure.drawio.svg)

このセットアップを実現するためには、 `terraform apply` 等を実行するマシン上で `cloudflared access` によるトンネルが作成される必要があります。そのため、Terraform は GitHub Actions ワークフロー上で実行しています（以前 state を置いていた Terraform Cloud 上では、2022/06/04 時点でそのような設定ができなかったのが、この構成にした経緯です）。

## GitHub Actions から渡される Terraform variableについて

GitHub Actions ワークフロー上で Terraform を実行する都合上、 Terraform の variable は GitHub Actions Secret の値を環境変数 `TF_VAR_*` 経由で `terraform` CLI に流し込んでいます([参考](https://www.terraform.io/language/values/variables#environment-variables))。

Secret と環境変数の対応は、[`terraform_pr.yaml`](../.github/workflows/terraform_pr.yaml) と [`terraform_apply.yaml`](../.github/workflows/terraform_apply.yaml) の `terraform plan` / `terraform apply` ステップの `env:` に **1 変数 1 行で明示的に** 書いています。

以前は `toJson(secrets)` で全 Secret を列挙して自動変換していましたが、GitHub がその記述を「悪意のある可能性があるワークフロー」と判定して apply を承認待ちにするようになったため、明示的な列挙に切り替えました。

### variable を追加するときの手順

1. `main.tf` に variable を **すべて小文字のスネークケース** で定義する(例: `foo_bar_token`)
1. GitHub Actions Secret を `TF_VAR_` + 大文字スネークケース で登録する(例: `TF_VAR_FOO_BAR_TOKEN`)
1. `terraform_pr.yaml` と `terraform_apply.yaml` の両方の `env:` に `TF_VAR_foo_bar_token: ${{ secrets.TF_VAR_FOO_BAR_TOKEN }}` を足す

3 を忘れると `terraform plan` が "No value for required variable" で失敗するので、PR の CI で気づけます。
なお `TF_VAR_onp_k8s_server_url` だけは Secret ではなく、トンネル作成スクリプトが `GITHUB_ENV` 経由で設定しています。

## Terraform Variable の一覧について

Terraform の実行に必要な variable については、[`main.tf`](./main.tf)を参照してください。
