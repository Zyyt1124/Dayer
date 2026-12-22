import { describe, it, expect } from '@ohos/hypium';
import { RepeatRule, Task, TaskStatus } from '../main/ets/model/Task';
import {
  applyStart,
  applyComplete,
  applyUndoComplete,
  applyMarkUnfinished,
  applySetActualDuration,
  applyRestartTiming,
  applyAutoStart,
  nextOccurrence,
  isArchiveDue,
  applyPostponeDays,
  isSettled,
  MAX_ACTUAL_MINUTES
} from '../main/ets/common/TaskFlow';
import { calcDeviation, DeviationKind, DeviationResult, endOfDay } from '../main/ets/common/TimeUtil';

const MINUTE: number = 60000;
const T0: number = 1700000000000;

export default function taskFlowTest() {
  describe('TaskFlow', () => {

    it('applyStart_sets_status_and_timestamp', 0, () => {
      const task: Task = new Task();
      const changed: boolean = applyStart(task, T0);
      expect(changed).assertTrue();
      expect(task.status).assertEqual(TaskStatus.IN_PROGRESS);
      expect(task.actualStartTime).assertEqual(T0);
    });

    it('applyStart_is_idempotent_and_keeps_first_timestamp', 0, () => {
      const task: Task = new Task();
      applyStart(task, T0);

      // 再点一次「开始」：不覆盖起点，否则实际耗时会被悄悄缩短
      const changed: boolean = applyStart(task, T0 + 30 * MINUTE);
      expect(changed).assertFalse();
      expect(task.actualStartTime).assertEqual(T0);
      expect(task.status).assertEqual(TaskStatus.IN_PROGRESS);
    });

    it('applyStart_on_completed_task_is_rejected', 0, () => {
      const task: Task = new Task();
      applyStart(task, T0);
      applyComplete(task, T0 + 10 * MINUTE);

      const changed: boolean = applyStart(task, T0 + 20 * MINUTE);
      expect(changed).assertFalse();
      expect(task.status).assertEqual(TaskStatus.COMPLETED);
      expect(task.actualStartTime).assertEqual(T0);
    });

    it('applyStart_on_completed_without_timing_is_rejected', 0, () => {
      // 唯一能走到「已完成」守卫的路径：用户忘了点开始就直接完成
      // （此时 actualStartTime 仍是 0，第一个守卫放行，由状态守卫拦下）。
      // 其余情况的已完成任务会被 actualStartTime > 0 那条守卫先截住。
      const task: Task = new Task();
      applyComplete(task, T0);
      expect(task.status).assertEqual(TaskStatus.COMPLETED);
      expect(task.actualStartTime).assertEqual(0);

      const changed: boolean = applyStart(task, T0 + 10 * MINUTE);
      expect(changed).assertFalse();
      expect(task.status).assertEqual(TaskStatus.COMPLETED);
      expect(task.actualStartTime).assertEqual(0);
    });

    it('applyComplete_sets_end_time_when_started', 0, () => {
      const task: Task = new Task();
      applyStart(task, T0);

      const changed: boolean = applyComplete(task, T0 + 45 * MINUTE);
      expect(changed).assertTrue();
      expect(task.status).assertEqual(TaskStatus.COMPLETED);
      expect(task.actualEndTime).assertEqual(T0 + 45 * MINUTE);
    });

    it('applyComplete_without_start_still_records_end_time', 0, () => {
      // 用户忘了点开始，直接完成。「完成」发生在哪一刻是客观事实，与按没按过开始无关 ——
      // 记下它，补记才有锚点可反推开始时间。
      const task: Task = new Task();
      const changed: boolean = applyComplete(task, T0);

      expect(changed).assertTrue();
      expect(task.status).assertEqual(TaskStatus.COMPLETED);
      expect(task.actualStartTime).assertEqual(0);
      expect(task.actualEndTime).assertEqual(T0);
      // 起点仍然是空的，所以不算「有计时数据」
      expect(task.hasTiming()).assertFalse();
    });

    it('applyComplete_without_start_does_not_fabricate_a_duration', 0, () => {
      // 这是上一条改动的红线：只有终点、没有起点，绝不能因此冒出一个耗时。
      // 详情页必须照旧显示「未记录计时」，而不是 0 分钟或一个由 createTime 凑出来的数。
      const task: Task = new Task();
      task.createTime = T0 - 3 * 60 * MINUTE;
      applyComplete(task, T0);

      const d: DeviationResult = calcDeviation(60, task.actualStartTime, task.actualEndTime);
      expect(d.kind).assertEqual(DeviationKind.NO_TIMING_DATA);
    });

    it('applyComplete_without_start_now_detects_late_completion', 0, () => {
      // 这条是那个改动的收益：此前 actualEndTime 恒为 0，逾期判断永远是 false，
      // 「没点开始但拖过截止时间才完成」被静默地判成按时。
      const task: Task = new Task();
      task.deadline = T0;
      applyComplete(task, T0 + 30 * MINUTE);
      expect(task.isCompletedLate()).assertTrue();
    });

    it('applyComplete_twice_does_not_overwrite_end_time', 0, () => {
      const task: Task = new Task();
      applyStart(task, T0);
      applyComplete(task, T0 + 30 * MINUTE);

      const changed: boolean = applyComplete(task, T0 + 90 * MINUTE);
      expect(changed).assertFalse();
      expect(task.actualEndTime).assertEqual(T0 + 30 * MINUTE);
    });

    it('applyUndoComplete_keeps_start_time', 0, () => {
      const task: Task = new Task();
      applyStart(task, T0);
      applyComplete(task, T0 + 30 * MINUTE);

      const changed: boolean = applyUndoComplete(task);
      expect(changed).assertTrue();
      expect(task.actualEndTime).assertEqual(0);
      // 起点必须保留：用户仍处于「已经开始做」的状态
      expect(task.actualStartTime).assertEqual(T0);
      expect(task.status).assertEqual(TaskStatus.IN_PROGRESS);
    });

    it('applyUndoComplete_without_prior_start_returns_to_not_started', 0, () => {
      const task: Task = new Task();
      applyComplete(task, T0);

      const changed: boolean = applyUndoComplete(task);
      expect(changed).assertTrue();
      expect(task.status).assertEqual(TaskStatus.NOT_STARTED);
      expect(task.actualStartTime).assertEqual(0);
    });

    it('applyUndoComplete_on_unfinished_task_is_rejected', 0, () => {
      const task: Task = new Task();
      const changed: boolean = applyUndoComplete(task);
      expect(changed).assertFalse();
      expect(task.status).assertEqual(TaskStatus.NOT_STARTED);
    });

    it('applyMarkUnfinished_records_end_time_when_started', 0, () => {
      const task: Task = new Task();
      applyStart(task, T0);

      const changed: boolean = applyMarkUnfinished(task, T0 + 20 * MINUTE);
      expect(changed).assertTrue();
      expect(task.status).assertEqual(TaskStatus.UNFINISHED);
      // 已投入的 20 分钟确实花掉了，是校准预估准确度的有效样本
      expect(task.actualEndTime).assertEqual(T0 + 20 * MINUTE);
    });

    it('applyMarkUnfinished_is_idempotent', 0, () => {
      const task: Task = new Task();
      applyStart(task, T0);
      applyMarkUnfinished(task, T0 + 20 * MINUTE);

      const changed: boolean = applyMarkUnfinished(task, T0 + 60 * MINUTE);
      expect(changed).assertFalse();
      expect(task.actualEndTime).assertEqual(T0 + 20 * MINUTE);
    });

    // ---- 逾期推导：不落库，由 actualEndTime > deadline 实时算出 ----

    it('isCompletedLate_is_derived_from_deadline', 0, () => {
      const onTime: Task = new Task();
      onTime.deadline = T0 + 60 * MINUTE;
      applyStart(onTime, T0);
      applyComplete(onTime, T0 + 30 * MINUTE);
      expect(onTime.isCompletedLate()).assertFalse();

      const late: Task = new Task();
      late.deadline = T0 + 60 * MINUTE;
      applyStart(late, T0);
      applyComplete(late, T0 + 90 * MINUTE);
      expect(late.isCompletedLate()).assertTrue();
    });

    it('isCompletedLate_treats_deadline_day_as_not_late', 0, () => {
      // 编辑页把截止时间存成当天 23:59:59.999，所以「当天做完」不该被判逾期。
      const deadline: number = endOfDay(new Date(2026, 5, 10, 0, 0, 0).getTime());

      const sameDay: Task = new Task();
      sameDay.deadline = deadline;
      applyStart(sameDay, deadline - 30 * MINUTE);
      applyComplete(sameDay, deadline);
      expect(sameDay.isCompletedLate()).assertFalse();

      const nextMs: Task = new Task();
      nextMs.deadline = deadline;
      applyStart(nextMs, deadline - 30 * MINUTE);
      applyComplete(nextMs, deadline + 1);
      expect(nextMs.isCompletedLate()).assertTrue();
    });

    it('isCompletedLate_is_false_without_deadline_or_before_completion', 0, () => {
      const noDeadline: Task = new Task();
      applyStart(noDeadline, T0);
      applyComplete(noDeadline, T0 + 90 * MINUTE);
      expect(noDeadline.isCompletedLate()).assertFalse();

      const inProgress: Task = new Task();
      inProgress.deadline = T0;
      applyStart(inProgress, T0 + 30 * MINUTE);
      expect(inProgress.isCompletedLate()).assertFalse();
    });

    // ---- 补记实际用时：估时校准唯一的兜底样本来源 ----

    it('isSettled_only_covers_finished_tasks', 0, () => {
      const task: Task = new Task();
      expect(isSettled(task)).assertFalse();

      applyStart(task, T0);
      expect(isSettled(task)).assertFalse();

      applyComplete(task, T0 + 30 * MINUTE);
      expect(isSettled(task)).assertTrue();

      const abandoned: Task = new Task();
      applyMarkUnfinished(abandoned, T0);
      expect(isSettled(abandoned)).assertTrue();
    });

    it('applySetActualDuration_derives_start_from_completion', 0, () => {
      // 用户忘了点开始，事后填「大概花了 30 分钟」。
      // 锚点是完成时刻，起点由它反推，两者之差恰好是用户填的数。
      const task: Task = new Task();
      task.createTime = T0 - 120 * MINUTE;
      applyComplete(task, T0);

      const changed: boolean = applySetActualDuration(task, 30);
      expect(changed).assertTrue();
      expect(task.actualEndTime).assertEqual(T0);
      expect(task.actualStartTime).assertEqual(T0 - 30 * MINUTE);
      expect(task.hasTiming()).assertTrue();
    });

    it('applySetActualDuration_produces_exactly_the_entered_minutes', 0, () => {
      // 这是补记唯一必须成立的量：差值恒等于用户填的分钟数。
      // 锚点漂不漂只影响逾期判断，不影响它。
      const task: Task = new Task();
      task.createTime = T0 - 500 * MINUTE;
      applyComplete(task, T0);
      applySetActualDuration(task, 25);

      const d: DeviationResult = calcDeviation(60, task.actualStartTime, task.actualEndTime);
      expect(d.kind).assertEqual(DeviationKind.UNDER);
      expect(d.actualMinutes).assertEqual(25);
      expect(d.diffMinutes).assertEqual(-35);
    });

    it('applySetActualDuration_falls_back_to_create_time_for_old_rows', 0, () => {
      // 本次 applyComplete 改动之前完成的老任务没有 actualEndTime，用创建时刻兜底。
      // 逾期判断会偏松，但样本本身必须仍然是有效的，不能因为缺锚点就丢掉这条数据。
      const task: Task = new Task();
      task.createTime = T0;
      task.status = TaskStatus.COMPLETED;

      const changed: boolean = applySetActualDuration(task, 20);
      expect(changed).assertTrue();
      expect(task.actualEndTime).assertEqual(T0);
      expect(task.actualStartTime).assertEqual(T0 - 20 * MINUTE);
    });

    it('applySetActualDuration_rejects_unfinished_tasks', 0, () => {
      // 还在进行中的任务，实际用时是「到现在为止」，由实时的时间戳算，
      // 不该让用户手填一个立刻就会过期的值
      const task: Task = new Task();
      task.createTime = T0;
      applyStart(task, T0);

      expect(applySetActualDuration(task, 30)).assertFalse();
      expect(task.actualStartTime).assertEqual(T0);
    });

    it('applySetActualDuration_rejects_invalid_minutes', 0, () => {
      const task: Task = new Task();
      task.createTime = T0;
      applyComplete(task, T0);

      expect(applySetActualDuration(task, 0)).assertFalse();
      expect(applySetActualDuration(task, -30)).assertFalse();
      expect(applySetActualDuration(task, 90.5)).assertFalse();
      expect(applySetActualDuration(task, MAX_ACTUAL_MINUTES + 1)).assertFalse();
      // 上限本身是合法的
      expect(applySetActualDuration(task, MAX_ACTUAL_MINUTES)).assertTrue();
    });

    it('applySetActualDuration_rejects_tasks_without_any_anchor', 0, () => {
      // 理论上到不了（create_time 是 NOT NULL），但守卫不能依赖「理论上」
      const task: Task = new Task();
      task.status = TaskStatus.COMPLETED;
      task.createTime = 0;
      task.actualEndTime = 0;

      expect(applySetActualDuration(task, 30)).assertFalse();
    });

    it('applySetActualDuration_can_correct_a_previous_entry', 0, () => {
      // 补记填错了要能改回来，否则用户只能靠「撤销完成 → 重新开始」去修一个数字，
      // 那反而会真的污染计时数据
      const task: Task = new Task();
      task.createTime = T0 - 200 * MINUTE;
      applyComplete(task, T0);

      applySetActualDuration(task, 45);
      expect(task.actualStartTime).assertEqual(T0 - 45 * MINUTE);

      applySetActualDuration(task, 15);
      expect(task.actualEndTime).assertEqual(T0);
      expect(task.actualStartTime).assertEqual(T0 - 15 * MINUTE);
    });

    it('applySetActualDuration_marks_a_late_completion_as_late', 0, () => {
      const task: Task = new Task();
      task.createTime = T0 - 200 * MINUTE;
      task.deadline = T0 - 60 * MINUTE;
      applyComplete(task, T0);

      applySetActualDuration(task, 30);
      expect(task.isCompletedLate()).assertTrue();
    });

    // ---- 时钟回拨后的恢复：按现在重新计时 ----

    it('applyRestartTiming_resets_a_future_start_to_now', 0, () => {
      // 起点落在未来（设备时间被调过）时，原来的起点不可信，改成 now 让计时重新可用
      const task: Task = new Task();
      applyStart(task, T0 + 30 * MINUTE);

      const changed: boolean = applyRestartTiming(task, T0);
      expect(changed).assertTrue();
      expect(task.actualStartTime).assertEqual(T0);
      expect(task.status).assertEqual(TaskStatus.IN_PROGRESS);
    });

    it('applyRestartTiming_rejects_a_normal_running_task', 0, () => {
      // 普通进行中的任务绝不能走这条路：误点一下就会把已经跑了很久的计时清零
      const task: Task = new Task();
      applyStart(task, T0);

      const changed: boolean = applyRestartTiming(task, T0 + 10 * MINUTE);
      expect(changed).assertFalse();
      expect(task.actualStartTime).assertEqual(T0);
    });

    it('applyRestartTiming_rejects_start_equal_to_now', 0, () => {
      const task: Task = new Task();
      applyStart(task, T0);

      expect(applyRestartTiming(task, T0)).assertFalse();
      expect(task.actualStartTime).assertEqual(T0);
    });

    it('applyRestartTiming_rejects_non_running_tasks', 0, () => {
      const notStarted: Task = new Task();
      notStarted.actualStartTime = T0 + 30 * MINUTE;
      expect(applyRestartTiming(notStarted, T0)).assertFalse();
      expect(notStarted.actualStartTime).assertEqual(T0 + 30 * MINUTE);

      const completed: Task = new Task();
      applyStart(completed, T0 + 30 * MINUTE);
      applyComplete(completed, T0 + 40 * MINUTE);
      expect(applyRestartTiming(completed, T0)).assertFalse();
      expect(completed.actualStartTime).assertEqual(T0 + 30 * MINUTE);

      const unfinished: Task = new Task();
      applyStart(unfinished, T0 + 30 * MINUTE);
      applyMarkUnfinished(unfinished, T0 + 40 * MINUTE);
      expect(applyRestartTiming(unfinished, T0)).assertFalse();
      expect(unfinished.actualStartTime).assertEqual(T0 + 30 * MINUTE);
    });

    it('applyRestartTiming_clears_a_stale_end_time', 0, () => {
      // 进行中却带着结束时间是矛盾数据；不清理的话下次完成会算出「结束早于开始」的假异常
      const task: Task = new Task();
      task.actualStartTime = T0 + 30 * MINUTE;
      task.actualEndTime = T0 + 31 * MINUTE;
      task.status = TaskStatus.IN_PROGRESS;

      const changed: boolean = applyRestartTiming(task, T0);
      expect(changed).assertTrue();
      expect(task.actualStartTime).assertEqual(T0);
      expect(task.actualEndTime).assertEqual(0);
    });

    // ---- 自动开始 ----

    it('applyAutoStart_starts_a_due_planned_task_from_its_plan_start', 0, () => {
      const task: Task = new Task();
      task.planStartTime = T0 - 5 * MINUTE;
      const changed: boolean = applyAutoStart(task, T0);
      expect(changed).assertTrue();
      expect(task.status).assertEqual(TaskStatus.IN_PROGRESS);
      expect(task.actualStartTime).assertEqual(T0 - 5 * MINUTE);
    });

    it('applyAutoStart_triggers_exactly_at_plan_start', 0, () => {
      const task: Task = new Task();
      task.planStartTime = T0;
      expect(applyAutoStart(task, T0)).assertTrue();
      expect(task.actualStartTime).assertEqual(T0);
    });

    it('applyAutoStart_does_nothing_before_plan_start', 0, () => {
      const task: Task = new Task();
      task.planStartTime = T0 + 1;
      expect(applyAutoStart(task, T0)).assertFalse();
      expect(task.status).assertEqual(TaskStatus.NOT_STARTED);
      expect(task.actualStartTime).assertEqual(0);
    });

    it('applyAutoStart_ignores_tasks_without_plan_start_or_not_pending', 0, () => {
      const noPlan: Task = new Task();
      expect(applyAutoStart(noPlan, T0)).assertFalse();

      const done: Task = new Task();
      done.planStartTime = T0 - MINUTE;
      applyComplete(done, T0);
      expect(applyAutoStart(done, T0)).assertFalse();
      expect(done.status).assertEqual(TaskStatus.COMPLETED);
    });

    // ---- 重复任务的下一次实例 ----

    it('nextOccurrence_daily_shifts_plan_start_and_deadline_one_day', 0, () => {
      const base: number = new Date(2026, 5, 10, 9, 0, 0).getTime();
      const task: Task = new Task();
      task.title = '晨读';
      task.estimatedMinutes = 30;
      task.bufferMinutes = 5;
      task.categoryId = 1;
      task.repeatRule = RepeatRule.DAILY;
      task.planStartTime = base;
      task.deadline = new Date(2026, 5, 10, 23, 0, 0).getTime();
      task.status = TaskStatus.COMPLETED;
      task.actualStartTime = base;
      task.actualEndTime = base + 25 * MINUTE;
      const now: number = new Date(2026, 5, 10, 12, 0, 0).getTime();

      const next: Task | null = nextOccurrence(task, now);
      expect(next !== null).assertTrue();
      if (next !== null) {
        expect(next.status).assertEqual(TaskStatus.NOT_STARTED);
        expect(next.planStartTime).assertEqual(new Date(2026, 5, 11, 9, 0, 0).getTime());
        expect(next.deadline).assertEqual(new Date(2026, 5, 11, 23, 0, 0).getTime());
        expect(next.createTime).assertEqual(now);
        expect(next.actualStartTime).assertEqual(0);
        expect(next.actualEndTime).assertEqual(0);
        expect(next.title).assertEqual('晨读');
        expect(next.bufferMinutes).assertEqual(5);
        expect(next.categoryId).assertEqual(1);
        expect(next.repeatRule).assertEqual(RepeatRule.DAILY);
      }
    });

    it('nextOccurrence_weekly_moves_seven_days', 0, () => {
      const base: number = new Date(2026, 5, 10, 9, 0, 0).getTime();
      const task: Task = new Task();
      task.repeatRule = RepeatRule.WEEKLY;
      task.planStartTime = base;
      const next: Task | null = nextOccurrence(task, base + 1000);
      expect(next !== null).assertTrue();
      if (next !== null) {
        expect(next.planStartTime).assertEqual(new Date(2026, 5, 17, 9, 0, 0).getTime());
      }
    });

    it('nextOccurrence_monthly_clamps_to_the_last_day_of_the_month', 0, () => {
      // 2026-01-31 的下一次应是 2026-02-28，而不是 JS setMonth 默认的 3 月 3 日
      const base: number = new Date(2026, 0, 31, 9, 0, 0).getTime();
      const task: Task = new Task();
      task.repeatRule = RepeatRule.MONTHLY;
      task.planStartTime = base;
      const next: Task | null = nextOccurrence(task, base + 1000);
      expect(next !== null).assertTrue();
      if (next !== null) {
        expect(next.planStartTime).assertEqual(new Date(2026, 1, 28, 9, 0, 0).getTime());
      }
    });

    it('nextOccurrence_skips_occurrences_already_in_the_past', 0, () => {
      const base: number = new Date(2026, 5, 1, 9, 0, 0).getTime();
      const now: number = new Date(2026, 5, 10, 12, 0, 0).getTime();
      const task: Task = new Task();
      task.repeatRule = RepeatRule.DAILY;
      task.planStartTime = base;
      const next: Task | null = nextOccurrence(task, now);
      expect(next !== null).assertTrue();
      if (next !== null) {
        expect(next.planStartTime > now).assertTrue();
        expect(next.planStartTime).assertEqual(new Date(2026, 5, 11, 9, 0, 0).getTime());
      }
    });

    it('nextOccurrence_respects_repeat_end_and_non_repeating_tasks', 0, () => {
      const base: number = new Date(2026, 5, 10, 9, 0, 0).getTime();
      const task: Task = new Task();
      task.repeatRule = RepeatRule.DAILY;
      task.planStartTime = base;
      task.repeatEnd = base + 30 * MINUTE; // 下一次（次日）已超过截止
      expect(nextOccurrence(task, base + 1000) === null).assertTrue();

      task.repeatRule = RepeatRule.NONE;
      task.repeatEnd = 0;
      expect(nextOccurrence(task, base + 1000) === null).assertTrue();
    });

    it('nextOccurrence_falls_back_to_deadline_then_create_time', 0, () => {
      const deadlineBase: number = new Date(2026, 5, 10, 20, 0, 0).getTime();
      const byDeadline: Task = new Task();
      byDeadline.repeatRule = RepeatRule.DAILY;
      byDeadline.deadline = deadlineBase;
      const next1: Task | null = nextOccurrence(byDeadline, deadlineBase);
      expect(next1 !== null).assertTrue();
      if (next1 !== null) {
        expect(next1.deadline).assertEqual(new Date(2026, 5, 11, 20, 0, 0).getTime());
      }

      const created: Task = new Task();
      created.repeatRule = RepeatRule.DAILY;
      created.createTime = deadlineBase;
      const next2: Task | null = nextOccurrence(created, deadlineBase);
      expect(next2 !== null).assertTrue();
      if (next2 !== null) {
        expect(next2.deadline).assertEqual(0);
        expect(next2.planStartTime).assertEqual(0);
      }
    });

    // ---- 自动归档 ----

    it('isArchiveDue_waits_for_the_configured_days', 0, () => {
      const task: Task = new Task();
      applyStart(task, T0);
      applyComplete(task, T0 + 10 * MINUTE);
      expect(isArchiveDue(task, T0 + 10 * MINUTE + 24 * 60 * MINUTE - 1, 1)).assertFalse();
      expect(isArchiveDue(task, T0 + 10 * MINUTE + 24 * 60 * MINUTE, 1)).assertTrue();
    });

    it('isArchiveDue_day_zero_archives_immediately_but_never_when_negative', 0, () => {
      const task: Task = new Task();
      applyStart(task, T0);
      applyComplete(task, T0 + 10 * MINUTE);
      expect(isArchiveDue(task, T0 + 10 * MINUTE, 0)).assertTrue();
      expect(isArchiveDue(task, T0 + 10 * MINUTE + 100 * 24 * 60 * MINUTE, -1)).assertFalse();
    });

    it('isArchiveDue_ignores_unfinished_already_archived_and_timeless_tasks', 0, () => {
      const running: Task = new Task();
      applyStart(running, T0);
      expect(isArchiveDue(running, T0 + 100 * 60 * MINUTE, 0)).assertFalse();

      const archived: Task = new Task();
      applyStart(archived, T0);
      applyComplete(archived, T0 + MINUTE);
      archived.archived = true;
      expect(isArchiveDue(archived, T0 + 100 * 60 * MINUTE, 0)).assertFalse();

      const timeless: Task = new Task();
      timeless.status = TaskStatus.COMPLETED;
      expect(isArchiveDue(timeless, T0 + 100 * 60 * MINUTE, 0)).assertFalse();
    });

    // ---- 批量延后 ----

    it('applyPostponeDays_shifts_deadline_and_plan_start_by_calendar_days', 0, () => {
      const task: Task = new Task();
      task.deadline = new Date(2026, 5, 10, 23, 59, 0).getTime();
      task.planStartTime = new Date(2026, 5, 10, 9, 0, 0).getTime();
      expect(applyPostponeDays(task, 2)).assertTrue();
      expect(task.deadline).assertEqual(new Date(2026, 5, 12, 23, 59, 0).getTime());
      expect(task.planStartTime).assertEqual(new Date(2026, 5, 12, 9, 0, 0).getTime());
    });

    it('applyPostponeDays_rejects_invalid_days_and_timeless_tasks', 0, () => {
      const task: Task = new Task();
      expect(applyPostponeDays(task, 1)).assertFalse();
      task.deadline = T0;
      expect(applyPostponeDays(task, 0)).assertFalse();
      expect(applyPostponeDays(task, -1)).assertFalse();
      expect(applyPostponeDays(task, 1.5)).assertFalse();
      expect(task.deadline).assertEqual(T0);
    });
  });
}
