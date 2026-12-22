import { describe, it, expect } from '@ohos/hypium';
import { computeAchievements, longestCompletionStreak, Achievement } from '../main/ets/common/Achievements';
import { Task, TaskStatus } from '../main/ets/model/Task';

const MINUTE: number = 60000;

function completedOn(dayOffset: number, estimated: number, actualMinutes: number): Task {
  const base: number = new Date(2026, 5, 10, 10, 0, 0).getTime() + dayOffset * 24 * 60 * MINUTE;
  const t: Task = new Task();
  t.status = TaskStatus.COMPLETED;
  t.estimatedMinutes = estimated;
  t.actualStartTime = base;
  t.actualEndTime = base + actualMinutes * MINUTE;
  t.createTime = base - MINUTE;
  return t;
}

function byCode(list: Achievement[], code: string): Achievement {
  for (const a of list) {
    if (a.code === code) {
      return a;
    }
  }
  return new Achievement(code, 0, 1);
}

export default function achievementsTest() {
  describe('Achievements', () => {

    it('empty_history_unlocks_nothing', 0, () => {
      const list: Achievement[] = computeAchievements([]);
      expect(list.length).assertEqual(7);
      for (const a of list) {
        expect(a.unlocked).assertFalse();
        expect(a.progress).assertEqual(0);
      }
    });

    it('first_and_ten_completed_unlock_at_thresholds', 0, () => {
      const tasks: Task[] = [];
      for (let i = 0; i < 9; i++) {
        tasks.push(completedOn(0, 60, 60));
      }
      let list: Achievement[] = computeAchievements(tasks);
      expect(byCode(list, 'first_task').unlocked).assertTrue();
      expect(byCode(list, 'ten_tasks').unlocked).assertFalse();
      expect(byCode(list, 'ten_tasks').progress).assertEqual(9);

      tasks.push(completedOn(0, 60, 60));
      list = computeAchievements(tasks);
      expect(byCode(list, 'ten_tasks').unlocked).assertTrue();
    });

    it('streak_counts_longest_run_of_consecutive_days', 0, () => {
      const tasks: Task[] = [
        completedOn(0, 60, 60),
        completedOn(1, 60, 60),
        completedOn(2, 60, 60),
        // 空一天
        completedOn(4, 60, 60),
        completedOn(5, 60, 60)
      ];
      expect(longestCompletionStreak(tasks)).assertEqual(3);
      const list: Achievement[] = computeAchievements(tasks);
      expect(byCode(list, 'streak_3').unlocked).assertTrue();
      expect(byCode(list, 'streak_7').unlocked).assertFalse();
    });

    it('streak_deduplicates_multiple_tasks_on_the_same_day', 0, () => {
      const tasks: Task[] = [
        completedOn(0, 60, 60),
        completedOn(0, 30, 30),
        completedOn(0, 30, 30)
      ];
      expect(longestCompletionStreak(tasks)).assertEqual(1);
    });

    it('accurate_and_timing_count_only_fully_timed_tasks', 0, () => {
      // 60 预估 / 60 实际 → 基本吻合；60 / 120 → 超出
      const tasks: Task[] = [
        completedOn(0, 60, 60),
        completedOn(0, 60, 60),
        completedOn(0, 60, 120),
        completedOn(0, 60, 60)
      ];
      // 这条没有开始/结束时间：不算 timed，也不算 accurate
      const untimed: Task = new Task();
      untimed.status = TaskStatus.COMPLETED;
      untimed.estimatedMinutes = 60;
      tasks.push(untimed);

      const list: Achievement[] = computeAchievements(tasks);
      expect(byCode(list, 'accurate_5').progress).assertEqual(3);
      expect(byCode(list, 'timing_10').progress).assertEqual(4);
    });

    it('punctual_counts_completed_tasks_with_deadline_not_missed', 0, () => {
      const onTime: Task = completedOn(0, 60, 60);
      onTime.deadline = onTime.actualEndTime + MINUTE;
      const late: Task = completedOn(0, 60, 60);
      late.deadline = late.actualEndTime - MINUTE;
      const noDeadline: Task = completedOn(0, 60, 60);

      const list: Achievement[] = computeAchievements([onTime, late, noDeadline]);
      expect(byCode(list, 'punctual_5').progress).assertEqual(1);
    });
  });
}
