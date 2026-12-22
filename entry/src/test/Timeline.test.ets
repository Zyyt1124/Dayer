import { describe, it, expect } from '@ohos/hypium';
import { belongsToDay, moveTask, timelineTasks } from '../main/ets/common/Timeline';
import { Task } from '../main/ets/model/Task';

const MINUTE: number = 60000;

function at(hour: number, minute: number): number {
  return new Date(2026, 5, 10, hour, minute, 0).getTime();
}

function task(id: number, planStart: number, createTime: number, sortOrder: number = 0): Task {
  const t: Task = new Task();
  t.id = id;
  t.title = `t${id}`;
  t.planStartTime = planStart;
  t.createTime = createTime;
  t.sortOrder = sortOrder;
  return t;
}

export default function timelineTest() {
  describe('Timeline', () => {
    const dayStart: number = at(0, 0);
    const dayEnd: number = dayStart + 24 * 60 * MINUTE;

    it('belongsToDay_matches_any_of_the_four_time_columns', 0, () => {
      const byCreate: Task = task(1, 0, at(9, 0));
      const byPlan: Task = task(2, at(10, 0), dayStart - 100 * MINUTE);
      const byEnd: Task = task(3, 0, dayStart - 100 * MINUTE);
      byEnd.actualEndTime = at(11, 0);
      const byDeadline: Task = task(4, 0, dayStart - 100 * MINUTE);
      byDeadline.deadline = at(20, 0);
      const outside: Task = task(5, dayStart - MINUTE, dayStart - 100 * MINUTE);
      expect(belongsToDay(byCreate, dayStart, dayEnd)).assertTrue();
      expect(belongsToDay(byPlan, dayStart, dayEnd)).assertTrue();
      expect(belongsToDay(byEnd, dayStart, dayEnd)).assertTrue();
      expect(belongsToDay(byDeadline, dayStart, dayEnd)).assertTrue();
      expect(belongsToDay(outside, dayStart, dayEnd)).assertFalse();
    });

    it('timelineTasks_filters_then_sorts_by_plan_start_with_unscheduled_last', 0, () => {
      const noPlan: Task = task(1, 0, at(8, 0));
      const late: Task = task(2, at(15, 0), at(8, 0));
      const early: Task = task(3, at(9, 0), at(8, 0));
      const list: Task[] = timelineTasks([noPlan, late, early], dayStart, dayEnd);
      expect(list.length).assertEqual(3);
      expect(list[0].id).assertEqual(3);
      expect(list[1].id).assertEqual(2);
      expect(list[2].id).assertEqual(1);
    });

    it('timelineTasks_smaller_sort_order_wins_over_plan_start', 0, () => {
      const a: Task = task(1, at(9, 0), at(8, 0), 2);
      const b: Task = task(2, at(15, 0), at(8, 0), 1);
      const list: Task[] = timelineTasks([a, b], dayStart, dayEnd);
      expect(list[0].id).assertEqual(2);
      expect(list[1].id).assertEqual(1);
    });

    it('moveTask_swaps_and_renumbers_sort_order_from_one', 0, () => {
      const a: Task = task(1, at(9, 0), at(8, 0));
      const b: Task = task(2, at(10, 0), at(8, 0));
      const c: Task = task(3, at(11, 0), at(8, 0));
      const moved: Task[] = moveTask([a, b, c], 2, -1);
      expect(moved[1].id).assertEqual(3);
      expect(moved[2].id).assertEqual(2);
      expect(moved[0].sortOrder).assertEqual(1);
      expect(moved[1].sortOrder).assertEqual(2);
      expect(moved[2].sortOrder).assertEqual(3);
    });

    it('moveTask_out_of_range_is_a_noop_copy', 0, () => {
      const a: Task = task(1, at(9, 0), at(8, 0));
      const moved: Task[] = moveTask([a], 0, -1);
      expect(moved.length).assertEqual(1);
      expect(moved[0].sortOrder).assertEqual(0);
      const moved2: Task[] = moveTask([a], 0, 1);
      expect(moved2.length).assertEqual(1);
    });
  });
}
