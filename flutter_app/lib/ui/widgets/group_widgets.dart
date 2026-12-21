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
  'done' => S.of(c, 'grpPhaseDone'),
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

/// Discuss / approve / execute / review / done, with the current phase lit.
class PhaseBar extends StatelessWidget {
  const PhaseBar({super.key, required this.phase});
  final String phase;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final paused = phase == 'paused';
    final current = groupPhases.indexOf(phase);
    return Padding(
      key: const Key('group-phase-bar'),
      padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
      child: Row(
        children: [
          for (var i = 0; i < groupPhases.length; i++) ...[
            if (i > 0)
              Expanded(
                child: Container(
                  height: 2,
                  color: i <= current && !paused
                      ? colors.primary
                      : colors.outlineVariant,
                ),
              ),
            _PhaseDot(
              label: phaseLabel(context, groupPhases[i]),
              active: i == current && !paused,
              reached: i < current && !paused,
              dimmed: paused,
            ),
          ],
          if (paused) ...[
            const SizedBox(width: 8),
            Container(
              key: const Key('group-paused-chip'),
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
              decoration: BoxDecoration(
                color: RymeshTheme.warning.withValues(alpha: 0.16),
                borderRadius: BorderRadius.circular(100),
              ),
              child: Text(
                S.of(context, 'grpPhasePaused'),
                style: const TextStyle(
                  fontSize: 12,
                  color: RymeshTheme.warning,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }
}

class _PhaseDot extends StatelessWidget {
  const _PhaseDot({
    required this.label,
    required this.active,
    required this.reached,
    required this.dimmed,
  });
  final String label;
  final bool active, reached, dimmed;
  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final lit = active || reached;
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        AnimatedContainer(
          duration: RymeshTheme.motion,
          width: active ? 12 : 8,
          height: active ? 12 : 8,
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            color: lit ? colors.primary : colors.outlineVariant,
          ),
        ),
        const SizedBox(height: 3),
        Text(
          label,
          style: TextStyle(
            fontSize: 11,
            fontWeight: active ? FontWeight.w700 : FontWeight.w400,
            color: dimmed
                ? colors.onSurfaceVariant.withValues(alpha: 0.6)
                : active
                ? colors.primary
                : colors.onSurfaceVariant,
          ),
        ),
      ],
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
