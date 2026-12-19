import 'package:material_ui/material_ui.dart';

abstract final class AppSpacing {
  static const double xxs = 2;
  static const double xs = 4;
  static const double sm = 8;
  static const double md = 12;
  static const double lg = 16;
  static const double xl = 20;
  static const double xxl = 24;
  static const double section = 32;

  static const EdgeInsets card = EdgeInsets.all(lg);
  static const EdgeInsets page = EdgeInsets.fromLTRB(lg, xl, lg, section);

  /// 页面滚动内容的常规内边距，底部再叠加系统安全区或悬浮底栏占用的高度
  /// （紧凑布局下 Scaffold.extendBody 会把它写进 MediaQuery）。
  static EdgeInsets pageFor(BuildContext context) =>
      page.copyWith(bottom: page.bottom + MediaQuery.paddingOf(context).bottom);
}

abstract final class AppRadius {
  static const double extraSmall = 4;
  static const double small = 8;
  static const double card = 12;
  static const double large = 16;
  static const double extraLarge = 28;
  static const double pill = 999;
}

abstract final class AppLayout {
  static const double formMaxWidth = 840;
  static const double detailMaxWidth = 840;
  static const double contentMaxWidth = 840;
  static const double wideContentMaxWidth = 960;
  static const double dashboardMaxWidth = 1200;
  static const double authMaxWidth = 440;
  static const double compactMaxWidth = 560;
  static const double sheetMaxWidth = 640;

  /// 手机窄屏与平板/桌面分界，也用于判断是否采用「地图 + 底部面板」布局。
  static const double compactBreakpoint = 600;

  /// 侧栏由仅图标切换为展开模式的宽度。
  static const double expandedBreakpoint = 840;

  /// 两列表单字段开始并排的宽度。
  static const double twoColumnBreakpoint = 620;

  /// 导入页正文按 detailMaxWidth 居中排布的起始宽度。
  static const double importWideBreakpoint = 880;

  /// 宽屏下按正文最大宽度居中，窄屏留统一页边距。
  static double horizontalFor(double width) => width > importWideBreakpoint
      ? (width - detailMaxWidth) / 2
      : AppSpacing.lg;
}

abstract final class AppTheme {
  static ThemeData build(ColorScheme colorScheme) {
    final base = ThemeData(
      useMaterial3: true,
      colorScheme: colorScheme,
      fontFamily: 'Noto Sans SC',
      fontFamilyFallback: const [
        'Microsoft YaHei UI',
        'Microsoft YaHei',
        'PingFang SC',
        'Noto Sans CJK SC',
      ],
    );
    final textTheme = _buildTextTheme(base.textTheme);

    return base.copyWith(
      scaffoldBackgroundColor: colorScheme.surfaceContainerLowest,
      textTheme: textTheme,
      extensions: [
        AchievementTierColors.of(colorScheme.brightness),
        RankMedalColors.of(colorScheme.brightness),
      ],
      cardTheme: CardThemeData(
        color: colorScheme.surfaceContainerLow,
        surfaceTintColor: Colors.transparent,
        elevation: 0,
        margin: EdgeInsets.zero,
        clipBehavior: Clip.antiAlias,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(AppRadius.card),
        ),
      ),
      appBarTheme: AppBarThemeData(
        backgroundColor: colorScheme.surface,
        surfaceTintColor: Colors.transparent,
        foregroundColor: colorScheme.onSurface,
        centerTitle: false,
        elevation: 0,
        scrolledUnderElevation: 0,
        titleTextStyle: textTheme.titleLarge,
      ),
      navigationRailTheme: NavigationRailThemeData(
        backgroundColor: colorScheme.surfaceContainer,
        elevation: 0,
        indicatorColor: colorScheme.secondaryContainer,
        useIndicator: true,
        selectedIconTheme: IconThemeData(
          color: colorScheme.onSecondaryContainer,
        ),
        unselectedIconTheme: IconThemeData(color: colorScheme.onSurfaceVariant),
        selectedLabelTextStyle: textTheme.labelMedium?.copyWith(
          color: colorScheme.onSurface,
          fontWeight: FontWeight.w700,
        ),
        unselectedLabelTextStyle: textTheme.labelMedium?.copyWith(
          color: colorScheme.onSurfaceVariant,
          fontWeight: FontWeight.w500,
        ),
      ),
      dividerTheme: DividerThemeData(
        color: colorScheme.outlineVariant,
        thickness: 1,
        space: 1,
      ),
      inputDecorationTheme: InputDecorationThemeData(
        filled: true,
        fillColor: colorScheme.surfaceContainerHighest,
        contentPadding: const EdgeInsets.symmetric(
          horizontal: AppSpacing.lg,
          vertical: AppSpacing.md,
        ),
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(AppRadius.extraSmall),
          borderSide: BorderSide.none,
        ),
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(AppRadius.extraSmall),
          borderSide: BorderSide.none,
        ),
        focusedBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(AppRadius.extraSmall),
          borderSide: BorderSide(color: colorScheme.primary, width: 1.5),
        ),
        errorBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(AppRadius.extraSmall),
          borderSide: BorderSide(color: colorScheme.error),
        ),
        focusedErrorBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(AppRadius.extraSmall),
          borderSide: BorderSide(color: colorScheme.error, width: 1.5),
        ),
        disabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(AppRadius.extraSmall),
          borderSide: BorderSide.none,
        ),
      ),
      filledButtonTheme: FilledButtonThemeData(
        style: FilledButton.styleFrom(
          minimumSize: const Size(0, 40),
          padding: const EdgeInsets.symmetric(
            horizontal: AppSpacing.xl,
            vertical: AppSpacing.md,
          ),
          shape: const StadiumBorder(),
          textStyle: textTheme.labelLarge,
        ),
      ),
      outlinedButtonTheme: OutlinedButtonThemeData(
        style: OutlinedButton.styleFrom(
          minimumSize: const Size(0, 40),
          padding: const EdgeInsets.symmetric(
            horizontal: AppSpacing.xl,
            vertical: AppSpacing.md,
          ),
          shape: const StadiumBorder(),
          textStyle: textTheme.labelLarge,
        ),
      ),
      textButtonTheme: TextButtonThemeData(
        style: TextButton.styleFrom(
          minimumSize: const Size(0, 40),
          shape: const StadiumBorder(),
          textStyle: textTheme.labelLarge,
        ),
      ),
      chipTheme: ChipThemeData(
        shape: const StadiumBorder(),
        labelStyle: textTheme.labelMedium,
        padding: const EdgeInsets.symmetric(
          horizontal: AppSpacing.sm,
          vertical: AppSpacing.xs,
        ),
      ),
      searchBarTheme: SearchBarThemeData(
        backgroundColor: WidgetStatePropertyAll(
          colorScheme.surfaceContainerHighest,
        ),
        surfaceTintColor: const WidgetStatePropertyAll(Colors.transparent),
        shadowColor: const WidgetStatePropertyAll(Colors.transparent),
        elevation: const WidgetStatePropertyAll(0),
        side: const WidgetStatePropertyAll(BorderSide.none),
        shape: WidgetStatePropertyAll(
          RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(AppRadius.extraSmall),
          ),
        ),
        textStyle: WidgetStatePropertyAll(textTheme.bodyLarge),
        hintStyle: WidgetStatePropertyAll(
          textTheme.bodyLarge?.copyWith(color: colorScheme.onSurfaceVariant),
        ),
      ),
      tabBarTheme: TabBarThemeData(
        labelColor: colorScheme.primary,
        unselectedLabelColor: colorScheme.onSurfaceVariant,
        indicatorColor: colorScheme.primary,
        dividerColor: colorScheme.outlineVariant,
        labelStyle: textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w600),
        unselectedLabelStyle: textTheme.titleSmall,
      ),
      expansionTileTheme: const ExpansionTileThemeData(
        shape: Border(),
        collapsedShape: Border(),
        tilePadding: EdgeInsets.zero,
        childrenPadding: EdgeInsets.zero,
      ),
      datePickerTheme: DatePickerThemeData(
        backgroundColor: colorScheme.surfaceContainerHigh,
        surfaceTintColor: Colors.transparent,
        elevation: 3,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(AppRadius.extraLarge),
        ),
      ),
      timePickerTheme: TimePickerThemeData(
        backgroundColor: colorScheme.surfaceContainerHigh,
        elevation: 3,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(AppRadius.extraLarge),
        ),
      ),
      popupMenuTheme: PopupMenuThemeData(
        color: colorScheme.surfaceContainer,
        surfaceTintColor: Colors.transparent,
        elevation: 2,
        textStyle: textTheme.bodyLarge,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(AppRadius.extraSmall),
        ),
      ),
      menuTheme: MenuThemeData(
        style: MenuStyle(
          backgroundColor: WidgetStatePropertyAll(colorScheme.surfaceContainer),
          surfaceTintColor: const WidgetStatePropertyAll(Colors.transparent),
          elevation: const WidgetStatePropertyAll(2),
          shape: WidgetStatePropertyAll(
            RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(AppRadius.extraSmall),
            ),
          ),
        ),
      ),
      dropdownMenuTheme: DropdownMenuThemeData(
        menuStyle: MenuStyle(
          backgroundColor: WidgetStatePropertyAll(colorScheme.surfaceContainer),
          surfaceTintColor: const WidgetStatePropertyAll(Colors.transparent),
          elevation: const WidgetStatePropertyAll(2),
          shape: WidgetStatePropertyAll(
            RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(AppRadius.extraSmall),
            ),
          ),
        ),
      ),
      segmentedButtonTheme: SegmentedButtonThemeData(
        style: ButtonStyle(
          shape: const WidgetStatePropertyAll(StadiumBorder()),
          textStyle: WidgetStatePropertyAll(textTheme.labelLarge),
        ),
      ),
      listTileTheme: ListTileThemeData(
        contentPadding: const EdgeInsets.symmetric(
          horizontal: AppSpacing.lg,
          vertical: AppSpacing.xs,
        ),
        titleTextStyle: textTheme.bodyLarge,
        subtitleTextStyle: textTheme.bodyMedium?.copyWith(
          color: colorScheme.onSurfaceVariant,
        ),
      ),
      progressIndicatorTheme: ProgressIndicatorThemeData(
        color: colorScheme.primary,
        linearTrackColor: colorScheme.surfaceContainerHighest,
      ),
      textSelectionTheme: TextSelectionThemeData(
        cursorColor: colorScheme.primary,
        selectionColor: colorScheme.primary.withValues(alpha: 0.30),
        selectionHandleColor: colorScheme.primary,
      ),
      tooltipTheme: TooltipThemeData(
        decoration: BoxDecoration(
          color: colorScheme.inverseSurface,
          borderRadius: BorderRadius.circular(AppRadius.extraSmall),
        ),
        textStyle: textTheme.bodySmall?.copyWith(
          color: colorScheme.onInverseSurface,
        ),
      ),
      dialogTheme: DialogThemeData(
        backgroundColor: colorScheme.surfaceContainerHigh,
        surfaceTintColor: Colors.transparent,
        elevation: 3,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(AppRadius.extraLarge),
        ),
      ),
      bottomSheetTheme: BottomSheetThemeData(
        backgroundColor: colorScheme.surfaceContainerLow,
        surfaceTintColor: Colors.transparent,
        showDragHandle: true,
        constraints: const BoxConstraints(maxWidth: AppLayout.sheetMaxWidth),
        shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(
            top: Radius.circular(AppRadius.extraLarge),
          ),
        ),
      ),
      snackBarTheme: SnackBarThemeData(
        behavior: SnackBarBehavior.floating,
        backgroundColor: colorScheme.inverseSurface,
        contentTextStyle: textTheme.bodyMedium?.copyWith(
          color: colorScheme.onInverseSurface,
        ),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(AppRadius.extraSmall),
        ),
      ),
    );
  }

  static TextTheme _buildTextTheme(TextTheme base) {
    return base.copyWith(
      headlineMedium: base.headlineMedium?.copyWith(
        fontSize: 28,
        height: 36 / 28,
        fontWeight: FontWeight.w700,
        letterSpacing: 0,
      ),
      headlineSmall: base.headlineSmall?.copyWith(
        fontSize: 24,
        height: 32 / 24,
        fontWeight: FontWeight.w700,
        letterSpacing: 0,
      ),
      titleLarge: base.titleLarge?.copyWith(
        fontSize: 20,
        height: 28 / 20,
        fontWeight: FontWeight.w700,
        letterSpacing: 0,
      ),
      titleMedium: base.titleMedium?.copyWith(
        fontSize: 16,
        height: 24 / 16,
        fontWeight: FontWeight.w700,
        letterSpacing: 0,
      ),
      titleSmall: base.titleSmall?.copyWith(
        fontSize: 14,
        height: 20 / 14,
        fontWeight: FontWeight.w600,
        letterSpacing: 0,
      ),
      bodyLarge: base.bodyLarge?.copyWith(
        fontSize: 16,
        height: 24 / 16,
        fontWeight: FontWeight.w400,
        letterSpacing: 0,
      ),
      bodyMedium: base.bodyMedium?.copyWith(
        fontSize: 14,
        height: 20 / 14,
        fontWeight: FontWeight.w400,
        letterSpacing: 0,
      ),
      bodySmall: base.bodySmall?.copyWith(
        fontSize: 12,
        height: 18 / 12,
        fontWeight: FontWeight.w400,
        letterSpacing: 0,
      ),
      labelLarge: base.labelLarge?.copyWith(
        fontSize: 14,
        height: 20 / 14,
        fontWeight: FontWeight.w600,
        letterSpacing: 0,
      ),
      labelMedium: base.labelMedium?.copyWith(
        fontSize: 12,
        height: 16 / 12,
        fontWeight: FontWeight.w600,
        letterSpacing: 0,
      ),
      labelSmall: base.labelSmall?.copyWith(
        fontSize: 11,
        height: 16 / 11,
        fontWeight: FontWeight.w500,
        letterSpacing: 0,
      ),
    );
  }
}

/// 成就经验七档的色阶，按 Material 3 的「自定义色彩角色」（custom color roles）
/// 挂在主题上，而不是散在各个界面里的硬编码颜色。
///
/// 七档对应「不霁何虹」要求集齐的七种初始经验值（10/15/20/25/30/40/50），色相
/// 沿用设置页里那七种有名字的主题色：石榴、珊瑚、金黄、松绿、翡翠、湖蓝、紫罗兰。
/// 每一档都取 M3 的容器角色对 —— 浅色主题用 primaryContainer / onPrimaryContainer
/// （tone 90 底色配 tone 10 文字），深色主题是同一对角色在深色下的取值（tone 30
/// 底色配 tone 90 文字）。对比度跟着主题走，也不必在明暗两套里各挑一个「看着好看」
/// 的十六进制值。
///
/// 胶囊很小，又是贴在解锁后已经很柔和的卡片上，所以取容器角色而不是 primary：
/// primary 在浅色主题里是 tone 40 的饱和色块，七个并排像一排贴纸，和周围的淡色
/// 卡片落差太大；容器角色的底色与卡片落在同一档明度（浅色同为高明度、深色同为
/// 低明度），色相仍然是七档区分的信息，重量却退回到背景层。
@immutable
class AchievementTierColors extends ThemeExtension<AchievementTierColors> {
  const AchievementTierColors({required this.filled, required this.onFilled})
    : assert(filled.length == onFilled.length);

  /// 七档的底色，索引就是档位（0 = 10 XP，6 = 50 XP）。
  final List<Color> filled;

  /// 与底色成对的文字色，即 M3 的 on-color。
  final List<Color> onFilled;

  /// 七个色相，顺序就是经验值从低到高；取的是设置页里的七种主题色。
  static const List<Color> tierSeeds = [
    Color(0xFFC62828), // 石榴
    Color(0xFFE64A19), // 珊瑚
    Color(0xFFF9A825), // 金黄
    Color(0xFF2E7D32), // 松绿
    Color(0xFF00897B), // 翡翠
    Color(0xFF1565C0), // 湖蓝
    Color(0xFF7B1FA2), // 紫罗兰
  ];

  static final Map<Brightness, AchievementTierColors> _cache = {};

  /// 按主题明暗生成七对 M3 容器角色；结果缓存，主题重建时不必反复跑算法。
  factory AchievementTierColors.of(Brightness brightness) {
    final cached = _cache[brightness];
    if (cached != null) return cached;
    final filled = <Color>[];
    final onFilled = <Color>[];
    for (final seed in tierSeeds) {
      final scheme = ColorScheme.fromSeed(
        seedColor: seed,
        brightness: brightness,
      );
      filled.add(scheme.primaryContainer);
      onFilled.add(scheme.onPrimaryContainer);
    }
    return _cache[brightness] = AchievementTierColors(
      filled: filled,
      onFilled: onFilled,
    );
  }

  /// 第 [tier] 档的（底色, 文字色）。
  (Color, Color) at(int tier) => (filled[tier], onFilled[tier]);

  @override
  AchievementTierColors copyWith({List<Color>? filled, List<Color>? onFilled}) {
    return AchievementTierColors(
      filled: filled ?? this.filled,
      onFilled: onFilled ?? this.onFilled,
    );
  }

  @override
  AchievementTierColors lerp(AchievementTierColors? other, double t) {
    if (other == null) return this;
    return AchievementTierColors(
      filled: [
        for (var index = 0; index < filled.length; index++)
          Color.lerp(filled[index], other.filled[index], t)!,
      ],
      onFilled: [
        for (var index = 0; index < onFilled.length; index++)
          Color.lerp(onFilled[index], other.onFilled[index], t)!,
      ],
    );
  }
}

/// 满分专用的 M3 强调色。
///
/// 卡片的解锁底色是 tertiaryContainer，满分圈如果也用 tertiary 会撞色；
/// 这里改用七档色阶里的「金黄」作种子重新跑一次 M3 配色，取它的 primary /
/// onPrimary：既保持 Material 3 的明暗与对比度保证，又和金/铜的「满分级」语义一致。
class FullMarkColors {
  const FullMarkColors._();

  static final Map<Brightness, (Color color, Color onColor)> _cache = {};

  static (Color color, Color onColor) of(Brightness brightness) {
    return _cache.putIfAbsent(brightness, () {
      final scheme = ColorScheme.fromSeed(
        seedColor: AchievementTierColors.tierSeeds[2],
        brightness: brightness,
      );
      return (scheme.primary, scheme.onPrimary);
    });
  }
}

/// 排行榜前三名的金银铜色阶，按明暗主题各一套。
///
/// 与 [AchievementTierColors] 一样作为主题扩展挂载，避免在各页面里散落
/// 明暗两套十六进制值。
@immutable
class RankMedalColors extends ThemeExtension<RankMedalColors> {
  const RankMedalColors({
    required this.filled,
    required this.onFilled,
    required this.ring,
  });

  /// 名次徽章底色，索引 0 为第 1 名。
  final List<Color> filled;

  /// 与底色成对的文字/图标色。
  final List<Color> onFilled;

  /// 名次环颜色。
  final List<Color> ring;

  static const _dark = RankMedalColors(
    filled: [Color(0xFF5B4712), Color(0xFF45484C), Color(0xFF563727)],
    onFilled: [Color(0xFFFFE08A), Color(0xFFE3E5E8), Color(0xFFF6C0A0)],
    ring: [Color(0xFFB89232), Color(0xFF8D939A), Color(0xFFB77A56)],
  );

  static const _light = RankMedalColors(
    filled: [Color(0xFFFFE8A3), Color(0xFFE4E7EB), Color(0xFFF4D0BB)],
    onFilled: [Color(0xFF4C3900), Color(0xFF30343A), Color(0xFF4E2C1B)],
    ring: [Color(0xFFC49A24), Color(0xFF9298A0), Color(0xFFB97954)],
  );

  factory RankMedalColors.of(Brightness brightness) =>
      brightness == Brightness.dark ? _dark : _light;

  @override
  RankMedalColors copyWith({
    List<Color>? filled,
    List<Color>? onFilled,
    List<Color>? ring,
  }) => RankMedalColors(
    filled: filled ?? this.filled,
    onFilled: onFilled ?? this.onFilled,
    ring: ring ?? this.ring,
  );

  @override
  RankMedalColors lerp(RankMedalColors? other, double t) {
    if (other == null) return this;
    List<Color> mix(List<Color> a, List<Color> b) => [
      for (var index = 0; index < a.length; index++)
        Color.lerp(a[index], b[index], t)!,
    ];
    return RankMedalColors(
      filled: mix(filled, other.filled),
      onFilled: mix(onFilled, other.onFilled),
      ring: mix(ring, other.ring),
    );
  }
}
