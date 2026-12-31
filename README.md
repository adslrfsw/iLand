<p align="center">
  <img src="docs/icon.png" width="112" alt="iLand 经典图标，椰树下打盹的小猫">
</p>

<h1 align="center">iLand</h1>

<p align="center">
  把常用菜单栏图标、播放控制和一只像素猫放在 Mac 屏幕顶部。
  <br>
  <a href="docs/README.en.md">English</a> · <a href="docs/Features.md">使用指南</a> · <a href="CONTRIBUTING.md">参与开发</a> · <a href="LICENSE">MITNC-1.1</a>
</p>

<p align="center">
  <img src="docs/pets.png" width="282" alt="杏仁奶糖在微笑，草莓糯米戴着耳机，蓝莓布丁捧着手机">
</p>

iLand 是一个用 Swift 和 AppKit 编写的 macOS 小工具。有刘海时，它沿着刘海展开。在外接显示器和没有刘海的 Mac 上，它停在屏幕顶端中央。

- **菜单栏**　按住 ⌘ 拖入第三方图标，点击打开菜单或弹窗。再按住 ⌘ 拖回菜单栏即可移出。
- **正在播放**　悬停查看封面、播放进度和歌词，切换歌曲、音量或声音输出设备。可用的控件取决于播放器。
- **像素猫**　听歌时戴上耳机点头，看短视频时捧起手机。可以换肤、换边或隐藏。

## 从源码构建

运行需要 Apple 芯片 Mac 和 macOS 14 或更高版本。构建需要完整 Xcode、Swift 6 和支持项目系统接口的 macOS SDK。已在 Xcode 27.3 上检查。首次构建会从 GitHub 下载并校验固定版本的媒体组件。

```sh
git clone https://github.com/adslrfsw/iLand.git
cd iLand
./scripts/package.command
open "dist/iLand Community.app"
```

构建脚本使用临时签名，无需开发者账号。它只输出应用包，不会自行安装或申请权限。要长期使用，可以先将应用拖到「应用程序」再打开。重新编译后，macOS 可能要求重新授权。

**社区版**使用独立的应用图标和像素猫配色，页首展示的是 iLand 的经典形象。社区版有单独的应用标识、设置和收纳记录，不连接官方更新通道。更新时拉取新代码并重新构建。不同版本会操作同一条系统菜单栏，切换前请先退出正在运行的版本。

## 第一次使用

1. 将鼠标移到屏幕顶部中央，展开面板，点齿轮打开设置。
2. 如果需要收纳图标，按引导授予辅助功能权限。只用播放器或像素猫可以跳过。
3. 在面板所在屏幕按住 ⌘，将可移动的第三方菜单栏图标拖入，看到「松开添加」后松手。

macOS 14、15、26 的隐藏功能使用实验性占位方式，可能改变图标顺序。macOS 27 依赖系统私有接口，部分应用只能添加快捷入口。详见[支持范围和恢复方法](docs/Features.md)。

## 开发

```sh
./Tests/run.command --quick
./Tests/run.command --compat
```

两条命令都在当前 Mac 上运行回归测试。`--compat` 另检查 macOS 14、15、26、27 的编译目标。真实菜单交互可用独立的 [Menu Lab](Tests/MenuLab/README.md) 验证。

## 许可

本仓库代码和随附的社区版图形采用 [MIT + No Capture 许可证（MITNC-1.1）](LICENSE)。除第 2 条列明的排除对象外，用户可按许可条款使用、修改、商用和再分发。再分发时须按第 1 条保留版权声明、完整许可证、SPDX 标识符及相关署名信息。

构建时会下载 [MediaRemoteAdapter 0.9.1](https://github.com/ungive/mediaremote-adapter/tree/v0.9.1)，其 BSD-3-Clause 许可和版权声明随应用包保留。
