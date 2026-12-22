import { Task, TaskStatus } from '../model/Task';
import { calcDeviation, DeviationKind, shiftDays, startOfDay } from './TimeUtil';

/**
 * 成就激励体系（需求 六·成就激励体系）的纯计算：由全部任务推导勋章与进度。
 * 不落库 —— 成就完全是任务数据的派生结果，重算一遍就能得到，没有需要维护的额外状态。
 *
 * ⚠️ 禁止 import @kit、禁止 $r()。文案由页面按 code 映射资源。
 */
export class Achievement {
  /** 稳定的 code，页面按它选文案资源 */
  code: string;
  /** 当前进度 */
  progress: number;
  /** 达标所需数量 */
  target: number;
  unlocked: boolean;

  constructor(code: string, progress: number, target: number) {
    this.code = code;
    this.progress = progress;
    this.target = target;
    this.unlocked = progress >= target;
  }
}

/** 连续打卡天数：按「完成时刻所在的本地日历日」去重后找最长连续段 */
export function longestCompletionStreak(tasks: Task[]): number {
  const days: number[] = [];
  for (const task of tasks) {
    if (task.status !== TaskStatus.COMPLETED || task.actualEndTime <= 0) {
      continue;
    }
    const day: number = startOfDay(task.actualEndTime);
    let exists: boolean = false;
    for (const d of days) {
      if (d === day) {
        exists = true;
        break;
      }
    }
    if (!exists) {
      days.push(day);
    }
  }
  days.sort((a: number, b: number) => a - b);
  let best: number = 0;
  let run: number = 0;
  let prev: number = 0;
  for (const day of days) {
    if (prev !== 0 && shiftDays(prev, 1) === day) {
      run++;
    } else {
      run = 1;
    }
    if (run > best) {
      best = run;
    }
    prev = day;
  }
  return best;
}

/**
 * 计算全部成就。顺序固定，页面按这个顺序展示。
 * 统计口径：
 * - completed：已完成任务数
 * - streak：最长连续完成天数
 * - accurate：有完整计时、且偏差结论为「基本吻合」的任务数
 * - timed：有完整计时（start/end 均 >0）的任务数
 * - punctual：设置了截止时间且没有逾期的已完成任务数
 */
export function computeAchievements(tasks: Task[]): Achievement[] {
  let completed: number = 0;
  let accurate: number = 0;
  let timed: number = 0;
  let punctual: number = 0;

  for (const task of tasks) {
    if (task.status !== TaskStatus.COMPLETED) {
      continue;
    }
    completed++;
    if (task.actualStartTime > 0 && task.actualEndTime > 0) {
      timed++;
      const kind: DeviationKind =
        calcDeviation(task.estimatedMinutes, task.actualStartTime, task.actualEndTime).kind;
      if (kind === DeviationKind.ACCURATE) {
        accurate++;
      }
    }
    if (task.deadline > 0 && task.actualEndTime > 0 && task.actualEndTime <= task.deadline) {
      punctual++;
    }
  }
  const streak: number = longestCompletionStreak(tasks);

  return [
    new Achievement('first_task', completed, 1),
    new Achievement('ten_tasks', completed, 10),
    new Achievement('streak_3', streak, 3),
    new Achievement('streak_7', streak, 7),
    new Achievement('accurate_5', accurate, 5),
    new Achievement('timing_10', timed, 10),
    new Achievement('punctual_5', punctual, 5)
  ];
}
