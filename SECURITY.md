# 安全政策

## 报告漏洞

如果你发现 ArgoSSH 的安全问题（例如凭据存储、SSH 连接校验相关），请不要公开开议题，
通过 GitHub 的私密漏洞报告（仓库 Security → Report a vulnerability）联系维护者。

## 说明

- ArgoSSH 不收集、不上传任何数据；服务器密码只保存在本机系统凭据存储
  （iOS 钥匙串 / Windows 凭据管理器）。
- 部署命令在你自己的 VPS 上执行上游 argosbx 脚本，脚本内容请自行审查。
