/**
 * 「采纳了建议之后，到底有没有变准」。
 *
 * 把 coach_feedback 里的采纳记录按 task_id 联回 task 表拿实测耗时，算两个中位倍率：
 * **采纳后的**、以及**不采纳时（全部可比任务）的**，并排交给界面。
 *
 * ⚠️ 为什么必须成对出现、而不是只报一个「采纳后 1.0 倍」：
 * 建议值本身就是 `round(基准 × 历史中位倍率)`（EstimateBias.suggestedMinutes）。
 * 也就是说，只要历史倍率还成立，采纳之后的新倍率就**天然**趋近 1 ——
 * 单看这一个数是自证的，不构成「建议有用」的任何证据。
 * 有信息量的是与不采纳时对照：采纳后 1.0 倍、不采纳时 1.4 倍，才说明校准真的在起作用。
 * 因此本模块刻意**只给两个数、不下结论**：样本 3 条时说「更准了」是过度解读。
 *
 * ⚠️ 本文件禁止 import 任何 @kit 模块，也禁止使用 $r() 资源引用。
 * 本地单测不跑在设备运行时上，这些依赖会让测试无法执行。
 */

import { CoachFeedback, CoachOutcome } from '../model/CoachFeedback';
import { Task } from '../model/Task';
import { ANY_CATEGORY, BiasResult, BiasSample, estimateBias } from './EstimateBias';
import { isComparable } from './TaskStats';
import { DeviationResult, calcDeviation } from './TimeUtil';

/**
 * 结果。两个 ready 各自独立 —— 采纳组够了不代表对照组成立（反之必然），
 * 调用方必须先看 ready 再读倍率。
 */
export class CoachCalibration {
  /** 采纳组样本是否够（门槛复用 EstimateBias.MIN_SAMPLES）。**这张卡该不该画**就看它 */
  adoptedReady: boolean = false;
  /** 真正参与统计的采纳行数：采纳 ∩ 任务还在 ∩ 有可比实测。**不等于** coach_feedback 的总行数 */
  adoptedSampleCount: number = 0;
  /** 采纳后的中位倍率，**十分位整数**（10 = 1.0 倍，14 = 1.4 倍） */
  adoptedTenths: number = 0;
  /** 全部可比任务的中位倍率，作对照 */
  baselineReady: boolean = false;
  baselineSampleCount: number = 0;
  baselineTenths: number = 0;
}

/**
 * 算一次校准情况。
 *
 * @param feedbacks 全部表态记录，通常是 CoachFeedbackDao.queryAll() 的结果
 * @param tasks     全部任务，通常是 TaskDao.queryByRange(0, ...) 的结果
 */
export function computeCoachCalibration(feedbacks: CoachFeedback[],
                                        tasks: Task[]): CoachCalibration {
  const adopted: BiasSample[] = [];
  for (const fb of feedbacks) {
    if (fb.outcome !== CoachOutcome.ADOPTED || fb.chosenMinutes <= 0) {
      continue;
    }
    // 任务被删后反馈行刻意保留（上一片的既定口径），这类行走不到 task 就算不出倍率，跳过。
    const task: Task | null = findTask(tasks, fb.taskId);
    if (task === null) {
      continue;
    }
    const deviation: DeviationResult = calcDeviation(task.estimatedMinutes,
      task.actualStartTime, task.actualEndTime);
    if (!isComparable(deviation.kind)) {
      continue;
    }
    // ⚠️ BiasSample 的第二个参数是**分母**（estimateBias 内部算 actual ÷ estimated）。
    // 这里刻意传 chosenMinutes —— 表态那一刻最终保存下来的那个数，也就是**建议给出的数**。
    // 不传 task.estimatedMinutes：那会把问题从「建议准不准」偷换成「最终规划准不准」，
    // 而用户事后又改过预估的话，这两个就不是一个数了。
    adopted.push(new BiasSample(ANY_CATEGORY, fb.chosenMinutes, deviation.actualMinutes));
  }

  const baseline: BiasSample[] = [];
  for (const task of tasks) {
    const deviation: DeviationResult = calcDeviation(task.estimatedMinutes,
      task.actualStartTime, task.actualEndTime);
    if (!isComparable(deviation.kind)) {
      continue;
    }
    baseline.push(new BiasSample(task.categoryId, task.estimatedMinutes, deviation.actualMinutes));
  }

  // 两组样本各自喂给 estimateBias，而不是在这里自己写一遍中位数：
  // 一次拿到 MIN_SAMPLES 准入门、单样本 clamp 到 [0.2, 5]、percentile 中位数、
  // 以及过滤后的 sampleCount —— 且与编辑页建议卡、统计页估时卡**结构性同源**，
  // 不会出现「两处都叫中位倍率却算出不同数」。
  const adoptedBias: BiasResult = estimateBias(adopted, ANY_CATEGORY);
  const baselineBias: BiasResult = estimateBias(baseline, ANY_CATEGORY);

  const result: CoachCalibration = new CoachCalibration();
  result.adoptedReady = adoptedBias.ready;
  result.adoptedSampleCount = adoptedBias.sampleCount;
  result.baselineReady = baselineBias.ready;
  result.baselineSampleCount = baselineBias.sampleCount;

  // 不 ready 时十分位留 0，而不是 BiasResult 里那个占位的 1.0。
  // 页面的 if 已经按 ready 门禁过，但渲染路径不接受「理论上读不到」这种保证 ——
  // 留一个 10 在那儿，迟早会被某次改动读到，然后向用户显示一句「1.0 倍」。
  result.adoptedTenths = adoptedBias.ready ? Math.round(adoptedBias.medianRatio * 10) : 0;
  result.baselineTenths = baselineBias.ready ? Math.round(baselineBias.medianRatio * 10) : 0;
  return result;
}

/**
 * 线性查找。反馈行最多几十条、分类只有五种，建 Map 不比这省事，
 * 与 TaskStats.bucketFor 同一条取舍。
 */
function findTask(tasks: Task[], id: number): Task | null {
  for (const task of tasks) {
    if (task.id === id) {
      return task;
    }
  }
  return null;
}
