import 'package:material_ui/material_ui.dart';

import '../../api/models.dart';
import '../strings.dart';
import '../theme.dart';

/// Replaces the first `%s` of a localized template.
String fmt(BuildContext c, String key, Object arg) =>
    S.of(c, key).replaceFirst('%s', '$arg');

const _memberColors = <Color>[
  Color(0xff3d6bf0),
  Color(0xffd9791c),
  Color(0xff178a6a),
  Color(0xffb5479b),
  Color(0xff7a55d6),
  Color(0xffc2410c),
  Color(0xff0e8aa8),
  Color(0xff8a8a1f),
];

/// A stable color per member, by position in the group's member list.
Color memberColor(Group group, String name) {
  final index = group.members.indexWhere((m) => m.name == name);
  if (index >= 0) return _memberColors[index % _memberColors.length];
  return _memberColors[name.hashCode.abs() % _memberColors.length];
}

String phaseLabel(BuildContext c, String phase) => switch (phase) {
  'discuss' => S.of(c, 'grpPhaseDiscuss'),
  'awaiting_approval' => S.of(c, 'grpPhaseAwaiting'),
  'execute' => S.of(c, 'grpPhaseExecute'),
  'review' => S.of(c, 'grpPhaseReview'),
  'idle' || 'done' => S.of(c, 'grpPhaseIdle'),
  'paused' => S.of(c, 'grpPhasePaused'),
  _ => phase,
};

String stateLabel(BuildContext c, String state) => switch (state) {
  'queued' => S.of(c, 'grpStateQueued'),
  'running' => S.of(c, 'grpStateRunning'),
  'approval' => S.of(c, 'grpStateApproval'),
  'failed' => S.of(c, 'grpStateFailed'),
  _ => S.of(c, 'grpStateIdle'),
};

Color stateColor(String state) => switch (state) {
  'running' => RymeshTheme.success,
  'queued' => const Color(0xff8a8f98),
  'approval' => RymeshTheme.warning,
  'failed' => const Color(0xffd64545),
  _ => const Color(0xffb8bcc4),
};

/// Agent avatar with a per-member colored ring and a state dot.
class MemberAvatar extends StatelessWidget {
  const MemberAvatar({
    super.key,
    required this.member,
    required this.color,
    this.size = 40,
    this.showState = true,
  });
  final GroupMember member;
  final Color color;
  final double size;
  final bool showState;

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: size + 6,
      height: size + 6,
      child: Stack(
        alignment: Alignment.center,
        children: [
          Container(
            padding: const EdgeInsets.all(1.5),
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              border: Border.all(color: color, width: 1.5),
            ),
            child: RymeshTheme.agentGlyph(context, member.agent, size: size),
          ),
          if (showState && member.state != 'idle')
            Positioned(
              right: 0,
              bottom: 0,
              child: Container(
                key: Key('member-state-${member.name}'),
                width: 11,
                height: 11,
                decoration: BoxDecoration(
                  color: stateColor(member.state),
                  shape: BoxShape.circle,
                  border: Border.all(
                    color: Theme.of(context).colorScheme.surface,
                    width: 1.5,
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

/// The one-line status under the group title: text and color.
class GroupStatus {
  const GroupStatus(this.text, this.color);
  final String text;
  final Color color;
}

GroupStatus groupStatus(BuildContext c, Group g) {
  final grey = Theme.of(c).colorScheme.onSurfaceVariant;
  const green = RymeshTheme.success;
  const orange = RymeshTheme.warning;
  String round(String key) => g.round > 0
      ? S.of(c, 'grpStatusRound').replaceFirst('%s', '${g.round}') +
            S.of(c, key)
      : S.of(c, key);
  var text = switch (g.phase) {
    'discuss' => round('grpStatusDiscuss'),
    'awaiting_approval' => S.of(c, 'grpStatusAwaiting'),
    'execute' =>
      g.progress.total > 0
          ? '${S.of(c, 'grpStatusExecute')} ${g.progress.done}/${g.progress.total}'
          : S.of(c, 'grpStatusExecute'),
    'review' => S.of(c, 'grpStatusReview'),
    'paused' => S.of(c, 'grpStatusPaused'),
    _ => S.of(c, 'grpStatusIdle'),
  };
  var color = switch (g.phase) {
    'awaiting_approval' || 'paused' => orange,
    'discuss' || 'execute' || 'review' => green,
    _ => grey,
  };
  if (g.needsYou && g.phase != 'idle') color = orange;
  if (g.pendingBranches.isNotEmpty) {
    text += fmt(c, 'grpStatusPending', g.pendingBranches.length);
  }
  return GroupStatus(text, color);
}

/// Small overlapping member avatars (at most [max], then "+n"); a green dot
/// marks a member that is working. The whole stack is one tap target.
class MemberAvatarStack extends StatelessWidget {
  const MemberAvatarStack({
    super.key,
    required this.group,
    this.onTap,
    this.max = 4,
    this.padding = const EdgeInsets.all(4),
  });
  final Group group;
  final VoidCallback? onTap;
  final int max;
  final EdgeInsetsGeometry padding;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    const size = 22.0;
    const step = 16.0;
    final shown = group.members.take(max).toList();
    final more = group.members.length - shown.length;
    final width = shown.isEmpty
        ? 0.0
        : (shown.length - 1) * step + size + 6 + (more > 0 ? 26 : 0);
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(16),
      child: Padding(
        padding: padding,
        child: SizedBox(
          width: width,
          height: size + 6,
          child: Stack(
            clipBehavior: Clip.none,
            children: [
              for (var i = 0; i < shown.length; i++)
                Positioned(
                  left: i * step,
                  child: Stack(
                    clipBehavior: Clip.none,
                    children: [
                      MemberAvatar(
                        member: shown[i],
                        color: memberColor(group, shown[i].name),
                        size: size,
                        showState: false,
                      ),
                      if (shown[i].busy)
                        Positioned(
                          right: 0,
                          bottom: 0,
                          child: Container(
                            key: Key('stack-working-${shown[i].name}'),
                            width: 9,
                            height: 9,
                            decoration: BoxDecoration(
                              color: RymeshTheme.success,
                              shape: BoxShape.circle,
                              border: Border.all(
                                color: colors.surface,
                                width: 1.5,
                              ),
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
              if (more > 0)
                Positioned(
                  left: shown.length * step + 4,
                  top: 0,
                  bottom: 0,
                  child: Center(
                    child: Text(
                      '+$more',
                      key: const Key('stack-more'),
                      style: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                        color: colors.onSurfaceVariant,
                      ),
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

/// One row of the "Groups" section on the home screen.
class GroupRow extends StatelessWidget {
  const GroupRow({super.key, required this.group, required this.onTap});
  final Group group;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final shown = group.members.take(3).toList();
    return InkWell(
      onTap: onTap,
      child: ConstrainedBox(
        constraints: const BoxConstraints(minHeight: 72),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
          child: Row(
            children: [
              SizedBox(
                width: 56,
                height: 44,
                child: Stack(
                  children: [
                    for (var i = 0; i < shown.length; i++)
                      Positioned(
                        left: i * 12.0,
                        top: 4 + i * 2.0,
                        child: MemberAvatar(
                          member: shown[i],
                          color: memberColor(group, shown[i].name),
                          size: 26,
                          showState: false,
                        ),
                      ),
                  ],
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      group.title.isEmpty
                          ? S.of(context, 'grpSection')
                          : group.title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: Theme.of(context).textTheme.titleMedium
                          ?.copyWith(fontSize: 17, fontWeight: FontWeight.w600),
                    ),
                    const SizedBox(height: 3),
                    Text(
                      '${phaseLabel(context, group.phase)} · ${group.members.map((m) => m.name).join(', ')}',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 14,
                        color: colors.onSurfaceVariant,
                      ),
                    ),
                  ],
                ),
              ),
              if (group.needsYou)
                Container(
                  key: Key('group-needs-you-${group.id}'),
                  margin: const EdgeInsets.only(left: 8),
                  padding: const EdgeInsets.symmetric(
                    horizontal: 8,
                    vertical: 3,
                  ),
                  decoration: BoxDecoration(
                    color: RymeshTheme.warning,
                    borderRadius: BorderRadius.circular(100),
                  ),
                  child: Text(
                    S.of(context, 'grpNeedsYou'),
                    style: const TextStyle(
                      color: Colors.white,
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                )
              else if (group.unread > 0)
                Container(
                  key: Key('group-unread-${group.id}'),
                  margin: const EdgeInsets.only(left: 8),
                  padding: const EdgeInsets.symmetric(
                    horizontal: 7,
                    vertical: 2,
                  ),
                  decoration: BoxDecoration(
                    color: colors.primary,
                    borderRadius: BorderRadius.circular(100),
                  ),
                  child: Text(
                    '${group.unread}',
                    style: TextStyle(
                      color: colors.onPrimary,
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}
