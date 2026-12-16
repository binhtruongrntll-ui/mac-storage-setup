# mac-storage-setup

**中文** | [English](README.en.md)

一条命令，把 Mac 上的大文件夹、AI 模型和开发缓存搬到外置 SSD。原来的路径保持不变，App、脚本和项目里的设置都不用改。

适合内置盘只有 256GB / 512GB、又接了一块外置 SSD 的 Mac。Intel 和 Apple 芯片的 Mac 都能用，不需要安装任何东西。

## 一键运行

打开「终端」，粘贴这一行，回车：

```bash
curl -fsSL https://raw.githubusercontent.com/binhtruongrntll-ui/mac-storage-setup/main/mac-storage-setup.sh -o ~/mac-storage-setup.sh && bash ~/mac-storage-setup.sh
```

脚本会先扫描、列出一份勾选清单，你确认后才会动手。只想看看会做什么：

```bash
bash ~/mac-storage-setup.sh --dry-run
```

## 它会做什么

| 类别 | 内容 | 方式 |
|---|---|---|
| 主目录里的大文件夹 | 1GB 以上的项目、素材等文件夹；还可以把任意文件夹拖进窗口加入 | 搬走后原位置留链接 |
| AI 模型 | Hugging Face、Ollama、LM Studio、PyTorch、Whisper | 搬走 + 链接，必要时加环境变量 |
| 开发缓存 | uv、pip、npm、Yarn、Bun、Playwright、Gradle、Maven、Cargo、Go、Android SDK | 同上 |
| iPhone / iPad 备份 | 访达里的设备备份 | 搬走 + 链接 |
| Xcode | 归档 Archives 搬走；可清空 DerivedData、iOS DeviceSupport；删除失效模拟器 | 本体按苹果要求留在内置盘 |
| Unity | Unity Hub 安装位置改到外置盘，已装的编辑器一起搬 | 修改 Hub 设置 |
| 系统 | 关闭硬盘睡眠（防止睡眠后掉盘）、外置盘开机即挂载 | 需要输入一次开机密码 |

只会出现你电脑上真的有的项目。「下载」「影片」「音乐」默认不勾选，「文稿」「桌面」和照片图库不会自动处理（原因见下）。

## 安全设计

- **先复制、再核对**：文件数量完全一致才处理原件，不一致就保持原样
- **原件不删除**：先挪进主目录的 `mac-storage-setup-originals-时间` 文件夹，你确认没问题后再用 `--cleanup` 删除
- **唯一直接删除的是可重建的缓存**（DerivedData、DeviceSupport），而且要你勾选
- **随时撤销**：每一步都记录在外置盘的 `.mac-storage-setup/manifest.tsv`，`--undo` 会把数据复制回来、删掉环境变量、恢复 Unity 设置
- 环境变量只在外置盘挂载时生效，外置盘没接上时不会把数据写错地方
- 运行前检查相关 App 是否还开着；完整日志保存在外置盘上

## 其他命令

```bash
bash ~/mac-storage-setup.sh --undo      # 撤销，把数据复制回内置盘
bash ~/mac-storage-setup.sh --cleanup   # 确认一切正常后，删除原件备份，真正腾出空间
```

## 要求

- 外置盘格式为 **APFS**（磁盘工具 → 显示所有设备 → 选物理盘 → 抹掉 → APFS、GUID 分区图）
- 40Gbps 硬盘盒请插在**雷雳口**，脚本会检查是不是降成了 USB 模式
- 搬完后外置盘要一直接着，**不要改盘名**

## 脚本做不了、需要手动点的

运行结束会按你电脑上装的 App 列出来，常见的有：

- **照片**：照片图库不能用链接，要按住 Option 打开“照片”，选外置盘上的图库，再设为系统照片图库
- **App Store**（macOS 15.1+）：设置里打开“将大型 App 下载并安装到单独的磁盘”
- **Photoshop** 暂存盘、**Docker Desktop** 磁盘镜像位置、**Xcode** 模拟器版本
- **微信**等沙盒 App：链接对它们无效，推荐用 [AppPorts](https://github.com/wzh4869/AppPorts)
- **时间机器**默认不备份外置盘，需要在选项里把它从排除列表删掉

## 为什么不处理「文稿」「桌面」

如果开了 iCloud 的“桌面与文稿”同步，把它们换成链接会让 iCloud 删除云端那份。需要的话，可以把里面的子文件夹拖进脚本窗口单独搬，脚本会再提醒一次。

## 常见问题

**系统弹窗问“终端”能否访问某个文件夹或可移除宗卷？** 点「好」。

**看不到 iPhone 备份？** 系统设置 → 隐私与安全性 → 完全磁盘访问权限，加上“终端”，再运行一次。

**Python 虚拟环境要重建吗？** 不用。原路径还在（是个链接），里面写死的路径照样有效。

## 免责声明

脚本会移动你的文件。运行前请做好备份，先用 `--dry-run` 看清楚计划。按 MIT 许可证提供，不附带任何担保。

## 许可证

[MIT](LICENSE)
