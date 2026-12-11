# ansible

## やっていること

 - cloud-initでセットアップされるホストはsshd_configのPasswordAuthenticationがtrueの状態
 - `seichi-onp-k8s-cp-1`をansibleサーバーとする
 - ansibleサーバーはcloudinitユーザーで各ホストに接続する
 - `seichi-onp-k8s-cp-1`で鍵ペアを生成して、`seichi-onp-k8s-cp-[2-3]`と`seichi-onp-k8s-wk-[1-3]`に配る
 - 鍵配ったら `/etc/ssh/sshd_config.d/00-hardening.conf` を置いて、パスワード認証を塞ぎ、鍵交換をポスト量子ハイブリッドに限定する（`50-cloud-init.conf` より先に読ませるため 00 にしている）
 - kubeadm joinとかをやる
