import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:obsidian_todo/core/models/models.dart';
import 'package:obsidian_todo/core/theme/app_palette.dart';
import 'package:obsidian_todo/core/theme/app_theme.dart';
import 'package:obsidian_todo/features/groups/presentation/widgets/group_editor_sheet.dart';
import 'package:obsidian_todo/features/groups/presentation/widgets/group_task_editor_sheet.dart';

void main() {
  final members = [
    const GroupMemberResponse(userId: 1, name: 'Alice', email: 'a@test.com', role: Role.owner),
    const GroupMemberResponse(userId: 2, name: 'Bob', email: 'b@test.com', role: Role.member),
    const GroupMemberResponse(userId: 3, name: 'Carol', email: 'c@test.com', role: Role.member),
  ];

  group('GroupTaskEditorSheet multi-member & all-member assignment', () {
    testWidgets('allows selecting all eligible members and multiple members', (tester) async {
      GroupTaskDraft? result;

      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.build(AppThemeVariant.obsidianApplePrecision),
          home: Scaffold(
            body: Builder(
              builder: (ctx) => ElevatedButton(
                onPressed: () async {
                  result = await GroupTaskEditorSheet.show(
                    ctx,
                    members: members,
                    defaultAssignee: 1,
                  );
                },
                child: const Text('OPEN'),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('OPEN'));
      await tester.pumpAndSettle();

      // All eligible members + All chip are visible
      expect(find.text('All (3)'), findsOneWidget);
      expect(find.text('Alice'), findsOneWidget);
      expect(find.text('Bob'), findsOneWidget);
      expect(find.text('Carol'), findsOneWidget);

      // Tap "All (3)" to select every member
      await tester.tap(find.text('All (3)'));
      await tester.pumpAndSettle();
      expect(find.text('ASSIGNEES · ALL (3)'), findsOneWidget);

      // Enter title and submit
      await tester.enterText(find.byType(TextField).first, 'Team Sprint');
      await tester.tap(find.text('ADD TASK'));
      await tester.pumpAndSettle();

      expect(result, isNotNull);
      expect(result!.assigneeIds, [1, 2, 3]);
      expect(result!.toCreate().toJson()['assignee_ids'], [1, 2, 3]);
    });

    testWidgets('blocks empty assignee selection and preserves existing multi-assignees on edit', (tester) async {
      const existingTask = GroupTaskResponse(
        id: 10,
        groupId: 1,
        title: 'Existing Task',
        assignees: [
          GroupAssigneeResponse(userId: 2, username: 'Bob'),
          GroupAssigneeResponse(userId: 3, username: 'Carol'),
        ],
      );
      GroupTaskDraft? result;

      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.build(AppThemeVariant.obsidianApplePrecision),
          home: Scaffold(
            body: Builder(
              builder: (ctx) => ElevatedButton(
                onPressed: () async {
                  result = await GroupTaskEditorSheet.show(
                    ctx,
                    members: members,
                    task: existingTask,
                  );
                },
                child: const Text('EDIT'),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('EDIT'));
      await tester.pumpAndSettle();

      expect(find.text('ASSIGNEES · 2 SELECTED'), findsOneWidget);

      // Unselect Bob and Carol -> 0 selected -> validation error
      await tester.tap(find.text('Bob'));
      await tester.tap(find.text('Carol'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('SAVE CHANGES'));
      await tester.pumpAndSettle();

      expect(find.text('Select at least one assignee.'), findsOneWidget);
      expect(result, isNull);

      // Re-select Bob and save
      await tester.tap(find.text('Bob'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('SAVE CHANGES'));
      await tester.pumpAndSettle();

      expect(result, isNotNull);
      expect(result!.assigneeIds, [2]);
    });
  });

  group('GroupEditorSheet loading & duplicate-submit guard', () {
    testWidgets('prevents duplicate submissions and shows error on failure', (tester) async {
      var calls = 0;
      Completer<void>? completer;

      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.build(AppThemeVariant.obsidianApplePrecision),
          home: Scaffold(
            body: Builder(
              builder: (ctx) => ElevatedButton(
                onPressed: () => GroupEditorSheet.show(
                  ctx,
                  onSubmit: (_) {
                    calls++;
                    completer = Completer<void>();
                    return completer!.future;
                  },
                ),
                child: const Text('NEW'),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('NEW'));
      await tester.pumpAndSettle();

      await tester.enterText(find.byType(TextField).first, 'Alpha Workspace');
      await tester.tap(find.text('CREATE WORKSPACE'));
      await tester.pump();

      expect(find.text('CREATING…'), findsOneWidget);
      // Repeated tap while submitting should be ignored
      await tester.tap(find.text('CREATING…'));
      await tester.pump();
      expect(calls, 1);

      // Fail first attempt -> sheet stays open and displays error
      completer!.completeError(Exception('Network error'));
      await tester.pumpAndSettle();
      expect(find.textContaining('Network error'), findsOneWidget);
      expect(find.text('CREATE WORKSPACE'), findsOneWidget);
    });
  });
}
