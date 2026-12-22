import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../../../core/models/models.dart';
import '../../../../core/network/api_exception.dart';
import '../../../../core/theme/app_palette.dart';
import '../../../../core/theme/app_theme.dart';
import '../../../../core/theme/theme_controller.dart';
import '../../../../core/widgets/app_snack.dart';
import '../../../../core/widgets/confirm_dialog.dart';
import '../../../../core/widgets/user_avatar.dart';
import '../groups_providers.dart';
import 'group_task_editor_sheet.dart' show memberAsUser;

Color roleColor(BuildContext c, Role r) => switch (r) {
      Role.owner => c.palette.accent,
      Role.admin => const Color(0xFFFFD166),
      Role.member => c.palette.textMuted,
    };

String _roleLabel(Role r) => r.name.toUpperCase();

/// Members list: roles, promote/demote (owner only), remove (owner only), invite, leave.
/// Resolves `true` when the current user left the workspace.
class MembersSheet extends ConsumerStatefulWidget {
  const MembersSheet({super.key, required this.groupId});
  final int groupId;

  static Future<bool?> show(BuildContext context, int groupId) =>
      showModalBottomSheet<bool>(
        context: context,
        isScrollControlled: true,
        useSafeArea: true,
        backgroundColor: Colors.transparent,
        barrierColor: Colors.black.withValues(alpha: 0.6),
        builder: (_) => MembersSheet(groupId: groupId),
      );

  @override
  ConsumerState<MembersSheet> createState() => _MembersSheetState();
}

class _MembersSheetState extends ConsumerState<MembersSheet> {
  int? _busyUserId;

  int get groupId => widget.groupId;

  Future<void> _changeRole(GroupMemberResponse m, Role targetRole) async {
    if (_busyUserId != null) return;
    final promoting = targetRole == Role.admin;
    final ok = await showConfirmDialog(
      context,
      title: promoting ? 'Promote to Admin?' : 'Demote to Member?',
      message: TextSpan(children: [
        TextSpan(
            text: m.displayName,
            style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w500)),
        TextSpan(
          text: promoting
              ? ' will become the group Admin and can create, edit, and assign tasks. Only one Admin is allowed per group.'
              : ' will become a regular Member and will only see tasks assigned to them.',
        ),
      ]),
      confirmLabel: promoting ? 'Promote to Admin' : 'Demote to Member',
      icon: promoting ? Icons.admin_panel_settings_outlined : Icons.person_outline_rounded,
      confirmIcon: promoting ? Icons.arrow_upward_rounded : Icons.arrow_downward_rounded,
    );
    if (!ok || !mounted) return;
    setState(() => _busyUserId = m.userId);
    try {
      await ref
          .read(groupMembersProvider(groupId).notifier)
          .updateRole(m, targetRole);
      ref.read(hapticsProvider).success();
      if (mounted) {
        showAppSnack(
          context,
          '${m.displayName} is now ${promoting ? 'Admin' : 'Member'}.',
          bottom: 24,
        );
      }
    } catch (e) {
      ref.read(hapticsProvider).heavy();
      if (mounted) {
        showAppSnack(context, ApiException.from(e).message, error: true, bottom: 24);
      }
    } finally {
      if (mounted) setState(() => _busyUserId = null);
    }
  }

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final t = Theme.of(context).textTheme;
    final async = ref.watch(groupMembersProvider(groupId));
    final role = ref.watch(myRoleProvider(groupId));
    final policy = ref.watch(groupPermissionProvider(groupId));
    final myId = ref.watch(myUserIdProvider);

    Future<void> remove(GroupMemberResponse m) async {
      if (_busyUserId != null) return;
      final ok = await showConfirmDialog(
        context,
        title: 'Remove Member?',
        message: TextSpan(children: [
          TextSpan(
              text: m.displayName,
              style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w500)),
          const TextSpan(text: ' will lose access to this workspace.'),
        ]),
        confirmLabel: 'Remove Member',
        icon: Icons.person_remove_alt_1_rounded,
        confirmIcon: Icons.person_remove_outlined,
      );
      if (!ok || !mounted) return;
      setState(() => _busyUserId = m.userId);
      try {
        await ref.read(groupMembersProvider(groupId).notifier).remove(m);
        ref.read(hapticsProvider).medium();
      } catch (e) {
        if (mounted) {
          showAppSnack(context, ApiException.from(e).message, error: true, bottom: 24);
        }
      } finally {
        if (mounted) setState(() => _busyUserId = null);
      }
    }

    Future<void> leave() async {
      final ok = await showConfirmDialog(
        context,
        title: 'Leave Workspace?',
        message: const TextSpan(
            text: 'You will no longer see this workspace or its tasks.'),
        confirmLabel: 'Leave Workspace',
        icon: Icons.logout_rounded,
        confirmIcon: Icons.logout_rounded,
      );
      if (!ok || !mounted) return;
      try {
        await ref.read(groupMembersProvider(groupId).notifier).leave();
        ref.read(hapticsProvider).heavy();
        if (mounted) Navigator.of(context).pop(true);
      } catch (e) {
        if (mounted) {
          showAppSnack(context, ApiException.from(e).message, error: true, bottom: 24);
        }
      }
    }

    return Container(
      constraints: BoxConstraints(maxHeight: MediaQuery.sizeOf(context).height * 0.85),
      decoration: AppDecor.sheet(p),
      child: SafeArea(
        top: false,
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          const SizedBox(height: 10),
          Container(
              width: 40,
              height: 4,
              decoration: BoxDecoration(
                  color: p.textMuted.withValues(alpha: 0.4),
                  borderRadius: BorderRadius.circular(2))),
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 14, 12, 8),
            child: Row(children: [
              Expanded(
                child: Text(
                    'Team${async.valueOrNull == null ? '' : ' · ${async.valueOrNull!.length}'}',
                    style: t.titleMedium),
              ),
              if (policy.canInviteMembers)
                TextButton.icon(
                  onPressed: () => InviteSheet.show(context, groupId),
                  icon: const Icon(Icons.person_add_alt_1_rounded, size: 18),
                  label: const Text('INVITE'),
                ),
            ]),
          ),
          Flexible(
            child: async.when(
              loading: () => const Padding(
                  padding: EdgeInsets.all(32), child: CircularProgressIndicator()),
              error: (e, _) => Padding(
                padding: const EdgeInsets.all(24),
                child: Text(ApiException.from(e).message,
                    style: t.bodyMedium?.copyWith(color: p.warning)),
              ),
              data: (members) => ListView(
                shrinkWrap: true,
                padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
                children: [
                  for (final m in members)
                    Container(
                      margin: const EdgeInsets.only(bottom: 8),
                      padding: const EdgeInsets.all(12),
                      decoration: AppDecor.card(p),
                      child: Row(children: [
                        UserAvatar(user: memberAsUser(m), size: 40),
                        const SizedBox(width: 12),
                        Expanded(
                          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                            Row(children: [
                              Flexible(
                                child: Text(
                                    m.userId == myId ? '${m.displayName} (you)' : m.displayName,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: t.bodyLarge?.copyWith(fontWeight: FontWeight.w600)),
                              ),
                            ]),
                            if (m.email != null)
                              Text(m.email!,
                                  maxLines: 1, overflow: TextOverflow.ellipsis, style: t.bodySmall),
                          ]),
                        ),
                        const SizedBox(width: 8),
                        Container(
                          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                          decoration: BoxDecoration(
                            color: roleColor(context, m.role).withValues(alpha: 0.14),
                            borderRadius: BorderRadius.circular(p.isTerminal ? 2 : 999),
                          ),
                          child: Text(_roleLabel(m.role),
                              style: t.labelSmall?.copyWith(
                                  color: roleColor(context, m.role),
                                  fontWeight: FontWeight.w700)),
                        ),
                        // Owner-only role & removal controls (never shown for owner or self).
                        if (_busyUserId == m.userId)
                          const Padding(
                            padding: EdgeInsets.symmetric(horizontal: 10),
                            child: SizedBox(
                              width: 18,
                              height: 18,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            ),
                          )
                        else if (policy.canChangeMemberRole(m) ||
                            policy.canRemoveMember(m))
                          PopupMenuButton<String>(
                            tooltip: 'Member actions',
                            icon: Icon(Icons.more_vert_rounded,
                                size: 20, color: p.textMuted),
                            color: p.surface2,
                            onSelected: (action) {
                              if (action == 'promote') {
                                _changeRole(m, Role.admin);
                              } else if (action == 'demote') {
                                _changeRole(m, Role.member);
                              } else if (action == 'remove') {
                                remove(m);
                              }
                            },
                            itemBuilder: (ctx) => [
                              if (policy.canChangeMemberRole(m) &&
                                  m.role == Role.member)
                                PopupMenuItem(
                                  value: 'promote',
                                  child: Row(children: [
                                    Icon(Icons.arrow_upward_rounded,
                                        size: 18, color: p.accent),
                                    const SizedBox(width: 10),
                                    const Text('Promote to Admin'),
                                  ]),
                                ),
                              if (policy.canChangeMemberRole(m) &&
                                  m.role == Role.admin)
                                PopupMenuItem(
                                  value: 'demote',
                                  child: Row(children: [
                                    Icon(Icons.arrow_downward_rounded,
                                        size: 18, color: p.textPrimary),
                                    const SizedBox(width: 10),
                                    const Text('Demote to Member'),
                                  ]),
                                ),
                              if (policy.canRemoveMember(m))
                                PopupMenuItem(
                                  value: 'remove',
                                  child: Row(children: [
                                    Icon(Icons.person_remove_outlined,
                                        size: 18,
                                        color: Theme.of(ctx).colorScheme.error),
                                    const SizedBox(width: 10),
                                    Text('Remove member',
                                        style: TextStyle(
                                            color:
                                                Theme.of(ctx).colorScheme.error)),
                                  ]),
                                ),
                            ],
                          ),
                      ]),
                    ),
                  if (members.length <= 1)
                    Container(
                      margin: const EdgeInsets.only(top: 4, bottom: 8),
                      padding: const EdgeInsets.all(14),
                      decoration: AppDecor.card(p),
                      child: Row(children: [
                        Icon(Icons.group_add_outlined,
                            size: 20, color: p.textMuted),
                        const SizedBox(width: 10),
                        Expanded(
                          child: Text(
                            policy.canInviteMembers
                                ? 'No other members yet. Tap Invite to add teammates.'
                                : 'No other members in this workspace yet.',
                            style: t.bodySmall?.copyWith(color: p.textMuted),
                          ),
                        ),
                      ]),
                    ),
                ],
              ),
            ),
          ),
          if (role != null && role != Role.owner)
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 4, 16, 16),
              child: SizedBox(
                width: double.infinity,
                child: OutlinedButton.icon(
                  onPressed: leave,
                  icon: Icon(Icons.logout_rounded,
                      size: 18, color: Theme.of(context).colorScheme.error),
                  label: Text('LEAVE WORKSPACE',
                      style: TextStyle(color: Theme.of(context).colorScheme.error)),
                ),
              ),
            )
          else
            const SizedBox(height: 12),
        ]),
      ),
    );
  }
}

/// Invite a registered user by email (in-app invitation).
class InviteSheet extends ConsumerStatefulWidget {
  const InviteSheet({super.key, required this.groupId});
  final int groupId;

  static Future<void> show(BuildContext context, int groupId) =>
      showModalBottomSheet<void>(
        context: context,
        isScrollControlled: true,
        useSafeArea: true,
        backgroundColor: Colors.transparent,
        barrierColor: Colors.black.withValues(alpha: 0.6),
        builder: (_) => InviteSheet(groupId: groupId),
      );

  @override
  ConsumerState<InviteSheet> createState() => _InviteSheetState();
}

class _InviteSheetState extends ConsumerState<InviteSheet> {
  final _email = TextEditingController();
  Role _invitedRole = Role.member;
  bool _busy = false;
  String? _error;
  GroupInvitationResponse? _sent;

  @override
  void dispose() {
    _email.dispose();
    super.dispose();
  }

  bool get _valid => RegExp(r'^[^@\s]+@[^@\s]+\.[^@\s]+$').hasMatch(_email.text.trim());

  Future<void> _send() async {
    if (_busy) return;
    if (!_valid) {
      setState(() => _error = 'Enter a valid email address.');
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final inv = await ref
          .read(groupMembersProvider(widget.groupId).notifier)
          .invite(_email.text.trim(), _invitedRole);
      ref.read(hapticsProvider).success();
      if (mounted) setState(() => _sent = inv);
    } catch (e) {
      ref.read(hapticsProvider).heavy();
      if (mounted) {
        final apiErr = ApiException.from(e);
        String msg = apiErr.message;
        if (apiErr.statusCode == 404) {
          msg = 'No registered user found with that email.';
        } else if (apiErr.statusCode == 409 && msg.trim().isEmpty) {
          msg = 'An invitation is already pending or an Admin already exists.';
        }
        setState(() => _error = msg);
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final t = Theme.of(context).textTheme;
    final sent = _sent;

    return AnimatedPadding(
      duration: const Duration(milliseconds: 150),
      padding: EdgeInsets.only(bottom: MediaQuery.of(context).viewInsets.bottom),
      child: Container(
        decoration: AppDecor.sheet(p),
        child: SafeArea(
          top: false,
          child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(20, 10, 20, 20),
            child: AnimatedSwitcher(
              duration: const Duration(milliseconds: 250),
              child: sent != null
                  ? Column(
                      key: const ValueKey('sent'),
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(Icons.mark_email_read_outlined, size: 40, color: p.accent),
                        const SizedBox(height: 12),
                        Text('Invitation sent', style: t.titleMedium),
                        const SizedBox(height: 4),
                        Text('${_email.text.trim()} · ${_roleLabel(sent.invitedRole)}',
                            style: t.bodySmall?.copyWith(color: p.textMuted)),
                        const SizedBox(height: 16),
                        Container(
                          padding: const EdgeInsets.all(12),
                          decoration: AppDecor.card(p),
                          child: Row(children: [
                            Icon(Icons.inbox_outlined, size: 18, color: p.accent),
                            const SizedBox(width: 8),
                            Expanded(
                              child: Text(
                                'Sent in-app. They can review and accept or reject it in their Invitations inbox.',
                                style: t.bodySmall?.copyWith(color: p.textMuted),
                              ),
                            ),
                          ]),
                        ),
                        const SizedBox(height: 16),
                        Row(children: [
                          Expanded(
                            child: OutlinedButton(
                                onPressed: () => setState(() {
                                      _sent = null;
                                      _email.clear();
                                    }),
                                child: const Text('INVITE ANOTHER')),
                          ),
                          const SizedBox(width: 10),
                          Expanded(
                            child: FilledButton(
                                onPressed: () => Navigator.of(context).pop(),
                                child: const Text('DONE')),
                          ),
                        ]),
                      ],
                    )
                  : Column(
                      key: const ValueKey('form'),
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Center(
                          child: Container(
                              width: 40,
                              height: 4,
                              decoration: BoxDecoration(
                                  color: p.textMuted.withValues(alpha: 0.4),
                                  borderRadius: BorderRadius.circular(2))),
                        ),
                        const SizedBox(height: 14),
                        Text('Invite to workspace', style: t.titleMedium),
                        const SizedBox(height: 4),
                        Text('Enter the email of a registered MultiDo user. They will receive an in-app invitation.',
                            style: t.bodySmall?.copyWith(color: p.textMuted)),
                        const SizedBox(height: 14),
                        TextField(
                          controller: _email,
                          autofocus: true,
                          enabled: !_busy,
                          keyboardType: TextInputType.emailAddress,
                          autocorrect: false,
                          decoration: InputDecoration(
                              hintText: 'name@company.com', errorText: _error),
                          onChanged: (_) => _error == null ? null : setState(() => _error = null),
                          onSubmitted: (_) => _send(),
                        ),
                        const SizedBox(height: 16),
                        Text('INVITED ROLE',
                            style: t.labelSmall?.copyWith(
                                color: p.textMuted,
                                letterSpacing: 1.4,
                                fontWeight: FontWeight.w700)),
                        const SizedBox(height: 8),
                        Row(children: [
                          for (final r in const [Role.member, Role.admin]) ...[
                            Expanded(
                              child: GestureDetector(
                                onTap: _busy
                                    ? null
                                    : () => setState(() => _invitedRole = r),
                                child: AnimatedContainer(
                                  duration: const Duration(milliseconds: 200),
                                  padding: const EdgeInsets.symmetric(
                                      vertical: 11, horizontal: 10),
                                  decoration: BoxDecoration(
                                    color: _invitedRole == r
                                        ? roleColor(context, r)
                                            .withValues(alpha: 0.14)
                                        : p.surface1,
                                    borderRadius: BorderRadius.circular(
                                        p.isTerminal ? 4 : 12),
                                    border: Border.all(
                                        color: _invitedRole == r
                                            ? roleColor(context, r)
                                            : p.border),
                                  ),
                                  child: Column(children: [
                                    Text(_roleLabel(r),
                                        style: t.labelMedium?.copyWith(
                                            color: _invitedRole == r
                                                ? (r == Role.member
                                                    ? p.textPrimary
                                                    : roleColor(context, r))
                                                : p.textMuted,
                                            fontWeight: FontWeight.w700)),
                                  ]),
                                ),
                              ),
                            ),
                            if (r == Role.member) const SizedBox(width: 8),
                          ],
                        ]),
                        const SizedBox(height: 8),
                        Container(
                          width: double.infinity,
                          padding: const EdgeInsets.all(10),
                          decoration: BoxDecoration(
                            color: p.surface2,
                            borderRadius: BorderRadius.circular(8),
                            border: Border.all(color: p.border),
                          ),
                          child: Text(
                            _invitedRole == Role.admin
                                ? 'Admin: Can view all group tasks, create/edit tasks, and manage assignees. Max 1 Admin per group.'
                                : 'Member: Can view and complete tasks assigned to them, and manage subtasks on their tasks.',
                            style: t.bodySmall?.copyWith(
                                color: p.textMuted, fontSize: 12),
                          ),
                        ),
                        const SizedBox(height: 20),
                        SizedBox(
                          width: double.infinity,
                          child: FilledButton(
                              onPressed: _busy ? null : _send,
                              child: _busy
                                  ? const SizedBox(
                                      width: 18,
                                      height: 18,
                                      child: CircularProgressIndicator(
                                        strokeWidth: 2,
                                        color: Colors.white,
                                      ),
                                    )
                                  : const Text('SEND INVITATION')),
                        ),
                      ],
                    ),
            ),
          ),
        ),
      ),
    );
  }
}
