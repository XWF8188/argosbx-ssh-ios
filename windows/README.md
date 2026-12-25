# ArgoSSH Windows 版

ArgoSSH 的 Windows 桌面版（Tauri v2 + Rust + 原生 HTML/CSS/JS），功能与 iOS 版对齐：
服务器列表与 VPS 状态、15 个协议一键部署 argosbx、维护命令、节点链接提取。

## 构建

GitHub Actions 自动构建（`.github/workflows/build-windows.yml`），产出 x64 的
NSIS 安装包和免安装 exe，在 Actions 运行记录的 Artifacts 里下载。

本地构建（需 Rust + Node）：

```powershell
cd windows
npm install
npm run tauri build
```

## 说明

- SSH 密码存 Windows 凭据管理器；服务器、每台的部署预设、host key 指纹存
  `%APPDATA%\com.weibreeze.argossh\` 下的 JSON。
- host key 校验是 TOFU：首次连接记录指纹，之后变更拒绝连接。
- 未做代码签名，首次运行 Windows SmartScreen 可能提示未知发布者，点「仍要运行」即可。
- 版本号与 iOS 版同步。
