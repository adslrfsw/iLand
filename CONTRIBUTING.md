# 参与 iLand 开发

欢迎提交复现步骤、翻译、界面改进和代码。请确保你有权按 [MITNC-1.1](LICENSE) 授权所提交的内容。

## 本地开发

1. 按 [README](README.md) 安装工具链，运行 `./scripts/package.command`。
2. 修改后运行 `./Tests/run.command --quick`。涉及系统 API 或打包时再运行 `./Tests/run.command --compat` 并复查应用包。
3. 说明你实际测试的 macOS 版本、屏幕配置、授权状态和复现步骤。请区分编译检查与实际运行。

## 代码入口

- [面板和状态](NativeMenu/Panel.swift)、[收纳策略](NativeMenu/Visibility.swift)、[跨屏布局](NativeMenu/StatusLayout.swift)
- [媒体会话](NativeMenu/Playback.swift)、[播放界面](NativeMenu/PlayerView.swift)、[像素猫动作](NativeMenu/PixelPet.swift)
- [语言选择](NativeMenu/Localization.swift)、[字符串目录](NativeMenu/Localizable.xcstrings)、[像素猫图集](NativeMenu/Assets/Kitten/)
- [构建设置与应用包组装](scripts/app-build.zsh)、[社区版构建入口](scripts/package.command)

新增界面文案时，用简体中文写原文，运行 `./scripts/localize.command --sync` 同步目录，再补全英文译文，运行 `./scripts/localize.command --check`。图集使用 24 × 20 像素的透明单元格，按清单逐行排列。颜色、镜像和动作由 [PixelPet 测试](Tests/PixelPet/main.swift) 验证。

不同发行版使用同一套 Swift 源码。默认构建使用本仓库的社区版资源。其他发行版可在构建时提供独立的 `Info.plist`、图标、猫咪图集和补充译文。语言选项按 `CFBundleLocalizations` 排序。使用自己的应用标识、偏好设置域和收纳目录，避免与其他安装共用数据。

## 测试与隐私

默认回归使用模拟菜单策略和独立测试记录。若要操作真实菜单，请在合适的测试环境里使用 [Menu Lab](Tests/MenuLab/README.md)。反馈收纳问题时可以附上脱敏后的[诊断报告](docs/Features.md#收纳诊断报告)。请勿提交密钥、安装包、个人设置或原始收纳列表。
