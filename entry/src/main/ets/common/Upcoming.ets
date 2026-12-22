import { Task, TaskStatus } from '../model/Task';
import { MS_PER_MINUTE } from './TimeUtil';

/**
 * 应用内提醒（需求 二.2 的「开始提醒 / 截止倒计时」）：系统通知在本工程被平台限制
 * （见 ReminderPlan 头注释），这里只算「首页顶部该提示哪一条」，由界面自己展示。
 * 纯函数，便于对边界逐条断言。
 */

export const DEADLINE_LOOKAHEAD_MINUTES: number = 60;

export enum UpcomingKind {
  START = 0,
  DEADLINE = 1
}

export class UpcomingInfo {
  kind: UpcomingKind;
  task: Task;
  /** 距离该时点还有多少分钟（向上取整，恒 > 0） */
  minutesLeft: number;

  constructor(kind: UpcomingKind, task: Task, minutesLeft: number) {
    this.kind = kind;
    this.task = task;
    this.minutesLeft = minutesLeft;
  }
}

function minutesUntil(at: number, now: number): number {
  return Math.ceil((at - now) / MS_PER_MINUTE);
}

/**
 * 在所有未结束、未归档的任务里挑「最近的一条」提醒：
 * - 开始提醒：待开始 + 设了预计开始时间 + 在 now 之后且不超过提前量 leadMinutes；
 * - 截止提醒：设了截止时间 + 在 now 之后且不超过 60 分钟。
 * 两者都满足时取更近的那条；同时刻优先截止提醒。
 */
export function nextUpcoming(tasks: Task[], now: number, leadMinutes: number): UpcomingInfo | null {
  let best: UpcomingInfo | null = null;
  for (const task of tasks) {
    if (task.archived) {
      continue;
    }
    if (task.status === TaskStatus.COMPLETED || task.status === TaskStatus.UNFINISHED) {
      continue;
    }
    if (task.status === TaskStatus.NOT_STARTED && task.planStartTime > now
      && leadMinutes > 0 && task.planStartTime - now <= leadMinutes * MS_PER_MINUTE) {
      const info: UpcomingInfo = new UpcomingInfo(UpcomingKind.START, task,
        minutesUntil(task.planStartTime, now));
      if (best === null || info.minutesLeft < best.minutesLeft) {
        best = info;
      }
    }
    if (task.deadline > now && task.deadline - now <= DEADLINE_LOOKAHEAD_MINUTES * MS_PER_MINUTE) {
      const info: UpcomingInfo = new UpcomingInfo(UpcomingKind.DEADLINE, task,
        minutesUntil(task.deadline, now));
      if (best === null || info.minutesLeft <= best.minutesLeft) {
        best = info;
      }
    }
  }
  return best;
}
