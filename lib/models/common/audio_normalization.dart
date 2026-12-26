import 'dart:async';
import 'dart:ffi' as ffi;
import 'dart:io' show File, Platform;
import 'dart:math' as math;
import 'dart:typed_data' show ByteData, Endian, Uint8List;

import 'package:PiliPlus/models/video/play/url.dart' show Volume;
import 'package:ffi/ffi.dart';
import 'package:flutter/foundation.dart' show VoidCallback, kDebugMode;
import 'package:media_kit/media_kit.dart'
    show Media, Player, PlayerConfiguration, PlayerLog;
// ignore: implementation_imports
import 'package:media_kit/src/player/native/core/native_library.dart'
    show NativeLibrary;
import 'package:path_provider/path_provider.dart' show getTemporaryDirectory;

class LoudnessActiveSummary {
  const LoudnessActiveSummary({
    required this.enabled,
    required this.modeTitle,
    required this.isBewlyMode,
    this.measuredLufs,
    this.measuredLra,
    this.measuredTp,
    this.baseGainDb,
    required this.targetLufs,
    required this.strength,
    required this.isLive,
    required this.mpvAfFilter,
  });

  final bool enabled;
  final String modeTitle;
  final bool isBewlyMode;
  final double? measuredLufs;
  final double? measuredLra;
  final double? measuredTp;
  final double? baseGainDb;
  final int targetLufs;
  final int strength;
  final bool isLive;
  final String mpvAfFilter;

  String get shortStatusText {
    if (!enabled) return '已关闭';
    if (!isBewlyMode) return modeTitle;
    if (measuredLufs != null && baseGainDb != null) {
      final sign = baseGainDb! >= 0 ? '+' : '';
      final lraSuffix = (measuredLra != null && measuredLra! > 0.1)
          ? ' · LRA ${measuredLra!.toStringAsFixed(1)} LU'
          : '';
      return '原始 ${measuredLufs!.toStringAsFixed(1)} LUFS · 预增益 $sign${baseGainDb!.toStringAsFixed(1)} dB$lraSuffix';
    }
    if (isLive) {
      return '直播低延迟动态均衡中（目标 $targetLufs LUFS）';
    }
    return '自适应动态均衡生效中（目标 $targetLufs LUFS）';
  }
}

enum AudioNormalization {
  disable('禁用'),
  bewly('智能音量平衡'),
  // ref https://github.com/KRTirtho/spotube/commit/da10ab2e291d4ba4d3082b9a6ae535639fb8f1b7
  dynaudnorm('动态平滑 dynaudnorm', 'dynaudnorm=g=5:f=250:r=0.9:p=0.5'),
  loudnorm('标准响度 loudnorm', 'loudnorm=I=-16:LRA=11:TP=-1.5'),
  custom('自定义参数'),
  ;

  final String title;
  final String param;
  const AudioNormalization(this.title, [this.param = '']);

  static const String disableCode = '0';
  static const String bewlyCode = 'bewly';
  static const String dynaudnormCode = '1';
  static const String loudnormCode = '2';
  static const String customCode = '3';

  static const int minTargetLufs = -24;
  static const int maxTargetLufs = -14;
  static const int defaultTargetLufs = -18;

  static const int minStrength = 0;
  static const int maxStrength = 100;
  static const int defaultStrength = 75;

  /// -1.0 dBFS 采样峰值上限 (10^(-1/20) ≈ 0.89125)
  static const double peakLimitLinear = 0.89125;

  /// 原仓库仅 Android 预编译 libmpv 编入了 dynaudnorm / loudnorm / alimiter 滤镜，
  /// 对齐既有设置页门控（Debug 模式或 Android 端开放）。
  static bool get isPlatformSupported => kDebugMode || Platform.isAndroid;

  static bool isEnabledConfig(String config) =>
      config.isNotEmpty && config != disableCode;

  static String getTitleFromConfig(String config) => switch (config) {
    disableCode => disable.title,
    bewlyCode => bewly.title,
    dynaudnormCode => dynaudnorm.title,
    loudnormCode => loudnorm.title,
    customCode => custom.title,
    _ => config,
  };

  static String getSettingSummary({
    required String config,
    required int targetLufs,
    required int strength,
    String fallback = disableCode,
  }) {
    if (!isEnabledConfig(config)) {
      return '当前:「已禁用」';
    }
    if (config == bewlyCode) {
      return '当前:「${bewly.title}」· 目标 $targetLufs LUFS · 强度 $strength%';
    }
    final modeTitle = getTitleFromConfig(config);
    if ((config == loudnormCode || loudnormRegExp.hasMatch(config)) &&
        fallback != disableCode) {
      return '当前:「$modeTitle」，无参数时:「${getTitleFromConfig(fallback)}」';
    }
    return '当前:「$modeTitle」';
  }

  static String getParamFromConfig(String config) => switch (config) {
    disableCode => disable.param,
    bewlyCode => bewlyCode,
    dynaudnormCode => dynaudnorm.param,
    loudnormCode => loudnorm.param,
    _ => config,
  };

  static final loudnormRegExp = RegExp('loudnorm=([^,]+)');

  static bool hasValidMeasuredLoudness(Volume? volume) {
    if (volume == null || !volume.isNotEmpty) return false;
    final measured = volume.measuredI.toDouble();
    return measured.isFinite && measured < -0.5 && measured > -70.0;
  }

  /// 计算跨视频基准对齐预增益（单位 dB）。无有效服务端响度数据时返回 null。
  ///
  /// 跨视频积分响度 100% 向 [targetLufs] 对齐，限制在 `[-18 dB, +10 dB]` 安全范围；
  /// [strength] 仅控制视频内部动态平滑与轻声提亮深度，两者职责彻底解耦。
  static double? computeBaseGainDb({
    required int targetLufs,
    required int strength,
    Volume? volume,
  }) {
    if (!hasValidMeasuredLoudness(volume)) return null;
    final clampedTarget = targetLufs.clamp(minTargetLufs, maxTargetLufs);
    final delta = clampedTarget - volume!.measuredI.toDouble();
    return delta.clamp(-18.0, 10.0);
  }

  /// 计算 LRA（响度范围）自适应动态平滑系数 `[0.55, 1.0]`：
  /// 原本制作均衡的音乐/播客（LRA <= 4 LU）自动减轻压缩，保留音乐呼吸感；
  /// 高动态起伏的 Vlog/影视（LRA >= 11 LU）释放完整动态均衡深度。
  static double computeLraAdaptiveFactor(Volume? volume) {
    if (volume == null || !hasValidMeasuredLoudness(volume)) return 1.0;
    final lra = volume.measuredLra.toDouble();
    if (!lra.isFinite || lra <= 0.1) return 1.0;
    final t = ((lra - 4.0) / 7.0).clamp(0.0, 1.0);
    return 0.55 + 0.45 * t;
  }

  /// 估算局部有效均衡参数，供真实滤镜图与设置页严格保持同源一致。
  static ({
    double? baseGainDb,
    double targetRms,
    int frameMs,
    int gaussFrames,
    double maxGainLinear,
    double lraFactor,
  })
  resolveBewlyParameters({
    required int targetLufs,
    required int strength,
    Volume? volume,
    bool isLive = false,
  }) {
    final clampedTarget = targetLufs.clamp(minTargetLufs, maxTargetLufs);
    final clampedStrength = strength.clamp(minStrength, maxStrength);
    final norm = clampedStrength / 100.0;

    final baseGainDb = computeBaseGainDb(
      targetLufs: clampedTarget,
      strength: clampedStrength,
      volume: volume,
    );

    final lraFactor = computeLraAdaptiveFactor(volume);
    final effectiveNorm = (norm * lraFactor).clamp(0.0, 1.0);

    // 双声道 BS.1770 响度与每声道 RMS 映射：L_LUFS ≈ 2.319 + 20 * log10(rms)
    final targetRms = math
        .pow(10.0, (clampedTarget - 2.319) / 20.0)
        .toDouble()
        .clamp(0.02, 0.35);

    // 直播采用低延迟窗口（f=80, g=5 ≈ 400ms）；
    // 点播采用适中平滑窗口（f=150, g=5..9 ≈ 0.75s..1.35s），兼顾平滑度与切歌/拖动响应速度。
    final int frameMs = isLive ? 80 : 150;
    int gaussFrames;
    if (isLive) {
      gaussFrames = 5;
    } else {
      gaussFrames = (9 - effectiveNorm * 4).round();
      if (gaussFrames.isEven) gaussFrames -= 1;
      gaussFrames = gaussFrames.clamp(5, 9);
    }

    // 最大局部提亮增益：
    // - 有服务端预增益时，补充视频内局部提亮：+3.0 ~ +9.0 dB (经 LRA 自适应缩放)
    // - 无服务端预增益时兼顾整体拉齐：+5.0 ~ +12.0 dB
    final double maxBoostDb = baseGainDb != null
        ? (3.0 + 6.0 * effectiveNorm)
        : (5.0 + 7.0 * effectiveNorm);
    final maxGainLinear = math.pow(10.0, maxBoostDb / 20.0).toDouble();

    return (
      baseGainDb: baseGainDb,
      targetRms: targetRms,
      frameMs: frameMs,
      gaussFrames: gaussFrames,
      maxGainLinear: maxGainLinear,
      lraFactor: lraFactor,
    );
  }

  /// 使用 `alimiter` 与 `dynaudnorm` 构建智能均衡链，不依赖 `volume` 滤镜：
  /// 1) 跨视频基准响度预增益（`alimiter=level_in=...:limit=1:attack=5:release=50:level=0:latency=1`，可选）
  /// 2) LRA 自适应动态平衡（`dynaudnorm`，`strength == 0` 且已有预增益时跳过；由 `m` 上限自然约束底噪放大）
  /// 3) `-1.0 dBFS` 前瞻峰值防爆音限制器（`alimiter`，带 `latency=1` 自动延迟补偿）
  static String buildBewlyFilterGraph({
    required int targetLufs,
    required int strength,
    Volume? volume,
    bool isLive = false,
  }) {
    final params = resolveBewlyParameters(
      targetLufs: targetLufs,
      strength: strength,
      volume: volume,
      isLive: isLive,
    );
    final clampedStrength = strength.clamp(minStrength, maxStrength);
    final hasPreGain =
        params.baseGainDb != null && params.baseGainDb!.abs() >= 0.05;
    final preGainLinear = hasPreGain
        ? math
              .pow(10.0, params.baseGainDb! / 20.0)
              .toDouble()
              .clamp(0.015625, 64.0)
        : null;

    // 强度为 0% 且具备服务端精准响度时，合并为单级 alimiter，同时完成预增益与 -1.0 dBFS 峰值限幅
    final applyDynamicStage = clampedStrength > 0 || params.baseGainDb == null;
    if (!applyDynamicStage) {
      if (preGainLinear != null) {
        return 'alimiter='
            'level_in=${preGainLinear.toStringAsFixed(4)}:'
            'limit=${peakLimitLinear.toStringAsFixed(5)}:'
            'attack=5:'
            'release=80:'
            'level=0:'
            'latency=1';
      }
      return 'alimiter='
          'limit=${peakLimitLinear.toStringAsFixed(5)}:'
          'attack=5:'
          'release=80:'
          'level=0:'
          'latency=1';
    }

    final stages = <String>[
      if (preGainLinear != null)
        'alimiter='
            'level_in=${preGainLinear.toStringAsFixed(4)}:'
            'limit=1:'
            'attack=5:'
            'release=50:'
            'level=0:'
            'latency=1',
      'dynaudnorm='
          'f=${params.frameMs}:'
          'g=${params.gaussFrames}:'
          'p=${peakLimitLinear.toStringAsFixed(5)}:'
          'm=${params.maxGainLinear.toStringAsFixed(2)}:'
          'r=${params.targetRms.toStringAsFixed(4)}:'
          'n=1:'
          'b=1',
      'alimiter='
          'limit=${peakLimitLinear.toStringAsFixed(5)}:'
          'attack=5:'
          'release=80:'
          'level=0:'
          'latency=1',
    ];

    return stages.join(',');
  }

  static String parse(
    Volume? volume,
    String param, {
    String fallbackConfig = disableCode,
    int targetLufs = defaultTargetLufs,
    int strength = defaultStrength,
    bool isLive = false,
  }) {
    if (volume != null && volume.isNotEmpty) {
      return param.replaceFirstMapped(
        loudnormRegExp,
        (i) =>
            'loudnorm=${volume.format(
              Map.fromEntries(
                i.group(1)!.split(':').map((item) {
                  final parts = item.split('=');
                  return MapEntry(parts[0].toLowerCase(), num.parse(parts[1]));
                }),
              ),
            )}',
      );
    } else {
      final replacement = fallbackConfig == bewlyCode
          ? buildBewlyFilterGraph(
              targetLufs: targetLufs,
              strength: strength,
              isLive: isLive,
            )
          : getParamFromConfig(fallbackConfig);
      return param.replaceFirst(loudnormRegExp, replacement);
    }
  }

  /// 计算 >100% 播放器音量时的无削波增强滤镜（使用三次方曲线，与 mpv 原生手感一致）。
  static String? buildVolumeBoostFilter(double volumeFactor) {
    if (volumeFactor <= 1.0) return null;
    final db = (60 * math.log(volumeFactor) / math.ln10 * 2).round() / 2;
    final gain = math.pow(10, db / 20).toDouble().clamp(1.0, 64.0);
    return 'alimiter=level_in=${gain.toStringAsFixed(3)}:limit=1:level=0';
  }

  /// 构建仅包含音量均衡部分的原始滤镜串（不含 `lavfi=[...]` 外壳及超 100% 音量增益）。
  static String buildNormalizationStages({
    required String config,
    int targetLufs = defaultTargetLufs,
    int strength = defaultStrength,
    Volume? volume,
    String fallbackConfig = disableCode,
    bool isLive = false,
  }) {
    final trimmed = config.trim();
    if (!isEnabledConfig(trimmed) || trimmed == customCode) {
      return '';
    }
    if (trimmed == bewlyCode) {
      return buildBewlyFilterGraph(
        targetLufs: targetLufs,
        strength: strength,
        volume: volume,
        isLive: isLive,
      );
    }
    final rawParam = getParamFromConfig(trimmed);
    var parsed = parse(
      volume,
      rawParam,
      fallbackConfig: fallbackConfig,
      targetLufs: targetLufs,
      strength: strength,
      isLive: isLive,
    ).trim();
    if (parsed.startsWith('lavfi=[') && parsed.endsWith(']')) {
      parsed = parsed.substring(7, parsed.length - 1).trim();
    }
    return parsed;
  }

  /// 构建直接下发给 mpv `setProperty('af', ...)` 的完整滤镜字符串。
  /// 同时合成音量均衡链与 >100% 播放器音量抗削波放大链，互不覆盖。
  static String buildMpvAfFilter({
    required String config,
    int targetLufs = defaultTargetLufs,
    int strength = defaultStrength,
    Volume? volume,
    String fallbackConfig = disableCode,
    bool isLive = false,
    double volumeFactor = 1.0,
    bool limiterAvailable = true,
  }) {
    final normStages = isPlatformSupported
        ? buildNormalizationStages(
            config: config,
            targetLufs: targetLufs,
            strength: strength,
            volume: volume,
            fallbackConfig: fallbackConfig,
            isLive: isLive,
          )
        : '';
    // A missing limiter must not discard an independent normalization chain.
    if (!limiterAvailable && normStages.contains('alimiter')) return '';
    final boostStage = limiterAvailable
        ? buildVolumeBoostFilter(volumeFactor)
        : null;

    if (normStages.isEmpty && boostStage == null) {
      return '';
    }
    if (normStages.isEmpty) {
      return 'lavfi=[$boostStage]';
    }
    if (normStages.startsWith('lavfi=')) {
      return boostStage == null ? normStages : '$normStages,$boostStage';
    }
    final combined = boostStage == null
        ? normStages
        : '$normStages,$boostStage';
    return 'lavfi=[$combined]';
  }

  static LoudnessActiveSummary describeActiveState({
    required String config,
    required int targetLufs,
    required int strength,
    Volume? volume,
    String fallbackConfig = disableCode,
    bool isLive = false,
  }) {
    final enabled = isEnabledConfig(config);
    final isBewly = config == bewlyCode;
    final filter = buildMpvAfFilter(
      config: config,
      targetLufs: targetLufs,
      strength: strength,
      volume: volume,
      fallbackConfig: fallbackConfig,
      isLive: isLive,
    );
    final validVol = hasValidMeasuredLoudness(volume);
    return LoudnessActiveSummary(
      enabled: enabled && filter.isNotEmpty,
      modeTitle: getTitleFromConfig(config),
      isBewlyMode: isBewly,
      measuredLufs: validVol ? volume!.measuredI.toDouble() : null,
      measuredLra: validVol && volume!.measuredLra.toDouble().isFinite
          ? volume.measuredLra.toDouble()
          : null,
      measuredTp: validVol && volume!.measuredTp.toDouble().isFinite
          ? volume.measuredTp.toDouble()
          : null,
      baseGainDb: isBewly
          ? computeBaseGainDb(
              targetLufs: targetLufs,
              strength: strength,
              volume: volume,
            )
          : null,
      targetLufs: targetLufs.clamp(minTargetLufs, maxTargetLufs),
      strength: strength.clamp(minStrength, maxStrength),
      isLive: isLive,
      mpvAfFilter: filter,
    );
  }
}

mixin AudioNormalizationMixin {
  Player? _afPlayer;
  String? _lastBoostAf;
  double _volumeFactor = 1.0;
  String _cachedNormConfig = AudioNormalization.disableCode;
  int _cachedTargetLufs = AudioNormalization.defaultTargetLufs;
  int _cachedStrength = AudioNormalization.defaultStrength;
  Volume? _cachedVolume;
  String _cachedFallbackConfig = AudioNormalization.disableCode;
  bool _cachedIsLive = false;
  Future<void> _volumeUpdate = Future.value();

  double get currentVolumeFactor => _volumeFactor;

  /// 运行时由 [applyCombinedAudioFilters] 统一通过 mpv `af` 下发，不在打开媒体时重复写入 `lavfi-complex`。
  Map<String, String>? audioFilterExtras(
    Volume? volume, {
    Map<String, String>? map,
  }) => map;

  /// 将当前的「音量均衡配置 + 超过 100% 的防削波增益」合成为同一条 `af` 滤镜下发，
  /// 避免调整音量与调节音量均衡互相覆盖。
  void applyCombinedAudioFilters(
    Player? player, {
    required String config,
    required int targetLufs,
    required int strength,
    Volume? volume,
    required String fallbackConfig,
    bool isLive = false,
  }) {
    _cachedNormConfig = config;
    _cachedTargetLufs = targetLufs;
    _cachedStrength = strength;
    _cachedVolume = volume;
    _cachedFallbackConfig = fallbackConfig;
    _cachedIsLive = isLive;

    if (player == null) return;
    _afPlayer = player;
    _lastBoostAf = AudioNormalization.buildVolumeBoostFilter(_volumeFactor);
    var nextAf = AudioNormalization.buildMpvAfFilter(
      config: config,
      targetLufs: targetLufs,
      strength: strength,
      volume: volume,
      fallbackConfig: fallbackConfig,
      isLive: isLive,
      volumeFactor: _volumeFactor,
      limiterAvailable: _boostSupported != false,
    );
    if (nextAf.contains('alimiter')) {
      prefetchBoostSupport();
      if (_boostSupported == false) {
        nextAf = AudioNormalization.buildMpvAfFilter(
          config: config,
          targetLufs: targetLufs,
          strength: strength,
          volume: volume,
          fallbackConfig: fallbackConfig,
          isLive: isLive,
          limiterAvailable: false,
        );
      } else {
        _boostWatchers.add(this);
        _watchBoostFailure(player);
      }
    }
    try {
      player.setProperty('af', nextAf);
    } catch (_) {}
  }

  /// 上游防削波音量控制（[volume] 为线性倍数，1.0 即 100%）：
  /// mpv `volume` 恒 <= 100，>100% 的增益安全合入 `af` 尾部，绝不破坏已激活的音量均衡链。
  Future<void>? setVolumeCapped(
    Player? player,
    double volume, {
    VoidCallback? reapplyFilters,
  }) {
    assert(volume >= 0);
    if (player == null) return null;
    final previous = _volumeUpdate;
    return _volumeUpdate = () async {
      try {
        await previous;
      } catch (_) {}
      if (!identical(_afPlayer, player)) {
        _afPlayer = player;
        _lastBoostAf = null;
      }
      _volumeFactor = volume;
      final nextBoostAf = AudioNormalization.buildVolumeBoostFilter(volume);
      final boostChanged = _lastBoostAf != nextBoostAf;
      if (volume > 1) prefetchBoostSupport();
      await player.setVolume(
        volume <= 1 || _boostSupported == false ? volume * 100 : 100,
      );
      if (boostChanged) {
        _lastBoostAf = nextBoostAf;
        if (reapplyFilters != null) {
          reapplyFilters();
        } else {
          applyCombinedAudioFilters(
            player,
            config: _cachedNormConfig,
            targetLufs: _cachedTargetLufs,
            strength: _cachedStrength,
            volume: _cachedVolume,
            fallbackConfig: _cachedFallbackConfig,
            isLive: _cachedIsLive,
          );
        }
      }
    }();
  }

  /// 当前 libmpv 是否编入了 alimiter：null = 未知（按可用处理），
  /// false = 已确认缺失，全进程回退 mpv 原生 volume。
  ///
  /// 各平台 libmpv 裁剪不同：Android 有 alimiter 无 volume；实测 iOS 的
  /// melodink 构建其 libavfilter 只有 equalizer/overlay 两个滤镜（#3448 的
  /// 回归）。不按平台硬编码，运行时三层探测，任何缺失 alimiter 的构建都
  /// 会回退（响度优先、接受削波，与 #3448 之前行为一致）：
  ///
  /// 1. FFI 直查 libavfilter 滤镜注册表，同步零副作用；
  /// 2. 符号未导出时起临时播放器（`ao=null` 无声输出，不触碰系统音频
  ///    会话）播放生成的静音，逼音频滤镜链立即初始化，从 mpv error 日志
  ///    里找失败证据；
  /// 3. 真实播放期的 error 日志兜底，探测误判时自愈。
  ///
  /// 第 2 层是功能性验证（真的让 mpv 初始化一次滤镜链），而非对二进制
  /// 的结构推断——误判方向（误报可用）可被第 3 层纠正，失败模式收敛。
  ///
  /// 音量偏好 >100% 时会在启动阶段预取（见 [prefetchBoostSupport]）。
  static bool? _boostSupported;
  static bool _probeStarted = false;
  static final Set<AudioNormalizationMixin> _boostWatchers = {};

  StreamSubscription<PlayerLog>? _boostLogSub;
  Player? _boostLogPlayer;

  /// 启动预取（音量偏好 >100% 时由 main 调用）：FFI 查不到的平台
  /// （Windows）提前在后台跑静音探测，用户点开视频前结果大概率已
  /// 就绪，首次播放无需等待探测。
  static void prefetchBoostSupport() {
    if (_boostSupported != null || _probeStarted) return;
    _boostSupported = _hasAlimiterByFfi();
    if (_boostSupported == null) {
      _probeAlimiter();
    }
  }

  /// 直查 libavfilter 的滤镜注册表：`avfilter_get_by_name("alimiter")`
  /// 返回非空即滤镜已编入。
  ///
  /// 符号位置因打包方式而异：Android/Linux 的 ffmpeg 静态链在 libmpv
  /// 里且导出符号（Android 实测 `nm -D` 可见）；melodink/darwin 构建把
  /// ffmpeg 拆成独立的 `Avfilter.framework`（iOS 实测导出该符号）；
  /// Windows 的 libmpv-2.dll 裁剪了 ffmpeg 符号（实测仅导出 mpv API），
  /// 全部查不到时返回 null，交给静音探测。
  static bool? _hasAlimiterByFfi() {
    // NativeLibrary.path 在 MediaKit 未初始化时会 throw，包进 try 兑现
    // 「查不到返回 null」的契约
    try {
      for (final name in [
        NativeLibrary.path,
        'Avfilter.framework/Avfilter',
      ]) {
        try {
          final avfilterGetByName =
              ffi.DynamicLibrary.open(
                name,
              ).lookupFunction<
                ffi.Pointer<ffi.Void> Function(ffi.Pointer<Utf8>),
                ffi.Pointer<ffi.Void> Function(ffi.Pointer<Utf8>)
              >('avfilter_get_by_name');
          final filter = 'alimiter'.toNativeUtf8();
          try {
            return avfilterGetByName(filter) != ffi.nullptr;
          } finally {
            malloc.free(filter);
          }
        } catch (_) {}
      }
    } catch (_) {}
    return null;
  }

  /// 静音探测（失败自动重试，同时至多一路在跑）：临时播放器 `ao=null`
  /// 播放生成的极短静音
  /// WAV（untimed 下瞬时完成），音频滤镜链在首帧即初始化——缺 alimiter 的话 lavfi 的 error 日志
  /// 当场出现，不用等真实视频出声。探测与真实播放并行，谁先出结果用谁。
  static Future<void> _probeAlimiter() {
    if (_probeStarted) return Future.value();
    _probeStarted = true;
    return () async {
      Player? probe;
      StreamSubscription<PlayerLog>? logSub;
      StreamSubscription<bool>? completedSub;
      final done = Completer<void>();
      void finish() {
        if (!done.isCompleted) done.complete();
      }

      final timeout = Timer(const Duration(seconds: 2), finish);
      try {
        final dir = await getTemporaryDirectory();
        final file = File(
          '${dir.path}/pili_alimiter_probe.wav',
        );
        if (!file.existsSync()) {
          await file.writeAsBytes(_silenceWav, flush: true);
        }
        probe = await Player.create(
          configuration: const PlayerConfiguration(
            // 滤镜初始化失败走 error 级日志，至少要收 error 级
            logLevel: .error,
            // untimed：不按实时节流，静音文件瞬时播完
            options: {'ao': 'null', 'untimed': 'yes'},
          ),
        );
        logSub = probe.stream.log.listen(
          (log) {
            if (_isAlimiterFailure(log)) _markBoostUnsupported();
          },
        );
        // completed 流在加载开始/stop/seek 也会发 false，只有 EOF 是 true；
        // 滤镜初始化失败的 error 日志因果上先于 EOF，只在 EOF 收尾
        completedSub = probe.stream.completed.listen(
          (completed) {
            if (completed) {
              _boostSupported ??= true;
              finish();
            }
          },
        );
        probe.setProperty(
          'af',
          'lavfi=[alimiter=level_in=1.0:limit=1:level=0]',
        );
        // open 若挂起，靠 2s 超时完成的 done 兜住，探测不会卡死
        await Future.any([probe.open(Media(file.path)), done.future]);
        await done.future;
      } catch (_) {
        // Unavailable probe is inconclusive: allow retry on the next request.
      } finally {
        _probeStarted = false;
        timeout.cancel();
        await logSub?.cancel();
        await completedSub?.cancel();
        probe?.dispose();
      }
    }();
  }

  /// 确认滤镜缺失：全进程记下，并让所有正挂着失效 af 的实例按最近一次
  /// 音量恢复原生增益（`_cappedVolume` 镜像最近请求，重放是幂等的）。
  static void _markBoostUnsupported() {
    if (_boostSupported == false) return;
    _boostSupported = false;
    final watchers = _boostWatchers.toList();
    _boostWatchers.clear();
    for (final watcher in watchers) {
      watcher._fallbackToNativeVolume();
    }
  }

  void _fallbackToNativeVolume() {
    final player = _boostLogPlayer;
    _boostLogSub?.cancel();
    _boostLogSub = null;
    _boostLogPlayer = null;
    if (player != null && identical(player, _afPlayer)) {
      applyCombinedAudioFilters(
        player,
        config: _cachedNormConfig,
        targetLufs: _cachedTargetLufs,
        strength: _cachedStrength,
        volume: _cachedVolume,
        fallbackConfig: _cachedFallbackConfig,
        isLive: _cachedIsLive,
      );
      // Serialize with outstanding slider updates, just like normal playback.
      _volumeUpdate = _volumeUpdate.catchError((Object _) {}).then((_) async {
        if (identical(player, _afPlayer))
          await player.setVolume(_volumeFactor * 100);
      });
    }
  }

  /// 播放期兑底：滤镜缺失时 lavfi 初始化失败的 error 日志会带上
  /// 'alimiter' 字样（只有我们自己的 af 串会产生这个词）。即使静音探测
  /// 已判为可用，真实播放中若出现矛盾证据也会翻回并回退。
  void _watchBoostFailure(Player player) {
    if (_boostLogPlayer == player) return;
    _boostLogSub?.cancel();
    _boostLogPlayer = player;
    _boostLogSub = player.stream.log.listen(
      (log) {
        if (_isAlimiterFailure(log)) {
          _markBoostUnsupported();
        }
      },
      // 播放器 dispose 后日志流关闭，清掉本地状态
      onDone: () {
        _boostLogSub = null;
        _boostLogPlayer = null;
        _lastBoostAf = null;
        _boostWatchers.remove(this);
      },
    );
  }

  static bool _isAlimiterFailure(PlayerLog log) =>
      (log.level == 'error' || log.level == 'fatal') &&
      log.text.contains('alimiter') &&
      RegExp(
        r'no such filter|filter not found|unknown filter',
        caseSensitive: false,
      ).hasMatch(log.text);

  /// 0.05s @ 8kHz 单声道 16bit 全零 PCM：音频链在首帧解码时即完成初始
  /// 化，无需播完整个文件，配合 untimed 探测几十毫秒内结束
  static final List<int> _silenceWav = _buildSilenceWav(8000 ~/ 20);

  static List<int> _buildSilenceWav(int samples, {int sampleRate = 8000}) {
    final dataLength = samples * 2;
    final view = Uint8List(44 + dataLength);

    void ascii(int offset, String value) {
      view.setAll(offset, value.codeUnits);
    }

    ascii(0, 'RIFF');
    ascii(8, 'WAVE');
    ascii(12, 'fmt ');
    ascii(36, 'data');

    ByteData.view(view.buffer)
      ..setUint32(4, 36 + dataLength, Endian.little) // RIFF 块总长
      ..setUint32(16, 16, Endian.little) // fmt 块长度
      ..setUint16(20, 1, Endian.little) // PCM
      ..setUint16(22, 1, Endian.little) // 单声道
      ..setUint32(24, sampleRate, Endian.little)
      ..setUint32(28, sampleRate * 2, Endian.little) // 字节率
      ..setUint16(32, 2, Endian.little) // 块对齐
      ..setUint16(34, 16, Endian.little) // 位深
      ..setUint32(40, dataLength, Endian.little);
    // 采样数据保持全零
    return view;
  }
}
