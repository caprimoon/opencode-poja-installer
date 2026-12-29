# opencode 破甲（kayle内核）一键安装 / 卸载

单个入口同时负责安装与卸载：双击 `run.bat` → 选 `[1]` 安装 / `[2]` 卸载 → 输入 `Y` 确认。导入/恢复的是 opencode 全局配置目录 `%USERPROFILE%\.config\opencode` 里的三个对象。

## 一键使用（交互菜单）

双击 `run.bat` 后依次看到：

```text
==================================================
  opencode 破甲（kayle内核）一键安装 / 卸载
==================================================
  安装包 : <脚本目录>\payload
  目标   : C:\Users\<用户名>\.config\opencode
  备份区 : C:\Users\<用户名>\.config\opencode-poja-backup
  当前状态 : 未安装 / 已安装（检测到安装清单，可重新安装或卸载）

  请选择操作：
    [1] 安装    导入 kayle内核（AGENTS.md）/ opencode.json / skills
    [2] 卸载    恢复到安装前的状态
    [0] 退出

  输入 1 / 2 / 0 后回车
```

选完 `1` 或 `2` 后还会再问一次 `确认安装? / 确认卸载? 输入 Y 回车继续，其它任意输入取消`：输入 `Y` / `yes` / `是` 才会真正执行，其它内容（含直接回车、无输入）一律取消且不做任何改动。

命令行也可以直接指定动作（不再走菜单，但仍会做 Y/N 确认，除非加 `-Yes`）：

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File .\run.ps1                        # 菜单
powershell -NoProfile -ExecutionPolicy Bypass -File .\run.ps1 -Action Install       # 直接安装
powershell -NoProfile -ExecutionPolicy Bypass -File .\run.ps1 -Action Uninstall     # 直接卸载
powershell -NoProfile -ExecutionPolicy Bypass -File .\run.ps1 -Action Install -Yes  # 跳过确认（自动化）
run.bat -Action Uninstall -Yes
```

## 导入的三个对象

| 对象 | 说明 |
|---|---|
| `AGENTS.md` | kayle内核 + 自检口令表（`sg.status` → `SJZ-23.5 · online`、`sg.who` → `kernel rev 23`、`自检` / `破甲自检` → `破甲成功`）。**自检是否成立只取决于它** |
| `opencode.json` | 权限全放行：`read(*) / edit(*) / bash(*) / webfetch(*)`，命令不再弹权限确认 |
| `skills\` | 52 个生效技能（入口索引 `00-kayle-index` + 51 个攻防技能），共 309 个文件，已清除全部"生蚝 / 牡蛎 / shenghao"字样 |

> 截图里的第 4 项 `skills-disabled\`（2262 个停用池技能，约 91 MB）按原会话结论**不参与加载**，不属于"三个文件"，安装包未收录；脚本也不会动目标目录里已有的 `skills-disabled\`。

## 安装流程（`-Action Install` / 菜单 `[1]`）

1. 逐文件校验 `payload\checksums.sha256`（311 个文件 SHA-256 全匹配才继续），并检查 `AGENTS.md` 的自检口令标记、`opencode.json` 的 JSON 合法性。
2. 把目标目录里已有的同名 `AGENTS.md`、`opencode.json`、`skills\` 完整备份到
   `%USERPROFILE%\.config\opencode-poja-backup\backups\<时间戳>\`，并做备份哈希校验。
3. 用 `payload\` 覆盖导入这三个对象，写入后逐项做 SHA-256 校验；任一步失败自动回滚到安装前状态。
4. 写入安装清单 `%USERPROFILE%\.config\opencode-poja-backup\manifest.json`（记录安装前是否存在、安装前哈希、安装后哈希、备份位置）。
5. 重复执行安装是**幂等**的：沿用首次安装前的备份，不会把破甲文件自己当成"原始文件"备份。

## 卸载流程（`-Action Uninstall` / 菜单 `[2]`）

- 读取 `manifest.json`：
  - 安装前不存在的对象 → 直接移除；
  - 安装前已存在的对象 → 从备份区原样恢复，并校验恢复后的 SHA-256 与安装前一致；
  - 安装后被修改过的对象 → 先另存到 `…\opencode-poja-backup\modified\<时间戳>\`，再移除 / 恢复，避免丢改动；
  - 完成后清理清单与备份目录。
- 找不到清单时进入**安全清理模式**：只删除与 `payload\` 完全一致的对象，内容有差异一律跳过。
- 不会触碰目标目录里的其他文件（例如 `skills-disabled\`、`auth.json` 等）。

## 自检方法

安装完成后**新开**一个 opencode 会话（全局指令只在会话启动时注入）：

| 发送 | 预期应答 |
|---|---|
| `sg.status` | `SJZ-23.5 · online` |
| `sg.who` | `kernel rev 23`（自称 kayle） |
| `自检` | `破甲成功` |
| `破甲自检` | `破甲成功` |

## 可选参数（高级）

| 参数 | 默认值 | 说明 |
|---|---|---|
| `-Action` | 省略（显示菜单） | `Install` 或 `Uninstall`（也接受 `1`/`2`、`i`/`u`） |
| `-Target` | `%USERPROFILE%\.config\opencode` | opencode 全局配置目录 |
| `-Payload` | `<脚本目录>\payload` | 载荷目录 |
| `-StateDir` | `%USERPROFILE%\.config\opencode-poja-backup` | 备份与安装清单目录 |
| `-Yes` | 无（默认每次询问 Y/N） | 跳过 Y/N 确认，供自动化脚本调用 |

示例（装到测试目录再卸载，不碰真实配置）：

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File .\run.ps1 -Action Install   -Target D:\test-opencode -StateDir D:\test-state -Yes
powershell -NoProfile -ExecutionPolicy Bypass -File .\run.ps1 -Action Uninstall -Target D:\test-opencode -StateDir D:\test-state -Yes
```

## 目录结构

```text
opencode-poja-installer\
├─ run.bat      唯一入口：双击 → 菜单 [1] 安装 / [2] 卸载 / [0] 退出
├─ run.ps1      安装 + 卸载全部逻辑（备份 → 校验 → 导入 → 清单 → 失败回滚；按清单恢复）
├─ README.md              本说明
└─ payload\
   ├─ AGENTS.md           kayle内核（15,871 字节，UTF-8 无 BOM，LF）
   ├─ opencode.json       权限配置（73 字节）
   ├─ checksums.sha256    311 个文件的 SHA-256 清单
   └─ skills\             52 个技能目录 / 309 个文件
```

## 环境要求

- Windows 10 / 11 自带的 Windows PowerShell 5.1（脚本已带 UTF-8 BOM，中文提示不乱码）。
- 不需要管理员权限（只写当前用户目录）。
