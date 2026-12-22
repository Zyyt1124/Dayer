import { RepeatRule, Task, TaskStatus } from '../model/Task';
import { MS_PER_MINUTE, shiftDays } from './TimeUtil';

/**
 * 任务状态流转的守卫逻辑。
 *
 * 抽成纯函数而不是写在页面里，有两个原因：
 * 1. 本地单测（entry/src/test/）不跑设备运行时，只有不依赖 @kit 的纯逻辑才测得动；
 * 2. 状态机是最容易出「重复点两下就错了」的地方，值得逐条断言。
 *
 * ⚠️ 与 TimeUtil 一样：本文件禁止 import 任何 @kit 模块。
 *
 * 所有 apply* 都返回「状态是否真的变了」：
 * 返回 false 表示这次操作是无效的重复操作，调用方据此决定要不要落库、要不要提示。
 * 时间戳一律由调用方传入 now，不在函数内部取 Date.now()，保证可测。
 */

/**
 * 开始任务。
 * 已经有 actualStartTime 时不覆盖 —— 否则「开始 → 进行中 → 再点开始」会把起点推后，
 * 实际耗时被悄悄缩短。
 */
export function applyStart(task: Task, now: number): boolean {
  if (task.actualStartTime > 0) {
    return false;
  }
  if (task.status === TaskStatus.COMPLETED) {
    return false;
  }
  task.actualStartTime = now;
  task.status = TaskStatus.IN_PROGRESS;
  return true;
}

/**
 * 完成任务。
 * 重复点完成返回 false，不会用第二次的时间覆盖第一次的结束时间。
 *
 * 没点过开始也可以完成（用户忘了点），此时**照样记录 actualEndTime** ——
 * 「完成」这个动作发生在哪一刻是客观事实，与有没有按过「开始」无关。理由两条：
 * 1. 补记用时需要一个锚点才能反推开始时间。若两个时间戳都是 0，补记就无从下手，
 *    而补记是估时校准唯一的样本来源；
 * 2. 修掉一个真实缺陷：「没点开始但拖过截止时间才完成」此前 actualEndTime 恒为 0，
 *    isCompletedLate() 因此永远返回 false，逾期任务被静默地判成按时。
 *
 * ⚠️ 这不影响偏差计算：calcDeviation 以 actualStartTime 为准，没有起点时仍然返回
 * NO_TIMING_DATA，详情页照旧显示「未记录计时」，不会凭空冒出一个 0 分钟的假耗时。
 */
export function applyComplete(task: Task, now: number): boolean {
  if (task.status === TaskStatus.COMPLETED) {
    return false;
  }
  task.actualEndTime = now;
  task.status = TaskStatus.COMPLETED;
  return true;
}

/**
 * 撤销完成。
 * 只清 actualEndTime，**保留 actualStartTime** —— 用户仍然处于「已经开始做这件事」
 * 的状态，把起点也清掉会让之前真正投入的时间凭空消失。
 * 未开始过的任务撤销完成则退回「待开始」。
 */
export function applyUndoComplete(task: Task): boolean {
  if (task.status !== TaskStatus.COMPLETED) {
    return false;
  }
  task.actualEndTime = 0;
  task.status = task.actualStartTime > 0 ? TaskStatus.IN_PROGRESS : TaskStatus.NOT_STARTED;
  return true;
}

/**
 * 标记为未完成（放弃/中断）。
 * 已经开始过就记下结束时间：这段时间确实花掉了，是校准预估准确度的有效样本。
 */
export function applyMarkUnfinished(task: Task, now: number): boolean {
  if (task.status === TaskStatus.UNFINISHED) {
    return false;
  }
  if (task.actualStartTime > 0) {
    task.actualEndTime = now;
  }
  task.status = TaskStatus.UNFINISHED;
  return true;
}

/** 补记用时的上限：一天。超过这个数几乎必然是误输入，而不是真的连做了 25 小时 */
export const MAX_ACTUAL_MINUTES: number = 24 * 60;

/** 任务是否已经结束（完成或标记未完成）。只有结束了的任务才有「实际用时」可言 */
export function isSettled(task: Task): boolean {
  return task.status === TaskStatus.COMPLETED || task.status === TaskStatus.UNFINISHED;
}

/**
 * 补记实际用时。
 *
 * 用户忘了点「开始」，但记得这件事大概花了多久 —— 这是估时校准唯一的兜底样本来源。
 * 完全没有它，「你通常低估多少」就必须等到用户养成按「开始」的习惯之后才算得出来。
 *
 * 锚点优先取 actualEndTime（完成时刻），没有则退回 createTime（创建时刻）。
 * ⚠️ 锚点只影响 isCompletedLate() 的逾期判断，**不影响耗时差值** ——
 * 差值恒等于用户填的分钟数，而差值才是估时教练唯一关心的量。
 * 本次 applyComplete 改动之前完成的老任务没有 actualEndTime，用创建时刻兜底：
 * 逾期判断可能偏松，但这条样本本身仍然有效，比丢掉它强。
 *
 * 刻意**允许覆盖已有的计时数据**：补记填错了要能改回来，否则用户只能靠
 * 「撤销完成 → 重新开始」去修一个数字，那反而会真的污染计时。界面上只在
 * 「未记录计时」时主动提示补记，但守卫本身不做这个区分。
 *
 * 刻意**不收 now 参数**（其余 apply* 都收）：这里的时间戳完全由锚点推导，
 * 传一个进来却不用，只会让人误以为它取的是当前时间。
 *
 * @returns 是否真的改动了。false 表示入参非法或任务还没结束
 */
export function applySetActualDuration(task: Task, minutes: number): boolean {
  if (!Number.isInteger(minutes) || minutes <= 0 || minutes > MAX_ACTUAL_MINUTES) {
    return false;
  }
  if (!isSettled(task)) {
    return false;
  }
  const anchor: number = task.actualEndTime > 0 ? task.actualEndTime : task.createTime;
  if (anchor <= 0) {
    return false;
  }
  task.actualStartTime = anchor - minutes * MS_PER_MINUTE;
  task.actualEndTime = anchor;
  return true;
}

/**
 * 按现在重新计时 —— 设备时钟被回拨（起点落在未来）时的恢复动作。
 *
 * 只有「进行中 + 起点晚于 now」才允许：此时原来的起点已不可信（计时只会一直卡在 0），
 * 把起点改成 now 让计时重新可用。普通进行中的任务不走这条路（返回 false），
 * 否则用户误点一下就会把已经跑了很久的计时清零。
 *
 * 不改变状态；顺手清掉可能残留的 actualEndTime —— 进行中带着结束时间是矛盾数据，
 * 留着它会让下一次完成时算出一个「结束早于开始」的假异常。
 *
 * @returns 是否真的改动了
 */
export function applyRestartTiming(task: Task, now: number): boolean {
  if (task.status !== TaskStatus.IN_PROGRESS) {
    return false;
  }
  if (task.actualStartTime <= now) {
    return false;
  }
  task.actualStartTime = now;
  task.actualEndTime = 0;
  return true;
}


// ===================== 自动开始 / 重复任务 / 归档 / 批量延后 =====================

/** 自动归档计时用的「一天」：按固定 24 小时算即可，这里只是判断是否到期，不是日历日 */
const ARCHIVE_DAY_MS: number = 86400000;

/**
 * 自动开始（需求 一.2）：到了「预计开始时间」就把待开始的任务切成进行中。
 *
 * 起点取 planStartTime 而不是 now —— 用户设的「预计开始时间」就是这件事开始的那一刻，
 * 从那一刻起就该计时；应用晚几分钟打开也不该把这几分钟吞掉。
 * 只对「待开始 + 设置过预计开始时间 + 当前已不早于该时刻」生效；返回是否真的改动了。
 */
export function applyAutoStart(task: Task, now: number): boolean {
  if (task.status !== TaskStatus.NOT_STARTED) {
    return false;
  }
  if (task.planStartTime <= 0 || now < task.planStartTime) {
    return false;
  }
  if (task.actualStartTime > 0) {
    return false;
  }
  task.actualStartTime = task.planStartTime;
  task.actualEndTime = 0;
  task.status = TaskStatus.IN_PROGRESS;
  return true;
}

/** 按重复规则把某个锚点时间往后推一个周期（按日历运算，保留钟面时刻） */
function shiftAnchorByRule(anchor: number, rule: number): number {
  const d: Date = new Date(anchor);
  if (rule === RepeatRule.DAILY) {
    d.setDate(d.getDate() + 1);
  } else if (rule === RepeatRule.WEEKLY) {
    d.setDate(d.getDate() + 7);
  } else if (rule === RepeatRule.MONTHLY) {
    // 先挪到 1 号再换月，避免 1 月 31 日 +1 月变成 3 月 3 日；日期夹到目标月最后一天
    const day: number = d.getDate();
    d.setDate(1);
    d.setMonth(d.getMonth() + 1);
    const lastDay: number = new Date(d.getFullYear(), d.getMonth() + 1, 0).getDate();
    d.setDate(Math.min(day, lastDay));
  }
  return d.getTime();
}

/**
 * 重复任务的下一次实例（需求 三.2）。非重复规则或已过重复截止日期时返回 null。
 *
 * 锚点优先级：planStartTime > deadline > createTime。新实例的 createTime 是 now
 * （创建发生在完成这一刻），预计开始/截止时间整体平移一个周期。
 * 若锚点已经是很久以前（比如逾期很久才完成），会一直往后推到第一个不晚于 now 之后
 * 的周期，避免刚生成一条「预计开始时间在过去」的僵尸任务。
 * 标签由调用方用 TagDao.copyTaskTags 复制（本函数不依赖 @kit，不能碰 DAO）。
 */
export function nextOccurrence(task: Task, now: number): Task | null {
  if (task.repeatRule !== RepeatRule.DAILY && task.repeatRule !== RepeatRule.WEEKLY
    && task.repeatRule !== RepeatRule.MONTHLY) {
    return null;
  }
  const anchor: number = task.planStartTime > 0 ? task.planStartTime
    : (task.deadline > 0 ? task.deadline : task.createTime);
  if (anchor <= 0) {
    return null;
  }
  let nextAnchor: number = shiftAnchorByRule(anchor, task.repeatRule);
  let guard: number = 0;
  while (nextAnchor <= now && guard < 1000) {
    nextAnchor = shiftAnchorByRule(nextAnchor, task.repeatRule);
    guard++;
  }
  if (task.repeatEnd > 0 && nextAnchor > task.repeatEnd) {
    return null;
  }
  const delta: number = nextAnchor - anchor;

  const next: Task = new Task();
  next.title = task.title;
  next.detail = task.detail;
  next.estimatedMinutes = task.estimatedMinutes;
  next.priority = task.priority;
  next.categoryId = task.categoryId;
  next.status = TaskStatus.NOT_STARTED;
  next.createTime = now;
  next.planStartTime = task.planStartTime > 0 ? task.planStartTime + delta : 0;
  next.deadline = task.deadline > 0 ? task.deadline + delta : 0;
  next.bufferMinutes = task.bufferMinutes;
  next.repeatRule = task.repeatRule;
  next.repeatEnd = task.repeatEnd;
  return next;
}

/**
 * 自动归档判定（需求 四.3 / 五.2）：已完成或未完成的任务，结束时间过去 days 天后到期。
 * days < 0 表示「不自动归档」。已归档的、未结束的、没有结束时间戳的都返回 false。
 */
export function isArchiveDue(task: Task, now: number, days: number): boolean {
  if (days < 0 || task.archived) {
    return false;
  }
  if (!isSettled(task)) {
    return false;
  }
  if (task.actualEndTime <= 0) {
    return false;
  }
  return now >= task.actualEndTime + days * ARCHIVE_DAY_MS;
}

/**
 * 批量延后：把截止时间（没有则预计开始时间）按日历天往后推。
 * 两者都没设置时无事可做，返回 false。
 */
export function applyPostponeDays(task: Task, days: number): boolean {
  if (!Number.isInteger(days) || days <= 0) {
    return false;
  }
  let changed: boolean = false;
  if (task.deadline > 0) {
    task.deadline = shiftDays(task.deadline, days);
    changed = true;
  }
  if (task.planStartTime > 0) {
    task.planStartTime = shiftDays(task.planStartTime, days);
    changed = true;
  }
  return changed;
}
