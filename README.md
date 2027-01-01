# dia-zh--windows — Dia 浏览器 Windows 版简体中文补丁

把 Dia（Windows 版）的界面汉化成简体中文。**仓库只放补丁脚本、翻译和哈希清单，不含 Dia 官方二进制、JS、HTML 或任何用户数据**；
所有被修改的文件都在安装时从你本机已安装的官方 Dia 现场生成。

> 非官方声明：本项目与 THE BROWSER COMPANY 无关，未获其认可或支持。
> Dia 是 THE BROWSER COMPANY 的产品与商标。补丁会修改本机 Dia 的程序文件，
> 使用风险自负；官方更新、修复或重置可能覆盖或拒绝被修改的包。

## 适用版本

- Windows 10/11 x64，官方 Dia MSIX 包 `TheBrowserCompany.Dia`
- 实测版本：**1.12.1.3**。其他版本脚本会逐条匹配文案、匹配不上自动跳过并报告，
  但未实测，应用后请按下面清单点验，异常用 `restore` 回滚。

## 下载与安装

```powershell
git clone https://github.com/littlekeaia/dia-zh--windows.git
cd dia-zh--windows
# 先只读检查（不改任何文件）
powershell -ExecutionPolicy Bypass -File .\scripts\dia-zh.ps1 -Action audit
```

两种模式，二选一：

### 模式一：Official（直接汉化官方版，需管理员）

官方包在 `C:\Program Files\WindowsApps` 受系统保护目录，普通权限写不进去，
所以这一步必须用**管理员 PowerShell**（右键 → 以管理员身份运行）。
脚本会先备份原文件和 ACL，再临时取得写入权限、应用汉化、校验，最后恢复 ACL 与所有者。

```powershell
# 完全退出 Dia 后，在管理员 PowerShell 里运行
powershell -ExecutionPolicy Bypass -File .\scripts\dia-zh.ps1 -Action apply
```

### 模式二：SideBYSide（并排生成「Dia ZH」，不需管理员）

复制官方包到 `%LOCALAPPDATA%\Dia-ZH`、应用汉化、注册为独立的「Dia ZH」，
官方版保持原样；Dia ZH 有独立 profile（书签/登录态不与官方版共享），可设为默认浏览器。

```powershell
# 完全退出 Dia ZH 后运行（普通 PowerShell 即可）
powershell -ExecutionPolicy Bypass -File .\scripts\dia-zh.ps1 -Action apply -Mode SideBySide
```

## 命令

| 命令 | 作用 |
| --- | --- |
| `-Action audit` | 只读检查：官方版本、仓库翻译条数与哈希、当前汉化状态 |
| `-Action apply` | 应用汉化（默认 Official 模式；加 `-Mode SideBySide` 走并排版） |
| `-Action status` | 查看当前汉化状态与最近备份 |
| `-Action restore` | 回滚到备份的原文件（Official 需管理员；SideBySide 恢复旧版目录） |

可选参数：`-HookDll <路径>`（见下）、`-TargetDir <目录>`（SideBYSide 目标目录）、
`-BackupRoot <目录>`（备份根目录，默认 `%LOCALAPPDATA%\dia-zh--windows\backups`）。

## 汉化覆盖层

Dia 没有官方中文包，文案分散在几层，本补丁逐层处理，全部在安装时现场生成：

| 层 | 内容 | 数据来源 |
| --- | --- | --- |
| Chromium 语言包 | 设置页等 Chromium 界面中 Dia 未译的 782 条，逐资源 ID 替换后重打包 `Locales\zh-CN.pak` 与 `en-US.pak` | `translations/pak-zh.json` |
| Localizable.字符串 | 登录/引导等界面文案 3431 条，生成 6 个 `*.lproj` 目录的 UTF-16 与 UTF-8 两份 | `translations/Localizable.strings.utf8` |
| XBF 字面文本 | 导航栏「分享」、标签列表「搜索标签页」等长替换 | 脚本内 |
| 聊天界面 JS | 反馈按钮（有帮助/需要改进/复制为文本/复制为图片等）19 条文案替换 | `translations/web-chat.tsv` |
| 主界面硬编码（可选） | 菜单、侧边栏等硬编码英文，靠运行时词典替换 hook + 1983 条词典 | `translations/dia_zh.tsv` + 自备 hook |

### 关于 hook（重要取舍）

主界面硬编码文案在原作者机器上靠一个 `chrome_elf.dll` 代理 hook 在运行时按词典替换。
该 hook **没有源码、是二进制文件**，按本仓库「不分发官方/第三方二进制」的原则不随仓库提供。
因此：

- 不提供 hook 时，其余四层照常生效，但菜单、侧边栏、命令面板等硬编码文案仍是英文。
- 自备 hook（能加载 `chrome_elf_orig.dll` 并读取同目录 `dia_zh.tsv` 的代理 DLL）时：
  `powershell -ExecutionPolicy Bypass -File .\scripts\dia-zh.ps1 -Action apply -HookDll C:\path\to\chrome_elf.dll`
  脚本会把官方原 DLL 留作 `chrome_elf_orig.dll`、装入 hook 与词典，`restore` 时一并还原。
- 无签名的 hook DLL 可能被安全软件拦截，请自行判断来源。

## 已知未汉化

- 服务器下发内容：MorninG Brief、技能描述、账户相关文案等，本地改不了。
- 标签页标题、网页内容本身。
- 品牌名、快捷键、网址、字体名按惯例不译。
- 不带 hook 时的主界面硬编码文案（见上）。
- 官方新版新增文案在补丁更新前为英文；`audit` 会报告匹配不上/已变化的条数。

## 风险与回滚

- Official 模式修改的是签名 MSIX 包内文件，包完整性校验会不一致；
  Windows 在修复/重置/更新时可能报错或整包覆盖。兜底办法是重装官方 Dia，
  用户数据在 Packages 目录下单独保留，不受影响。
- 脚本应用前备份全部目标文件与 ACL 到备份目录，失败自动从备份恢复，
  并在结束时恢复 ACL 与所有者（不保证与原状逐项一致）。
- 回滚：完全退出 Dia，管理员 PowerShell 运行
  `powershell -ExecutionPolicy Bypass -File .\scripts\dia-zh.ps1 -Action restore`
- SideBYSide 模式不要从 Windows 设置里卸载「Dia ZH」，会连 Profile 一起删；
  回滚用 `-Action restore -Mode SideBYSide`。

## 官方更新后

官方更新会整包覆盖汉化（Official 模式）或让并排版落后于新版（SideBYSide 模式）。
更新完、官方 Dia 能正常打开后，完全退出 Dia，重跑同一条 `apply` 命令即可：
脚本会识别新版本、重新备份新版原文件（旧版备份不会被误用到新版），
文案已变的条目自动跳过并在输出中报告。应用后点验：能启动、设置页中文、
聊天反馈按钮中文、右上角按钮可点、页面翻译正常。

## 仓库内容说明

```
dia-zh--windows/
├── README.md
├── LICENSE                  MIT
├── SHA256SUMS.txt           仓库文件哈希清单（audit 时校验）
├── scripts/
│   └── dia-zh.ps1           audit / apply / status / restore
└── translations/
    ├── pak-zh.json          语言包补丁 782 条（资源 ID + 英文原文 + 中文）
    ├── Localizable.strings.utf8  界面文案 3431 条
    ├── web-chat.tsv         聊天界面替换 19 条
    └── dia_zh.tsv           主界面词典 1983 条（配合自备 hook）
```

仓库不包含：Dia 官方程序/语言包/JS/HTML、改过的 Pak、hook DLL、用户数据、任何令牌。

## 许可证

MIT，见 [LICENSE](LICENSE)。翻译与脚本可自由使用、修改与再分发；
Dia 本体及其文件归 Dia开发团队 所有，不在本许可证范围内。
