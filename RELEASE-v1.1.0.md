ArgoSSH 首个正式版：在 iPhone 上通过 SSH 一键部署 argosbx 节点，并查看 VPS 状态。

## 功能

- 服务器管理：添加、编辑、删除 VPS，SSH 密码存 iOS 钥匙串
- 15 种协议可选：Vless（tcp/xhttp/ws）、Tuic、AnyTLS、Naiveproxy、Any-reality、Shadowsocks-2022、Snell-v6、Hysteria2、Vmess-ws、Socks5，端口可自定义或随机
- Argo 隧道与 Vless-ws / Vmess-ws / Vless-xhttp 协议自动联动
- 全局参数：UUID、Reality 域名、节点名前缀、WARP 出站、订阅、固定隧道、高级选项，参数预设本地保存
- 命令预览与复制，部署日志实时显示，节点与订阅链接自动提取、一键复制
- 维护操作：查看节点、重启服务、更新 Xray / Sing-box / Argo 内核、重置、卸载（危险操作二次确认）
- VPS 状态：CPU / 内存 / 硬盘液态玻璃渐变圆环、实时网速、系统、核数、运行时间、负载，经 SSH 读取、不在服务器安装任何东西
- Liquid Glass 原生玻璃界面，日间 / 夜间 / 跟随系统三档显示

## 下载与安装

下载下方附件 `ArgoSSH-v1.1.0-unsigned.ipa`，用自己的证书签名后安装（未签名 IPA，不能直接安装）。最低系统 iOS 26。

## 说明

- SSH 暂只支持密码登录，不支持私钥
- 首次连接会记录服务器指纹，指纹变化时拒绝连接
