# 增强功能插件来源

功能插件（`docs/feature-plugins.md`）移植自社区增强版
[91vrvd/Coda](https://github.com/91vrvd/Coda)（Coda 7obu 增强版，基于官方
Wow-CaiCai/Coda v0.1.7 二次开发），许可证 GNU AGPL-3.0，与本仓库一致。
移植代码保留原作者署名，改动包括：拆为可开关模块、默认关闭、
剥离未随本批移植的耦合部分（Studio 音效链、在线伴奏、K 歌录音棚）。

## AI 本地伴奏（第一批）

- 分轨引擎、模型管理、双轨播放、模型管理页：移植自 91vrvd/Coda
  `Core/Player/Accompaniment/` 与 `Features/Studio/`，AGPL-3.0。
- HTDemucs 模型：Meta 开源 HTDemucs（MIT），CoreML FP16 转换版由
  [dexxdean/htdemucs-coreml](https://huggingface.co/dexxdean/htdemucs-coreml)
  发布（MIT）。模型不随包分发，用户在应用内按需手动下载或本地导入。
