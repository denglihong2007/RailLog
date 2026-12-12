import 'package:material_ui/material_ui.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:raillog/src/models/financial_contributor.dart';
import 'package:raillog/src/services/api_client.dart';
import 'package:raillog/src/services/contributor_service.dart';
import 'package:raillog/src/services/update_service.dart';
import 'package:raillog/src/widgets/app_card.dart';
import 'package:raillog/src/widgets/cached_avatar.dart';
import 'package:raillog/src/widgets/leaderboard_row.dart';
import 'package:raillog/src/widgets/motion/m3_motion.dart';
import 'package:raillog/src/widgets/update_prompt.dart';
import 'package:url_launcher/url_launcher.dart';

class AboutPage extends StatefulWidget {
  const AboutPage({super.key});

  @override
  State<AboutPage> createState() => _AboutPageState();
}

class _AboutPageState extends State<AboutPage> {
  late final Future<PackageInfo> _packageInfo = PackageInfo.fromPlatform();
  late final Future<List<FinancialContributor>> _contributors =
      ContributorService.fetch();
  bool _checkingUpdate = false;
  String _updateSubtitle = '从 RailLog 云服务检查最新版本';

  Future<void> _checkForUpdate() async {
    if (_checkingUpdate) return;
    setState(() {
      _checkingUpdate = true;
      _updateSubtitle = '正在检查';
    });
    try {
      final result = await UpdateService.check();
      if (!mounted) return;
      setState(() {
        _updateSubtitle = result.hasUpdate
            ? '发现新版本 ${result.latest.version}'
            : '已是最新版本 ${result.currentVersion}';
      });
      if (result.hasUpdate) {
        await showUpdatePrompt(context, result);
      } else if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(const SnackBar(content: Text('当前已是最新版本')));
      }
    } on UpdateException catch (error) {
      if (mounted) {
        setState(() => _updateSubtitle = error.message);
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text(error.message)));
      }
    } finally {
      if (mounted) setState(() => _checkingUpdate = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return Scaffold(
      backgroundColor: colors.surfaceContainerLowest,
      appBar: AppBar(title: const Text('关于')),
      body: ListView(
        padding: EdgeInsets.zero,
        children: [
          ColoredBox(
            color: colors.primaryContainer,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 24),
              child: Center(
                child: ConstrainedBox(
                  constraints: const BoxConstraints(
                    maxWidth: AppLayout.contentMaxWidth,
                  ),
                  child: Row(
                    children: [
                      Material(
                        color: Colors.white,
                        borderRadius: BorderRadius.circular(AppRadius.small),
                        clipBehavior: Clip.antiAlias,
                        child: Padding(
                          padding: const EdgeInsets.all(8),
                          child: Image.asset(
                            'assets/icon/icon.png',
                            width: 64,
                            height: 64,
                          ),
                        ),
                      ),
                      const SizedBox(width: 20),
                      Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            '轨记',
                            style: Theme.of(context).textTheme.headlineSmall
                                ?.copyWith(color: colors.onPrimaryContainer),
                          ),
                          const SizedBox(height: 2),
                          Text(
                            'RailLog',
                            style: Theme.of(context).textTheme.titleMedium
                                ?.copyWith(color: colors.onPrimaryContainer),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
          Padding(
            padding: AppSpacing.page,
            child: Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(
                  maxWidth: AppLayout.contentMaxWidth,
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    FutureBuilder<PackageInfo>(
                      future: _packageInfo,
                      builder: (context, snapshot) {
                        final package = snapshot.data;
                        final version = package == null
                            ? '读取中'
                            : '${package.version}+${package.buildNumber}';
                        return _AboutSection(
                          title: '软件信息',
                          children: [
                            _InfoTile(
                              icon: Icons.info_outline,
                              title: '软件版本',
                              subtitle: version,
                            ),
                            ListTile(
                              leading: const Icon(Icons.system_update_outlined),
                              title: const Text('检查更新'),
                              subtitle: Text(_updateSubtitle),
                              trailing: _checkingUpdate
                                  ? const SizedBox.square(
                                      dimension: 20,
                                      child: CircularProgressIndicator(
                                        strokeWidth: 2,
                                      ),
                                    )
                                  : const Icon(Icons.chevron_right),
                              onTap: _checkingUpdate ? null : _checkForUpdate,
                            ),
                            const _InfoTile(
                              icon: Icons.fingerprint,
                              title: '应用标识',
                              subtitle: 'com.deliho.raillog',
                            ),
                            const _InfoTile(
                              icon: Icons.balance_outlined,
                              title: '开源许可',
                              subtitle: 'GNU General Public License v3.0',
                            ),
                          ],
                        );
                      },
                    ),
                    const SizedBox(height: 24),
                    _AboutSection(
                      title: '使用的 API',
                      children: [
                        _LinkTile(
                          icon: Icons.train_outlined,
                          title: '中国铁路 12306',
                          subtitle: '车站、车次、时刻、余票与票价',
                          url: 'https://www.12306.cn/',
                        ),
                        _LinkTile(
                          icon: Icons.route_outlined,
                          title: '数智枫都 API',
                          subtitle: '担当企业与里程数据',
                          url: 'https://api.xfkenzify.com:3443/',
                        ),
                        _LinkTile(
                          icon: Icons.travel_explore_outlined,
                          title: 'RailGo API',
                          subtitle: '综合信息查询',
                          url: 'https://api.railgo.dev/',
                        ),
                        _LinkTile(
                          icon: Icons.cloud_outlined,
                          title: 'RailLog 云服务',
                          subtitle: ApiClient.baseUrl,
                          url: ApiClient.baseUrl,
                        ),
                      ],
                    ),
                    const SizedBox(height: 24),
                    const _AboutSection(
                      title: '项目链接',
                      children: [
                        _LinkTile(
                          icon: Icons.code,
                          title: '开源地址',
                          subtitle: 'denglihong2007/RailLog',
                          url: 'https://github.com/denglihong2007/RailLog',
                        ),
                        _LinkTile(
                          icon: Icons.language,
                          title: '官方网站',
                          subtitle: 'www.raillog.top',
                          url: 'https://www.raillog.top/',
                        ),
                        _LinkTile(
                          icon: Icons.person_outline,
                          title: '开发者',
                          subtitle: 'denglihong2007',
                          url: 'https://github.com/denglihong2007',
                        ),
                      ],
                    ),
                    const SizedBox(height: 24),
                    _AboutSection(
                      title: '鸣谢',
                      children: [
                        FutureBuilder<List<FinancialContributor>>(
                          future: _contributors,
                          builder: (context, snapshot) {
                            final subtitle = snapshot.hasData
                                ? '感谢 ${snapshot.data!.length} 位赞助者的支持'
                                : snapshot.hasError
                                ? '暂时无法读取赞助者名单'
                                : '正在读取赞助者名单';
                            return _InfoTile(
                              icon: Icons.money_outlined,
                              title: '资金赞助者',
                              subtitle: subtitle,
                              onTap: () => Navigator.of(context).push<void>(
                                m3PageRoute(
                                  builder: (_) =>
                                      const _FinancialSponsorsPage(),
                                ),
                              ),
                            );
                          },
                        ),
                        const _InfoTile(
                          icon: Icons.emoji_events_outlined,
                          title: '西行寺启动子',
                          subtitle: '提供部分成就、计算经验梯度',
                        ),
                        const _InfoTile(
                          icon: Icons.data_object_outlined,
                          title: '枫糖 wangxiaole',
                          subtitle: '收集相关数据',
                        ),
                        const _InfoTile(
                          icon: Icons.texture_outlined,
                          title: '杰瑞瞎搞（Bilibili）',
                          subtitle: '提供车票底纹、字体',
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _AboutSection extends StatelessWidget {
  const _AboutSection({required this.title, required this.children});

  final String title;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    return AppCard.filled(
      title: title,
      padding: EdgeInsets.zero,
      child: Column(
        children: [
          for (var index = 0; index < children.length; index++) ...[
            children[index],
            if (index != children.length - 1)
              const Divider(height: 1, indent: 56),
          ],
        ],
      ),
    );
  }
}

class _InfoTile extends StatelessWidget {
  const _InfoTile({
    required this.icon,
    required this.title,
    required this.subtitle,
    this.onTap,
  });

  final IconData icon;
  final String title;
  final String subtitle;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    return ListTile(
      leading: Icon(icon),
      title: Text(title),
      subtitle: Text(subtitle),
      trailing: onTap == null ? null : const Icon(Icons.chevron_right),
      onTap: onTap,
    );
  }
}

class _FinancialSponsorsPage extends StatefulWidget {
  const _FinancialSponsorsPage();

  @override
  State<_FinancialSponsorsPage> createState() => _FinancialSponsorsPageState();
}

class _FinancialSponsorsPageState extends State<_FinancialSponsorsPage> {
  late Future<List<FinancialContributor>> _future = ContributorService.fetch();

  void _reload() {
    setState(() => _future = ContributorService.fetch(forceRefresh: true));
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('资金赞助者')),
      body: SafeArea(
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(
              maxWidth: AppLayout.contentMaxWidth,
            ),
            child: FutureBuilder<List<FinancialContributor>>(
              future: _future,
              builder: (context, snapshot) {
                if (snapshot.connectionState != ConnectionState.done) {
                  return const Center(child: CircularProgressIndicator());
                }
                if (snapshot.hasError) {
                  return _SponsorLoadError(onRetry: _reload);
                }
                final sponsors =
                    snapshot.data ?? const <FinancialContributor>[];
                if (sponsors.isEmpty) {
                  return const Center(child: Text('暂无赞助者'));
                }
                return ListView(
                  padding: AppSpacing.page,
                  children: _buildRows(sponsors),
                );
              },
            ),
          ),
        ),
      ),
    );
  }

  List<Widget> _buildRows(List<FinancialContributor> sponsors) {
    final rows = <Widget>[];
    var rank = 0;
    double? previousAmount;
    for (var index = 0; index < sponsors.length; index++) {
      final sponsor = sponsors[index];
      if (sponsor.amount != previousAmount) {
        rank = index + 1;
        previousAmount = sponsor.amount;
      }
      if (index > 0) rows.add(const SizedBox(height: 8));
      rows.add(_SponsorRow(rank: rank, sponsor: sponsor));
    }
    return rows;
  }
}

class _SponsorRow extends StatelessWidget {
  const _SponsorRow({required this.rank, required this.sponsor});

  final int rank;
  final FinancialContributor sponsor;

  @override
  Widget build(BuildContext context) {
    final since = sponsor.since;
    final userId = sponsor.userId;
    return LeaderboardRow(
      rank: rank,
      avatar: CachedAvatar(
        name: sponsor.name,
        imageUrl: sponsor.avatarUrl,
        size: 40,
      ),
      title: sponsor.name,
      subtitle: since == null ? null : '自 $since 起支持',
      value: '¥${sponsor.amount.toStringAsFixed(2)}',
      onTap: userId == null
          ? null
          : () => Navigator.of(
              context,
            ).pushNamed('/users/${Uri.encodeComponent(userId)}'),
    );
  }
}

class _SponsorLoadError extends StatelessWidget {
  const _SponsorLoadError({required this.onRetry});

  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Center(
      child: Padding(
        padding: AppSpacing.page,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text('无法读取赞助者名单', style: theme.textTheme.titleMedium),
            const SizedBox(height: 8),
            Text(
              '请检查网络连接后重试',
              style: theme.textTheme.bodyMedium?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
            const SizedBox(height: 16),
            FilledButton.tonal(onPressed: onRetry, child: const Text('重试')),
          ],
        ),
      ),
    );
  }
}

class _LinkTile extends StatelessWidget {
  const _LinkTile({
    required this.icon,
    required this.title,
    required this.subtitle,
    required this.url,
  });

  final IconData icon;
  final String title;
  final String subtitle;
  final String url;

  @override
  Widget build(BuildContext context) {
    return ListTile(
      leading: Icon(icon),
      title: Text(title),
      subtitle: Text(subtitle, maxLines: 2, overflow: TextOverflow.ellipsis),
      trailing: const Icon(Icons.open_in_new, size: 20),
      onTap: () => _openExternalLink(context, url),
    );
  }
}

Future<void> _openExternalLink(BuildContext context, String value) async {
  final uri = Uri.tryParse(value);
  final opened =
      uri != null && await launchUrl(uri, mode: LaunchMode.externalApplication);
  if (!opened && context.mounted) {
    ScaffoldMessenger.of(
      context,
    ).showSnackBar(const SnackBar(content: Text('无法打开链接')));
  }
}
