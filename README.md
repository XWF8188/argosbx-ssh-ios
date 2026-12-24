# ArgoSSH

把 [argosbx](https://github.com/yonggekkk/argosbx) 的一键部署搬到 iPhone 上：
App 里存好 VPS 的 SSH 信息，选协议、填参数，点一下就 SSH 连上服务器执行部署脚本，
日志实时看，部署完节点链接直接复制。不用再开电脑拼命令、粘贴到 SSH 终端。

App 本身不包含 argosbx 的脚本代码，部署时是让服务器去拉官方脚本执行的，
和你在电脑上用官方生成器拼命令是同一回事。

界面是 iOS 26 引入的原生 **Liquid Glass（液态玻璃）** 样式：彩色光晕背景上
浮着玻璃卡片、玻璃按钮和玻璃日志区，工具栏和弹窗也是系统玻璃。

## 功能

- 服务器列表：增删改，密码存手机 Keychain
- 15 个协议开关 + 端口（留空随机），Xray / Sing-box 分组
- 全局参数：UUID 一键生成、Reality 域名、节点前缀、WARP 出站 15 种组合
- 订阅链接开关、Argo 临时/固定隧道、高级选项（cfip / cdnym / alns / hyjpt / ippz / oap）
- 命令预览可复制；参数自动保存为预设，下次打开沿用
- 一键部署：SSH 流式执行，日志实时滚动，可中途断开
- 节点链接自动提取，单条复制 / 全部复制
- 维护命令：查看节点、重启、更新三个内核、按当前参数重置（rep）、卸载（del），危险操作有二次确认

## 怎么编译出 IPA（GitHub Actions）

本地不需要 Mac，编译在 GitHub 的 macOS 机器上跑：

1. 把这个项目推到 GitHub 仓库（私库即可）。
2. 打开仓库的 **Actions** 页，选 **Build unsigned IPA**，点 **Run workflow**；
   或者直接 push 到 `main` 分支，也会自动触发。
3. 等几分钟跑完，点进这次运行记录，页面底部 **Artifacts** 里下载
   `ArgoSSH-unsigned-ipa`，解压得到 `ArgoSSH-unsigned.ipa`。

这是**未签名** IPA，不能直接装，下一步用你自己的证书签。

## 怎么签名安装（全能签 + 企业证书）

1. 把 `ArgoSSH-unsigned.ipa` 传到手机（隔空投送、文件 App、网盘都行）。
2. 打开全能签，导入这个 IPA，用你的企业证书签名安装。
3. 首次打开如果提示不受信任，去「设置 → 通用 → VPN 与设备管理」里信任这个开发者。

签名相关的几件事，先说清：

- 工程里写的 Bundle ID 是 `com.weibreeze.argossh`，全能签签名时可能会把它改成
  描述文件里那个固定包名，这是这类证书的正常行为。
- 这份描述文件只绑了你这一台设备，换手机装不了，要让卖家重新出描述文件。
- 描述文件 **到期**，到期后 App 打不开，换新证书重签即可，App 里的数据一般还在。
- 共享企业证书有掉签风险，哪天 App 突然打不开，多半是证书被吊销，换证重签。

## 安全说明

- **SSH 密码只存手机 Keychain**，不进任何云端、不写日志。
- **Host key 校验是 TOFU**（首次信任）：第一次连某台服务器时记录它的指纹并在日志里显示，
  之后每次连接都会核对，指纹变了直接拒绝连接并说明原因。
  如果是你重装了系统，在服务器列表里删掉这台重新添加，就会重新记录指纹。
  注意：第一次连接时无法分辨对方是不是真服务器，首次连接请在可信网络下进行。
- 所有你填的参数拼进命令前都做了 shell 单引号转义，端口做了数字校验，
  填错格式会在部署前拦下来提示。
- **v1 只支持密码登录**，私钥认证还没做。服务器如果只开密钥登录，
  先在服务器上临时开密码登录，或者等后续版本。

## 本地开发（有 Mac 时）

```bash
brew install xcodegen
xcodegen generate
open ArgoSSH.xcodeproj
```

- SwiftUI，最低 **iOS 26**：UI 用原生 Liquid Glass API（`.glassEffect` /
  `GlassEffectContainer` / `.buttonStyle(.glass)`），旧系统没有这套 API、也不做仿玻璃回退。
  App 只装本人一台 iOS 27 设备，所以直接定 26.0。CI 用 `macos-26` runner（Xcode 26 / iOS 26 SDK）。
- SSH 库用 [Citadel](https://github.com/orlandos-nl/Citadel)（SwiftNIO SSH），SPM 引入。
- 工程文件由 XcodeGen 从 `project.yml` 生成，不入库，改配置改 `project.yml`。
- App 图标已备好（1024×1024 玻璃质感：光晕底 + 玻璃方块 + 终端提示符 + 闪电），
  在 `ArgoSSH/Resources/Assets.xcassets/AppIcon.appiconset/AppIcon.png`。
- 单元测试在 `ArgoSSHTests/`，覆盖命令转义、空端口、Argo 校验、链接提取，
  在 Xcode 里 Cmd+U 运行；CI 只编译打包，不跑测试，不会挡住出 IPA。

## 目录结构

```
ArgoSSH/
  App/        App 入口
  Models/     服务器、部署参数、协议目录、预设存取
  Services/   Keychain、命令生成器、SSH 执行（含 host key TOFU）
  Views/      服务器列表、部署表单、执行日志、Liquid Glass 主题层
  Resources/  图标等资源
ArgoSSHTests/ 单元测试
project.yml   XcodeGen 工程定义
.github/workflows/build-ipa.yml  CI 编译未签名 IPA
```

## 致谢

感谢 [yonggekkk](https://github.com/yonggekkk) 开发并维护开源项目
[argosbx](https://github.com/yonggekkk/argosbx)，本 App 的一键部署功能
正是基于该项目提供的脚本与协议变量体系实现的。

ArgoSSH 只是一个 iOS 端的 SSH 部署工具：它负责保存服务器信息、生成部署命令，
并通过 SSH 在用户自己的 VPS 上执行上游脚本；App 本身不包含、不分发 argosbx 脚本，
每次部署时从上游仓库实时获取。

本项目与上游作者无隶属关系，也未获得其背书；部署与使用过程中遇到的问题，
请先查阅上游项目文档。

## Acknowledgements

Special thanks to [yonggekkk](https://github.com/yonggekkk) for creating and
maintaining the open-source [argosbx](https://github.com/yonggekkk/argosbx) project,
on whose script and protocol variables this app's one-click deployment is based.

ArgoSSH is merely an iOS SSH deployment tool. It does not bundle or redistribute
the argosbx script; the script is fetched from the upstream repository at deploy time.
This project is not affiliated with or endorsed by the upstream author.
