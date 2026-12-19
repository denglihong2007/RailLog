import 'package:material_ui/material_ui.dart';
import 'package:raillog/src/widgets/app_card.dart';
import 'package:raillog/src/widgets/cached_avatar.dart';
import 'package:raillog/src/widgets/floating_top_bar.dart';
import 'package:raillog/src/widgets/user_level_badge.dart';

/// 查看他人行程或主页时，悬浮在顶栏右侧的主人信息卡片。
class FloatingOwnerChip extends StatelessWidget {
  const FloatingOwnerChip({
    super.key,
    required this.name,
    this.avatarUrl,
    this.bio,
    required this.achievementExperience,
    this.onTap,
  });

  final String name;
  final String? avatarUrl;
  final String? bio;
  final int achievementExperience;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final bioText = bio?.trim() ?? '';
    final displayBio = bioText.isEmpty ? '这个人很懒，还没有个人简介~' : bioText;
    final tooltip = onTap != null
        ? (bioText.isEmpty ? '查看主页' : '$bioText\n点击查看主页')
        : (bioText.isEmpty ? name : bioText);
    return Material(
      color: theme.scaffoldBackgroundColor,
      elevation: 6,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.all(Radius.circular(12)),
      ),
      clipBehavior: Clip.antiAlias,
      child: Tooltip(
        message: tooltip,
        child: InkWell(
          onTap: onTap,
          child: SizedBox(
            height: kFloatingTopBarHeight,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 10),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  _OwnerAvatar(name: name, avatarUrl: avatarUrl, size: 26),
                  const SizedBox(width: 6),
                  Flexible(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Flexible(
                              child: Text(
                                name,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: theme.textTheme.labelLarge?.copyWith(
                                  color: colors.onSurface,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                            ),
                            const SizedBox(width: 4),
                            UserLevelBadge(
                              experience: achievementExperience,
                              width: 22,
                            ),
                          ],
                        ),
                        const SizedBox(height: 1),
                        Text(
                          displayBio,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.labelSmall?.copyWith(
                            color: colors.onSurfaceVariant,
                            fontSize: 11,
                            height: 1.2,
                          ),
                        ),
                      ],
                    ),
                  ),
                  if (onTap != null) ...[
                    const SizedBox(width: 2),
                    Icon(
                      Icons.chevron_right,
                      size: 18,
                      color: colors.onSurfaceVariant,
                    ),
                  ],
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// 查看他人行程或主页时，信息区顶部的主人信息横幅。
class PublicOwnerBanner extends StatelessWidget {
  const PublicOwnerBanner({
    super.key,
    required this.name,
    this.avatarUrl,
    this.bio,
    required this.achievementExperience,
    this.onTap,
  });

  final String name;
  final String? avatarUrl;
  final String? bio;
  final int achievementExperience;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final normalizedBio = bio?.trim() ?? '';
    final displayBio = normalizedBio.isEmpty ? '这个人很懒，还没有个人简介~' : normalizedBio;
    final colors = Theme.of(context).colorScheme;
    final content = Padding(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      child: Row(
        children: [
          _OwnerAvatar(name: name, avatarUrl: avatarUrl, size: 48),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Flexible(
                      child: Text(
                        name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: Theme.of(context).textTheme.titleMedium,
                      ),
                    ),
                    const SizedBox(width: 6),
                    UserLevelBadge(experience: achievementExperience),
                  ],
                ),
                const SizedBox(height: 3),
                Text(
                  displayBio,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: Theme.of(context).textTheme.bodySmall
                      ?.copyWith(color: colors.onSurfaceVariant),
                ),
              ],
            ),
          ),
          if (onTap != null) ...[
            const SizedBox(width: 8),
            Icon(Icons.chevron_right, color: colors.onSurfaceVariant),
          ],
        ],
      ),
    );
    return AppCard.outlined(
      color: colors.surface,
      padding: EdgeInsets.zero,
      onTap: onTap,
      child: content,
    );
  }
}

class _OwnerAvatar extends StatelessWidget {
  const _OwnerAvatar({
    required this.name,
    required this.avatarUrl,
    required this.size,
  });

  final String name;
  final String? avatarUrl;
  final double size;

  @override
  Widget build(BuildContext context) =>
      CachedAvatar(name: name, imageUrl: avatarUrl, size: size);
}
