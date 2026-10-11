import { describe, it, expect } from '@ohos/hypium';
import { CoachCalibration, computeCoachCalibration } from '../main/ets/common/CoachCalibration';
import { MIN_SAMPLES } from '../main/ets/common/EstimateBias';
import { MS_PER_MINUTE } from '../main/ets/common/TimeUtil';
import { CoachFeedback, CoachOutcome } from '../main/ets/model/CoachFeedback';
import { Task, TaskStatus } from '../main/ets/model/Task';

/** 有计时的任务：预估 est 分钟，实际干了 actual 分钟（用真实毫秒差值造，走 calcDeviation） */
const ANCHOR: number = 1000000000000;

function timed(id: number, est: number, actual: number): Task {
  const task: Task = new Task();
  task.id = id;
  task.estimatedMinutes = est;
  task.status = TaskStatus.COMPLETED;
  task.actualStartTime = ANCHOR;
  task.actualEndTime = ANCHOR + actual * MS_PER_MINUTE;
  return task;
}

/** 只设 id 的裸任务（用来自造各种不可比的计时） */
function bare(id: number, est: number): Task {
  const task: Task = new Task();
  task.id = id;
  task.estimatedMinutes = est;
  return task;
}

function feedback(taskId: number, chosen: number, outcome: number): CoachFeedback {
  const fb: CoachFeedback = new CoachFeedback();
  fb.taskId = taskId;
  fb.chosenMinutes = chosen;
  fb.outcome = outcome;
  return fb;
}

/** 给 tasks 里每个任务各造一条「采纳」表态，采纳时保存的预估都是 chosen */
function adoptAll(tasks: Task[], chosen: number): CoachFeedback[] {
  const list: CoachFeedback[] = [];
  for (const task of tasks) {
    list.push(feedback(task.id, chosen, CoachOutcome.ADOPTED));
  }
  return list;
}

export default function coachCalibrationTest() {
  describe('CoachCalibration', () => {

    it('empty_input_is_all_zero', 0, () => {
      const noTasks: Task[] = [];
      const noFeedback: CoachFeedback[] = [];
      const c: CoachCalibration = computeCoachCalibration(noFeedback, noTasks);

      expect(c.adoptedReady).assertFalse();
      expect(c.adoptedSampleCount).assertEqual(0);
      expect(c.adoptedTenths).assertEqual(0);
      expect(c.baselineReady).assertFalse();
      expect(c.baselineSampleCount).assertEqual(0);
      expect(c.baselineTenths).assertEqual(0);
    });

    it('not_ready_below_min_samples', 0, () => {
      // 两条记录编出来的倍率是编造，不是结论 —— 与 EstimateBias 同一个门禁
      const tasks: Task[] = [timed(1, 100, 150), timed(2, 100, 150)];
      const c: CoachCalibration = computeCoachCalibration(adoptAll(tasks, 100), tasks);

      expect(MIN_SAMPLES).assertEqual(3);
      expect(c.adoptedReady).assertFalse();
      expect(c.adoptedSampleCount).assertEqual(2);
      // 不 ready 时十分位写 0，而不是 BiasResult 里那个占位的 1.0 ——
      // 页面虽然按 ready 门禁了，但渲染路径不接受「理论上读不到」这种保证
      expect(c.adoptedTenths).assertEqual(0);
    });

    it('ready_at_min_samples_reports_the_median_not_the_mean', 0, () => {
      // 倍率 1.2 / 1.5 / 3.0：中位数 1.5（15），均值 1.9（19）—— 必须取中位。
      // 三个采纳行保存的预估都是 100，实际耗时各不相同。
      const tasks: Task[] = [timed(1, 100, 120), timed(2, 100, 150), timed(3, 100, 300)];
      const c: CoachCalibration = computeCoachCalibration(adoptAll(tasks, 100), tasks);

      expect(c.adoptedReady).assertTrue();
      expect(c.adoptedSampleCount).assertEqual(MIN_SAMPLES);
      expect(c.adoptedTenths).assertEqual(15);
      expect(c.adoptedTenths === 19).assertFalse();
    });

    it('adopted_ratio_divides_by_chosen_minutes_not_task_estimate', 0, () => {
      // ★ 本片承重墙之一。三个任务都是「task.estimated_minutes = 80，
      // 但采纳那一刻保存下来的是 100，实际花 150」。
      // 采纳组必须算 150 ÷ 100 = 1.5；若误用 task.estimated_minutes 会得到 150 ÷ 80 = 1.875 → 19。
      const tasks: Task[] = [timed(1, 80, 150), timed(2, 80, 150), timed(3, 80, 150)];
      const c: CoachCalibration = computeCoachCalibration(adoptAll(tasks, 100), tasks);

      expect(c.adoptedReady).assertTrue();
      expect(c.adoptedTenths).assertEqual(15);
    });

    it('baseline_ratio_divides_by_task_estimate', 0, () => {
      // 与上一条互补：对照组用的**就是** task.estimated_minutes，与统计页【全部】页签同口径。
      // 同一份数据：150 ÷ 80 = 1.875 → 四舍五入 19。
      const tasks: Task[] = [timed(1, 80, 150), timed(2, 80, 150), timed(3, 80, 150)];
      const c: CoachCalibration = computeCoachCalibration(adoptAll(tasks, 100), tasks);

      expect(c.baselineReady).assertTrue();
      expect(c.baselineTenths).assertEqual(19);
    });

    it('ignores_rejected_unspecified_and_unknown_outcomes', 0, () => {
      const tasks: Task[] = [timed(1, 100, 150), timed(2, 100, 150), timed(3, 100, 150)];
      const fbs: CoachFeedback[] = [
        feedback(1, 100, CoachOutcome.REJECTED),
        feedback(2, 100, CoachOutcome.UNSPECIFIED),
        feedback(3, 100, 7)
      ];
      const c: CoachCalibration = computeCoachCalibration(fbs, tasks);

      // 一条都不进采纳组（UNSPECIFIED 按上一片口径本来也永不落库，这里再钉一次）
      expect(c.adoptedSampleCount).assertEqual(0);
      expect(c.adoptedReady).assertFalse();
      // 但对照组是「全部可比任务」，与表没表态无关 —— 三条都算
      expect(c.baselineSampleCount).assertEqual(3);
    });

    it('skips_rows_with_non_positive_chosen_minutes', 0, () => {
      // 0 或负数做分母会造出一个没有意义的倍率，先挡掉（estimateBias 也挡，但这里不该依赖它）
      const tasks: Task[] = [timed(1, 100, 150), timed(2, 100, 150), timed(3, 100, 150)];
      const fbs: CoachFeedback[] = [
        feedback(1, 0, CoachOutcome.ADOPTED),
        feedback(2, -5, CoachOutcome.ADOPTED),
        feedback(3, 100, CoachOutcome.ADOPTED)
      ];
      const c: CoachCalibration = computeCoachCalibration(fbs, tasks);

      expect(c.adoptedSampleCount).assertEqual(1);
      expect(c.adoptedReady).assertFalse();
    });

    it('skips_feedback_whose_task_is_gone', 0, () => {
      // 任务删了、反馈行刻意保留（上一片的既定口径）。这类行算不出倍率，跳过而不是算成 0。
      const tasks: Task[] = [timed(1, 100, 150)];
      const fbs: CoachFeedback[] = [
        feedback(1, 100, CoachOutcome.ADOPTED),
        feedback(99, 100, CoachOutcome.ADOPTED)
      ];
      const c: CoachCalibration = computeCoachCalibration(fbs, tasks);

      expect(c.adoptedSampleCount).assertEqual(1);
    });

    it('skips_tasks_without_comparable_timing', 0, () => {
      // 三种不可比：从没点过开始 / 实测不足 1 分钟 / 结束早于开始（用户改了系统时间）
      const noTiming: Task = bare(1, 100);

      const tooShort: Task = bare(2, 100);
      tooShort.actualStartTime = ANCHOR;
      tooShort.actualEndTime = ANCHOR + 30 * 1000;

      const anomaly: Task = bare(3, 100);
      anomaly.actualStartTime = ANCHOR;
      anomaly.actualEndTime = ANCHOR - MS_PER_MINUTE;

      const tasks: Task[] = [noTiming, tooShort, anomaly];
      const c: CoachCalibration = computeCoachCalibration(adoptAll(tasks, 100), tasks);

      expect(c.adoptedSampleCount).assertEqual(0);
      expect(c.adoptedReady).assertFalse();
      expect(c.baselineSampleCount).assertEqual(0);
      expect(c.baselineReady).assertFalse();
    });

    it('counts_only_rows_that_are_both_adopted_and_comparable', 0, () => {
      // 5 条表态：1 条被驳回、1 条任务已删、1 条没计时，只有 2 条真的算得出来。
      // 样本数必须是 2，不是 5 —— 页面底行那句「基于 %d 个…」写的就是这个数。
      const tasks: Task[] = [timed(1, 100, 150), bare(2, 100), timed(3, 100, 150)];
      const fbs: CoachFeedback[] = [
        feedback(1, 100, CoachOutcome.ADOPTED),
        feedback(2, 100, CoachOutcome.ADOPTED),
        feedback(3, 100, CoachOutcome.ADOPTED),
        feedback(4, 100, CoachOutcome.ADOPTED),
        feedback(1, 100, CoachOutcome.REJECTED)
      ];
      const c: CoachCalibration = computeCoachCalibration(fbs, tasks);

      expect(c.adoptedSampleCount).assertEqual(2);
      expect(c.adoptedReady).assertFalse();
    });

    it('baseline_set_contains_the_adopted_set', 0, () => {
      // 结构性保证：采纳组贡献的那些任务本身也在对照组里，所以
      // baselineSampleCount >= adoptedSampleCount 恒成立 —— 卡片显示时对照组必然也 ready，
      // 这正是卡片只需要一个门禁（adoptedReady）的原因。
      const tasks: Task[] = [timed(1, 60, 90), timed(2, 60, 90), timed(3, 60, 90), timed(4, 60, 90)];
      const fbs: CoachFeedback[] = [
        feedback(1, 100, CoachOutcome.ADOPTED),
        feedback(2, 100, CoachOutcome.ADOPTED),
        feedback(3, 100, CoachOutcome.ADOPTED)
      ];
      const c: CoachCalibration = computeCoachCalibration(fbs, tasks);

      expect(c.adoptedSampleCount).assertEqual(3);
      expect(c.baselineSampleCount).assertEqual(4);
      expect(c.baselineSampleCount >= c.adoptedSampleCount).assertTrue();
      expect(c.baselineReady).assertTrue();
    });

  });
}
