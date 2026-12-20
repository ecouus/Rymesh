import 'package:material_ui/material_ui.dart';

import '../strings.dart';

/// Connection state of the node shown in the UI.
enum NodeLink { connecting, online, offline }

/// How long the first contact may take before the node is shown as offline.
/// Remote nodes go through the hub (SSH / private network), so be generous.
const Duration kNodeLinkTimeout = Duration(seconds: 10);

/// Fixed-size slot: spinner while connecting, green dot online, red dot offline.
class LinkIndicator extends StatelessWidget {
  const LinkIndicator({
    super.key,
    required this.link,
    this.size = 12,
    this.spinnerColor,
  });
  final NodeLink link;
  final double size;

  /// Spinner colour; defaults to the theme's muted foreground.
  final Color? spinnerColor;

  @override
  Widget build(BuildContext context) {
    final label = S.of(context, switch (link) {
      NodeLink.connecting => 'connecting',
      NodeLink.online => 'online',
      NodeLink.offline => 'offline',
    });
    return Semantics(
      label: label,
      child: Tooltip(
        message: label,
        child: SizedBox(
          width: size,
          height: size,
          child: AnimatedSwitcher(
            duration: const Duration(milliseconds: 220),
            child: switch (link) {
              NodeLink.connecting => SizedBox(
                key: const Key('link-connecting'),
                width: size - 2,
                height: size - 2,
                child: Padding(
                  padding: const EdgeInsets.all(1),
                  child: CircularProgressIndicator(
                    strokeWidth: 1.5,
                    color:
                        spinnerColor ??
                        Theme.of(context).colorScheme.onSurfaceVariant,
                  ),
                ),
              ),
              NodeLink.online => _dot(
                const Key('link-online'),
                const Color(0xFF34D399),
                glow: true,
              ),
              NodeLink.offline => _dot(
                const Key('link-offline'),
                const Color(0xFFEF4444),
              ),
            },
          ),
        ),
      ),
    );
  }

  Widget _dot(Key key, Color color, {bool glow = false}) => Center(
    key: key,
    child: Container(
      width: size - 4,
      height: size - 4,
      decoration: BoxDecoration(
        color: color,
        shape: BoxShape.circle,
        boxShadow: glow
            ? [BoxShadow(color: color.withValues(alpha: 0.7), blurRadius: 5)]
            : null,
      ),
    ),
  );
}
