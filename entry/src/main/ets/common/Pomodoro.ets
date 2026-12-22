/**
 * 番茄钟（需求 六·专注计时器）的纯时间计算：25 分钟专注 + 5 分钟休息循环。
 * 不持久化会话，全部由「任务开始至今的已用毫秒」派生 —— 页面只需要一个实时时钟。
 */

export const FOCUS_MINUTES: number = 25;
export const BREAK_MINUTES: number = 5;
const MS_PER_MINUTE: number = 60000;

export enum PomodoroPhase {
  FOCUS = 0,
  BREAK = 1
}

export class PomodoroState {
  phase: PomodoroPhase;
  /** 当前阶段还剩多少分钟（向上取整，刚进入阶段时等于阶段全长） */
  remainingMinutes: number;
  /** 第几个番茄（从 1 开始） */
  cycle: number;

  constructor(phase: PomodoroPhase, remainingMinutes: number, cycle: number) {
    this.phase = phase;
    this.remainingMinutes = remainingMinutes;
    this.cycle = cycle;
  }
}

function stateAt(elapsedMs: number): PomodoroState {
  const safe: number = elapsedMs > 0 ? elapsedMs : 0;
  const cycleMs: number = (FOCUS_MINUTES + BREAK_MINUTES) * MS_PER_MINUTE;
  const pos: number = safe % cycleMs;
  const cycle: number = Math.floor(safe / cycleMs) + 1;
  if (pos < FOCUS_MINUTES * MS_PER_MINUTE) {
    const remainMs: number = FOCUS_MINUTES * MS_PER_MINUTE - pos;
    return new PomodoroState(PomodoroPhase.FOCUS, Math.ceil(remainMs / MS_PER_MINUTE), cycle);
  }
  const remainMs: number = cycleMs - pos;
  return new PomodoroState(PomodoroPhase.BREAK, Math.ceil(remainMs / MS_PER_MINUTE), cycle);
}

/**
 * 任务开始后 elapsedMs 毫秒时的番茄钟状态。
 * 负数与 0 一样按「第 1 个番茄的专注刚开始」处理。
 */
export function pomodoroAt(elapsedMs: number): PomodoroState {
  return stateAt(elapsedMs);
}
