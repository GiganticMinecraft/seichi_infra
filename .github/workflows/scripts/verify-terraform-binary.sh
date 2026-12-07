#!/usr/bin/env bash
#
# hashicorp/setup-terraform が入れた terraform バイナリの SHA256 を照合する。
#
# provider は .terraform.lock.hcl のハッシュで固定されるが、terraform 本体は実行のたびに
# releases.hashicorp.com から取得され、配布元で差し替えられても気づけない。
# terraform は全 secret を持って動くので、実行する前にここで止める。
#
# terraform_version を上げるときは、linux_amd64 の zip を展開した terraform バイナリの
# sha256sum を HashiCorp 以外の記録とも突き合わせたうえで、下の値を更新すること。

set -euo pipefail

# terraform v1.17.2 linux_amd64
readonly EXPECTED_SHA256="dbfef0be43ba2117481be510d3b83a2d8cdfa6ae7ec69c5aeb04b3947956ff7e"

# terraform_wrapper が有効なときは terraform が Node.js のラッパーに置き換わり、本体は terraform-bin になる
binary="$(command -v terraform-bin || command -v terraform)"

echo "${EXPECTED_SHA256}  ${binary}" | sha256sum --check -
