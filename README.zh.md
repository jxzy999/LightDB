# LightDB for macOS

[English](README.md)

LightDB 是基于 [TablePro v0.88.0](https://github.com/TableProApp/TablePro/tree/v0.88.0) 开发的原生 macOS 数据库客户端，应用标识为 `com.zw.lightDB`。打开 SQLite 文件或连接 MySQL 后，可以浏览表、编辑数据、执行 SQL。首次启动即可使用全部本地功能。

- **查询图表。** 执行查询，在结果区域切换到图表，可以选择柱状图、折线图、面积图或散点图。
- **主键编辑。** 在表结构编辑器里选择编辑主键，可增加或删除成员列、把主键换到其他列、调整复合主键的顺序。保存前可以预览 SQL。SQLite 在事务中重建表，MySQL 用一条 ALTER TABLE 更换主键。
- **跨 Mac 同步。** 在「设置 → 同步」选择文件夹，在其他 Mac 上选择同一个共享目录，也可以选择 iCloud Drive 下的文件夹。目录会保存你勾选的连接信息、偏好和查询，请按数据可见范围选择。数据库密码保存在本机钥匙串。跨设备带走密码，可以在导出连接时勾选凭据并设置加密口令，再在另一台 Mac 导入。
- **团队资料和分享。** 在各台 Mac 选择同一个团队资料库目录即可协作。查询或结果可以导出为 `.lightdbshare` 文件，收件人可以在 LightDB 预览，导出时可以加密。
- **更新。** 应用内更新入口指向本 fork。数据库及自选的第三方服务使用各自的凭据。

## 本机构建

按 [macOS 贡献指南](apple/CONTRIBUTING.md) 配置工具和依赖后，在仓库根目录执行：

```sh
apple/scripts/download-libs.sh
apple/scripts/generate-project.sh macos
xcodebuild -project apple/TablePro.xcodeproj -scheme TablePro -configuration Debug -skipPackagePluginValidation build
```

用 Developer ID Application 证书生成 Release 安装包，运行 `apple/scripts/package-lightdb.sh /输出目录`。签名证书及私钥需在本机钥匙串中。脚本默认打包 Apple Silicon 和 Intel 通用版本，支持指定签名身份、开发团队和架构。

## 开源许可

LightDB 是独立维护的 fork，自 2026-12-01 起修改 macOS 版本。应用源码和继承的图表实现使用 [AGPL-3.0-or-later](LICENSE)，上游保留原有版权与[商标政策](TRADEMARKS.md)。其他平台目录保留上游代码。对应源码可在 [lightdb 分支](https://github.com/jxzy999/LightDB/tree/lightdb) 查看。
