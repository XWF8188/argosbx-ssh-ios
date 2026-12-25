# ArgoSSH

把 [argosbx](https://github.com/yonggekkk/argosbx) 的一键部署搬到你的设备上：
App 里存好 VPS 的 SSH 信息，选协议、填参数，点一下就 SSH 连上服务器执行部署脚本，
日志实时看，部署完节点链接直接复制。不用再开电脑拼命令、粘贴到 SSH 终端。

App 本身不包含 argosbx 的脚本代码，部署时是让服务器去拉官方脚本执行的，
和你在电脑上用官方生成器拼命令是同一回事。

界面是液态玻璃风格：彩色光晕背景上浮着玻璃卡片、玻璃按钮和玻璃日志区。
iOS 版用 iOS 26 原生 Liquid Glass，Windows 版用毛玻璃拟态对齐同一套设计。

## 平台

| 平台 | 目录 | 说明 |
|---|---|---|
| iOS | `ios/` | SwiftUI，最低 iOS 26，GitHub Actions 编译未签名 IPA |
| Windows | `windows/` | Tauri（Rust + Web 前端），x64，GitHub Actions 编译 exe / NSIS 安装包 |

## 功能（双端一致）

- 服务器列表：增删改、可排序，密码存系统凭据库（iOS Keychain / Windows 凭据管理器）
- VPS 状态：CPU / 内存 / 硬盘 / 网速 / 系统 / 负载，前台每 10 秒自动刷新
- 15 个协议开关 + 端口（留空随机），Xray / Sing-box 分组；三隧道协议互斥
- 全局参数：UUID 一键生成、Reality 域名、节点前缀、WARP 出站组合
- 订阅链接开关、Argo 临时/固定隧道、高级选项（cfip / cdnym / alns / hyjpt / ippz / oap）
- 每台服务器部署预设分开保存；命令预览可编辑、复制、粘贴反解析
- 查看节点后自动恢复该服务器上次的完整部署命令
- 一键部署：SSH 流式执行，日志实时滚动，可中途断开；危险操作有二次确认
- 节点/订阅链接自动提取并注释（协议/端口），单条复制 / 全部复制
- 维护命令：查看节点、重启、更新三个内核、调整并更新（rep）、卸载（del）
- 日间 / 夜间 / 跟随系统三档显示；桌面图标/窗口标题带版本号

## 下载

到 [Releases](https://github.com/XWF8188/argossh/releases) 下载对应平台的包：
iOS 为未签名 IPA（需用你自己的证书签名安装），Windows 为 exe / 安装包。

## 怎么自己编译

本地不需要 Mac / Windows 开发环境，编译在 GitHub Actions 上跑：

- iOS：`.github/workflows/build-ipa.yml`，macos-26 runner，先跑单元测试再打包未签名 IPA；
  改 `ios/**` 自动触发，也可手动 Run workflow。产物在运行记录的 Artifacts 里。
- Windows：`.github/workflows/build-windows.yml`，windows-latest runner，Tauri 打包 NSIS 安装包与 exe；
  改 `windows/**` 自动触发，也可手动 Run workflow。产物在 Artifacts 里。

本地开发：iOS 用 XcodeGen 生成工程（`cd ios && xcodegen generate`）；
Windows 见 `windows/README.md`。

## 安全说明

- **SSH 密码只存系统凭据库**，不进任何云端、不写日志。
- **Host key 校验是 TOFU**（首次信任）：第一次连接记录服务器指纹，之后核对，
  指纹变了直接拒绝并说明原因。重装系统后删掉这台重新添加即可重新记录。
  首次连接请在可信网络下进行。
- 所有参数拼进命令前都做了 shell 单引号转义，端口做了数字校验。
- **目前只支持密码登录**，私钥认证还没做。

## 致谢

感谢 [yonggekkk](https://github.com/yonggekkk) 开发并维护开源项目
[argosbx](https://github.com/yonggekkk/argosbx)，本 App 的一键部署功能
正是基于该项目提供的脚本与协议变量体系实现的。

ArgoSSH 只是一个 SSH 部署工具：它负责保存服务器信息、生成部署命令，
并通过 SSH 在用户自己的 VPS 上执行上游脚本；App 本身不包含、不分发 argosbx 脚本，
每次部署时从上游仓库实时获取。

本项目与上游作者无隶属关系，也未获得其背书；部署与使用过程中遇到的问题，
请先查阅上游项目文档。

## Acknowledgements

Special thanks to [yonggekkk](https://github.com/yonggekkk) for creating and
maintaining the open-source [argosbx](https://github.com/yonggekkk/argosbx) project,
on whose script and protocol variables this app's one-click deployment is based.

ArgoSSH is merely an SSH deployment tool. It does not bundle or redistribute
the argosbx script; the script is fetched from the upstream repository at deploy time.
This project is not affiliated with or endorsed by the upstream author.

## License

MIT
