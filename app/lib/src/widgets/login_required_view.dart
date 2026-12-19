import 'package:material_ui/material_ui.dart';
import 'package:raillog/src/pages/auth_page.dart';
import 'package:raillog/src/services/session_service.dart';
import 'package:raillog/src/widgets/app_status_view.dart';
import 'package:raillog/src/widgets/motion/m3_motion.dart';

class LoginRequiredView extends StatelessWidget {
  const LoginRequiredView({
    super.key,
    required this.message,
    required this.icon,
    this.onSignedIn,
  });

  final String message;
  final IconData icon;
  final VoidCallback? onSignedIn;

  Future<void> _openLogin(BuildContext context) async {
    await Navigator.of(
      context,
    ).push(m3PageRoute(builder: (_) => const AuthPage()));
    if (!context.mounted || !SessionService.instance.isSignedIn) return;
    onSignedIn?.call();
  }

  @override
  Widget build(BuildContext context) => AppStatusView(
    icon: icon,
    message: message,
    actionLabel: '登录',
    onAction: () => _openLogin(context),
  );
}
